# ElderCare Phase 03 — Row Level Security (RLS) Policy Audit

> **Audit Date:** 25 December 2026
> **Scope:** All 19 live tables confirmed in `live_audit_summary.json` (21 Dec 2026) + 8 tables created by Phase 1–3 migrations + `realtime.messages` + `SECURITY DEFINER` RPCs.
> **Live Probe Status:** Live `/rest/v1/*` and `/rest/v1/rpc/*` probes **timed out** from this environment on 25 Dec 2026. The "Dec 21 Live State" column reflects the last verified SQL Editor export ([live_audit_summary.json](file:///c:/Users/Kartik/StudioProjects/elder_care/qa/logs/live_audit_summary.json)) and cross-actor run ([live_security_results.txt](file:///c:/Users/Kartik/StudioProjects/elder_care/qa/logs/live_security_results.txt)); the "Target Migration SQL" column audits the exact SQL files in `supabase/migrations/`.

---

## 1. Helper Functions & Privilege Audit

| Function | Defined In | `SECURITY DEFINER` | `search_path` Pinned | `anon` Execute (Dec 21 Live / Target SQL) | Assessment |
|---|---|---|---|---|---|
| `public.is_linked(target_user_id uuid)` | `20261221010000` | Yes | Yes | Live: **YES** / SQL: Revoked | Safe for bidirectional display; **do NOT use on receiver-owned tables** |
| `public.is_linked(user_a uuid, user_b uuid)` | `20261221010000` | Yes | Yes | Live: **YES** / SQL: Revoked from `anon`, **GRANTED to `authenticated`** | **MEDIUM (`V-15`):** Relationship oracle — any authenticated user can test if any arbitrary pair `(user_a, user_b)` is linked. Restrict to `service_role` or require `auth.uid() IN (user_a, user_b)`. |
| `public.is_linked_caregiver(target_receiver_id uuid)` | `20261221010000` | Yes | Yes | SQL: Revoked from `anon` | **Good** directional check (`caregiver_id = auth.uid()`) |
| `public.is_chat_member(target_chat_id uuid)` | `20261221010000` | Yes | Yes | Live: **YES** / SQL: Revoked | **Risk (`V-05`):** Does not verify active `care_links` after unlink |
| `public.get_direct_chat(user_a, user_b)` | `20261221010000` | Yes | Yes | Live: **YES** (no authz!) / SQL: Revoked + checks `auth.uid()` + `care_links` | Target SQL is hardened with advisory lock + link check |
| `public.get_linked_partner_profiles()` | `20261221010000` | Yes | Yes | SQL: Revoked from `anon` | **Good** — excludes `email`, `care_id`, `fcm_token` |
| `public.assign_user_role(p_role)` | `20261221000000` | Yes | Yes | SQL: Revoked from `anon` | **Good** — one-time `NULL -> caregiver|receiver` guarded with `FOR UPDATE` |
| `public.create_care_link_invite(p_ttl_minutes, p_max_uses)` | `20261223010000` | Yes | Yes | SQL: Revoked from `anon` | **Good** — 60-bit CSPRNG, SHA-256 hash only, max 5 pending, receiver-only, ambiguity fixed |
| `public.request_care_link_with_invite(p_code)` | `20261223010000` | Yes | Yes | SQL: Revoked from `anon` | **Good** authz + hides `receiver_id`; **Minor (`V-19`):** per-caller rate limit only (no IP/global cap) & unindexed 7-day cleanup DELETE |
| `public.respond_care_link_consent(p_consent_id, p_approve)` | `20261221000000` | Yes | Yes | SQL: Revoked from `anon` | Verifies `receiver_id = auth.uid()` & expiry; **minor:** re-verify roles still `receiver`/`caregiver` |
| `public.revoke_care_link_invite(p_invite_id)` | `20261221000000` | Yes | Yes | SQL: Revoked from `anon` | **Good** — `receiver_id = auth.uid()` |
| `public.get_pending_care_link_consents()` | `20261221010000` | Yes | Yes | SQL: Revoked from `anon` | **Good** — scoped to `receiver_id = auth.uid()` |
| `public.claim_due_alarms(p_batch_size)` | `20261221000000` | Yes | Yes | SQL: **`service_role` only** | Good locking (`FOR UPDATE SKIP LOCKED`) |
| `public.claim_missed_alarms(p_batch_size, p_grace_interval)` | `20261221000000` | Yes | Yes | SQL: **`service_role` only** | **HIGH (`V-04`):** Joins `users` on stale `alarm_instances.caregiver_id` without checking `care_links`! |
| `public.release_failed_alarm(p_alarm_id, p_kind)` | `20261221010000` | Yes | Yes | SQL: **`service_role` only** | **MEDIUM (`V-10`):** No retry counter limit |
| `public.record_dose_event(...)` | `20261221040000` | Yes | Yes | SQL: Revoked from `anon` | **HIGH (`V-02`):** Returns row matching `client_event_id` **BEFORE** authz check! Also uses symmetric `is_linked()`, hardcodes 10-min snooze, arbitrary `snooze_count` & `LIMIT 1` caregiver |
| `public.record_dose_event_with_status(...)` | `20261221040000` | Yes | Yes | SQL: Revoked from `anon` | **HIGH (`V-02`):** Checks `EXISTS(... WHERE client_event_id = p_client_event_id)` **BEFORE** authz check — leaks existence across users! |
| `public.materialize_upcoming_doses(p_horizon_hours)` | `20261221040000` | Yes | Yes | SQL: **`service_role` only** | Uses `LIMIT 1` caregiver (arbitrary when multiple caregivers linked) |

---

## 2. Table-by-Table RLS Matrix

| Table | Dec 21 Live State | Target Migration SQL | Read | Insert | Update | Delete | Gaps / Findings |
|---|---|---|---|---|---|---|---|
| `users` | **FAIL (P0)**: `OR true` exposes all rows (`id,email,care_id,fcm_token`); role mutable | `20261221010000` | Own only (`auth.uid() = id`); partners via RPC | Own + `role IS NULL` + INSERT trigger | Own (`role`/`care_id` triggers block mutation) | None (`delete-account` only) | `users_update_own` allows editing `public.users.email` & arbitrary `profile_image` URL (**enables `V-03` Cloudinary IDOR**) |
| `care_links` | **FAIL (P0)**: Direct INSERT allowed (`outC->rxA`, self-links `201`) | `20261221010000` | Parties | Blocked (RPC only) | Blocked | Parties | **No DELETE trigger** to clean `chat_members`, revoke pending consents, or nullify `alarm_instances.caregiver_id` / `dose_logs.caregiver_id` (**`V-04`, `V-05`**) |
| `care_connections` | **FAIL (P0)**: `auth.uid() IS NOT NULL` leaked rows to `outC` | `20261221010000` | Parties | Blocked | Blocked | Parties | Legacy table; unused in Flutter client |
| `care_link_invites` | Missing (404) | `20261221000000` | `receiver_id = auth.uid()` | Blocked (RPC) | Blocked (RPC) | Blocked | Clean |
| `care_link_consents` | Missing (404) | `20261221000000` | Parties | Blocked (RPC) | Blocked (RPC) | Blocked | Clean (verify unlink cancels pending) |
| `care_link_redeem_attempts` | Missing (404) | `20261221000000` | Blocked (RLS on, 0 policies) | Blocked | Blocked | Blocked | Service/RPC only — clean |
| `user_locations` | PASS (seeded SELECT/PATCH) | `20261221010000` | Own or `is_linked_caregiver` | Own | Own (`user_id` locked) | None | Clean |
| `locations` | Unverified (RLS on) | `20261221010000` | Own or `is_linked_caregiver` | Own | Own (`user_id` locked) | None | Legacy table; lacks monotonic trigger |
| `geofences` | PASS (seeded SELECT/DEL) | `20261221010000` | Own or `is_linked_caregiver` | Own or `is_linked_caregiver` | Own or `is_linked_caregiver` (`receiver_id` locked) | Own or `is_linked_caregiver` | Clean |
| `sos_alerts` | PASS (seeded SELECT/UPD) | `20261221010000` | Own or `is_linked_caregiver` | Own | Own or `is_linked_caregiver` (`user_id` locked) | None | Minor: caregiver UPDATE is not column-restricted to `handled` only |
| `device_status` | PASS (seeded SELECT) | `20261221010000` | Own or `is_linked_caregiver` | Own | Own (`user_id` locked) | None | Clean |
| `mood_tracking` | PASS (seeded SELECT) | `20261221010000` | Own or `is_linked_caregiver` | Own | Own (`user_id` locked) | None | Clean |
| `steps_data` | PASS (seeded SELECT) | `20261221010000` | Own or `is_linked_caregiver` | Own | Own (`user_id` locked) | None | Clean |
| `health_vitals` | Unverified (not seeded) | `20261221010000` | Own or `is_linked_caregiver` | Own | Own (`user_id` locked) | None | Clean in SQL; **must verify live with seed** |
| `tasks` | PASS (seeded SELECT/DEL) | `20261221010000` | Own or `is_linked_caregiver` | Own or `is_linked_caregiver` | Own or `is_linked_caregiver` (`receiver_id` locked) | Own or `is_linked_caregiver` | Clean |
| `task_completions` | Unverified (RLS on) | `20261221010000` | Via `tasks` (`receiver_id` or `is_linked_caregiver`) | Via `tasks` | Via `tasks` | Via `tasks` | Verify `task_id` cannot be reassigned to another user's task (`WITH CHECK` handles it) |
| `events` | PASS (seeded SELECT/DEL) | `20261221010000` | Own or `is_linked_caregiver` | Own or `is_linked_caregiver` | Own or `is_linked_caregiver` (`receiver_id` locked) | Own or `is_linked_caregiver` | Clean |
| `appointments` | Unverified (RLS on) | `20261221010000` | Own or `is_linked_caregiver` | Own or `is_linked_caregiver` | Own or `is_linked_caregiver` (`user_id` locked) | Own or `is_linked_caregiver` | Clean in SQL; unused in client |
| `alarm_instances` | Unverified (not seeded) | `20261221010000` | Own or `is_linked_caregiver` | Own or `is_linked_caregiver` | Own or `is_linked_caregiver` (`receiver_id` locked) | Own or `is_linked_caregiver` | RLS drops `caregiver_id` bypass, **but `claim_missed_alarms` RPC bypasses RLS (`V-04`)** |
| `dose_logs` | Unverified | `20261221040000` | `receiver_id = auth.uid()` or **`is_linked()`** | Same | Same | None | **`V-08`:** Switch to `is_linked_caregiver()` + add `prevent_owner_column_change` on `receiver_id`/`task_id` |
| `device_alarm_health` | Unverified | `20261221040000` | `user_id = auth.uid()` or **`is_linked()`** | Own | Own | None | **`V-08`:** Switch SELECT to `is_linked_caregiver()` + lock `user_id` |
| `chats` | **FAIL (P0)**: `chats_insert = true` | `20261221010000` | `is_chat_member(id)` | Blocked (RPC) | Blocked | Blocked | **`V-05`:** Needs active `care_links` check or unlink cleanup |
| `chat_members` | **FAIL (P0)**: `OR true` on INSERT | `20261221010000` | `user_id = auth.uid()` or `is_chat_member(chat_id)` | Blocked (RPC) | Blocked | Blocked | **`V-05`:** Unlinked caregivers stay members forever |
| `messages` | **FAIL (P0 chain)** via `chat_members` | `20261221010000` | `is_chat_member(chat_id)` | `sender_id = auth.uid()` & `is_chat_member` | `is_chat_member` (`chat_id`/`sender_id` locked) | None | **`V-07`:** Any member can overwrite partner's message `content`! **`V-05`:** Post-unlink read/write persists |
| `app_config` | Unverified | `20261221030000` | Public (`anon`, `authenticated`) | Blocked | Blocked | Blocked | Clean (non-sensitive config only) |
| `user_consents` | Unverified | `20261221030000` | `auth.uid() = user_id` | `auth.uid() = user_id` | Blocked | Blocked | Append-only (good), except `ON DELETE CASCADE` vs retention comment |
| `cron_heartbeats` | Unverified | `20261221030000` | Blocked (0 policies) | Blocked | Blocked | Blocked | Service role only — clean |
| `realtime.messages` | **0 policies (Dec 21)** | `20261221010000` | `tracking:<uid>` own or `is_linked_caregiver` | `tracking:<auth.uid()>` | — | — | Regex `^[0-9a-fA-F-]{36}$` should be tightened to canonical UUID pattern; **must disable "Allow public access" in Dashboard** |

---

## 3. Alternate Query Path & Bypass Analysis

1. **`record_dose_event` / `record_dose_event_with_status` (`V-02`):** Pre-auth `client_event_id` lookup bypasses RLS entirely because both functions are `SECURITY DEFINER`.
2. **`cloudinary-sign` (`V-03`):** Editing `users.profile_image` directly via PostgREST (`users_update_own`) bypasses folder-prefix ownership check in legacy deletion fallback.
3. **`trigger-alarms` → `claim_missed_alarms` (`V-04`):** Server-side `SECURITY DEFINER` join trusts stale `alarm_instances.caregiver_id`, delivering missed medication alerts after `care_links` deletion.
4. **Direct Chat after Unlink (`V-05`):** `chat_members` row survives `care_links` deletion, bypassing revocation checks.
5. **Realtime `postgres_changes` (`V-14`):** `device_status_`, `vitals_`, `steps_`, `sos_`, `mood_`, and `chat:` rely on RLS filtering in Realtime rather than explicit `private: true` topic policies — verify RLS is applied live AND test post-unlink unsubscribe.
6. **`send-fcm` (`V-11`):** Linked caregiver can invoke `send-fcm` with `location_alert`/`mood_update`/`app_opened`/`task_completed` because those types are not in `RECEIVER_ONLY_TYPES`.
7. **`is_linked(user_a, user_b)` (`V-15`):** Any authenticated user can probe arbitrary user pairs' care relationships.

---

## 4. Isolated Positive & Negative Test Plan (Not Executed Today)

Due to live `/rest/v1/*` timeouts today, **no new live cross-actor mutation tests were fabricated or claimed passed**. Once network access allows reaching PostgREST and migrations (plus fixes from `03_security_fixes.md`) are applied to staging/production, execute:

```powershell
$env:CONFIRM_TEST_REF="vcjztyllikszcdmhthvy"
node supabase/tests/run_live_security_suite.mjs
```

And additionally add tests for:
1. `record_dose_event` cross-actor `client_event_id` replay (outsiderC passing receiverA's UUID → expect `42501`/`P0002`, zero row leaked).
2. `cloudinary-sign` delete IDOR (outsiderC sets `users.profile_image` to victim's avatar URL, calls `action: "delete"` → expect `403`).
3. Post-unlink `claim_missed_alarms` (delete `care_links`, verify revoked caregiver gets 0 FCM token returned).
4. Post-unlink `messages` SELECT/INSERT (delete `care_links`, verify former caregiver denied).
5. `messages` UPDATE content tampering (receiverA tries to alter caregiverA's `content` → expect error/unchanged).
6. `is_linked(user_a, user_b)` called by outsiderC on `(cgA, rxA)` → expect `42501` or `false`.
7. `send-fcm` caregiver sending `location_alert`/`mood_update` → expect `403`.
8. `realtime.messages` WebSocket subscribe to `tracking:<rxA>` by `outC` and revoked `cgA` → expect channel error/denied.
