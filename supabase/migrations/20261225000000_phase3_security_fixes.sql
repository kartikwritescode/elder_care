-- ============================================================================
-- Migration: 20261225000000_phase3_security_fixes.sql
-- Phase 3 Security Hardening (idempotent, zero extra infrastructure cost)
--
-- Fixes confirmed code-audit vulnerabilities (run AFTER 20261221000000..20261223010000):
--   - V-02: record_dose_event / record_dose_event_with_status check authz BEFORE
--           client_event_id lookup (closes cross-user IDOR), switch to directional
--           is_linked_caregiver(), clamp snooze_count, honor tasks.snooze_minutes.
--   - V-04: claim_missed_alarms enforces active care_links join so revoked
--           caregivers never receive missed-dose push tokens.
--   - V-05: care_links AFTER DELETE trigger clears stale caregiver_id references,
--           expires pending consents, and removes direct chat_members rows.
--   - V-07: messages BEFORE UPDATE trigger restricts client edits to is_seen only.
--   - V-08: dose_logs & device_alarm_health switch to directional
--           is_linked_caregiver() and add owner/task immutability triggers.
--   - V-10: alarm_instances.retry_count + release_failed_alarm max-3 retry cap.
--   - V-15: Revoke authenticated EXECUTE on 2-arg is_linked(uuid, uuid) oracle.
--   - V-19: Index care_link_redeem_attempts(attempted_at) for fast 7-day pruning.
--   - Strict UUID regex on realtime.messages + INVOKER location overwrite trigger.
--
-- NOTE: Review and apply via Supabase Dashboard SQL Editor or `supabase db push`
--       from a network allowing outbound Postgres TCP (5432/6543).
-- ============================================================================

-- 0. Ensure directional helper exists (live DB probe on 2026-12-25 returned 404
--    for public.is_linked_caregiver(uuid), indicating an older Phase 2 apply).
CREATE OR REPLACE FUNCTION public.is_linked_caregiver(target_receiver_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1
    FROM public.care_links cl
    WHERE cl.caregiver_id = auth.uid()
      AND cl.receiver_id = target_receiver_id
  );
$$;

REVOKE ALL ON FUNCTION public.is_linked_caregiver(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_linked_caregiver(uuid) TO authenticated, service_role;

-- 1. V-10: Bounded retry counter on alarm_instances for trigger-alarms
DO $$
BEGIN
  IF to_regclass('public.alarm_instances') IS NOT NULL THEN
    ALTER TABLE public.alarm_instances
      ADD COLUMN IF NOT EXISTS retry_count INT NOT NULL DEFAULT 0;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.release_failed_alarm(
  p_alarm_id text,
  p_kind text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF p_kind = 'due' THEN
    UPDATE public.alarm_instances
    SET status = CASE WHEN COALESCE(retry_count, 0) < 3 THEN 'scheduled' ELSE 'triggered' END,
        triggered_at = CASE WHEN COALESCE(retry_count, 0) < 3 THEN NULL ELSE triggered_at END,
        retry_count = COALESCE(retry_count, 0) + 1,
        updated_at = now()
    WHERE id::text = p_alarm_id
      AND status = 'triggered'
      AND acknowledged_at IS NULL;
  ELSIF p_kind = 'missed' THEN
    UPDATE public.alarm_instances
    SET status = CASE WHEN COALESCE(retry_count, 0) < 3 THEN 'triggered' ELSE 'missed' END,
        escalated_at = CASE WHEN COALESCE(retry_count, 0) < 3 THEN NULL ELSE escalated_at END,
        retry_count = COALESCE(retry_count, 0) + 1,
        updated_at = now()
    WHERE id::text = p_alarm_id
      AND status = 'missed';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.release_failed_alarm(text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.release_failed_alarm(text, text) TO service_role;

-- 2. V-04: Enforce active care_links in claim_missed_alarms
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
  LEFT JOIN public.care_links cl
    ON cl.caregiver_id = u.caregiver_id
   AND cl.receiver_id = u.receiver_id
  LEFT JOIN public.users usr
    ON usr.id = cl.caregiver_id;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_missed_alarms(INT, INTERVAL) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_missed_alarms(INT, INTERVAL) TO service_role;

-- 3. V-02: Harden record_dose_event & record_dose_event_with_status
--    Authorization ALWAYS executes before any client_event_id lookup.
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
  v_safe_snooze_count INT := LEAST(GREATEST(COALESCE(p_snooze_count, 0), 0), 10);
  v_snooze_interval INTERVAL;
  v_effective_local_date DATE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = '42501';
  END IF;

  IF v_effective_status NOT IN ('scheduled', 'ringing', 'snoozed', 'taken', 'dismissed', 'missed', 'skipped') THEN
    RAISE EXCEPTION 'Invalid dose action: %', p_action USING ERRCODE = '22023';
  END IF;

  -- Authorize caller against the target task FIRST (prevents client_event_id IDOR).
  SELECT id, receiver_id, title, dosage, instructions, repeat_type, snooze_minutes, is_completed, completed_dates
    INTO v_task
    FROM public.tasks
   WHERE id = p_task_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Task not found' USING ERRCODE = 'P0002';
  END IF;

  IF v_task.receiver_id <> v_uid AND NOT public.is_linked_caregiver(v_task.receiver_id) THEN
    RAISE EXCEPTION 'Forbidden' USING ERRCODE = '42501';
  END IF;

  -- Scoped idempotency lookup (only rows belonging to this authorized receiver & task).
  IF p_client_event_id IS NOT NULL THEN
    SELECT * INTO v_row
      FROM public.dose_logs
     WHERE client_event_id = p_client_event_id
       AND receiver_id = v_task.receiver_id
       AND task_id = v_task.id;
    IF FOUND THEN
      RETURN v_row;
    END IF;
  END IF;

  SELECT caregiver_id INTO v_caregiver_id
    FROM public.care_links
   WHERE receiver_id = v_task.receiver_id
   ORDER BY caregiver_id ASC
   LIMIT 1;

  v_snooze_interval := make_interval(mins => LEAST(GREATEST(COALESCE(v_task.snooze_minutes, 10), 1), 60));
  v_effective_local_date := COALESCE(p_local_date, (p_scheduled_for AT TIME ZONE 'UTC')::DATE);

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
             snooze_count = GREATEST(snooze_count, v_safe_snooze_count),
             snoozed_until = CASE WHEN v_effective_status = 'snoozed' THEN p_acted_at + v_snooze_interval ELSE snoozed_until END,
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
        v_effective_local_date,
        COALESCE(NULLIF(trim(p_title_snapshot), ''), v_task.title),
        v_task.dosage,
        v_task.instructions,
        v_effective_status,
        v_safe_snooze_count,
        CASE WHEN v_effective_status = 'snoozed' THEN p_acted_at + v_snooze_interval ELSE NULL END,
        CASE WHEN v_effective_status IN ('taken', 'dismissed', 'skipped') THEN p_acted_at ELSE NULL END,
        now(),
        p_client_event_id
      )
      RETURNING * INTO v_row;
    EXCEPTION WHEN unique_violation THEN
      IF p_client_event_id IS NOT NULL THEN
        SELECT * INTO v_row
          FROM public.dose_logs
         WHERE client_event_id = p_client_event_id
           AND receiver_id = v_task.receiver_id
           AND task_id = v_task.id;
        IF FOUND THEN
          RETURN v_row;
        END IF;
      END IF;
      SELECT * INTO v_row
        FROM public.dose_logs
       WHERE task_id = p_task_id
         AND scheduled_for = p_scheduled_for
         AND receiver_id = v_task.receiver_id;
      IF FOUND THEN
        RETURN v_row;
      END IF;
      RAISE EXCEPTION 'Duplicate client_event_id' USING ERRCODE = '23505';
    END;
  END IF;

  IF v_effective_status = 'taken' THEN
    IF v_task.repeat_type = 'none' THEN
      UPDATE public.tasks SET is_completed = true WHERE id = p_task_id;
    ELSE
      UPDATE public.tasks
         SET completed_dates = CASE
               WHEN NOT (COALESCE(completed_dates, '{}'::TEXT[]) @> ARRAY[v_effective_local_date::TEXT])
                 THEN array_append(COALESCE(completed_dates, '{}'::TEXT[]), v_effective_local_date::TEXT)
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
  v_uid UUID := auth.uid();
  v_receiver_id UUID;
  v_already_exists BOOLEAN := false;
  v_row public.dose_logs;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = '42501';
  END IF;

  -- Authorize caller BEFORE checking client_event_id existence.
  SELECT receiver_id INTO v_receiver_id
    FROM public.tasks
   WHERE id = p_task_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Task not found' USING ERRCODE = 'P0002';
  END IF;

  IF v_receiver_id <> v_uid AND NOT public.is_linked_caregiver(v_receiver_id) THEN
    RAISE EXCEPTION 'Forbidden' USING ERRCODE = '42501';
  END IF;

  IF p_client_event_id IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1
      FROM public.dose_logs
      WHERE client_event_id = p_client_event_id
        AND receiver_id = v_receiver_id
        AND task_id = p_task_id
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

-- 4. V-08: Directional RLS + ownership immutability triggers on dose_logs & device_alarm_health
DO $$
BEGIN
  IF to_regclass('public.dose_logs') IS NOT NULL THEN
    DROP POLICY IF EXISTS dose_logs_select_own_or_linked ON public.dose_logs;
    DROP POLICY IF EXISTS dose_logs_insert_own_or_linked ON public.dose_logs;
    DROP POLICY IF EXISTS dose_logs_update_own_or_linked ON public.dose_logs;

    CREATE POLICY dose_logs_select_own_or_linked
      ON public.dose_logs FOR SELECT TO authenticated
      USING (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
    CREATE POLICY dose_logs_insert_own_or_linked
      ON public.dose_logs FOR INSERT TO authenticated
      WITH CHECK (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
    CREATE POLICY dose_logs_update_own_or_linked
      ON public.dose_logs FOR UPDATE TO authenticated
      USING (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id))
      WITH CHECK (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));

    DROP TRIGGER IF EXISTS trg_dose_logs_lock_receiver ON public.dose_logs;
    CREATE TRIGGER trg_dose_logs_lock_receiver
      BEFORE UPDATE ON public.dose_logs
      FOR EACH ROW EXECUTE FUNCTION public.prevent_owner_column_change('receiver_id');

    DROP TRIGGER IF EXISTS trg_dose_logs_lock_task ON public.dose_logs;
    CREATE TRIGGER trg_dose_logs_lock_task
      BEFORE UPDATE ON public.dose_logs
      FOR EACH ROW EXECUTE FUNCTION public.prevent_owner_column_change('task_id');
  END IF;

  IF to_regclass('public.device_alarm_health') IS NOT NULL THEN
    DROP POLICY IF EXISTS device_alarm_health_select ON public.device_alarm_health;
    CREATE POLICY device_alarm_health_select
      ON public.device_alarm_health FOR SELECT TO authenticated
      USING (user_id = auth.uid() OR public.is_linked_caregiver(user_id));

    DROP TRIGGER IF EXISTS trg_device_alarm_health_lock_owner ON public.device_alarm_health;
    CREATE TRIGGER trg_device_alarm_health_lock_owner
      BEFORE UPDATE ON public.device_alarm_health
      FOR EACH ROW EXECUTE FUNCTION public.prevent_owner_column_change('user_id');
  END IF;
END $$;

-- 5. V-04 & V-05: Cascade revocation cleanup when a care_links row is deleted
CREATE OR REPLACE FUNCTION public.cleanup_on_care_link_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF to_regclass('public.alarm_instances') IS NOT NULL THEN
    UPDATE public.alarm_instances
       SET caregiver_id = NULL
     WHERE receiver_id = OLD.receiver_id
       AND caregiver_id = OLD.caregiver_id;
  END IF;

  IF to_regclass('public.dose_logs') IS NOT NULL THEN
    UPDATE public.dose_logs
       SET caregiver_id = NULL
     WHERE receiver_id = OLD.receiver_id
       AND caregiver_id = OLD.caregiver_id;
  END IF;

  IF to_regclass('public.care_link_consents') IS NOT NULL THEN
    UPDATE public.care_link_consents
       SET status = 'expired',
           responded_at = now()
     WHERE receiver_id = OLD.receiver_id
       AND caregiver_id = OLD.caregiver_id
       AND status = 'pending';
  END IF;

  IF to_regclass('public.chat_members') IS NOT NULL THEN
    DELETE FROM public.chat_members cm
    USING public.chat_members cm_partner
    WHERE cm.chat_id = cm_partner.chat_id
      AND cm.user_id = OLD.caregiver_id
      AND cm_partner.user_id = OLD.receiver_id;
  END IF;

  RETURN OLD;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.care_links') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_cleanup_on_care_link_delete ON public.care_links;
    CREATE TRIGGER trg_cleanup_on_care_link_delete
      AFTER DELETE ON public.care_links
      FOR EACH ROW EXECUTE FUNCTION public.cleanup_on_care_link_delete();
  END IF;
END $$;

-- 6. V-07: Restrict client UPDATE on public.messages to is_seen only
CREATE OR REPLACE FUNCTION public.prevent_message_content_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF COALESCE(auth.role(), '') = 'service_role'
     OR current_setting('request.jwt.claims', true) IS NULL THEN
    RETURN NEW;
  END IF;

  IF (to_jsonb(NEW) - 'is_seen') IS DISTINCT FROM (to_jsonb(OLD) - 'is_seen') THEN
    RAISE EXCEPTION 'Only is_seen may be updated on messages'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.messages') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_messages_restrict_update ON public.messages;
    CREATE TRIGGER trg_messages_restrict_update
      BEFORE UPDATE ON public.messages
      FOR EACH ROW EXECUTE FUNCTION public.prevent_message_content_mutation();
  END IF;
END $$;

-- 7. V-15: Close 2-arg is_linked(uuid, uuid) relationship oracle for clients
DO $$
BEGIN
  IF to_regprocedure('public.is_linked(uuid, uuid)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.is_linked(uuid, uuid) FROM PUBLIC, anon, authenticated;
    GRANT EXECUTE ON FUNCTION public.is_linked(uuid, uuid) TO service_role;
  END IF;
END $$;

-- 8. V-19: Standalone index on care_link_redeem_attempts(attempted_at) for 7-day cleanup
DO $$
BEGIN
  IF to_regclass('public.care_link_redeem_attempts') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_care_link_redeem_attempts_attempted_at
      ON public.care_link_redeem_attempts (attempted_at);
  END IF;
END $$;

-- 9. Strict UUID regex on realtime.messages + INVOKER location trigger
DO $$
BEGIN
  IF to_regclass('realtime.messages') IS NOT NULL THEN
    DROP POLICY IF EXISTS realtime_tracking_receive ON realtime.messages;
    CREATE POLICY realtime_tracking_receive
      ON realtime.messages FOR SELECT TO authenticated
      USING (
        realtime.topic() LIKE 'tracking:%'
        AND substring(realtime.topic() FROM 10) ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
        AND (
          substring(realtime.topic() FROM 10)::uuid = auth.uid()
          OR public.is_linked_caregiver(substring(realtime.topic() FROM 10)::uuid)
        )
      );
  END IF;

  IF to_regprocedure('public.prevent_stale_user_location_overwrite()') IS NOT NULL THEN
    ALTER FUNCTION public.prevent_stale_user_location_overwrite() SECURITY INVOKER;
  END IF;
END $$;
