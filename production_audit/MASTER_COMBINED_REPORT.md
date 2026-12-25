# ElderCare — Master Combined Audit, Status & Fix Plan Report

> **Date:** 2026-12-25  
> **Project Root:** `c:\Users\Kartik\StudioProjects\elder_care`  
> **Branch / State:** `release/production-readiness` (base HEAD `e1e966a97909bc071d42434e37b4dd87f8b9c33c` + consolidated uncommitted edits from Dec 23 WIP, Phases 02–05, and Phase 07 fixes)  
> **Sources Combined:** `production_audit/00_project_recovery.md`, `01_consolidated_issue_register.md`, `01_*`–`07_*`, `03_backend_security.md`, `04_feature_validation.md`, `05_performance.md`, `06_play_store_readiness.md`, `07_implementation_log.md`, `08_final_regression.md`, `09_release_candidate.md`, `SECURITY_REMEDIATION_PHASE1.md`, `qa/` history, plus fresh **Deno 2.9.10** install & **34/34** Edge Function test results.

---

## 1. Executive Snapshot & Current Verdict

- **Final Verdict:** **`NO-GO`** *(do NOT upload or publish yet)*
- **Why:** The **application code itself is healthy and verified** (`217/217` Flutter tests, `14/14` Kotlin JVM tests, `34/34` Deno Edge Function tests, `0` analyze errors/warnings, `1.49 s` cold launch on `V2334`). The **`NO-GO`** is driven by **6 Critical external/release blockers** (missing upload keystore, unverified live Supabase DB/RLS, unreachable legal URLs + missing `env/prod.json`, duplicate `google-services.json` with empty `oauth_client`, secret-rotation confirmation, and Play Console assets/videos/declarations/DPDP review) plus remaining High code/E2E items listed below.
- **Nothing uploaded or published.** Zero destructive Git or database operations were executed.

### Live Automated Verification Scorecard (Verified 2026-12-25)

| Check | Result | Details |
|---|---|---|
| `flutter pub get` | **PASS** | Exit `0` (157 packages have newer versions incompatible with constraints) |
| `flutter analyze --no-pub --no-fatal-infos` | **PASS** | Exit `0` — **`0` errors, `0` warnings, `6` info hints** |
| `flutter test --reporter compact` | **PASS** | **`217 / 217` passed** (24 test files; SOS `19/19` re-verified after duplicate-import fix) |
| Kotlin JVM (`:app:testDebugUnitTest`) | **PASS** | **`14 / 14` passed** (`AlarmSchedulerTest.xml`, compiled after Phase 07 edits) |
| **Deno Edge Function Tests (`deno 2.9.10`)** | **PASS** | **`34 / 34` passed in `553 ms`** (`cloudinary-sign`, `trigger-alarms`, `delete-account`, `send-fcm`) |
| Android Lint (`:app:lintDebug`) | **FAIL** | `1` error (`MissingTranslation` on `values/secrets.xml:3`), `83` warnings |
| Physical Device Smoke (`vivo V2334`, API 36) | **PASS** | Cold start `1,488 ms`, `292.8 MB` PSS, `0` crashes/ANRs, `0%` launch jank (6 frames), v2 alarm channels (`mBypassDnd=true`) & v1 deleted, Health Connect / `tel:112` / `mailto:` resolve |
| Live Edge Function Unauth Probes | **PASS** | `send-fcm`, `cloudinary-sign`, `delete-account`, `trigger-alarms` return `401`; legacy `alarm-cron` returns `404` |
| Live Legal URLs (`eldercare.app`) | **FAIL** | `privacy.html` & `data-deletion.html` return `HTTP 000` (unreachable) |
| Release AAB on Disk (stale, do NOT upload!) | **FAIL** | `build\app\outputs\bundle\release\app-release.aab` (`168,503,881 B`, `2026-12-25 12:59:05`, SHA-256 `72FCE8DA7A3A89779C38BC45492FA2BBF7D6CCC230CAF6F1EBA0FA3792833250`, signed **`CN=Android Debug`**, predates Phase 05 & Phase 07 edits) |

### Deno Installation & Disk Space Summary

| Metric | Value |
|---|---|
| Version Installed | **Deno `2.9.10`** (`v8 15.8.62.23-rusty`, `typescript 6.0.3`, via `winget install DenoLand.Deno`) |
| Binary / Package Folder | `C:\Users\Kartik\AppData\Local\Microsoft\WinGet\Packages\DenoLand.Deno_Microsoft.Winget.Source_8wekyb3d8bbwe` → **`96.47 MB`** (`101,156,128 bytes`) |
| CLI Alias | `C:\Users\Kartik\AppData\Local\Microsoft\WinGet\Links\deno.exe` (symlink) |
| Dependency Cache (`%LOCALAPPDATA%\deno`) | **`20.85 MB`** (`21,858,536 bytes`) |
| **Total Deno Disk Footprint** | **`117.32 MB`** |
| `C:` Free Space Before → After | `19.73 GB` → **`19.40 GB`** (`~0.33 GB` free-space delta incl. temp/WinGet overhead) |

---

## 2. Everything ALREADY DONE (Verified in Current Tree)

### A. Project Recovery & Safety
- Reconstructed full multi-agent timeline on `release/production-readiness` (base `e1e966a`).
- Preserved existing WIP refs (`refs/recovery/pre-phase2-wip` `b0d4930`, `refs/recovery/pre-phase05-wip` `11679c7`), 4 recovery tags, and external non-destructive patch snapshot (`scratch\phase0_snapshot\`).

### B. Security & Privacy Fixes Completed Locally
- **`EC-007` (`MyFirebaseMessagingService.kt` + `send-fcm/index.ts`):** `matchesActiveUser()` now fails closed on blank `targetReceiverId` for receiver commands (`sync_schedules`, `schedule_alarm`, `cancel_alarm`, `alarm_trigger`, `sync_geofence`, `remove_geofence`). Added `matchesOptionalTarget()` on all alert types (`sos`, `alarm_missed`, `alarm_snoozed`, `alarm_dismissed`, `task_completed`, `chat`, `mood_update`, `location_alert`, `event_update`, `task*`, `event*`, `app_opened`, `general`) so logged-out devices never leak alerts, and stamped additive `target_user_id` on every outbound `send-fcm` message.
- **`V-03` (`cloudinary-sign/index.ts`):** Blocks legacy `profile_image` URL fallback inside `AVATAR_FOLDER_PREFIX/` (closes cross-user avatar delete IDOR) + bounds rate-limit map size (`2,000` keys).
- **`V-10` (`trigger-alarms/index.ts`):** Skips `releaseFailedAlarm` on permanent token errors (`404:UNREGISTERED` / `400:INVALID_ARGUMENT`) to stop infinite retry loops; logs missing tokens.
- **`V-11` (`send-fcm/index.ts`):** Added `location_alert`, `mood_update`, `app_opened`, `task_completed` to `RECEIVER_ONLY_TYPES`; clears stale `fcm_token` on `404:UNREGISTERED`/`400:INVALID_ARGUMENT` and returns `410`; sends `alarm_channel_v2`.
- **`V-12` / `EC-012` (`delete-account/index.ts`):** Deletes `dose_logs` & `device_alarm_health`, adds `10 s` timeouts to Cloudinary deletes, and clears `caregiver_id = null` on `geofences`, `alarm_instances`, and `dose_logs` when a caregiver deletes their account.
- **`V-09` (`chat_controller.dart`):** Failed-message cache key now scoped by `userId` (prevents cross-account leaks on shared phones) + added `resumeRealtime()` on active chat tabs.
- **`V-13` (`AlarmScheduler.kt`):** `redactForDeviceProtectedStorage()` strips medication `dosage`/`instructions` and masks `title` as `"Scheduled Reminder"` in Device Protected Storage (CE storage retains full details when unlocked).
- **`EC-022` / `R-18` (`auth_controller.dart`):** `prevUid` captured *before* assigning `user.value = loadedUser` so cross-user logout cleanup fires reliably.
- **`ConsentService` (`consent_service.dart`):** Added offline pending audit queue (`_pendingAuditKey`, max 20) flushed on subsequent remote sync.
- **Secret Hygiene:** `file_picker` (`CVE-2026-38093` / Tika) removed; `0` private secrets in `lib/`, `android/app/src/main/`, `legal/`, or `arm64-v8a/libapp.so`; `AppLogger.installReleaseDebugPrintGuard()` active; `allowBackup="false"`; `usesCleartextTraffic="false"`.
- **SQL Draft Ready (NOT applied live):** `supabase/migrations/20261225000000_phase3_security_fixes.sql` reviewed and dependency-verified (`tasks.snooze_minutes` and `prevent_owner_column_change()` both exist).

### C. Architecture, Reliability, UI & Performance Fixes Completed Locally
- **Alarm & FCM v2 Channels:** `alarm_channel_v2`, `missed_alarm_channel_v2`, `alarm_silent_channel_v2` active with `mBypassDnd=true` and `usage=USAGE_ALARM`; legacy v1 channels deleted on `V2334`.
- **`EC-025` (`AlarmService.kt`):** Wrapped `startForeground()` in `try/catch` with notification fallback for Android 14–16 `ForegroundServiceStartNotAllowedException` / `SecurityException`.
- **`EC-023` (`caregiver_dashboard_controller.dart`):** Added generation-guarded 3s auto-reconnect timer on `sosChannel` (mirrors `moodChannel`), cancelled in `onAppBackgrounded()` and `onClose()`.
- **`EC-028` (`cloudinary_service.dart`, both dashboard controllers):** Routed `cloudName`, `supabaseUrl`, and `supabaseAnonKey` through `AppConfig` (fixes `--dart-define-from-file` overrides).
- **Phase 02 Reliability:** `TaskModel.toCacheMap()`, `DateTime.tryParse()` guards in `ScheduleController`/`TaskController`, `_loadGeneration++` in `TaskController`/`EventsController`, 10–20s `.timeout()` across repositories/services/auth, `isClosed` guards, stale-receiver guards in `CaregiverDashboardController`, `ImagePicker` try/catch, `SingleChildScrollView` in `linked_users_controller.dart`, `reciever_status_chip.dart` `try/finally`, `direct_chat.dart` build mutation fix, `DropdownButtonFormField.initialValue`.
- **Phase 04 QA Fixes:** `unawaited(syncFcmToken())` with 10s timeouts (fixes 46.5s launch stall), `isTransientAuthStreamError()` (suppresses false 504 sign-in error snackbars), dark status bar icons on `policies_screen.dart` & `help_support_screen.dart`, updated `HelpSupportController` FAQs.
- **Phase 05 Performance Fixes:** Removed redundant no-op `onBackgroundMessage` handler (eliminated second `FlutterEngine`), concurrent 300ms splash hold + update check (cold start `1,488 ms`), `ensureConnected()` on resume + background timer pausing, `cacheWidth: 720` / `ResizeImage(width: 720)` on `chat_bgg.png` & `role2.png` (`-78%` decoded ARGB RAM).
- **Verified Previously Fixed / Refuted Stale Claims:**
  - `EC-008`: `sendSOS()` checks `caregiverCount == 0` and `!pushDelivered` (truthful messages, never falsely says `"SOS Sent"`).
  - `EC-018`: Alarm readiness banner (`Unmute Alarm`, `Allow Exact`, `Full-Screen`) already exists in `carereciever_dashboard.dart:509-515` and `receiver_notifications_screen.dart:579-585`.
  - `EC-033`: `dosage`/`instructions` and `weekly`/`tomorrow` Day 2 are implemented across Dart and Kotlin.
- **Android 16 Compliance (Manifest/Native):** `com.eldercare.app`, `minSdk=26`, `targetSdk=36`, `compileSdk=36`, `isMinifyEnabled=true`, `isShrinkResources=true`, `ndk.debugSymbolLevel="FULL"`, 6/6 64-bit `.so` 16 KB ELF aligned (per Phase 07 AAB check), `USE_EXACT_ALARM`/`ACTIVITY_RECOGNITION`/`FGS location` removed, Health Connect intents & `tel:112`/`mailto:` verified resolving on `V2334`.
- **Live Edge Function Secrets/Cleanup Confirmed (prior Phase 07 probe):** `CLOUDINARY_API_KEY`, `CLOUDINARY_API_SECRET`, `CLOUDINARY_CLOUD_NAME`, and `CRON_SECRET` exist live; `alarm-cron` returns `404`; all 4 active Edge Functions return `401` unauthenticated.

---

## 3. Everything That NEEDS FIXES (Code / Backend / Config / UI)

| ID | Severity | Area / File(s) | Exact Problem |
|---|---|---|---|
| **EC-001** | **Critical** | `android/key.properties`, `android/app/build.gradle.kts:79-89` | Missing release upload keystore; local release builds silently fall back to `CN=Android Debug`. |
| **EC-002** | **Critical** | Supabase `vcjztyllikszcdmhthvy`, `supabase/migrations/` | No `00000000000000_baseline_schema.sql` for original ~15 tables; live DB/PostgREST health & RLS parity unverified (`HTTP 000` timeouts in prior Phase 07 probe). |
| **EC-003** | **Critical** | `legal/data-deletion.html:64`, `env/prod.json`, domain | `https://eldercare.app/legal/*` unreachable (`HTTP 000`); `data-deletion.html:64` has placeholder anon key; `env/prod.json` missing. |
| **EC-005** | **Critical** | `android/app/src/main/res/values/secrets.xml`, consoles | Commented legacy Maps key still in `secrets.xml`; rotation of Cloudinary/Meta secrets, `ALERT_WEBHOOK_URL`, and deletion of unused `FIREBASE_SERVER_KEY` unverified. |
| **EC-006** | **Critical** | `android/app/google-services.json`, `lib/firebase_options.dart` | Lists both `com.example.elder_care` & `com.eldercare.app` with identical `mobilesdk_app_id` and `oauth_client: []`. |
| **EC-009** | **High** | `lib/modules/dashboard/views/main_scaffold.dart:215-248` | `SOSFab` only appears on tab `0` (`Home`), absent on `Chat`, `Schedule`, and `Profile`. |
| **EC-010** | **High** | `supabase/migrations/20261225000000_phase3_security_fixes.sql` | Drafted & reviewed, **not yet applied** (fixes `V-02`, `V-04`, `V-05`, `V-07`/`RG-04`, `V-08`, `V-10`, `V-15`, `V-19`, `RG-03`). |
| **EC-011** | **High** | `supabase/functions/*` | Live deploys predate Dec 23–25 edits (`alarm_channel_v2`, `410` stale token clearing, `V-03`, `EC-007` `target_user_id`, `EC-012` `caregiver_id` nulling). |
| **EC-013** | **High** | `android/app/src/main/kotlin/com/eldercare/app/HeartbeatWorker.kt` | `HeartbeatWorker.schedulePeriodic()` has **0 callers** anywhere (killed-app battery/location heartbeat & offline geofence flush never run). |
| **EC-014** | **High** | `lib/modules/care_receiver/controllers/carereceiver_dashboard_controller.dart` | If `sos_alerts` DB insert fails while offline, there is no durable local retry queue (only shows `Call 112` snackbar). |
| **EC-015** | **High** | `alarm_sync_service.dart:363`, `AlarmSyncHelper.kt:276` | Both call `record_dose_event` instead of `record_dose_event_with_status` (breaks duplicate-replay flag parsing). |
| **EC-016** | **High** | `reciever_service.dart`, `task_controller.dart`, `schedule_controller.dart`, `alarm_sync_service.dart`, `AlarmSyncHelper.kt` | Uses `limit(1)` / single `auth.caregiverId`, so secondary caregivers miss task & background dose outcome alerts. |
| **EC-017** | **High** | `caregiver_dashboard_controller.dart`, dashboard widgets | `health_vitals`, `fall_detected`, and `fitbit_connected` are read-only with zero writers in `lib/` (misleading UI / Play review risk). |
| **EC-024** | **Medium** | `MyFirebaseMessagingService.kt`, `GeofencePrefs.kt` | Remote `sync_geofence` FCM push does not check `sharing_paused` state. |
| **EC-026** | **Medium** | `task_repository.dart`, `task_controller.dart` | Concurrent multi-device task edits use last-write-wins without `updated_at` CAS check. |
| **EC-027** | **Medium** | `Notifications`, `Chat`, `Schedule` screens | Backend 503/timeout leaves screens blank or spinning instead of showing friendly offline/retry fallback. |
| **EC-029** | **Medium** | `android/app/src/main/res/values/secrets.xml:3` | Missing `translatable="false"` causes `:app:lintDebug` `MissingTranslation` error. |
| **EC-030** | **Medium** | `AndroidManifest.xml:71-78` | Custom URI scheme `io.supabase.flutter://` (`autoVerify="false"`) instead of verified HTTPS App Links. |
| **EC-034** | **Low** | `assets/` (~34.14 MB top-10 images), `res/raw/alarm.mp3` | Large unused/uncompressed PNG assets inflate download size *(keep `assets/sounds/*`!)*. |
| **EC-035** | **Low** | `android/hs_err_pid*.log`, `android/replay_pid*.log`, 6 analyze infos | Repo hygiene & minor style infos (`constants`, `ReceiverHeaderSection`, etc.). |
| **EC-037/38** | **Info** | `build.gradle.kts:116`, god controllers | Deprecated `androidx.security:security-crypto:1.1.0`; large controllers (post-launch). |

---

## 4. Everything TO BE DONE (Manual, Console, Legal & QA Tasks)

1. **Signing & Secrets:** Generate upload keystore outside repo, create `android/key.properties`, back up `.jks` + passwords in 2 encrypted offline vaults, rotate/verify Cloudinary & Meta secrets, delete legacy `FIREBASE_SERVER_KEY`, set `ALERT_WEBHOOK_URL`, revoke commented legacy Maps key in GCP, restrict active Maps key to `com.eldercare.app` + release SHA-1.
2. **Firebase Config:** Register `com.eldercare.app` as a standalone Android app in Firebase Console (`eldercare-3db06`), add upload + Play App Signing SHA-1/SHA-256, run `flutterfire configure`, confirm `oauth_client` is non-empty.
3. **Supabase DB & Deploy:** Investigate `/rest/v1/*` timeout in Dashboard, export baseline schema, verify/apply migrations `20261110`–`20261223`, apply `20261225000000_phase3_security_fixes.sql` on **staging first**, run `rls_audit.sql` + `run_live_security_suite.mjs`, deploy all 4 updated Edge Functions, enable **Confirm email** + strong password policy, disable Realtime **Allow public access**, delete orphaned Dec 21 QA users (`tag=bf138b2f`), verify nightly backups + 1 restore drill.
4. **Domain, Legal Hosting & `env/prod.json`:** Point an owned HTTPS domain to `legal/privacy.html` and `legal/data-deletion.html` (replacing placeholder anon key at line 64 with your **public anon key**), verify HTTP 200 without login wall, create `env/prod.json` from `env/prod.example.json`.
5. **Google Play Console (`EC-004`):**
   - Check developer account type & creation date (**personal accounts ≥ Nov 13, 2023 require 12 testers × 14 continuous days Closed Test!**).
   - Create **512×512 PNG** store icon (current logo is 386×386), **1024×500** feature graphic, and **2–8** clean phone screenshots.
   - Copy description + non-medical / `call 112` disclaimer from [docs/play_store_listing.md](file:///c:/Users/Kartik/StudioProjects/elder_care/docs/play_store_listing.md).
   - Record **3–4 unlisted YouTube demo videos** (`ACCESS_BACKGROUND_LOCATION`, `READ_STEPS`, `FOREGROUND_SERVICE_SPECIAL_USE`, `USE_FULL_SCREEN_INTENT`).
   - Complete Data Safety (link `data-deletion.html`, exclude dead vitals/fitbit claims), Health Apps, Health Connect, Background Location, FGS `specialUse`, FSI, Content Rating, Target Audience (18+), Ads (`No`), and **App Access** (1 linked Caregiver + 1 Receiver demo account, no 2FA).
   - Engage Indian privacy counsel for **DPDP Act 2023 / Rules 2025** review.
6. **2-Device Locked-Phone Real QA Matrix:** (Note: uninstall old `versionCode=4001` on `emulator-5554` before installing `versionCode=1`; turn up `STREAM_ALARM` volume on `V2334`.) Test signup/email confirm/OAuth, invite/consent/unlink, SOS (0/1/2 caregivers, airplane mode, `112`), medication alarms (locked/killed/Doze/reboot/exact-alarm denied/FSI denied), account switch isolation, background Safe Zone transition, Health Connect `READ_STEPS` grant/revoke, `tel:`/`mailto:`, avatar upload/replace, and full in-app + web account deletion.
7. **Unmeasured Perf Benchmarks:** Test on 3–4 GB RAM Android 10–13 phone, 8h battery drain (sharing ON vs OFF), sustained scroll jank, 5× login/logout leak test, and 500-pair staging load test.

---

## 5. How to Fix — Proposed Solutions (Ordered Execution Plan)

### Step 1 — Signing, Firebase & Lint Fixes (`~0.5 day`, Manual)
```powershell
# 1. Generate upload keystore outside repo
keytool -genkey -v -keystore C:\secure-vault\eldercare-upload-keystore.jks `
  -keyalg RSA -keysize 2048 -validity 10000 -alias upload

# 2. Copy template and fill credentials (gitignored)
Copy-Item android\key.properties.example android\key.properties

# 3. Regenerate clean Firebase config (after registering com.eldercare.app in Console)
flutterfire configure
```
- In `android/app/src/main/res/values/secrets.xml`: add `translatable="false"` to `<string name="google_maps_api_key" translatable="false">...</string>` and delete the commented legacy key line (after revoking it in Google Cloud Console). This clears the sole `:app:lintDebug` error.
- Optional hardening in `android/app/build.gradle.kts:79-89`: remove the local debug fallback for `bundleRelease` so accidental unsigned/debug AABs fail immediately.

### Step 2 — Supabase Backend Recovery, Migration & Deploy (`~1.0–1.5 days`)
```powershell
# 1. Check project health in Dashboard, then export baseline schema (from TCP 5432-capable network)
supabase db dump --schema public --file supabase/migrations/00000000000000_baseline_schema.sql

# 2. Push/verify migrations on STAGING first (20261110..20261223, then 20261225000000_phase3_security_fixes.sql)
supabase db push

# 3. Deploy all 4 updated Edge Functions (all 34/34 Deno tests ALREADY PASS locally!)
supabase functions deploy cloudinary-sign
supabase functions deploy send-fcm
supabase functions deploy delete-account
supabase functions deploy trigger-alarms --no-verify-jwt

# 4. Run live RLS verification after apply
#    Execute supabase/tests/rls_audit.sql in SQL Editor
#    node supabase/tests/run_live_security_suite.mjs
```
- Also set `ALERT_WEBHOOK_URL` and delete unused `FIREBASE_SERVER_KEY` in Supabase Secrets; enable **Confirm email** in Auth; disable **Allow public access** in Realtime.

### Step 3 — Host Legal Pages & Create `env/prod.json` (`~0.5 day`)
1. Replace `REPLACE_WITH_PUBLIC_ANON_KEY_WHEN_HOSTING` in `legal/data-deletion.html:64` with your **public anon key** (never `service_role`).
2. Host `legal/privacy.html` & `legal/data-deletion.html` (e.g., GitHub Pages / Cloudflare Pages / Vercel) over HTTPS and confirm both return `HTTP 200`.
3. Tighten `supabase/functions/_shared/cors.ts` to allowlist your hosted domain.
4. Copy `env/prod.example.json` → `env/prod.json` with real `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `PRIVACY_POLICY_URL`, and `DATA_DELETION_URL`.

### Step 4 — Remaining High-Priority Code Fixes (`~2.0–3.5 days`, after your product sign-off)
- **`EC-009` (`SOSFab` on all receiver tabs):** Add a compact SOS icon button in the `AppBar` of `Chat`, `Schedule`, and `Profile` (avoids colliding with the `addTask` FAB on `Schedule` and keeps existing design clean).
- **`EC-013` (`HeartbeatWorker.schedulePeriodic()`):** Call `HeartbeatWorker.schedulePeriodic(context)` when `configureAuthContext` runs on receiver devices *only* if `hasActiveTrackingConsent && !isSharingPaused`, and cancel it when paused or logged out.
- **`EC-014` (Offline SOS retry queue):** Mirror `AlarmSyncService` with a small `SharedPreferences` outbox storing timestamped failed `sos_alerts` inserts (with a 15–30 min TTL to avoid stale false alarms) flushed on reconnect; keep `Call 112` prominent immediately.
- **`EC-015` (`record_dose_event_with_status`):** *After* Step 2 deploys the SQL RPC live, switch `alarm_sync_service.dart:363` and `AlarmSyncHelper.kt:276` to call `record_dose_event_with_status` and read `response['duplicate']` / `response['dose_log']`.
- **`EC-016` (Multi-caregiver fan-out):** Add `getLinkedCaregiverIds()` (`List<String>`) in `reciever_service.dart` and update `task_controller.dart`, `schedule_controller.dart`, `alarm_sync_service.dart`, and `AlarmSyncHelper.kt` to loop all linked caregivers.
- **`EC-017` (Read-only vitals/fitbit/fall UI):** Wrap unbacked Heart Rate, SpO2, Fall Detected, and Watch Connected tiles behind a `const bool enableWearables = false;` feature flag until real ingestion ships (keeps Data Safety & Play review honest).
- **`EC-024` (`sync_geofence` pause check):** Persist `sharing_paused` in `GeofencePrefs` and skip `GeofenceManager.registerOrUpdate()` in `MyFirebaseMessagingService.kt` when paused.
- **`EC-027` (Offline/503 UI states):** Add bounded timeout + `"Couldn't load — Tap to retry"` states on `Notifications`, `Chat`, and `Schedule`.

### Step 5 — Optional Post-RC Polish (`~1.5–2.5 days`)
- Remove unused images from `assets/` (keep `assets/sounds/*`!) and convert `chat_bgg.png` / `role2.png` to `1080px` WebP (`~30 MB` savings).
- Delete stray `android/hs_err_pid*.log` & `replay_pid*.log`.
- Migrate `io.supabase.flutter://` to HTTPS App Links (`assetlinks.json`) once domain is live.
- Add adaptive launcher icons (`mipmap-anydpi-v26/`) & bundle `Nunito` fonts locally.
- Add `release/**` branch trigger to `.github/workflows/ci.yml` + run `deno test` in CI.
- Plan post-launch migration off `androidx.security:security-crypto:1.1.0` to Tink/DataStore and clean up the 6 Dart `info` lints.

### Step 6 — Final Clean Commit, Signed Build & Upload Gate
```powershell
# 1. Commit cleanly on release/production-readiness, then verify everything
flutter pub get
flutter analyze --no-pub --no-fatal-infos
flutter test
deno test --allow-net --allow-env supabase/functions/cloudinary-sign/index_test.ts supabase/functions/send-fcm/index_test.ts supabase/functions/trigger-alarms/index_test.ts supabase/functions/delete-account/index_test.ts
Push-Location android; .\gradlew.bat :app:testDebugUnitTest :app:lintDebug --no-daemon; Pop-Location

# 2. Build signed production App Bundle (.aab)
flutter build appbundle --release `
  --dart-define-from-file=env/prod.json `
  --obfuscate `
  --split-debug-info=build/symbols/1.0.0+1

# 3. Verify signing cert is your UPLOAD KEY (NOT CN=Android Debug)
keytool -printcert -jarfile build\app\outputs\bundle\release\app-release.aab

# 4. Record size & SHA-256 and archive mapping.txt + build/symbols/1.0.0+1/
Get-Item build\app\outputs\bundle\release\app-release.aab | Select-Object Length, LastWriteTime
Get-FileHash build\app\outputs\bundle\release\app-release.aab -Algorithm SHA256
```

### Total Estimated Remaining Time to `GO`
- **P0 manual + backend + signing + Play setup:** `~2.5–4.0` working days (plus external 14-day Closed Test if required by your Play Developer account type).
- **Recommended P1 code fixes (`EC-009`, `EC-013`–`EC-017`, `EC-024`, `EC-027`):** `~2.0–3.5` engineering days.
- **2-device locked-phone QA matrix:** `~1.0–1.5` days.
