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
