# ElderCare — Phase 3: Supabase & Backend Security Audit

> **Date:** 2026-12-25  
> **Project:** `vcjztyllikszcdmhthvy` (`ElderCare`, `ap-south-1`)  
> **Constraint Honored:** Zero database migrations executed, zero live RLS policies modified, zero records deleted, zero secrets printed.

---

## 1. Live Read-Only Endpoint Probes (2026-12-25)

| Endpoint | Method | HTTP Status | Assessment |
|---|---|---:|---|
| `/auth/v1/health` (no `apikey` header) | `GET` | `401` | Gateway requires `apikey` header (expected) |
| `/functions/v1/send-fcm` (unauth) | `POST` | `401` | **PASS** — rejects unauthenticated callers |
| `/functions/v1/cloudinary-sign` (unauth) | `POST` | `401` | **PASS** — rejects unauthenticated callers |
| `/functions/v1/delete-account` (unauth) | `POST` | `401` | **PASS** — rejects unauthenticated callers |
| `/functions/v1/trigger-alarms` (unauth) | `POST` | `401` | **PASS** — rejects unauthenticated callers |
| `/functions/v1/alarm-cron` (legacy, unauth) | `POST` | `404` | **PASS** — legacy function removed |
| `https://eldercare.app/legal/privacy.html` | `GET` | `000` | **FAIL** — unreachable / DNS failure |
| `https://eldercare.app/legal/data-deletion.html` | `GET` | `000` | **FAIL** — unreachable / DNS failure |

> **Client Secret Scan (`lib/`, `android/app/src/main/`, `legal/`):** `0` hits for `service_role`, `SUPABASE_SERVICE_ROLE`, `FIREBASE_SERVER_KEY`, or `CLOUDINARY_API_SECRET`.  
> **Live DB / PostgREST Status:** Previous Phase 07 probes reported `/rest/v1/*` and Postgres TCP `5432` timing out (`HTTP 000`). Authenticated cross-actor RLS isolation (`cgA`, `rxA`, `cgB`, `outC`) **cannot be certified** until DB/PostgREST connectivity is verified and `supabase/tests/run_live_security_suite.mjs` passes.

---

## 2. Authentication, Session Persistence & Account Isolation

| Check | Status | Evidence |
|---|---|---|
| Cross-user logout/switch guard (`prevUid`) | **PASS (fixed locally)** | `auth_controller.dart:905` captures `prevUid` *before* assigning `user.value = loadedUser` |
| Transient 504 refresh error suppression | **PASS (fixed locally)** | `auth_controller.dart` `isTransientAuthStreamError()` prevents false sign-in error snackbars |
| Offline logout non-blocking | **PASS (fixed locally)** | `notification_service.dart:284` applies 8s `.timeout()` to `fcm_token` clear |
| Failed chat cache user isolation (`V-09`) | **PASS (fixed locally)** | `chat_controller.dart:129-136` scopes cache key by `uid` |
| DPS medication redaction (`V-13`) | **PASS (fixed locally)** | `AlarmScheduler.kt:161-188` redacts `title` and strips `dosage`/`instructions` in Device Protected Storage while keeping CE intact when unlocked |
| FCM active-user guard (`EC-007` / `RG-05` / `F-001`) | **FAIL (OPEN — Critical)** | `MyFirebaseMessagingService.kt:248` returns `true` when `targetReceiverId.isNullOrBlank()`; `sos`, `alarm_missed`, `alarm_snoozed`, `alarm_dismissed`, `task_completed`, `chat`, `mood_update`, `location_alert`, `event_update` skip `matchesActiveUser()` |
| Custom OAuth URI scheme (`io.supabase.flutter://`) | **WARN (Medium)** | `AndroidManifest.xml:71-78` uses `autoVerify="false"`; migrate to verified HTTPS App Links after domain setup |
| Supabase Auth email confirmation & password policy | **UNVERIFIED LIVE** | Verify **Confirm email = ON**, password ≥ 8–12 chars, and leaked-password protection in Dashboard |

---

## 3. Edge Functions Security & Deploy Drift

| Function | Local Code Status | Live Deploy Risk |
|---|---|---|
| `cloudinary-sign/index.ts` | **Patched locally (`V-03`)** — blocks legacy `profile_image` URL fallback inside `AVATAR_FOLDER_PREFIX/` (prevents cross-user avatar delete IDOR) + bounds rate-limit map size to 2,000 keys | **Not deployed live** (Dec 25 edits postdate Dec 21 deploy) |
| `send-fcm/index.ts` | **Patched locally (`V-11`)** — `location_alert`, `mood_update`, `app_opened`, `task_completed` added to `RECEIVER_ONLY_TYPES`; clears stale `fcm_token` on `404:UNREGISTERED`/`400:INVALID_ARGUMENT` and returns `410`; uses `alarm_channel_v2` | **Not deployed live** |
| `trigger-alarms/index.ts` | **Patched locally (`V-10`)** — uses `alarm_channel_v2`; skips `releaseFailedAlarm` on permanent `404:UNREGISTERED`/`400:INVALID_ARGUMENT` errors; logs missing tokens | **Not deployed live** |
| `_shared/fcm.ts` | **Patched locally** — recognizes `alarm_channel_v2` & `missed_alarm_channel_v2` as alarm channels; adds 10s `AbortSignal.timeout` on OAuth & FCM fetch | **Not deployed live** |
| `delete-account/index.ts` | **Partially patched locally (`V-12`)** — deletes `dose_logs` & `device_alarm_health`, adds 10s timeouts to Cloudinary deletes. **STILL MISSING:** clearing `alarm_instances.caregiver_id` and `dose_logs.caregiver_id` when a *caregiver* deletes their account | **Fix in Phase 7 + deploy live** |
| Deno unit tests (`*_test.ts`, 4 suites / 31 tests) | **BLOCKED** | `deno` is not installed on this Windows host (`EC-036`) |

---

## 4. Proposed SQL Migration Review (`20261225000000_phase3_security_fixes.sql`)

**DO NOT run automatically.** Manual review findings on the untracked SQL file drafted by the prior Phase 03 agent:

- **Dependency checks PASSED:**
  - `public.tasks.snooze_minutes` exists (`20261221040000_alarm_sync_and_dose_logs.sql:20`).
  - `public.prevent_owner_column_change()` exists (`20261221010000_phase2_prod_security_hardening.sql:265`).
- **Fixes properly covered in the draft SQL:**
  1. Ensures directional helper `public.is_linked_caregiver(uuid)` exists (revoked from `PUBLIC`/`anon`).
  2. `V-10`: Adds `alarm_instances.retry_count` + caps `release_failed_alarm` at 3 retries.
  3. `V-04`: `claim_missed_alarms` joins active `public.care_links` so unlinked caregivers never receive missed-dose push tokens.
  4. `V-02`: `record_dose_event` and `record_dose_event_with_status` authorize caller *before* `client_event_id` lookup, scope idempotency lookup by `receiver_id` + `task_id`, clamp `snooze_count` (`0..10`), and honor `tasks.snooze_minutes` (`1..60`).
  5. `V-08`: Switches `dose_logs` & `device_alarm_health` RLS policies to directional `is_linked_caregiver()` and locks `receiver_id`/`task_id`/`user_id` via triggers.
  6. `V-05`: `care_links AFTER DELETE` trigger clears `alarm_instances.caregiver_id`, `dose_logs.caregiver_id`, expires pending `care_link_consents`, and deletes direct `chat_members` rows.
  7. `V-07`: `messages BEFORE UPDATE` trigger restricts client edits to `is_seen` only (allows `service_role`/system context).
  8. `V-15`: Revokes `authenticated` execute on 2-arg `public.is_linked(uuid, uuid)`.
  9. `V-19`: Adds index on `care_link_redeem_attempts(attempted_at)`.
  10. `RG-03`: Replaces loose UUID regex on `realtime.messages` with strict RFC-4122 regex + directional `is_linked_caregiver()`, and switches `prevent_stale_user_location_overwrite()` to `SECURITY INVOKER`.
- **Additional SQL gap still missing from repo:**
  - `00000000000000_baseline_schema.sql` does not exist for the original ~15 tables (required for staging/DR rebuilds).
- **Impact & Rollout Order (Manual — Staging First!):**
  1. Export baseline schema (`supabase db dump --schema public`).
  2. Inspect `supabase_migrations.schema_migrations` in Supabase Dashboard; apply any missing migrations from `20261110000000` through `20261223010000`.
  3. Review and apply `20261225000000_phase3_security_fixes.sql` on **staging** first, run `supabase/tests/rls_audit.sql` and `node supabase/tests/run_live_security_suite.mjs`, then apply to production.
  4. Deploy Edge Functions (`send-fcm`, `trigger-alarms`, `cloudinary-sign`, `delete-account`) after running `deno test` in CI or with Deno installed locally.

---

## 5. Manual External Console Items Required

1. Investigate Supabase Dashboard project health (`/rest/v1/*` timeout reported earlier).
2. Confirm Cloudinary key rotation + disable unsigned preset `dashsocial`.
3. Confirm Meta App Secret reset (if Facebook Login remains enabled).
4. Delete legacy unused `FIREBASE_SERVER_KEY` secret in Supabase and configure `ALERT_WEBHOOK_URL`.
5. Enable Supabase Auth **Confirm email**, strong min password length, and disable Realtime **Allow public access**.
6. Restrict Google Maps API key to `com.eldercare.app` + release SHA-1 and delete/revoke the commented legacy key in `android/app/src/main/res/values/secrets.xml`.
7. Remove orphaned QA accounts from Dec 21 run (`tag=bf138b2f`) if present.
