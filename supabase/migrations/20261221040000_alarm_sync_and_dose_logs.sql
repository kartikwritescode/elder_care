-- Migration: 20261221020000_alarm_sync_and_dose_logs.sql
-- Description:
--   1. Extend public.tasks with dosage, instructions, wall-clock local_time,
--      timezone_id, schedule_version, snooze limits, updated_at, and deleted_at.
--   2. Create canonical per-occurrence public.dose_logs table (strict RLS).
--   3. Create public.device_alarm_health table (strict RLS).
--   4. Create idempotent, monotonic public.record_dose_event(...) RPC.
--   5. Create public.materialize_upcoming_doses(...) RPC for pg_cron.

-- ============================================================================
-- 1. EXTEND public.tasks
-- ============================================================================
ALTER TABLE IF EXISTS public.tasks
  ADD COLUMN IF NOT EXISTS dosage TEXT,
  ADD COLUMN IF NOT EXISTS instructions TEXT,
  ADD COLUMN IF NOT EXISTS local_time TIME,
  ADD COLUMN IF NOT EXISTS timezone_id TEXT NOT NULL DEFAULT 'UTC',
  ADD COLUMN IF NOT EXISTS schedule_version BIGINT NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS max_snoozes SMALLINT NOT NULL DEFAULT 3,
  ADD COLUMN IF NOT EXISTS snooze_minutes SMALLINT NOT NULL DEFAULT 10,
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  ADD COLUMN IF NOT EXISTS deleted_at TIMESTAMPTZ;

CREATE OR REPLACE FUNCTION public.bump_task_schedule_version()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  NEW.schedule_version := COALESCE(OLD.schedule_version, 1) + 1;
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.tasks') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_bump_task_schedule_version ON public.tasks;
    CREATE TRIGGER trg_bump_task_schedule_version
      BEFORE UPDATE ON public.tasks
      FOR EACH ROW
      EXECUTE FUNCTION public.bump_task_schedule_version();
  END IF;
END $$;

-- ============================================================================
-- 2. CANONICAL DOSE LOGS TABLE
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.dose_logs (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  task_id BIGINT NOT NULL REFERENCES public.tasks(id) ON DELETE CASCADE,
  receiver_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  caregiver_id UUID REFERENCES public.users(id) ON DELETE SET NULL,
  scheduled_for TIMESTAMPTZ NOT NULL,
  local_date DATE NOT NULL,
  title_snapshot TEXT NOT NULL,
  dosage_snapshot TEXT,
  instructions_snapshot TEXT,
  status TEXT NOT NULL CHECK (status IN (
    'scheduled', 'ringing', 'snoozed', 'taken', 'dismissed', 'missed', 'skipped'
  )),
  snooze_count SMALLINT NOT NULL DEFAULT 0,
  snoozed_until TIMESTAMPTZ,
  ring_started_at TIMESTAMPTZ,
  acted_at TIMESTAMPTZ,
  escalated_at TIMESTAMPTZ,
  last_event_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  client_event_id UUID,
  UNIQUE (task_id, scheduled_for)
);

CREATE INDEX IF NOT EXISTS idx_dose_logs_receiver_date
  ON public.dose_logs (receiver_id, local_date DESC);

CREATE INDEX IF NOT EXISTS idx_dose_logs_escalation
  ON public.dose_logs (scheduled_for ASC)
  WHERE status IN ('scheduled', 'ringing', 'snoozed');

CREATE UNIQUE INDEX IF NOT EXISTS idx_dose_logs_client_event_id
  ON public.dose_logs (client_event_id)
  WHERE client_event_id IS NOT NULL;

ALTER TABLE public.dose_logs ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS dose_logs_select_own_or_linked ON public.dose_logs;
DROP POLICY IF EXISTS dose_logs_insert_own_or_linked ON public.dose_logs;
DROP POLICY IF EXISTS dose_logs_update_own_or_linked ON public.dose_logs;

CREATE POLICY dose_logs_select_own_or_linked
  ON public.dose_logs FOR SELECT TO authenticated
  USING (receiver_id = auth.uid() OR public.is_linked(receiver_id));

CREATE POLICY dose_logs_insert_own_or_linked
  ON public.dose_logs FOR INSERT TO authenticated
  WITH CHECK (receiver_id = auth.uid() OR public.is_linked(receiver_id));

CREATE POLICY dose_logs_update_own_or_linked
  ON public.dose_logs FOR UPDATE TO authenticated
  USING (receiver_id = auth.uid() OR public.is_linked(receiver_id))
  WITH CHECK (receiver_id = auth.uid() OR public.is_linked(receiver_id));

-- ============================================================================
-- 3. RECEIVER DEVICE ALARM HEALTH TABLE
-- ============================================================================
CREATE TABLE IF NOT EXISTS public.device_alarm_health (
  user_id UUID PRIMARY KEY REFERENCES public.users(id) ON DELETE CASCADE,
  exact_alarm_granted BOOLEAN NOT NULL DEFAULT false,
  full_screen_granted BOOLEAN NOT NULL DEFAULT false,
  notifications_granted BOOLEAN NOT NULL DEFAULT false,
  battery_opt_exempt BOOLEAN NOT NULL DEFAULT false,
  alarm_stream_volume INT NOT NULL DEFAULT 0,
  dnd_bypass_enabled BOOLEAN NOT NULL DEFAULT false,
  last_schedule_version BIGINT NOT NULL DEFAULT 0,
  last_synced_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.device_alarm_health ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS device_alarm_health_select ON public.device_alarm_health;
DROP POLICY IF EXISTS device_alarm_health_upsert_own ON public.device_alarm_health;
DROP POLICY IF EXISTS device_alarm_health_update_own ON public.device_alarm_health;

CREATE POLICY device_alarm_health_select
  ON public.device_alarm_health FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_linked(user_id));

CREATE POLICY device_alarm_health_upsert_own
  ON public.device_alarm_health FOR INSERT TO authenticated
  WITH CHECK (user_id = auth.uid());

CREATE POLICY device_alarm_health_update_own
  ON public.device_alarm_health FOR UPDATE TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

-- ============================================================================
-- 4. IDEMPOTENT MONOTONIC DOSE EVENT RPC
--    Precedence: taken(5) > dismissed/skipped(4) > missed(3) > snoozed(2) > ringing(1) > scheduled(0)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.record_dose_event(
  p_task_id BIGINT,
  p_scheduled_for TIMESTAMPTZ,
  p_local_date DATE,
  p_action TEXT,
  p_acted_at TIMESTAMPTZ DEFAULT now(),
  p_snooze_count INT DEFAULT 0,
  p_client_event_id UUID DEFAULT NULL,
  p_title_snapshot TEXT DEFAULT NULL
)
RETURNS public.dose_logs
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid UUID := auth.uid();
  v_task RECORD;
  v_caregiver_id UUID;
  v_row public.dose_logs;
  v_new_rank INT;
  v_old_rank INT;
  v_effective_status TEXT := lower(trim(COALESCE(p_action, '')));
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = '42501';
  END IF;

  IF v_effective_status NOT IN ('scheduled', 'ringing', 'snoozed', 'taken', 'dismissed', 'missed', 'skipped') THEN
    RAISE EXCEPTION 'Invalid dose action: %', p_action USING ERRCODE = '22023';
  END IF;

  -- Idempotency check by client_event_id (race-safe with unique_violation handler below)
  IF p_client_event_id IS NOT NULL THEN
    SELECT * INTO v_row FROM public.dose_logs WHERE client_event_id = p_client_event_id;
    IF FOUND THEN
      RETURN v_row;
    END IF;
  END IF;

  SELECT id, receiver_id, title, dosage, instructions, repeat_type, is_completed, completed_dates
    INTO v_task
    FROM public.tasks
   WHERE id = p_task_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Task not found' USING ERRCODE = 'P0002';
  END IF;

  IF v_task.receiver_id <> v_uid AND NOT public.is_linked(v_task.receiver_id) THEN
    RAISE EXCEPTION 'Forbidden' USING ERRCODE = '42501';
  END IF;

  SELECT caregiver_id INTO v_caregiver_id
    FROM public.care_links
   WHERE receiver_id = v_task.receiver_id
   LIMIT 1;

  v_new_rank := CASE v_effective_status
    WHEN 'taken' THEN 5
    WHEN 'dismissed' THEN 4
    WHEN 'skipped' THEN 4
    WHEN 'missed' THEN 3
    WHEN 'snoozed' THEN 2
    WHEN 'ringing' THEN 1
    ELSE 0
  END;

  SELECT * INTO v_row
    FROM public.dose_logs
   WHERE task_id = p_task_id
     AND scheduled_for = p_scheduled_for
   FOR UPDATE;

  IF FOUND THEN
    v_old_rank := CASE v_row.status
      WHEN 'taken' THEN 5
      WHEN 'dismissed' THEN 4
      WHEN 'skipped' THEN 4
      WHEN 'missed' THEN 3
      WHEN 'snoozed' THEN 2
      WHEN 'ringing' THEN 1
      ELSE 0
    END;

    IF v_new_rank >= v_old_rank THEN
      UPDATE public.dose_logs
         SET status = v_effective_status,
             snooze_count = GREATEST(snooze_count, COALESCE(p_snooze_count, 0)),
             snoozed_until = CASE WHEN v_effective_status = 'snoozed' THEN p_acted_at + interval '10 minutes' ELSE snoozed_until END,
             acted_at = CASE WHEN v_effective_status IN ('taken', 'dismissed', 'skipped') THEN p_acted_at ELSE acted_at END,
             last_event_at = now(),
             client_event_id = COALESCE(p_client_event_id, client_event_id)
       WHERE id = v_row.id
       RETURNING * INTO v_row;
    END IF;
  ELSE
    BEGIN
      INSERT INTO public.dose_logs (
        task_id, receiver_id, caregiver_id, scheduled_for, local_date,
        title_snapshot, dosage_snapshot, instructions_snapshot,
        status, snooze_count, snoozed_until, acted_at, last_event_at, client_event_id
      ) VALUES (
        v_task.id,
        v_task.receiver_id,
        v_caregiver_id,
        p_scheduled_for,
        COALESCE(p_local_date, (p_scheduled_for AT TIME ZONE 'UTC')::DATE),
        COALESCE(NULLIF(trim(p_title_snapshot), ''), v_task.title),
        v_task.dosage,
        v_task.instructions,
        v_effective_status,
        COALESCE(p_snooze_count, 0),
        CASE WHEN v_effective_status = 'snoozed' THEN p_acted_at + interval '10 minutes' ELSE NULL END,
        CASE WHEN v_effective_status IN ('taken', 'dismissed', 'skipped') THEN p_acted_at ELSE NULL END,
        now(),
        p_client_event_id
      )
      RETURNING * INTO v_row;
    EXCEPTION WHEN unique_violation THEN
      IF p_client_event_id IS NOT NULL THEN
        SELECT * INTO v_row FROM public.dose_logs WHERE client_event_id = p_client_event_id;
        IF FOUND THEN
          RETURN v_row;
        END IF;
      END IF;
      SELECT * INTO v_row
        FROM public.dose_logs
       WHERE task_id = p_task_id
         AND scheduled_for = p_scheduled_for;
      IF FOUND THEN
        RETURN v_row;
      END IF;
      RAISE;
    END;
  END IF;

  -- Keep legacy tasks.completed_dates / is_completed synchronized atomically.
  IF v_effective_status = 'taken' THEN
    IF v_task.repeat_type = 'none' THEN
      UPDATE public.tasks SET is_completed = true WHERE id = p_task_id;
    ELSE
      UPDATE public.tasks
         SET completed_dates = CASE
               WHEN NOT (COALESCE(completed_dates, '{}'::TEXT[]) @> ARRAY[p_local_date::TEXT])
                 THEN array_append(COALESCE(completed_dates, '{}'::TEXT[]), p_local_date::TEXT)
               ELSE completed_dates
             END
       WHERE id = p_task_id;
    END IF;
  END IF;

  RETURN v_row;
END;
$$;

REVOKE ALL ON FUNCTION public.record_dose_event(BIGINT, TIMESTAMPTZ, DATE, TEXT, TIMESTAMPTZ, INT, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_dose_event(BIGINT, TIMESTAMPTZ, DATE, TEXT, TIMESTAMPTZ, INT, UUID, TEXT) TO authenticated, service_role;

-- Companion status-reporting wrapper so clients can distinguish a newly
-- inserted/advanced event from a duplicate client_event_id replay before
-- sending caregiver FCM notifications.
CREATE OR REPLACE FUNCTION public.record_dose_event_with_status(
  p_task_id BIGINT,
  p_scheduled_for TIMESTAMPTZ,
  p_local_date DATE,
  p_action TEXT,
  p_acted_at TIMESTAMPTZ DEFAULT now(),
  p_snooze_count INT DEFAULT 0,
  p_client_event_id UUID DEFAULT NULL,
  p_title_snapshot TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_already_exists BOOLEAN := false;
  v_row public.dose_logs;
BEGIN
  IF p_client_event_id IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1 FROM public.dose_logs WHERE client_event_id = p_client_event_id
    ) INTO v_already_exists;
  END IF;

  v_row := public.record_dose_event(
    p_task_id,
    p_scheduled_for,
    p_local_date,
    p_action,
    p_acted_at,
    p_snooze_count,
    p_client_event_id,
    p_title_snapshot
  );

  RETURN jsonb_build_object(
    'dose_log', to_jsonb(v_row),
    'inserted', NOT v_already_exists,
    'duplicate', v_already_exists
  );
END;
$$;

REVOKE ALL ON FUNCTION public.record_dose_event_with_status(BIGINT, TIMESTAMPTZ, DATE, TEXT, TIMESTAMPTZ, INT, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_dose_event_with_status(BIGINT, TIMESTAMPTZ, DATE, TEXT, TIMESTAMPTZ, INT, UUID, TEXT) TO authenticated, service_role;

-- ============================================================================
-- 5. MATERIALIZE UPCOMING DOSES RPC (for pg_cron every 5-15 min)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.materialize_upcoming_doses(
  p_horizon_hours INT DEFAULT 48
)
RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_task RECORD;
  v_day DATE;
  v_start_day DATE;
  v_end_day DATE;
  v_local_ts TIMESTAMPTZ;
  v_dow TEXT;
  v_inserted INT := 0;
  v_caregiver_id UUID;
BEGIN
  FOR v_task IN
    SELECT * FROM public.tasks
     WHERE alarm_enabled = true
       AND deleted_at IS NULL
       AND (repeat_type <> 'none' OR is_completed = false)
       AND datetime IS NOT NULL
  LOOP
    SELECT caregiver_id INTO v_caregiver_id
      FROM public.care_links
     WHERE receiver_id = v_task.receiver_id
     LIMIT 1;

    v_start_day := (now() AT TIME ZONE COALESCE(NULLIF(v_task.timezone_id, ''), 'UTC'))::DATE;
    v_end_day := ((now() + make_interval(hours => GREATEST(1, LEAST(p_horizon_hours, 168))))
                  AT TIME ZONE COALESCE(NULLIF(v_task.timezone_id, ''), 'UTC'))::DATE;

    FOR v_day IN SELECT generate_series(v_start_day, v_end_day, interval '1 day')::DATE LOOP
      IF v_day < (v_task.datetime AT TIME ZONE COALESCE(NULLIF(v_task.timezone_id, ''), 'UTC'))::DATE THEN
        CONTINUE;
      END IF;

      v_dow := lower(to_char(v_day, 'Dy'));
      IF (v_task.repeat_type = 'none' AND v_day = (v_task.datetime AT TIME ZONE COALESCE(NULLIF(v_task.timezone_id, ''), 'UTC'))::DATE)
         OR (v_task.repeat_type = 'tomorrow' AND v_day <= (v_task.datetime AT TIME ZONE COALESCE(NULLIF(v_task.timezone_id, ''), 'UTC'))::DATE + 1)
         OR (v_task.repeat_type = 'daily')
         OR (v_task.repeat_type = 'weekly' AND EXTRACT(DOW FROM v_day) = EXTRACT(DOW FROM (v_task.datetime AT TIME ZONE COALESCE(NULLIF(v_task.timezone_id, ''), 'UTC'))))
         OR (v_task.repeat_type = 'custom' AND EXISTS (
              SELECT 1 FROM unnest(COALESCE(v_task.repeat_days, '{}'::TEXT[])) d
               WHERE lower(trim(d)) = v_dow
            ))
      THEN
        v_local_ts := (
          v_day::TIMESTAMP + COALESCE(
            v_task.local_time,
            (v_task.datetime AT TIME ZONE COALESCE(NULLIF(v_task.timezone_id, ''), 'UTC'))::TIME
          )
        ) AT TIME ZONE COALESCE(NULLIF(v_task.timezone_id, ''), 'UTC');

        INSERT INTO public.dose_logs (
          task_id, receiver_id, caregiver_id, scheduled_for, local_date,
          title_snapshot, dosage_snapshot, instructions_snapshot, status
        ) VALUES (
          v_task.id, v_task.receiver_id, v_caregiver_id, v_local_ts, v_day,
          v_task.title, v_task.dosage, v_task.instructions, 'scheduled'
        )
        ON CONFLICT (task_id, scheduled_for) DO NOTHING;

        IF FOUND THEN
          v_inserted := v_inserted + 1;
        END IF;
      END IF;
    END LOOP;
  END LOOP;

  RETURN v_inserted;
END;
$$;

REVOKE ALL ON FUNCTION public.materialize_upcoming_doses(INT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.materialize_upcoming_doses(INT) TO service_role;

ANALYZE public.tasks;
ANALYZE public.dose_logs;
ANALYZE public.device_alarm_health;
