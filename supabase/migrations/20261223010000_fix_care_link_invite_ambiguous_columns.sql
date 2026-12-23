-- Fix PL/pgSQL ambiguous column references (SQLSTATE 42702) in
-- create_care_link_invite and request_care_link_with_invite where RETURNS TABLE
-- output columns (`expires_at`, `status`) collided with unqualified columns in
-- UPDATE/SELECT WHERE clauses.

CREATE OR REPLACE FUNCTION public.create_care_link_invite(
  p_ttl_minutes INT DEFAULT 30,
  p_max_uses INT DEFAULT 1
)
RETURNS TABLE (
  invite_id UUID,
  code TEXT,
  expires_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_role TEXT;
  v_ttl INT := LEAST(GREATEST(COALESCE(p_ttl_minutes, 30), 5), 1440);
  v_max_uses INT := LEAST(GREATEST(COALESCE(p_max_uses, 1), 1), 5);
  v_active_count INT;
  v_alphabet TEXT := '23456789ABCDEFGHJKLMNPQRSTUVWXYZ'; -- 32 unambiguous chars
  v_bytes BYTEA;
  v_code TEXT := '';
  v_hash TEXT;
  v_expires TIMESTAMPTZ := now() + make_interval(mins => v_ttl);
  v_invite_id UUID;
  v_idx INT;
  i INT;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required'
      USING ERRCODE = '42501';
  END IF;

  SELECT u.role INTO v_role FROM public.users u WHERE u.id = v_uid;
  IF v_role IS DISTINCT FROM 'receiver' THEN
    RAISE EXCEPTION 'Only care receivers can create care link invites'
      USING ERRCODE = '42501';
  END IF;

  -- Mark expired pending invites first (qualify columns to avoid colliding with RETURNS TABLE)
  UPDATE public.care_link_invites AS i
  SET status = 'expired'
  WHERE i.receiver_id = v_uid
    AND i.status = 'pending'
    AND i.expires_at <= now();

  SELECT count(*) INTO v_active_count
  FROM public.care_link_invites AS i
  WHERE i.receiver_id = v_uid
    AND i.status = 'pending'
    AND i.expires_at > now();

  IF v_active_count >= 5 THEN
    RAISE EXCEPTION 'Too many active invites. Revoke an existing invite first.'
      USING ERRCODE = '54000';
  END IF;

  -- 12 chars x 5 bits = 60 bits of CSPRNG entropy (12 bytes sampled, 1 byte per char)
  v_bytes := gen_random_bytes(12);
  FOR i IN 0..11 LOOP
    v_idx := (get_byte(v_bytes, i) % 32) + 1;
    v_code := v_code || substr(v_alphabet, v_idx, 1);
  END LOOP;

  v_hash := encode(digest(v_code, 'sha256'), 'hex');

  INSERT INTO public.care_link_invites (
    receiver_id,
    code_hash,
    expires_at,
    max_uses,
    uses_count,
    status
  )
  VALUES (
    v_uid,
    v_hash,
    v_expires,
    v_max_uses,
    0,
    'pending'
  )
  RETURNING id INTO v_invite_id;

  RETURN QUERY SELECT v_invite_id, v_code, v_expires;
END;
$$;

REVOKE ALL ON FUNCTION public.create_care_link_invite(INT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_care_link_invite(INT, INT) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.request_care_link_with_invite(
  p_code text
)
RETURNS TABLE (
  ok boolean,
  consent_id uuid,
  status text,
  expires_at timestamptz,
  error_message text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_role text;
  v_failed_recent int;
  v_normalized text := upper(regexp_replace(COALESCE(p_code, ''), '[^A-Za-z0-9]', '', 'g'));
  v_hash text;
  v_invite public.care_link_invites%ROWTYPE;
  v_consent_id uuid;
  v_consent_expires timestamptz := now() + INTERVAL '24 hours';
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required'
      USING ERRCODE = '42501';
  END IF;

  SELECT u.role INTO v_role FROM public.users u WHERE u.id = v_uid;
  IF v_role IS DISTINCT FROM 'caregiver' THEN
    RAISE EXCEPTION 'Only caregivers can redeem care link invites'
      USING ERRCODE = '42501';
  END IF;

  -- Opportunistic bounded retention cleanup for redeem attempt logs (>7 days)
  DELETE FROM public.care_link_redeem_attempts a
  WHERE a.attempted_at < now() - INTERVAL '7 days';

  SELECT count(*) INTO v_failed_recent
  FROM public.care_link_redeem_attempts a
  WHERE a.caller_id = v_uid
    AND a.succeeded = false
    AND a.attempted_at >= now() - INTERVAL '15 minutes';

  IF v_failed_recent >= 10 THEN
    RETURN QUERY SELECT false, NULL::uuid, NULL::text, NULL::timestamptz,
      'Too many failed attempts. Please try again later.'::text;
    RETURN;
  END IF;

  IF length(v_normalized) <> 12 THEN
    INSERT INTO public.care_link_redeem_attempts (caller_id, succeeded) VALUES (v_uid, false);
    RETURN QUERY SELECT false, NULL::uuid, NULL::text, NULL::timestamptz,
      'Invalid invite code.'::text;
    RETURN;
  END IF;

  v_hash := encode(digest(v_normalized, 'sha256'), 'hex');

  SELECT * INTO v_invite
  FROM public.care_link_invites i
  WHERE i.code_hash = v_hash
  FOR UPDATE;

  IF NOT FOUND OR v_invite.status <> 'pending' OR v_invite.expires_at <= now()
     OR v_invite.uses_count >= v_invite.max_uses THEN
    IF FOUND AND v_invite.status = 'pending' AND v_invite.expires_at <= now() THEN
      UPDATE public.care_link_invites AS i SET status = 'expired' WHERE i.id = v_invite.id;
    END IF;
    INSERT INTO public.care_link_redeem_attempts (caller_id, succeeded) VALUES (v_uid, false);
    RETURN QUERY SELECT false, NULL::uuid, NULL::text, NULL::timestamptz,
      'Invalid or expired invite code.'::text;
    RETURN;
  END IF;

  IF v_invite.receiver_id = v_uid THEN
    INSERT INTO public.care_link_redeem_attempts (caller_id, succeeded) VALUES (v_uid, false);
    RETURN QUERY SELECT false, NULL::uuid, NULL::text, NULL::timestamptz,
      'You cannot link to yourself.'::text;
    RETURN;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.care_links cl
    WHERE cl.caregiver_id = v_uid AND cl.receiver_id = v_invite.receiver_id
  ) THEN
    RETURN QUERY SELECT false, NULL::uuid, NULL::text, NULL::timestamptz,
      'You are already linked with this care receiver.'::text;
    RETURN;
  END IF;

  -- Qualify columns to avoid colliding with RETURNS TABLE (`status`, `expires_at`)
  UPDATE public.care_link_consents AS c
  SET status = 'expired'
  WHERE c.caregiver_id = v_uid
    AND c.receiver_id = v_invite.receiver_id
    AND c.status = 'pending'
    AND c.expires_at <= now();

  IF EXISTS (
    SELECT 1 FROM public.care_link_consents c
    WHERE c.caregiver_id = v_uid
      AND c.receiver_id = v_invite.receiver_id
      AND c.status = 'pending'
  ) THEN
    RETURN QUERY SELECT false, NULL::uuid, NULL::text, NULL::timestamptz,
      'A link request is already pending approval.'::text;
    RETURN;
  END IF;

  UPDATE public.care_link_invites AS i
  SET uses_count = i.uses_count + 1,
      status = CASE WHEN i.uses_count + 1 >= i.max_uses THEN 'redeemed' ELSE 'pending' END,
      redeemed_by = v_uid,
      redeemed_at = now()
  WHERE i.id = v_invite.id;

  INSERT INTO public.care_link_consents (
    invite_id,
    receiver_id,
    caregiver_id,
    status,
    expires_at
  )
  VALUES (
    v_invite.id,
    v_invite.receiver_id,
    v_uid,
    'pending',
    v_consent_expires
  )
  RETURNING id INTO v_consent_id;

  INSERT INTO public.care_link_redeem_attempts (caller_id, succeeded) VALUES (v_uid, true);

  RETURN QUERY SELECT true, v_consent_id, 'pending'::text, v_consent_expires, NULL::text;
END;
$$;

REVOKE ALL ON FUNCTION public.request_care_link_with_invite(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.request_care_link_with_invite(text) TO authenticated, service_role;
