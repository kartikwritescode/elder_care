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
