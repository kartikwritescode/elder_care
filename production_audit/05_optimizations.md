# ElderCare — Phase 05 Optimizations & Verification Log

- **Audit Date:** 2026-12-25
- **Branch:** `release/production-readiness`
- **Recovery Point (created before Phase 05 edits):**
  - Branch `recovery/pre-phase05-head` → `e1e966a`
  - Ref `refs/recovery/pre-phase05-wip` → `11679c7463fb8826700201c1023cbcd24d81dacf` *(tracked WIP preserved intact)*
- **Global Rules Honored:** Existing UI/design preserved verbatim; GetX remains exclusive state management; zero destructive DB ops; zero user data/configs/migrations deleted; no secrets printed.

---

## 1. Applied Optimizations (Minimal & Evidence-Based)

| # | File(s) Modified | Change Made | Evidence / Bottleneck Addressed | Measured / Verified Impact |
|---:|---|---|---|---|
| **1** | [notification_service.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/core/services/notification_service.dart) | Removed no-op `FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler)`. (`MyFirebaseMessagingService.kt` handles all background/terminated FCM payloads natively.) | Cold-start logcat showed `FLTFireBGExecutor` spinning up a **second `FlutterEngine` + Impeller Vulkan context** on every launch (`12:55:40.052`). | **Verified on `vivo V2334`:** `0` `FLTFireBGExecutor` / second-engine logs on cold launch! |
| **2** | [splash_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/splash/controllers/splash_controller.dart), [app_update_service.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/core/services/app_update_service.dart) | Replaced fixed `Future.delayed(const Duration(seconds: 2))` with a `300 ms` hold run **concurrently** via `Future.wait` with `AppUpdateService.checkAndPromptIfNeeded()`, and lowered `app_config` timeout from `5 s` → `3 s`. | Logcat showed **`+2,634 ms`** delay between `Displayed` (`12:55:40.692`) and `[SPLASH] Checking saved session...` (`12:55:43.326`). | **Verified on `vivo V2334`:** `Displayed` → `[SPLASH]` dropped from **`+2,634 ms` → `+265 ms` (`-2,369 ms` / `-89.9%`)**! Clean 5/5 `COLD` launches (`1,517–1,801 ms`, median `1,593 ms`). |
| **3** | [app_lifecycle_handler.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/core/app_lifecycle_handler.dart), [caregiver_dashboard_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/caregiver/controllers/caregiver_dashboard_controller.dart) | Changed `LocationRealtimeManager.instance.reconnectAll()` → `ensureConnected()` on resume; added `CaregiverDashboardController.onAppBackgrounded()` (cancels `_vitalsFreshnessTimer` & `_moodReconnectTimer` in BG) + `3 s` resume cooldown (matching `ReceiverDashboardController`). | Healthy `tracking:<id>` WebSockets were torn down and re-subscribed on every resume; 1-min freshness timer ticked continuously in BG. | **Verified statically + regression tests:** Eliminates unnecessary WS teardown & background timer wakes without touching SOS/alarms. |
| **4** | [chat_screen.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/chat/views/chat_screen.dart) | Added `cacheWidth: 720` to `Image.asset('assets/images/chat_bgg.png', fit: BoxFit.cover)`. | `chat_bgg.png` (`1536×2752`, `5.28 MB` disk → `16.12 MB` decoded ARGB) drove a **`+56.1 MB` PSS spike** on first visit to Chat on `emulator-5554`. | **Calculated decoded ARGB RAM:** `16.12 MB` → **`3.54 MB` (`-78%`)** at `opacity: 0.3` (visually indistinguishable). |
| **5** | [forgotpassemail_screen.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/auth/views/forgotpassemail_screen.dart), [new_password_screen.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/auth/views/new_password_screen.dart), [role_selection_screen.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/auth/views/role_selection_screen.dart), [care_link_screen.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/caregiver/views/care_link_screen.dart) | Wrapped `AssetImage("assets/images/role2.png")` in `ResizeImage(..., width: 720)`. | `role2.png` (`1536×2752`, `4.97 MB` disk → `16.12 MB` decoded ARGB) rendered at only `opacity: 0.08–0.12`. | **Calculated decoded ARGB RAM:** `16.12 MB` → **`3.54 MB` (`-78%`)** per auth/link screen. |

> **Verified already fixed in earlier/parallel Phase 02 commits (no duplicate edit needed):**
> - `NotificationService.init()` now calls `unawaited(syncFcmToken())` with `10 s` timeouts (never blocks `runApp()`).
> - `AuthController.fetchRoleAndNavigate()` captures `prevUid` before updating `user.value` (`R-18`).
> - `NavController.activeMapTab` limits active `GoogleMap` surfaces to at most **1**.
> - `isMinifyEnabled = true` and `isShrinkResources = true` enabled in `android/app/build.gradle.kts`.
> - `AppLogger.installReleaseDebugPrintGuard()` silences release `debugPrint()` output.

---

## 2. Regression Verification Results

| Check | Result | Details |
|---|---|---|
| `flutter analyze --no-fatal-infos` | **PASS** | **0 errors, 0 warnings**, `6` pre-existing `info` hints (`26.5 s`) |
| `flutter test` | **PASS** | **`217 / 217` tests passed** (`15 s`) — includes SOS, alarms, notifications, realtime lifecycle, accessibility, profile/invite, and Phase 02/04 tests |
| `flutter build apk --profile --target-platform android-arm64` | **PASS** | Built `build/app/outputs/flutter-apk/app-profile.apk` (`84.4 MB` incremental; `61.1 s`) |
| `vivo V2334` live cold-start re-test | **PASS** | `5/5` clean `COLD` launches (`1,517–1,801 ms`), `0` `FLTFireBGExecutor` logs, `Displayed → [SPLASH]` **`-2,369 ms`**, `gfxinfo` jank `9.31% → 4.50%`, `p95` `150 ms → 69 ms` |

---

## 3. Highest-Impact Recommended Next Optimizations (Not Applied in Phase 05 — Awaiting Approval)

1. **Prune 21 unused non-audio files in `assets/` (~`23.95 MB` raw!)** *(KEEP `assets/sounds/success.m4a` and `assets/sounds/emergency.mp3`!)*:
   - Largest: `assets/images/schedule.png` (`7.03 MB`), `task4.png` (`5.99 MB`), `task2.png` (`4.86 MB`), `assets/auth/bgg.png` (`2.77 MB`), `assets/auth/bgbg.png` (`1.11 MB`), `map.png` (`0.94 MB`), `map2.png` (`0.88 MB`), `img.png` (`0.23 MB`).
   - Also convert kept `chat_bgg.png` (`5.41 MB`) & `role2.png` (`5.09 MB`) to WebP (`1080px` wide) → cuts **~`30 MB`** from Play Store download!
2. **Wire `HeartbeatWorker.schedulePeriodic()` (`R-12`, High)** once receiver configures auth context with active tracking consent, so killed-app battery/location heartbeats and offline geofence flushes actually execute.
3. **Add generation-guarded reconnect timer to `sosChannel` (and `deviceStatusChannel`) (`R-20`, High)** mirroring `moodChannel`.
4. **Bundle `Nunito` & `Manrope` `.ttf` fonts locally** and set `GoogleFonts.config.allowRuntimeFetching = false` to eliminate offline font fallback and runtime map lookups (`259` calls).
5. **Defer `GoogleMap` creation by 1 frame / after active SOS dialog check** to reduce `BLASTBufferQueue` saturation spikes on startup when an unhandled SOS alert is present.
6. **Prune unused `pubspec.yaml` dependencies** (`country_code_picker`, `font_awesome_flutter`, `cupertino_icons`, `fl_chart`, `syncfusion_flutter_gauges`, `supabase`, etc.) and move `flutter_launcher_icons` to `dev_dependencies`.
7. **Gate `health_vitals` 3 queries + channel (`R-13`)** behind a feature flag until a wearable/Health Connect producer exists.
8. **Fix `TaskSection` `shrinkWrap: true`** (convert to `SliverList`) if users commonly accumulate >30–50 active tasks.
9. **Wrap heavy `debugPrint()` string interpolations in `if (kDebugMode)`** (`330` calls).
10. **Clean rebuild & verify `flutter build appbundle --release --analyze-size`** once release signing keystore & `env/prod.json` are ready.

---

## 4. Phase 05 Go / No-Go Summary (Performance & Reliability Only)

- **Android 15–16 Performance:** **Good after Phase 05 fixes** — fast cold launch to Splash (`~1.59 s` median), splash-to-session cut by `2.37 s`, redundant background FlutterEngine eliminated, no navigation memory leak across 10 tab loops.
- **Key Remaining Risks Before Launch (27 Jan 2027):**
  1. `R-12`: `HeartbeatWorker.schedulePeriodic()` never scheduled (killed-app heartbeat dead).
  2. `R-20`: `sosChannel` lacks automatic reconnect timer.
  3. `R-05`: `SCHEDULE_EXACT_ALARM` default-deny on Android 14–16 (verified on `emulator-5554`).
  4. `~23.95 MB` unused assets + `10.5 MB` oversized PNG wallpapers inflating download size.
  5. Unverified on physical low-RAM (2–4 GB `arm64`) Android 10–13 devices and missing 8-hour unplugged battery drain run (sharing ON vs OFF).
  6. Unverified `DevTools` interactive scroll frame timelines (Impeller/Vulkan) and live 5× login/logout heap diff.
