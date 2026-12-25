-- ============================================================================
-- Reference SQL (NOT a migration — run manually in Supabase SQL Editor)
-- Project: vcjztyllikszcdmhthvy
-- Cost: $0 (uses free pg_cron + pg_net + Supabase Vault extensions)
-- ============================================================================

-- 1. Enable required extensions (safe if already enabled)
CREATE EXTENSION IF NOT EXISTS pg_cron;
CREATE EXTENSION IF NOT EXISTS pg_net;

-- 2. Store CRON_SECRET in Supabase Vault ONCE (replace placeholder!)
--    Never hardcode secrets directly inside cron.job commands.
-- SELECT vault.create_secret('<YOUR_CRON_SECRET>', 'cron_secret');
-- SELECT vault.create_secret('https://vcjztyllikszcdmhthvy.supabase.co/functions/v1/trigger-alarms', 'trigger_alarms_url');

-- 3. Smart 1-minute alarm dispatcher wrapper:
--    Checks EXISTS(...) on due/missed rows BEFORE invoking the Edge Function.
--    Eliminates ~40,000+ idle trigger-alarms invocations/month on Free Tier ($0)!
CREATE OR REPLACE FUNCTION public.invoke_trigger_alarms_if_due()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_has_work boolean := false;
  v_secret text;
  v_url text;
BEGIN
  SELECT (
    EXISTS (
      SELECT 1
      FROM public.alarm_instances a
      JOIN public.users u ON u.id = a.receiver_id
      WHERE a.status = 'scheduled'
        AND a.scheduled_time <= now()
        AND COALESCE(a.retry_count, 0) < 3
        AND (a.next_retry_at IS NULL OR a.next_retry_at <= now())
        AND COALESCE(a.last_error_code, '') <> 'UNREGISTERED'
        AND NULLIF(trim(u.fcm_token), '') IS NOT NULL
    )
    OR EXISTS (
      SELECT 1
      FROM public.alarm_instances a
      WHERE a.status = 'triggered'
        AND a.acknowledged_at IS NULL
        AND a.triggered_at <= now() - INTERVAL '3 minutes'
        AND COALESCE(a.retry_count, 0) < 3
        AND (a.next_retry_at IS NULL OR a.next_retry_at <= now())
        AND COALESCE(a.last_error_code, '') <> 'UNREGISTERED'
    )
  ) INTO v_has_work;

  IF NOT v_has_work THEN
    -- Keep dead-man-switch heartbeat fresh even during idle minutes so external
    -- uptime monitors can distinguish "healthy & idle" from "cron stopped".
    INSERT INTO public.cron_heartbeats (job_name, last_run_at, last_status, last_sent_count, last_failed_count)
    VALUES ('trigger-alarms', now(), 'idle', 0, 0)
    ON CONFLICT (job_name) DO UPDATE
      SET last_run_at = EXCLUDED.last_run_at,
          last_status = 'idle',
          last_sent_count = 0,
          last_failed_count = 0;
    RETURN;
  END IF;

  SELECT decrypted_secret INTO v_secret
  FROM vault.decrypted_secrets
  WHERE name = 'cron_secret'
  LIMIT 1;

  SELECT decrypted_secret INTO v_url
  FROM vault.decrypted_secrets
  WHERE name = 'trigger_alarms_url'
  LIMIT 1;

  IF v_secret IS NULL OR v_url IS NULL THEN
    RAISE WARNING 'invoke_trigger_alarms_if_due: Vault secret cron_secret or trigger_alarms_url missing';
    RETURN;
  END IF;

  PERFORM net.http_post(
    url := v_url,
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer ' || v_secret
    ),
    body := '{}'::jsonb,
    timeout_milliseconds := 10000
  );
END;
$$;

REVOKE ALL ON FUNCTION public.invoke_trigger_alarms_if_due() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.invoke_trigger_alarms_if_due() TO service_role;

-- 4. Register cron jobs (idempotent unschedule-then-schedule)
-- SELECT cron.unschedule('eldercare_trigger_alarms') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'eldercare_trigger_alarms');
-- SELECT cron.schedule('eldercare_trigger_alarms', '* * * * *', $$SELECT public.invoke_trigger_alarms_if_due();$$);

-- Daily upcoming dose materialization (03:00 UTC)
-- SELECT cron.unschedule('eldercare_materialize_doses') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'eldercare_materialize_doses');
-- SELECT cron.schedule('eldercare_materialize_doses', '0 3 * * *', $$SELECT public.materialize_upcoming_doses(48);$$);

-- Daily zero-cost retention cleanup (03:15 UTC; preserves user_consents >= 1 yr)
-- SELECT cron.unschedule('eldercare_cleanup_retention') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'eldercare_cleanup_retention');
-- SELECT cron.schedule('eldercare_cleanup_retention', '15 3 * * *', $$SELECT public.cleanup_old_eldercare_data();$$);

-- 5. Verify cron runs after 2 minutes:
-- SELECT jobid, jobname, schedule, active FROM cron.job ORDER BY jobid;
-- SELECT * FROM cron.job_run_details ORDER BY start_time DESC LIMIT 10;
-- SELECT * FROM public.cron_heartbeats;

-- ============================================================================
-- 6. OPTIONAL RPC SNIPPET FOR PHASE 6 (VERIFY health_vitals COLUMNS FIRST!)
--    Replaces 3 separate SELECT * queries in CaregiverDashboardController.fetchLatestVitals()
--    with 1 round-trip. Verify `user_id`, `type`, and `timestamp` columns exist live:
--
--    SELECT column_name, data_type FROM information_schema.columns
--    WHERE table_schema = 'public' AND table_name = 'health_vitals';
--
--    Once confirmed, run in SQL Editor:
-- ============================================================================
/*
CREATE OR REPLACE FUNCTION public.get_latest_vitals(p_receiver_id uuid)
RETURNS SETOF public.health_vitals
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT DISTINCT ON (hv.type) hv.*
  FROM public.health_vitals hv
  WHERE (
      (SELECT auth.uid()) = p_receiver_id
      OR public.is_linked_caregiver(p_receiver_id)
    )
    AND hv.user_id = p_receiver_id
    AND hv.type IN ('heart_rate', 'oxygen', 'fall_detected')
  ORDER BY hv.type, hv.timestamp DESC;
$$;

REVOKE ALL ON FUNCTION public.get_latest_vitals(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_latest_vitals(uuid) TO authenticated, service_role;
*/
