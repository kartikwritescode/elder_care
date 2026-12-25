-- ============================================================================
-- Migration: 20261221010000_phase2_prod_security_hardening.sql
-- ElderCare Production Security Hardening (run AFTER 20261221000000, idempotent)
--
-- Fixes EVERY confirmed live P0/P1 finding from audit_json:
--   - F-027: Removes literal `OR true` from users_select_policy; adds
--            get_linked_partner_profiles() RPC for safe partner metadata
--   - F-017: Adds BEFORE INSERT role guard trigger on public.users
--   - F-028: Drops direct care_links_insert (links require invite + consent RPCs)
--   - F-005/F-030: Drops care_connections_authenticated_policy (auth.uid() IS NOT NULL)
--   - F-033: Drops `OR true` from chat_members_insert & `true` from chats_insert
--   - F-019: Hardens get_direct_chat(user_a, user_b) with auth.uid() + care_links
--            verification, chat creation, search_path, and revokes anon execute
--   - F-034: Revokes anon execute on all public functions, pins search_path,
--            and deduplicates overlapping public/authenticated policies on all 19 tables
--   - F-018: Adds realtime.messages policies for private tracking:<uid> broadcast
--            using directional is_linked_caregiver()
--   - F-020: Adds consent/invite listing RPCs, drops receiver_id from pre-consent
--            request_care_link_with_invite() response, and prunes stale attempts
--   - F-023: Adds release_failed_alarm() RPC for trigger-alarms retry safety
--   - Post-unlink & ownership hardening: removes caregiver_id bypass on
--            alarm_instances, switches receiver-owned tables to directional
--            is_linked_caregiver(), and blocks owner-column reassignment on UPDATE
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ============================================================================
-- 1. HARDEN HELPER & EXISTING PUBLIC FUNCTIONS (F-019, F-034)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.is_linked(target_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1
    FROM public.care_links cl
    WHERE (cl.caregiver_id = auth.uid() AND cl.receiver_id = target_user_id)
       OR (cl.receiver_id = auth.uid() AND cl.caregiver_id = target_user_id)
  );
$$;

CREATE OR REPLACE FUNCTION public.is_linked(user_a uuid, user_b uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.care_links cl
    WHERE (cl.caregiver_id = user_a AND cl.receiver_id = user_b)
       OR (cl.caregiver_id = user_b AND cl.receiver_id = user_a)
  );
$$;

-- Directional helper: true ONLY when auth.uid() is actively linked as caregiver
-- of target_receiver_id (prevents receivers accessing caregiver-owned rows).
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

CREATE OR REPLACE FUNCTION public.is_chat_member(target_chat_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1
    FROM public.chat_members cm
    WHERE cm.chat_id = target_chat_id
      AND cm.user_id = auth.uid()
  );
$$;

-- Hardened get_direct_chat: verifies caller is a participant AND actively linked,
-- creates the chat + both members atomically if absent, pins search_path.
CREATE OR REPLACE FUNCTION public.get_direct_chat(user_a uuid, user_b uuid)
RETURNS TABLE(chat_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_chat_id uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  IF user_a IS NULL OR user_b IS NULL OR user_a = user_b THEN
    RAISE EXCEPTION 'Invalid chat participants' USING ERRCODE = '22023';
  END IF;

  IF v_uid <> user_a AND v_uid <> user_b THEN
    RAISE EXCEPTION 'Forbidden' USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.care_links cl
    WHERE (cl.caregiver_id = user_a AND cl.receiver_id = user_b)
       OR (cl.caregiver_id = user_b AND cl.receiver_id = user_a)
  ) THEN
    RAISE EXCEPTION 'Users are not linked' USING ERRCODE = '42501';
  END IF;

  -- Serialize creation per pair using advisory transaction lock
  PERFORM pg_advisory_xact_lock(
    hashtext(least(user_a::text, user_b::text) || ':' || greatest(user_a::text, user_b::text))
  );

  SELECT cm1.chat_id INTO v_chat_id
  FROM public.chat_members cm1
  JOIN public.chat_members cm2 ON cm1.chat_id = cm2.chat_id
  WHERE cm1.user_id = user_a
    AND cm2.user_id = user_b
  LIMIT 1;

  IF v_chat_id IS NULL THEN
    INSERT INTO public.chats DEFAULT VALUES
    RETURNING id INTO v_chat_id;

    INSERT INTO public.chat_members (chat_id, user_id)
    VALUES (v_chat_id, user_a), (v_chat_id, user_b)
    ON CONFLICT DO NOTHING;
  END IF;

  RETURN QUERY SELECT v_chat_id;
END;
$$;

-- Safe linked partner profile RPC (never exposes email, care_id, or fcm_token)
CREATE OR REPLACE FUNCTION public.get_linked_partner_profiles()
RETURNS TABLE (
  id uuid,
  full_name text,
  role text,
  profile_image text,
  phone text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT u.id, u.full_name, u.role, u.profile_image, u.phone
  FROM public.users u
  WHERE auth.uid() IS NOT NULL
    AND EXISTS (
      SELECT 1
      FROM public.care_links cl
      WHERE (cl.caregiver_id = auth.uid() AND cl.receiver_id = u.id)
         OR (cl.receiver_id = auth.uid() AND cl.caregiver_id = u.id)
    );
$$;

-- Revoke anon execute across public functions (F-034)
REVOKE ALL ON FUNCTION public.get_direct_chat(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_direct_chat(uuid, uuid) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_linked_partner_profiles() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_linked_partner_profiles() TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.is_chat_member(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_chat_member(uuid) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.is_linked(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_linked(uuid) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.is_linked(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_linked(uuid, uuid) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.is_linked_caregiver(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_linked_caregiver(uuid) TO authenticated, service_role;

-- Pin search_path on trigger helper functions & revoke anon execute
DO $$
BEGIN
  IF to_regprocedure('public.set_updated_at()') IS NOT NULL THEN
    ALTER FUNCTION public.set_updated_at() SET search_path = public, pg_temp;
    REVOKE ALL ON FUNCTION public.set_updated_at() FROM PUBLIC, anon;
  END IF;
  IF to_regprocedure('public.update_updated_at_column()') IS NOT NULL THEN
    ALTER FUNCTION public.update_updated_at_column() SET search_path = public, pg_temp;
    REVOKE ALL ON FUNCTION public.update_updated_at_column() FROM PUBLIC, anon;
  END IF;
END $$;

-- ============================================================================
-- 2. PREVENT ROLE INSERT & UPDATE BYPASS ON public.users (F-017, F-030)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.prevent_user_role_insert()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF COALESCE(auth.role(), '') = 'service_role'
     OR current_setting('request.jwt.claims', true) IS NULL THEN
    RETURN NEW;
  END IF;

  IF NEW.role IS NOT NULL THEN
    RAISE EXCEPTION 'Role must be assigned via assign_user_role() after signup'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_prevent_user_role_insert ON public.users;
CREATE TRIGGER trg_prevent_user_role_insert
  BEFORE INSERT ON public.users
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_user_role_insert();

-- Ensure care_id cannot be arbitrarily rewritten once assigned
CREATE OR REPLACE FUNCTION public.prevent_user_care_id_change()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF COALESCE(auth.role(), '') = 'service_role'
     OR current_setting('request.jwt.claims', true) IS NULL THEN
    RETURN NEW;
  END IF;

  IF OLD.care_id IS NOT NULL AND NEW.care_id IS DISTINCT FROM OLD.care_id THEN
    RAISE EXCEPTION 'care_id cannot be modified once assigned'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_prevent_user_care_id_change ON public.users;
CREATE TRIGGER trg_prevent_user_care_id_change
  BEFORE UPDATE OF care_id ON public.users
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_user_care_id_change();

-- Generic guard blocking client-side reassignment of owner/FK columns on UPDATE
-- (e.g., prevents moving a task/geofence/SOS/alarm row to another user_id/receiver_id
-- or spoofing messages.sender_id / moving messages between chats).
CREATE OR REPLACE FUNCTION public.prevent_owner_column_change()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
  v_col text := TG_ARGV[0];
BEGIN
  IF COALESCE(auth.role(), '') = 'service_role'
     OR current_setting('request.jwt.claims', true) IS NULL THEN
    RETURN NEW;
  END IF;

  IF (to_jsonb(NEW) ->> v_col) IS DISTINCT FROM (to_jsonb(OLD) ->> v_col) THEN
    RAISE EXCEPTION 'Cannot reassign ownership column %', v_col
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;

-- ============================================================================
-- 3. CONSOLIDATE & LOCK DOWN RLS ON ALL 19 PUBLIC TABLES
-- ============================================================================

-- 3.1 public.users (REMOVE `OR true` — F-027)
ALTER TABLE public.users ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Users can view own profile" ON public.users;
DROP POLICY IF EXISTS "Users can update own profile" ON public.users;
DROP POLICY IF EXISTS users_insert_policy ON public.users;
DROP POLICY IF EXISTS users_select_policy ON public.users;
DROP POLICY IF EXISTS users_update_policy ON public.users;
DROP POLICY IF EXISTS users_select_own ON public.users;
DROP POLICY IF EXISTS users_insert_own ON public.users;
DROP POLICY IF EXISTS users_update_own ON public.users;

CREATE POLICY users_select_own
  ON public.users FOR SELECT TO authenticated
  USING (auth.uid() = id);

CREATE POLICY users_insert_own
  ON public.users FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = id AND role IS NULL);

CREATE POLICY users_update_own
  ON public.users FOR UPDATE TO authenticated
  USING (auth.uid() = id)
  WITH CHECK (auth.uid() = id);

-- 3.2 public.care_links (BLOCK direct INSERT — F-028; links via consent RPC only)
ALTER TABLE public.care_links ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS care_links_insert ON public.care_links;
DROP POLICY IF EXISTS care_links_select ON public.care_links;
DROP POLICY IF EXISTS care_links_delete ON public.care_links;
DROP POLICY IF EXISTS care_links_select_parties ON public.care_links;
DROP POLICY IF EXISTS care_links_delete_parties ON public.care_links;

CREATE POLICY care_links_select_parties
  ON public.care_links FOR SELECT TO authenticated
  USING (auth.uid() = caregiver_id OR auth.uid() = receiver_id);

CREATE POLICY care_links_delete_parties
  ON public.care_links FOR DELETE TO authenticated
  USING (auth.uid() = caregiver_id OR auth.uid() = receiver_id);

-- 3.3 public.care_connections (DROP `auth.uid() IS NOT NULL` — F-005, F-030)
ALTER TABLE public.care_connections ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS care_connections_authenticated_policy ON public.care_connections;
DROP POLICY IF EXISTS "Allow authenticated users full access to own connections" ON public.care_connections;
DROP POLICY IF EXISTS care_connections_select_own ON public.care_connections;
DROP POLICY IF EXISTS care_connections_insert_own ON public.care_connections;
DROP POLICY IF EXISTS care_connections_update_own ON public.care_connections;
DROP POLICY IF EXISTS care_connections_delete_own ON public.care_connections;

CREATE POLICY care_connections_select_own
  ON public.care_connections FOR SELECT TO authenticated
  USING (auth.uid() = caregiver_id OR auth.uid() = receiver_id);

CREATE POLICY care_connections_delete_own
  ON public.care_connections FOR DELETE TO authenticated
  USING (auth.uid() = caregiver_id OR auth.uid() = receiver_id);

-- 3.4 public.chats & public.chat_members (DROP `OR true` & `true` — F-033)
ALTER TABLE public.chats ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "User can view chats they belong to" ON public.chats;
DROP POLICY IF EXISTS "Users can create chats" ON public.chats;
DROP POLICY IF EXISTS chats_insert ON public.chats;
DROP POLICY IF EXISTS chats_select ON public.chats;
DROP POLICY IF EXISTS chats_select_member ON public.chats;

CREATE POLICY chats_select_member
  ON public.chats FOR SELECT TO authenticated
  USING (public.is_chat_member(id));

ALTER TABLE public.chat_members ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS chat_members_insert ON public.chat_members;
DROP POLICY IF EXISTS chat_members_select ON public.chat_members;
DROP POLICY IF EXISTS chat_members_select_member ON public.chat_members;

CREATE POLICY chat_members_select_member
  ON public.chat_members FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_chat_member(chat_id));

-- 3.5 public.messages (strict membership + sender check)
ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Chat members can send messages" ON public.messages;
DROP POLICY IF EXISTS "Chat members can view messages" ON public.messages;
DROP POLICY IF EXISTS messages_insert ON public.messages;
DROP POLICY IF EXISTS messages_select ON public.messages;
DROP POLICY IF EXISTS messages_update ON public.messages;
DROP POLICY IF EXISTS messages_select_member ON public.messages;
DROP POLICY IF EXISTS messages_insert_sender_member ON public.messages;
DROP POLICY IF EXISTS messages_update_member ON public.messages;

CREATE POLICY messages_select_member
  ON public.messages FOR SELECT TO authenticated
  USING (public.is_chat_member(chat_id));

CREATE POLICY messages_insert_sender_member
  ON public.messages FOR INSERT TO authenticated
  WITH CHECK (sender_id = auth.uid() AND public.is_chat_member(chat_id));

CREATE POLICY messages_update_member
  ON public.messages FOR UPDATE TO authenticated
  USING (public.is_chat_member(chat_id))
  WITH CHECK (public.is_chat_member(chat_id));

DROP TRIGGER IF EXISTS trg_messages_lock_chat_id ON public.messages;
CREATE TRIGGER trg_messages_lock_chat_id
  BEFORE UPDATE ON public.messages
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('chat_id');

DROP TRIGGER IF EXISTS trg_messages_lock_sender_id ON public.messages;
CREATE TRIGGER trg_messages_lock_sender_id
  BEFORE UPDATE ON public.messages
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('sender_id');

-- 3.6 public.user_locations & public.locations
ALTER TABLE public.user_locations ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Linked caregiver can view location" ON public.user_locations;
DROP POLICY IF EXISTS "User updates own location" ON public.user_locations;
DROP POLICY IF EXISTS user_locations_select ON public.user_locations;
DROP POLICY IF EXISTS user_locations_upsert ON public.user_locations;
DROP POLICY IF EXISTS user_locations_select_own_or_linked ON public.user_locations;
DROP POLICY IF EXISTS user_locations_insert_own ON public.user_locations;
DROP POLICY IF EXISTS user_locations_update_own ON public.user_locations;

CREATE POLICY user_locations_select_own_or_linked
  ON public.user_locations FOR SELECT TO authenticated
  USING (auth.uid() = user_id OR public.is_linked_caregiver(user_id));

CREATE POLICY user_locations_insert_own
  ON public.user_locations FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY user_locations_update_own
  ON public.user_locations FOR UPDATE TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

DROP TRIGGER IF EXISTS trg_user_locations_lock_owner ON public.user_locations;
CREATE TRIGGER trg_user_locations_lock_owner
  BEFORE UPDATE ON public.user_locations
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('user_id');

ALTER TABLE public.locations ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS locations_all ON public.locations;
DROP POLICY IF EXISTS locations_select_own_or_linked ON public.locations;
DROP POLICY IF EXISTS locations_write_own ON public.locations;
DROP POLICY IF EXISTS locations_update_own ON public.locations;

CREATE POLICY locations_select_own_or_linked
  ON public.locations FOR SELECT TO authenticated
  USING (auth.uid() = user_id OR public.is_linked_caregiver(user_id));

CREATE POLICY locations_write_own
  ON public.locations FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY locations_update_own
  ON public.locations FOR UPDATE TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

DROP TRIGGER IF EXISTS trg_locations_lock_owner ON public.locations;
CREATE TRIGGER trg_locations_lock_owner
  BEFORE UPDATE ON public.locations
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('user_id');

-- 3.7 public.geofences (receiver read; linked caregiver or receiver write)
ALTER TABLE public.geofences ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Linked caregiver can view geofence" ON public.geofences;
DROP POLICY IF EXISTS "Receiver manages geofence" ON public.geofences;
DROP POLICY IF EXISTS geofences_all ON public.geofences;
DROP POLICY IF EXISTS geofences_select_own_or_linked ON public.geofences;
DROP POLICY IF EXISTS geofences_insert_own_or_linked ON public.geofences;
DROP POLICY IF EXISTS geofences_update_own_or_linked ON public.geofences;
DROP POLICY IF EXISTS geofences_delete_own_or_linked ON public.geofences;

CREATE POLICY geofences_select_own_or_linked
  ON public.geofences FOR SELECT TO authenticated
  USING (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));

CREATE POLICY geofences_insert_own_or_linked
  ON public.geofences FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));

CREATE POLICY geofences_update_own_or_linked
  ON public.geofences FOR UPDATE TO authenticated
  USING (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id))
  WITH CHECK (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));

CREATE POLICY geofences_delete_own_or_linked
  ON public.geofences FOR DELETE TO authenticated
  USING (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));

DROP TRIGGER IF EXISTS trg_geofences_lock_owner ON public.geofences;
CREATE TRIGGER trg_geofences_lock_owner
  BEFORE UPDATE ON public.geofences
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('receiver_id');

-- 3.8 public.sos_alerts (owner inserts; owner or linked caregiver reads & updates handled)
ALTER TABLE public.sos_alerts ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Linked caregiver can view SOS" ON public.sos_alerts;
DROP POLICY IF EXISTS "Receiver can insert own SOS" ON public.sos_alerts;
DROP POLICY IF EXISTS "receiver can send sos" ON public.sos_alerts;
DROP POLICY IF EXISTS sos_alerts_all ON public.sos_alerts;
DROP POLICY IF EXISTS sos_alerts_select_own_or_linked ON public.sos_alerts;
DROP POLICY IF EXISTS sos_alerts_insert_own ON public.sos_alerts;
DROP POLICY IF EXISTS sos_alerts_update_own_or_linked ON public.sos_alerts;

CREATE POLICY sos_alerts_select_own_or_linked
  ON public.sos_alerts FOR SELECT TO authenticated
  USING (auth.uid() = user_id OR public.is_linked_caregiver(user_id));

CREATE POLICY sos_alerts_insert_own
  ON public.sos_alerts FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE POLICY sos_alerts_update_own_or_linked
  ON public.sos_alerts FOR UPDATE TO authenticated
  USING (auth.uid() = user_id OR public.is_linked_caregiver(user_id))
  WITH CHECK (auth.uid() = user_id OR public.is_linked_caregiver(user_id));

DROP TRIGGER IF EXISTS trg_sos_alerts_lock_owner ON public.sos_alerts;
CREATE TRIGGER trg_sos_alerts_lock_owner
  BEFORE UPDATE ON public.sos_alerts
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('user_id');

-- 3.9 public.device_status, mood_tracking, steps_data, health_vitals
ALTER TABLE public.device_status ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS device_status_all ON public.device_status;
DROP POLICY IF EXISTS device_status_insert ON public.device_status;
DROP POLICY IF EXISTS device_status_select ON public.device_status;
DROP POLICY IF EXISTS device_status_update ON public.device_status;
DROP POLICY IF EXISTS device_status_select_own_or_linked ON public.device_status;
DROP POLICY IF EXISTS device_status_insert_own ON public.device_status;
DROP POLICY IF EXISTS device_status_update_own ON public.device_status;

CREATE POLICY device_status_select_own_or_linked
  ON public.device_status FOR SELECT TO authenticated
  USING (auth.uid() = user_id OR public.is_linked_caregiver(user_id));
CREATE POLICY device_status_insert_own
  ON public.device_status FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = user_id);
CREATE POLICY device_status_update_own
  ON public.device_status FOR UPDATE TO authenticated
  USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

DROP TRIGGER IF EXISTS trg_device_status_lock_owner ON public.device_status;
CREATE TRIGGER trg_device_status_lock_owner
  BEFORE UPDATE ON public.device_status
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('user_id');

ALTER TABLE public.mood_tracking ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS mood_insert ON public.mood_tracking;
DROP POLICY IF EXISTS mood_select ON public.mood_tracking;
DROP POLICY IF EXISTS mood_tracking_all ON public.mood_tracking;
DROP POLICY IF EXISTS mood_update ON public.mood_tracking;
DROP POLICY IF EXISTS mood_tracking_select_own_or_linked ON public.mood_tracking;
DROP POLICY IF EXISTS mood_tracking_insert_own ON public.mood_tracking;
DROP POLICY IF EXISTS mood_tracking_update_own ON public.mood_tracking;

CREATE POLICY mood_tracking_select_own_or_linked
  ON public.mood_tracking FOR SELECT TO authenticated
  USING (auth.uid() = user_id OR public.is_linked_caregiver(user_id));
CREATE POLICY mood_tracking_insert_own
  ON public.mood_tracking FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = user_id);
CREATE POLICY mood_tracking_update_own
  ON public.mood_tracking FOR UPDATE TO authenticated
  USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

DROP TRIGGER IF EXISTS trg_mood_tracking_lock_owner ON public.mood_tracking;
CREATE TRIGGER trg_mood_tracking_lock_owner
  BEFORE UPDATE ON public.mood_tracking
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('user_id');

ALTER TABLE public.steps_data ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS steps_data_all ON public.steps_data;
DROP POLICY IF EXISTS steps_data_select_own_or_linked ON public.steps_data;
DROP POLICY IF EXISTS steps_data_insert_own ON public.steps_data;
DROP POLICY IF EXISTS steps_data_update_own ON public.steps_data;

CREATE POLICY steps_data_select_own_or_linked
  ON public.steps_data FOR SELECT TO authenticated
  USING (auth.uid() = user_id OR public.is_linked_caregiver(user_id));
CREATE POLICY steps_data_insert_own
  ON public.steps_data FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = user_id);
CREATE POLICY steps_data_update_own
  ON public.steps_data FOR UPDATE TO authenticated
  USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

DROP TRIGGER IF EXISTS trg_steps_data_lock_owner ON public.steps_data;
CREATE TRIGGER trg_steps_data_lock_owner
  BEFORE UPDATE ON public.steps_data
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('user_id');

ALTER TABLE public.health_vitals ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Linked caregiver can view vitals" ON public.health_vitals;
DROP POLICY IF EXISTS "Owner can manage vitals" ON public.health_vitals;
DROP POLICY IF EXISTS health_vitals_all ON public.health_vitals;
DROP POLICY IF EXISTS health_vitals_select_own_or_linked ON public.health_vitals;
DROP POLICY IF EXISTS health_vitals_insert_own ON public.health_vitals;
DROP POLICY IF EXISTS health_vitals_update_own ON public.health_vitals;

CREATE POLICY health_vitals_select_own_or_linked
  ON public.health_vitals FOR SELECT TO authenticated
  USING (auth.uid() = user_id OR public.is_linked_caregiver(user_id));
CREATE POLICY health_vitals_insert_own
  ON public.health_vitals FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = user_id);
CREATE POLICY health_vitals_update_own
  ON public.health_vitals FOR UPDATE TO authenticated
  USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);

DROP TRIGGER IF EXISTS trg_health_vitals_lock_owner ON public.health_vitals;
CREATE TRIGGER trg_health_vitals_lock_owner
  BEFORE UPDATE ON public.health_vitals
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('user_id');

-- 3.10 public.tasks, task_completions, events, appointments, alarm_instances
ALTER TABLE public.tasks ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Linked caregiver can view tasks" ON public.tasks;
DROP POLICY IF EXISTS "Receiver manages own tasks" ON public.tasks;
DROP POLICY IF EXISTS tasks_delete ON public.tasks;
DROP POLICY IF EXISTS tasks_insert ON public.tasks;
DROP POLICY IF EXISTS tasks_select ON public.tasks;
DROP POLICY IF EXISTS tasks_update ON public.tasks;
DROP POLICY IF EXISTS tasks_select_own_or_linked ON public.tasks;
DROP POLICY IF EXISTS tasks_insert_own_or_linked ON public.tasks;
DROP POLICY IF EXISTS tasks_update_own_or_linked ON public.tasks;
DROP POLICY IF EXISTS tasks_delete_own_or_linked ON public.tasks;

CREATE POLICY tasks_select_own_or_linked
  ON public.tasks FOR SELECT TO authenticated
  USING (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
CREATE POLICY tasks_insert_own_or_linked
  ON public.tasks FOR INSERT TO authenticated
  WITH CHECK (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
CREATE POLICY tasks_update_own_or_linked
  ON public.tasks FOR UPDATE TO authenticated
  USING (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id))
  WITH CHECK (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
CREATE POLICY tasks_delete_own_or_linked
  ON public.tasks FOR DELETE TO authenticated
  USING (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));

DROP TRIGGER IF EXISTS trg_tasks_lock_owner ON public.tasks;
CREATE TRIGGER trg_tasks_lock_owner
  BEFORE UPDATE ON public.tasks
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('receiver_id');

ALTER TABLE public.task_completions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS task_completions_all ON public.task_completions;
DROP POLICY IF EXISTS task_completions_own_or_linked ON public.task_completions;

CREATE POLICY task_completions_own_or_linked
  ON public.task_completions FOR ALL TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.tasks t
    WHERE t.id = task_completions.task_id
      AND (t.receiver_id = auth.uid() OR public.is_linked_caregiver(t.receiver_id))
  ))
  WITH CHECK (EXISTS (
    SELECT 1 FROM public.tasks t
    WHERE t.id = task_completions.task_id
      AND (t.receiver_id = auth.uid() OR public.is_linked_caregiver(t.receiver_id))
  ));

ALTER TABLE public.events ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Receiver and linked caregiver can access events" ON public.events;
DROP POLICY IF EXISTS events_all ON public.events;
DROP POLICY IF EXISTS events_select_own_or_linked ON public.events;
DROP POLICY IF EXISTS events_insert_own_or_linked ON public.events;
DROP POLICY IF EXISTS events_update_own_or_linked ON public.events;
DROP POLICY IF EXISTS events_delete_own_or_linked ON public.events;

CREATE POLICY events_select_own_or_linked
  ON public.events FOR SELECT TO authenticated
  USING (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
CREATE POLICY events_insert_own_or_linked
  ON public.events FOR INSERT TO authenticated
  WITH CHECK (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
CREATE POLICY events_update_own_or_linked
  ON public.events FOR UPDATE TO authenticated
  USING (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id))
  WITH CHECK (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
CREATE POLICY events_delete_own_or_linked
  ON public.events FOR DELETE TO authenticated
  USING (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));

DROP TRIGGER IF EXISTS trg_events_lock_owner ON public.events;
CREATE TRIGGER trg_events_lock_owner
  BEFORE UPDATE ON public.events
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('receiver_id');

ALTER TABLE public.appointments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Linked caregiver can view appointments" ON public.appointments;
DROP POLICY IF EXISTS "Owner manages appointments" ON public.appointments;
DROP POLICY IF EXISTS appointments_all ON public.appointments;
DROP POLICY IF EXISTS appointments_own_or_linked ON public.appointments;

CREATE POLICY appointments_own_or_linked
  ON public.appointments FOR ALL TO authenticated
  USING (user_id = auth.uid() OR public.is_linked_caregiver(user_id))
  WITH CHECK (user_id = auth.uid() OR public.is_linked_caregiver(user_id));

DROP TRIGGER IF EXISTS trg_appointments_lock_owner ON public.appointments;
CREATE TRIGGER trg_appointments_lock_owner
  BEFORE UPDATE ON public.appointments
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('user_id');

ALTER TABLE public.alarm_instances ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Linked caregiver can view alarms" ON public.alarm_instances;
DROP POLICY IF EXISTS "Receiver owns alarm instances" ON public.alarm_instances;
DROP POLICY IF EXISTS alarm_instances_all ON public.alarm_instances;
DROP POLICY IF EXISTS alarm_instances_select_own_or_linked ON public.alarm_instances;
DROP POLICY IF EXISTS alarm_instances_insert_own_or_linked ON public.alarm_instances;
DROP POLICY IF EXISTS alarm_instances_update_own_or_linked ON public.alarm_instances;
DROP POLICY IF EXISTS alarm_instances_delete_own_or_linked ON public.alarm_instances;

-- Strictly require active care_links row; do NOT allow former caregiver_id after unlink.
CREATE POLICY alarm_instances_select_own_or_linked
  ON public.alarm_instances FOR SELECT TO authenticated
  USING (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
CREATE POLICY alarm_instances_insert_own_or_linked
  ON public.alarm_instances FOR INSERT TO authenticated
  WITH CHECK (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
CREATE POLICY alarm_instances_update_own_or_linked
  ON public.alarm_instances FOR UPDATE TO authenticated
  USING (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id))
  WITH CHECK (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
CREATE POLICY alarm_instances_delete_own_or_linked
  ON public.alarm_instances FOR DELETE TO authenticated
  USING (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));

DROP TRIGGER IF EXISTS trg_alarm_instances_lock_owner ON public.alarm_instances;
CREATE TRIGGER trg_alarm_instances_lock_owner
  BEFORE UPDATE ON public.alarm_instances
  FOR EACH ROW
  EXECUTE FUNCTION public.prevent_owner_column_change('receiver_id');

-- ============================================================================
-- 4. HELPER RPCS FOR INVITE/CONSENT UI & ALARM RETRY (F-020, F-023)
-- ============================================================================
CREATE OR REPLACE FUNCTION public.get_pending_care_link_consents()
RETURNS TABLE (
  consent_id uuid,
  caregiver_id uuid,
  caregiver_name text,
  expires_at timestamptz,
  created_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT
    c.id,
    c.caregiver_id,
    COALESCE(u.full_name, 'Caregiver'),
    c.expires_at,
    c.created_at
  FROM public.care_link_consents c
  LEFT JOIN public.users u ON u.id = c.caregiver_id
  WHERE c.receiver_id = auth.uid()
    AND c.status = 'pending'
    AND c.expires_at > now()
  ORDER BY c.created_at DESC;
$$;

REVOKE ALL ON FUNCTION public.get_pending_care_link_consents() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_pending_care_link_consents() TO authenticated, service_role;

-- Hide receiver_id from pre-consent redeem response and prune stale attempts (F-020).
-- Must DROP first because RETURNS TABLE column list changed vs Phase 1 migration.
-- Verified client callers (care_link_controller.dart, linked_users_controller.dart)
-- read only `ok` and `error_message`.
DROP FUNCTION IF EXISTS public.request_care_link_with_invite(text);
CREATE FUNCTION public.request_care_link_with_invite(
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

  SELECT role INTO v_role FROM public.users WHERE id = v_uid;
  IF v_role IS DISTINCT FROM 'caregiver' THEN
    RAISE EXCEPTION 'Only caregivers can redeem care link invites'
      USING ERRCODE = '42501';
  END IF;

  -- Opportunistic bounded retention cleanup for redeem attempt logs (>7 days)
  DELETE FROM public.care_link_redeem_attempts
  WHERE attempted_at < now() - INTERVAL '7 days';

  SELECT count(*) INTO v_failed_recent
  FROM public.care_link_redeem_attempts
  WHERE caller_id = v_uid
    AND succeeded = false
    AND attempted_at >= now() - INTERVAL '15 minutes';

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
      UPDATE public.care_link_invites SET status = 'expired' WHERE id = v_invite.id;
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
    RETURN QUERY SELECT false, NULL::uuid, NULL::text, NULL::timestamptz,
      'A link request is already pending approval.'::text;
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

  RETURN QUERY SELECT true, v_consent_id, 'pending'::text, v_consent_expires, NULL::text;
END;
$$;

REVOKE ALL ON FUNCTION public.request_care_link_with_invite(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.request_care_link_with_invite(text) TO authenticated, service_role;

-- Release failed alarm claims back for bounded retry in trigger-alarms (F-023)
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
    SET status = 'scheduled', triggered_at = NULL, updated_at = now()
    WHERE id::text = p_alarm_id AND status = 'triggered' AND acknowledged_at IS NULL;
  ELSIF p_kind = 'missed' THEN
    UPDATE public.alarm_instances
    SET status = 'triggered', escalated_at = NULL, updated_at = now()
    WHERE id::text = p_alarm_id AND status = 'missed';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.release_failed_alarm(text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.release_failed_alarm(text, text) TO service_role;

-- ============================================================================
-- 5. SUPABASE REALTIME PRIVATE BROADCAST AUTHORIZATION (F-018)
--    Pairs with RealtimeChannelConfig(private: true) in Flutter client.
-- ============================================================================
DO $$
BEGIN
  IF to_regclass('realtime.messages') IS NOT NULL THEN
    DROP POLICY IF EXISTS realtime_tracking_receive ON realtime.messages;
    DROP POLICY IF EXISTS realtime_tracking_send ON realtime.messages;

    CREATE POLICY realtime_tracking_receive
      ON realtime.messages FOR SELECT TO authenticated
      USING (
        realtime.topic() LIKE 'tracking:%'
        AND substring(realtime.topic() FROM 10) ~ '^[0-9a-fA-F-]{36}$'
        AND (
          substring(realtime.topic() FROM 10)::uuid = auth.uid()
          OR public.is_linked_caregiver(substring(realtime.topic() FROM 10)::uuid)
        )
      );

    CREATE POLICY realtime_tracking_send
      ON realtime.messages FOR INSERT TO authenticated
      WITH CHECK (
        realtime.topic() = 'tracking:' || auth.uid()::text
      );
  END IF;
END $$;
