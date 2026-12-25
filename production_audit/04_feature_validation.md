# ElderCare — Phase 4: Feature-by-Feature Functional Validation

> **Date:** 2026-12-25  
> **Devices Connected:**  
> - Physical: `vivo V2334` (`10BE4D0E3M000AX`, Android 16 / API 36, `versionCode=1`, profile/debuggable build installed)  
> - Emulator: `sdk_gphone64_x86_64` (`emulator-5554`, Android 15 / API 35, `versionCode=4001`, debuggable build installed)  
> **Rule:** Honest classification only (`PASS` / `FAIL` / `BLOCKED` / `NOT TESTED`). Unit/widget tests are explicitly distinguished from live device/backend E2E tests.

---

## 1. Automated Unit / Widget / JVM Test Results (Verified Today)

| Suite | Result | Details |
|---|---|---|
| `flutter analyze --no-pub --no-fatal-infos` | **PASS** | `0` errors, `0` warnings, `6` info hints |
| `flutter test --reporter compact` | **PASS** | `217 / 217` passed in `9 s` (24 test files incl. Phase 02 & Phase 04 tests) |
| `:app:testDebugUnitTest` (`AlarmSchedulerTest`) | **PASS** | `14 / 14` passed, `0` skipped, `0` failures (`build/app/test-results/testDebugUnitTest/TEST-com.eldercare.app.AlarmSchedulerTest.xml`) |
| `supabase/functions/*_test.ts` (Deno) | **BLOCKED** | `deno` not installed on host (31 tests unrun) |

---

## 2. Feature Validation Matrix

| Feature Area | Test Case | Evidence Type | Status | Notes |
|---|---|---|---|---|
| **Authentication** | Transient 504 refresh error suppression | Unit + Widget (`phase04_qa_fixes_test.dart`) | **PASS** | Suppresses red snackbar when not explicit OAuth sign-in |
| **Authentication** | PKCE code-verifier error messaging | Unit + Widget | **PASS** | Friendly user message verified |
| **Authentication** | Cross-user logout `prevUid` cleanup | Code inspection | **PASS** | Fixed in `auth_controller.dart:905` |
| **Authentication** | Offline logout `fcm_token` clear timeout | Code inspection + test | **PASS** | 8s timeout added |
| **Authentication** | Live email signup / login / password reset / session restore | Live E2E | **BLOCKED** | Requires healthy live Supabase DB + dedicated test accounts |
| **Caregiver / Receiver Linking** | Invite RPC UI & error handling | Widget (`profile_and_invite_flow_test.dart`) | **PASS** | Friendly retry message verified |
| **Caregiver / Receiver Linking** | Multi-caregiver fan-out on task/dose alerts | Code inspection | **FAIL** | `EC-016`: `reciever_service.dart` uses `limit(1)` in `alarm_sync_service.dart`, `task_controller.dart`, `schedule_controller.dart`, `AlarmSyncHelper.kt` |
| **Caregiver / Receiver Linking** | Live link / unlink / permission isolation / invalid invite | Live 2-device E2E | **BLOCKED** | Requires 2 test accounts + live DB (`V-05` unlink chat trigger pending deploy) |
| **Tasks** | CRUD helpers, `toCacheMap()`, `resetState()` race guard | Unit (`phase02_architecture_reliability_test.dart`) | **PASS** | Server-managed columns preserved in cache only |
| **Tasks** | Concurrent multi-device edit conflict (`TASK-02`) | Code inspection | **FAIL** | `EC-026`: last-write-wins without `updated_at` CAS |
| **Tasks** | Realtime sync & restart persistence | Live 2-device E2E | **BLOCKED** | Live DB/test accounts required |
| **Medication & Alarms** | `dosage`/`instructions` fields & `tomorrow`/`weekly` repeat | Code inspection + `AlarmSchedulerTest` (`14/14`) | **PASS** | Prior `BUG-P04-07`/`08` confirmed implemented in source |
| **Medication & Alarms** | v2 notification channels (`mBypassDnd=true`, v1 deleted) | Physical `V2334` (`dumpsys notification`) | **PASS** | `alarm_channel_v2`, `missed_alarm_channel_v2`, `alarm_silent_channel_v2` active; v1 `mDeleted=true` |
| **Medication & Alarms** | `SCHEDULE_EXACT_ALARM` / `USE_FULL_SCREEN_INTENT` runtime state | Physical `V2334` & `emulator-5554` (`appops`) | **PASS (Expected OS behavior)** | `V2334`: `SCHEDULE_EXACT_ALARM` default, `USE_FULL_SCREEN_INTENT` rejected until granted; `carereciever_dashboard.dart:509-515` already has readiness banner (`Unmute Alarm`, `Allow Exact`, `Full-Screen`) |
| **Medication & Alarms** | Dose replay duplicate flag RPC contract (`EC-015`) | Code inspection | **FAIL** | Both `alarm_sync_service.dart:363` and `AlarmSyncHelper.kt:276` call `record_dose_event` instead of `record_dose_event_with_status` |
| **Medication & Alarms** | `AlarmService.startForeground()` Android 14+ guard (`EC-025`) | Code inspection | **FAIL** | Missing try/catch around `startForeground()` (`AlarmService.kt:173`) |
| **Medication & Alarms** | Live locked-phone / Doze / reboot ringing & missed alert | 2-device physical E2E | **NOT TESTED** | Requires live receiver + caregiver accounts & unmuted alarm volume |
| **SOS** | Truthful SOS messaging (`0` caregivers / push fail) | Code inspection + `sos_audit_test.dart` | **PASS** | Prior Phase 07 claim refuted — `caregiverCount` & `pushDelivered` checked |
| **SOS** | `SOSFab` presence on all 4 receiver tabs (`EC-009`) | Code inspection (`main_scaffold.dart:215`) | **FAIL** | Present on tab `0` (`Home`) only; missing on `Chat`, `Schedule`, `Profile` |
| **SOS** | Offline SOS DB insert retry queue (`EC-014`) | Code inspection | **FAIL** | No local retry queue if `sos_alerts` insert fails |
| **SOS** | Live 2-device locked-phone SOS | 2-device physical E2E | **NOT TESTED** | Requires live linked test accounts |
| **Location & Safe Zones** | Geofence permission state on `V2334` | Physical `V2334` (`dumpsys package`) | **INFO** | `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION`, `ACCESS_BACKGROUND_LOCATION` currently `granted=false` on `V2334` |
| **Location & Safe Zones** | `HeartbeatWorker.schedulePeriodic()` wiring (`EC-013`) | Code inspection | **FAIL** | Zero callers anywhere in Kotlin or Dart |
| **Location & Safe Zones** | `sync_geofence` respects paused sharing (`EC-024`) | Code inspection | **FAIL** | No `sharing_paused` check in Kotlin |
| **Location & Safe Zones** | Live entry/exit background detection & battery restriction test | Physical E2E | **NOT TESTED** | Requires granted background location + live link |
| **Health Connect** | `ACTION_SHOW_PERMISSIONS_RATIONALE` intent | Physical `V2334` (`resolve-activity`) | **PASS** | Resolves to `com.eldercare.app/.MainActivity` |
| **Health Connect** | `VIEW_PERMISSION_USAGE` (`HEALTH_PERMISSIONS`) intent | Physical `V2334` (`resolve-activity`) | **PASS** | Resolves to `com.eldercare.app/.ViewPermissionUsageActivity` |
| **Health Connect** | `READ_STEPS` live grant/revoke/sync | Physical E2E | **NOT TESTED** | `READ_STEPS` currently `granted=false` on `V2334` |
| **Health Vitals** | `health_vitals`, `fall_detected`, `fitbit_connected` producers | Code inspection | **FAIL** | `EC-017`: read-only with zero write paths in `lib/` |
| **Notifications & FCM** | Active-user guard on incoming pushes (`EC-007`) | Code inspection (`MyFirebaseMessagingService.kt:248`) | **FAIL** | Fails open on blank `targetReceiverId`; missing guard on `sos`/`alarm_missed`/etc. |
| **External Intents** | `tel:112` dialer intent | Physical `V2334` (`resolve-activity`) | **PASS** | Resolves to `TwelveKeyDialer` |
| **External Intents** | `mailto:` support email intent | Physical `V2334` (`resolve-activity`) | **PASS** | Resolves to `ResolverActivity` |
| **Maps** | Google Maps init, marker accuracy, permission denial, offline | Live E2E | **NOT TESTED** | Requires caregiver login & granted location / network |
| **UI / Accessibility** | Small 5-inch @ 200% font scale, light status bar icons, Help FAQ | Widget (`accessibility_fixes_test.dart`, `phase04_qa_fixes_test.dart`) | **PASS** | No overflow in tested widgets |
| **UI / Error States** | Offline/503 blank/infinite spinner on Notifications/Chat/Schedule | Prior Phase 04 screenshots (`05`–`07`) | **FAIL** | `EC-027` open |
| **App Launch** | Cold launch & crash-free exit history (`V2334`) | Physical `V2334` (`am start -W`, `exit-info`) | **PASS** | `COLD` `1,488 ms`, `0` crashes/ANRs |

---

## 3. Summary Counts (Phase 4)

- **Automated tests verified:** `217 / 217` Flutter tests **PASS**, `14 / 14` Kotlin JVM tests **PASS**, `31` Deno tests **BLOCKED**.
- **Feature matrix rows (34 rows):** `15 PASS` · `9 FAIL` (code defects tracked in `EC-007`, `EC-009`, `EC-013`, `EC-014`, `EC-015`, `EC-016`, `EC-017`, `EC-024`, `EC-025`, `EC-026`, `EC-027`) · `4 BLOCKED` · `5 NOT TESTED` · `1 INFO`.
