-- ============================================================================
-- ElderCare Security Audit — Schema, RLS, Grants, Functions, Triggers & Views
-- READ-ONLY diagnostic queries. Run in Supabase SQL Editor on STAGING.
-- Also includes a pgTAP RLS check template at the bottom (rolls back).
-- ============================================================================

-- 1. RLS enabled / forced status on all 27 application tables
--    (19 baseline + 8 migration-created; skips gracefully if optional tables do not exist)
WITH target_tables(tablename) AS (
  VALUES
    -- 19 baseline tables
    ('users'),
    ('care_links'),
    ('care_connections'),
    ('user_locations'),
    ('geofences'),
    ('sos_alerts'),
    ('tasks'),
    ('events'),
    ('mood_tracking'),
    ('steps_data'),
    ('health_vitals'),
    ('device_status'),
    ('alarm_instances'),
    ('chats'),
    ('chat_members'),
    ('messages'),
    ('appointments'),
    ('locations'),
    ('task_completions'),
    -- 8 migration-created tables
    ('care_link_invites'),
    ('care_link_consents'),
    ('care_link_redeem_attempts'),
    ('app_config'),
    ('user_consents'),
    ('cron_heartbeats'),
    ('dose_logs'),
    ('device_alarm_health')
)
SELECT
  t.tablename,
  c.oid IS NOT NULL AS table_exists,
  COALESCE(c.relrowsecurity, false) AS rls_enabled,
  COALESCE(c.relforcerowsecurity, false) AS rls_forced,
  CASE
    WHEN c.oid IS NULL THEN 'SKIP (table not deployed)'
    WHEN c.relrowsecurity THEN 'OK'
    ELSE 'FAIL (RLS DISABLED)'
  END AS audit_status
FROM target_tables t
LEFT JOIN pg_class c
  ON c.relname = t.tablename
  AND c.relnamespace = 'public'::regnamespace
ORDER BY t.tablename;

-- 2. All RLS policies in public & realtime schemas
SELECT schemaname, tablename, policyname, permissive, roles, cmd, qual, with_check
FROM pg_policies
WHERE schemaname IN ('public', 'realtime', 'storage')
ORDER BY schemaname, tablename, policyname;

-- 3. Table grants for anon / authenticated / public
SELECT table_schema, table_name, grantee, privilege_type
FROM information_schema.role_table_grants
WHERE table_schema = 'public'
  AND grantee IN ('PUBLIC', 'anon', 'authenticated')
ORDER BY table_name, grantee, privilege_type;

-- 4. Functions in public schema (highlight SECURITY DEFINER & search_path)
SELECT
  n.nspname AS schema,
  p.proname AS function_name,
  pg_get_function_identity_arguments(p.oid) AS args,
  p.prosecdef AS security_definer,
  p.proconfig AS config_settings,
  has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_exec,
  has_function_privilege('authenticated', p.oid, 'EXECUTE') AS auth_exec
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
ORDER BY p.prosecdef DESC, p.proname;

-- 5. Triggers in public schema
SELECT
  event_object_table AS table_name,
  trigger_name,
  action_timing,
  event_manipulation,
  action_statement
FROM information_schema.triggers
WHERE trigger_schema = 'public'
ORDER BY event_object_table, trigger_name;

-- 6. Views in public schema (check security_invoker!)
SELECT
  c.relname AS view_name,
  c.reloptions AS view_options,
  pg_get_userbyid(c.relowner) AS owner
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND c.relkind = 'v'
ORDER BY c.relname;
