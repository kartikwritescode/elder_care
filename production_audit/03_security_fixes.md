# ElderCare Phase 03 — Proposed Security Fixes & Remediation Plan

> **Status Update (25 Dec 2026 — Local Fixes Applied):** All zero-cost, high-leverage local code fixes (`V-03`, `V-09`, `V-10`, `V-11`, `V-12` partial, `V-13`, `V-14`, `ConsentService` offline queue) and the ready-to-apply SQL migration [20261225000000_phase3_security_fixes.sql](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/migrations/20261225000000_phase3_security_fixes.sql) (`V-02`, `V-04`, `V-05`, `V-07`, `V-08`, `V-10`, `V-15`, `V-19`) have been written locally. **No production database migrations, RLS policies, or Edge Function deployments were executed.** See the manual steps checklist below.

---

## Priority 0 — Immediate Pre-Launch Blockers (Manual + Live DB)

1. **Confirm / Apply Existing Hardening Migrations (`V-01`)** (from a network with TCP `5432`/`6543` or Supabase Dashboard SQL Editor):
   - Export baseline schema first: `supabase db dump --schema public --file supabase/migrations/00000000000000_baseline_schema.sql`.
   - Apply in order (skip any already recorded in `supabase_migrations.schema_migrations`):
     1. `20261221000000_phase1_security_hardening.sql`
     2. `20261221010000_phase2_prod_security_hardening.sql`
     3. `20261221020000_location_geofence_integrity.sql`
     4. `20261221030000_release_readiness_config_consent.sql`
     5. `20261221040000_alarm_sync_and_dose_logs.sql`
     6. `20261223000000_enable_mood_realtime.sql`
     7. `20261223010000_fix_care_link_invite_ambiguous_columns.sql`
   - Audit orphan rows and run `VALIDATE CONSTRAINT` on all `NOT VALID` constraints.
2. **Supabase Dashboard Toggles (`V-06`, Realtime, Secrets):**
   - **Auth → Providers / Security:** Enable **Confirm email**; raise min password length to 10–12; enable leaked-password protection if available.
   - **Realtime → Settings:** Disable **Allow public access**.
   - **Secrets:** Delete unused legacy `FIREBASE_SERVER_KEY`.
   - **External Consoles:** Verify Cloudinary key rotation + disable unsigned preset `dashsocial`; verify Meta App Secret reset; restrict Maps/Firebase API keys to `com.eldercare.app` + release SHA-1; revoke unused commented Google API key.
   - **Auth Users:** Delete 5 orphaned QA accounts from Dec 21 run `tag=bf138b2f`.

---

## Priority 1 — New Proposed SQL Migration (Draft — Not Applied)

Create a new migration (e.g., `20261225000000_phase3_security_fixes.sql`) **after approval** covering `V-02`, `V-04`, `V-05`, `V-07`, `V-08`, `V-15`, `V-19`:

### Fix 1: `claim_missed_alarms` — enforce active `care_links` (`V-04`)
```sql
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
  SELECT u.id::TEXT, u.title, u.receiver_id, u.caregiver_id, usr.fcm_token
  FROM updated u
  LEFT JOIN public.care_links cl
    ON cl.caregiver_id = u.caregiver_id AND cl.receiver_id = u.receiver_id
  LEFT JOIN public.users usr
    ON usr.id = cl.caregiver_id;
END;
$$;
```

### Fix 2: `record_dose_event` & `record_dose_event_with_status` — move authz BEFORE `client_event_id` lookup + directional `is_linked_caregiver` (`V-02`)
Move the `SELECT ... FROM public.tasks WHERE id = p_task_id` and `IF v_task.receiver_id <> v_uid AND NOT public.is_linked_caregiver(v_task.receiver_id) THEN RAISE EXCEPTION 'Forbidden'` **above** any `client_event_id` lookup in both functions. Also clamp `p_snooze_count` (`0..10`) and use `COALESCE(v_task.snooze_minutes, 10)` instead of hardcoded `interval '10 minutes'`.

### Fix 3: `dose_logs` & `device_alarm_health` — directional RLS + ownership locks (`V-08`)
```sql
DROP POLICY IF EXISTS dose_logs_select_own_or_linked ON public.dose_logs;
DROP POLICY IF EXISTS dose_logs_insert_own_or_linked ON public.dose_logs;
DROP POLICY IF EXISTS dose_logs_update_own_or_linked ON public.dose_logs;

CREATE POLICY dose_logs_select_own_or_linked ON public.dose_logs
  FOR SELECT TO authenticated
  USING (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
CREATE POLICY dose_logs_insert_own_or_linked ON public.dose_logs
  FOR INSERT TO authenticated
  WITH CHECK (receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id));
CREATE POLICY dose_logs_update_own_or_linked ON public.dose_logs
  FOR UPDATE TO authenticated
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

DROP POLICY IF EXISTS device_alarm_health_select ON public.device_alarm_health;
CREATE POLICY device_alarm_health_select ON public.device_alarm_health
  FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_linked_caregiver(user_id));
```

### Fix 4: `care_links` DELETE trigger — revoke chat membership & pending consents (`V-04`, `V-05`)
```sql
CREATE OR REPLACE FUNCTION public.cleanup_on_care_link_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  UPDATE public.alarm_instances
    SET caregiver_id = NULL
    WHERE receiver_id = OLD.receiver_id AND caregiver_id = OLD.caregiver_id;

  UPDATE public.dose_logs
    SET caregiver_id = NULL
    WHERE receiver_id = OLD.receiver_id AND caregiver_id = OLD.caregiver_id;

  UPDATE public.care_link_consents
    SET status = 'expired', responded_at = now()
    WHERE receiver_id = OLD.receiver_id
      AND caregiver_id = OLD.caregiver_id
      AND status = 'pending';

  DELETE FROM public.chat_members cm
    USING public.chat_members cm_partner
    WHERE cm.chat_id = cm_partner.chat_id
      AND cm.user_id = OLD.caregiver_id
      AND cm_partner.user_id = OLD.receiver_id;

  RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS trg_cleanup_on_care_link_delete ON public.care_links;
CREATE TRIGGER trg_cleanup_on_care_link_delete
  AFTER DELETE ON public.care_links
  FOR EACH ROW EXECUTE FUNCTION public.cleanup_on_care_link_delete();
```
*(Note: Also confirm whether `chat_members` deletion should remove both parties or only the caregiver, and whether `messages` RLS should additionally check `EXISTS (SELECT 1 FROM care_links ...)`.)*

### Fix 5: Prevent chat message content tampering (`V-07`)
Add a `BEFORE UPDATE` trigger on `public.messages` that allows changing only `is_seen` (rejecting edits to `content`, `created_at`, `sender_id`, `chat_id` by non-senders — or blocking all non-`is_seen` mutations).

### Fix 6: Close `is_linked(user_a, user_b)` oracle (`V-15`) & index attempt pruning (`V-19`)
```sql
REVOKE ALL ON FUNCTION public.is_linked(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_linked(uuid, uuid) TO service_role;

CREATE INDEX IF NOT EXISTS idx_care_link_redeem_attempts_attempted_at
  ON public.care_link_redeem_attempts (attempted_at);
```

### Fix 7: Strict UUID regex on `realtime.messages` + `INVOKER` location trigger
Replace `^[0-9a-fA-F-]{36}$` with `^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$` in `realtime_tracking_receive`, and change `prevent_stale_user_location_overwrite()` to `SECURITY INVOKER`.

---

## Priority 1 — Edge Function Fixes (Draft — Not Deployed)

1. **`cloudinary-sign/index.ts` (`V-03`):** In `isOwnedAsset()`, reject legacy URLs that start with `${AVATAR_FOLDER_PREFIX}/` unless they belong to `${AVATAR_FOLDER_PREFIX}/${userId}/`:
   ```ts
   if (publicId.startsWith(`${AVATAR_FOLDER_PREFIX}/`)) {
     return false; // Never delete another user's scoped avatar folder!
   }
   ```
   Also evict expired entries in `signRateBuckets` when map size exceeds threshold.
2. **`send-fcm/index.ts` (`V-11`):**
   - Move `location_alert`, `mood_update`, `app_opened`, `task_completed` into `RECEIVER_ONLY_TYPES`.
   - When FCM returns `404:UNREGISTERED`, clear stale `users.fcm_token` server-side (where token still matches the failed token) before returning `410`.
   - Deploy the uncommitted Dec 25 edits (`alarm_channel_v2`, timeouts, `410` handling) once approved and Deno tests pass.
3. **`trigger-alarms/index.ts` (`V-10`):**
   - Do not release alarms indefinitely on permanent errors (`404:UNREGISTERED`, `400:INVALID_ARGUMENT`); track `retry_count` (max 3) and clear stale tokens.
   - Log/alert (without crashing) when `receiver_fcm_token` or `caregiver_fcm_token` is `NULL`.
4. **`delete-account/index.ts` (`V-12`):**
   - Add explicit `dose_logs` & `device_alarm_health` cleanup; verify `task_completions` schema column.
   - Require recent re-auth (`auth.users.last_sign_in_at` or confirmation header/password re-check) + per-user rate limit.
   - Align `user_consents` handling with legal retention requirement (pseudonymize vs delete).
   - Add `AbortSignal.timeout(10_000)` and pagination to Cloudinary prefix deletion.
5. **CORS (`V-20`):** Replace `Access-Control-Allow-Origin: *` with an explicit allowlist env var (`ALLOWED_ORIGINS`) once web deletion page domain is finalized.

---

## Priority 2 — Flutter & Android Fixes (Local Code — Pending Approval)

1. **`chat_controller.dart` (`V-09`):** Change `_failedCacheKey` to `CacheService.userKey(currentUid, 'failed_messages:$chatId')` so `clearUserCache(currentUid)` wipes all unsent chat drafts on logout.
2. **Realtime hardening (`V-14`):**
   - Replicate `mood_`'s generation-counter + status/reconnect pattern to `device_status_`, `vitals_`, `steps_`, `sos_`, and `chat:` subscriptions.
   - Add `if (isClosed) return;` guards inside `vitals_`, `steps_`, and `sos_` callbacks.
   - Call `resumeRealtime()` on active `ChatController` instances inside `AppLifecycleHandler._handleResume()`.
   - Make `sos_` deduplication resilient when siren is stopped while alert remains unhandled.
3. **Android Direct Boot privacy (`V-13`):** Strip medication `title`/`dosage`/`instructions` from `DPS_PREFS_NAME` in `AlarmScheduler.kt`; show generic `"Scheduled Reminder"` until unlocked.
4. **Native logging (`V-20`):** Gate Kotlin `Log.d`/`Log.i` behind `BuildConfig.DEBUG`.
5. **Deep links (`V-17`):** Migrate `io.supabase.flutter://` callbacks to verified HTTPS Android App Links (`android:autoVerify="true"` + `assetlinks.json`).
6. **`security-crypto` (`V-18`):** Plan migration off deprecated `androidx.security:security-crypto:1.1.0` to Android Keystore + `javax.crypto.Cipher` / Google Tink.
7. **Consent sync (`03_privacy_audit.md`):** Add offline retry queue to `ConsentService._syncRemoteAudit()` and sync pause state from server on login.
8. **Web Deletion Page (`V-21`):** Replace `REPLACE_WITH_PUBLIC_ANON_KEY_WHEN_HOSTING` in `legal/data-deletion.html` with the public anon key when deploying to the verified HTTPS domain.
9. **Release signing:** Ensure CI/Play release builds pass `-PrequireReleaseSigning=true`.

---

## Verification Steps After Approved Fixes

1. Run `supabase db push` / SQL Editor migrations on staging/prod (in order) + run `supabase/tests/rls_audit.sql`.
2. Install Deno 2 and run:
   ```bash
   deno test --allow-net --allow-env \
     supabase/functions/cloudinary-sign/index_test.ts \
     supabase/functions/send-fcm/index_test.ts \
     supabase/functions/trigger-alarms/index_test.ts \
     supabase/functions/delete-account/index_test.ts
   ```
3. Run `flutter analyze`, `flutter test`, and native Android unit tests (`./gradlew testDebugUnitTest`).
4. Re-run `supabase/tests/run_live_security_suite.mjs` with the 8 new negative tests listed in [03_rls_policy_audit.md](file:///c:/Users/Kartik/StudioProjects/elder_care/production_audit/03_rls_policy_audit.md#L76-L86).
5. Test logout/account-switch, revoked-caregiver access, Realtime reconnect (airplane mode toggle), and Health Connect/background location consent flows on a physical Android device.

---

## Approval Gate

Please review these findings and reply with explicit approval for:
1. Applying pending DB migrations + `20261225000000_phase3_security_fixes.sql`.
2. Deploying Edge Function security fixes (`cloudinary-sign`, `send-fcm`, `trigger-alarms`, `delete-account`).
3. Implementing Priority 2 Flutter/Android fixes locally.
4. Proceeding to **Phase 04**.
