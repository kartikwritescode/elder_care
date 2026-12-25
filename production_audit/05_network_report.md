# ElderCare — Phase 05 Network & Realtime Efficiency Report

- **Audit Date:** 2026-12-25
- **Branch:** `release/production-readiness`
- **Target Launch:** 27 January 2027
- **Measurement Sources:** `adb shell dumpsys netstats detail` (`vivo V2334`, `uid=10732`) + static audit of every Supabase REST query, Realtime channel, retry/timeout, and pagination boundary in `lib/` & Kotlin.

---

## 1. Measured Network Stats (`vivo V2334`, `uid=10732`)

From `adb shell dumpsys netstats detail` (2-hour `bucketDuration=7200` historical OS counters on `com.eldercare.app`, including development/QA sessions on that phone):

| Transport | Set | Bucket (`st`) | RX Bytes / Packets | TX Bytes / Packets | Notes |
|---|---|---:|---:|---:|---|
| Cellular (`type=0`, metered) | `DEFAULT` (bg) | `1798027200` | `71.4 KB` / `192` | `55.8 KB` / `253` | Includes prior testing sessions |
| Cellular (`type=0`, metered) | `DEFAULT` (bg) | `1798034400` | `408 B` / `5` | `460 B` / `6` | Very low idle background footprint |
| Cellular (`type=0`, metered) | `FOREGROUND` | `1798027200` | `8.07 MB` / `7,914` | `1.02 MB` / `3,997` | Likely includes Google Maps tiles + avatar loads during QA |
| Cellular (`type=0`, metered) | `FOREGROUND` | `1798034400` | `27.2 KB` / `111` | `12.3 KB` / `111` | Low steady-state session |
| Wi-Fi (`type=1`) | `DEFAULT` (bg) | `1798099200` / `1798178400` | `12.2 KB` / `468 B` | `6.9 KB` / `988 B` | Minimal idle background traffic |
| Wi-Fi (`type=1`) | `FOREGROUND` | `1798099200` | `293.7 KB` / `513` | — *(truncated in output)* | Foreground session |

> **Unmeasured:** Controlled per-screen HTTP request counts and Realtime message/min traces on a staging proxy (e.g., Charles/mitmproxy) were **not run**. Steady-state request rates below are derived from exact source code timers and channels.

---

## 2. Realtime Channels Inventory (Current Codebase)

| Channel Name | Kind | Owner | Lifecycle / Cleanup | Reconnect Guard? |
|---|---|---|---|---|
| `tracking:<receiverId>` | Broadcast (private) | `LocationRealtimeManager` (shared, ref-counted) | Closed when last listener unregisters; `clearAll()` on logout | **FIXED in Phase 05:** `ensureConnected()` on resume (stops tearing down healthy WS!) |
| `tracking:<userId>` | Broadcast (private) | `ReceiverDashboardController` | `_cleanupTrackingChannel()` in `onClose()` | Basic (Supabase WS) |
| `device_status_<receiverId>` | Postgres Changes | `CaregiverDashboardController` | Removed in `onClose()` | **Missing** (`R-20`) |
| `mood_<receiverId>` | Postgres Changes | `CaregiverDashboardController` | Removed in `onClose()` | **Yes** (`3s` generation-guarded timer, paused in BG in Phase 05) |
| `vitals_<receiverId>` | Postgres Changes | `CaregiverDashboardController` | Removed in `onClose()` | **Missing** (`R-20`) — *and `health_vitals` has 0 writers in `lib/`!* |
| `steps_<receiverId>` | Postgres Changes | `CaregiverDashboardController` | Removed in `onClose()` | **Missing** (`R-20`) |
| `sos_<receiverId>` | Postgres Changes | `CaregiverDashboardController` | Removed in `onClose()` | **Missing** (`R-20`) — **highest priority** |
| `chat:<chatId>` | Postgres Changes | `ChatController` | Unsubscribed on tab leave (`ever()`), `onClose()`, and logout | Reloads + re-subscribes on tab return |

**Total simultaneous channels per active caregiver pair:** **6** (`tracking`, `device_status`, `mood`, `vitals`, `steps`, `sos`) + `chat:<chatId>` when Chat tab is open (`7` max).

---

## 3. Caching, Pagination, Timeouts & Payload Audit

| Table / Endpoint | Strategy | Pagination / Bound | Cache / TTL | Timeout | Findings |
|---|---|---|---|---|---|
| `tasks` | `TaskRepository.getTasks()` | `pageSize = 200`, `.range()`, filtered `OR` | SWR `5 min` (`CacheService`) | `15 s` | Good; composite index `(receiver_id, datetime)` unverified in live DB |
| `events` | `EventRepository.getEvents()` | `pageSize = 200`, `.range()`, `-30d..+10y` window | SWR `5 min` | `15 s` | Good; consider tightening upper window (`+365d` vs `+10y`) |
| `messages` | `ChatController._loadMessages()` / `loadMoreMessages()` | Cursor-based, `pageSize = 50` | Failed-send outbox persisted | `15 s` | Excellent; verify index `(chat_id, created_at DESC)` |
| `user_locations` | `AdaptiveLocationPolicy` upsert / `fetchLatestLocation()` | `limit(1)` | Dirty + `50m` displacement + `2m` cooldown + `15m` backup | `10–15 s` | `LocationController._pollTimer` still polls every `120 s` on Location tab despite WS |
| `health_vitals` | **3 separate parallel queries** (`heart_rate`, `oxygen`, `fall_detected`) | `limit(1)` × 3 | Cached in `CacheService` | `15 s` | **Wasteful (`R-13`):** 0 writers exist in `lib/` |
| `steps_data` | `ReceiverDashboardController` foreground `20m` sync | `limit(1)` / upsert by `(user_id, date)` | Skips unchanged `(date, steps)` | `10 s` | Good |
| `mood_tracking` | Latest row `.limit(1)` | `limit(1)` | None | `10–15 s` | Good |
| `fcm_token` | `NotificationService.syncFcmToken()` | Single row update | Session + disk dedup | **`10 s` (verified)** | **Non-blocking** on cold start (no longer awaits before `runApp()`) |
| `app_config` | `AppUpdateService.checkAndPromptIfNeeded()` | `.eq('id','android').maybeSingle()` | None | **`3 s` (Phase 05)** | Runs concurrently with `300 ms` splash hold; fails open offline |
| `send-fcm` Edge Function | `FcmService` | Per-recipient | None | `15 s` (Phase 02) | Offline SOS failure not queued (`ARCH-04`) |

---

## 4. Severity-Classified Network Findings

| ID | Severity | Finding | Status |
|---|---|---|---|
| **NET-01** | **High** | **`sosChannel`, `stepsChannel`, `vitalsChannel`, and `deviceStatusChannel` lack reconnect timers (`R-20`)**. Only `moodChannel` re-subscribes on `channelError`/`timedOut`/`closed`. | **Open** — mirror `moodChannel`'s generation-guarded reconnect on `sosChannel` first (and `deviceStatusChannel`). |
| **NET-02** | **High** | **Failed `sos_alerts` inserts / SOS FCM pushes have no offline retry outbox (`ARCH-04`)**. | **Open** — preserve direct `112` prompt and add durable offline retry queue. |
| **NET-03** | **Medium** | **3 dead `health_vitals` queries + 1 dead Realtime channel per caregiver load/refresh (`R-13`)** until a wearable producer exists. | **Open** — gate behind feature flag until wearable ingestion is live. |
| **NET-04** | **Medium** | **`LocationRealtimeManager.reconnectAll()` on every resume** tore down and re-subscribed healthy `tracking:<id>` WebSockets. | **FIXED in Phase 05** (switched to `ensureConnected()` + `3 s` cooldown on `CaregiverDashboardController.onAppResumed()`). |
| **NET-05** | **Medium** | **`LocationController._pollTimer` (120 s)** polls `user_locations` continuously on Location tab even when WS broadcast is healthy; also calls `fetchLocation()` immediately on every tab switch to Location. | **Open** — consider `60 s` fetch-on-tab cooldown & pausing polling while WS reports `subscribed`. |
| **NET-06** | **Medium** | **Duplicate task load triggers (`ARCH-05`)**: `MainScaffold`, `CaregiverDashboard.initState`, `CaregiverDashboardController.loadReceiver`, and `TaskSection.build` all invoke `loadTasksForReceiver()`. Protected by 5-min SWR cache after first completion, but concurrent cold-start calls can still race before cache warms. | **Open** — add in-flight dedup map or single owner. |
| **NET-07** | **Low** | `ReceiverDashboardController` still broadcasts `tracking:<id>` even when no caregiver is viewing the map (affects Supabase Realtime message cost at 1k–10k pairs; see prior `qa/07_performance.md` cost model). | **Open (Scale/Cost)** |
| **NET-08** | **Low** | `EventRepository.getEvents()` uses `now.year + 10` upper window (`+10 years`); tightening to `+365 days` bounds payloads for long-running accounts. | **Open** |
| **NET-09** | **Low** | Missing `EXPLAIN (ANALYZE, BUFFERS)` verification for 100k rows on live/staging DB (`tasks`, `events`, `messages`, `sos_alerts`, `geofences`). | **Blocked (requires staging DB confirmation)** |
