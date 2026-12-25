-- ============================================================================
-- Migration: 20261225005000_phase3_security_fixes.sql
-- Phase 3 Security Hardening Delta (idempotent, zero extra infrastructure cost)
--
-- Runs AFTER 20261225000000_audit_p0_p1_hardening.sql and BEFORE
-- 20261225010000_single_active_device_guard.sql.
--
-- Reconciled to preserve ALL stronger audit_p0_p1 objects without regression:
--   - Keeps audit_p0_p1 claim_missed_alarms(), 4-arg release_failed_alarm(),
--     InitPlan RLS policies (dose_logs, device_alarm_health, realtime.messages),
--     and prevent_stale_user_location_overwrite().
--   - Ensures directional helper public.is_linked_caregiver(uuid) exists.
--   - V-02: Merges record_dose_event() and record_dose_event_with_status():
--           authz BEFORE client_event_id lookup + scoped lookup (phase3)
--           + max_snoozes, snooze_minutes, COALESCE(p_acted_at, now()),
--             InitPlan (SELECT auth.uid()), unique_violation re-lock rank
--             upgrade, and pg_advisory_xact_lock TOCTOU guard (audit_p0_p1).
--   - V-05: care_links AFTER DELETE trigger clears stale caregiver_id refs,
--           expires pending consents, and removes direct chat_members rows.
--   - V-07: Replaces trg_enforce_messages_update_scope with strict
--           trg_messages_restrict_update (clients may only update is_seen).
--   - V-15: Revokes authenticated EXECUTE on 2-arg is_linked(uuid, uuid) oracle.
--   - V-19: Ensures idx_care_link_redeem_attempts_attempted_at index exists.
-- ============================================================================

-- 0. Ensure directional helper exists (defensive guard for older Phase 2 DBs).
CREATE OR REPLACE FUNCTION public.is_linked_caregiver(target_receiver_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT (SELECT auth.uid()) IS NOT NULL AND EXISTS (
    SELECT 1
    FROM public.care_links cl
    WHERE cl.caregiver_id = (SELECT auth.uid())
      AND cl.receiver_id = target_receiver_id
  );
$$;

REVOKE ALL ON FUNCTION public.is_linked_caregiver(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_linked_caregiver(uuid) TO authenticated, service_role;

-- 1. V-02: Merged record_dose_event() & record_dose_event_with_status()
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
  v_uid UUID := (SELECT auth.uid());
  v_task RECORD;
  v_caregiver_id UUID;
  v_row public.dose_logs;
  v_new_rank INT;
  v_old_rank INT;
  v_effective_status TEXT := lower(trim(COALESCE(p_action, '')));
  v_effective_acted_at TIMESTAMPTZ := COALESCE(p_acted_at, now());
  v_local_date DATE := COALESCE(p_local_date, (p_scheduled_for AT TIME ZONE 'UTC')::DATE);
  v_snooze_mins INT;
  v_max_snoozes INT;
  v_req_snooze_count INT := LEAST(GREATEST(COALESCE(p_snooze_count, 0), 0), 10);
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = '42501';
  END IF;

  IF v_effective_status NOT IN ('scheduled', 'ringing', 'snoozed', 'taken', 'dismissed', 'missed', 'skipped') THEN
    RAISE EXCEPTION 'Invalid dose action: %', p_action USING ERRCODE = '22023';
  END IF;

  -- Authorize caller against the target task FIRST (prevents client_event_id IDOR).
  SELECT id, receiver_id, title, dosage, instructions, repeat_type, is_completed, completed_dates,
         snooze_minutes, max_snoozes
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

  v_snooze_mins := LEAST(GREATEST(COALESCE(v_task.snooze_minutes, 10), 1), 60);
  v_max_snoozes := LEAST(GREATEST(COALESCE(v_task.max_snoozes, 3), 0), 10);

  IF v_effective_status = 'snoozed' AND v_req_snooze_count > v_max_snoozes THEN
    RAISE EXCEPTION 'Maximum snooze count exceeded (max %)', v_max_snoozes
      USING ERRCODE = '22023';
  END IF;

  SELECT cl.caregiver_id INTO v_caregiver_id
    FROM public.care_links cl
   WHERE cl.receiver_id = v_task.receiver_id
   ORDER BY cl.caregiver_id ASC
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
             snooze_count = GREATEST(snooze_count, v_req_snooze_count),
             snoozed_until = CASE
               WHEN v_effective_status = 'snoozed'
               THEN v_effective_acted_at + make_interval(mins => v_snooze_mins)
               ELSE snoozed_until
             END,
             acted_at = CASE
               WHEN v_effective_status IN ('taken', 'dismissed', 'skipped')
               THEN v_effective_acted_at
               ELSE acted_at
             END,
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
        v_local_date,
        COALESCE(NULLIF(trim(p_title_snapshot), ''), v_task.title),
        v_task.dosage,
        v_task.instructions,
        v_effective_status,
        v_req_snooze_count,
        CASE
          WHEN v_effective_status = 'snoozed'
          THEN v_effective_acted_at + make_interval(mins => v_snooze_mins)
          ELSE NULL
        END,
        CASE
          WHEN v_effective_status IN ('taken', 'dismissed', 'skipped')
          THEN v_effective_acted_at
          ELSE NULL
        END,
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

      -- Re-lock the winning row (scoped to authorized receiver) and apply monotonic rank upgrade if needed.
      SELECT * INTO v_row
        FROM public.dose_logs
       WHERE task_id = p_task_id
         AND scheduled_for = p_scheduled_for
         AND receiver_id = v_task.receiver_id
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
                 snooze_count = GREATEST(snooze_count, v_req_snooze_count),
                 snoozed_until = CASE
                   WHEN v_effective_status = 'snoozed'
                   THEN v_effective_acted_at + make_interval(mins => v_snooze_mins)
                   ELSE snoozed_until
                 END,
                 acted_at = CASE
                   WHEN v_effective_status IN ('taken', 'dismissed', 'skipped')
                   THEN v_effective_acted_at
                   ELSE acted_at
                 END,
                 last_event_at = now(),
                 client_event_id = COALESCE(p_client_event_id, client_event_id)
           WHERE id = v_row.id
           RETURNING * INTO v_row;
        END IF;
        RETURN v_row;
      END IF;

      RAISE EXCEPTION 'Duplicate client_event_id' USING ERRCODE = '23505';
    END;
  END IF;

  -- Keep legacy tasks.completed_dates / is_completed synchronized atomically.
  IF v_effective_status = 'taken' THEN
    IF v_task.repeat_type = 'none' THEN
      UPDATE public.tasks SET is_completed = true WHERE id = p_task_id;
    ELSE
      UPDATE public.tasks
         SET completed_dates = CASE
               WHEN NOT (COALESCE(completed_dates, '{}'::TEXT[]) @> ARRAY[v_local_date::TEXT])
                 THEN array_append(COALESCE(completed_dates, '{}'::TEXT[]), v_local_date::TEXT)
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
  v_uid UUID := (SELECT auth.uid());
  v_receiver_id UUID;
  v_already_exists BOOLEAN := false;
  v_row public.dose_logs;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = '42501';
  END IF;

  -- Authorize caller BEFORE acquiring lock or checking client_event_id existence.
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
    PERFORM pg_advisory_xact_lock(
      hashtextextended('dose_evt:' || p_client_event_id::text, 0)
    );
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

-- 2. V-04 & V-05: Cascade revocation cleanup when a care_links row is deleted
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

-- 3. V-07: Restrict client UPDATE on public.messages to is_seen only
--    (replaces trg_enforce_messages_update_scope so only one strict trigger runs).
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
    DROP TRIGGER IF EXISTS trg_enforce_messages_update_scope ON public.messages;
    DROP TRIGGER IF EXISTS trg_messages_restrict_update ON public.messages;
    CREATE TRIGGER trg_messages_restrict_update
      BEFORE UPDATE ON public.messages
      FOR EACH ROW EXECUTE FUNCTION public.prevent_message_content_mutation();
  END IF;
END $$;

-- 4. V-15: Close 2-arg is_linked(uuid, uuid) relationship oracle for clients
DO $$
BEGIN
  IF to_regprocedure('public.is_linked(uuid, uuid)') IS NOT NULL THEN
    REVOKE ALL ON FUNCTION public.is_linked(uuid, uuid) FROM PUBLIC, anon, authenticated;
    GRANT EXECUTE ON FUNCTION public.is_linked(uuid, uuid) TO service_role;
  END IF;
END $$;

-- 5. V-19: Standalone index on care_link_redeem_attempts(attempted_at) for 7-day cleanup
DO $$
BEGIN
  IF to_regclass('public.care_link_redeem_attempts') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_care_link_redeem_attempts_attempted_at
      ON public.care_link_redeem_attempts (attempted_at);
  END IF;
END $$;
