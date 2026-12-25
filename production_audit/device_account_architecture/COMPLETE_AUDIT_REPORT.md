# ElderCare — Complete Device, Account, Authentication & Caregiver-Receiver Architecture Audit

**Audit Date:** 2026-12-25  
**Scope:** Strictly read-only inspection across Flutter/GetX, Native Android (Kotlin), Supabase SQL Migrations, and Supabase Edge Functions.  
**Status:** Combined single-file edition of reports `00` through `09`.

## Table of Contents

1. [00. Executive Summary](#00-executive-summary--device-account-auth--caregiver-receiver-architecture-audit)
2. [01. Current Architecture](#01-current-architecture)
3. [02. Database Relationships & Schema Audit](#02-database-relationships--schema-audit)
4. [03. Authentication & Multi-Device Behavior](#03-authentication--multi-device-behavior)
5. [04. Caregiver & Care-Receiver Relationship Model](#04-caregiver--care-receiver-relationship-model)
6. [05. FCM & Device Registration Investigation](#05-fcm--device-registration-investigation)
7. [06. Security & Edge-Case Failure Analysis](#06-security--edge-case-failure-analysis)
8. [07. Architecture Options Comparison](#07-architecture-options-comparison)
9. [08. Recommended Target Architecture](#08-recommended-target-architecture-recommended--not-yet-implemented)
10. [09. Implementation Roadmap](#09-implementation-roadmap-recommended--awaiting-approval)

---

---

# 00. Executive Summary — Device, Account, Auth & Caregiver-Receiver Architecture Audit

**Audit Date:** 2026-12-25  
**Scope:** Strictly read-only architectural, database, authentication, FCM, and security audit of the ElderCare Flutter + Supabase + Android codebase.  
**Working Tree Note:** Before creating this report directory (`production_audit/device_account_architecture/`), `git status` showed pre-existing uncommitted modifications and untracked audit artifacts (including `supabase/migrations/20261225000000_phase3_security_fixes.sql`, `production_audit/*`, `docs/*`, `qa/*`, and edits across `lib/`, `android/`, `supabase/functions/`, and `test/`). These were preserved untouched; this audit wrote only new files inside `production_audit/device_account_architecture/`.

---

## Core Verdict

ElderCare is **account-centric and single-device-per-account by storage side effect, NOT by design or authentication enforcement**:

1. **Authentication allows unlimited concurrent devices per account** (`VERIFIED`). There is no device table, no installation ID, no single-session enforcement, and no concurrent-session limit in Flutter code, SQL migrations, or `supabase/config.toml`.
2. **Backend data storage overwrites single-row-per-user device state** (`VERIFIED`):
   - `public.users.fcm_token` stores **only one FCM token per user**. Logging into a second device overwrites the first device's token. Logging out on one device sets `fcm_token = null` for the entire account, silently breaking push notifications (including SOS, missed doses, and remote alarms) on all other devices still logged into that account.
   - `public.device_alarm_health` uses `user_id UUID PRIMARY KEY` (`supabase/migrations/20261221040000_alarm_sync_and_dose_logs.sql:108-118`). A second device overwrites the first device's alarm readiness state.
   - `public.device_status` is upserted with `on_conflict=user_id` (`android/app/src/main/kotlin/com/eldercare/app/HeartbeatWorker.kt:88`). A second device overwrites battery/charging status.
3. **Caregiver ↔ Care-Receiver relationships are structurally many-to-many** (`VERIFIED` in migrations and core flows), **with partial single-partner assumptions remaining** in a few paths:
   - `public.care_links` enforces `UNIQUE (caregiver_id, receiver_id)` and `CHECK (caregiver_id <> receiver_id)` (`20261221000000_phase1_security_hardening.sql:65-86`).
   - One caregiver **can** link to multiple care receivers, with a dashboard switcher UI (`caregiver_dashboard.dart:250-280`, `caregiver_dashboard_controller.dart:449-520`).
   - One care receiver **can** link to multiple caregivers. Fan-out notifications exist in `ReceiverDashboardController._getCaregiverIds()` / `_notifyAllCaregivers()` (`carereceiver_dashboard_controller.dart:2160-2195`) and `EventsController._getCaregiverIds()` (`events_controller.dart:446`).
   - **Gap:** `ReceiverService.getLinkedCaregiverId()` (`lib/core/services/reciever_service.dart:29-46`), `record_dose_event` (`20261225000000_phase3_security_fixes.sql:216-220`), `materialize_upcoming_doses` (`20261221040000_alarm_sync_and_dose_logs.sql:366-369`), and `DirectChatResolverController` (`direct_chat.dart:166-183`) still pick only `.limit(1)` / first partner.
4. **Roles are strictly single-role and immutable after one-time assignment** (`VERIFIED` in migrations):
   - A user cannot hold both `caregiver` and `receiver` roles simultaneously.
   - `assign_user_role(p_role)` allows `NULL → caregiver|receiver` once; `trg_prevent_user_role_insert` and `trg_prevent_user_role_mutation` block client-side mutation (`20261221000000_phase1_security_hardening.sql:313-392`, `20261221010000_phase2_prod_security_hardening.sql:218-241`).
5. **Security posture in repo migrations is strong, but live DB drift exists** (`VERIFIED` from repo comments):
   - `20261225000000_phase3_security_fixes.sql:23-24` documents that a live DB probe returned HTTP 404 for `public.is_linked_caregiver(uuid)`, meaning the **latest Phase 2/Phase 3 migrations are not yet confirmed applied on the live Supabase project** (`NOT VERIFIED` directly against live Postgres in this read-only audit).

---

## High-Level Summary Matrix

| Question | Current Status | Verification |
|---|---|---|
| One device enforced per caregiver account? | **No** (auth allows many; `users.fcm_token` overwrites) | `VERIFIED` |
| One device enforced per care-receiver account? | **No** (auth allows many; `fcm_token`, `device_status`, `device_alarm_health` overwrite) | `VERIFIED` |
| Same account active on multiple devices? | **Yes** at auth layer; **broken/degraded** at FCM, logout, and device-health layers | `VERIFIED` |
| One caregiver → multiple care receivers? | **Yes** (`care_links` + dashboard switcher) | `VERIFIED` |
| Multiple caregivers → one care receiver? | **Yes** in schema and SOS/event fan-out; **partial** in dose-outcome / missed-alarm / direct-chat | `VERIFIED` |
| FCM supports multiple devices per account? | **No** (single `users.fcm_token` column) | `VERIFIED` |
| Live DB matches latest repo migrations? | **Unknown / Drift suspected** (no direct live SQL access; Phase 3 comment notes 404 on `is_linked_caregiver`) | `NOT VERIFIED` |
| Recommended Architecture | **Approach C: Limited Multi-Device (`user_devices` table + configurable device caps)** | `RECOMMENDED` |

---

## Document Index

- [01_CURRENT_ARCHITECTURE.md](./01_CURRENT_ARCHITECTURE.md) — Flutter, GetX, Supabase, Android native, FCM, and Realtime architecture map with Mermaid diagrams.
- [02_DATABASE_RELATIONSHIPS.md](./02_DATABASE_RELATIONSHIPS.md) — Table schemas, keys, constraints, cardinality, and RLS coverage.
- [03_AUTH_AND_MULTI_DEVICE_BEHAVIOR.md](./03_AUTH_AND_MULTI_DEVICE_BEHAVIOR.md) — Full auth lifecycle, session persistence, token refresh, logout, and multi-device analysis.
- [04_CAREGIVER_RECEIVER_MODEL.md](./04_CAREGIVER_RECEIVER_MODEL.md) — Role model, linking/invite/consent, unlinking, and capability matrix.
- [05_FCM_DEVICE_REGISTRATION.md](./05_FCM_DEVICE_REGISTRATION.md) — Token generation, storage, refresh, stale cleanup, logout clearing, and multi-device hazards.
- [06_SECURITY_AND_FAILURE_ANALYSIS.md](./06_SECURITY_AND_FAILURE_ANALYSIS.md) — RLS isolation, client-only rules, live drift warnings, and 18 edge-case scenarios.
- [07_ARCHITECTURE_OPTIONS.md](./07_ARCHITECTURE_OPTIONS.md) — Comparison of Approach A (Unlimited), Approach B (Single Device), and Approach C (Limited Multi-Device).
- [08_RECOMMENDED_SOLUTION.md](./08_RECOMMENDED_SOLUTION.md) — Recommended target architecture, proposed schema, RLS, FCM fan-out, and Flutter changes.
- [09_IMPLEMENTATION_ROADMAP.md](./09_IMPLEMENTATION_ROADMAP.md) — Phased rollout plan with dependencies, risk levels, and pre-Play-Store priorities.

---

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

---

# 02. Database Relationships & Schema Audit

> **Important Evidence Caveat:** This audit inspected all **9 SQL migration files** in `supabase/migrations/` and all Dart/TypeScript queries referencing them. **Direct live PostgreSQL inspection was NOT performed** in this read-only audit. Baseline `CREATE TABLE` DDL for legacy core tables (`users`, `care_links`, `care_connections`, `tasks`, `events`, `alarm_instances`, `user_locations`, `locations`, `geofences`, `sos_alerts`, `device_status`, `mood_tracking`, `steps_data`, `health_vitals`, `appointments`, `chats`, `chat_members`, `messages`, `task_completions`) is **not present** in `supabase/migrations/` — only `ALTER TABLE`, constraints, indexes, triggers, RPCs, and RLS policies are version-controlled. Unverified legacy PKs/FKs/defaults are explicitly marked `NOT VERIFIED`.

---

## 1. Entity-Relationship Model (From Migrations & Code)

```mermaid
erDiagram
    AUTH_USERS ||--|| PUBLIC_USERS : "id (1:1 assumed)"
    PUBLIC_USERS ||--o{ CARE_LINKS : "caregiver_id"
    PUBLIC_USERS ||--o{ CARE_LINKS : "receiver_id"
    PUBLIC_USERS ||--o{ CARE_LINK_INVITES : "receiver_id"
    CARE_LINK_INVITES ||--o{ CARE_LINK_CONSENTS : "invite_id"
    PUBLIC_USERS ||--o{ CARE_LINK_CONSENTS : "receiver_id / caregiver_id"
    PUBLIC_USERS ||--o{ CARE_LINK_REDEEM_ATTEMPTS : "caller_id"
    PUBLIC_USERS ||--o| DEVICE_ALARM_HEALTH : "PK: user_id (1:1)"
    PUBLIC_USERS ||--o| DEVICE_STATUS : "user_id (upserted 1:1)"
    PUBLIC_USERS ||--o{ USER_CONSENTS : "user_id"
    PUBLIC_USERS ||--o{ TASKS : "receiver_id"
    TASKS ||--o{ DOSE_LOGS : "task_id"
    PUBLIC_USERS ||--o{ DOSE_LOGS : "receiver_id / caregiver_id"
    PUBLIC_USERS ||--o{ ALARM_INSTANCES : "receiver_id / caregiver_id"
    PUBLIC_USERS ||--o{ EVENTS : "receiver_id"
    PUBLIC_USERS ||--o{ GEOFENCES : "receiver_id"
    PUBLIC_USERS ||--o{ USER_LOCATIONS : "user_id"
    PUBLIC_USERS ||--o{ SOS_ALERTS : "user_id"
    PUBLIC_USERS ||--o{ CHAT_MEMBERS : "user_id"
    CHATS ||--o{ CHAT_MEMBERS : "chat_id"
    CHATS ||--o{ MESSAGES : "chat_id"
```

---

## 2. Table-by-Table Audit

### `public.users`
- **Primary Key:** `id UUID` (`NOT VERIFIED` from CREATE DDL; referenced by FKs in `20261221000000:89-99`).
- **Relevant Columns (`VERIFIED` from migrations/queries):** `id`, `email`, `full_name`, `role` (`'caregiver'` | `'receiver'` | `NULL`), `phone`, `care_id`, `profile_image`, `fcm_token`, `created_at`, `updated_at`.
- **Unique Constraints:** `users_care_id_unique UNIQUE (care_id)` (`20261221000000:111-118`).
- **Multi-record per user:** No (1 profile row per `auth.users.id`).
- **Enforcement:** DB trigger `trg_prevent_user_role_insert` (`20261221010000:237-241`), `trg_prevent_user_role_mutation` (`20261221000000:344-349`), `trg_prevent_user_care_id_change` (`20261221010000:261-265`).
- **RLS:** `users_select_own`, `users_insert_own` (`auth.uid() = id AND role IS NULL`), `users_update_own` (`20261221010000:299-309`). Partner profiles exposed safely only via `get_linked_partner_profiles()` RPC (excludes `email`, `care_id`, `fcm_token`).
- **Device Impact:** **Single `fcm_token` column** forces 1 active FCM token per user account.

### `public.care_links`
- **Primary Key:** `NOT VERIFIED` from CREATE DDL.
- **Foreign Keys:** `caregiver_id → public.users(id) ON DELETE CASCADE`, `receiver_id → public.users(id) ON DELETE CASCADE` (`NOT VALID` initially in `20261221000000:82-104`).
- **Constraints:** `care_links_caregiver_receiver_unique UNIQUE (caregiver_id, receiver_id)`, `care_links_no_self_link CHECK (caregiver_id <> receiver_id)` (`NOT VALID` initially).
- **Cardinality:** **Many-to-Many (M:N)** enforced at PostgreSQL level. Multiple caregivers per receiver AND multiple receivers per caregiver are allowed.
- **RLS:** `care_links_select_parties`, `care_links_delete_parties` (`auth.uid() = caregiver_id OR auth.uid() = receiver_id`). **No direct client INSERT policy** — links created exclusively by `respond_care_link_consent()` RPC (`20261221010000:312-326`).
- **Delete Cleanup Trigger:** Phase 3 (`20261225000000:444-487`) adds `trg_cleanup_on_care_link_delete` to null `alarm_instances.caregiver_id`, null `dose_logs.caregiver_id`, expire pending consents, and remove direct `chat_members`.

### `public.care_connections` (Legacy Table)
- **Foreign Keys / Unique:** `caregiver_id`/`receiver_id → public.users(id) ON DELETE CASCADE`, `UNIQUE (caregiver_id, receiver_id)`, `CHECK (caregiver_id <> receiver_id)` (`20261221000000:147-189`).
- **RLS:** Phase 2 drops the dangerous `care_connections_authenticated_policy` (`auth.uid() IS NOT NULL`) and restricts to `SELECT` and `DELETE` by owner parties (`20261221010000:329-344`).
- **Note:** Appears unused by current Dart code (replaced by `care_links`).

### `public.care_link_invites`
- **Primary Key:** `id UUID DEFAULT gen_random_uuid()` (`20261221000000:401-413`).
- **Foreign Keys:** `receiver_id → public.users(id) ON DELETE CASCADE`, `redeemed_by → public.users(id) ON DELETE SET NULL`.
- **Unique Constraints:** `code_hash TEXT NOT NULL UNIQUE` (SHA-256 hash only; plaintext returned once).
- **Cardinality:** One receiver → many invites (capped at 5 active pending invites in RPC). `max_uses` checked `BETWEEN 1 AND 5`.
- **RLS:** `care_link_invites_receiver_select` (`auth.uid() = receiver_id`). Writes via SECURITY DEFINER RPCs only.

### `public.care_link_consents`
- **Primary Key:** `id UUID DEFAULT gen_random_uuid()` (`20261221000000:426-438`).
- **Foreign Keys:** `invite_id → care_link_invites(id) ON DELETE CASCADE`, `receiver_id → users(id) ON DELETE CASCADE`, `caregiver_id → users(id) ON DELETE CASCADE`.
- **Unique Constraints:** Partial unique index `idx_care_link_consents_pending_pair (caregiver_id, receiver_id) WHERE status = 'pending'`.
- **RLS:** `care_link_consents_select_parties` (`auth.uid() = receiver_id OR auth.uid() = caregiver_id`).

### `public.care_link_redeem_attempts`
- **Primary Key:** `id BIGINT GENERATED ALWAYS AS IDENTITY` (`20261221000000:453-458`).
- **Foreign Key:** `caller_id → public.users(id) ON DELETE CASCADE`.
- **RLS:** Enabled with **no client policies** (SECURITY DEFINER RPCs / `service_role` only).

### `public.device_alarm_health`
- **Primary Key:** `user_id UUID PRIMARY KEY REFERENCES public.users(id) ON DELETE CASCADE` (`20261221040000:108-118`).
- **Cardinality:** **Strict 1:1 per user enforced by PostgreSQL PK.**
- **Device Impact:** Cannot store alarm readiness separately for a receiver's phone and tablet.
- **RLS:** `device_alarm_health_select` (own or `is_linked_caregiver(user_id)` in Phase 3; previously `is_linked()` in Phase 2/alarm migration), `INSERT`/`UPDATE` own only.

### `public.device_status`
- **Primary Key / Unique:** `NOT VERIFIED` from CREATE DDL; `HeartbeatWorker.kt:88` upserts with `?on_conflict=user_id`, proving application expects `user_id` uniqueness (`INFERRED` 1:1).
- **RLS:** `device_status_select_own_or_linked` (`auth.uid() = user_id OR public.is_linked_caregiver(user_id)`), `INSERT`/`UPDATE` own only (`20261221010000:497-510`).
- **Device Impact:** Multiple receiver devices overwrite each other's battery/charging status.

### `public.dose_logs`
- **Primary Key:** `id UUID DEFAULT gen_random_uuid()` (`20261221040000:53-73`).
- **Foreign Keys:** `task_id → tasks(id) ON DELETE CASCADE`, `receiver_id → users(id) ON DELETE CASCADE`, `caregiver_id → users(id) ON DELETE SET NULL`.
- **Unique Constraints:** `UNIQUE (task_id, scheduled_for)`, partial unique index `idx_dose_logs_client_event_id` (`WHERE client_event_id IS NOT NULL`).
- **Cardinality:** Many dose logs per task/receiver. Stores a single `caregiver_id` snapshot (first caregiver ordered by `caregiver_id ASC` in Phase 3 `20261225000000:216-220`).
- **RLS:** Updated in Phase 3 to directional `is_linked_caregiver(receiver_id)` + immutability triggers for `receiver_id` and `task_id`.

### `public.alarm_instances`
- **Primary Key:** `id` (type `NOT VERIFIED`; cast to `TEXT` in RPCs).
- **Foreign Keys:** `receiver_id → users(id) ON DELETE CASCADE`, `caregiver_id → users(id) ON DELETE SET NULL` (`NOT VALID` initially in `20261221000000:120-143`).
- **Multi-caregiver Limitation:** `claim_missed_alarms` (`20261225000000:103-147`) returns only **one** `caregiver_id` and **one** `caregiver_fcm_token` per missed alarm instance.
- **RLS:** Requires `receiver_id = auth.uid() OR public.is_linked_caregiver(receiver_id)` (`20261221010000:643-658`).

### `public.user_locations` & `public.locations`
- **Primary Key / Unique:** `NOT VERIFIED` from CREATE DDL; `HeartbeatWorker.kt:114` upserts `user_locations?on_conflict=user_id` (`INFERRED` 1:1 latest coordinate per user).
- **Monotonic Guard:** `trg_prevent_stale_user_location_overwrite` (`20261221020000:13-43`) prevents older timestamps from overwriting newer coordinates — useful if a receiver has multiple devices, though there is no `device_id` to show *which* device reported the location.
- **RLS:** Own read/write, linked caregiver `SELECT` only via `is_linked_caregiver(user_id)`.

### `public.tasks`, `public.events`, `public.geofences`, `public.sos_alerts`, `public.mood_tracking`, `public.steps_data`, `public.health_vitals`, `public.appointments`
- **RLS (`VERIFIED` in `20261221010000`):** All enforce `receiver_id`/`user_id = auth.uid() OR is_linked_caregiver(...)` and attach `prevent_owner_column_change` triggers to prevent ownership reassignment on `UPDATE`.
- **Note:** `tasks`, `events`, `geofences`, and `appointments` allow linked caregivers to insert/update/delete. `sos_alerts`, `mood_tracking`, `steps_data`, `health_vitals`, `device_status`, `user_locations`, `locations` restrict `INSERT`/`UPDATE` to the receiver owner (except `sos_alerts` update allows linked caregiver to mark handled).

### `public.chats`, `public.chat_members`, `public.messages`
- **Cardinality:** M:N via `chat_members (chat_id, user_id)`.
- **Creation:** Exclusively via `get_direct_chat(user_a, user_b)` RPC which verifies `care_links` existence and uses an advisory lock (`20261221010000:86-143`).
- **RLS:** Strict `is_chat_member(chat_id)`. Phase 3 restricts client `UPDATE` on `messages` to `is_seen` only (`20261225000000:489-515`).

### `public.user_consents`, `public.app_config`, `public.cron_heartbeats`
- **Added in `20261221030000`:** `user_consents` is append-only owner select/insert; `app_config` is public read; `cron_heartbeats` is `service_role` only.

---

## 3. Missing Database Entities (`VERIFIED`)

The following tables **do not exist** anywhere in `supabase/migrations/` or application queries:
- `public.user_devices` (or equivalent multi-device registration table)
- `public.device_sessions` / session revocation audit table
- `public.fcm_tokens` (multi-token table)
- `public.roles` / `public.permissions` / RBAC join table (role is a single text column on `public.users`)

---

# 03. Authentication & Multi-Device Behavior

## 1. Verdict (`VERIFIED`)

ElderCare matches **Scenario C**:
> **Has no explicit device restriction and relies solely on default Supabase Auth behavior.**

Multiple phones and tablets can simultaneously authenticate into the same caregiver account or the same care-receiver account. Supabase Auth issues independent sessions/refresh tokens per client installation. **However, several downstream subsystems implicitly assume one device per account**, causing silent failures when multiple devices are logged in simultaneously.

---

## 2. Conceptual Distinction

| Concept | How ElderCare Models It Today | Multi-Instance Support |
|---|---|---|
| **User Account** | Row in `auth.users` + `public.users` (`id UUID`) | 1 per user |
| **Auth Session** | Supabase GoTrue JWT + refresh token per client (`supabase_flutter` default storage + Android `GeofencePrefs`) | Multiple concurrent sessions allowed |
| **Physical Device / App Installation** | **NOT modeled.** No `device_id` or `installation_id` exists. | Broken (overwrites `users.fcm_token`, `device_status`, `device_alarm_health`) |
| **FCM Registration Token** | Single column `public.users.fcm_token` | Only 1 active token per account (last writer wins) |
| **Caregiving Relationship** | Row in `public.care_links (caregiver_id, receiver_id)` | M:N supported |

---

## 3. Complete Authentication Lifecycle Trace (`VERIFIED`)

### A. Initialization & Early Error Guard
- `lib/main.dart:28-32` calls `Supabase.initialize(url: AppConfig.supabaseUrl, anonKey: AppConfig.supabaseAnonKey)` with default session persistence (`supabase_flutter` uses `SharedPreferences` / local storage by default).
- `AuthController.installEarlyAuthErrorGuard()` (`lib/modules/auth/controllers/auth_controller.dart:167-180`) buffers non-transient cold-start OAuth deep-link errors before `AuthController` mounts.

### B. Sign-Up
- `AuthController.signUp()` (`auth_controller.dart:293-366`) calls `supabase.auth.signUp(email, password, data: {'full_name': fullName})`.
- If email confirmation is required (`response.session == null`), it defers DB profile creation until first confirmed sign-in.
- Otherwise, it upserts `public.users` (`role` omitted / `NULL`), assigns a legacy 6-digit `care_id` (`generateAndAssignCareId`), and routes to `RoleSelectionView`.
- Local config note: `supabase/config.toml:169` has `enable_refresh_token_rotation = true`, `refresh_token_reuse_interval = 10`, `jwt_expiry = 3600`, `minimum_password_length = 6`. **Live production Supabase Auth dashboard settings are `NOT VERIFIED`.**

### C. Login (Email/Password & OAuth)
- Email/password: `AuthController.logIn()` (`auth_controller.dart:370-409`) calls `signInWithPassword()`.
- OAuth: `signInWithGoogle()` (`auth_controller.dart:413-444`) and `signInWithFacebook()` (`auth_controller.dart:448-477`) call `signInWithOAuth()` with redirect `io.supabase.flutter://login-callback/`.
- `onAuthStateChange` handles `AuthChangeEvent.signedIn` (`auth_controller.dart:256-274`), calls `insertUserIfNew(session.user)`, and routes via `fetchRoleAndNavigate(session.user.id)`.
- **No device limit check or prior-session revocation occurs on login.**

### D. Session Restoration & Token Refresh
- `SplashController._initApp()` (`lib/modules/splash/controllers/splash_controller.dart:21-109`):
  1. Checks `supabase.auth.currentSession`.
  2. Calls `supabase.auth.refreshSession().timeout(10s)`.
  3. On non-5xx `AuthException`, calls `performLogoutCleanup()`, signs out, and redirects to `LoginScreen`.
  4. On network/offline error, allows launch only if `cache:user:<uid>:profile` exists.
- Native Android background auth context is mirrored into Keystore-backed `EncryptedSharedPreferences` by `_syncNativeAuthContext()` (`caregiver_dashboard_controller.dart:126-143`, `carereceiver_dashboard_controller.dart:322-348`).
- `HeartbeatWorker.kt:55-61` proactively refreshes expired access tokens before hitting Supabase REST endpoints.
- **Note:** Because `enable_refresh_token_rotation = true` (local config), each device holds its own independent refresh-token family; refreshing on Device A does **not** invalidate Device B.

### E. Logout (Critical Multi-Device Side Effect)
- `AuthController.logOut()` (`auth_controller.dart:664-689`) calls:
  1. `performLogoutCleanup(userId: currentUid)` — flushes pending dose events, clears native alarms/geofences, closes Realtime channels, calls `NotificationService.clearTokenOnLogout(currentUid)`.
  2. `supabase.auth.signOut()` — note that in `supabase_flutter`, the default `SignOutScope` is `global` in Supabase Auth v2 unless `SignOutScope.local` is explicitly passed! **Important:** Verify `supabase_flutter` installed version default scope; explicit `scope: SignOutScope.local` is NOT specified at `auth_controller.dart:672` (`await supabase.auth.signOut().timeout(const Duration(seconds: 10));`), `auth_controller.dart:713`, or `auth_controller.dart:827`.
  3. Regardless of `signOut()` scope, `NotificationService.clearTokenOnLogout()` (`lib/core/services/notification_service.dart:283-312`) unconditionally executes:
     ```dart
     await _supabase.from('users').update({'fcm_token': null, ...}).eq('id', effectiveUid)
     ```
     **This wipes the FCM token for the entire user account**, breaking push notifications on any other device still signed in!

### F. Password Reset
- `AuthController.resetPassword()` (`auth_controller.dart:738-776`) calls `resetPasswordForEmail(..., redirectTo: "io.supabase.flutter://reset-callback/")`.
- `AuthController.setNewPassword()` (`auth_controller.dart:780-839`) calls `updateUser(UserAttributes(password: ...))`, cleans up locally, and signs out.

### G. Account Switching
- Switching accounts on the same phone requires logout then login. `performLogoutCleanup()` wipes user-namespaced `CacheService` keys (`cache:user:<uid>:*`), linked receiver caches, `AppImageCacheManager`, native alarms, native geofences, and `GeofencePrefs`.
- `fetchRoleAndNavigate()` (`auth_controller.dart:918-921`) also guards against `prevUid != userId` by clearing native geofences and Realtime channels.
- **No explicit UI switcher exists for multiple logged-in accounts simultaneously.**

### H. Session Revocation
- **No in-app "Active Devices" or "Log out other devices" feature exists.**
- Revoking a lost/stolen device requires password reset or admin `auth.admin` intervention (`NOT VERIFIED` whether Supabase global logout is configured as intended).

---

# 04. Caregiver & Care-Receiver Relationship Model

## 1. Relationship Architecture (`VERIFIED`)

ElderCare uses a **single-role user model** combined with a **many-to-many `care_links` junction table**:

- Every user in `public.users` has exactly one role: `caregiver`, `receiver`, or `NULL` (before onboarding).
- Role is assigned once via `assign_user_role(p_role)` (`20261221000000:351-392`). Changing roles later is blocked at the database level by `trg_prevent_user_role_mutation`.
- Linking uses a two-step **invite + receiver consent** protocol:
  1. Care receiver calls `create_care_link_invite(p_ttl_minutes, p_max_uses)` → receives a 12-character CSPRNG code (stored hashed as SHA-256 in `care_link_invites`, `max_uses` 1–5, default TTL 30 min, max 5 active invites).
  2. Caregiver calls `request_care_link_with_invite(p_code)` → rate-limited (10 failed attempts / 15 min) → creates a `pending` row in `care_link_consents` (expires in 24h).
  3. Care receiver calls `respond_care_link_consent(p_consent_id, p_approve)` → if approved, inserts `(caregiver_id, receiver_id)` into `public.care_links`.
- Direct client `INSERT` into `public.care_links` is blocked by RLS (`20261221010000:312-326`).
- Self-linking is blocked by `care_links_no_self_link CHECK (caregiver_id <> receiver_id)` and RPC checks.

---

## 2. Actual Supported Behavior Matrix

| Relationship / Scenario | DB Schema (`care_links` / `users`) | Backend RPCs & Edge Functions | Flutter App UI & Controllers | Overall Verdict |
|---|---|---|---|---|
| **1 caregiver → 1 care receiver** | Supported | Supported | Supported | **Fully Supported** (`VERIFIED`) |
| **1 caregiver → N care receivers** | Supported (`UNIQUE (caregiver_id, receiver_id)`) | Supported (`is_linked_caregiver()`, `get_linked_partner_profiles()`) | Supported (`linkedReceivers` list + `ChoiceChip` switcher in `caregiver_dashboard.dart:250-280`, `switchReceiver()`) | **Fully Supported** (`VERIFIED`) |
| **N caregivers → 1 care receiver** | Supported (`UNIQUE (caregiver_id, receiver_id)`) | **Partial**: `send-fcm` allows all linked caregivers; `record_dose_event` stores only 1 `caregiver_id`; `claim_missed_alarms` notifies only 1 `caregiver_id`; `materialize_upcoming_doses` picks `LIMIT 1` | **Partial**: SOS/events fan out via `_getCaregiverIds()`; `AlarmSyncService.flushPendingDoseEvents` uses `ReceiverService.getLinkedCaregiverId()` (`.limit(1)`); `DirectChatResolverController` uses `.limit(1)` | **Partially Supported** (`VERIFIED`) |
| **1 user holding both roles** | Blocked (`role` is single text column + trigger) | Blocked (`assign_user_role` rejects if `role IS NOT NULL`) | Blocked (`RoleSelectionView` only shown when role is empty) | **Not Supported** (`VERIFIED`) |
| **Multiple devices → 1 caregiver account** | Auth allows; `users.fcm_token` stores 1 token | `send-fcm` sends to 1 `fcm_token` | Logout clears `fcm_token` for whole account | **Broken / Degraded** (`VERIFIED`) |
| **Multiple devices → 1 care-receiver account** | Auth allows; `fcm_token`, `device_status`, `device_alarm_health` are 1:1 | `trigger-alarms` & `send-fcm` hit 1 token | Local alarms schedule on every synced device; logout clears `fcm_token` for whole account | **Broken / Degraded** (`VERIFIED`) |
| **Multiple caregivers accessing same receiver's data** | Allowed via RLS (`is_linked_caregiver(receiver_id)`) | Allowed | Allowed; last-write-wins on tasks/events/geofences | **Supported (no conflict resolution)** (`VERIFIED`) |

---

## 3. Lifecycle Events (`VERIFIED`)

### Unlinking a Caregiver (`LinkedUsersController.removeLink`, `linked_users_controller.dart:492-555`)
1. Deletes the row from `public.care_links` matching `(caregiver_id, receiver_id)`.
2. In PostgreSQL (once `20261225000000_phase3_security_fixes.sql` is applied), `trg_cleanup_on_care_link_delete` (`lines 444-487`):
   - Nulls `alarm_instances.caregiver_id`
   - Nulls `dose_logs.caregiver_id`
   - Marks pending `care_link_consents` for that pair as `'expired'`
   - Removes both parties from their direct `chat_members` row
3. In Flutter:
   - Caregiver side deletes `LocationController(tag: user.id)`, calls `LocationRealtimeManager.instance.clearReceiver(user.id)`, clears direct-chat caches, and calls `loadReceiver()`.
   - Receiver side removes native geofence **only when `linkedUsers.isEmpty`**.
4. **Backend Revocation Guarantee:** Because Phase 2/3 RLS policies use `is_linked_caregiver()` (joining `care_links`) and `send-fcm` checks `care_links` on every call, unlinking immediately revokes database, Realtime, and FCM access — **assuming Phase 2/3 migrations are applied on the live DB**.

### Account Deletion (`supabase/functions/delete-account/index.ts:154-230`)
1. Verifies caller JWT.
2. Deletes user's rows in `care_links`, `care_connections`, `care_link_consents`, `care_link_invites`, `care_link_redeem_attempts`, `user_consents`, `messages` (where `sender_id = userId`), `chat_members`, `task_completions`, `user_locations`, `locations`, `device_status`, `steps_data`, `mood_tracking`, `health_vitals`, `sos_alerts`, `geofences` (deletes receiver-owned, nulls `caregiver_id`), `alarm_instances` (deletes receiver-owned, nulls `caregiver_id`), `dose_logs` (deletes receiver-owned, nulls `caregiver_id`), `device_alarm_health`, `events`, `tasks`, `appointments`.
3. Prunes orphaned `chats` with zero remaining members.
4. Deletes `public.users` row, Cloudinary avatar assets, and `auth.users` account.
5. **Minor Edge Case:** If a caregiver deletes their account while a receiver still has other caregivers, the receiver's `alarm_instances.caregiver_id` and `dose_logs.caregiver_id` are set to `NULL` rather than reassigned to another remaining linked caregiver.

### Role Changes
- Not supported in UI or backend. Users must delete their account or contact an admin/service-role operator to change roles.

---

# 05. FCM & Device Registration Investigation

## 1. Architecture Summary (`VERIFIED`)

ElderCare uses **Firebase Cloud Messaging (HTTP v1)** dispatched through two Supabase Edge Functions:
- `supabase/functions/send-fcm/index.ts` (client-triggered notifications & remote device commands)
- `supabase/functions/trigger-alarms/index.ts` (cron-triggered due alarms & missed-alarm escalations)

Both functions resolve the recipient's token from a **single scalar column**:
```sql
SELECT fcm_token FROM public.users WHERE id = targetId;
```

**Verdict:** The current FCM implementation **cannot safely support multiple devices per account**.

---

## 2. Token Lifecycle Trace (`VERIFIED`)

| Stage | Location | Actual Behavior |
|---|---|---|
| **Generation** | `NotificationService.syncFcmToken()` (`lib/core/services/notification_service.dart:513-532`) | Calls `_fcm.getToken()` and delegates to `_saveTokenToDatabase(token)`. |
| **Storage (Server)** | `NotificationService._saveTokenToDatabase()` (`notification_service.dart:580-583`) | Executes `supabase.from('users').update({'fcm_token': token, 'updated_at': ...}).eq('id', userId)`. **Overwrites any previous device's token.** |
| **Storage (Native Refresh)** | `MyFirebaseMessagingService.onNewToken()` (`MyFirebaseMessagingService.kt:452-493`) | Saves pending token in `GeofencePrefs`, then PATCHes `/rest/v1/users?id=eq.<userId>` with `{"fcm_token": token}`. **Overwrites any other device's token.** |
| **Storage (Local Cache)** | `CacheService` (`cache:user:<uid>:fcm_token`) + `GeofencePrefs` (`fcm_pending_token`) | Scoped locally per app installation and user ID. |
| **Deduplication** | `NotificationService.shouldPersistTokenForSession()` (`notification_service.dart:543-559`) | Writes once per app session or when token changes / `force: true`. |
| **Stale Token Cleanup** | `send-fcm/index.ts:491-499` | On `404:UNREGISTERED` or `400:INVALID_ARGUMENT`, sets `users.fcm_token = null` **only if `fcm_token = staleToken`** (safe conditional clear). |
| **Stale Token in Cron** | `trigger-alarms/index.ts:214-226` | Skips retry on `404:UNREGISTERED` / `400:INVALID_ARGUMENT`, but **does not clear `users.fcm_token`**. |
| **Logout Clearing** | `NotificationService.clearTokenOnLogout()` (`notification_service.dart:283-312`) | Calls `users.update({'fcm_token': null}).eq('id', effectiveUid)` **unconditionally**, then calls `_fcm.deleteToken()`. |

---

## 3. Specific Multi-Device Failure Modes (`VERIFIED`)

1. **Silent Last-Writer-Wins Overwrite:**
   - Caregiver logs into Phone A → `users.fcm_token = TokenA`.
   - Caregiver logs into Phone B → `users.fcm_token = TokenB`.
   - **SOS alerts, missed-dose alerts, and chats stop arriving on Phone A permanently** until Phone A opens/resumes and overwrites `TokenB` (ping-pong loop).
2. **Cross-Device Logout Poisoning:**
   - Caregiver logs out of Tablet B.
   - `clearTokenOnLogout()` sets `users.fcm_token = null` for the entire account (no `.eq('fcm_token', localToken)` guard!).
   - Phone A (still logged in) stops receiving all pushes silently until restarted/resumed.
3. **Care-Receiver Remote Commands Hit Only One Phone:**
   - `schedule_alarm`, `cancel_alarm`, `sync_schedules`, `sync_geofence`, and `remove_geofence` are delivered only to whichever device wrote `users.fcm_token` last.
4. **Cross-Account Protection on Shared Device (Already Good):**
   - `MyFirebaseMessagingService.matchesActiveUser()` (`lines 259-273`) fails closed when `receiver_id` or active signed-in `GeofencePrefs.getAuthUserId()` is missing or mismatched.
   - `matchesOptionalTarget()` (`lines 281-291`) requires an active signed-in user and rejects mismatched `target_user_id`.
   - `send-fcm` binds `outboundData.target_user_id = receiverId` (`send-fcm/index.ts:327-330`) and enforces role-direction allowlists (`CAREGIVER_ONLY_TYPES` vs `RECEIVER_ONLY_TYPES`, `lines 51-70`).
   - Therefore, a caregiver's notification **cannot** accidentally reach an unrelated care receiver as long as `clearTokenOnLogout()` succeeds and the backend `send-fcm` is deployed.
5. **Notification Duplication Risk:**
   - Today, push notifications cannot be duplicated *across devices* because only one token exists.
   - **However**, local medication alarms scheduled by `AlarmSyncService.syncAllAlarmsToDevice()` **will ring simultaneously on every receiver device** that has logged in and synced schedules from Supabase.

---

# 06. Security & Edge-Case Failure Analysis

## 1. Security & Data Isolation Audit (`VERIFIED` in repo, Live DB `NOT VERIFIED`)

### Strong Existing Controls (in Phase 1–3 Migrations & Edge Functions)
- **Strict Table RLS:** Phase 2 (`20261221010000`) enables RLS across all 19 core tables, removes `OR true` from `users_select_policy` and `chat_members_insert`, removes `auth.uid() IS NOT NULL` from `care_connections`, and requires `is_linked_caregiver(receiver_id)` (directional).
- **Ownership Immutability:** `prevent_owner_column_change()` triggers block reassigning `user_id` / `receiver_id` / `chat_id` / `sender_id` on `UPDATE`.
- **Invite + Consent Linking:** CSPRNG 12-char codes stored hashed (SHA-256), rate-limited, explicit receiver approval required; direct `care_links` INSERT blocked.
- **Role Protection:** Single immutable role enforced by `trg_prevent_user_role_insert` and `trg_prevent_user_role_mutation`.
- **FCM Authorization:** `send-fcm` verifies JWT, checks `care_links`, enforces `CAREGIVER_ONLY_TYPES` / `RECEIVER_ONLY_TYPES`, rate-limits requests (`30/min`, `6/min` SOS), and binds `target_user_id`.
- **Realtime Authorization:** Private `tracking:<uid>` broadcast topic gated by `realtime.messages` RLS and strict UUID regex (Phase 3).
- **Local Keystore Encryption:** Native auth tokens live in Android Keystore `EncryptedSharedPreferences` (`GeofencePrefs.kt`).

### Identified Security & Isolation Gaps

| Severity | Finding | Evidence |
|---|---|---|
| **P0 (Pre-Launch)** | **Possible Live DB Migration Drift:** `20261225000000_phase3_security_fixes.sql:23-24` records a live probe returning 404 for `public.is_linked_caregiver(uuid)`. If Phase 2/3 are not applied live, older permissive policies (`OR true`, `auth.uid() IS NOT NULL`, `is_linked()` bidirectional) or `record_dose_event` IDOR could still exist on production. | `20261225000000:23-24` (`NOT VERIFIED` directly on live DB) |
| **P1** | **Unconditional Account-Wide FCM Wipe on Logout:** Logging out on one device clears `users.fcm_token = null` even if another device still holds a valid session with a different token — creating a denial-of-service on **SOS and missed-dose alerts**. | `notification_service.dart:290-294` |
| **P1** | **No Per-Device Session Visibility or Revocation:** Users cannot see which phones are logged into their account or revoke a lost/stolen device without changing their password (and `signOut()` scope is not explicitly set). | `auth_controller.dart:672` |
| **P2** | **Client-Side Multi-Device/Single-Primary Gaps:** `ReceiverService.getLinkedCaregiverId()`, `record_dose_event`, `claim_missed_alarms`, and `DirectChatResolverController` pick only `.limit(1)` caregiver, so secondary caregivers can miss dose-outcome / missed-alarm alerts. | `reciever_service.dart:29-46`, `20261225000000:103-147` |
| **P2** | **Auth Password Policy Mismatch:** `supabase/config.toml:176` sets `minimum_password_length = 6` while Flutter `AuthController.validatePassword()` enforces 8 (`auth_controller.dart:100`). Backend enforces weaker rule than client. | `supabase/config.toml:176` |
| **P2** | **Default Avatar / Legacy `care_id` Column:** `users.care_id` still exists (6-digit CSPRNG with UNIQUE constraint) for legacy compatibility; should remain unused for authorization. | `care_link_controller.dart:68-86` |
| **P3** | **No Concurrency Conflict Detection:** Multiple caregivers editing the same task/event/geofence simultaneously follow silent last-write-wins (only `tasks.schedule_version` increments, without optimistic locking checks on update). | `task_repository.dart`, `20261221040000:27-35` |

---

## 2. Edge-Case & Failure Scenario Analysis (18 Scenarios)

| # | Scenario | Current Behavior (`VERIFIED`/`INFERRED`) | Handled? | Security / Safety Risk | Required Improvement |
|---|---|---|---|---|---|
| 1 | Caregiver logs into two Android phones | Both stay logged in; Phone B overwrites `users.fcm_token`; Phone A stops receiving SOS/missed-dose pushes. | **No** | **High** (missed SOS) | `user_devices` table + multi-device FCM fan-out. |
| 2 | Care receiver logs into two Android phones | Both stay logged in; `fcm_token`, `device_status`, `device_alarm_health` overwrite; alarms ring on both. | **No** | **High** (missed remote sync; duplicate alarms) | `user_devices` + designate `is_primary_alarm_device` (or explicit alarm opt-in per device). |
| 3 | Caregiver changes phones | New phone overwrites `fcm_token`; old phone stays authenticated until manually logged out or session expires. | **Partial** | **Medium** (old phone retains access) | Device management UI + one-tap remote revoke. |
| 4 | Care receiver loses their phone | Old phone stays logged in with valid refresh token & offline alarm/location cache. | **No** | **High** (location/health data exposure) | Remote device revoke + password reset global sign-out + wipe on revoked token. |
| 5 | Same account on tablet + phone | Same token overwrite & `device_alarm_health` collision as #1/#2. | **No** | **High** | `user_devices` with device type/name metadata & limit. |
| 6 | User reinstalls ElderCare | New FCM token generated & saved on login/sync; old token overwritten (or stale until `404:UNREGISTERED`). Alarm schedules pull fresh from Supabase. | **Partial** | **Low** | Upsert by stable installation ID; auto-prune expired devices. |
| 7 | FCM token changes | Both Dart (`onTokenRefresh`) and Kotlin (`onNewToken`) overwrite `users.fcm_token`. | **Partial** (1 device only) | **Medium** (multi-device ping-pong) | Update only the matching `device_id` row in `user_devices`. |
| 8 | User logs out on only one device | `clearTokenOnLogout()` nulls `users.fcm_token` for **all** devices; `signOut()` omits `SignOutScope.local`. | **No** | **High** (breaks SOS on remaining device) | Delete/revoke only current `device_id`; call `signOut(scope: SignOutScope.local)`. |
| 9 | User changes password | `setNewPassword()` updates password & signs out current session; does not explicitly revoke all other device rows in an app table. | **Partial** | **Medium** | Revoke all other `user_devices` rows on password change (or keep current only). |
| 10 | User's session expires | `SplashController` refreshes; on auth failure, cleans up locally and redirects to login. | **Yes** | **Low** | Mark device `revoked_at` or `last_seen_at` stale on backend. |
| 11 | Caregiver gets unlinked | `care_links` row deleted; RLS/Realtime/`send-fcm` immediately revoke access (assuming Phase 2/3 live); `trg_cleanup_on_care_link_delete` cleans chats & FKs. | **Yes** (if Phase 3 live) | **Low** (confirm live migration!) | Apply & verify Phase 2/3 migrations live. |
| 12 | Caregiver account deleted | `delete-account` deletes links, chat memberships, messages sent, profile, avatar, auth user. Receiver's `dose_logs.caregiver_id` & `alarm_instances.caregiver_id` nulled. | **Yes** | **Low** | Cascade delete `user_devices`; reassign fallback caregiver for alarms if another exists. |
| 13 | Care receiver account deleted | `delete-account` deletes all receiver health, tasks, events, geofences, SOS, locations, chats, profile, auth user. | **Yes** | **Low** | Cascade delete `user_devices`. |
| 14 | Multiple caregivers access same receiver | All linked caregivers can read/write tasks/events/geofences; SOS fans out to all; missed-dose/dose-outcome/direct-chat hit only 1. | **Partial** | **Medium** (caregiver blind spots) | Fan out missed-dose & dose-outcome alerts to **all** linked caregivers; support caregiver chat list. |
| 15 | Simultaneous updates from multiple devices | Last write wins (no optimistic locking check on `schedule_version` or `updated_at`). | **No** | **Low–Medium** (silent overwrite) | Add `WHERE schedule_version = expected` optimistic concurrency check for tasks/geofences. |
| 16 | Two devices schedule same medication reminder | Both insert into `tasks` (no client idempotency key on `tasks` creation) → duplicate medication tasks & double alarms. | **No** | **High** (medication safety / double dosing!) | Optional `client_request_id` idempotency key + UI deduplication warning. |
| 17 | Device offline for extended period | Offline dose outbox & geofence queue flush on reconnect; `HeartbeatWorker` uses real fix timestamps; `prevent_stale_user_location_overwrite` prevents stale overwrites. | **Yes** | **Low** | Track `last_seen_at` per device so caregivers see *which* device is offline. |
| 18 | Device compromised or stolen | No remote device listing/revocation; attacker retains access until refresh token revoked via Supabase dashboard or password reset. | **No** | **High** | Active Devices screen + single-device revoke + global sign-out button + re-auth for sensitive actions. |

---

# 07. Architecture Options Comparison

Three candidate operating models were evaluated against ElderCare's caregiving domain (safety-critical SOS, medication adherence, elderly usability, lost/shared phones, and family collaboration).

---

## Comparison Matrix

| Criterion | Approach A: Unlimited Multi-Device | Approach B: Strict Single Active Device | **Approach C: Limited Multi-Device (Recommended)** |
|---|---|---|---|
| **Max Active Devices / Account** | Unlimited | Exactly 1 | Configurable cap (e.g., **Caregiver: 3**, **Receiver: 2**, with **1 primary alarm device**) |
| **Database Changes** | New `user_devices` table; migrate `fcm_token`, `device_status`, `device_alarm_health` to per-device rows. | Add `active_device_id` + `active_session_id` on `users` or `user_devices`; enforce trigger/RPC lock. | New `user_devices` table + `is_primary_alarm_device` flag + per-user cap enforced by RPC/trigger + device management RPCs. |
| **Flutter / GetX Changes** | Add `installation_id`, register/heartbeat device, `SignOutScope.local`, device list UI. | Same + forced logout listener on `device_revoked` (kick old phone immediately). | Same as A + "Manage Devices" screen (rename, revoke, designate primary alarm phone) + clear cap-reached UI. |
| **Supabase Auth Implications** | Standard multi-session GoTrue; use `SignOutScope.local` for single-device logout, `global` for "Log out all". | Must force-revoke old sessions via Auth Admin Edge Function or DB check on every request. | Standard multi-session GoTrue + `SignOutScope.local` for single device + `global` for password change / compromise. |
| **RLS Implications** | `user_devices` owner-only CRUD; linked caregivers can `SELECT` non-secret health/battery columns via view/RPC (never `fcm_token`). | Same, plus optional check on every table (adds latency & breaks offline queues!). | Same as A — **do NOT couple table RLS to `device_id`**, keep RLS account-level (`auth.uid()` + `is_linked_caregiver()`). |
| **FCM Implications** | Fan out to **all active tokens** for target `user_id`; clear only the unregistered token. | Send to 1 token; kick old device on login. | Fan out to **all active tokens** for caregivers & SOS; send `schedule_alarm` / `alarm_trigger` to primary alarm device (or opt-in devices) to prevent double ringing. |
| **Security Benefits** | Good if paired with device list & remote revoke; larger blast radius if unlimited forgotten devices remain active. | Smallest blast radius (only 1 token exists), **but** high lockout risk if elderly user accidentally signs in on a tablet. | **Best balance:** bounded blast radius, lost-device revocation, explicit audit trail, no accidental SOS blackout. |
| **UX Impact (Caregiving)** | Family caregiver can use phone + tablet seamlessly. Receiver may get duplicate medication alarms if not separated. | **Poor for ElderCare:** signing in on a backup tablet kicks out the elder's bedside phone and kills its alarms & geofence! | **Best for ElderCare:** caregiver uses phone + tablet; elder has primary phone + optional backup/tablet without losing alarms. |
| **Complexity** | Medium | Medium–High (race conditions on login kick + offline queue revocation) | Medium (slightly more UI than A, much simpler & safer than B's forced kick) |
| **Operational Limitations** | Token sprawl & FCM quota waste over time without pruning. | Support burden when elders accidentally get logged out. | Minimal; stale devices auto-pruned after e.g. 90 days of inactivity. |

---

## Why Approach C Wins for ElderCare (`RECOMMENDED`)

1. **Zero Accidental Blackout:** Unlike Approach B, signing in on a second device (e.g., setting up a tablet or migrating phones) never silently kills geofencing, medication alarms, or SOS receipt on the primary phone.
2. **Medication Safety:** Designating **1 `is_primary_alarm_device`** (while still syncing schedules cleanly when promoted) prevents confusing double alarms and duplicate dose acknowledgments across a receiver's phone and tablet.
3. **Bounded Security Surface:** Capping devices (e.g., 3 for caregivers, 2 for care receivers) and showing an **Active Devices** screen with last-seen timestamps lets families immediately spot and revoke a lost/stolen/unrecognized phone.
4. **Fits Existing Architecture:** Supabase Auth already supports multi-session naturally, and `care_links` already supports M:N relationships. Account-level RLS remains unchanged and fast.

---

# 08. Recommended Target Architecture (`RECOMMENDED` — Not Yet Implemented)

> **Notice:** Nothing in this document has been implemented. It is a design blueprint for review and approval before any code or database changes are made.

---

## 1. Proposed Operating Model

- **Approach C — Limited Multi-Device per Account:**
  - Caregiver accounts: up to **3 active devices** (e.g., primary phone, work phone, tablet).
  - Care-receiver accounts: up to **2 active devices** (e.g., bedside/daily phone + backup phone/tablet), with **1 `is_primary_alarm_device`** that owns audible native alarms & active geofencing by default.
- **Caregiving Relationships:** Keep `care_links` as M:N (1 caregiver → N receivers; N caregivers → 1 receiver), and close the remaining `.limit(1)` fan-out gaps so **all** linked caregivers receive SOS, missed-dose, and dose-outcome alerts.
- **Authorization Boundary:** Account-level RLS stays based on `auth.uid()` and directional `is_linked_caregiver()`. Device identity controls **push routing, device telemetry, and local revocation**, not data ownership.

---

## 2. Proposed Database Model

### New Table: `public.user_devices`

```sql
CREATE TABLE public.user_devices (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  installation_id UUID NOT NULL,
  fcm_token TEXT,
  platform TEXT NOT NULL CHECK (platform IN ('android', 'ios', 'web')),
  device_name TEXT,               -- e.g. "Samsung A54"
  app_version TEXT,
  is_primary_alarm_device BOOLEAN NOT NULL DEFAULT false,
  -- Per-device telemetry (migrated from 1:1 tables over time)
  exact_alarm_granted BOOLEAN,
  full_screen_granted BOOLEAN,
  notifications_granted BOOLEAN,
  battery_opt_exempt BOOLEAN,
  alarm_stream_volume INT,
  dnd_bypass_enabled BOOLEAN,
  battery_level INT,
  charging BOOLEAN,
  last_seen_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  revoked_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (user_id, installation_id)
);

CREATE INDEX idx_user_devices_active_user
  ON public.user_devices (user_id)
  WHERE revoked_at IS NULL AND fcm_token IS NOT NULL;

CREATE UNIQUE INDEX idx_user_devices_single_primary_alarm
  ON public.user_devices (user_id)
  WHERE is_primary_alarm_device = true AND revoked_at IS NULL;
```

### Target Flow Diagram

```mermaid
flowchart LR
    PhoneA["Caregiver Phone A\n(installation_id: A)"] -->|"register_device RPC"| UD["public.user_devices\n(up to 3 active)"]
    TabletB["Caregiver Tablet B\n(installation_id: B)"] -->|"register_device RPC"| UD
    SendFCM["Edge Fn: send-fcm"] -->|"SELECT all active tokens"| UD
    SendFCM -->|"fan-out HTTP v1"| PhoneA
    SendFCM -->|"fan-out HTTP v1"| TabletB
    TrigAlarm["Edge Fn: trigger-alarms"] -->|"all linked caregivers\n+ all active tokens"| UD
```

---

## 3. Proposed Authentication & Session Management

1. **Stable `installation_id`:** Generate a UUID v4 once per app install and persist it in Android Keystore `EncryptedSharedPreferences` / Flutter secure storage (cleared on uninstall, **preserved** across logout/account switch).
2. **Registration RPC (`register_user_device`):**
   - Called after sign-in and on token refresh.
   - Enforces the configurable cap (e.g., 3 caregiver / 2 receiver active devices).
   - If the cap is reached, returns structured error `DEVICE_LIMIT_REACHED` with the list of existing devices so the user can choose which old device to revoke.
   - Automatically promotes the first active receiver device to `is_primary_alarm_device = true`.
3. **Single-Device Logout:**
   - Call `revoke_user_device(p_installation_id)` (sets `revoked_at = now()`, `fcm_token = null`).
   - Call `supabase.auth.signOut(scope: SignOutScope.local)` so other devices remain logged in and continue receiving pushes.
4. **"Log Out All Devices" & Password Reset:**
   - Call `supabase.auth.signOut(scope: SignOutScope.global)` and mark all `user_devices` rows `revoked_at = now()` via RPC.
5. **Reconcile Password Policy:** Raise `supabase/config.toml` `minimum_password_length` from `6` to `8` to match Flutter validation.

---

## 4. Proposed FCM Strategy

1. **`send-fcm` Fan-Out:**
   - Query **all** non-revoked `user_devices.fcm_token` rows for `receiverId` (capped at device limit).
   - Send via `Promise.allSettled`.
   - On `404:UNREGISTERED` / `400:INVALID_ARGUMENT`, null out **only that specific `fcm_token` row** — never the entire user account.
   - Return `200` if at least one device delivered (include `sentCount` / `failedCount`).
2. **`trigger-alarms` Fan-Out:**
   - Update `claim_due_alarms` to target the receiver's `is_primary_alarm_device` (or fallback to most recently seen active device).
   - Update `claim_missed_alarms` to join `care_links` and return **all** active `user_devices.fcm_token` rows across **all** linked caregivers.
3. **Notification Deduplication:** Use deterministic `collapse_key` / stable `notificationId` keyed by event ID (`sos_alert_id`, `alarm_id`, `client_event_id`) so retries never double-alert on the same device.

---

## 5. Proposed RLS Authorization Rules

- `public.user_devices`:
  - `SELECT` / `INSERT` / `UPDATE` / `DELETE`: **strictly `auth.uid() = user_id`** (never expose `fcm_token` or `installation_id` to linked caregivers).
  - Create a `SECURITY DEFINER` RPC `get_linked_receiver_device_health(p_receiver_id)` that returns only non-secret telemetry (`device_name`, `battery_level`, `charging`, `exact_alarm_granted`, `notifications_granted`, `last_seen_at`) for the primary device when `is_linked_caregiver(p_receiver_id)` is true.
- All other tables (`tasks`, `events`, `geofences`, `sos_alerts`, `user_locations`, etc.) keep existing account-level directional RLS (`is_linked_caregiver()`).

---

## 6. Proposed Flutter / GetX Changes

- Add `DeviceService` (generates/loads `installation_id`, collects safe `device_name` + `app_version`, calls `register_user_device` / `revoke_user_device`).
- Update `NotificationService.clearTokenOnLogout()` to revoke only the current `installation_id` row (never nulling `users.fcm_token` blindly).
- Update `AuthController.logOut()` to use `SignOutScope.local`.
- Update `AlarmSyncService.flushPendingDoseEvents()` to fan out dose-outcome pushes to all linked caregivers via `getLinkedCaregiverIds()` instead of `.limit(1)`.
- Add an **Active Devices** screen under Profile (list devices, last seen, rename, mark primary alarm phone, remove device).
- Keep `DirectChatResolverController` showing a partner selector when a receiver has 2+ linked caregivers.

---

## 7. Migration, Backward Compatibility & Rollback Strategy

- **Expand–Contract Migration (Zero Downtime):**
  1. Add `public.user_devices` and RPCs without removing `users.fcm_token`, `device_status`, or `device_alarm_health`.
  2. Dual-write in Flutter/Kotlin (`user_devices` + legacy `users.fcm_token`).
  3. Update `send-fcm` / `trigger-alarms` to read `user_devices` first, falling back to `users.fcm_token` only if no rows exist for legacy app versions.
  4. Monitor telemetry for 2–4 weeks until old app builds drain below threshold.
  5. Deprecate `users.fcm_token` fallback in a later release.
- **Rollback Plan:** Because legacy columns remain populated during the expand phase, rolling back Edge Functions or app versions reverts cleanly to single-token behavior without data loss.

---

## 8. Testing Strategy

- Unit & widget tests for `DeviceService` cap handling, `SignOutScope.local`, and multi-caregiver fan-out.
- Deno Edge Function tests for `send-fcm` multi-token `allSettled` delivery & partial `404:UNREGISTERED` pruning.
- SQL/RLS verification tests confirming Caregiver B **cannot** read Caregiver A's `user_devices` or `fcm_token`, and unlinked caregivers lose access immediately.
- Manual 2-device QA: Caregiver Phone A + Tablet B both receive SOS; logging out Tablet B leaves Phone A receiving SOS.

---

# 09. Implementation Roadmap (`RECOMMENDED` — Awaiting Approval)

> **Do NOT execute these phases until explicitly approved.**  
> Estimated total effort: **~2–3 engineering weeks** (including QA and staged rollout).

---

## Phase 1: Database Preparation & Live Drift Resolution
- **Risk Level:** High (touches live production DB; must run idempotently)
- **Dependencies:** None (prerequisite for all later phases)
- **Tasks:**
  1. **Pre-Play-Store Blocker:** Verify and apply pending migrations (`20261221010000`..`20261225000000`) to live Supabase; verify `public.is_linked_caregiver(uuid)` exists and passes `supabase/tests/rls_audit.sql` + `rls_matrix.mjs`.
  2. Raise `minimum_password_length` in Supabase Auth config from `6` to `8`.
  3. Create `public.user_devices` table, indexes, and RLS policies.
  4. Add `register_user_device`, `revoke_user_device`, `set_primary_alarm_device`, and `get_linked_receiver_device_health` RPCs.
  5. Keep legacy `users.fcm_token`, `device_status`, and `device_alarm_health` intact for backward compatibility.

---

## Phase 2: Authentication & Device Management
- **Risk Level:** Medium
- **Dependencies:** Phase 1
- **Tasks:**
  1. Add `DeviceService` generating/persisting `installation_id` in encrypted storage.
  2. Register device on sign-in, session restore, and app upgrade; handle `DEVICE_LIMIT_REACHED` UX.
  3. Switch `AuthController.logOut()` to `SignOutScope.local`.
  4. Add `SignOutScope.global` + revoke all device rows on password change / "Log out all devices".
  5. Add `ActiveDevicesScreen` under Profile (view, rename, revoke, designate primary alarm device).

---

## Phase 3: FCM & Native Android Updates
- **Risk Level:** High (critical for SOS & medication alarms)
- **Dependencies:** Phase 1, Phase 2
- **Tasks:**
  1. Dual-write FCM token to `user_devices` and legacy `users.fcm_token` from both Dart (`NotificationService`) and Kotlin (`MyFirebaseMessagingService.onNewToken`).
  2. Replace unconditional `users.fcm_token = null` on logout with `revoke_user_device(installation_id)`.
  3. Update `send-fcm` Edge Function to fan out to all active `user_devices` tokens (with legacy fallback) and clear only the failing token.
  4. Update `trigger-alarms` Edge Function (`claim_due_alarms` → primary receiver device; `claim_missed_alarms` → all linked caregivers & all their active devices).
  5. Update `AlarmSyncService.flushPendingDoseEvents()` to notify all linked caregivers (remove `.limit(1)` dependency).

---

## Phase 4: Authorization & RLS Audit
- **Risk Level:** Medium
- **Dependencies:** Phase 1–3
- **Tasks:**
  1. Verify `user_devices` exposes zero `fcm_token` or `installation_id` values to linked partners.
  2. Verify unlinking immediately stops Realtime, DB reads, and FCM delivery across **all** of the unlinked caregiver's devices.
  3. Verify `delete-account` removes all `user_devices` rows cleanly.
  4. Add optional `client_request_id` idempotency on `tasks` creation to prevent duplicate medication reminders when 2 caregiver devices add concurrently.

---

## Phase 5: Flutter Multi-Caregiver & Multi-Device Polish
- **Risk Level:** Low–Medium
- **Dependencies:** Phase 2–4
- **Tasks:**
  1. Add caregiver partner selector in `DirectChatResolverController` when a care receiver has 2+ linked caregivers.
  2. Gate native `AlarmScheduler` scheduling on `is_primary_alarm_device` (with clear UI banner on secondary receiver devices).
  3. Update caregiver dashboard alarm-health card to display primary device telemetry via `get_linked_receiver_device_health`.

---

## Phase 6: Regression & Security Testing
- **Risk Level:** Low (validation gate)
- **Dependencies:** Phase 1–5
- **Tasks:**
  1. Automated Deno tests for `send-fcm` & `trigger-alarms` multi-token fan-out and partial token invalidation.
  2. Flutter tests for `DeviceService`, single-device logout, device-limit prompt, and multi-caregiver dose notifications.
  3. Live RLS matrix tests (`rls_matrix.mjs`) confirming isolation across unrelated users and unlinked caregivers.
  4. Physical 3-device QA matrix (2 caregiver phones + 1 receiver phone, plus receiver tablet test): SOS delivery, single-device logout, token refresh, unlink, account delete, reinstall.

---

## Phase 7: Release & Cleanup
- **Risk Level:** Low
- **Dependencies:** Phase 6
- **Tasks:**
  1. Ship Android build to Play Store internal testing → closed testing → staged production rollout.
  2. Monitor `send-fcm` / `trigger-alarms` `sentCount`, `failedCount`, and `cron_heartbeats`.
  3. After old app builds drop below threshold, remove dual-write fallback to `users.fcm_token` in a follow-up cleanup release.

---

## Pre-Play-Store Priority Summary

| Must Resolve Before Play Store Launch | Can Follow in Post-Launch v1.1 |
|---|---|
| Confirm Phase 2/3 SQL migrations are applied live (`is_linked_caregiver` 404 check) | Full `ActiveDevicesScreen` UI & device renaming |
| Fix logout FCM wipe (`clearTokenOnLogout` must not kill other devices) | Optimistic concurrency (`schedule_version`) on concurrent edits |
| Explicit `SignOutScope.local` on single-device logout | `client_request_id` dedup on task creation |
| Align `minimum_password_length` to 8 in Supabase Auth | Deprecating legacy `users.fcm_token` fallback |
| Multi-caregiver fan-out for `claim_missed_alarms` & dose outcomes | Caregiver chat selector for 2+ caregivers |
