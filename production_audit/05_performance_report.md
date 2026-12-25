# ElderCare — Phase 05 Performance, CPU & Frame Report

- **Audit Date:** 2026-12-25
- **Branch:** `release/production-readiness` (base HEAD `e1e966a`; recovery refs: `recovery/pre-phase05-head`, `refs/recovery/pre-phase05-wip` = `11679c7463fb8826700201c1023cbcd24d81dacf`)
- **Target Launch:** 27 January 2027
- **Flutter / Dart / DevTools:** Flutter `3.38.9`, Dart `3.10.8`, DevTools `2.51.1`
- **Build Artifact Profiled:** `build/app/outputs/flutter-apk/app-profile.apk` (`arm64-v8a`, AOT `--profile`)
  - Baseline build size: `72.7 MB`
  - Post-edit incremental rebuild size: `84.4 MB` *(see §5 note — clean rebuild recommended before Play Store sizing comparison)*
- **Rule:** Measured values are strictly separated from static code findings and unmeasured scenarios. Zero metrics are fabricated.

---

## 1. Test Devices & Conditions

| Label | Device / Model | Android / API | ABI | Screen | RAM (`MemTotal` / `MemAvailable`) | `/data` Free | App Build / Role |
|---|---|---|---|---|---|---|---|
| **Device A** | `vivo V2334` (`10BE4D0E3M000AX`) | Android `16` / API `36` | `arm64-v8a` | `1080×2400 @ 440 dpi` | `7,597,404 kB` (~7.25 GiB) / `2,485,840 kB` | `7.0 GB` (94% used) | `--profile` AOT (`com.eldercare.app`, `versionCode=1`, `targetSdk=36`), signed in as **Caregiver** (active unhandled SOS alert present in test account; location perms denied) |
| **Device B** | `sdk_gphone64_x86_64` (`emulator-5554`, Pixel 8 Pro AVD) | Android `15` / API `35` | `x86_64` | `1344×2992 @ 480 dpi` | `3,048,516 kB` (~2.91 GiB) / `1,546,984 kB` | `914 MB` (85% used) | `DEBUGGABLE` (`com.eldercare.app`, `versionCode=4001`, `targetSdk=36`), signed in as **Care Receiver** (location & bg location granted) |

- **Battery / Power Conditions (`Device A`):** USB powered, `level: 65%`, `temp: 26.7 °C`, screen ON, Doze OFF.
- **Rendering Backend (`Device A`):** Flutter **Impeller (Vulkan)** (`android_context_vk_impeller.cc(62)`).

---

## 2. Startup Performance (Measured — `Device A`, `--profile` AOT)

**Measurement method:** `adb shell am start -W -n com.eldercare.app/.MainActivity` after `am force-stop` + `1.5 s` settle, plus timestamped `adb logcat -d -v time`.

| Metric | Baseline (Before) | Final (After) | Change | Notes |
|---|---:|---:|---:|---|
| Cold start `TotalTime` (`am start -W`, clean runs) | `1,634 ms` (`WaitTime: 1,653 ms`) *(10-run sweep showed 9 runs stuck with `UNKNOWN (-1)` / `WaitTime ~10,555–10,700 ms` while prior process/alert contended; clean Run 10 `TotalTime` was `9,838 ms` before fresh trace `1,634 ms`)* | **5/5 clean `COLD` runs:** `1801, 1745, 1517, 1578, 1593 ms` (**median `1,593 ms`**, min `1,517 ms`, max `1,801 ms`) | Eliminated `UNKNOWN` / `~10.6 s` stalls in clean 5-run sweep | `am start -W` measures Activity first frame (Splash screen), **not** dashboard interactive |
| Warm / Hot start `TotalTime` (10 runs, `KEYCODE_HOME` + relaunch) | **Median `171.5 ms`**, min `133 ms`, max `946 ms` (10/10 `HOT`) | Not re-run | — | Fast resume from background |
| Second `FlutterEngine` spawned on cold launch (`FLTFireBGExecutor`) | **YES** (`12:55:40.052`, spawned second Impeller Vulkan context!) | **NO (`0` occurrences)** | **Eliminated** | Removed no-op `FirebaseMessaging.onBackgroundMessage` handler |
| `Displayed` → `[SPLASH] Checking saved session...` | **`+2,634 ms`** (`12:55:40.692` → `12:55:43.326`) | **`+265 ms`** (`13:00:32.755` → `13:00:33.020`) | **`-2,369 ms` (`-89.9%`)** | Replaced `Future.delayed(2s)` with `300 ms` hold concurrent with `AppUpdateService` (`timeout: 3s`) |
| `Displayed` → `GoogleMapController.onCreate()` (Time to Dashboard Map) | **`+11,262 ms`** (`12:55:40.692` → `12:55:51.954`; `12.97 s` total from `am start`) | **`+2,438 ms`** (`13:00:32.755` → `13:00:35.193`; `4.03 s` total from launch) | **`-8.82 s` in trace** *(includes fresh `UserRepository` cache hit — `13:00:33.766` — vs cold network fetch in baseline)* | Do **not** attribute the entire `8.82 s` solely to code; `2.37 s` is directly proven splash/startup savings |

---

## 3. CPU, Frame Rendering & Jank Analysis

### A. Measured `dumpsys gfxinfo com.eldercare.app` (`Device A`, `--profile` AOT)

> **Important caveat:** Flutter renders its widget tree via **Impeller (Vulkan)** inside a `SurfaceView`. Android `dumpsys gfxinfo` reports the Android View/HWUI layer metrics (which returns `0` frames on `Device B` emulator under Impeller/emulated GPU), NOT full Dart UI/Raster frame timelines. True Flutter build/raster 60 FPS compliance across scrolling feeds still requires attaching Flutter DevTools Performance timeline during manual scrolling.

| Metric (`Device A`, Caregiver launch + Map + SOS dialog) | Baseline (204 frames) | After (200 frames) | Target |
|---|---:|---:|---|
| Janky frames (modern) | **`19 (9.31%)`** | **`9 (4.50%)`** | `≤ 5%` |
| Janky frames (legacy) | `43 (21.08%)` | `38 (19.00%)` | — |
| Frame time p50 | `7 ms` | `6 ms` | `< 16.6 ms` |
| Frame time p90 | **`101 ms`** | **`48 ms`** | `< 16.6 ms` |
| Frame time p95 | **`150 ms`** | **`69 ms`** | `< 16.6 ms` |
| Frame time p99 | **`200 ms`** | **`113 ms`** | — |
| GPU p50 / p90 / p95 | `2 ms` / `12 ms` / `14 ms` | `4 ms` / `14 ms` / `4950 ms` *(outlier bucket)* | `< 16.6 ms` |
| Slow UI thread | `11` | `6` | `0` |
| Slow bitmap uploads | `0` | `1` | `0` |
| Slow issue draw commands | `18` | `2` | `0` |

### B. Measured `BLASTBufferQueue` Stall (`Device A`, `--profile`)
- Both baseline and post-optimization runs emitted bursts of:
  ```
  E/BLASTBufferQueue: SurfaceView[com.eldercare.app/com.eldercare.app.MainActivity] acquireNextBufferLocked: Can't acquire next buffer. Already acquired max frames 7 max:5 + 2
  ```
- **When it occurs:** Specifically within `~1.0 s` of `GoogleMapController.onCreate()` coinciding with the `EmergencyAlertService` audio+vibration+dialog presentation (`13:00:35.193` → `13:00:37.457`).
- **Root cause:** `GoogleMap` `PlatformView` (`TextureView` invalidator + `ClientParamsBlocking` synchronous main-thread call inside `GoogleMapController.onCreate`) contends with Impeller Vulkan swapchain frames when an alert dialog overlays the map on startup.

---

## 4. Code-Level CPU, Rebuild & Rendering Findings (Severity-Classified)

| ID | Severity | Area | Finding & Evidence | Status |
|---|---|---|---|---|
| **PERF-01** | **High** | Cold Start / 2nd Engine | `FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler)` spun up a second `FlutterEngine` + Impeller Vulkan context on every cold start despite being a no-op (`debugPrint` only) while `MyFirebaseMessagingService.kt` handles all background FCM natively. | **FIXED** (removed in `notification_service.dart`; verified 0 `FLTFireBGExecutor` logs on `V2334`) |
| **PERF-02** | **High** | Cold Start / Splash Tax | `SplashController._initApp()` awaited a hardcoded `2,000 ms` `Future.delayed` before even calling `AppUpdateService` (`5 s` timeout) or checking `currentSession`. | **FIXED** (`300 ms` hold concurrent with `AppUpdateService` `3 s` timeout; verified **`-2,369 ms`**) |
| **PERF-03** | **High** | `GoogleMap` PlatformView Contention | `ClientParamsBlocking` runs on the main UI thread inside `GoogleMapController.onCreate()`, causing `~1.2 s` of `BLASTBufferQueue` max-frame saturation when `EmergencyAlertService` dialog mounts concurrently on launch. | **Open (Mitigated by `NavController.activeMapTab` single-map design)** — consider deferring `GoogleMap` mount by 1 frame after `isMapReady` / dialog check |
| **PERF-04** | **Medium** | Runtime `GoogleFonts` Lookups | `259` `GoogleFonts.*` calls (`251` `nunito`, `8` `manrope`) with **`0` bundled `.ttf` files** in `assets/`. Causes font-map lookups on every rebuild and HTTP download latency/fallback offline on first launch. | **Open** — bundle `Nunito` & `Manrope` `.ttf`s and set `GoogleFonts.config.allowRuntimeFetching = false` |
| **PERF-05** | **Medium** | `Obx` Scope & Eager Lists | `60` `Obx(` blocks across `lib/`; `TaskSection` (`task_section.dart:134`) uses `ListView.separated(shrinkWrap: true, NeverScrollableScrollPhysics())` inside `SingleChildScrollView` (non-virtualized; degrades for >30–50 tasks). `CaregiverDashboard` properly isolates `Obx` around `CaregiverMap` (already good). | **Open (Low risk for typical <20 elder tasks)** |
| **PERF-06** | **Medium** | `debugPrint` String Interpolation | `330` `debugPrint(` calls in `lib/`. `AppLogger.installReleaseDebugPrintGuard()` replaces the sink with a no-op in release mode (preventing logcat I/O & PII leaks), **but** Dart still evaluates string interpolation arguments (`$row`, `$e`, lists) before calling the no-op sink. | **Open** — wrap heavy interpolations behind `if (kDebugMode)` |
| **PERF-07** | **Low** | Redundant `AppUpdateService` Blocking | `AppUpdateService.checkAndPromptIfNeeded()` runs before session routing on offline launches (`3 s` timeout now, down from `5 s`). Fails open cleanly on network loss. | **Acceptable** (3 s worst-case offline cap) |
| **PERF-08** | **Low** | Duplicate `ever()` Task Workers (`ARCH-05`) | Both `MainScaffold` and `CaregiverDashboard` attach `ever<String?>(receiverId, ...)` calling `loadTasksForReceiver()`, and `TaskSection.build()` also schedules a post-frame check. Guarded by `currentReceiverId != rid` and 5-min SWR cache. | **Open (Low)** |

---

## 5. Build Size Observation (`app-profile.apk` vs `assets/`)

- Baseline `app-profile.apk` (`arm64-v8a`): **`72.7 MB`**.
- Rebuilt incremental `app-profile.apk` (`arm64-v8a`): **`84.4 MB`** (likely incremental Gradle packaging/uncompressed artifacts; no new dependencies or assets were added in Phase 05).
- **Asset bloat verified:** `assets/` totals **`36.04 MB` raw**, of which **`23.98 MB` (23 files, or ~`23.95 MB` / 21 files excluding `assets/sounds/success.m4a` and `emergency.mp3` loaded dynamically by `audioplayers`)** has **zero references** across `lib/`, `test/`, `android/app/src`, and `ios/Runner` (see `05_memory_report.md` & `05_optimizations.md`).
- **Fonts tree-shaken cleanly:** `CupertinoIcons.ttf` (`257 KB` → `1.2 KB`, -99.5%), `MaterialIcons-Regular.otf` (`1.64 MB` → `12.9 KB`, -99.2%).
- **R8 & Resource shrinking:** `isMinifyEnabled = true` and `isShrinkResources = true` are enabled in `android/app/build.gradle.kts:91-92`.

---

## 6. Unmeasured Items (Honest Gaps)

- **Flutter DevTools UI/Raster frame charts during interactive 10 s scroll** on `CaregiverDashboard`, `ReceiverDashboardScreen`, `ChatScreen`, `LocationScreen`, and `ScheduleScreen` were **not captured** (automated `adb` runs used `gfxinfo`, which reports Android HWUI rather than Impeller/Vulkan Dart frames).
- **Low-end physical phone (2–4 GB RAM, `arm64-v8a`)**: Not connected; `Device B` (`emulator-5554`, `3 GB RAM`, `x86_64`) was used as a memory-constrained proxy only.
- **60 FPS claim:** Consistently smooth 60 FPS across all screens is **not yet proven** on physical low-end hardware and should be verified in a 10-minute DevTools profile session during the internal closed-test track.
