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
