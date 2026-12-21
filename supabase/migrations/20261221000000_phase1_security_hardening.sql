-- Migration: 20261221000000_phase1_security_hardening.sql
-- Phase 1 Security Remediation: EL-003, EL-004, EL-014
--   1. Replace permissive care_connections_authenticated_policy with strict owner RLS
--   2. Add UNIQUE and FK integrity constraints (care_links, users, alarm_instances, care_connections)
--   3. Add atomic alarm claim RPCs using FOR UPDATE SKIP LOCKED (service_role only)
--   4. Add one-time server-guarded role assignment RPC + role mutation guard trigger
--   5. Add CSPRNG expiring Care ID invite + receiver consent linking tables & RPCs

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ============================================================================
-- 1. STRICT RLS ON public.care_connections (EL-003)
--    Replaces `auth.uid() IS NOT NULL` with strict caregiver/receiver ownership.
-- ============================================================================
DO $$
BEGIN
  IF to_regclass('public.care_connections') IS NOT NULL THEN
    ALTER TABLE public.care_connections ENABLE ROW LEVEL SECURITY;

    DROP POLICY IF EXISTS care_connections_authenticated_policy ON public.care_connections;
    DROP POLICY IF EXISTS care_connections_select_own ON public.care_connections;
    DROP POLICY IF EXISTS care_connections_insert_own ON public.care_connections;
    DROP POLICY IF EXISTS care_connections_update_own ON public.care_connections;
    DROP POLICY IF EXISTS care_connections_delete_own ON public.care_connections;

    CREATE POLICY care_connections_select_own
      ON public.care_connections
      FOR SELECT
      TO authenticated
      USING (auth.uid() = caregiver_id OR auth.uid() = receiver_id);

    CREATE POLICY care_connections_insert_own
      ON public.care_connections
      FOR INSERT
      TO authenticated
      WITH CHECK (
        (auth.uid() = caregiver_id OR auth.uid() = receiver_id)
        AND caregiver_id <> receiver_id
      );

    CREATE POLICY care_connections_update_own
      ON public.care_connections
      FOR UPDATE
      TO authenticated
      USING (auth.uid() = caregiver_id OR auth.uid() = receiver_id)
      WITH CHECK (
        (auth.uid() = caregiver_id OR auth.uid() = receiver_id)
        AND caregiver_id <> receiver_id
      );

    CREATE POLICY care_connections_delete_own
      ON public.care_connections
      FOR DELETE
      TO authenticated
      USING (auth.uid() = caregiver_id OR auth.uid() = receiver_id);
  END IF;
END $$;

-- ============================================================================
-- 2. UNIQUENESS, CHECK & FOREIGN KEY CONSTRAINTS (EL-003 / EL-004)
--    FKs are added NOT VALID first so migrations don't fail on legacy orphans;
--    validate them after auditing orphans (see SECURITY_REMEDIATION_PHASE1.md).
-- ============================================================================
DO $$
BEGIN
  -- public.care_links constraints
  IF to_regclass('public.care_links') IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint
      WHERE conname = 'care_links_caregiver_receiver_unique'
        AND conrelid = 'public.care_links'::regclass
    ) THEN
      ALTER TABLE public.care_links
        ADD CONSTRAINT care_links_caregiver_receiver_unique
        UNIQUE (caregiver_id, receiver_id);
    END IF;

    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint
      WHERE conname = 'care_links_no_self_link'
        AND conrelid = 'public.care_links'::regclass
    ) THEN
      ALTER TABLE public.care_links
        ADD CONSTRAINT care_links_no_self_link
        CHECK (caregiver_id <> receiver_id) NOT VALID;
    END IF;

    IF to_regclass('public.users') IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'care_links_caregiver_id_fkey'
          AND conrelid = 'public.care_links'::regclass
      ) THEN
        ALTER TABLE public.care_links
          ADD CONSTRAINT care_links_caregiver_id_fkey
          FOREIGN KEY (caregiver_id) REFERENCES public.users(id)
          ON DELETE CASCADE NOT VALID;
      END IF;

      IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'care_links_receiver_id_fkey'
          AND conrelid = 'public.care_links'::regclass
      ) THEN
        ALTER TABLE public.care_links
          ADD CONSTRAINT care_links_receiver_id_fkey
          FOREIGN KEY (receiver_id) REFERENCES public.users(id)
          ON DELETE CASCADE NOT VALID;
      END IF;
    END IF;
  END IF;

  -- public.users constraints
  IF to_regclass('public.users') IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint
      WHERE conname = 'users_care_id_unique'
        AND conrelid = 'public.users'::regclass
    ) THEN
      ALTER TABLE public.users
        ADD CONSTRAINT users_care_id_unique
        UNIQUE (care_id);
    END IF;
  END IF;

  -- public.alarm_instances foreign keys
  IF to_regclass('public.alarm_instances') IS NOT NULL
     AND to_regclass('public.users') IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint
      WHERE conname = 'alarm_instances_receiver_id_fkey'
        AND conrelid = 'public.alarm_instances'::regclass
    ) THEN
      ALTER TABLE public.alarm_instances
        ADD CONSTRAINT alarm_instances_receiver_id_fkey
        FOREIGN KEY (receiver_id) REFERENCES public.users(id)
        ON DELETE CASCADE NOT VALID;
    END IF;

    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint
      WHERE conname = 'alarm_instances_caregiver_id_fkey'
        AND conrelid = 'public.alarm_instances'::regclass
    ) THEN
      ALTER TABLE public.alarm_instances
        ADD CONSTRAINT alarm_instances_caregiver_id_fkey
        FOREIGN KEY (caregiver_id) REFERENCES public.users(id)
        ON DELETE SET NULL NOT VALID;
    END IF;
  END IF;

  -- public.care_connections constraints (if table exists)
  IF to_regclass('public.care_connections') IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint
      WHERE conname = 'care_connections_caregiver_receiver_unique'
        AND conrelid = 'public.care_connections'::regclass
    ) THEN
      ALTER TABLE public.care_connections
        ADD CONSTRAINT care_connections_caregiver_receiver_unique
        UNIQUE (caregiver_id, receiver_id);
    END IF;

    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint
      WHERE conname = 'care_connections_no_self_link'
        AND conrelid = 'public.care_connections'::regclass
    ) THEN
      ALTER TABLE public.care_connections
        ADD CONSTRAINT care_connections_no_self_link
        CHECK (caregiver_id <> receiver_id) NOT VALID;
    END IF;

    IF to_regclass('public.users') IS NOT NULL THEN
      IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'care_connections_caregiver_id_fkey'
          AND conrelid = 'public.care_connections'::regclass
      ) THEN
        ALTER TABLE public.care_connections
          ADD CONSTRAINT care_connections_caregiver_id_fkey
          FOREIGN KEY (caregiver_id) REFERENCES public.users(id)
          ON DELETE CASCADE NOT VALID;
      END IF;

      IF NOT EXISTS (
        SELECT 1 FROM pg_constraint
        WHERE conname = 'care_connections_receiver_id_fkey'
          AND conrelid = 'public.care_connections'::regclass
      ) THEN
        ALTER TABLE public.care_connections
          ADD CONSTRAINT care_connections_receiver_id_fkey
          FOREIGN KEY (receiver_id) REFERENCES public.users(id)
          ON DELETE CASCADE NOT VALID;
      END IF;
    END IF;
  END IF;
END $$;

-- ============================================================================
-- 3. ATOMIC ALARM CLAIMING RPCS WITH FOR UPDATE SKIP LOCKED (EL-004)
--    Executable ONLY by service_role (called from trigger-alarms Edge Function).
-- ============================================================================
CREATE OR REPLACE FUNCTION public.claim_due_alarms(
  p_batch_size INT DEFAULT 100
)
RETURNS TABLE (
  id TEXT,
  title TEXT,
  receiver_id UUID,
  caregiver_id UUID,
  receiver_fcm_token TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_limit INT := LEAST(GREATEST(COALESCE(p_batch_size, 100), 1), 500);
  v_now TIMESTAMPTZ := now();
BEGIN
  RETURN QUERY
  WITH claimed AS (
    SELECT a.id
    FROM public.alarm_instances a
    WHERE a.status = 'scheduled'
      AND a.scheduled_time <= v_now
    ORDER BY a.scheduled_time ASC
    LIMIT v_limit
    FOR UPDATE SKIP LOCKED
  ),
  updated AS (
    UPDATE public.alarm_instances a
    SET status = 'triggered',
        triggered_at = v_now,
        updated_at = v_now
    FROM claimed c
    WHERE a.id = c.id
    RETURNING a.id, a.title, a.receiver_id, a.caregiver_id
  )
  SELECT
    u.id::TEXT,
    u.title,
    u.receiver_id,
    u.caregiver_id,
    usr.fcm_token
  FROM updated u
  LEFT JOIN public.users usr ON usr.id = u.receiver_id;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_due_alarms(INT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_due_alarms(INT) TO service_role;

CREATE OR REPLACE FUNCTION public.claim_missed_alarms(
  p_batch_size INT DEFAULT 100,
  p_grace_interval INTERVAL DEFAULT INTERVAL '3 minutes'
)
RETURNS TABLE (
  id TEXT,
  title TEXT,
  receiver_id UUID,
  caregiver_id UUID,
  caregiver_fcm_token TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_limit INT := LEAST(GREATEST(COALESCE(p_batch_size, 100), 1), 500);
  v_grace INTERVAL := GREATEST(COALESCE(p_grace_interval, INTERVAL '3 minutes'), INTERVAL '1 minute');
  v_now TIMESTAMPTZ := now();
  v_threshold TIMESTAMPTZ := v_now - v_grace;
BEGIN
  RETURN QUERY
  WITH claimed AS (
    SELECT a.id
    FROM public.alarm_instances a
    WHERE a.status = 'triggered'
      AND a.acknowledged_at IS NULL
      AND a.triggered_at <= v_threshold
    ORDER BY a.triggered_at ASC
    LIMIT v_limit
    FOR UPDATE SKIP LOCKED
  ),
  updated AS (
    UPDATE public.alarm_instances a
    SET status = 'missed',
        escalated_at = v_now,
        updated_at = v_now
    FROM claimed c
    WHERE a.id = c.id
    RETURNING a.id, a.title, a.receiver_id, a.caregiver_id
  )
  SELECT
    u.id::TEXT,
    u.title,
    u.receiver_id,
    u.caregiver_id,
    usr.fcm_token
  FROM updated u
  LEFT JOIN public.users usr ON usr.id = u.caregiver_id;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_missed_alarms(INT, INTERVAL) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_missed_alarms(INT, INTERVAL) TO service_role;

-- ============================================================================
-- 4. ONE-TIME SERVER-GUARDED ROLE ASSIGNMENT (EL-014)
--    Allows authenticated users to set their role ONCE (NULL -> caregiver|receiver)
--    and blocks subsequent client-side role mutation via trigger.
-- ============================================================================
CREATE OR REPLACE FUNCTION public.prevent_user_role_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF OLD.role IS NOT DISTINCT FROM NEW.role THEN
    RETURN NEW;
  END IF;

  -- Allow trusted backend/admin contexts (service_role or direct SQL session without JWT claims)
  IF COALESCE(auth.role(), '') = 'service_role'
     OR current_setting('request.jwt.claims', true) IS NULL THEN
    RETURN NEW;
  END IF;

  -- Allow the one-time assign_user_role RPC transaction flag
  IF OLD.role IS NULL
     AND NEW.role IN ('caregiver', 'receiver')
     AND current_setting('app.allow_role_assign', true) = 'on' THEN
    RETURN NEW;
  END IF;

  RAISE EXCEPTION 'User role cannot be modified directly'
    USING ERRCODE = '42501';
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.users') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_prevent_user_role_mutation ON public.users;
    CREATE TRIGGER trg_prevent_user_role_mutation
      BEFORE UPDATE OF role ON public.users
      FOR EACH ROW
      EXECUTE FUNCTION public.prevent_user_role_mutation();
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.assign_user_role(
  p_role TEXT
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_existing_role TEXT;
  v_normalized TEXT := lower(trim(COALESCE(p_role, '')));
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required'
      USING ERRCODE = '42501';
  END IF;

  IF v_normalized NOT IN ('caregiver', 'receiver') THEN
    RAISE EXCEPTION 'Invalid role. Allowed values: caregiver, receiver'
      USING ERRCODE = '22023';
  END IF;

  SELECT role INTO v_existing_role
  FROM public.users
  WHERE id = v_uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'User profile not found'
      USING ERRCODE = 'P0002';
  END IF;

  IF v_existing_role IS NOT NULL THEN
    RAISE EXCEPTION 'Role has already been assigned and cannot be changed'
      USING ERRCODE = '42501';
  END IF;

  PERFORM set_config('app.allow_role_assign', 'on', true);

  UPDATE public.users
  SET role = v_normalized
  WHERE id = v_uid
    AND role IS NULL;

  RETURN v_normalized;
END;
$$;

REVOKE ALL ON FUNCTION public.assign_user_role(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.assign_user_role(TEXT) TO authenticated, service_role;

-- ============================================================================
-- 5. CSPRNG EXPIRING CARE ID INVITE & CONSENT LINKING (EL-014)
--    Replaces static enumerable 6-digit Care IDs with hashed, expiring,
--    rate-limited CSPRNG invite codes plus explicit receiver consent.
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.care_link_invites (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  receiver_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  code_hash TEXT NOT NULL UNIQUE,
  expires_at TIMESTAMPTZ NOT NULL,
  max_uses INT NOT NULL DEFAULT 1 CHECK (max_uses BETWEEN 1 AND 5),
  uses_count INT NOT NULL DEFAULT 0 CHECK (uses_count >= 0),
  status TEXT NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'redeemed', 'revoked', 'expired')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  redeemed_by UUID REFERENCES public.users(id) ON DELETE SET NULL,
  redeemed_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_care_link_invites_receiver_active
  ON public.care_link_invites (receiver_id, expires_at DESC)
  WHERE status = 'pending';

ALTER TABLE public.care_link_invites ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS care_link_invites_receiver_select ON public.care_link_invites;
CREATE POLICY care_link_invites_receiver_select
  ON public.care_link_invites
  FOR SELECT
  TO authenticated
  USING (auth.uid() = receiver_id);

CREATE TABLE IF NOT EXISTS public.care_link_consents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  invite_id UUID NOT NULL REFERENCES public.care_link_invites(id) ON DELETE CASCADE,
  receiver_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  caregiver_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  status TEXT NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending', 'approved', 'rejected', 'expired')),
  expires_at TIMESTAMPTZ NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  responded_at TIMESTAMPTZ,
  CHECK (caregiver_id <> receiver_id)
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_care_link_consents_pending_pair
  ON public.care_link_consents (caregiver_id, receiver_id)
  WHERE status = 'pending';

CREATE INDEX IF NOT EXISTS idx_care_link_consents_receiver_pending
  ON public.care_link_consents (receiver_id, expires_at DESC)
  WHERE status = 'pending';

ALTER TABLE public.care_link_consents ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS care_link_consents_select_parties ON public.care_link_consents;
CREATE POLICY care_link_consents_select_parties
  ON public.care_link_consents
  FOR SELECT
  TO authenticated
  USING (auth.uid() = receiver_id OR auth.uid() = caregiver_id);

CREATE TABLE IF NOT EXISTS public.care_link_redeem_attempts (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  caller_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  succeeded BOOLEAN NOT NULL DEFAULT false,
  attempted_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_care_link_redeem_attempts_caller_time
  ON public.care_link_redeem_attempts (caller_id, attempted_at DESC);

ALTER TABLE public.care_link_redeem_attempts ENABLE ROW LEVEL SECURITY;

-- Receiver generates a single-use (or up to 5 uses) CSPRNG expiring invite code.
-- Plaintext code is returned ONCE to the receiver; only SHA-256 hash is persisted.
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

  SELECT role INTO v_role FROM public.users WHERE id = v_uid;
  IF v_role IS DISTINCT FROM 'receiver' THEN
    RAISE EXCEPTION 'Only care receivers can create care link invites'
      USING ERRCODE = '42501';
  END IF;

  -- Mark expired pending invites first
  UPDATE public.care_link_invites
  SET status = 'expired'
  WHERE receiver_id = v_uid
    AND status = 'pending'
    AND expires_at <= now();

  SELECT count(*) INTO v_active_count
  FROM public.care_link_invites
  WHERE receiver_id = v_uid
    AND status = 'pending'
    AND expires_at > now();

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

-- Caregiver redeems a CSPRNG invite code to create a pending consent request
-- awaiting explicit receiver approval. Returns ok=false on invalid/expired codes
-- so failed attempt logs commit instead of rolling back.
CREATE OR REPLACE FUNCTION public.request_care_link_with_invite(
  p_code TEXT
)
RETURNS TABLE (
  ok BOOLEAN,
  consent_id UUID,
  receiver_id UUID,
  status TEXT,
  expires_at TIMESTAMPTZ,
  error_message TEXT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_role TEXT;
  v_failed_recent INT;
  v_normalized TEXT := upper(regexp_replace(COALESCE(p_code, ''), '[^A-Za-z0-9]', '', 'g'));
  v_hash TEXT;
  v_invite public.care_link_invites%ROWTYPE;
  v_consent_id UUID;
  v_consent_expires TIMESTAMPTZ := now() + INTERVAL '24 hours';
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required'
      USING ERRCODE = '42501';
  END IF;

  SELECT role INTO v_role FROM public.users WHERE id = v_uid;
  IF v_role IS DISTINCT FROM 'caregiver' THEN
    RAISE EXCEPTION 'Only caregivers can redeem care link invites'
      USING ERRCODE = '42501';
  END IF;

  SELECT count(*) INTO v_failed_recent
  FROM public.care_link_redeem_attempts
  WHERE caller_id = v_uid
    AND succeeded = false
    AND attempted_at >= now() - INTERVAL '15 minutes';

  IF v_failed_recent >= 10 THEN
    RETURN QUERY SELECT false, NULL::UUID, NULL::UUID, NULL::TEXT, NULL::TIMESTAMPTZ,
      'Too many failed attempts. Please try again later.'::TEXT;
    RETURN;
  END IF;

  IF length(v_normalized) <> 12 THEN
    INSERT INTO public.care_link_redeem_attempts (caller_id, succeeded) VALUES (v_uid, false);
    RETURN QUERY SELECT false, NULL::UUID, NULL::UUID, NULL::TEXT, NULL::TIMESTAMPTZ,
      'Invalid invite code.'::TEXT;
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
      UPDATE public.care_link_invites SET status = 'expired' WHERE id = v_invite.id;
    END IF;
    INSERT INTO public.care_link_redeem_attempts (caller_id, succeeded) VALUES (v_uid, false);
    RETURN QUERY SELECT false, NULL::UUID, NULL::UUID, NULL::TEXT, NULL::TIMESTAMPTZ,
      'Invalid or expired invite code.'::TEXT;
    RETURN;
  END IF;

  IF v_invite.receiver_id = v_uid THEN
    INSERT INTO public.care_link_redeem_attempts (caller_id, succeeded) VALUES (v_uid, false);
    RETURN QUERY SELECT false, NULL::UUID, NULL::UUID, NULL::TEXT, NULL::TIMESTAMPTZ,
      'You cannot link to yourself.'::TEXT;
    RETURN;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.care_links cl
    WHERE cl.caregiver_id = v_uid AND cl.receiver_id = v_invite.receiver_id
  ) THEN
    RETURN QUERY SELECT false, NULL::UUID, NULL::UUID, NULL::TEXT, NULL::TIMESTAMPTZ,
      'You are already linked with this care receiver.'::TEXT;
    RETURN;
  END IF;

  -- Expire stale pending consent for this pair before inserting
  UPDATE public.care_link_consents
  SET status = 'expired'
  WHERE caregiver_id = v_uid
    AND receiver_id = v_invite.receiver_id
    AND status = 'pending'
    AND expires_at <= now();

  IF EXISTS (
    SELECT 1 FROM public.care_link_consents c
    WHERE c.caregiver_id = v_uid
      AND c.receiver_id = v_invite.receiver_id
      AND c.status = 'pending'
  ) THEN
    RETURN QUERY SELECT false, NULL::UUID, NULL::UUID, NULL::TEXT, NULL::TIMESTAMPTZ,
      'A link request is already pending approval.'::TEXT;
    RETURN;
  END IF;

  UPDATE public.care_link_invites
  SET uses_count = uses_count + 1,
      status = CASE WHEN uses_count + 1 >= max_uses THEN 'redeemed' ELSE 'pending' END,
      redeemed_by = v_uid,
      redeemed_at = now()
  WHERE id = v_invite.id;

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

  RETURN QUERY SELECT true, v_consent_id, v_invite.receiver_id, 'pending'::TEXT, v_consent_expires, NULL::TEXT;
END;
$$;

REVOKE ALL ON FUNCTION public.request_care_link_with_invite(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.request_care_link_with_invite(TEXT) TO authenticated, service_role;

-- Receiver explicitly approves or rejects a pending caregiver link consent request.
CREATE OR REPLACE FUNCTION public.respond_care_link_consent(
  p_consent_id UUID,
  p_approve BOOLEAN
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_consent public.care_link_consents%ROWTYPE;
  v_new_status TEXT;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_consent
  FROM public.care_link_consents
  WHERE id = p_consent_id
  FOR UPDATE;

  IF NOT FOUND OR v_consent.receiver_id <> v_uid THEN
    RAISE EXCEPTION 'Consent request not found'
      USING ERRCODE = '42501';
  END IF;

  IF v_consent.status <> 'pending' THEN
    RAISE EXCEPTION 'Consent request has already been handled'
      USING ERRCODE = '55000';
  END IF;

  IF v_consent.expires_at <= now() THEN
    UPDATE public.care_link_consents
    SET status = 'expired', responded_at = now()
    WHERE id = v_consent.id;
    RAISE EXCEPTION 'Consent request has expired'
      USING ERRCODE = '55000';
  END IF;

  v_new_status := CASE WHEN COALESCE(p_approve, false) THEN 'approved' ELSE 'rejected' END;

  UPDATE public.care_link_consents
  SET status = v_new_status, responded_at = now()
  WHERE id = v_consent.id;

  IF v_new_status = 'approved' THEN
    INSERT INTO public.care_links (caregiver_id, receiver_id)
    VALUES (v_consent.caregiver_id, v_consent.receiver_id)
    ON CONFLICT (caregiver_id, receiver_id) DO NOTHING;
  END IF;

  RETURN v_new_status;
END;
$$;

REVOKE ALL ON FUNCTION public.respond_care_link_consent(UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.respond_care_link_consent(UUID, BOOLEAN) TO authenticated, service_role;

-- Receiver revokes an active unused invite before expiry.
CREATE OR REPLACE FUNCTION public.revoke_care_link_invite(
  p_invite_id UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_updated INT;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.care_link_invites
  SET status = 'revoked'
  WHERE id = p_invite_id
    AND receiver_id = v_uid
    AND status = 'pending';

  GET DIAGNOSTICS v_updated = ROW_COUNT;
  RETURN v_updated > 0;
END;
$$;

REVOKE ALL ON FUNCTION public.revoke_care_link_invite(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.revoke_care_link_invite(UUID) TO authenticated, service_role;
