-- ============================================================================
-- Migration: 20261225010000_single_active_device_guard.sql
-- Purpose: Minimal 1-to-1 active device lock per user account (Option 1).
--
-- Keeps existing 1:1 schema (users.fcm_token, device_status, device_alarm_health)
-- intact while preventing a superseded or logged-out device from overwriting or
-- wiping the active device's FCM token.
--
-- Idempotent and safe to run after 20261221000000..20261225000000.
-- ============================================================================

-- 1. Add nullable active-device tracking columns to public.users
ALTER TABLE IF EXISTS public.users
  ADD COLUMN IF NOT EXISTS active_device_id UUID,
  ADD COLUMN IF NOT EXISTS active_device_updated_at TIMESTAMPTZ;

-- 2. Claim the active device slot for the authenticated user on login/takeover
CREATE OR REPLACE FUNCTION public.claim_active_device(
  p_device_id UUID
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required'
      USING ERRCODE = '42501';
  END IF;

  IF p_device_id IS NULL THEN
    RAISE EXCEPTION 'device_id is required'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.users
     SET active_device_id = p_device_id,
         active_device_updated_at = now(),
         updated_at = now()
   WHERE id = v_uid;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'User profile not found'
      USING ERRCODE = 'P0002';
  END IF;

  RETURN p_device_id;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_active_device(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_active_device(UUID) TO authenticated, service_role;

-- 3. Release active device & FCM token ONLY if this device still owns the slot
--    (or active_device_id IS NULL for legacy backward compatibility).
CREATE OR REPLACE FUNCTION public.release_active_device_and_token(
  p_device_id UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_cleared INT := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required'
      USING ERRCODE = '42501';
  END IF;

  IF p_device_id IS NULL THEN
    RAISE EXCEPTION 'device_id is required'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.users
     SET fcm_token = NULL,
         active_device_id = NULL,
         active_device_updated_at = now(),
         updated_at = now()
   WHERE id = v_uid
     AND (active_device_id = p_device_id OR active_device_id IS NULL);

  GET DIAGNOSTICS v_cleared = ROW_COUNT;
  RETURN v_cleared > 0;
END;
$$;

REVOKE ALL ON FUNCTION public.release_active_device_and_token(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.release_active_device_and_token(UUID) TO authenticated, service_role;
