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
