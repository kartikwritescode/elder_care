# ElderCare — Phase 5: Performance & Reliability Audit

> **Date:** 2026-12-25  
> **Device Measured:** `vivo V2334` (`10BE4D0E3M000AX`, Android 16 / API 36, `com.eldercare.app` `versionCode=1`)  
> **Method:** Real `adb` measurements (`am start -W`, `dumpsys meminfo`, `dumpsys gfxinfo`, `dumpsys activity exit-info`) + static asset/timer/channel audit.

---

## 1. Live Device Measurements (`vivo V2334`, API 36)

| Metric | Measured Value | Target / Assessment |
|---|---|---|
| Cold Start `TotalTime` (`LaunchState: COLD`) | **`1,488 ms`** (`WaitTime: 1,509 ms`) | **GOOD** (< 2.0 s) — Phase 05 concurrent splash + `unawaited(syncFcmToken())` + removed redundant `FLTFireBGExecutor` all active |
| Memory `TOTAL PSS` (3 s post-launch) | **`292.8 MB`** (`292,780 KB`) | **MODERATE** — typical for Impeller/Flutter + Firebase + Maps plugins; verify on 3–4 GB RAM phones |
| Memory `TOTAL RSS` | **`399.3 MB`** (`399,312 KB`) | Note: `Graphics` = `115.3 MB`, `Native Heap` = `31.9 MB`, `Java Heap` = `17.9 MB`, `Swap PSS` = `2.3 MB` |
| Launch `gfxinfo` Sample | **`6` frames**, **`0` janky (`0.00%`)**, p50/p90/p95/p99 = **`15 ms`** | **GOOD** (launch sample only — sustained scroll timelines NOT benchmarked) |
| Crash / ANR History (`exit-info`) | **`0` crashes / `0` ANRs** | All recent exits are `reason=10 (USER REQUESTED / FORCE STOP)` |

---

## 2. Verified Active Optimizations (Already Present in Current Tree)

1. Removed redundant `FirebaseMessaging.onBackgroundMessage` no-op handler (eliminated second `FlutterEngine` + Vulkan context on launch).
2. `NotificationService.init()` runs `unawaited(syncFcmToken())` with 10s timeouts (never blocks `runApp()`).
3. `SplashController` runs 300ms hold concurrently with `AppUpdateService.checkAndPromptIfNeeded()` (3s timeout).
4. `AppLifecycleHandler` calls `ensureConnected()` instead of tearing down healthy WebSockets; `CaregiverDashboardController.onAppBackgrounded()` cancels freshness/reconnect timers in background.
5. `chat_bgg.png` (`cacheWidth: 720`) and `role2.png` (`ResizeImage(width: 720)`) cut decoded ARGB bitmap RAM by ~78%.
6. `NavController.activeMapTab` limits active `GoogleMap` surfaces to at most **1**.
7. `AppLogger.installReleaseDebugPrintGuard()` silences release Dart `debugPrint()`.

---

## 3. Observed Bottlenecks & Reliability Gaps

1. **Asset bloat (`EC-034`, Low/Medium download size):** Top 10 raw image assets total **`34.14 MB`**:
   - `assets/images/schedule.png` — `6.87 MB`
   - `assets/images/task4.png` — `5.85 MB`
   - `assets/images/chat_bgg.png` — `5.28 MB`
   - `assets/images/role2.png` — `4.97 MB`
   - `assets/images/task2.png` — `4.75 MB`
   - `assets/auth/bgg.png` — `2.70 MB`
   - `assets/auth/bgbg.png` — `1.08 MB`
   - `assets/images/map.png` — `0.92 MB`
   - `assets/auth/login_bg.png` — `0.86 MB`
   - `assets/images/map2.png` — `0.86 MB`
   *(Keep `assets/sounds/*` intact! Defer pruning/WebP conversion until after RC or with explicit approval.)*
2. **Missing `sosChannel` automatic reconnect timer (`EC-023`, Medium):** `CaregiverDashboardController` logs `channelError`/`timedOut` on `sos_<receiverId>` but does NOT schedule a generation-guarded reconnect timer (unlike `moodChannel`).
3. **Dead `HeartbeatWorker.schedulePeriodic()` (`EC-013`, High):** Killed-app periodic heartbeat and offline geofence queue flush never run.
4. **Release AAB size:** Prior `app-release.aab` was `160.7 MB` largely due to `ndk.debugSymbolLevel = "FULL"` (Play strips symbols before delivery to users) plus unused image assets.
5. **Unmeasured scenarios (explicitly NOT fabricated):**
   - Low-RAM (3–4 GB) physical Android 10–13 devices.
   - 8-hour unplugged battery drain test (location sharing ON vs OFF).
   - Sustained scroll jank / DevTools frame timeline across 50+ tasks & chat messages.
   - 5× login/logout heap growth leak test.
   - 500-pair backend staging load test.
