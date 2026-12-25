# ElderCare — Phase 02 Fixes Applied

> **Branch:** `release/production-readiness`  
> **Scope Rule:** Minimal, scoped fixes for confirmed Dart/Flutter/GetX/reliability issues. Pre-existing uncommitted Android & Supabase changes were left untouched.

---

## 1. Files Modified in Phase 02

| File | Fix Summary | Issue ID(s) |
|---|---|---|
| `lib/core/models/task_model.dart` | Added `toCacheMap()` preserving `schedule_version`, `updated_at`, and `deleted_at` without changing DB insert/update payloads (`toMap()` / `toUpdateMap()`). | `REL-04` |
| `lib/core/repositories/task_repository.dart` | Switched 4 cache persistence calls from `toMap()` to `toCacheMap()`. | `REL-04` |
| `lib/core/repositories/user_repository.dart` | Added 15s `_timeout` constant and applied `.timeout(_timeout)` to `getUser()`, `updateUser()`, and `getLinkedPartnerProfiles()`. | `REL-05` |
| `lib/core/services/fcm_service.dart` | Added 15s `.timeout(_timeout)` to `send-fcm` Edge Function invocation so stalled networks never hang SOS/alarm pushes indefinitely. | `ARCH-02`, `REL-05` |
| `lib/core/services/notification_service.dart` | Added 8s `.timeout()` to server `fcm_token` clear query in `clearTokenOnLogout()` so offline logout never stalls. | `REL-05` |
| `lib/core/services/location_service.dart` | Added 15s `_dbTimeout` to `user_locations` and `geofences` Supabase queries/mutations. | `REL-05` |
| `lib/modules/auth/controllers/auth_controller.dart` | Captured `prevUid` *before* assigning `user.value = loadedUser` so cross-user cleanup triggers properly; called `user.refresh()` after assigning `careId`; added `.timeout()` to `insertUserIfNew()`, `deleteAccount()`, and `care_links` lookups. | `ARCH-01`, `REL-05` |
| `lib/modules/care_receiver/controllers/schedule_controller.dart` | Replaced `DateTime.parse()` with `DateTime.tryParse()` null checks in `buildTimelineForDay()` and `shouldAppearOnDay()`. | `REL-03` |
| `lib/modules/tasks/controllers/task_controller.dart` | Bumped `_loadGeneration++` in `resetState()`; guarded `undoDelete()` with `DateTime.tryParse()`; verified matching `task.id` before `tasks.removeAt()` in `deleteTaskWithUndo()` and `markTaskCompleted()`. | `ARCH-03`, `REL-03` |
| `lib/modules/events/controllers/events_controller.dart` | Bumped `_loadGeneration++` in `resetState()` to invalidate in-flight loads on logout. | `REL-07` |
| `lib/modules/care_receiver/controllers/activity_controller.dart` | Added 10s `.timeout()` to `hydrateFromServer()` and `_syncToSupabase()`; added `isClosed` guards; updated `_lastSyncedAt` only after `_syncToSupabase()` succeeds. | `REL-06` |
| `lib/modules/care_receiver/controllers/carereceiver_dashboard_controller.dart` | Replaced `currentUser!.id` force-unwrap in `loadDashboard()`; added `.timeout(_networkTimeout)` to `syncDeviceStatus()`, `refreshDeviceConnectionStatus()`, `_syncLocationToPostgres()`, `sendSOS()`, `checkTodayMood()`, and `_getCaregiverIds()`; checked `_notifyAllCaregivers()` return value and `caregiverIds.isNotEmpty` for truthful SOS user feedback. | `ARCH-02`, `REL-01`, `REL-05` |
| `lib/modules/caregiver/controllers/caregiver_dashboard_controller.dart` | Added `isClosed || receiverId.value != expectedRid` stale-response guards and 15s `.timeout()` to `fetchReceiverMood()`, `fetchDeviceStatus()`, `fetchReceiverProfile()`, `fetchLatestLocation()`, `fetchLatestVitals()`, `fetchLatestSteps()`, `fetchUnhandledSOS()`, and `acknowledgeSOS()`. | `REL-02`, `REL-05` |
| `lib/modules/caregiver/controllers/location_controller.dart` | Replaced unchecked `data['updated_at'] as String` with safe `?.toString()` and non-empty check. | `REL-09` |
| `lib/modules/caregiver/controllers/care_link_controller.dart` | Added 15s `.timeout()` to `generateAndAssignCareId()`, `fetchPendingConsents()`, and `respondToConsent()`. | `REL-05` |
| `lib/modules/profile/controllers/edit_profile_controller.dart` | Wrapped `ImagePicker().pickImage()` in `try/catch` with user-friendly snackbar; added `isClosed` checks before UI updates and `Get.back()`. | `REL-08` |
| `lib/modules/profile/controllers/linked_users_controller.dart` | Wrapped `showAddDialog()` body in `SingleChildScrollView` to prevent keyboard overflow on small screens; added `isClosed` checks in `fetchLinkedUsers()`. | `UI-03` |
| `lib/modules/care_receiver/widgets/reciever_status_chip.dart` | Extracted `_handleRefresh()` with `try/finally` and `mounted` check so sync spinner cannot stick on exception. | `UI-01` |
| `lib/modules/chat/views/direct_chat.dart` | Replaced `RxBool _isActivated` mutation during `build()` with plain `bool`; added `!isClosed` guard in `DirectChatResolverController.resolve()` catch path. | `UI-02` |
| `lib/modules/events/widgets/add_edit_event_dialog.dart` | Updated deprecated `DropdownButtonFormField.value` to `initialValue`. | `DEP-01` |
| `lib/modules/splash/controllers/splash_controller.dart` | Added `isClosed` checks after async gaps in `_initApp()`. | `REL-10` |

---

## 2. Tests Added

- `test/phase02_architecture_reliability_test.dart` (4 tests):
  1. `TaskModel.toCacheMap()` preserves `schedule_version`, `updated_at`, `deleted_at` while `toMap()` omits server-managed columns.
  2. `ScheduleController.shouldAppearOnDay()` and `buildTimelineForDay()` skip malformed/empty timestamps without throwing.
  3. `TaskController.resetState()` invalidates an in-flight `loadTasksForReceiver()` so stale tasks never repopulate.
  4. `EventsController.resetState()` cleanly clears state.

---

## 3. Commands Executed & Verified Results

1. **`flutter analyze`**
   - Result: `6 issues found. (ran in 59.1s)` — **0 errors, 0 warnings, 6 info** (down from 7 info).
2. **`flutter test --reporter compact`**
   - Result: `01:19 +210: All tests passed!` (**210 / 210 passed**, 0 failed).
3. **`flutter build apk --debug`**
   - Result: `Running Gradle task 'assembleDebug'... 42.6s` → `√ Built build\app\outputs\flutter-apk\app-debug.apk`.
