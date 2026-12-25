# Phase 04 — Functional Test Results

> **Execution Date:** 2026-12-25  
> **Git Branch:** `release/production-readiness` (Recovery tag: `recovery/pre-phase04-qa`)  
> **Target Launch:** 27 January 2027  
> **Verdict:** **CONDITIONAL NO-GO for Play Store submission** — core unit/widget/Kotlin suites are green (`217/217` Dart, `14/14` Kotlin, `0` analyzer errors/warnings), anon RLS is live (`22/22` private tables `HTTP 401`, Edge Functions `401`, legacy `alarm-cron` `404`), and 4 bugs were fixed and verified; **however**, 7 matrix FAILs (including 1 P0 SOS placement/reachability issue) and 20 BLOCKED checks (real locked-device FCM/alarm/reboot tests, isolated staging cross-actor RLS, Caregiver Maps, Health Connect grant, release keystore, and public legal URLs) remain before Phase 05 / Play submission.

---

## 1. Environment & Execution Evidence

| Component | Version / State | Notes |
|---|---|---|
| Flutter / Dart | Flutter `3.38.9` / Dart `3.10.8` | Healthy; `C:` free space `31.13 GB` |
| Emulator | `sdk gphone64 x86 64` (`emulator-5554`, API 35) | Installed `com.eldercare.app` `v1.0.0+4001` (`targetSdk=36`, debuggable, `2026-12-23` build) — logged in as care receiver `Davinder Kaur` (read-only checks only; no data mutated) |
| Physical Device | `vivo V2334` (`10BE4D0E3M000AX`, API 36) | Installed `com.eldercare.app` `v1.0.0+1` (`targetSdk=36`, debuggable, `2026-12-23` build) — Health Connect installed; `STREAM_ALARM = 0/15` |
| Live Supabase | `vcjztyllikszcdmhthvy.supabase.co` | Experienced a transient PostgREST `503`/`504` outage during early emulator launch (12:46–12:52 IST), then recovered (`HTTP 401` in `0.8s`). **All 22 private tables returned `HTTP 401` (`42501`) to `anon`.** `care_link_invites`, `care_link_consents`, `user_consents`, and `app_config` are now live. |
| Deno CLI | Not installed locally | Edge Function Deno tests run in CI (not executed locally) |

> **Important Build Note:** Both devices currently carry the `2026-12-23` debug APK build, which predates the Phase 04 edits (`BUG-P04-01`–`BUG-P04-04`). Those 4 fixes were verified via static analysis + automated Dart regression tests (`217/217 PASS`), and should be rebuilt/reinstalled onto the emulator & physical phone for visual confirmation during Phase 05.

---

## 2. Results by Test Suite

### 1. Authentication (10 PASS · 0 FAIL · 2 BLOCKED)
- **Live emulator verified:** Existing session restored cleanly (`Davinder Kaur`). During an actual live Supabase `504` outage, cold launch took **46.5 seconds** before `runApp()` completed and displayed a misleading red `"Sign-In Error"` snackbar over the splash and Home/SOS dialog (`02_emu_wait.png`, `13_emu_sos_dialog.png`). Root causes fixed in `BUG-P04-01` and `BUG-P04-02` and covered by `test/phase04_qa_fixes_test.dart`.
- **Live backend verified:** All 22 private tables returned `HTTP 401` to `anon`; `send-fcm`, `cloudinary-sign`, `trigger-alarms`, `delete-account` returned `HTTP 401` without JWT/secret; legacy `alarm-cron` returned `HTTP 404`.
- **Blocked:** Live signup / email confirmation / reset email (`TC-AUTH-11`) and live `assign_user_role` RPC (`TC-AUTH-12`) require isolated disposable staging accounts.

### 2. Caregiver & Care Receiver (6 PASS · 0 FAIL · 2 BLOCKED)
- **Live emulator verified:** `My Caregivers` screen (`10_emu_my_caregivers.png`) displays `Kartik Kumar` (`CAREGIVER`), unlink button, and QR/invite action cleanly.
- **Automated `[MOCK/UNIT]` verified:** Invite RPC flow (`PostgrestException` handling included), 5-receiver switching with `_loadGeneration` guards, and multi-link safe unlinking (`clearReceiver(id)` instead of `clearAll()`) passed.
- **Blocked:** Authenticated cross-actor RLS matrix (`TC-LINK-06`) and two-device live invite -> consent -> unlink (`TC-LINK-08`) require isolated staging actor JWTs/accounts.

### 3. Tasks (7 PASS · 1 FAIL · 0 BLOCKED)
- **Live emulator verified:** `Add Task` dialog (`16_emu_add_task_dialog.png`) opens/cancels cleanly without mutating user data; cached tasks render offline (`2 30 app closed remote`, `24 app open`).
- **Automated `[MOCK/UNIT]` verified:** Create, edit, delete, undo, completion (one-time & repeating `completed_dates`), restart cache persistence, and duplicate-update guards pass.
- **FAIL:** `TC-TASK-08` (`BUG-P04-06`, inherited `TASK-02`) — concurrent edits across two devices lack server-side `updated_at` CAS preconditions (last-write-wins).

### 4. Medication (5 PASS · 2 FAIL · 2 BLOCKED)
- **Kotlin JVM verified (`14/14`):** `AlarmSchedulerTest` passes request-code uniqueness (IDs 1–1000, zero collisions), nested snooze normalization, DST spring-forward/fall-back, year-end rollover, early-fire daily advance, expired sync skip, and `v2` channel IDs.
- **FAIL:** `TC-MED-01` (`BUG-P04-07`, inherited `ALM-05`) — `dosage` & `instructions` are not wired end-to-end above Kotlin.
- **FAIL:** `TC-MED-05` (`BUG-P04-08`, inherited `ALM-02`) — `weekly` repeat unreachable in UI; `tomorrow` drops Day 2 alarm.
- **Blocked:** Live `trigger-alarms` missed-dose escalation (`TC-MED-06`) and 1h/3d offline resync across two real devices (`TC-MED-09`).

### 5. Notifications & Alarms (6 PASS · 1 FAIL · 4 BLOCKED)
- **Live emulator verified:** `alarm_channel_v2` & `missed_alarm_channel_v2` active with `imp=4` & `USAGE_ALARM`; legacy v1 channels properly deleted (`mDeleted=true`); `dumpsys alarm` shows `1` registered alarm; `SCHEDULE_EXACT_ALARM` appop is `allow`.
- **FAIL:** `TC-NOTIF-06` (`BUG-P04-09`) — Physical `V2334` has **`STREAM_ALARM = 0 / 15`** (completely silent alarm!) and both devices show `USE_FULL_SCREEN_INTENT` rejected history with no in-app pre-flight warning banner.
- **Blocked:** Real locked-phone background FCM (`TC-NOTIF-02`), killed-app delivery (`TC-NOTIF-03`), reboot recovery (`TC-NOTIF-10`), and live DND ring test (`TC-NOTIF-11`).

### 6. GPS & Safe Zones (10 PASS · 0 FAIL · 2 BLOCKED)
- **Live emulator verified:** `FINE`/`COARSE`/`BACKGROUND` granted (`allow`); Doze whitelist active (`user,com.eldercare.app,10210`); real GPS timeout fell back to cached fix with clear `"Using older GPS fix — move near window [Fix]"` banner (`04_emu_current.png`); queued native geofence event flush ran cleanly.
- **Physical `V2334` verified:** Clean denied state (`ignore`).
- **Blocked:** 30-minute background/killed field run (`TC-GPS-04`) and 8-hour battery drain test (`TC-GPS-12`).

### 7. Google Maps (4 PASS · 0 FAIL · 3 BLOCKED)
- **Automated `[MOCK/UNIT]` verified:** Marker/circle bounds, accuracy/radius clamp `[50m, 10000m]`, `_receiverWorker` disposal, and multi-receiver controller tagging pass.
- **Blocked:** Live caregiver Map rendering (`TC-MAP-01`), offline map behavior (`TC-MAP-06`), and Google Cloud API key restriction audit (`TC-MAP-07`).

### 8. Health Connect (4 PASS · 1 FAIL · 3 BLOCKED)
- **Live physical `V2334` (Android 16) verified:** `com.google.android.apps.healthdata` installed; `ACTION_SHOW_PERMISSIONS_RATIONALE` resolves to `MainActivity` and `VIEW_PERMISSION_USAGE` resolves to `ViewPermissionUsageActivity`.
- **Live emulator verified:** Optional `"Step tracking is off — Tap to allow in Health Connect [Enable]"` banner (`04_emu_current.png`).
- **FAIL:** `TC-HC-08` (`BUG-P04-10`, inherited `F-007`) — `health_vitals`, `fall_detected`, and `fitbit_connected` have zero write paths in `lib/`.
- **Blocked:** Interactive OS `READ_STEPS` grant (`TC-HC-02`), revoke flow (`TC-HC-04`), and live step retrieval/upsert (`TC-HC-06`).

### 9. General (9 PASS · 2 FAIL · 2 BLOCKED)
- **Live emulator verified:** All 9 receiver screens rendered (`04`–`12` PNGs), `SOS` dialog `barrierDismissible: false` (`13`–`14` PNGs), `Add Event` / `Add Task` dialogs (`15`–`16` PNGs), Back navigation, and `Loading Studio (Preview)` gated by `kDebugMode` (`profile_screen.dart:268`).
- **Live physical `V2334` verified:** `tel:112` resolves to `TwelveKeyDialer`; `mailto:` resolves to `ResolverActivity`.
- **Fixed in Phase 04:** Status bar dark icons on `Policies` & `Help & Support` (`BUG-P04-03`) and stale FAQ copy (`BUG-P04-04`).
- **FAIL:** `TC-GEN-02` (`BUG-P04-05`, inherited `A11Y-06`) — `SOSFab` only mounted on tab 0 (`Home`), missing on Chat/Schedule/Profile, and overlaps first task checkbox on Home.
- **FAIL:** `TC-GEN-05` (`BUG-P04-11`) — Notifications/Chat/Schedule show indefinite blank/spinner state with no offline/retry message during PostgREST `503`/timeout.
- **Blocked:** Public legal URLs return DNS `HTTP:000` (`TC-GEN-12`), and release keystore `android/key.properties` is missing (`TC-GEN-13`).

---

## 3. Screenshots Index (`production_audit/04_screenshots/`)

| File | Description |
|---|---|
| `00_emu_current_state.png` / `01_emu_after_splash.png` | Cold start stuck on native splash logo during 504 timeout |
| `02_emu_wait.png` | Splash loader with misleading red `"Sign-In Error"` snackbar |
| `03_emu_home_or_login.png` | Splash loader continuing after `AppUpdateService` timeout |
| `04_emu_current.png` | Receiver Home (`Davinder Kaur`): GPS fallback banner, HC banner, SOS overlapping first task checkbox |
| `05_emu_notifications.png` | Notifications screen blank below progress bar during 503 outage |
| `06_emu_chat.png` | Chat screen spinning indefinitely during 503 outage; no SOS button |
| `07_emu_schedule.png` | Schedule screen `0 / 0 completed` spinning indefinitely during 503 outage; no SOS button |
| `08_emu_profile.png` | Profile screen (note `Loading Studio (Preview)` visible in debug build — gated by `kDebugMode`); no SOS button |
| `09_emu_edit_profile.png` | Edit Profile screen (clean layout, dark status bar icons) |
| `10_emu_my_caregivers.png` | My Caregivers screen showing `Kartik Kumar — CAREGIVER` |
| `11_emu_privacy.png` | Policies screen showing invisible white status bar icons (fixed in `BUG-P04-03`) |
| `12_emu_help_support.png` | Help & Support showing invisible white status bar icons & stale FAQ copy (fixed in `BUG-P04-03`, `BUG-P04-04`) |
| `13_emu_sos_dialog.png` | SOS confirmation dialog with stuck `"Sign-In Error"` snackbar behind scrim |
| `14_emu_sos_after_outside_tap.png` | SOS dialog stays open after outside tap (`barrierDismissible: false` PASS) |
| `15_emu_add_event_dialog.png` | New Event dialog (opened & cancelled cleanly) |
| `16_emu_add_task_dialog.png` | New Task dialog (opened & cancelled cleanly) |
