# 01. Current Architecture

## 1. Application Stack Overview (`VERIFIED`)

| Layer | Technology | Entry / Key Files |
|---|---|---|
| Mobile UI & State | Flutter + GetX | `lib/main.dart`, `lib/core/bindings/bindings.dart` |
| Backend / Auth / DB | Supabase (`supabase_flutter`) | `lib/main.dart:28-32`, `supabase/migrations/*.sql` |
| Push Messaging | Firebase Cloud Messaging (`firebase_messaging`) + HTTP v1 Edge Functions | `lib/core/services/notification_service.dart`, `lib/core/services/fcm_service.dart`, `supabase/functions/send-fcm/index.ts`, `supabase/functions/trigger-alarms/index.ts` |
| Native Android Background | Kotlin (`MyFirebaseMessagingService`, `AlarmService`, `AlarmScheduler`, `GeofenceManager`, `HeartbeatWorker`, `GeofencePrefs`) | `android/app/src/main/kotlin/com/eldercare/app/*.kt` |
| Local Persistence | `SharedPreferences` (cache) + Android Keystore `EncryptedSharedPreferences` (auth tokens/geofence) | `lib/core/services/cache_service.dart`, `android/app/src/main/kotlin/com/eldercare/app/GeofencePrefs.kt` |
| Realtime | Supabase Realtime private broadcast (`tracking:<receiverId>`) & `postgres_changes` | `lib/core/services/location_realtime_manager.dart`, `lib/modules/caregiver/controllers/caregiver_dashboard_controller.dart`, `lib/modules/chat/controllers/chat_controller.dart` |
| Media | Cloudinary signed uploads | `supabase/functions/cloudinary-sign/index.ts`, `lib/core/services/cloudinary_service.dart` |

---

## 2. State Management & Lifecycle (`VERIFIED`)

`InitialBinding` (`lib/core/bindings/bindings.dart:14-33`) registers permanent singletons at startup:
- `CacheService.instance`
- `UserRepository`, `TaskRepository`, `EventRepository`
- `AuthController`, `NavController`, `CareLinkController`, `TaskController`, `EventsController`
- Lazy (`fenix: true`): `ScheduleController`

Role-specific and screen-scoped controllers are registered dynamically and torn down on logout inside `AuthController.performLogoutCleanup()` (`lib/modules/auth/controllers/auth_controller.dart:532-662`):
- `CaregiverDashboardController`
- `ReceiverDashboardController`
- `LocationController` (tagged by `receiverId`)
- `ChatController` (tagged by `chatId`, tracked via `ChatController.activeChatIds`)
- `DirectChatResolverController`, `ReceiverLocationController`, `ActivityController`, `ProfileController`, `EditProfileController`, `LinkedUsersController`, `HelpSupportController`, `SplashController`

`AppLifecycleHandler` (`lib/core/app_lifecycle_handler.dart:16-94`) attaches after Firebase, Supabase, and NotificationService initialization (`lib/main.dart:41-43`). On `resumed`, it calls:
- `NotificationService.onAppResumed()` (re-attaches FCM listeners and retries token sync if `_sessionSyncedUserId != uid || _sessionSyncedToken == null`)
- `ChatController.handleAppResumed()`
- `LocationRealtimeManager.instance.ensureConnected()`
- `CaregiverDashboardController.onAppResumed()` / `ReceiverDashboardController.onAppResumed()` / `ActivityController`

---

## 3. Component Communication Map (`VERIFIED`)

```mermaid
flowchart TB
    subgraph Client["Flutter + GetX Client"]
        Main["main.dart"] --> Init["InitialBinding"]
        Init --> Auth["AuthController"]
        Init --> Cache["CacheService (SharedPreferences)"]
        Init --> UserRepo["UserRepository"]
        Auth --> Splash["SplashController"]
        Auth --> CG["CaregiverDashboardController"]
        Auth --> CR["ReceiverDashboardController"]
        Auth --> Notif["NotificationService"]
        CG --> LRM["LocationRealtimeManager"]
        CR --> AlarmSync["AlarmSyncService"]
        CR --> FCMClient["FcmService"]
    end

    subgraph Android["Native Android (Kotlin)"]
        GPrefs["GeofencePrefs\n(EncryptedSharedPreferences)"]
        MFMS["MyFirebaseMessagingService"]
        HB["HeartbeatWorker (30m WorkManager)"]
        AlarmSvc["AlarmService / AlarmScheduler"]
        GeoMgr["GeofenceManager"]
        MFMS --> GPrefs
        MFMS --> AlarmSvc
        MFMS --> GeoMgr
        HB --> GPrefs
    end

    subgraph Supabase["Supabase Backend"]
        SBAuth["Supabase Auth (GoTrue)"]
        PG["PostgreSQL + RLS"]
        RT["Realtime (private broadcast + postgres_changes)"]
        SendFCM["Edge Fn: send-fcm"]
        TrigAlarm["Edge Fn: trigger-alarms"]
        DelAcc["Edge Fn: delete-account"]
    end

    subgraph External["External Services"]
        FCM["Firebase Cloud Messaging (HTTP v1)"]
    end

    Auth <--> SBAuth
    UserRepo <--> PG
    CG <--> PG
    CR <--> PG
    CG <--> RT
    CR <--> RT
    Notif -->|"PATCH users.fcm_token"| PG
    MFMS -->|"onNewToken PATCH users.fcm_token"| PG
    HB -->|"POST device_status, user_locations"| PG
    FCMClient --> SendFCM
    SendFCM -->|"verifyUser + care_links + users.fcm_token"| PG
    SendFCM --> FCM
    TrigAlarm -->|"claim_due_alarms / claim_missed_alarms"| PG
    TrigAlarm --> FCM
    FCM --> MFMS
    FCM --> Notif
    Auth --> DelAcc
    DelAcc --> SBAuth
    DelAcc --> PG
```

---

## 4. Device Identification Logic (`VERIFIED`)

A repository-wide search across `lib/`, `android/app/src/main/kotlin/`, and `supabase/functions/` confirms:

- **No `device_id`**, **no `installation_id`**, **no `app_instance_id`**, **no `device_name`**, **no `device_model`**, and **no `session_id`** is generated, persisted, or sent to Supabase anywhere in the application.
- The **only** per-installation identifier that exists is the ephemeral **FCM registration token**, which is stored on `public.users.fcm_token` (1 column per user) and in local `CacheService` under `cache:user:<uid>:fcm_token` (plus `fcm_pending_token` in native `GeofencePrefs`).
- On Android, `GeofencePrefs` (`android/app/src/main/kotlin/com/eldercare/app/GeofencePrefs.kt:64-78`) stores only **one** active `SupabaseAuthContext` (`sb_user_id`, `sb_access_token`, `sb_refresh_token`, `sb_token_expires_at`, `gf_caregiver_id`) per physical app installation. This correctly scopes background Kotlin operations to whichever user is currently signed in on *that* phone, but provides no server-side identity distinguishing Phone A from Phone B for the same user account.

---

## 5. Realtime Subscriptions (`VERIFIED`)

| Stream | Mechanism | Topic / Table | Auth Boundary |
|---|---|---|---|
| Live receiver GPS | Supabase Realtime private broadcast | `tracking:<receiverId>` (`location_realtime_manager.dart:159-162`) | `realtime.messages` RLS using `is_linked_caregiver()` (`20261221010000:947-969`, hardened UUID regex in `20261225000000:541-555`) |
| Mood updates | `postgres_changes` | `public.mood_tracking` (`20261223000000_enable_mood_realtime.sql`) | `mood_tracking_select_own_or_linked` |
| Vitals / Steps / SOS / Device Status | `postgres_changes` | `health_vitals`, `steps_data`, `sos_alerts`, `device_status` | Table RLS policies (`is_linked_caregiver()`) |
| Chat messages | `postgres_changes` | `public.messages` | `is_chat_member(chat_id)` |
