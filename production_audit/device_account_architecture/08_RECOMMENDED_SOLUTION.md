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
