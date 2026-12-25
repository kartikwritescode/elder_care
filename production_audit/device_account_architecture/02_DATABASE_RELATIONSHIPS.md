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
