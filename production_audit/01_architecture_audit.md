# ElderCare — Phase 01 Architecture Audit

- **Audit Date:** 2026-12-25
- **Target Platform:** Android / Google Play Store (`com.eldercare.app`)
- **Target Launch:** 27 January 2027
- **Mode:** Strictly inspection-only (zero source code modified, zero destructive operations, zero secrets printed)
- **Framework / SDK:** Flutter `3.38.9` (stable) / Dart `3.10.8` (`sdk: ^3.8.1`), Android `compileSdk 36`, `targetSdk 36`, `minSdk 26`, `ndkVersion 27.0.12077973`, Java 11, Kotlin `2.1.0`, AGP `8.9.1`
- **State Management:** GetX (`get: ^4.7.2`) exclusively — confirmed zero Provider, Riverpod, or Bloc dependencies or usages in `lib/` or `pubspec.yaml`.

---

## 1. Git & Workspace State

> **Important Observation:** This session performed zero git mutations (no checkout, commit, reset, branch, or stash). At the start of inspection, `HEAD` was on `bug_fixes` (`e1e966a`, tracking `origin/bug_fixes`). During inspection, an external change in the workspace moved `HEAD` to `release/production-readiness` (still at `e1e966a`) with `recovery/pre-phase05-head` and recovery tags (`recovery/pre-phase2-20261225`, `recovery/pre-phase06-20261225`, `recovery/pre-phase04-qa`, `recovery/pre-phase03-audit`) all pointing to `e1e966a`, and an empty/external `production_audit/04_screenshots/` directory appeared.

- **Current branch:** `release/production-readiness` at `e1e966a`
- **Existing recovery refs at `e1e966a`:** `recovery/pre-phase05-head`, `recovery/pre-phase2-20261225`, `recovery/pre-phase06-20261225`, `recovery/pre-phase04-qa`, `recovery/pre-phase03-audit`
- **Staged changes:** None
- **Unstaged modifications (19 tracked files, +212 / -14):**
  - Android: `AndroidManifest.xml`, `AlarmBootReceiver.kt`, `AlarmReceiver.kt`, `AlarmService.kt`, `GeofenceManager.kt`, `MainActivity.kt`, `MyFirebaseMessagingService.kt`, `AlarmSchedulerTest.kt`
  - Flutter: `lib/core/services/notification_service.dart`, `lib/modules/caregiver/controllers/care_link_controller.dart`, `lib/modules/caregiver/views/caregiver_dashboard.dart`
  - Supabase Edge Functions: `_shared/fcm.ts`, `send-fcm/index.ts`, `send-fcm/index_test.ts`, `trigger-alarms/index.ts`
  - Tests: `test/notifications_and_channels_test.dart`, `test/profile_and_invite_flow_test.dart`, `test/realtime_sync_lifecycle_test.dart`, `test/sos_audit_test.dart`
- **Untracked paths:** `SECURITY_REMEDIATION_PHASE1.md`, `android/.kotlin/`, `docs/`, `production_audit/`, `qa/`
- **Gitignored secret files (verified NOT tracked in git; values never inspected):**
  - Present locally: `lib/app/utils/constants.dart`, `lib/firebase_options.dart`, `android/app/google-services.json`, `android/app/src/main/res/values/secrets.xml`
  - Absent locally: `android/key.properties`, `env/prod.json`, `env/staging.json`
- **Repository hygiene issues (Low/Medium):**
  - Tracked JVM crash dumps & build artifacts in git: `android/hs_err_pid*.log`, `android/replay_pid*.log`, `android/build/reports/problems/problems-report.html`, `android/.kotlin/errors/*.log`.
  - Unused Firebase scaffolds tracked in git: `android/functions/` (commented-out helloWorld template) and `android/dataconnect/`.
  - Note: `.gitignore` ignores `android/build/` and `hs_err_pid*.log`, but already-tracked files remain in git index.

---

## 2. High-Level Repository & Runtime Architecture

```
elder_care/
├── lib/
│   ├── main.dart                          # Bootstraps Firebase, CrashReporter, Supabase, Cache, Notifications, AppLifecycleHandler
│   ├── preview_loaders.dart               # Standalone dev entry point (LoadingShowcaseScreen)
│   ├── app/
│   │   ├── utils/                         # AppSnackbar, BatteryStyle, mail_utils, phone_call, sound_utils, UserErrorMessages, (gitignored constants.dart)
│   │   └── widgets/                       # AppCachedImage, ElderCare loaders
│   ├── core/
│   │   ├── app_lifecycle_handler.dart     # WidgetsBindingObserver bridging foreground/background to controllers/managers
│   │   ├── bindings/bindings.dart         # InitialBinding (permanent repos/services/controllers + lazy ScheduleController)
│   │   ├── config/app_config.dart         # --dart-define env config with constants.dart fallback
│   │   ├── models/                        # EventModel, MessageModel, TaskModel, TimelineItem, UserModel
│   │   ├── repositories/                  # UserRepository, TaskRepository, EventRepository (SWR cache + Supabase)
│   │   └── services/                      # 19 services (alarm sync, native alarm, geofence, FCM, notifications, SOS audio, location, consent, crash, cache, cloudinary, app update, logger)
│   └── modules/
│       ├── auth/                          # AuthController + login, signup, forgot password, new password, role selection
│       ├── care_receiver/                 # ReceiverDashboardController (2,215 lines), ReceiverLocationController, ActivityController, ScheduleController + views/widgets
│       ├── caregiver/                     # CaregiverDashboardController (1,460 lines), CareLinkController, LocationController + map/safe-zone/health/dose widgets
│       ├── chat/                          # ChatController, DirectChatResolverController + chat screens
│       ├── dashboard/                     # NavController, MainScaffold (IndexedStack, lazy tab activation, role-gated FAB)
│       ├── events/                        # EventsController (+ inline SupabaseEventService wrapper) + dialogs/cards
│       ├── profile/                       # ProfileController, EditProfileController, LinkedUsersController, HelpSupportController + screens
│       ├── splash/                        # SplashController, SplashScreen, LoadingShowcaseScreen (kDebugMode-gated in Profile)
│       └── tasks/                         # TaskController + task section, dialogs, tiles
├── android/app/src/main/
│   ├── AndroidManifest.xml                # Permissions, deep links, Health Connect alias, AlarmActivity, AlarmService (specialUse), receivers, Geolocator FGS removal
│   ├── kotlin/com/eldercare/app/          # 12 Kotlin classes (MainActivity, Alarm*, Geofence*, HeartbeatWorker, MyFirebaseMessagingService)
│   └── res/                               # Layouts, raw/alarm.mp3, values/ & values-hi/ strings
├── supabase/
│   ├── config.toml                        # Local Supabase dev config (PG 17, Auth email confirmations=false locally)
│   ├── functions/                         # 4 Edge Functions (send-fcm, trigger-alarms, cloudinary-sign, delete-account) + _shared/ + Deno tests
│   ├── migrations/                        # 7 incremental SQL migrations (NO baseline schema migration!)
│   └── tests/                             # rls_audit.sql, rls_matrix.mjs, run_live_security_suite.mjs, draft_policies_not_applied.sql
├── legal/                                 # privacy.html, data-deletion.html
├── docs/                                  # play_store_listing.md, runbooks/
├── env/                                   # prod.example.json, staging.example.json (no real prod.json/staging.json)
├── test/                                  # 22 Dart test files (206 passing tests)
└── .github/workflows/ci.yml               # GitHub Actions CI: flutter, edge-functions (deno), android (gradle)
```

---

## 3. Navigation & Routing Pattern

- **No centralized named route table (`GetPage` / `routes`):** The app relies exclusively on imperative `Get.offAll(() => Screen())` and `Get.to(() => Screen())` calls with `MainScaffold` as the post-login shell.
- **Role-based tabs in `MainScaffold` (`IndexedStack` with lazy `_activatedTabs`):**
  - Caregiver: `[0] CaregiverDashboard`, `[1] DirectChatScreen`, `[2] LocationScreen`, `[3] ProfileScreen`
  - Care Receiver: `[0] ReceiverDashboardScreen`, `[1] DirectChatScreen`, `[2] ScheduleScreen`, `[3] ProfileScreen`
- **Single-map-surface pattern:** `NavController.activeMapTab` toggles between `0` (Home) and `2` (Location), swapping out `CaregiverMap` for a mint placeholder (`ColoredBox`) when inactive so only one native `GoogleMap` surface is mounted at a time.

---

## 4. Deep-Dive Audit of the 14 Core Subsystems

### 1. Authentication & Session Management
- **Implemented:** Email/password signup & login, Google & Facebook OAuth via `io.supabase.flutter://login-callback/`, password reset via `io.supabase.flutter://reset-callback/`, `NewPasswordScreen` protected by `isPasswordRecovery` flag, early PKCE error stream guard (`AuthController.installEarlyAuthErrorGuard`), `SplashController` offline-tolerant session refresh, server-enforced one-time role assignment (`assign_user_role` RPC + DB triggers), in-app account deletion via `delete-account` Edge Function, and centralized `performLogoutCleanup`.
- **Issues Found:**
  - **Bug (Medium) — Dead account-switch guard** in `lib/modules/auth/controllers/auth_controller.dart:872-896`: `user.value = loadedUser;` executes **before** `final prevUid = user.value?.id;`, making `prevUid != userId` permanently unreachable.
  - **Security (Medium) — Custom URI scheme deep links** (`AndroidManifest.xml:71-78`): `io.supabase.flutter://` with `android:autoVerify="false"` allows another app on the device to intercept OAuth/reset callbacks (mitigated partially by PKCE, not eliminated).
  - **Config Risk (High) — Email confirmation & password policy**: `supabase/config.toml` has `enable_confirmations = false` and `minimum_password_length = 6` locally; client enforces 8 chars (`AuthController.validatePassword`), while hosted Supabase Auth settings must be manually verified (previously reported OFF in `qa/RELEASE_GATE.md`).
  - **UX Gap (Low):** `HelpSupportController` tells users to tap `"Resend verification"` from login, which does not exist in `LoginScreen`.

### 2. Caregiver / Care-Receiver Linking
- **Implemented:** CSPRNG 12-character unambiguous invite code generation (`create_care_link_invite`, SHA-256 hashed in DB, 30-min TTL, max 5 active invites), rate-limited redemption (`request_care_link_with_invite`, 10 failures / 15 min), explicit receiver approval/rejection (`respond_care_link_consent`), safe partner profile lookup (`get_linked_partner_profiles` RPC excluding `email`, `care_id`, `fcm_token`), receiver switcher on caregiver dashboard for multi-receiver support, and unlinking with targeted cache/realtime teardown.
- **Issues Found:**
  - **Legacy Drift (Low):** `AuthController.signUp`, `insertUserIfNew`, and `fetchRoleAndNavigate` still call `CareLinkController.generateAndAssignCareId()` to populate legacy 6-digit `users.care_id`, and `HelpSupportController` FAQ still describes entering a Care ID.
  - **Multi-caregiver Inconsistency (High):** `CaregiverDashboardController`, `ReceiverDashboardController`, `EventsController`, `GeofenceBroadcastReceiver`, and `HeartbeatWorker` support multiple linked caregivers/receivers properly, whereas **`ReceiverService.getLinkedCaregiverId()` (`.limit(1)`)** is still used by `TaskController`, `ScheduleController`, `AlarmSyncService`, and `AlarmSyncHelper` (`auth.caregiverId`). Secondary caregivers silently miss task add/delete/complete and background dose outcome (`taken`, `snoozed`, `missed`, `dismissed`) pushes.

### 3. Supabase Database & RLS
- **Implemented:** 7 incremental SQL migrations in `supabase/migrations/` hardening RLS across 19+ tables (`users`, `care_links`, `care_connections`, `chats`, `chat_members`, `messages`, `user_locations`, `locations`, `geofences`, `sos_alerts`, `device_status`, `mood_tracking`, `steps_data`, `health_vitals`, `tasks`, `task_completions`, `events`, `appointments`, `alarm_instances`) plus `care_link_invites`, `care_link_consents`, `care_link_redeem_attempts`, `app_config`, `user_consents`, `cron_heartbeats`, `dose_logs`, `device_alarm_health`. Ownership-column lock triggers prevent reassignment of `user_id`/`receiver_id`/`sender_id`/`chat_id`. `pgcrypto` + `SECURITY DEFINER` RPCs pin `search_path`.
- **Issues Found:**
  - **Critical (DB Deployment / Baseline):** There is **no baseline schema migration** (`00000000000000_baseline_schema.sql`) creating the original ~19 tables — fresh staging/DR rebuilds from `supabase/migrations/` alone are impossible. Live migration status on `vcjztyllikszcdmhthvy` could not be verified during this inspection-only session (historical `qa/RELEASE_GATE.md` from 2026-12-21 flagged `20261221000000` and `20261221010000` as unapplied — must verify in Supabase Dashboard).
  - **High — `messages_update_member` RLS over-permissive** (`20261221010000_phase2_prod_security_hardening.sql:334-337`): allows any chat member to `UPDATE` any column (including message `content`, not just `is_seen`) of messages sent by the other participant (ownership triggers only lock `chat_id` and `sender_id`).
  - **High — Realtime UUID regex bug** (`20261221010000:898` / policy `realtime_tracking_receive`): regex `^[0-9a-fA-F-]{36}$` accepts non-UUID strings (e.g., 36 hyphens) and can throw PostgreSQL `22P02` on `::uuid` cast.
  - **High — `record_dose_event` vs `record_dose_event_with_status` mismatch** (`20261221040000_alarm_sync_and_dose_logs.sql`): Both Dart `AlarmSyncService` and Kotlin `AlarmSyncHelper` call `record_dose_event` (returns raw `dose_logs` row with no `duplicate`/`inserted` flag) instead of `record_dose_event_with_status`. As a result, `isDuplicateRpcResponse()` and `parseDuplicateFlag()` always return `false` on server replays!
  - **Medium — `dose_logs` & `device_alarm_health` RLS**: Use bidirectional `is_linked()` instead of directional `is_linked_caregiver()`, and `dose_logs` permits direct `INSERT`/`UPDATE` by linked caregivers (bypassing `record_dose_event` monotonicity).
  - **Medium — `record_dose_event` hardcodes `interval '10 minutes'`** for `snoozed_until` instead of using the task's `snooze_minutes` column.
  - **Medium — `release_failed_alarm` has no retry cap or backoff** (`20261221010000:854-872`): permanent FCM errors (e.g. `UNREGISTERED` token) can loop on every cron tick indefinitely.
  - **Medium — Cron jobs not codified in migrations:** Neither `trigger-alarms` nor `materialize_upcoming_doses` `pg_cron` schedules are defined in `supabase/migrations/`.
  - **Low — `delete-account` relies on FK cascades for `dose_logs` & `device_alarm_health`** rather than explicit cleanup in `cleanups[]` (cascade works when `users` row is deleted if FK constraints exist).

### 4. Realtime Subscriptions
- **Implemented:**
  - `LocationRealtimeManager` (singleton, reference-counted, `private: true` broadcast channel `tracking:<receiverId>`).
  - `CaregiverDashboardController` manages 5 Postgres Changes channels (`vitals_`, `steps_`, `sos_`, `mood_`, `device_status_`), with mood reconnect timer and `onAppResumed()` recovery.
  - `ChatController` manages `chat:<chatId>` with tab-visibility pause/resume and `mergeIncomingMessage` dedup.
- **Issues Found:**
  - **Medium:** `CaregiverDashboardController` lacks reconnect timers on `sosChannel`, `vitalsChannel`, `stepsChannel`, and `deviceStatusChannel` (only `moodChannel` has `_scheduleMoodReconnect` and `LocationRealtimeManager` has `reconnectAll()`).
  - **Medium:** `ReceiverDashboardController` creates `_trackingChannel` directly instead of coordinating through `LocationRealtimeManager`.
  - **Medium:** Private Realtime broadcast (`private: true`) requires `20261221010000` `realtime.messages` policies **and** private channels enabled in the live Supabase Dashboard; otherwise live location broadcast fails silently.

### 5. Medication Management
- **Implemented:** Full CRUD via `TaskRepository` (SWR cache + legacy column fallback for `PGRST204`/`42703`), `TaskController`, and dialogs; medicine vs normal task toggle, dosage, instructions, repeat types (`none`, `tomorrow`, `daily`, `weekly`, `custom`), `completed_dates` per-day tracking, `AlarmHealthDoseCard` displaying today's `taken`/`snoozed`/`missed`/`pending` counts, and undo delete.
- **Issues Found:**
  - **High:** `TaskController.addTask`, `deleteTaskConfirmed`, `markTaskCompleted`, and `ScheduleController.markTaskCompleted` only notify **one** caregiver via `ReceiverService.getLinkedCaregiverId()`.
  - **Medium:** `TaskController.undoDelete()` recreates the deleted task via `createTask()` with a **new primary key**, breaking historical `dose_logs` foreign key links (because `dose_logs.task_id` cascades on delete when hard-deleting from `tasks` instead of soft-deleting via `deleted_at`!).
  - **Medium:** `AlarmHealthDoseCard` silently swallows all Supabase errors (`catch (_) {}`), hiding RLS/network failures as stale or zero counts.

### 6. Task Management
- **Implemented:** Shared `tasks` model/repository with caregiver and receiver views, `ScheduleController` projecting repeating tasks onto `[startOfDay, endOfDay)` with request-generation guards against rapid date switching.
- **Issues Found:**
  - **Medium:** `EventsController.undoDeleteEvent()` does **not** reschedule the native or remote alarm after restoring an event.
  - **Low:** `lib/modules/events/widgets/add_edit_event_dialog.dart:261` contains `//todo fix sizing here` with stacked `SizedBox(height: 16); SizedBox(height: 8);`.
  - **Low:** `add_edit_event_dialog.dart:204` uses deprecated `DropdownButtonFormField.value` (analyzer info).

### 7. GPS & Location Tracking
- **Implemented:** Adaptive movement-aware policy (`AdaptiveLocationPolicy`: `stationary` 12m, `moving` 2m30s, `breach` 25s), distance/cooldown DB write throttling (15m backup, 50m + 2m cooldown), real fix timestamp preservation, invalid `(0, 0)` filtering, monotonic `updated_at` DB trigger (`20261221020000`), consent & pause/resume controls (`ConsentService`), and `ReceiverLocationController` fallback.
- **Issues Found:**
  - **High — `HeartbeatWorker` is dead code:** `HeartbeatWorker.schedulePeriodic(context)` is **never called anywhere** in Kotlin or Dart. `NativeGeofenceService.scheduleHeartbeatNow()` is also never invoked. The documented Option B 30-minute background heartbeat (battery + last location + offline geofence flush) does not run.
  - **Medium — Hardcoded `constants.*` bypasses `AppConfig`:** Both `CaregiverDashboardController._syncNativeAuthContext()` and `ReceiverDashboardController._syncNativeAuthContext()` pass `constants.supabaseUrl` and `constants.supabaseKey` directly instead of `AppConfig.supabaseUrl` / `AppConfig.supabaseAnonKey`, breaking `--dart-define-from-file` staging/prod overrides for native geofencing and background sync.
  - **Medium — Stale location risk when killed:** Because `HeartbeatWorker` is never scheduled and `GeolocatorLocationService` is explicitly removed via `tools:node="remove"`, live location updates stop while the receiver app is killed unless a geofence transition occurs.

### 8. Safe Zones & Geofencing
- **Implemented:** Caregiver map-based setup/edit/remove with validation (100m–5,000m in UI; 50m–10,000m in DB/native), native Play Services `GeofencingClient` (`GeofenceManager.kt`, `FLAG_MUTABLE` on API 31+), `GeofenceBroadcastReceiver.kt` headless sync to `user_locations` & `send-fcm` (all caregivers), accuracy filtering, dwell confirmation, duplicate/bounce suppression, EncryptedSharedPreferences storage (`GeofencePrefs.kt`) with fail-closed in-memory fallback, and ack-after-2xx offline event queue.
- **Issues Found:**
  - **Medium:** `GeofencePrefs` uses `androidx.security:security-crypto:1.1.0` (deprecated AndroidX library).
  - **Medium:** No real-device verification of killed-app geofence transition, token refresh while headless, or OEM battery-restriction survival.
  - **Low:** `GeofenceManager` registration ignores `ConsentService.isSharingPaused` on its own (relies on Dart calling `removeGeofence()` when pausing; a late `sync_geofence` FCM push while paused could re-register the geofence on the receiver device!).

### 9. Google Maps
- **Implemented:** `CaregiverMap` (Home tab) and `LocationScreen` (Location tab) using `google_maps_flutter: ^2.12.3`, single active map surface optimization, custom map markers (`ElderCareMapMarkers`), external Google Maps directions launch (`url_launcher`), and `assets/map_style.json`. API key injected via `@string/google_maps_api_key` in gitignored `secrets.xml`.
- **Issues Found:**
  - **Medium (Verification Required):** Google Maps API key restrictions (Android package `com.eldercare.app` + release signing SHA-1 + Maps SDK restriction) and billing quota alerts must be verified in Google Cloud Console before launch.
  - **Low:** `CaregiverMap` defaults camera target to center of India `(20.5937, 78.9629)` when `lat == 0 && lng == 0`.

### 10. FCM & Local Notifications
- **Implemented:** `NotificationService` (Dart) + `MyFirebaseMessagingService.kt` (Kotlin) + `send-fcm` Edge Function (OAuth2 HTTP v1, care-link & directional type enforcement, body/rate limits, data-only SOS & `sync_schedules`). Versioned v2 notification channels (`alarm_channel_v2`, `alarm_silent_channel_v2`, `missed_alarm_channel_v2`) created exclusively in Kotlin with `bypassDnd(true)` and `VISIBILITY_PUBLIC`, plus legacy v1 channel deletion. `clearTokenOnLogout()` clears server token and deletes local FCM token. Deferred cold-start tap routing (`consumePendingNotificationTap`).
- **Issues Found:**
  - **High — `sos`, `alarm_missed`, `alarm_snoozed`, `alarm_dismissed`, `task_completed`, `chat` do NOT call `matchesActiveUser()`** in `MyFirebaseMessagingService.kt`. If User B signs in on a device before User A's token rotation completes server-side, User A's incoming SOS/alarm/chat push could display or ring on User B's phone.
  - **Medium:** `send-fcm` in-memory rate limit (`rateBuckets` Map) resets on isolate cold start and is not shared across concurrent Edge Function isolates (`6 SOS/min` per caller could also drop retries when 5+ caregivers are linked).
  - **Medium:** `NotificationService.syncFcmToken()` does not surface token registration failure to the user/ops, leaving a silent dead-push state if Google Play Services fails.
  - **Informational:** `MyFirebaseMessagingService` uses `Settings.System.DEFAULT_ALARM_ALERT_URI` rather than the bundled `android/app/src/main/res/raw/alarm.mp3` (if device default alarm sound is silent/missing, no custom sound plays).

### 11. Alarm Scheduling & SOS
- **Implemented:** Native `AlarmScheduler.kt` (`setAlarmClock` with `setExactAndAllowWhileIdle` and `setAndAllowWhileIdle` fallbacks), collision-resistant `requestCodeFor`, Direct Boot support (`AlarmBootReceiver.kt` with `LOCKED_BOOT_COMPLETED`, `BOOT_COMPLETED`, `MY_PACKAGE_REPLACED`, `TIME_SET`, `TIMEZONE_CHANGED`, `SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED`), CE+DE mirrored alarm storage, `AlarmService.kt` ordered multi-alarm queue with SOS preemption, phone-call-safe volume (25%), DND-aware vibration, 2-min unanswered escalation to `missed`, durable `dose_outbox` with in-flight leases and per-`client_event_id` notification claims, `AlarmActivity.kt` full-screen lock-screen UI, `AlarmSyncService.dart` full snapshot reconciliation, single-siren coordination (`EmergencyAlertService` yields to active native SOS), and `device_alarm_health` reporting.
- **Issues Found:**
  - **Critical (Play Store / Android 14+):** `SCHEDULE_EXACT_ALARM` is denied by default on fresh Android 14+ installs. While `AlarmReadiness` detects it and `ReceiverNotificationsScreen` surfaces warnings, `AlarmScheduler.scheduleRecord()` only opens Settings when `context is Activity` — FCM-scheduled alarms silently fall back to inexact delivery.
  - **High — Single-caregiver native outbox notifications:** `AlarmSyncHelper.flushOutboxBlocking()` and `AlarmSyncService.flushPendingDoseEvents()` notify only **one** caregiver (`auth.caregiverId` / `ReceiverService.getLinkedCaregiverId()`).
  - **High — Unverified server-side dedup:** Both call `record_dose_event` instead of `record_dose_event_with_status` (see §4.3).
  - **High — No offline SOS retry queue:** In `ReceiverDashboardController.sendSOS()`, if inserting into `sos_alerts` fails offline, the SOS is not queued for retry (shows failure snackbar instructing to call `112`).
  - **Medium:** `AlarmService.startForeground()` is not wrapped in a `try/catch` for `ForegroundServiceStartNotAllowedException` / `SecurityException` on Android 14+ edge cases.
  - **Medium:** Native alarms are not namespaced by `userId` (mitigated on explicit logout by `clearAll()`, not on abrupt process death mid-account-switch).
  - **Medium:** `AlarmSyncService` (`syncAllAlarmsToDevice`) and `AlarmSyncHelper` (`syncSchedulesFromServerBlocking`) both implement reconciliation, and `device_alarm_health` / `dose_logs` fall back silently when tables are absent.

### 12. Health Connect & Vitals
- **Implemented:** Android `health: ^13.3.1` reading daily `READ_STEPS` only after prominent disclosure dialog (`showHealthConnectDisclosureDialog`), SDK availability check (`getHealthConnectSdkStatus`), midnight rollover flush, unchanged-count write skipping, and Android 14+ `ViewPermissionUsageActivity` alias in `AndroidManifest.xml`.
- **Issues Found:**
  - **High — Incomplete / Unbacked Vitals UI:** Caregiver dashboard (`HealthStatusSectionWidget` & `StatusSection`) prominently displays **Heart Rate**, **Oxygen (SpO2)**, **Fall Detected**, and **Watch Connected (`fitbit_connected`)** sourced from `health_vitals` and `device_status`, **but zero code in `lib/` or `android/` produces/writes any of those values.** Play Store review and real users will see perpetually empty `--` / disconnected watch UI unless a wearable/sensor integration is built or the UI is explicitly scoped/hidden (do not mock!).
  - **Low:** Unused fields `minHeartRateAlertBpm`, `maxHeartRateAlertBpm`, `minOxygenAlertPercent` sit on `CaregiverDashboardController` (intentionally `null` pending clinician sign-off).

### 13. Background Services & Permissions
- **Declared Android permissions (`AndroidManifest.xml`):** `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION`, `ACCESS_BACKGROUND_LOCATION`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SPECIAL_USE`, `INTERNET`, `POST_NOTIFICATIONS`, `SCHEDULE_EXACT_ALARM`, `RECEIVE_BOOT_COMPLETED`, `WAKE_LOCK`, `USE_FULL_SCREEN_INTENT`, `MODIFY_AUDIO_SETTINGS`, `VIBRATE`, `android.permission.health.READ_STEPS`.
- **Good Play-policy hygiene:** `USE_EXACT_ALARM` and `ACTIVITY_RECOGNITION` are NOT declared in source manifest; `com.baseflow.geolocator.GeolocatorLocationService` is stripped with `tools:node="remove"` so `FOREGROUND_SERVICE_LOCATION` is avoided; `allowBackup="false"`, `usesCleartextTraffic="false"`; `<queries>` includes `tel:`, `mailto:`, and `com.google.android.apps.healthdata`.
- **Play Store review gates (Critical/High):** `ACCESS_BACKGROUND_LOCATION`, `health.READ_STEPS`, `FOREGROUND_SERVICE_SPECIAL_USE`, and `USE_FULL_SCREEN_INTENT` all require Google Play Console declarations and demo videos (see `docs/play_store_listing.md`). Note: `docs/play_store_listing.md` checklist exists, but actual hosted legal URLs and demo videos must be completed before submission.

### 14. GetX Dependency & Controller Lifecycle
- **Exclusively GetX:** Verified zero Provider/Riverpod/Bloc imports.
- **Lifecycle patterns:** `InitialBinding` registers permanent `CacheService`, `UserRepository`, `TaskRepository`, `EventRepository`, `AuthController`, `NavController`, `CareLinkController`, `TaskController`, `EventsController`, and fenix `ScheduleController`. `AppLifecycleHandler` pauses/resumes `ChatController`, `LocationController`, `ActivityController`, and `ReceiverDashboardController`. `AuthController.performLogoutCleanup` disposes and deletes tagged `LocationController` and `ChatController` instances and resets permanent controllers.
- **Issues Found:**
  - **Medium — God controllers / tight coupling:** `ReceiverDashboardController` (2,215 lines) and `CaregiverDashboardController` (1,460 lines) mix business logic, Supabase queries, realtime channels, native bridges, and `Get.dialog` UI presentation directly.
  - **Medium — Redundant `Get.put(..., permanent: true)` scattered across views:** `CareLinkController`, `ReceiverDashboardController`, `ActivityController`, `TaskController`, `CaregiverDashboardController`, and `ReceiverLocationController` are registered defensively inside multiple screens/controllers rather than exclusively in Bindings.
  - **Low — `ChatScreen` dead overflow menu button:** `lib/modules/chat/views/chat_screen.dart:191` has `IconButton(tooltip: 'More options', icon: const Icon(Icons.more_vert), onPressed: () {})` — an empty no-op button visible in production UI.
  - **Low — `profile_screen.dart` imports `LoadingShowcaseScreen`:** Properly gated behind `if (kDebugMode)`, though `loading_showcase_screen.dart` (998 lines) and `preview_loaders.dart` remain in `lib/`.
  - **Low — `OtpInputRow` in `care_link_screen.dart`:** Unused legacy 6-digit OTP widget (now replaced by 12-char invite text field) — dead code.

---

## 5. Configuration, Dependencies & Code Quality Findings

### `pubspec.yaml` & Dependency Hygiene
- **Misplaced dev dependency (Low):** `flutter_launcher_icons: ^0.14.4` is listed under `dependencies` instead of `dev_dependencies`.
- **Redundant dependency (Low):** `supabase: ^2.8.0` is listed alongside `supabase_flutter: ^2.9.1` (which already re-exports `supabase`).
- **Orphaned config block (Informational):** `flutter_native_splash:` config block exists in `pubspec.yaml`, without a `flutter_native_splash` dependency.
- **Packages with 0 direct imports in `lib/` (14 total; 3 referenced in `test/` or `android/`):**
  - Completely unused in `lib/`, `test/`, and `android/app/src/`: `cupertino_icons`, `fl_chart`, `flutter_launcher_icons` (CLI tool), `font_awesome_flutter`, `flutter_datetime_picker_plus`, `flutter_datetime_picker_bdaya`, `glassmorphism`, `flutter_floating_bottom_bar`, `syncfusion_flutter_gauges`, `image_cropper`, `country_code_picker`.
  - Referenced only in `test/` or transitive/indirect: `supabase` (124 refs in tests), `foundation` (2 refs — note: `foundation: ^0.0.5` is a suspicious/unnecessary third-party pub package distinct from `package:flutter/foundation.dart`!), `timezone` (67 refs in tests).
- **Outdated packages:** `flutter pub get` reports 157 packages have newer versions incompatible with current constraints (major upgrades include `firebase_core 4->5`, `firebase_crashlytics 5->6`, `firebase_messaging 16->17`, `flutter_local_notifications 19->23`, `health 13->14`, `image_cropper 11->14`, `package_info_plus 8->10`, `google_fonts 8->9`, `fl_chart 0.69->1.3`). Do **not** blindly bump majors; triage security/targetSdk-relevant packages selectively.

### Hardcoded Configuration & Bypassed `AppConfig`
- `lib/core/services/cloudinary_service.dart:51` uses `constants.cloudName` instead of `AppConfig.cloudName`.
- `lib/modules/caregiver/controllers/caregiver_dashboard_controller.dart:130-131` uses `constants.supabaseUrl`/`constants.supabaseKey` instead of `AppConfig`.
- `lib/modules/care_receiver/controllers/carereceiver_dashboard_controller.dart:342-343` uses `constants.supabaseUrl`/`constants.supabaseKey` instead of `AppConfig`.
- `lib/modules/profile/views/about_screen.dart:25` and `lib/modules/profile/views/help_support_screen.dart:17,337` hardcode support email `work.kartikkumar@gmail.com` instead of `AppConfig.supportEmail`.
- `AppConfig` (`lib/core/config/app_config.dart:40,45`) and migration `20261221030000` default to `https://eldercare.app/legal/privacy.html` and `https://eldercare.app/legal/data-deletion.html`, while `env/prod.example.json` uses placeholder `https://YOUR_DOMAIN/legal/...`.
- `env/prod.json` and `env/staging.json` do not exist locally.

### Android Release Configuration & CI/CD
- `android/app/build.gradle.kts` enables R8 minify + resource shrinking (`isMinifyEnabled = true`, `isShrinkResources = true`, `proguard-rules.pro` keeps native classes and strips `Log.v/d/i`), `debugSymbolLevel = "FULL"`, and `coreLibraryDesugaringEnabled = true`.
- **Critical Release Blocker:** `android/key.properties` does not exist locally, and `build.gradle.kts:79-85` **falls back to debug signing config** for local release builds (only throws if `requireReleaseSigning=true` or `CI=true`). Play Store rejects debug-signed bundles.
- **CI (`.github/workflows/ci.yml`):** Runs 3 jobs (`flutter`, `edge-functions`, `android`) on push to `main`/`bug_fixes` and PR to `main`. Note: current branch is `release/production-readiness`, which is **not** in the CI `push.branches` trigger! CI also does not build a release AAB or verify release signing / merged manifest permissions.
- **Missing local tool:** `deno` is not installed locally (Edge Function tests cannot run locally).
- **Android SDK hygiene:** `flutter doctor -v` reports some Android licenses are not accepted.
- **Package ID mismatch risk:** `qa/RELEASE_GATE.md` noted old Maps API key restriction guidance referenced `com.example.elder_care`, whereas actual `applicationId` is **`com.eldercare.app`**. Verify Google Cloud & OAuth restrictions match `com.eldercare.app`.

### Code Quality Scans
- **TODO/FIXME/HACK/XXX:** Only 1 real TODO found: `lib/modules/events/widgets/add_edit_event_dialog.dart:261` (`//todo fix sizing here`).
- **Raw `print()` calls:** `0` in `lib/`.
- **Empty callbacks:** `lib/modules/chat/views/chat_screen.dart:191` (`onPressed: () {}`).
- **Mock/stub functionality in `lib/`:** None found in production paths (though `health_vitals` / `fitbit_connected` / `fall_detected` lack any data producer).
- **Release log hygiene:** `AppLogger.installReleaseDebugPrintGuard()` silences `debugPrint` in release builds, and `proguard-rules.pro` strips `Log.v/d/i`. `Log.w`/`Log.e` calls in Kotlin still remain active in release builds and should stay PII-free.
