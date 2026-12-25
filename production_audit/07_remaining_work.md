# ElderCare — Remaining Engineering Work & Effort Estimate (Phase 07)

> **Audit Date:** 25 December 2026  
> **Target Launch:** 27 January 2027 (33 calendar days remaining)  
> **Scope:** Strictly prioritized engineering tasks required before Play Store submission (excludes manual dashboard/legal tasks listed separately in [07_manual_play_console_tasks.md](file:///c:/Users/Kartik/StudioProjects/elder_care/production_audit/07_manual_play_console_tasks.md)).

---

## P0 — Must Complete Before Any Public Release (`~4.0–5.5 days`)

| # | Task | Issue ID(s) | Exact Target(s) | Est. Effort |
|---:|---|---|---|---:|
| 1 | **Investigate & restore live Supabase PostgREST/DB health + verify migrations** (`000000` baseline + `20261221000000`–`20261223010000`), run `rls_audit.sql` and `run_live_security_suite.mjs` against staging | `V-01`, `LIVE-DB`, `F-004` | Supabase `vcjztyllikszcdmhthvy` + staging project + `supabase/migrations/` | 0.5–1.0 d |
| 2 | **Fix SQL & Edge Function security defects** before applying/deploying: strict UUID regex (`RG-03`), restrict `messages_update_member` to `is_seen` (`V-07`/`RG-04`), check authz before `client_event_id` lookup in `record_dose_event` (`V-02`), remove caller-mutable `profile_image` trust in `cloudinary-sign` `isOwnedAsset` (`V-03`), verify active `care_links` in `claim_missed_alarms` (`V-04`), remove `chat_members` on unlink (`V-05`), cap retries + backoff in `release_failed_alarm` (`V-10`/`RG-10`), enforce directional `is_linked_caregiver` on `dose_logs`/`device_alarm_health` (`V-08`), add `alarm_instances.caregiver_id` + `dose_logs`/`device_alarm_health` cleanup in `delete-account` (`V-12`), clear stale `410` FCM tokens in `send-fcm` (`V-11`) | `V-02`–`V-05`, `V-07`, `V-08`, `V-10`–`V-12`, `RG-03`, `RG-04` | `supabase/migrations/*`, `supabase/functions/*` | 1.0–1.5 d |
| 3 | **Harden `sendSOS()` truthfulness, offline queue & `SOSFab` availability**: handle `user == null`, check `caregiverIds.isEmpty` & `_notifyAllCaregivers()` return bool (never say `"SOS Sent"` when 0 notified), add persistent offline SOS retry queue, and mount accessible non-overlapping SOS action across all 4 receiver tabs (`Home`, `Chat`, `Schedule`, `Profile`) | `SOS-01`, `SOS-04`, `SOS-05`, `SOS-09`, `SOS-11b`, `BUG-P04-05` | `carereceiver_dashboard_controller.dart`, `main_scaffold.dart`, `sos_floating_button.dart`, `test/sos_audit_test.dart` | 1.0–1.5 d |
| 4 | **Fix `MyFirebaseMessagingService.matchesActiveUser()` fail-open guard** (reject blank `targetReceiverId`, validate `sos` & `alarm_missed` where applicable) and add Kotlin/Robolectric regression test | `RG-05`, `F-001` | `MyFirebaseMessagingService.kt`, `AlarmSchedulerTest.kt` | 0.25–0.5 d |
| 5 | **Fix `:app:lintDebug` error & fail-closed release signing**: add `translatable="false"` to `google_maps_api_key` in `secrets.xml` (and remove commented legacy key after revoking in GCP); make `build.gradle.kts` fail unconditionally on missing release signing for release bundles; commit clean tree after review; rebuild & verify signed `.aab` + `.apk` with `env/prod.json` | `LINT-01`, `F-009`, `REL-01`, `REL-02` | `android/app/build.gradle.kts`, `secrets.xml`, `google-services.json` (regenerated) | 0.5 d |
| 6 | **Install Deno 2 & run all 4 Edge Function suites (31 tests) + deploy latest Edge Functions** (`cloudinary-sign`, `delete-account`, `trigger-alarms`, `send-fcm` with `alarm_channel_v2`, `410`, timeouts) | `DENO-BLOCK`, `EF-DRIFT` | `supabase/functions/*` | 0.25–0.5 d |

---

## P1 — Strongly Recommended Before Closed Testing / Public Launch (`~2.0–3.0 days`)

| # | Task | Issue ID(s) | Exact Target(s) | Est. Effort |
|---:|---|---|---|---:|
| 7 | **Scope `ChatController._failedCacheKey()` by `userId`** (prevent cross-account leak on shared devices) & add `resumeRealtime()` in `handleAppResumed()` | `V-09`, `V-14` | `lib/modules/chat/controllers/chat_controller.dart` | 0.25 d |
| 8 | **Add in-app pre-flight alarm warning banner** for muted `STREAM_ALARM` (`0/15`) and denied `USE_FULL_SCREEN_INTENT` on Android 14–16 | `BUG-P04-09`, `ALM-15`, `ALM-17` | `carereciever_dashboard.dart`, `alarm_health_dose_card.dart` | 0.5 d |
| 9 | **Hide/disable dead `health_vitals`, `fall_detected`, and `fitbit_connected` UI** (zero writers in `lib/`) so users & Play reviewers are not misled | `F-007`, `BUG-P04-10` | `caregiver_dashboard_controller.dart`, `caregiver_dashboard.dart` | 0.25–0.5 d |
| 10 | **Add friendly offline/503 timeout fallback UI** on `Notifications`, `Chat`, and `Schedule` | `BUG-P04-11` | `notifications_screen`, `chat_screen.dart`, `schedule_screen.dart` | 0.5 d |
| 11 | **Add generation tokens / reconnect callbacks** to `device_status_`, `vitals_`, `steps_`, and `sos_` Realtime channels | `V-14` | `caregiver_dashboard_controller.dart` | 0.25–0.5 d |
| 12 | **Fix `TASK-02` optimistic concurrency** on task/event edits (`updated_at` CAS check) | `BUG-P04-06`, `TASK-02` | `task_repository.dart`, `task_controller.dart` | 0.5 d |

---

## P2 — Post-Pilot / Polish Backlog (`~2.0–4.0 days`)

| # | Task | Issue ID(s) | Est. Effort |
|---:|---|---|---:|
| 13 | Delete 21 unused assets (~24.2 MB) & convert large PNGs (`chat_bgg.png`, `role2.png`) to WebP + `cacheWidth`; delete unused `res/raw/alarm.mp3` (241 KB) | `PERF-07` | 0.5 d |
| 14 | Strip `Log.w`/`Log.e` URL/ID leaks in release Kotlin (`AlarmSyncHelper.kt:597`) | `F-011`, `V-20` | 0.25 d |
| 15 | Encrypt or minimize medication `title`/`dosage`/`instructions` in DPS/prefs (`V-13`) | `V-13` | 0.5–1.0 d |
| 16 | Migrate off deprecated `androidx.security:security-crypto:1.1.0` to Keystore + Tink/DataStore | `V-18`, `F-025` | 1.0 d |
| 17 | Migrate OAuth/reset custom scheme `io.supabase.flutter://` to verified HTTPS App Links (`autoVerify="true"`) | `V-17`, `F-012` | 0.5–1.0 d |
| 18 | Add Android adaptive icons (`mipmap-anydpi-v26/`), bundle `Nunito` fonts locally, clean 6 `flutter analyze` info lints, delete stray `android/hs_err_pid*.log` & `replay_pid*.log`, remove unused `pubspec.yaml` deps (`fl_chart`, `font_awesome_flutter`, `country_code_picker`, etc.) | `F-016` | 0.5–1.0 d |
| 19 | Add DB index on `care_link_redeem_attempts(attempted_at)` & restrict `bump_task_schedule_version()` to schedule columns; revoke `authenticated` execute on 2-arg `is_linked(user_a, user_b)` | `V-15`, `V-19` | 0.25 d |
| 20 | Low-end (3–4 GB RAM) profiling, 8h battery ON vs OFF, 500-pair staging load test, `EXPLAIN ANALYZE` (100k rows) | `PERF-01`–`09` | 1.0 d |

---

## Total Estimated Remaining Engineering Effort

| Scope | Effort |
|---|---|
| **Minimum to clear P0 technical blockers** | **4.0 – 5.5 engineering days** |
| **P0 + P1 (recommended pre-launch bar)** | **6.0 – 8.5 engineering days** |
| **Real-device QA + staging RLS re-validation** | **1.0 – 2.0 days** |
| **Total to Production-Ready Candidate (`GO`)** | **~7.0 – 10.5 engineering days** (+ external Play Closed Test 14 calendar days if required) |
