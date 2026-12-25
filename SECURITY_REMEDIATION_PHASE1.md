# ElderCare Security Remediation — Phase 1 Manual & Dashboard Steps

This document lists every dashboard, CLI, and database step required after applying the Phase 1 code and migration changes.

---

## 1. Rotate Leaked Secrets (URGENT — Do First)

1. **Cloudinary** (`dwfowhzwn`):
   - Open Cloudinary Console → **Settings → Access Keys**.
   - **Revoke / rotate** the previously embedded API key & secret (formerly in `lib/app/utils/constants.dart`).
   - Generate a new API Key & API Secret (do **NOT** commit or place in any Dart file).
   - Open **Settings → Upload → Upload Presets** and **disable or delete** the unsigned preset `dashsocial` (or switch it to **Signed**) once the updated app is rolled out so unauthenticated clients cannot upload to your cloud.
2. **Facebook / Meta App Secret**:
   - Open Meta Developer Console → **App Settings → Basic**.
   - **Reset** the App Secret (formerly stored as `fbsecret` in `lib/app/utils/constants.dart`).
   - Paste the new App Secret **only** into **Supabase Dashboard → Authentication → Providers → Facebook**.
3. **CRON_SECRET**:
   - Generate a high-entropy secret locally (e.g., 32+ random bytes):
     ```bash
     openssl rand -hex 32
     ```
4. **Firebase Service Account** (verify):
   - Confirm `FIREBASE_SERVICE_ACCOUNT` (or `FIREBASE_CLIENT_EMAIL` + `FIREBASE_PRIVATE_KEY` + `FIREBASE_PROJECT_ID`) is set in Supabase Edge Function secrets and has not been committed anywhere.

---

## 2. Configure Supabase Edge Function Secrets

Run from the repository root after rotating keys:

```bash
supabase secrets set \
  CLOUDINARY_CLOUD_NAME="dwfowhzwn" \
  CLOUDINARY_API_KEY="<NEW_CLOUDINARY_API_KEY>" \
  CLOUDINARY_API_SECRET="<NEW_CLOUDINARY_API_SECRET>" \
  CRON_SECRET="<GENERATED_HEX_SECRET>"
```

Ensure `FIREBASE_SERVICE_ACCOUNT` (or `FIREBASE_CLIENT_EMAIL`, `FIREBASE_PRIVATE_KEY`, `FIREBASE_PROJECT_ID`) is also present:

```bash
supabase secrets list
```

---

## 3. Apply the Database Migration & Validate Constraints

1. Push the migration:
   ```bash
   supabase db push
   ```
   (Or run [20261221000000_phase1_security_hardening.sql](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/migrations/20261221000000_phase1_security_hardening.sql) in **Supabase Dashboard → SQL Editor**.)

2. **Before pushing**, check for duplicate rows that would block the new `UNIQUE` constraints:
   ```sql
   -- Check duplicate care_links
   SELECT caregiver_id, receiver_id, count(*)
   FROM public.care_links
   GROUP BY caregiver_id, receiver_id
   HAVING count(*) > 1;

   -- Check duplicate non-null care_id values
   SELECT care_id, count(*)
   FROM public.users
   WHERE care_id IS NOT NULL
   GROUP BY care_id
   HAVING count(*) > 1;
   ```

3. **After pushing**, audit any orphaned rows and validate the `NOT VALID` constraints:
   ```sql
   -- Validate care_links constraints
   ALTER TABLE public.care_links VALIDATE CONSTRAINT care_links_no_self_link;
   ALTER TABLE public.care_links VALIDATE CONSTRAINT care_links_caregiver_id_fkey;
   ALTER TABLE public.care_links VALIDATE CONSTRAINT care_links_receiver_id_fkey;

   -- Validate alarm_instances foreign keys
   ALTER TABLE public.alarm_instances VALIDATE CONSTRAINT alarm_instances_receiver_id_fkey;
   ALTER TABLE public.alarm_instances VALIDATE CONSTRAINT alarm_instances_caregiver_id_fkey;

   -- Validate care_connections constraints (if table exists)
   ALTER TABLE public.care_connections VALIDATE CONSTRAINT care_connections_no_self_link;
   ALTER TABLE public.care_connections VALIDATE CONSTRAINT care_connections_caregiver_id_fkey;
   ALTER TABLE public.care_connections VALIDATE CONSTRAINT care_connections_receiver_id_fkey;
   ```

---

## 4. Deploy Edge Functions & Remove Duplicate `alarm-cron`

Deploy the three active functions:

```bash
supabase functions deploy cloudinary-sign
supabase functions deploy send-fcm
supabase functions deploy trigger-alarms --no-verify-jwt
```

> Note: `trigger-alarms` uses `--no-verify-jwt` only because `pg_cron` authenticates with the mandatory `CRON_SECRET` Bearer header (constant-time verified, fail-closed when unset). `cloudinary-sign` and `send-fcm` verify Supabase user JWTs.

Delete the deprecated duplicate function from the hosted project if it was previously deployed:

```bash
supabase functions delete alarm-cron
```

---

## 5. Update `pg_cron` Schedule (Point to `trigger-alarms` + Vault Secret)

Store `CRON_SECRET` and your project URL in Supabase Vault, then replace any existing `alarm-cron` / `trigger-alarms` cron job:

```sql
-- 1. Store secrets in Vault (run once; replace placeholders)
SELECT vault.create_secret('<GENERATED_HEX_SECRET>', 'cron_secret', 'Bearer token for trigger-alarms Edge Function');
SELECT vault.create_secret('https://vcjztyllikszcdmhthvy.supabase.co/functions/v1/trigger-alarms', 'trigger_alarms_url', 'Edge Function URL for trigger-alarms');

-- 2. Inspect existing cron jobs
SELECT jobid, jobname, schedule, command FROM cron.job;

-- 3. Unschedule old jobs (replace names if different)
SELECT cron.unschedule('alarm-cron') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'alarm-cron');
SELECT cron.unschedule('trigger-alarms') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'trigger-alarms');

-- 4. Schedule hardened trigger-alarms every minute
SELECT cron.schedule(
  'trigger-alarms',
  '* * * * *',
  $$
  SELECT net.http_post(
    url := (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'trigger_alarms_url'),
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer ' || (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'cron_secret')
    ),
    body := '{}'::jsonb
  );
  $$
);
```

Verify the function rejects unauthenticated calls after deploy:

```bash
curl -i -X POST https://vcjztyllikszcdmhthvy.supabase.co/functions/v1/trigger-alarms
# Expect HTTP 401
```

---

## 6. Export Schema & RLS Policies for the 15 Missing Tables (for pgTAP & Full RLS Audit)

The repository's migration history only covers `public.care_connections` (and partial `alarm_instances` indexes). Run the queries below in **Supabase Dashboard → SQL Editor** (or use `supabase db dump --schema public`) to export the live schema, RLS status, and policies for these 15 tables:

1. `alarm_instances`
2. `care_links`
3. `chat_members`
4. `chats`
5. `device_status`
6. `events`
7. `geofences`
8. `health_vitals`
9. `messages`
10. `mood_tracking`
11. `sos_alerts`
12. `steps_data`
13. `tasks`
14. `user_locations`
15. `users`

### Recommended CLI Export

```bash
supabase db dump --schema public --file supabase/migrations/00000000000000_baseline_schema.sql
```

### Quick RLS Audit Query (SQL Editor)

```sql
WITH target_tables(tablename) AS (
  VALUES
    ('alarm_instances'),
    ('care_links'),
    ('chat_members'),
    ('chats'),
    ('device_status'),
    ('events'),
    ('geofences'),
    ('health_vitals'),
    ('messages'),
    ('mood_tracking'),
    ('sos_alerts'),
    ('steps_data'),
    ('tasks'),
    ('user_locations'),
    ('users')
)
SELECT
  t.tablename,
  c.relrowsecurity AS rls_enabled,
  c.relforcerowsecurity AS rls_forced,
  p.policyname,
  p.cmd,
  p.roles,
  p.qual AS using_expr,
  p.with_check AS with_check_expr
FROM target_tables t
LEFT JOIN pg_class c
  ON c.relname = t.tablename
  AND c.relnamespace = 'public'::regnamespace
LEFT JOIN pg_policies p
  ON p.schemaname = 'public'
  AND p.tablename = t.tablename
ORDER BY t.tablename, p.policyname;
```

### pgTAP Test Template

After dumping the baseline schema, run `supabase test db` against `supabase/tests/database/rls_smoke_test.sql`:

```sql
BEGIN;
SELECT plan(16);

-- Verify RLS is enabled on all 16 application tables
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'alarm_instances'), 'RLS enabled on alarm_instances');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'care_connections'), 'RLS enabled on care_connections');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'care_links'), 'RLS enabled on care_links');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'chat_members'), 'RLS enabled on chat_members');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'chats'), 'RLS enabled on chats');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'device_status'), 'RLS enabled on device_status');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'events'), 'RLS enabled on events');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'geofences'), 'RLS enabled on geofences');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'health_vitals'), 'RLS enabled on health_vitals');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'messages'), 'RLS enabled on messages');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'mood_tracking'), 'RLS enabled on mood_tracking');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'sos_alerts'), 'RLS enabled on sos_alerts');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'steps_data'), 'RLS enabled on steps_data');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'tasks'), 'RLS enabled on tasks');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'user_locations'), 'RLS enabled on user_locations');
SELECT ok((SELECT relrowsecurity FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relname = 'users'), 'RLS enabled on users');

SELECT * FROM finish();
ROLLBACK;
```

---

## 7. Run Edge Function Deno Tests

Install Deno 2 (if not installed locally) and run:

```bash
deno test --allow-net --allow-env supabase/functions/cloudinary-sign/index_test.ts supabase/functions/send-fcm/index_test.ts supabase/functions/trigger-alarms/index_test.ts
```

---

## 8. Phase 2 Client Hookup Notes (Important Before Deploying Trigger)

Applying `20261221000000_phase1_security_hardening.sql` installs `trg_prevent_user_role_mutation` on `public.users`, which blocks direct client `UPDATE users SET role = ...` (including existing `AuthController.updateUserRoleAndNavigate()`). Coordinate deployment with Phase 2 client updates that switch to the new RPCs:

- Role selection: `supabase.rpc('assign_user_role', params: {'p_role': role})`
- Care receiver invite creation: `supabase.rpc('create_care_link_invite', params: {'p_ttl_minutes': 30, 'p_max_uses': 1})`
- Caregiver invite redemption: `supabase.rpc('request_care_link_with_invite', params: {'p_code': code})`
- Care receiver consent decision: `supabase.rpc('respond_care_link_consent', params: {'p_consent_id': id, 'p_approve': true})`
- Care receiver invite revocation: `supabase.rpc('revoke_care_link_invite', params: {'p_invite_id': id})`
