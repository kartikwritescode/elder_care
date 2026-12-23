-- ============================================================================
-- NOT APPLIED — DRAFT REMEDIATION SQL FOR REVIEW ONLY
-- Do NOT run blindly on production. Export live schema first, test on staging,
-- and coordinate with Phase 2 client RPC migration (F-003).
-- ============================================================================

-- Helper predicate: is caller currently linked to receiver p_receiver_id?
CREATE OR REPLACE FUNCTION public.is_linked_caregiver(p_receiver_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.care_links cl
    WHERE cl.caregiver_id = auth.uid()
      AND cl.receiver_id = p_receiver_id
  );
$$;
REVOKE ALL ON FUNCTION public.is_linked_caregiver(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_linked_caregiver(UUID) TO authenticated, service_role;

-- ----------------------------------------------------------------------------
-- 1. Close INSERT bypass on public.users role trigger (F-017)
--    Existing trg_prevent_user_role_mutation only guards BEFORE UPDATE OF role!
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.prevent_user_role_insert()
RETURNS TRIGGER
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

-- DROP TRIGGER IF EXISTS trg_prevent_user_role_insert ON public.users;
-- CREATE TRIGGER trg_prevent_user_role_insert
--   BEFORE INSERT ON public.users
--   FOR EACH ROW
--   EXECUTE FUNCTION public.prevent_user_role_insert();

-- ----------------------------------------------------------------------------
-- 2. Strict RLS policies on public.users
--    Owners see/update their own safe columns. Linked partners only read
--    non-sensitive profile fields via a restricted view or RPC (avoid exposing
--    email, fcm_token, care_id to other users!).
-- ----------------------------------------------------------------------------
ALTER TABLE public.users ENABLE ROW LEVEL SECURITY;

-- CREATE POLICY users_select_own ON public.users
--   FOR SELECT TO authenticated
--   USING (auth.uid() = id);
--
-- CREATE POLICY users_insert_own ON public.users
--   FOR INSERT TO authenticated
--   WITH CHECK (auth.uid() = id AND role IS NULL);
--
-- CREATE POLICY users_update_own ON public.users
--   FOR UPDATE TO authenticated
--   USING (auth.uid() = id)
--   WITH CHECK (auth.uid() = id);
--
-- -- Expose only safe partner columns via SECURITY DEFINER RPC or view:
-- CREATE OR REPLACE FUNCTION public.get_linked_partner_profiles()
-- RETURNS TABLE (id UUID, full_name TEXT, role TEXT, profile_image TEXT, phone TEXT)
-- LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
--   SELECT u.id, u.full_name, u.role, u.profile_image, u.phone
--   FROM public.users u
--   WHERE EXISTS (
--     SELECT 1 FROM public.care_links cl
--     WHERE (cl.caregiver_id = auth.uid() AND cl.receiver_id = u.id)
--        OR (cl.receiver_id = auth.uid() AND cl.caregiver_id = u.id)
--   );
-- $$;

-- ----------------------------------------------------------------------------
-- 3. Strict RLS policies on public.care_links
--    Block direct client INSERT once Phase 2 invite/consent RPCs are live!
-- ----------------------------------------------------------------------------
ALTER TABLE public.care_links ENABLE ROW LEVEL SECURITY;

-- CREATE POLICY care_links_select_parties ON public.care_links
--   FOR SELECT TO authenticated
--   USING (auth.uid() = caregiver_id OR auth.uid() = receiver_id);
--
-- CREATE POLICY care_links_delete_parties ON public.care_links
--   FOR DELETE TO authenticated
--   USING (auth.uid() = caregiver_id OR auth.uid() = receiver_id);
-- -- NO INSERT / UPDATE policy for authenticated: writes go through
-- -- respond_care_link_consent() (SECURITY DEFINER) only.

-- ----------------------------------------------------------------------------
-- 4. Receiver-owned operational tables (owner + linked caregiver read; owner write)
--    Tables: user_locations, device_status, steps_data, mood_tracking,
--            health_vitals, sos_alerts
-- ----------------------------------------------------------------------------
-- Example for user_locations (adapt user_id column name per live schema):
-- ALTER TABLE public.user_locations ENABLE ROW LEVEL SECURITY;
-- CREATE POLICY user_locations_select ON public.user_locations
--   FOR SELECT TO authenticated
--   USING (auth.uid() = user_id OR public.is_linked_caregiver(user_id));
-- CREATE POLICY user_locations_write_own ON public.user_locations
--   FOR INSERT TO authenticated
--   WITH CHECK (auth.uid() = user_id);
-- CREATE POLICY user_locations_update_own ON public.user_locations
--   FOR UPDATE TO authenticated
--   USING (auth.uid() = user_id)
--   WITH CHECK (auth.uid() = user_id);

-- Example for sos_alerts (caregiver may also UPDATE handled=true only):
-- ALTER TABLE public.sos_alerts ENABLE ROW LEVEL SECURITY;
-- CREATE POLICY sos_alerts_select ON public.sos_alerts
--   FOR SELECT TO authenticated
--   USING (auth.uid() = user_id OR public.is_linked_caregiver(user_id));
-- CREATE POLICY sos_alerts_insert_own ON public.sos_alerts
--   FOR INSERT TO authenticated
--   WITH CHECK (auth.uid() = user_id);
-- CREATE POLICY sos_alerts_update_linked ON public.sos_alerts
--   FOR UPDATE TO authenticated
--   USING (auth.uid() = user_id OR public.is_linked_caregiver(user_id))
--   WITH CHECK (auth.uid() = user_id OR public.is_linked_caregiver(user_id));

-- ----------------------------------------------------------------------------
-- 5. Geofences (receiver reads; linked caregiver reads/writes/deletes)
-- ----------------------------------------------------------------------------
-- ALTER TABLE public.geofences ENABLE ROW LEVEL SECURITY;
-- CREATE POLICY geofences_select ON public.geofences
--   FOR SELECT TO authenticated
--   USING (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));
-- CREATE POLICY geofences_write_caregiver ON public.geofences
--   FOR ALL TO authenticated
--   USING (public.is_linked_caregiver(receiver_id))
--   WITH CHECK (public.is_linked_caregiver(receiver_id));

-- ----------------------------------------------------------------------------
-- 6. Tasks, Events, Alarm Instances (owner + linked caregiver)
--    Confirmed from TaskRepository / EventRepository: tasks & events use
--    receiver_id (NOT user_id). Verify alarm_instances columns from live dump.
-- ----------------------------------------------------------------------------
ALTER TABLE public.tasks ENABLE ROW LEVEL SECURITY;
-- CREATE POLICY tasks_select ON public.tasks
--   FOR SELECT TO authenticated
--   USING (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));
-- CREATE POLICY tasks_insert ON public.tasks
--   FOR INSERT TO authenticated
--   WITH CHECK (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));
-- CREATE POLICY tasks_update ON public.tasks
--   FOR UPDATE TO authenticated
--   USING (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id))
--   WITH CHECK (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));
-- CREATE POLICY tasks_delete ON public.tasks
--   FOR DELETE TO authenticated
--   USING (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));

ALTER TABLE public.events ENABLE ROW LEVEL SECURITY;
-- CREATE POLICY events_select ON public.events
--   FOR SELECT TO authenticated
--   USING (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));
-- CREATE POLICY events_insert ON public.events
--   FOR INSERT TO authenticated
--   WITH CHECK (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));
-- CREATE POLICY events_update ON public.events
--   FOR UPDATE TO authenticated
--   USING (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id))
--   WITH CHECK (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));
-- CREATE POLICY events_delete ON public.events
--   FOR DELETE TO authenticated
--   USING (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));

ALTER TABLE public.alarm_instances ENABLE ROW LEVEL SECURITY;
-- CREATE POLICY alarm_instances_select ON public.alarm_instances
--   FOR SELECT TO authenticated
--   USING (auth.uid() = receiver_id OR public.is_linked_caregiver(receiver_id));
-- CREATE POLICY alarm_instances_ack_receiver ON public.alarm_instances
--   FOR UPDATE TO authenticated
--   USING (auth.uid() = receiver_id)
--   WITH CHECK (auth.uid() = receiver_id);

-- ----------------------------------------------------------------------------
-- 7. Chat & Messages (membership-checked + get_direct_chat authz guard)
-- ----------------------------------------------------------------------------
-- ALTER TABLE public.chats ENABLE ROW LEVEL SECURITY;
-- ALTER TABLE public.chat_members ENABLE ROW LEVEL SECURITY;
-- ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;
--
-- Verify get_direct_chat(user_a UUID, user_b UUID) enforces:
--   1. auth.uid() IS NOT NULL
--   2. auth.uid() IN (user_a, user_b)
--   3. user_a <> user_b
--   4. EXISTS row in public.care_links linking (user_a, user_b)
--
-- CREATE POLICY messages_select_member ON public.messages
--   FOR SELECT TO authenticated
--   USING (EXISTS (
--     SELECT 1 FROM public.chat_members cm
--     WHERE cm.chat_id = messages.chat_id AND cm.user_id = auth.uid()
--   ));
-- CREATE POLICY messages_insert_sender_member ON public.messages
--   FOR INSERT TO authenticated
--   WITH CHECK (
--     sender_id = auth.uid()
--     AND EXISTS (
--       SELECT 1 FROM public.chat_members cm
--       WHERE cm.chat_id = messages.chat_id AND cm.user_id = auth.uid()
--     )
--   );

-- ----------------------------------------------------------------------------
-- 8. Supabase Realtime Private Broadcast Authorization (F-018)
--    Requires client channels to pass RealtimeChannelConfig(private: true).
-- ----------------------------------------------------------------------------
-- CREATE POLICY realtime_tracking_receive ON realtime.messages
--   FOR SELECT TO authenticated
--   USING (
--     realtime.topic() LIKE 'tracking:%'
--     AND (
--       substring(realtime.topic() FROM 10)::uuid = auth.uid()
--       OR public.is_linked_caregiver(substring(realtime.topic() FROM 10)::uuid)
--     )
--   );
-- CREATE POLICY realtime_tracking_send ON realtime.messages
--   FOR INSERT TO authenticated
--   WITH CHECK (
--     realtime.topic() = 'tracking:' || auth.uid()::text
--   );
