-- ============================================================================
-- Migration: 20261225000000_audit_p0_p1_hardening.sql
-- Phase 1 of ElderCare Zero-Cost ($0) Architecture & SRE Remediation Plan
--
-- Goals:
--   - Idempotent, additive, and 100% backward-compatible with current Flutter
--     app and Edge Functions (no breaking RPC argument/return removals).
--   - Every ALTER/POLICY/TRIGGER/INDEX guarded with to_regclass / IF EXISTS /
--     IF NOT EXISTS / information_schema checks so partial/empty DBs won't fail.
--
-- NOTE (Manual Follow-Up Required):
--   19 baseline tables (users, care_links, care_connections, chats, chat_members,
--   messages, user_locations, locations, geofences, sos_alerts, device_status,
--   mood_tracking, steps_data, health_vitals, tasks, task_completions, events,
--   appointments, alarm_instances) have NO CREATE TABLE in supabase/migrations/.
--   Export them via `supabase db dump --schema public` into
--   `supabase/migrations/00000000000000_baseline_schema.sql` separately.
--   Do NOT fabricate unknown live column definitions in migrations.
--
-- Companion Reference (NOT auto-applied):
--   See `supabase/tests/cron_setup_reference.sql` for pg_cron smart trigger,
--   retention jobs, and the documented get_latest_vitals(uuid) snippet.
-- ============================================================================

-- ============================================================================
-- 1. SECURITY & RLS HARDENING + INITPLAN (SELECT auth.uid()) CACHING
-- ============================================================================

-- 1.1 Restrict public.is_linked(user_a, user_b) so authenticated callers cannot
--     probe arbitrary pairs (closes UUID-link oracle). Keeps exact parameter
--     names (`user_a`, `user_b`) from 20261221010000 for seamless replace.
--     public.is_linked(uuid) and public.is_linked_caregiver(uuid) are preserved.
CREATE OR REPLACE FUNCTION public.is_linked(user_a uuid, user_b uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT (
    COALESCE(auth.role(), '') = 'service_role'
    OR (
      (SELECT auth.uid()) IS NOT NULL
      AND ((SELECT auth.uid()) = user_a OR (SELECT auth.uid()) = user_b)
    )
  )
  AND EXISTS (
    SELECT 1
    FROM public.care_links cl
    WHERE (cl.caregiver_id = user_a AND cl.receiver_id = user_b)
       OR (cl.caregiver_id = user_b AND cl.receiver_id = user_a)
  );
$$;

REVOKE ALL ON FUNCTION public.is_linked(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_linked(uuid, uuid) TO authenticated, service_role;

-- 1.2 Trigger: non-sender chat members may ONLY update read/seen metadata
--     (is_seen is used by ChatController._markMessagesAsSeen(); is_read /
--     read_at / seen_at / updated_at included safely for compatibility).
--     Prevents either party from rewriting the other person's message text.
CREATE OR REPLACE FUNCTION public.enforce_messages_update_scope()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_allowed_cols text[] := ARRAY['is_seen', 'is_read', 'read_at', 'seen_at', 'updated_at'];
BEGIN
  IF COALESCE(auth.role(), '') = 'service_role'
     OR current_setting('request.jwt.claims', true) IS NULL THEN
    RETURN NEW;
  END IF;

  IF v_uid IS DISTINCT FROM OLD.sender_id THEN
    IF (to_jsonb(NEW) - v_allowed_cols) IS DISTINCT FROM (to_jsonb(OLD) - v_allowed_cols) THEN
      RAISE EXCEPTION 'Only read/seen receipt fields may be updated on another user''s message'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.enforce_messages_update_scope() FROM PUBLIC, anon;

DO $$
BEGIN
  IF to_regclass('public.messages') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_enforce_messages_update_scope ON public.messages;
    CREATE TRIGGER trg_enforce_messages_update_scope
      BEFORE UPDATE ON public.messages
      FOR EACH ROW
      EXECUTE FUNCTION public.enforce_messages_update_scope();
  END IF;
END $$;

-- 1.3 Trigger: linked caregivers updating public.sos_alerts may ONLY modify
--     handled state (cannot overwrite lat, lng, message, created_at, user_id).
CREATE OR REPLACE FUNCTION public.enforce_sos_alerts_update_scope()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_allowed_cols text[] := ARRAY['handled', 'handled_at', 'handled_by', 'updated_at'];
BEGIN
  IF COALESCE(auth.role(), '') = 'service_role'
     OR current_setting('request.jwt.claims', true) IS NULL THEN
    RETURN NEW;
  END IF;

  IF v_uid IS DISTINCT FROM OLD.user_id THEN
    IF (to_jsonb(NEW) - v_allowed_cols) IS DISTINCT FROM (to_jsonb(OLD) - v_allowed_cols) THEN
      RAISE EXCEPTION 'Caregivers may only update handled status on SOS alerts'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.enforce_sos_alerts_update_scope() FROM PUBLIC, anon;

DO $$
BEGIN
  IF to_regclass('public.sos_alerts') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_enforce_sos_alerts_update_scope ON public.sos_alerts;
    CREATE TRIGGER trg_enforce_sos_alerts_update_scope
      BEFORE UPDATE ON public.sos_alerts
      FOR EACH ROW
      EXECUTE FUNCTION public.enforce_sos_alerts_update_scope();
  END IF;
END $$;

-- 1.4 Remove unnecessary SECURITY DEFINER from pure row trigger
--     prevent_stale_user_location_overwrite().
CREATE OR REPLACE FUNCTION public.prevent_stale_user_location_overwrite()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF NEW.updated_at IS NOT NULL
     AND OLD.updated_at IS NOT NULL
     AND NEW.updated_at < OLD.updated_at THEN
    NEW.latitude := OLD.latitude;
    NEW.longitude := OLD.longitude;
    NEW.updated_at := OLD.updated_at;
    IF OLD.last_activity_at IS NOT NULL
       AND (NEW.last_activity_at IS NULL OR NEW.last_activity_at < OLD.last_activity_at) THEN
      NEW.last_activity_at := OLD.last_activity_at;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.prevent_stale_user_location_overwrite() FROM PUBLIC, anon;

-- 1.5 Owner-lock triggers missing on newer tables (prevents FK/owner reassignment
--     if an UPDATE policy is ever exercised across multi-receiver accounts).
DO $$
BEGIN
  IF to_regprocedure('public.prevent_owner_column_change()') IS NOT NULL THEN
    IF to_regclass('public.dose_logs') IS NOT NULL THEN
      DROP TRIGGER IF EXISTS trg_dose_logs_lock_receiver ON public.dose_logs;
      CREATE TRIGGER trg_dose_logs_lock_receiver
        BEFORE UPDATE ON public.dose_logs
        FOR EACH ROW
        EXECUTE FUNCTION public.prevent_owner_column_change('receiver_id');

      DROP TRIGGER IF EXISTS trg_dose_logs_lock_task ON public.dose_logs;
      CREATE TRIGGER trg_dose_logs_lock_task
        BEFORE UPDATE ON public.dose_logs
        FOR EACH ROW
        EXECUTE FUNCTION public.prevent_owner_column_change('task_id');
    END IF;

    IF to_regclass('public.device_alarm_health') IS NOT NULL THEN
      DROP TRIGGER IF EXISTS trg_device_alarm_health_lock_owner ON public.device_alarm_health;
      CREATE TRIGGER trg_device_alarm_health_lock_owner
        BEFORE UPDATE ON public.device_alarm_health
        FOR EACH ROW
        EXECUTE FUNCTION public.prevent_owner_column_change('user_id');
    END IF;

    IF to_regclass('public.user_consents') IS NOT NULL THEN
      DROP TRIGGER IF EXISTS trg_user_consents_lock_owner ON public.user_consents;
      CREATE TRIGGER trg_user_consents_lock_owner
        BEFORE UPDATE ON public.user_consents
        FOR EACH ROW
        EXECUTE FUNCTION public.prevent_owner_column_change('user_id');
    END IF;

    IF to_regclass('public.care_link_invites') IS NOT NULL THEN
      DROP TRIGGER IF EXISTS trg_care_link_invites_lock_owner ON public.care_link_invites;
      CREATE TRIGGER trg_care_link_invites_lock_owner
        BEFORE UPDATE ON public.care_link_invites
        FOR EACH ROW
        EXECUTE FUNCTION public.prevent_owner_column_change('receiver_id');
    END IF;

    IF to_regclass('public.care_link_consents') IS NOT NULL THEN
      DROP TRIGGER IF EXISTS trg_care_link_consents_lock_receiver ON public.care_link_consents;
      CREATE TRIGGER trg_care_link_consents_lock_receiver
        BEFORE UPDATE ON public.care_link_consents
        FOR EACH ROW
        EXECUTE FUNCTION public.prevent_owner_column_change('receiver_id');

      DROP TRIGGER IF EXISTS trg_care_link_consents_lock_caregiver ON public.care_link_consents;
      CREATE TRIGGER trg_care_link_consents_lock_caregiver
        BEFORE UPDATE ON public.care_link_consents
        FOR EACH ROW
        EXECUTE FUNCTION public.prevent_owner_column_change('caregiver_id');

      DROP TRIGGER IF EXISTS trg_care_link_consents_lock_invite ON public.care_link_consents;
      CREATE TRIGGER trg_care_link_consents_lock_invite
        BEFORE UPDATE ON public.care_link_consents
        FOR EACH ROW
        EXECUTE FUNCTION public.prevent_owner_column_change('invite_id');
    END IF;
  END IF;
END $$;

-- 1.6 Recreate policies with InitPlan (SELECT auth.uid()) caching AND fix
--     directional is_linked_caregiver() regression on dose_logs and
--     device_alarm_health. Semantics are preserved for all valid users.
DO $$
BEGIN
  -- public.users
  IF to_regclass('public.users') IS NOT NULL THEN
    DROP POLICY IF EXISTS users_select_own ON public.users;
    DROP POLICY IF EXISTS users_insert_own ON public.users;
    DROP POLICY IF EXISTS users_update_own ON public.users;

    CREATE POLICY users_select_own
      ON public.users FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = id);

    CREATE POLICY users_insert_own
      ON public.users FOR INSERT TO authenticated
      WITH CHECK ((SELECT auth.uid()) = id AND role IS NULL);

    CREATE POLICY users_update_own
      ON public.users FOR UPDATE TO authenticated
      USING ((SELECT auth.uid()) = id)
      WITH CHECK ((SELECT auth.uid()) = id);
  END IF;

  -- public.care_links
  IF to_regclass('public.care_links') IS NOT NULL THEN
    DROP POLICY IF EXISTS care_links_select_parties ON public.care_links;
    DROP POLICY IF EXISTS care_links_delete_parties ON public.care_links;

    CREATE POLICY care_links_select_parties
      ON public.care_links FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = caregiver_id OR (SELECT auth.uid()) = receiver_id);

    CREATE POLICY care_links_delete_parties
      ON public.care_links FOR DELETE TO authenticated
      USING ((SELECT auth.uid()) = caregiver_id OR (SELECT auth.uid()) = receiver_id);
  END IF;

  -- public.care_connections
  IF to_regclass('public.care_connections') IS NOT NULL THEN
    DROP POLICY IF EXISTS care_connections_select_own ON public.care_connections;
    DROP POLICY IF EXISTS care_connections_delete_own ON public.care_connections;

    CREATE POLICY care_connections_select_own
      ON public.care_connections FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = caregiver_id OR (SELECT auth.uid()) = receiver_id);

    CREATE POLICY care_connections_delete_own
      ON public.care_connections FOR DELETE TO authenticated
      USING ((SELECT auth.uid()) = caregiver_id OR (SELECT auth.uid()) = receiver_id);
  END IF;

  -- public.chat_members
  IF to_regclass('public.chat_members') IS NOT NULL THEN
    DROP POLICY IF EXISTS chat_members_select_member ON public.chat_members;

    CREATE POLICY chat_members_select_member
      ON public.chat_members FOR SELECT TO authenticated
      USING (user_id = (SELECT auth.uid()) OR public.is_chat_member(chat_id));
  END IF;

  -- public.messages
  IF to_regclass('public.messages') IS NOT NULL THEN
    DROP POLICY IF EXISTS messages_select_member ON public.messages;
    DROP POLICY IF EXISTS messages_insert_sender_member ON public.messages;
    DROP POLICY IF EXISTS messages_update_member ON public.messages;

    CREATE POLICY messages_select_member
      ON public.messages FOR SELECT TO authenticated
      USING (public.is_chat_member(chat_id));

    CREATE POLICY messages_insert_sender_member
      ON public.messages FOR INSERT TO authenticated
      WITH CHECK (sender_id = (SELECT auth.uid()) AND public.is_chat_member(chat_id));

    CREATE POLICY messages_update_member
      ON public.messages FOR UPDATE TO authenticated
      USING (public.is_chat_member(chat_id))
      WITH CHECK (public.is_chat_member(chat_id));
  END IF;

  -- public.user_locations
  IF to_regclass('public.user_locations') IS NOT NULL THEN
    DROP POLICY IF EXISTS user_locations_select_own_or_linked ON public.user_locations;
    DROP POLICY IF EXISTS user_locations_insert_own ON public.user_locations;
    DROP POLICY IF EXISTS user_locations_update_own ON public.user_locations;

    CREATE POLICY user_locations_select_own_or_linked
      ON public.user_locations FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = user_id OR public.is_linked_caregiver(user_id));

    CREATE POLICY user_locations_insert_own
      ON public.user_locations FOR INSERT TO authenticated
      WITH CHECK ((SELECT auth.uid()) = user_id);

    CREATE POLICY user_locations_update_own
      ON public.user_locations FOR UPDATE TO authenticated
      USING ((SELECT auth.uid()) = user_id)
      WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;

  -- public.locations
  IF to_regclass('public.locations') IS NOT NULL THEN
    DROP POLICY IF EXISTS locations_select_own_or_linked ON public.locations;
    DROP POLICY IF EXISTS locations_write_own ON public.locations;
    DROP POLICY IF EXISTS locations_update_own ON public.locations;

    CREATE POLICY locations_select_own_or_linked
      ON public.locations FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = user_id OR public.is_linked_caregiver(user_id));

    CREATE POLICY locations_write_own
      ON public.locations FOR INSERT TO authenticated
      WITH CHECK ((SELECT auth.uid()) = user_id);

    CREATE POLICY locations_update_own
      ON public.locations FOR UPDATE TO authenticated
      USING ((SELECT auth.uid()) = user_id)
      WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;

  -- public.geofences
  IF to_regclass('public.geofences') IS NOT NULL THEN
    DROP POLICY IF EXISTS geofences_select_own_or_linked ON public.geofences;
    DROP POLICY IF EXISTS geofences_insert_own_or_linked ON public.geofences;
    DROP POLICY IF EXISTS geofences_update_own_or_linked ON public.geofences;
    DROP POLICY IF EXISTS geofences_delete_own_or_linked ON public.geofences;

    CREATE POLICY geofences_select_own_or_linked
      ON public.geofences FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = receiver_id OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY geofences_insert_own_or_linked
      ON public.geofences FOR INSERT TO authenticated
      WITH CHECK ((SELECT auth.uid()) = receiver_id OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY geofences_update_own_or_linked
      ON public.geofences FOR UPDATE TO authenticated
      USING ((SELECT auth.uid()) = receiver_id OR public.is_linked_caregiver(receiver_id))
      WITH CHECK ((SELECT auth.uid()) = receiver_id OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY geofences_delete_own_or_linked
      ON public.geofences FOR DELETE TO authenticated
      USING ((SELECT auth.uid()) = receiver_id OR public.is_linked_caregiver(receiver_id));
  END IF;

  -- public.sos_alerts
  IF to_regclass('public.sos_alerts') IS NOT NULL THEN
    DROP POLICY IF EXISTS sos_alerts_select_own_or_linked ON public.sos_alerts;
    DROP POLICY IF EXISTS sos_alerts_insert_own ON public.sos_alerts;
    DROP POLICY IF EXISTS sos_alerts_update_own_or_linked ON public.sos_alerts;

    CREATE POLICY sos_alerts_select_own_or_linked
      ON public.sos_alerts FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = user_id OR public.is_linked_caregiver(user_id));

    CREATE POLICY sos_alerts_insert_own
      ON public.sos_alerts FOR INSERT TO authenticated
      WITH CHECK ((SELECT auth.uid()) = user_id);

    CREATE POLICY sos_alerts_update_own_or_linked
      ON public.sos_alerts FOR UPDATE TO authenticated
      USING ((SELECT auth.uid()) = user_id OR public.is_linked_caregiver(user_id))
      WITH CHECK ((SELECT auth.uid()) = user_id OR public.is_linked_caregiver(user_id));
  END IF;

  -- public.device_status
  IF to_regclass('public.device_status') IS NOT NULL THEN
    DROP POLICY IF EXISTS device_status_select_own_or_linked ON public.device_status;
    DROP POLICY IF EXISTS device_status_insert_own ON public.device_status;
    DROP POLICY IF EXISTS device_status_update_own ON public.device_status;

    CREATE POLICY device_status_select_own_or_linked
      ON public.device_status FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = user_id OR public.is_linked_caregiver(user_id));

    CREATE POLICY device_status_insert_own
      ON public.device_status FOR INSERT TO authenticated
      WITH CHECK ((SELECT auth.uid()) = user_id);

    CREATE POLICY device_status_update_own
      ON public.device_status FOR UPDATE TO authenticated
      USING ((SELECT auth.uid()) = user_id)
      WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;

  -- public.mood_tracking
  IF to_regclass('public.mood_tracking') IS NOT NULL THEN
    DROP POLICY IF EXISTS mood_tracking_select_own_or_linked ON public.mood_tracking;
    DROP POLICY IF EXISTS mood_tracking_insert_own ON public.mood_tracking;
    DROP POLICY IF EXISTS mood_tracking_update_own ON public.mood_tracking;

    CREATE POLICY mood_tracking_select_own_or_linked
      ON public.mood_tracking FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = user_id OR public.is_linked_caregiver(user_id));

    CREATE POLICY mood_tracking_insert_own
      ON public.mood_tracking FOR INSERT TO authenticated
      WITH CHECK ((SELECT auth.uid()) = user_id);

    CREATE POLICY mood_tracking_update_own
      ON public.mood_tracking FOR UPDATE TO authenticated
      USING ((SELECT auth.uid()) = user_id)
      WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;

  -- public.steps_data
  IF to_regclass('public.steps_data') IS NOT NULL THEN
    DROP POLICY IF EXISTS steps_data_select_own_or_linked ON public.steps_data;
    DROP POLICY IF EXISTS steps_data_insert_own ON public.steps_data;
    DROP POLICY IF EXISTS steps_data_update_own ON public.steps_data;

    CREATE POLICY steps_data_select_own_or_linked
      ON public.steps_data FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = user_id OR public.is_linked_caregiver(user_id));

    CREATE POLICY steps_data_insert_own
      ON public.steps_data FOR INSERT TO authenticated
      WITH CHECK ((SELECT auth.uid()) = user_id);

    CREATE POLICY steps_data_update_own
      ON public.steps_data FOR UPDATE TO authenticated
      USING ((SELECT auth.uid()) = user_id)
      WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;

  -- public.health_vitals
  IF to_regclass('public.health_vitals') IS NOT NULL THEN
    DROP POLICY IF EXISTS health_vitals_select_own_or_linked ON public.health_vitals;
    DROP POLICY IF EXISTS health_vitals_insert_own ON public.health_vitals;
    DROP POLICY IF EXISTS health_vitals_update_own ON public.health_vitals;

    CREATE POLICY health_vitals_select_own_or_linked
      ON public.health_vitals FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = user_id OR public.is_linked_caregiver(user_id));

    CREATE POLICY health_vitals_insert_own
      ON public.health_vitals FOR INSERT TO authenticated
      WITH CHECK ((SELECT auth.uid()) = user_id);

    CREATE POLICY health_vitals_update_own
      ON public.health_vitals FOR UPDATE TO authenticated
      USING ((SELECT auth.uid()) = user_id)
      WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;

  -- public.tasks
  IF to_regclass('public.tasks') IS NOT NULL THEN
    DROP POLICY IF EXISTS tasks_select_own_or_linked ON public.tasks;
    DROP POLICY IF EXISTS tasks_insert_own_or_linked ON public.tasks;
    DROP POLICY IF EXISTS tasks_update_own_or_linked ON public.tasks;
    DROP POLICY IF EXISTS tasks_delete_own_or_linked ON public.tasks;

    CREATE POLICY tasks_select_own_or_linked
      ON public.tasks FOR SELECT TO authenticated
      USING (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY tasks_insert_own_or_linked
      ON public.tasks FOR INSERT TO authenticated
      WITH CHECK (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY tasks_update_own_or_linked
      ON public.tasks FOR UPDATE TO authenticated
      USING (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id))
      WITH CHECK (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY tasks_delete_own_or_linked
      ON public.tasks FOR DELETE TO authenticated
      USING (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));
  END IF;

  -- public.events
  IF to_regclass('public.events') IS NOT NULL THEN
    DROP POLICY IF EXISTS events_select_own_or_linked ON public.events;
    DROP POLICY IF EXISTS events_insert_own_or_linked ON public.events;
    DROP POLICY IF EXISTS events_update_own_or_linked ON public.events;
    DROP POLICY IF EXISTS events_delete_own_or_linked ON public.events;

    CREATE POLICY events_select_own_or_linked
      ON public.events FOR SELECT TO authenticated
      USING (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY events_insert_own_or_linked
      ON public.events FOR INSERT TO authenticated
      WITH CHECK (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY events_update_own_or_linked
      ON public.events FOR UPDATE TO authenticated
      USING (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id))
      WITH CHECK (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY events_delete_own_or_linked
      ON public.events FOR DELETE TO authenticated
      USING (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));
  END IF;

  -- public.appointments
  IF to_regclass('public.appointments') IS NOT NULL THEN
    DROP POLICY IF EXISTS appointments_own_or_linked ON public.appointments;

    CREATE POLICY appointments_own_or_linked
      ON public.appointments FOR ALL TO authenticated
      USING (user_id = (SELECT auth.uid()) OR public.is_linked_caregiver(user_id))
      WITH CHECK (user_id = (SELECT auth.uid()) OR public.is_linked_caregiver(user_id));
  END IF;

  -- public.alarm_instances
  IF to_regclass('public.alarm_instances') IS NOT NULL THEN
    DROP POLICY IF EXISTS alarm_instances_select_own_or_linked ON public.alarm_instances;
    DROP POLICY IF EXISTS alarm_instances_insert_own_or_linked ON public.alarm_instances;
    DROP POLICY IF EXISTS alarm_instances_update_own_or_linked ON public.alarm_instances;
    DROP POLICY IF EXISTS alarm_instances_delete_own_or_linked ON public.alarm_instances;

    CREATE POLICY alarm_instances_select_own_or_linked
      ON public.alarm_instances FOR SELECT TO authenticated
      USING (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY alarm_instances_insert_own_or_linked
      ON public.alarm_instances FOR INSERT TO authenticated
      WITH CHECK (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY alarm_instances_update_own_or_linked
      ON public.alarm_instances FOR UPDATE TO authenticated
      USING (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id))
      WITH CHECK (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY alarm_instances_delete_own_or_linked
      ON public.alarm_instances FOR DELETE TO authenticated
      USING (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));
  END IF;

  -- public.dose_logs (FIX regression: directional is_linked_caregiver!)
  IF to_regclass('public.dose_logs') IS NOT NULL THEN
    DROP POLICY IF EXISTS dose_logs_select_own_or_linked ON public.dose_logs;
    DROP POLICY IF EXISTS dose_logs_insert_own_or_linked ON public.dose_logs;
    DROP POLICY IF EXISTS dose_logs_update_own_or_linked ON public.dose_logs;

    CREATE POLICY dose_logs_select_own_or_linked
      ON public.dose_logs FOR SELECT TO authenticated
      USING (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY dose_logs_insert_own_or_linked
      ON public.dose_logs FOR INSERT TO authenticated
      WITH CHECK (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));

    CREATE POLICY dose_logs_update_own_or_linked
      ON public.dose_logs FOR UPDATE TO authenticated
      USING (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id))
      WITH CHECK (receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(receiver_id));
  END IF;

  -- public.device_alarm_health (FIX regression: directional is_linked_caregiver!)
  IF to_regclass('public.device_alarm_health') IS NOT NULL THEN
    DROP POLICY IF EXISTS device_alarm_health_select ON public.device_alarm_health;
    DROP POLICY IF EXISTS device_alarm_health_upsert_own ON public.device_alarm_health;
    DROP POLICY IF EXISTS device_alarm_health_update_own ON public.device_alarm_health;

    CREATE POLICY device_alarm_health_select
      ON public.device_alarm_health FOR SELECT TO authenticated
      USING (user_id = (SELECT auth.uid()) OR public.is_linked_caregiver(user_id));

    CREATE POLICY device_alarm_health_upsert_own
      ON public.device_alarm_health FOR INSERT TO authenticated
      WITH CHECK (user_id = (SELECT auth.uid()));

    CREATE POLICY device_alarm_health_update_own
      ON public.device_alarm_health FOR UPDATE TO authenticated
      USING (user_id = (SELECT auth.uid()))
      WITH CHECK (user_id = (SELECT auth.uid()));
  END IF;

  -- public.care_link_invites
  IF to_regclass('public.care_link_invites') IS NOT NULL THEN
    DROP POLICY IF EXISTS care_link_invites_receiver_select ON public.care_link_invites;

    CREATE POLICY care_link_invites_receiver_select
      ON public.care_link_invites FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = receiver_id);
  END IF;

  -- public.care_link_consents
  IF to_regclass('public.care_link_consents') IS NOT NULL THEN
    DROP POLICY IF EXISTS care_link_consents_select_parties ON public.care_link_consents;

    CREATE POLICY care_link_consents_select_parties
      ON public.care_link_consents FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = receiver_id OR (SELECT auth.uid()) = caregiver_id);
  END IF;

  -- public.user_consents
  IF to_regclass('public.user_consents') IS NOT NULL THEN
    DROP POLICY IF EXISTS "user_consents_owner_select" ON public.user_consents;
    DROP POLICY IF EXISTS "user_consents_owner_insert" ON public.user_consents;

    CREATE POLICY "user_consents_owner_select"
      ON public.user_consents FOR SELECT TO authenticated
      USING ((SELECT auth.uid()) = user_id);

    CREATE POLICY "user_consents_owner_insert"
      ON public.user_consents FOR INSERT TO authenticated
      WITH CHECK ((SELECT auth.uid()) = user_id);
  END IF;

  -- public.task_completions (InitPlan caching)
  IF to_regclass('public.task_completions') IS NOT NULL THEN
    DROP POLICY IF EXISTS task_completions_own_or_linked ON public.task_completions;

    CREATE POLICY task_completions_own_or_linked
      ON public.task_completions FOR ALL TO authenticated
      USING (EXISTS (
        SELECT 1 FROM public.tasks t
        WHERE t.id = task_completions.task_id
          AND (t.receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(t.receiver_id))
      ))
      WITH CHECK (EXISTS (
        SELECT 1 FROM public.tasks t
        WHERE t.id = task_completions.task_id
          AND (t.receiver_id = (SELECT auth.uid()) OR public.is_linked_caregiver(t.receiver_id))
      ));
  END IF;
END $$;

-- 1.7 Fix realtime.messages policy: strict RFC-4122-shaped UUID regex inside
--     CASE WHEN so Postgres never throws 22P02 even if predicates are reordered.
DO $$
BEGIN
  IF to_regclass('realtime.messages') IS NOT NULL THEN
    DROP POLICY IF EXISTS realtime_tracking_receive ON realtime.messages;
    DROP POLICY IF EXISTS realtime_tracking_send ON realtime.messages;

    CREATE POLICY realtime_tracking_receive
      ON realtime.messages FOR SELECT TO authenticated
      USING (
        CASE
          WHEN realtime.topic() LIKE 'tracking:%'
           AND substring(realtime.topic() FROM 10) ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
          THEN (
            substring(realtime.topic() FROM 10)::uuid = (SELECT auth.uid())
            OR public.is_linked_caregiver(substring(realtime.topic() FROM 10)::uuid)
          )
          ELSE false
        END
      );

    CREATE POLICY realtime_tracking_send
      ON realtime.messages FOR INSERT TO authenticated
      WITH CHECK (
        realtime.topic() = 'tracking:' || (SELECT auth.uid())::text
      );
  END IF;
END $$;

-- ============================================================================
-- 2. MISSING INDEXES (ALL GUARDED & IDEMPOTENT)
-- ============================================================================
DO $$
BEGIN
  IF to_regclass('public.care_link_redeem_attempts') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_care_link_redeem_attempts_attempted_at
      ON public.care_link_redeem_attempts (attempted_at);
  END IF;

  IF to_regclass('public.care_links') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_care_links_receiver_caregiver
      ON public.care_links (receiver_id, caregiver_id);
  END IF;

  IF to_regclass('public.care_link_consents') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_care_link_consents_invite_id
      ON public.care_link_consents (invite_id);
  END IF;

  IF to_regclass('public.dose_logs') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_dose_logs_caregiver_id
      ON public.dose_logs (caregiver_id);

    CREATE INDEX IF NOT EXISTS idx_dose_logs_receiver_scheduled_desc
      ON public.dose_logs (receiver_id, scheduled_for DESC);
  END IF;

  IF to_regclass('public.tasks') IS NOT NULL
     AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'tasks' AND column_name = 'alarm_enabled')
     AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'tasks' AND column_name = 'deleted_at')
     AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'tasks' AND column_name = 'receiver_id') THEN
    CREATE INDEX IF NOT EXISTS idx_tasks_receiver_active_alarms
      ON public.tasks (receiver_id)
      WHERE alarm_enabled = true AND deleted_at IS NULL;
  END IF;

  -- Guarded baseline table indexes (created only when columns exist live)
  IF to_regclass('public.messages') IS NOT NULL
     AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'messages' AND column_name = 'chat_id')
     AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'messages' AND column_name = 'created_at') THEN
    CREATE INDEX IF NOT EXISTS idx_messages_chat_created_desc
      ON public.messages (chat_id, created_at DESC);
  END IF;

  IF to_regclass('public.sos_alerts') IS NOT NULL
     AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'sos_alerts' AND column_name = 'user_id')
     AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'sos_alerts' AND column_name = 'created_at') THEN
    CREATE INDEX IF NOT EXISTS idx_sos_alerts_user_created_desc
      ON public.sos_alerts (user_id, created_at DESC);
  END IF;

  IF to_regclass('public.chat_members') IS NOT NULL
     AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'chat_members' AND column_name = 'user_id')
     AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'chat_members' AND column_name = 'chat_id') THEN
    CREATE INDEX IF NOT EXISTS idx_chat_members_user_chat
      ON public.chat_members (user_id, chat_id);
  END IF;

  IF to_regclass('public.geofences') IS NOT NULL
     AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'geofences' AND column_name = 'receiver_id') THEN
    CREATE INDEX IF NOT EXISTS idx_geofences_receiver_id
      ON public.geofences (receiver_id);
  END IF;
END $$;

-- ============================================================================
-- 3. ALARM RETRY CAP, BACKOFF, DEAD-TOKEN PRUNING & DOSE RPC FIXES
-- ============================================================================

-- 3.1 Extend alarm_instances with retry metadata (no breaking CHECK changes)
ALTER TABLE IF EXISTS public.alarm_instances
  ADD COLUMN IF NOT EXISTS retry_count INT NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS next_retry_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS last_error_code TEXT;

-- Partial index for retryable scheduled alarms
DO $$
BEGIN
  IF to_regclass('public.alarm_instances') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_alarm_instances_due_retry
      ON public.alarm_instances (scheduled_time ASC, next_retry_at ASC)
      WHERE status = 'scheduled' AND retry_count < 3;
  END IF;
END $$;

-- 3.2 Upgrade claim_due_alarms(INT):
--     - Keeps exact first 5 return columns (id, title, receiver_id, caregiver_id,
--       receiver_fcm_token) and appends nullable (dosage, instructions, scheduled_for)
--       matching what trigger-alarms already reads!
--     - Uses to_jsonb(a) + guarded numeric regex for optional baseline columns
--       (task_id, dosage, instructions) so it never crashes on unknown schema.
--     - Respects retry_count < 3, next_retry_at backoff, and UNREGISTERED stop.
--     - Skips receivers with NULL/blank fcm_token so logged-out/tokenless devices
--       don't waste retries or silently escalate into false "missed" alarms.
DROP FUNCTION IF EXISTS public.claim_due_alarms(INT);
CREATE FUNCTION public.claim_due_alarms(
  p_batch_size INT DEFAULT 100
)
RETURNS TABLE (
  id TEXT,
  title TEXT,
  receiver_id UUID,
  caregiver_id UUID,
  receiver_fcm_token TEXT,
  dosage TEXT,
  instructions TEXT,
  scheduled_for TIMESTAMPTZ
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
    JOIN public.users usr ON usr.id = a.receiver_id
    WHERE a.status = 'scheduled'
      AND a.scheduled_time <= v_now
      AND COALESCE(a.retry_count, 0) < 3
      AND (a.next_retry_at IS NULL OR a.next_retry_at <= v_now)
      AND COALESCE(a.last_error_code, '') <> 'UNREGISTERED'
      AND NULLIF(trim(usr.fcm_token), '') IS NOT NULL
    ORDER BY a.scheduled_time ASC
    LIMIT v_limit
    FOR UPDATE OF a SKIP LOCKED
  ),
  updated AS (
    UPDATE public.alarm_instances a
    SET status = 'triggered',
        triggered_at = v_now,
        next_retry_at = NULL,
        updated_at = v_now
    FROM claimed c
    WHERE a.id = c.id
    RETURNING a.id, a.title, a.receiver_id, a.caregiver_id, a.scheduled_time, to_jsonb(a) AS row_json
  )
  SELECT
    u.id::TEXT,
    u.title,
    u.receiver_id,
    u.caregiver_id,
    usr.fcm_token,
    COALESCE(NULLIF(u.row_json ->> 'dosage', ''), t.dosage),
    COALESCE(NULLIF(u.row_json ->> 'instructions', ''), t.instructions),
    u.scheduled_time
  FROM updated u
  LEFT JOIN public.users usr ON usr.id = u.receiver_id
  LEFT JOIN public.tasks t
    ON (
      CASE
        WHEN (u.row_json ->> 'task_id') ~ '^[0-9]{1,18}$'
        THEN (u.row_json ->> 'task_id')::BIGINT
        ELSE NULL
      END
    ) = t.id;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_due_alarms(INT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_due_alarms(INT) TO service_role;

-- 3.3 Harden claim_missed_alarms(INT, INTERVAL):
--     - Keeps exact return signature.
--     - Verifies active care_links row BEFORE returning caregiver_fcm_token
--       (fixes post-unlink escalation leak).
--     - Respects retry_count < 3, next_retry_at, and UNREGISTERED stop.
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
      AND COALESCE(a.retry_count, 0) < 3
      AND (a.next_retry_at IS NULL OR a.next_retry_at <= v_now)
      AND COALESCE(a.last_error_code, '') <> 'UNREGISTERED'
    ORDER BY a.triggered_at ASC
    LIMIT v_limit
    FOR UPDATE SKIP LOCKED
  ),
  updated AS (
    UPDATE public.alarm_instances a
    SET status = 'missed',
        escalated_at = v_now,
        next_retry_at = NULL,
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
    CASE
      WHEN EXISTS (
        SELECT 1
        FROM public.care_links cl
        WHERE cl.caregiver_id = u.caregiver_id
          AND cl.receiver_id = u.receiver_id
      )
      THEN usr.fcm_token
      ELSE NULL
    END
  FROM updated u
  LEFT JOIN public.users usr ON usr.id = u.caregiver_id;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_missed_alarms(INT, INTERVAL) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_missed_alarms(INT, INTERVAL) TO service_role;

-- 3.4 Bounded retry & exponential backoff for release_failed_alarm:
--     Drop old 2-arg signature so 2-arg callers (legacy trigger-alarms) resolve
--     cleanly to the single 4-arg function via DEFAULT values (no 42725 ambiguity).
--     Leaves `status` unchanged once retry cap or UNREGISTERED is hit (avoids
--     breaking any baseline CHECK constraint on alarm_instances.status);
--     claim_* RPCs refuse to re-claim rows with retry_count >= 3 or UNREGISTERED.
DROP FUNCTION IF EXISTS public.release_failed_alarm(text, text);
CREATE FUNCTION public.release_failed_alarm(
  p_alarm_id text,
  p_kind text,
  p_error_code text DEFAULT NULL,
  p_max_retries int DEFAULT 3
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_cap int := LEAST(GREATEST(COALESCE(p_max_retries, 3), 1), 10);
  v_is_permanent boolean := upper(COALESCE(p_error_code, '')) = 'UNREGISTERED';
BEGIN
  IF p_kind = 'due' THEN
    UPDATE public.alarm_instances
    SET retry_count = COALESCE(retry_count, 0) + 1,
        last_error_code = left(p_error_code, 80),
        status = CASE
          WHEN v_is_permanent OR (COALESCE(retry_count, 0) + 1) >= v_cap THEN status
          ELSE 'scheduled'
        END,
        triggered_at = CASE
          WHEN v_is_permanent OR (COALESCE(retry_count, 0) + 1) >= v_cap THEN triggered_at
          ELSE NULL
        END,
        next_retry_at = CASE
          WHEN v_is_permanent OR (COALESCE(retry_count, 0) + 1) >= v_cap THEN NULL
          ELSE now() + (power(2, LEAST(COALESCE(retry_count, 0) + 1, 5)) * INTERVAL '1 minute')
        END,
        updated_at = now()
    WHERE id::text = p_alarm_id
      AND status = 'triggered'
      AND acknowledged_at IS NULL;
  ELSIF p_kind = 'missed' THEN
    UPDATE public.alarm_instances
    SET retry_count = COALESCE(retry_count, 0) + 1,
        last_error_code = left(p_error_code, 80),
        status = CASE
          WHEN v_is_permanent OR (COALESCE(retry_count, 0) + 1) >= v_cap THEN status
          ELSE 'triggered'
        END,
        escalated_at = CASE
          WHEN v_is_permanent OR (COALESCE(retry_count, 0) + 1) >= v_cap THEN escalated_at
          ELSE NULL
        END,
        next_retry_at = CASE
          WHEN v_is_permanent OR (COALESCE(retry_count, 0) + 1) >= v_cap THEN NULL
          ELSE now() + (power(2, LEAST(COALESCE(retry_count, 0) + 1, 5)) * INTERVAL '1 minute')
        END,
        updated_at = now()
    WHERE id::text = p_alarm_id
      AND status = 'missed';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.release_failed_alarm(text, text, text, int) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.release_failed_alarm(text, text, text, int) TO service_role;

-- 3.5 Race-safe dead FCM token pruning RPC (service_role only).
--     Only clears users.fcm_token if it still equals the rejected token, so a
--     freshly rotated token is never accidentally wiped.
CREATE OR REPLACE FUNCTION public.prune_dead_fcm_token(
  p_user_id uuid,
  p_token text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_updated int := 0;
BEGIN
  IF p_user_id IS NULL OR NULLIF(trim(p_token), '') IS NULL THEN
    RETURN false;
  END IF;

  UPDATE public.users
  SET fcm_token = NULL
  WHERE id = p_user_id
    AND fcm_token = p_token;

  GET DIAGNOSTICS v_updated = ROW_COUNT;
  RETURN v_updated > 0;
END;
$$;

REVOKE ALL ON FUNCTION public.prune_dead_fcm_token(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.prune_dead_fcm_token(uuid, text) TO service_role;

-- 3.6 Fix bump_task_schedule_version(): only bump schedule_version when
--     schedule-defining columns actually change (NOT completed_dates or
--     is_completed updates when a dose is marked taken).
CREATE OR REPLACE FUNCTION public.bump_task_schedule_version()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF (OLD.datetime IS DISTINCT FROM NEW.datetime)
     OR (OLD.local_time IS DISTINCT FROM NEW.local_time)
     OR (OLD.timezone_id IS DISTINCT FROM NEW.timezone_id)
     OR (OLD.repeat_type IS DISTINCT FROM NEW.repeat_type)
     OR (OLD.repeat_days IS DISTINCT FROM NEW.repeat_days)
     OR (OLD.alarm_enabled IS DISTINCT FROM NEW.alarm_enabled)
     OR (OLD.deleted_at IS DISTINCT FROM NEW.deleted_at)
     OR (OLD.title IS DISTINCT FROM NEW.title)
     OR (OLD.dosage IS DISTINCT FROM NEW.dosage)
     OR (OLD.instructions IS DISTINCT FROM NEW.instructions)
     OR (OLD.snooze_minutes IS DISTINCT FROM NEW.snooze_minutes)
     OR (OLD.max_snoozes IS DISTINCT FROM NEW.max_snoozes)
  THEN
    NEW.schedule_version := COALESCE(OLD.schedule_version, 1) + 1;
    NEW.updated_at := now();
  END IF;
  RETURN NEW;
END;
$$;

-- 3.7 Fix record_dose_event():
--     - Directional is_linked_caregiver() instead of bidirectional is_linked()
--     - Deterministic ORDER BY caregiver_id lookup
--     - Respects tasks.snooze_minutes (fallback 10, clamped 1..60) & enforces
--       tasks.max_snoozes (fallback 3)
--     - Uses coalesced v_local_date when updating tasks.completed_dates
--     - Handles unique_violation by re-locking and applying rank update if higher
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
  v_req_snooze_count INT := GREATEST(COALESCE(p_snooze_count, 0), 0);
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Unauthorized' USING ERRCODE = '42501';
  END IF;

  IF v_effective_status NOT IN ('scheduled', 'ringing', 'snoozed', 'taken', 'dismissed', 'missed', 'skipped') THEN
    RAISE EXCEPTION 'Invalid dose action: %', p_action USING ERRCODE = '22023';
  END IF;

  IF p_client_event_id IS NOT NULL THEN
    SELECT * INTO v_row FROM public.dose_logs WHERE client_event_id = p_client_event_id;
    IF FOUND THEN
      RETURN v_row;
    END IF;
  END IF;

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
        SELECT * INTO v_row FROM public.dose_logs WHERE client_event_id = p_client_event_id;
        IF FOUND THEN
          RETURN v_row;
        END IF;
      END IF;

      -- Re-lock the winning row and apply monotonic rank upgrade if needed.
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

-- 3.8 Fix TOCTOU race in record_dose_event_with_status() using a
--     transaction-scoped advisory lock on p_client_event_id.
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
    PERFORM pg_advisory_xact_lock(
      hashtextextended('dose_evt:' || p_client_event_id::text, 0)
    );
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

-- 3.9 Remove unindexed opportunistic DELETE from request_care_link_with_invite()
--     while preserving exact 42702 ambiguity fixes from 20261223010000.
--     Attempt log retention is now handled once daily by cleanup_old_eldercare_data().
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
  v_uid uuid := (SELECT auth.uid());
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

-- ============================================================================
-- 4. ZERO-COST RETENTION CLEANUP RPC (for daily pg_cron job)
--    Keeps Supabase Free Tier DB well under 500 MB.
--    IMPORTANT: NEVER deletes public.user_consents (retain >= 1 year for DPDP).
-- ============================================================================
CREATE OR REPLACE FUNCTION public.cleanup_old_eldercare_data()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_redeem_deleted int := 0;
  v_locations_deleted int := 0;
  v_alarms_deleted int := 0;
  v_doses_deleted int := 0;
  v_invites_deleted int := 0;
  v_loc_ts_col text;
BEGIN
  -- 1. Invite redeem attempts older than 7 days
  IF to_regclass('public.care_link_redeem_attempts') IS NOT NULL THEN
    DELETE FROM public.care_link_redeem_attempts
    WHERE attempted_at < now() - INTERVAL '7 days';
    GET DIAGNOSTICS v_redeem_deleted = ROW_COUNT;
  END IF;

  -- 2. Legacy location history table older than 14 days (detect timestamp column safely)
  IF to_regclass('public.locations') IS NOT NULL THEN
    SELECT column_name INTO v_loc_ts_col
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'locations'
      AND column_name IN ('created_at', 'updated_at', 'timestamp', 'recorded_at')
    ORDER BY array_position(ARRAY['created_at', 'recorded_at', 'timestamp', 'updated_at'], column_name::text)
    LIMIT 1;

    IF v_loc_ts_col IS NOT NULL THEN
      EXECUTE format(
        'DELETE FROM public.locations WHERE %I < now() - INTERVAL ''14 days''',
        v_loc_ts_col
      );
      GET DIAGNOSTICS v_locations_deleted = ROW_COUNT;
    END IF;
  END IF;

  -- 3. Terminal / exhausted alarm_instances older than 30 days
  IF to_regclass('public.alarm_instances') IS NOT NULL THEN
    DELETE FROM public.alarm_instances
    WHERE (
      status IN ('acknowledged', 'dismissed', 'missed', 'cancelled', 'completed')
      OR COALESCE(retry_count, 0) >= 3
      OR COALESCE(last_error_code, '') = 'UNREGISTERED'
    )
    AND COALESCE(updated_at, scheduled_time) < now() - INTERVAL '30 days';
    GET DIAGNOSTICS v_alarms_deleted = ROW_COUNT;
  END IF;

  -- 4. Historical dose_logs older than 90 days
  IF to_regclass('public.dose_logs') IS NOT NULL THEN
    DELETE FROM public.dose_logs
    WHERE scheduled_for < now() - INTERVAL '90 days';
    GET DIAGNOSTICS v_doses_deleted = ROW_COUNT;
  END IF;

  -- 5. Expired or revoked care_link_invites older than 30 days
  --    (only if not referenced by an active pending consent)
  IF to_regclass('public.care_link_invites') IS NOT NULL THEN
    DELETE FROM public.care_link_invites i
    WHERE i.status IN ('expired', 'revoked')
      AND i.expires_at < now() - INTERVAL '30 days'
      AND NOT EXISTS (
        SELECT 1 FROM public.care_link_consents c
        WHERE c.invite_id = i.id AND c.status = 'pending'
      );
    GET DIAGNOSTICS v_invites_deleted = ROW_COUNT;
  END IF;

  -- NOTE: public.user_consents is intentionally NOT deleted here (DPDP >= 1 year).

  RETURN jsonb_build_object(
    'redeem_attempts_deleted', v_redeem_deleted,
    'locations_deleted', v_locations_deleted,
    'alarm_instances_deleted', v_alarms_deleted,
    'dose_logs_deleted', v_doses_deleted,
    'invites_deleted', v_invites_deleted,
    'ran_at', now()
  );
END;
$$;

REVOKE ALL ON FUNCTION public.cleanup_old_eldercare_data() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cleanup_old_eldercare_data() TO service_role;

-- Refresh planner stats on tables present
DO $$
BEGIN
  IF to_regclass('public.care_links') IS NOT NULL THEN ANALYZE public.care_links; END IF;
  IF to_regclass('public.care_link_redeem_attempts') IS NOT NULL THEN ANALYZE public.care_link_redeem_attempts; END IF;
  IF to_regclass('public.alarm_instances') IS NOT NULL THEN ANALYZE public.alarm_instances; END IF;
  IF to_regclass('public.dose_logs') IS NOT NULL THEN ANALYZE public.dose_logs; END IF;
  IF to_regclass('public.tasks') IS NOT NULL THEN ANALYZE public.tasks; END IF;
END $$;
