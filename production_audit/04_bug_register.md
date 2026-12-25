# Phase 04 — Bug Register (ElderCare)

> **Date:** 2026-12-25  
> **Branch:** `release/production-readiness`  
> **Summary:** **4 bugs FIXED & retested PASS** · **7 open bugs** (1 P0, 5 P1, 1 P2) · **3 external release blockers** tracked separately.

---

## A. Fixed & Retested Bugs (Phase 04)

| Bug ID | Severity | Status | File(s) | Description & Fix | Verification |
|---|---|---|---|---|---|
| **BUG-P04-01** | **P1** | **FIXED** | `lib/core/services/notification_service.dart` | `NotificationService.init()` awaited `syncFcmToken()` inside `main()`, blocking `runApp()` for **46.5s** during backend 504 timeout; `_fcm.getToken()` and DB token update lacked timeouts. Changed to `unawaited(syncFcmToken())` and added 10s timeouts. | `flutter analyze` (0 errors/warnings) + `flutter test` (`217/217 PASS`). Emulator rebuild pending in Phase 05. |
| **BUG-P04-02** | **P1** | **FIXED** | `lib/modules/auth/controllers/auth_controller.dart` | `installEarlyAuthErrorGuard()` and `handleAuthStreamError()` displayed a red `"Sign-In Error — Network error..."` snackbar on transient background session-refresh `504`/network timeouts (even over splash and Home/SOS dialog). Added `isTransientAuthStreamError()` to suppress snackbar unless an explicit OAuth sign-in is in flight. | `test/phase04_qa_fixes_test.dart` (4 tests PASS, incl. widget snackbar check for both `504` and PKCE error). |
| **BUG-P04-03** | **P2** | **FIXED** | `lib/modules/profile/views/policies_screen.dart`, `lib/modules/profile/views/help_support_screen.dart` | Status bar icons rendered white on pale backgrounds (`11_emu_privacy.png`, `12_emu_help_support.png`). Added explicit `SystemUiOverlayStyle` with `statusBarIconBrightness: Brightness.dark` on both `AppBar`s. | `test/phase04_qa_fixes_test.dart` (2 widget tests PASS). |
| **BUG-P04-04** | **P2** | **FIXED** | `lib/modules/profile/controllers/help_support_controller.dart` | FAQs referenced removed/outdated labels (`Manage Connections`, `Care ID`, `Profile → Settings → Notifications`, `Resend verification`). Updated copy to match shipped `My Caregivers` / `Manage Care Receivers` + One-Time Invite Code flow. | `test/phase04_qa_fixes_test.dart` (1 unit test PASS). |

---

## B. Open Unresolved Bugs

| Bug ID | Severity | Origin | Status | File(s) / Evidence | Description & Recommended Fix |
|---|---|---|---|---|---|
| **BUG-P04-05** | **P0** | Inherited `A11Y-06` | **OPEN** | `lib/modules/dashboard/views/main_scaffold.dart:215-248`; `04_emu_current.png`, `06`–`08` PNGs | `SOSFab` is only mounted on tab `0` (`Home`); completely missing on `Chat`, `Schedule`, and `Profile`. On `Home`, it overlaps the first task card's completion button. Requires UX decision (persistent header SOS button or pinned non-overlapping placement across all receiver tabs). |
| **BUG-P04-06** | **P1** | Inherited `TASK-02` | **OPEN** | `lib/core/repositories/task_repository.dart`, `lib/modules/tasks/controllers/task_controller.dart` | Concurrent task/event edits across two devices use last-write-wins without server-side `updated_at` CAS precondition. Add optimistic concurrency check and refresh prompt on conflict. |
| **BUG-P04-07** | **P1** | Inherited `ALM-05` | **OPEN** | `lib/core/models/task_model.dart`, `lib/core/services/native_alarm_service.dart`, `supabase/functions/trigger-alarms/index.ts` | Medication `dosage` and `instructions` are supported in Kotlin `AlarmService`/`AlarmActivity` but not wired end-to-end from Dart UI/models through FCM. Wire fields end-to-end before marketing medication dosage guidance. |
| **BUG-P04-08** | **P1** | Inherited `ALM-02` | **OPEN** | `lib/modules/tasks/widgets/repeat_options_tile.dart`, `android/app/src/main/kotlin/com/eldercare/app/AlarmScheduler.kt` | `weekly` repeat option is unreachable in the UI; `tomorrow` shows Day 1 & Day 2 in schedule UI, but `AlarmScheduler` removes the alarm after Day 1 so Day 2 never rings. Align UI options with scheduler behavior. |
| **BUG-P04-09** | **P1** | Inherited `ALM-15` / `ALM-17` | **OPEN** | `V2334` ADB `dumpsys audio` (`STREAM_ALARM=0/15`), `appops get USE_FULL_SCREEN_INTENT` (rejected on both devices) | No in-app pre-flight warning when alarm volume is muted (`0`) or when `USE_FULL_SCREEN_INTENT` is denied/rejected on Android 14–16. Add a concise readiness banner on receiver Home & caregiver dashboard. |
| **BUG-P04-10** | **P1** | Inherited `F-007` | **OPEN** | `lib/modules/caregiver/controllers/caregiver_dashboard_controller.dart` | `health_vitals`, `fall_detected`, and `fitbit_connected` have zero write paths in `lib/`. Hide/disable placeholder UI or clearly label unavailable until hardware integration ships. |
| **BUG-P04-11** | **P2** | **NEW (Phase 04)** | **OPEN** | `05_emu_notifications.png`, `06_emu_chat.png`, `07_emu_schedule.png` | During real PostgREST `503`/timeout, `Notifications` renders blank below a linear progress bar and `Chat`/`Schedule` spin indefinitely (`0 / 0 completed`) instead of showing a friendly offline/retry message after timeout. Add bounded error/empty fallback states. |

---

## C. External Release Blockers (Non-Code)

1. **`EXT-01` (`REL-02` / `F-009`):** `android/key.properties` / upload keystore not configured (local Gradle release builds log fallback to debug signing).
2. **`EXT-02` (`REL-07`):** Public legal URLs (`https://eldercare.app/legal/privacy.html` & `data-deletion.html`) returned DNS `HTTP:000` — must be hosted over HTTPS before Play Store submission.
3. **`EXT-03` (Staging & Real-Device Matrix):** Dedicated staging Supabase project + isolated test accounts (`cgA`, `rxA`, `cgB`, `outC`) required to run authenticated cross-actor RLS (`run_live_security_suite.mjs`), live two-device SOS/alarm/FCM/reboot/DND tests, Caregiver Google Maps checks, and interactive Health Connect `READ_STEPS` grant/revoke tests.

---

## D. Items Checked & Confirmed NOT Bugs (False-Positive Guards)

- **`Loading Studio (Preview)` on Profile (`08_emu_profile.png`):** Verified gated by `if (kDebugMode)` (`lib/modules/profile/views/profile_screen.dart:268`) — excluded from release builds.
- **`mBypassDnd=false` on emulator `alarm_channel_v2`:** Verified `MyFirebaseMessagingService.kt` calls `setBypassDnd(true)` — Android silently ignores it unless the user grants OS DND policy access (on `V2334`, `mBypassDnd=true` is active).
- **SOS dialog outside-tap dismissal (prior `A11Y-06`):** Verified fixed — `barrierDismissible: false` confirmed live on emulator (`13_emu_sos_dialog.png` -> `14_emu_sos_after_outside_tap.png`).
- **Health Connect intents on Android 16 (prior `F-006`):** Verified resolved live on `V2334` (`ACTION_SHOW_PERMISSIONS_RATIONALE` and `VIEW_PERMISSION_USAGE`).
- **`tel:` / `mailto:` queries on Android 16 (prior `F-008`):** Verified resolved live on `V2334` (`TwelveKeyDialer`, `ResolverActivity`).
- **Legacy `alarm-cron` & anon RLS (prior `F-027` / `F-029` / `F-032`):** Verified `alarm-cron` returns `HTTP 404`, all 4 active Edge Functions return `HTTP 401` unauthenticated, and all 22 private REST tables return `HTTP 401` (`42501`) to `anon`.
