# ElderCare — Phase 02 Code Quality Audit Report

> **Audit Date:** 2026-12-25  
> **Branch:** `release/production-readiness` (base commit `e1e966a`, pre-existing WIP preserved)  
> **Recovery Point:** Tag `recovery/pre-phase2-20261225`, WIP ref `refs/recovery/pre-phase2-wip` (`b0d4930cc81f9e01fc78c8dab3c35d4d5096bbba`)  
> **Previous Audit Check:** `production_audit/01_*` did not exist. Inspected `qa/FINDINGS.md`, `qa/RELEASE_GATE.md`, and `SECURITY_REMEDIATION_PHASE1.md`, and validated findings against current source code.  
> **Toolchain:** Flutter `3.38.9` (stable), Dart `3.10.8`, DevTools `2.51.1`  
> **Free Disk Space (`C:`):** `31.18 GB` (resolved earlier `0.00 GB` disk blocker)  
> **Target Release Date:** 27 January 2027 (Google Play Store)

---

## 1. Executive Summary

ElderCare uses GetX exclusively for state management, Supabase (Auth, PostgREST, Realtime, Edge Functions), Google Maps, Firebase (Core, Messaging, Crashlytics), native Android Kotlin services (Alarms, Geofencing, WorkManager), and Health Connect. No Provider, Riverpod, or Bloc dependencies exist.

Earlier Phase 1 / `bug_fixes` commits already resolved several severe items listed in the older `qa/RELEASE_GATE.md` snapshot (for example, `file_picker` was removed, multi-caregiver SOS fan-out replaced `.maybeSingle()`, `MainScaffold` disposes `_receiverWorker`, and `NotificationService` guards duplicate `onMessageOpenedApp` listeners).

This Phase 02 audit identified **22 confirmed code quality, architecture, reliability, UI stability, network, and dependency issues** in the current source tree:
- **Critical:** 0 new client-only Critical regressions (note: live Supabase/DB security items from `qa/RELEASE_GATE.md` remain tracked as external blockers in `02_remaining_issues.md`).
- **High:** 4 issues (3 fixed in Phase 02, 1 external/architectural tracked).
- **Medium:** 12 issues (11 fixed in Phase 02, 1 deferred as non-minimal refactor).
- **Low:** 4 issues (2 fixed in Phase 02, 2 deferred/style).
- **Informational:** 2 items (dependency hygiene & God-controller modularity).

---

## 2. Before / After Verification Matrix

| Check | Before Phase 02 | After Phase 02 | Status |
|---|---|---|---|
| `flutter analyze` | 0 errors, 0 warnings, **7 info** (`19.4s`) | 0 errors, 0 warnings, **6 info** (`59.1s`) | PASS (improved) |
| `flutter test` | **206 / 206** passed (`23s`) | **210 / 210** passed (`1m 19s`, incl. 4 new regression tests) | PASS |
| `flutter build apk --debug` | Not run in Phase 02 baseline | `Built build\app\outputs\flutter-apk\app-debug.apk` (`42.6s`) | PASS |
| `git` safety | On `bug_fixes` with 19 modified + 3 untracked | On `release/production-readiness`; recovery tag + WIP ref created; pre-existing Android/Supabase WIP untouched | PASS |

---

## 3. Validation of Prior QA Reports Against Current Source

| Prior Finding (`qa/RELEASE_GATE.md` / `qa/FINDINGS.md`) | Current Source Reality (2026-12-25) |
|---|---|
| `SOS-03`: `.maybeSingle()` breaks multi-caregiver SOS | **Fixed prior to Phase 02** (`carereceiver_dashboard_controller.dart` uses `_getCaregiverIds()` without `.maybeSingle()`, verified by `test/sos_audit_test.dart`). |
| `SOS-01` / `SOS-05`: 0 caregivers or failed FCM still shows `"SOS Sent"` | **Still present before Phase 02** — `_notifyAllCaregivers()` return bool was discarded. **Fixed in Phase 02.** |
| `F-015`: Undisposed `ever()` worker in `MainScaffold` | **Fixed prior to Phase 02** (`_receiverWorker?.dispose()` in `main_scaffold.dart:46-49`). |
| `F-025`: Vulnerable `file_picker 10.3.7` | **Removed prior to Phase 02** (`pubspec.yaml` uses `image_picker: ^1.2.1`). `androidx.security:security-crypto:1.1.0` remains deprecated. |
| `F-009`: Release signing falls back to debug keystore locally | **Still present** in `android/app/build.gradle.kts:75-90` (fails closed only when `CI=true` or `-PrequireReleaseSigning=true`). |
| `F-016`: Unused/duplicate dependencies & discontinued `google_maps_flutter_ios` | **Confirmed** via import scan and `flutter pub outdated --no-dev-dependencies` (14 unused direct deps). |
| `F-001`–`F-005`, `F-017`–`F-024`, `F-027`–`F-034` (live DB/RLS/Edge Functions) | Out of scope for Dart Phase 02 edits; pre-existing uncommitted Android/Supabase changes preserved intact. See `02_remaining_issues.md`. |

---

## 4. Audit Summary by Task Area

### Task 1: GetX Architecture
- **State management:** GetX `4.7.2` only. No Provider/Riverpod/Bloc.
- **Bindings:** `InitialBinding` registers permanent repositories (`UserRepository`, `TaskRepository`, `EventRepository`), `CacheService.instance`, permanent controllers (`AuthController`, `NavController`, `CareLinkController`, `TaskController`, `EventsController`), and lazy `ScheduleController` (`fenix: true`).
- **Disposals & workers:** All 11 `ever()` workers in `lib/` have matching `.dispose()` calls. `DirectChatScreen` mutated an `RxBool` inside `build()` and risked build-phase warnings (**fixed**). `CaregiverDashboard` duplicates `MainScaffold`'s `receiverId` task-loading worker (**documented**, kept for standalone widget test compatibility).
- **Cross-user cleanup:** `AuthController.fetchRoleAndNavigate()` had a dead cross-user guard because `user.value` was overwritten before reading `prevUid` (**fixed**). `TaskController` and `EventsController` `resetState()` did not bump `_loadGeneration` (**fixed**).

### Task 2: Flutter Reliability
- **Null safety:** Removed force-unwrap crash risk `supabase.auth.currentUser!.id` in `ReceiverDashboardController.loadDashboard()` (**fixed**). Replaced unchecked `as String` cast in `LocationController.fetchLocation()` (**fixed**).
- **Date parsing crashes:** Replaced `DateTime.parse()` with `DateTime.tryParse()` in `ScheduleController` and `TaskController.undoDelete()` (**fixed**).
- **Async/disposal guards:** Added `isClosed` and receiver-ID mismatch guards across `CaregiverDashboardController`, `ActivityController`, `EditProfileController`, `LinkedUsersController`, `DirectChatResolverController`, and `SplashController` (**fixed**).
- **Error handling:** Wrapped `ImagePicker().pickImage()` in `try/catch` in `EditProfileController` (**fixed**). Wrapped `refreshQuickData()` in `try/finally` with `mounted` check in `ReceiverStatusChips` (**fixed**).
- **Cache serialization:** Added `TaskModel.toCacheMap()` so local caching preserves `schedule_version`, `updated_at`, and `deleted_at` without sending server-managed columns on DB writes (**fixed**).
- **Analyzer hygiene:** Fixed deprecated `DropdownButtonFormField.value` → `initialValue` in `AddEditEventDialog` (**fixed**). Remaining 6 infos are naming/key/private-state style items.

### Task 3: UI Stability
- **Keyboard overflow:** `LinkedUsersController.showAddDialog()` lacked `SingleChildScrollView` around the dialog container (**fixed**).
- **Spinner lockup:** `ReceiverStatusChips` refresh handler could leave `isSyncing = true` on exception (**fixed**).
- **Existing protections verified:** `SOSFab.showConfirmDialog()` uses `SingleChildScrollView`, `LayoutBuilder` vertical stacking at `>= 1.5x` text scale or narrow width `< 260dp`, and `barrierDismissible: false`. `ChatScreen` and `EditProfileScreen` set `resizeToAvoidBottomInset: true`.
- **Remaining UI/a11y notes:** Small action buttons (`_bannerActionButton`, `CaregiverNotificationsDisabledBanner` `Enable`, `StatusSection` Sync chip) use `32–34dp` visual height (below `48dp` recommended touch target). See `02_remaining_issues.md`.

### Task 4: Network & Data Handling
- **Missing timeouts added:** `FcmService._invoke` (15s), `NotificationService.clearTokenOnLogout` (8s), `UserRepository.updateUser` & `getLinkedPartnerProfiles` (15s), `LocationService` DB calls (15s), `AuthController` `insertUserIfNew`, `deleteAccount`, `care_links` checks (15–20s), `CareLinkController` RPCs/update (15s), `ReceiverDashboardController` `sendSOS`, `syncDeviceStatus`, `refreshDeviceConnectionStatus`, `checkTodayMood`, `_syncLocationToPostgres`, `_getCaregiverIds` (10s), `ActivityController` (10s), `CaregiverDashboardController` fetches & `acknowledgeSOS` (15s).
- **Retry / sync correctness:** `ActivityController.markActive()` now advances `_lastSyncedAt` only after `_syncToSupabase()` succeeds (**fixed**). `TaskController.deleteTaskWithUndo()` and `markTaskCompleted()` now verify `tasks[index].id == task.id` before `removeAt` (**fixed**).
- **Offline queues verified:** Durable dose outbox (`AlarmSyncService`), failed chat message retry queue (`ChatController`), and queued native geofence events (`NativeGeofenceService`). SOS offline retry queue remains a High remaining gap (`SOS-11`/`SOS-11b`).

### Task 5: Dependencies & Android Compatibility
- **Android toolchain (`android/app/build.gradle.kts`, `settings.gradle.kts`):** `compileSdk = 36`, `targetSdk = 36`, `minSdk = 26`, `ndkVersion = "27.0.12077973"`, AGP `8.9.1`, Kotlin `2.1.0`, Java 11 with core library desugaring `2.1.5`, Firebase BOM `34.8.0`, Play Services Location `21.3.0`, WorkManager `2.10.1`.
- **Unused direct dependencies (14):** `cupertino_icons`, `fl_chart`, `supabase` (redundant with `supabase_flutter`), `flutter_launcher_icons` (should be in `dev_dependencies`), `font_awesome_flutter`, `flutter_datetime_picker_plus`, `flutter_datetime_picker_bdaya`, `glassmorphism`, `flutter_floating_bottom_bar`, `foundation`, `syncfusion_flutter_gauges`, `image_cropper`, `timezone`, `country_code_picker`.
- **Deprecated/discontinued:**
  - `google_maps_flutter_ios` (transitive, iOS-only): discontinued, replaced by `google_maps_flutter_ios_sdk9`.
  - `androidx.security:security-crypto:1.1.0`: deprecated by Google.
- **Outdated summary (`flutter pub outdated --no-dev-dependencies`):** 104 upgradable locked dependencies, 32 constrained below resolvable versions. Per Phase 02 rules, **no packages were blindly upgraded**.

---

## 5. Verdict & Next Steps

Phase 02 Dart/Flutter reliability and GetX lifecycle fixes are complete and verified (`0` analyzer errors/warnings, `210/210` tests passing, debug APK built). **Wait for user approval before beginning Phase 03.**
