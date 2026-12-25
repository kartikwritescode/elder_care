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
