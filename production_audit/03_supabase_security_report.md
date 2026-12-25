# ElderCare Phase 03 — Supabase & Backend Security Audit Report

> **Audit Date:** 25 December 2026
> **Target Launch:** 27 January 2027 (Google Play Store)
> **Git Branch:** `release/production-readiness` (created from `bug_fixes` @ `e1e966a`; recovery tag: `recovery/pre-phase03-audit`; pre-existing uncommitted changes preserved untouched)
> **Supabase Project Ref:** `vcjztyllikszcdmhthvy` (`ElderCare`)
> **Overall Verdict:** **NO-GO / FAIL (P0 Open Risks & Unverified Live DB State)** — Client/Edge Function security posture has improved materially since 21 Dec 2026, but critical logic/authz defects were found in local migrations and Edge Functions, live PostgREST/DB migration state could **not** be independently verified from this network today, and no production policy or migration changes were applied pending explicit approval.

---

## 1. Prior Audit Reconciliation (`01_*` / `02_*`)

`production_audit/01_*` and `production_audit/02_*` **do not exist** in this workspace. The following equivalent prior audit records exist and were reviewed and validated:

- [qa/01_baseline.md](file:///c:/Users/Kartik/StudioProjects/elder_care/qa/01_baseline.md)
- [qa/02_security.md](file:///c:/Users/Kartik/StudioProjects/elder_care/qa/02_security.md) (21 Dec 2026)
- [qa/logs/live_audit_summary.json](file:///c:/Users/Kartik/StudioProjects/elder_care/qa/logs/live_audit_summary.json) (21 Dec 2026 SQL Editor export)
- [qa/logs/live_security_results.txt](file:///c:/Users/Kartik/StudioProjects/elder_care/qa/logs/live_security_results.txt) & [live_security_results_part2.txt](file:///c:/Users/Kartik/StudioProjects/elder_care/qa/logs/live_security_results_part2.txt) (`tag=6e120769`, 21 Dec 2026)
- [SECURITY_REMEDIATION_PHASE1.md](file:///c:/Users/Kartik/StudioProjects/elder_care/SECURITY_REMEDIATION_PHASE1.md)

### Changes Verified Since 21 Dec 2026

| Item from `qa/02_security.md` | Status on 25 Dec 2026 | Evidence |
|---|---|---|
| `CLOUDINARY_CLOUD_NAME`, `CLOUDINARY_API_KEY`, `CLOUDINARY_API_SECRET` missing | **FIXED (Live)** | Present in `supabase secrets list` (names only; values never inspected) |
| `CRON_SECRET` missing (`trigger-alarms` returned `500`) | **FIXED (Live)** | Present in `supabase secrets list`; live unauth POST to `/functions/v1/trigger-alarms` now returns **`HTTP 401 {"error":"Unauthorized"}`** |
| Legacy `FIREBASE_SERVER_KEY` secret unused | **STILL PRESENT (P3)** | Still listed in `supabase secrets list` |
| `alarm-cron` legacy Edge Function | **CONFIRMED REMOVED** | Live POST returns **`HTTP 404`** |
| `send-fcm` live version | **UPDATED (Dec 22) + UNCOMMITTED EDITS** | Live v10 (`2026-12-22 16:47:53 UTC`); local working tree has uncommitted Dec 25 changes (`alarm_channel_v2`, `410` stale token, `AbortSignal.timeout`) not yet deployed |
| `file_picker 10.3.7` (`CVE-2026-38093`) | **FIXED (Local)** | Removed from [pubspec.yaml](file:///c:/Users/Kartik/StudioProjects/elder_care/pubspec.yaml); `image_picker` used instead |
| Dart `debugPrint()` in release builds | **MITIGATED (Local)** | `AppLogger.installReleaseDebugPrintGuard()` invoked in [main.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/main.dart#L20) (native Kotlin `Log.*` still active in release) |
| Password minimum length | **IMPROVED (Local)** | Client `AuthController.validatePassword()` now enforces 8–128 chars + weak-default denylist (server policy still unverified) |
| Migrations `20261221000000`–`20261223010000` live status | **UNVERIFIED TODAY** | Live `/rest/v1/*` probes timed out from this environment; TCP 5432/6543 blocked |

---

## 2. Live Probes Executed Today (25 Dec 2026)

All probes executed today were **strictly read-only, unauthenticated** checks (zero real user data accessed, zero test accounts created, zero database modifications).

| Target | Method | Result | Notes |
|---|---|---|---|
| `supabase secrets list` | CLI | **OK** | Names inspected only; `CLOUDINARY_*` & `CRON_SECRET` present; legacy `FIREBASE_SERVER_KEY` still present |
| `supabase functions list` | CLI | **OK** | 4 ACTIVE: `trigger-alarms` (v4, Dec 21), `send-fcm` (v10, Dec 22), `cloudinary-sign` (v4, Dec 21), `delete-account` (v4, Dec 21) |
| `/functions/v1/send-fcm` | POST (no JWT) | **HTTP 401** | `Missing authorization header` |
| `/functions/v1/cloudinary-sign` | POST (no JWT) | **HTTP 401** | `Missing authorization header` |
| `/functions/v1/delete-account` | POST (no JWT) | **HTTP 401** | `Missing authorization header` |
| `/functions/v1/trigger-alarms` | POST (no secret) | **HTTP 401** | `{"error":"Unauthorized"}` (fail-closed verified live!) |
| `/functions/v1/alarm-cron` | POST (no JWT) | **HTTP 404** | `Requested function was not found` |
| `/rest/v1/*` (14 tables) & `/rest/v1/rpc/*` (17 RPCs) | GET/POST (anon) | **TIMEOUT (5s)** | All timed out in Node `fetch`; PowerShell `users` probe also timed out at 6s — live DB schema/migration/RLS state **cannot be claimed verified** today |

> **Important Compliance Note:** Because PostgREST timed out, PostgreSQL TCP ports (`5432`/`6543`) are blocked, and `deno` is not installed locally, **no security compliance claim is made for live database policies, migrations, or Edge Function unit tests**.

---

## 3. Master Vulnerability Register

| ID | Severity | Area | Finding | Verification |
|---|---|---|---|---|
| **V-01** | **CRITICAL (P0)** | Live DB / RLS | Dec 21 live export showed `users_select_policy` containing `OR true` (PII/email/`care_id`/`fcm_token` leak), `chat_members_insert` `OR true`, `chats_insert` `true`, `care_links_insert` allowing direct unconsented/self-links, `care_connections` `auth.uid() IS NOT NULL`, `get_direct_chat` missing authz, and 6 `public` functions executable by `anon`. Migrations `20261221000000`+`20261221010000` fix these locally, but live apply is **UNVERIFIED**. | Live SQL export (Dec 21); timeout today |
| **V-02** | **HIGH (P1)** | SQL RPC / IDOR | `record_dose_event()` and `record_dose_event_with_status()` ([20261221040000_alarm_sync_and_dose_logs.sql](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/migrations/20261221040000_alarm_sync_and_dose_logs.sql#L173-L178)) perform `client_event_id` lookup and return the `dose_logs` row (or existence boolean) **BEFORE** checking `receiver_id = auth.uid()` / caregiver link. | Code inspection |
| **V-03** | **HIGH (P1)** | Edge Fn / IDOR | `cloudinary-sign` legacy `isOwnedAsset()` ([cloudinary-sign/index.ts](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/functions/cloudinary-sign/index.ts#L106-L120)) allows deleting whatever URL is stored in the caller's own `users.profile_image`. Because `users_update_own` does not restrict `profile_image`, an attacker can set `profile_image` to a victim's `elder_care/avatars/<victim_uid>/...` URL and obtain a valid **delete signature** for the victim's avatar. | Code inspection |
| **V-04** | **HIGH (P1)** | Post-Unlink Authz | `claim_missed_alarms()` ([20261221000000_phase1_security_hardening.sql](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/migrations/20261221000000_phase1_security_hardening.sql#L299-L301)) joins `users` on stored `alarm_instances.caregiver_id` **without verifying an active `care_links` row** — revoked caregivers continue receiving missed medication push alerts. | Code inspection |
| **V-05** | **HIGH (P1)** | Post-Unlink Chat | Deleting a `care_links` row does **not** remove `chat_members` entries. Unlinked caregivers retain full `SELECT`/`INSERT`/`UPDATE` access to `chats`/`messages` forever via `is_chat_member(chat_id)`. | Code inspection |
| **V-06** | **HIGH (P1)** | Auth / Account | `qa/02_security.md` confirmed live email confirmation is **OFF** (`session=IMMEDIATE`), allowing spoofed/unverified email signups to immediately access the app. | Live run Dec 21; unverified today |
| **V-07** | **MEDIUM (P2)** | RLS / Integrity | `messages_update_member` ([20261221010000_phase2_prod_security_hardening.sql](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/migrations/20261221010000_phase2_prod_security_hardening.sql#L368-L370)) allows any chat member to `UPDATE` any column on the partner's messages (tampering with message `content`/`created_at`, not just `is_seen`). | Code inspection |
| **V-08** | **MEDIUM (P2)** | RLS / Migration Order | `dose_logs` & `device_alarm_health` (`20261221040000`) use symmetric `is_linked()` instead of directional `is_linked_caregiver()`, and `dose_logs` lacks `prevent_owner_column_change` triggers on `receiver_id` / `task_id`. | Code inspection |
| **V-09** | **MEDIUM (P2)** | Privacy / Local Storage | `ChatController._failedCacheKey()` ([chat_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/chat/controllers/chat_controller.dart#L123-L124)) stores unsent chat messages under `cache:user:<chatId>:failed_messages` (keyed by `chatId`, **not** `userId`). `CacheService.clearUserCache(uid)` on logout **never deletes them**. | Code inspection |
| **V-10** | **MEDIUM (P2)** | Edge Fn / Reliability | `trigger-alarms` ([trigger-alarms/index.ts](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/functions/trigger-alarms/index.ts#L194-L207)) silently skips alarms with NULL FCM tokens (leaving them stuck `triggered`/`missed`) and calls `releaseFailedAlarm` with **no max-retry cap**, causing infinite every-minute retries + ops-alert storms on `404:UNREGISTERED` tokens. | Code inspection |
| **V-11** | **MEDIUM (P2)** | Edge Fn / Authz | `send-fcm` ([send-fcm/index.ts](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/functions/send-fcm/index.ts#L59-L64)) allows bidirectional sending of `location_alert`, `mood_update`, `app_opened`, and `task_completed` — a caregiver could spoof receiver alerts. Also stale `410` tokens are never cleared from `users.fcm_token`. | Code inspection |
| **V-12** | **MEDIUM (P2)** | Auth / Deletion | `delete-account` lacks recent re-authentication/step-up check, rate limiting, and explicit `dose_logs`/`device_alarm_health` cleanup; wipes DB rows before `deleteAuthUser` (no rollback/atomic order); deletes `user_consents` despite its comment stating `Retain >= 1 year as required by law`. | Code inspection |
| **V-13** | **MEDIUM (P2)** | Privacy / Android | `AlarmScheduler.kt` persists medication `title`, `dosage`, and `instructions` in **plaintext** `SharedPreferences` and mirrors them to Device Protected Storage (`DPS_PREFS_NAME`) readable pre-unlock. | Code inspection |
| **V-14** | **MEDIUM (P2)** | Realtime | `device_status_`, `vitals_`, `steps_`, `sos_`, and `chat:` channels use public `postgres_changes` subscriptions without status/error/reconnect callbacks, lack `isClosed` guards (vitals/steps/sos), and lack receiver-switch generation tokens (except `mood_`). `ChatController.handleAppResumed()` does not call `resumeRealtime()`. | Code inspection |
| **V-15** | **MEDIUM (P2)** | DB / Oracle | 2-arg `public.is_linked(user_a, user_b)` ([20261221010000_phase2_prod_security_hardening.sql](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/migrations/20261221010000_phase2_prod_security_hardening.sql#L40-L50)) is granted to `authenticated`, enabling any user to probe whether any arbitrary pair of UUIDs is linked. | Code inspection |
| **V-16** | **MEDIUM (P2)** | Secrets / Ops | Historical git commits (`2d22c6b` for `firebase_options.dart`; earlier commits before `ddee139` per `qa/02_security.md`) contained embedded credentials. Rotation/API key restriction status on Cloudinary, Meta, and Google Cloud Console cannot be confirmed from code. | Git history + prior audit |
| **V-17** | **MEDIUM (P2)** | Deep Links / Auth | `io.supabase.flutter://` login/reset callback uses `android:autoVerify="false"` ([AndroidManifest.xml](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/src/main/AndroidManifest.xml#L68-L74)), enabling intent-hijacking risk on devices with competing apps. | Code inspection |
| **V-18** | **MEDIUM (P2)** | Dependencies | `androidx.security:security-crypto:1.1.0` ([build.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/build.gradle.kts#L114)) is deprecated by Google; migrate to Keystore + `javax.crypto.Cipher` / Tink. | Code inspection |
| **V-19** | **LOW (P3)** | DB / Performance | `request_care_link_with_invite()` runs `DELETE FROM care_link_redeem_attempts WHERE attempted_at < now() - interval '7 days'` on every call without a dedicated index on `(attempted_at)`. `bump_task_schedule_version()` increments `schedule_version` on completion updates, not just schedule edits. | Code inspection |
| **V-20** | **LOW (P3)** | Secrets / CORS / Logs | Wildcard `Access-Control-Allow-Origin: *` across all Edge Functions; in-memory `Map` rate limits (not shared across Deno isolates; `signRateBuckets` never evicts old keys); unconditional Kotlin `Log.d`/`Log.i`/`Log.w`/`Log.e` in release builds; unused `FIREBASE_SERVER_KEY` secret. | Code inspection |
| **V-21** | **LOW (P3)** | Privacy / Legal | [legal/data-deletion.html](file:///c:/Users/Kartik/StudioProjects/elder_care/legal/data-deletion.html#L65) still has `REPLACE_WITH_PUBLIC_ANON_KEY_WHEN_HOSTING`; `app_config` points to `https://eldercare.app/legal/...` and personal Gmail `work.kartikkumar@gmail.com`. | Code inspection |
| **V-22** | **LOW (P3)** | Migrations / Schema | **No baseline schema dump** (`00000000000000_baseline_schema.sql`) exists in `supabase/migrations/`. Original 15+ tables' PK/FK/NOT NULL/default/index definitions cannot be audited offline. Also `20261221040000_alarm_sync_and_dose_logs.sql` header comment mislabels itself `20261221020000`. | Code inspection |

---

## 4. Database Audit (Section A)

### Migration History Inventory (`supabase/migrations/`)

1. `20261110000000_optimize_alarm_cron_and_security.sql` — adds columns/partial indexes on `alarm_instances`, introduced overly permissive `care_connections_authenticated_policy`.
2. `20261221000000_phase1_security_hardening.sql` — strict `care_connections` RLS, `NOT VALID` FK/CHECK/UNIQUE constraints, `claim_due_alarms` / `claim_missed_alarms`, `assign_user_role` + update trigger, `care_link_invites` / `care_link_consents` / `care_link_redeem_attempts` + RPCs.
3. `20261221010000_phase2_prod_security_hardening.sql` — consolidates RLS on 19 tables, removes `OR true` policies, adds `is_linked_caregiver`, `prevent_user_role_insert`, `prevent_user_care_id_change`, `prevent_owner_column_change`, hardens `get_direct_chat`, adds `get_linked_partner_profiles`, `get_pending_care_link_consents`, `release_failed_alarm`, `realtime.messages` policies, drops `receiver_id` from invite redeem return payload.
4. `20261221020000_location_geofence_integrity.sql` — monotonic `user_locations.updated_at` trigger, `geofences_radius_valid_check` (`50..10000`, `NOT VALID`), unique index `steps_data_user_id_date_uidx`.
5. `20261221030000_release_readiness_config_consent.sql` — creates `app_config`, `user_consents`, `cron_heartbeats`.
6. `20261221040000_alarm_sync_and_dose_logs.sql` — extends `tasks`, creates `dose_logs`, `device_alarm_health`, `bump_task_schedule_version`, `record_dose_event`, `record_dose_event_with_status`, `materialize_upcoming_doses`.
7. `20261223000000_enable_mood_realtime.sql` — adds `mood_tracking` to `supabase_realtime` publication.
8. `20261223010000_fix_care_link_invite_ambiguous_columns.sql` — fixes SQLSTATE `42702` column ambiguity in `create_care_link_invite` and `request_care_link_with_invite`.

### Table-by-Table Schema & Integrity Assessment

| Table | Purpose | Defined in Migrations? | Key / Constraint / Index Findings |
|---|---|---|---|
| `users` | Profiles, role, `care_id`, `fcm_token` | Partial | `users_care_id_unique` added in Phase 1; triggers guard `role` (INSERT+UPDATE) and `care_id` (UPDATE); baseline columns/nullability unverified (no dump); `email` display col can drift from `auth.users.email` |
| `care_links` | Caregiver↔receiver authorization | Partial | `UNIQUE(caregiver_id, receiver_id)`, `CHECK(caregiver_id <> receiver_id) NOT VALID`, FKs `ON DELETE CASCADE NOT VALID` — must run orphan check & `VALIDATE CONSTRAINT`; **no DELETE cleanup trigger** |
| `care_connections` | Legacy link table | Partial | Same `NOT VALID` constraints as `care_links`; unused in `lib/` Dart code (only referenced in `delete-account` cleanup) — candidate for deprecation after backup |
| `care_link_invites` | Expiring CSPRNG invite hashes | **Yes** | UUID PK, FK `receiver_id CASCADE`, `code_hash UNIQUE`, CHECKs on `max_uses`, `uses_count`, `status`, partial index on active pending |
| `care_link_consents` | Receiver approval requests | **Yes** | UUID PK, FKs CASCADE, CHECK `caregiver_id <> receiver_id`, partial unique `(caregiver_id, receiver_id)` where `pending` |
| `care_link_redeem_attempts` | Rate-limit log | **Yes** | Identity PK, FK `caller_id CASCADE`, index `(caller_id, attempted_at DESC)` — **missing standalone index on `(attempted_at)`** for 7-day prune DELETE |
| `tasks` | Medications / reminders | Partial | Extended with `dosage`, `instructions`, `local_time`, `timezone_id`, `schedule_version`, `max_snoozes`, `snooze_minutes`, `updated_at`, `deleted_at`; `bump_task_schedule_version` fires on every UPDATE (including completion toggles) |
| `task_completions` | Legacy task completion log | **No** | RLS joins through `tasks.id = task_completions.task_id`; `delete-account` tries `.eq('user_id', userId)` (may fail silently with `42703`) — verify schema & `ON DELETE CASCADE` on `task_id` |
| `events` / `appointments` | Calendar events / appointments | **No** | Baseline PK/FK/indexes unverified; confirm `appointments` usage (unused in `lib/`!) |
| `alarm_instances` | Scheduled/triggered/missed alarms | Partial | Partial indexes `idx_alarm_instances_due`, `idx_alarm_instances_escalation`, FK indexes `receiver_id`/`caregiver_id`, `NOT VALID` FKs; **verify `VALIDATE CONSTRAINT`**; `id` type cast as `TEXT` in RPC |
| `dose_logs` | Canonical dose occurrences | **Yes** | UUID PK, `task_id BIGINT` FK CASCADE, `receiver_id` FK CASCADE, `caregiver_id` FK SET NULL, `UNIQUE(task_id, scheduled_for)`, partial unique `client_event_id`, indexes on `(receiver_id, local_date DESC)` & escalation status; **arbitrary `LIMIT 1` caregiver** |
| `device_alarm_health` | Receiver alarm permission telemetry | **Yes** | PK `user_id` FK CASCADE |
| `geofences` | Safe zone boundaries | Partial | `geofences_radius_valid_check (50..10000) NOT VALID` — validate after checking legacy rows |
| `user_locations` | Latest receiver location | Partial | Monotonic `updated_at` trigger (`SECURITY DEFINER` unnecessarily — switch to `INVOKER`); verify PK/UNIQUE on `user_id` (required for `onConflict: 'user_id'`) |
| `locations` | Legacy location table | **No** | Unused in `lib/` Dart code; lacks monotonic trigger; verify retention/deprecation |
| `health_vitals` / `steps_data` / `mood_tracking` / `device_status` / `sos_alerts` | Wellness, activity, battery, SOS | Partial | `steps_data_user_id_date_uidx` unique index added; `mood_tracking` added to `supabase_realtime`; baseline PK/FK/retention indexes unverified |
| `chats` / `chat_members` / `messages` | 1:1 messaging | **No** | Baseline PK/FK/indexes (especially `messages(chat_id, created_at DESC, id DESC)` for cursor pagination & `chat_members(chat_id, user_id)`) unverified |
| `app_config` | Remote version & maintenance switch | **Yes** | PK `id TEXT`, defaults point to unverified `eldercare.app` URLs & personal Gmail |
| `user_consents` | Append-only DPDP consent log | **Yes** | UUID PK, FK `user_id CASCADE` (conflicts with 1-year retention comment), index `(user_id, recorded_at DESC)`, no CHECK on `purpose` length/enum |
| `cron_heartbeats` | Dead-man-switch cron telemetry | **Yes** | PK `job_name TEXT`; RLS on, no client policies (service_role only) |

---

## 5. Secret Security Audit (Section D)

### Key Classification (NO Secret Values Printed)

| Key / Credential | Location | Classification | Risk / Status |
|---|---|---|---|
| `supabaseUrl` | `lib/app/utils/constants.dart` (gitignored), `env/*.example.json` | Public client identifier | Safe (expected in client) |
| `supabaseKey` (`role: "anon"` JWT) | `lib/app/utils/constants.dart` (gitignored) | Public client key | Safe **only when RLS is strict on all tables** |
| `cloudName` (`dwfowhzwn`) | `lib/app/utils/constants.dart` | Public identifier | Safe; ensure unsigned preset `dashsocial` is disabled |
| Google OAuth client IDs (`webclient`, `iosclient`, `androidclient`) & Facebook App ID (`fbclient`) & `base64encodedsha1` | `lib/app/utils/constants.dart` | Public OAuth identifiers | Safe (secrets belong in Supabase Auth Dashboard) |
| Google Maps API key | `android/app/src/main/res/values/secrets.xml` (gitignored) | Public-with-restriction client key | **Verify Android package + SHA-1 restriction in GCP Console** |
| Commented unused Google API key | `android/app/src/main/res/values/secrets.xml` (line 2, commented) | Unused key | **Revoke & delete from GCP Console and file** |
| `SUPABASE_SERVICE_ROLE_KEY`, `SUPABASE_SECRET_KEYS`, `SUPABASE_DB_URL` | Supabase Edge Function env only | **Privileged server secret** | Never in Flutter/git/APK (`0` hits in `lib/`) |
| `CLOUDINARY_API_KEY`, `CLOUDINARY_API_SECRET` | Supabase Edge Function env only | **Privileged server secret** | Confirm rotated vs legacy leaked values |
| `CRON_SECRET` | Supabase Edge Function env + Vault | **Privileged server secret** | Live `trigger-alarms` returns 401 without it |
| `FIREBASE_SERVICE_ACCOUNT` | Supabase Edge Function env only | **Privileged server secret** | Used by `_shared/fcm.ts` for OAuth2 HTTP v1 |
| `FIREBASE_SERVER_KEY` | Supabase Edge Function env | Legacy privileged secret | **Unused — delete from Supabase secrets** |

### Storage, Networking & Logging Checks

- **Android Manifest ([AndroidManifest.xml](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/src/main/AndroidManifest.xml)):** `android:usesCleartextTraffic="false"` (**PASS**), `android:allowBackup="false"` (**PASS**). Only `MainActivity`, `ViewPermissionUsageActivity` (permission-guarded), and `AlarmBootReceiver` are exported.
- **Native Token Storage ([GeofencePrefs.kt](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/src/main/kotlin/com/eldercare/app/GeofencePrefs.kt)):** Uses Keystore-backed `EncryptedSharedPreferences` (`AES256_SIV`/`AES256_GCM`), fails closed to volatile memory, wipes on logout/account switch. However, `androidx.security:security-crypto:1.1.0` is deprecated (**V-18**).
- **Native Alarm Storage (`AlarmScheduler.kt`):** Medication `title`, `dosage`, `instructions` stored in plaintext `SharedPreferences` and mirrored to Device Protected Storage (**V-13**).
- **Dart Logging:** `AppLogger.installReleaseDebugPrintGuard()` disables `debugPrint` in release builds; `CrashReporter` uses opaque UUIDs and scrubs emails/JWTs/coords/phones.
- **Native Logging:** Unconditional `Log.d`/`Log.i`/`Log.w`/`Log.e` calls in `AlarmActivity.kt`, `AlarmScheduler.kt`, `AlarmService.kt`, `GeofenceBroadcastReceiver.kt`, `GeofenceManager.kt`, `HeartbeatWorker.kt`, `MyFirebaseMessagingService.kt`, `AlarmSyncHelper.kt` emit IDs, HTTP codes, and battery percentages in release logcat (**V-20**).
- **Release Signing ([build.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/build.gradle.kts#L73-L90)):** Falls back to debug signing when `key.properties`/env vars are absent unless `CI=true` or `-PrequireReleaseSigning=true`. Always build release Play bundles with `requireReleaseSigning=true`.
- **Network URLs:** Only `https://` API endpoints in app code; `http://` appears only in `app_cached_image.dart` URL scheme detection and local Deno test mocks.

---

## 6. Realtime Architecture Audit (Section E)

| Channel | Pattern | Auth Config | Reconnect / Error Callback | Cleanup / Duplicate Guard | Race / Stale State Risk |
|---|---|---|---|---|---|
| `tracking:<receiverId>` ([location_realtime_manager.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/core/services/location_realtime_manager.dart)) | Broadcast | `private: true` | Logs `channelError`/`timedOut`; `AppLifecycleHandler` calls `reconnectAll()` | Ref-counted singleton, 1 channel/receiver, `clearReceiver`/`clearAll` | Safe snapshot dispatch; good design |
| `tracking:<userId>` (receiver publisher, [carereceiver_dashboard_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/care_receiver/controllers/carereceiver_dashboard_controller.dart#L1155-L1177)) | Broadcast | `private: true` | None (silent on drop) | Checks `_trackingChannel != null`; unsubscribes on logout | Unawaited `unsubscribe()` |
| `mood_<receiverId>` ([caregiver_dashboard_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/caregiver/controllers/caregiver_dashboard_controller.dart#L870-L925)) | `postgres_changes` | Default (public) | Yes (`_scheduleMoodReconnect(gen)`) | Generation token + `isClosed` guard | Good pattern; replicate to other 4 |
| `device_status_<receiverId>` (L325–361) | `postgres_changes` | Default (public) | **None** | `isClosed` check; unsubs before resub | **No reconnect on drop; no gen token** |
| `vitals_<receiverId>` (L945–1012) | `postgres_changes` | Default (public) | **None** | Unsubs before resub | **Missing `isClosed` & gen token; stale callback can trigger fall SOS dialog after receiver switch** |
| `steps_<receiverId>` (L1154–1186) | `postgres_changes` | Default (public) | **None** | Unsubs before resub | **Missing `isClosed` & gen token** |
| `sos_<receiverId>` (L1260–1320) | `postgres_changes` | Default (public) | **None** | Dedup checks `alertId == _activeSosAlertId && isPlaying` | **Missing `isClosed` & gen token; duplicate dialog possible if siren stopped while alert still unhandled** |
| `chat:<chatId>` ([chat_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/chat/controllers/chat_controller.dart#L348-L405)) | `postgres_changes` | Default (public) | **None** | `isClosed` + `_chatId` check; `mergeIncomingMessage` dedups by ID | **`handleAppResumed()` does NOT call `resumeRealtime()`**; unawaited `unsubscribe()` |

---

## 7. Manual Supabase Dashboard Checks Required

1. **SQL Editor — Export Baseline Schema:** Run `supabase db dump --schema public --file supabase/migrations/00000000000000_baseline_schema.sql` from a network allowing TCP 5432/6543, and run [supabase/tests/rls_audit.sql](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/tests/rls_audit.sql) to verify exact live state of all 20+ tables, policies, functions, and grants.
2. **Verify Migration Status:** Confirm which of the 8 migrations in `supabase/migrations/` are actually applied in `supabase_migrations.schema_migrations`.
3. **Database → Constraints:** Check orphan rows and run `VALIDATE CONSTRAINT` on all `NOT VALID` constraints (`care_links`, `care_connections`, `alarm_instances`, `geofences`).
4. **Authentication → Providers / Security:** Confirm **Confirm email = ON**, minimum password length ≥ 8–12, leaked-password protection (if plan supports), JWT expiry, and redirect URL allowlist.
5. **Realtime → Settings:** Disable **Allow public access** so `realtime.messages` policies govern private channels.
6. **Storage:** Verify no unintended public Supabase Storage buckets exist.
7. **Secrets:** Delete unused legacy `FIREBASE_SERVER_KEY`; confirm `CLOUDINARY_API_KEY`/`SECRET` were rotated after legacy commit exposure and disable unsigned upload preset `dashsocial` in Cloudinary Console.
8. **Meta & Google Cloud Consoles:** Confirm Meta App Secret reset; restrict Maps/Firebase API keys to `com.eldercare.app` + release SHA-1; revoke commented unused Google API key.
9. **Auth Users Cleanup:** Remove the 5 orphaned QA accounts from run `tag=bf138b2f` (Dec 21) if still present.
10. **pg_cron + Vault:** Confirm `trigger-alarms` cron job uses Vault-backed `cron_secret` and check `cron_heartbeats.last_run_at` age < 3 minutes.

---

## 8. Unresolved Risks & Approval Gate

- **No live DB/RLS test execution today:** Because PostgREST timed out and TCP `5432`/`6543` are blocked, live multi-actor RLS verification (`rls_matrix.mjs` / `run_live_security_suite.mjs`) could not be re-executed.
- **No Deno runtime locally:** Edge Function test suites (`index_test.ts`) were not executed in this session.
- **STOP — Approval Required:** No production database migrations, RLS policy modifications, secret deletions, or Edge Function deployments were performed. Approve proposed fixes in [03_security_fixes.md](file:///c:/Users/Kartik/StudioProjects/elder_care/production_audit/03_security_fixes.md) before applying any changes or moving to Phase 04.
