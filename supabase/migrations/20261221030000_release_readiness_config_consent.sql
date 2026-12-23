-- ============================================================================
-- Release Readiness Migration: App Config, Consent Audit & Cron Heartbeats
-- Covers: REL-09, REL-10 (DPDP audit log), REL-13 (heartbeat), REL-16 (forced update)
-- Idempotent and safe to run after 20261221000000, 20261221010000, 20261221020000.
-- ============================================================================

-- 1. Remote app configuration for forced updates & maintenance banners (REL-16)
CREATE TABLE IF NOT EXISTS public.app_config (
  id TEXT PRIMARY KEY DEFAULT 'android',
  min_supported_build INTEGER NOT NULL DEFAULT 1,
  latest_build INTEGER NOT NULL DEFAULT 1,
  maintenance_mode BOOLEAN NOT NULL DEFAULT FALSE,
  maintenance_message TEXT,
  privacy_policy_url TEXT NOT NULL DEFAULT 'https://eldercare.app/legal/privacy.html',
  data_deletion_url TEXT NOT NULL DEFAULT 'https://eldercare.app/legal/data-deletion.html',
  support_email TEXT NOT NULL DEFAULT 'work.kartikkumar@gmail.com',
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.app_config ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "app_config_public_read" ON public.app_config;
CREATE POLICY "app_config_public_read"
  ON public.app_config
  FOR SELECT
  TO anon, authenticated
  USING (TRUE);

INSERT INTO public.app_config (id, min_supported_build, latest_build, support_email)
VALUES ('android', 1, 1, 'work.kartikkumar@gmail.com')
ON CONFLICT (id) DO NOTHING;

-- 2. Append-only elder consent & pause/resume audit log (REL-09, REL-10)
CREATE TABLE IF NOT EXISTS public.user_consents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  purpose TEXT NOT NULL,
  notice_version TEXT NOT NULL,
  granted BOOLEAN NOT NULL,
  recorded_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_user_consents_user_recorded
  ON public.user_consents (user_id, recorded_at DESC);

ALTER TABLE public.user_consents ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "user_consents_owner_select" ON public.user_consents;
CREATE POLICY "user_consents_owner_select"
  ON public.user_consents
  FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

DROP POLICY IF EXISTS "user_consents_owner_insert" ON public.user_consents;
CREATE POLICY "user_consents_owner_insert"
  ON public.user_consents
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

-- 3. Service heartbeat table for dead-man-switch alerting (REL-13)
CREATE TABLE IF NOT EXISTS public.cron_heartbeats (
  job_name TEXT PRIMARY KEY,
  last_run_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  last_status TEXT NOT NULL DEFAULT 'ok',
  last_sent_count INTEGER NOT NULL DEFAULT 0,
  last_failed_count INTEGER NOT NULL DEFAULT 0
);

ALTER TABLE public.cron_heartbeats ENABLE ROW LEVEL SECURITY;
-- No anon/authenticated policies: service_role only.

COMMENT ON TABLE public.user_consents IS
  'Append-only DPDP/Play consent audit trail (grant, withdraw, sharing_paused, sharing_resumed). Retain >= 1 year as required by law.';
COMMENT ON TABLE public.app_config IS
  'Remote minimum-supported build number & maintenance mode kill-switch for forced updates.';
COMMENT ON TABLE public.cron_heartbeats IS
  'Dead-man-switch heartbeat updated by scheduled Edge Functions; monitor age > 3m.';
