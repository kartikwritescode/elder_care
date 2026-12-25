# ElderCare — Phase 7: Controlled Implementation Log

> **Date:** 2026-12-25  
> **Branch:** `release/production-readiness` (base HEAD `e1e966a` + prior consolidated agent WIP preserved verbatim)  
> **Scope Rule:** Minimal, verified, non-UI-redesigning fixes only; zero destructive DB ops; zero secret/keystore changes.

---

## Group 1 — Security & Account Isolation (`EC-007`, `EC-012`)

### 1.1 `EC-007` — Fail-Closed FCM User Guards (`MyFirebaseMessagingService.kt` + `send-fcm/index.ts`)
- **Problem:** `matchesActiveUser()` returned `true` when `targetReceiverId.isNullOrBlank()`, and `sos`, `alarm_missed`, `alarm_snoozed`, `alarm_dismissed`, `task_completed`, `chat`, `mood_update`, `location_alert`, `event_update`, `task*`, `event*`, `app_opened`, and `general` bypassed active-user checks entirely.
- **Root Cause:** `send-fcm/index.ts` only bound `receiver_id` inside `data` for 5 receiver-command types, leaving alert/notification types untagged on the wire.
- **Files Changed:**
  - `supabase/functions/send-fcm/index.ts` — always sets additive `target_user_id: receiverId` on every outbound FCM message.
  - `android/app/src/main/kotlin/com/eldercare/app/MyFirebaseMessagingService.kt` — tightened `matchesActiveUser()` to fail closed on blank `targetReceiverId` (for `sync_schedules`, `schedule_alarm`, `cancel_alarm`, `alarm_trigger`, `sync_geofence`, `remove_geofence`); added `matchesOptionalTarget()` on all alert/notification types (`sos`, `alarm_missed`, `alarm_snoozed`, `alarm_dismissed`, `task_completed`, `chat`, `mood_update`, `location_alert`, `event_update`, `task*`, `event*`, `app_opened`, `general`), which **always** requires an active signed-in user (blocks logged-out leaks) and enforces target matching whenever `target_user_id` or `receiver_id` is present (preserving backwards compatibility with older live `send-fcm` payloads).
- **Remaining Risk:** Requires deploying updated `send-fcm` Edge Function live + physical 2-account switch verification.

### 1.2 `EC-012` — Clear Caregiver References on Account Deletion (`delete-account/index.ts`)
- **Problem:** When a **caregiver** deleted their account, `alarm_instances.caregiver_id`, `dose_logs.caregiver_id`, and `geofences.caregiver_id` were not cleared to `null`.
- **Files Changed:**
  - `supabase/functions/delete-account/index.ts` — added `.update({ caregiver_id: null }).eq("caregiver_id", userId)` for `geofences`, `alarm_instances`, and `dose_logs`.
- **Remaining Risk:** Deploy updated `delete-account` live + run Deno tests once Deno is installed.

---

## Group 2 — Alarm Reliability, Realtime SOS Reconnect & Config Hygiene (`EC-025`, `EC-023`, `EC-028`)

### 2.1 `EC-025` — Android 14+ Foreground Service Guard (`AlarmService.kt`)
- **Problem:** `AlarmService.startItem()` invoked `startForeground(notifId, notification)` without `try/catch`, risking a crash on Android 14–16 if FGS promotion is denied from background.
- **Files Changed:**
  - `android/app/src/main/kotlin/com/eldercare/app/AlarmService.kt` — wrapped `startForeground()` in `try/catch (Exception)` with fallback `NotificationManager.notify(notifId, notification)`.

### 2.2 `EC-023` — Generation-Guarded `sosChannel` Auto-Reconnect (`caregiver_dashboard_controller.dart`)
- **Problem:** `sosChannel` logged `channelError`/`timedOut` but never scheduled automatic reconnection after transient network drops.
- **Files Changed:**
  - `lib/modules/caregiver/controllers/caregiver_dashboard_controller.dart` — added `_sosReconnectTimer`, `_sosChannelSubscribed`, and `_scheduleSosReconnect(gen)` mirroring `moodChannel`; wired into `onAppResumed()`, `onAppBackgrounded()`, and `onClose()`.

### 2.3 `EC-028` — Route Runtime Config Through `AppConfig`
- **Problem:** `CloudinaryService` and both dashboard `_syncNativeAuthContext()` methods bypassed `AppConfig` by importing `constants.dart` directly, breaking `--dart-define-from-file=env/staging.json` overrides.
- **Files Changed:**
  - `lib/core/services/cloudinary_service.dart` — `constants.cloudName` → `AppConfig.cloudName`.
  - `lib/modules/caregiver/controllers/caregiver_dashboard_controller.dart` — `constants.supabaseUrl`/`supabaseKey` → `AppConfig.supabaseUrl`/`supabaseAnonKey`.
  - `lib/modules/care_receiver/controllers/carereceiver_dashboard_controller.dart` — `constants.supabaseUrl`/`supabaseKey` → `AppConfig.supabaseUrl`/`supabaseAnonKey`.

---

## Deferred Items Requiring User Approval / Manual Action

- `EC-001` (release signing keystore & `android/key.properties`), `EC-002` (live Supabase DB/migrations), `EC-003` (domain/HTTPS legal hosting & `env/prod.json`), `EC-004` (Play Console assets/videos/declarations/DPDP legal review), `EC-005` (secret rotations & `secrets.xml` legacy key), `EC-006` (`google-services.json` via `flutterfire configure`), `EC-029` (`translatable="false"` on gitignored `secrets.xml`).
- `EC-009` (`SOSFab` placement across Chat/Schedule/Profile — requires UX decision to avoid overlapping `addTask` FAB).
- `EC-013` (`HeartbeatWorker.schedulePeriodic()` — confirm battery/consent trigger policy before activating periodic WorkManager).
- `EC-014` (offline SOS DB insert retry queue with duplicate-prevention TTL).
- `EC-015` (`record_dose_event_with_status` switch — coordinate with live SQL migration deployment).
- `EC-016` (multi-caregiver fan-out on task/dose alerts — coordinate with `send-fcm` rate limits).
- `EC-017` (hide/disable read-only `health_vitals`/`fall_detected`/`fitbit_connected` UI — requires product decision).
- `EC-027` (offline/503 empty/retry states on Notifications/Chat/Schedule).
