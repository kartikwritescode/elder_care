# ElderCare — Phase 05 Memory Audit Report

- **Audit Date:** 2026-12-25
- **Branch:** `release/production-readiness`
- **Target Launch:** 27 January 2027
- **Measurement Method:** `adb shell dumpsys meminfo com.eldercare.app` (PSS, RSS, SwapPss, Native Heap, Dalvik Heap, EGL mtrack, GL mtrack) + deterministic PNG header ARGB calculation + static lifecycle/timer/stream/channel audit.

---

## 1. Measured Memory Snapshots

### A. `vivo V2334` — Android 16 (API 36), 7.6 GB RAM, `--profile` AOT (Caregiver + Active `GoogleMap` + Unhandled SOS Alert)

| Snapshot | Total PSS | Total RSS | SwapPss | Native Heap (PSS / Alloc) | Dalvik Heap (PSS) | Java Heap (PSS) | EGL mtrack | GL mtrack | Graphics Total |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **Baseline (settled, PID `9861`)** | **`490,528 KB`** (`479.0 MB`) | `612,444 KB` | `219 KB` | `80,535 KB` / `104,441 KB` | `24,457 KB` | `34,680 KB` | `197,520 KB` | `9,032 KB` | **`206,552 KB`** |
| **Baseline (post-idle before force-stop, PID `10634`?)** | **`473,124 KB`** (`462.0 MB`) | `600,748 KB` | `218 KB` | `72,746 KB` / `94,827 KB` | `19,091 KB` | `29,200 KB` | `197,520 KB` | `9,032 KB` | **`206,552 KB`** |
| **After optimizations (`t = +6 s` right after `GoogleMap` + SOS mount, PID `14752`)** | **`624,185 KB`** (`609.6 MB`) | `746,408 KB` | `132 KB` | `82,826 KB` / `113,453 KB` | `30,730 KB` | `37,268 KB` | `255,444 KB` | **`77,520 KB`** | **`332,964 KB`** |

> **Honest comparison note:** The `t = +6 s` post-optimization snapshot was taken immediately during initial `GoogleMap` `TextureView` creation and `BLASTBufferQueue` burst (`GL mtrack: 77.5 MB` transient staging vs `9.0 MB` settled). Because the two snapshots were not taken at identical settled intervals, **no net PSS reduction is claimed on `Device A`**; a settled 60-second comparative capture (without an active unhandled SOS alert ringing) is required to isolate the steady-state PSS delta of removing `FLTFireBGExecutor`.

### B. `emulator-5554` — Android 15 (API 35), 3.0 GB RAM, `DEBUGGABLE` Build (Care Receiver — Multi-Tab Navigation Stress Test)

**Method:** Baseline on Home → tap Chat (wait 3 s) → tap Schedule (wait 2 s) → tap Profile (wait 2 s) → 5 rapid loops (`Home → Chat → Schedule → Profile`, 400 ms/tab) → 5 more rapid loops → return to Home (wait 2 s).

| Step | Total PSS | Total RSS | SwapPss | Native Heap (PSS / Alloc) | Delta vs Baseline PSS |
|---|---:|---:|---:|---:|---:|
| **Baseline (Home, before visiting other tabs)** | `474,118 KB` (`463.0 MB`) | `634,920 KB` | `20,070 KB` | `64,639 KB` / `76,102 KB` | `—` |
| **After Chat (1st visit — `chat_bgg.png`)** | **`531,558 KB`** (`519.1 MB`) | `692,344 KB` | `20,070 KB` | `69,963 KB` / `77,835 KB` | **`+57,440 KB` (`+56.1 MB`)** |
| **After Schedule** | `494,278 KB` (`482.7 MB`) | `655,092 KB` | `20,070 KB` | `75,487 KB` / `76,870 KB` | `+20,160 KB` (`+19.7 MB`) |
| **After Profile (`login_bg.png`)** | `487,048 KB` (`475.6 MB`) | `647,880 KB` | `20,070 KB` | `66,743 KB` / `76,837 KB` | `+12,930 KB` (`+12.6 MB`) |
| **After 5 rapid nav loops** | `489,078 KB` (`477.6 MB`) | `649,996 KB` | `20,070 KB` | `71,399 KB` / `76,845 KB` | `+14,960 KB` (`+14.6 MB`) |
| **After 10 rapid nav loops (back on Home)** | `480,044 KB` (`468.8 MB`) | `640,996 KB` | `20,066 KB` | `67,063 KB` / `76,640 KB` | **`+5,926 KB` (`+5.8 MB`)** (`-9.0 MB` vs loop 5) |

**Key conclusions from Device B stress test:**
1. **No runaway leak across 10 tab-navigation loops** (`489.1 MB` after loop 5 → `480.0 MB` after loop 10, settling near `+5.8 MB` vs cold Home because lazy tabs are now retained in `IndexedStack`).
2. **Low-RAM pressure warning:** On a `3 GB` device running `DEBUGGABLE`, ElderCare already consumes `~463–519 MB` PSS with **`~20 MB` swapped out (`SwapPss`)** before any user messages or images load. Note that `DEBUGGABLE` inflates ART/VM memory vs release AOT, so re-measuring with a `--profile` / `--release` `x86_64` or `3 GB` physical phone is essential.
3. **First-visit Chat spike (`+56.1 MB` PSS)** directly corresponds to unbounded decoding of `assets/images/chat_bgg.png` (`1536×2752` PNG = `16.12 MB` ARGB bitmap + GPU texture staging).

---

## 2. Image Decoding & Asset Cache Audit

Measured deterministically from PNG headers (`width × height × 4 bytes` ARGB):

| Asset | Dimensions | Disk Size | Unbounded ARGB RAM | Used Where | Phase 05 Action |
|---|---|---:|---:|---|---|
| `assets/images/chat_bgg.png` | `1536×2752` | `5,409.5 KB` | **`16.12 MB`** | `chat_screen.dart:413` (`opacity: 0.3`) | **FIXED:** Added `cacheWidth: 720` → **`~3.54 MB` (-78% decoded RAM)** |
| `assets/images/role2.png` | `1536×2752` | `5,089.4 KB` | **`16.12 MB`** | 4 auth/link screens (`opacity: 0.08–0.12`) | **FIXED:** Wrapped in `ResizeImage(..., width: 720)` → **`~3.54 MB` (-78% decoded RAM)** |
| `assets/auth/login_bg.png` | `702×1248` | `884.5 KB` | `3.34 MB` | 5 screens (`login_screen`, `care_id_display`, `carereciever_dashboard`, `help_support`, `profile`) | Open (minor; consider `ResizeImage` or WebP conversion) |
| `assets/images/schedule.png` | `1536×2752` | `7,032.1 KB` | `16.12 MB` | **UNUSED (0 refs)** | Open — safe removal candidate (not deleted automatically) |
| `assets/images/task4.png` | `2048×2048` | `5,994.4 KB` | `16.00 MB` | **UNUSED (0 refs)** | Open — safe removal candidate |
| `assets/images/task2.png` | `1856×2272` | `4,861.8 KB` | `16.09 MB` | **UNUSED (0 refs)** | Open — safe removal candidate |
| `assets/auth/bgg.png` | `1536×2816` | `2,766.9 KB` | `16.50 MB` | **UNUSED (0 refs)** *(substring collided with `chat_bgg.png` in naive search)* | Open — safe removal candidate |
| Network avatars (`AppCachedImage`) | Variable | Cached | `memCacheWidth/Height = 200–300` | Caregiver dashboard / Chat / Profile | Good (already bounded & cleared via `AppImageCacheManager.emptyCache()` on logout) |

---

## 3. Lifecycle, Leak, Controller & Stream Audit

### A. Permanent & Scoped GetX Controllers
- **Permanent singletons at boot (`InitialBinding`):** `CacheService`, `UserRepository`, `TaskRepository`, `EventRepository`, `AuthController`, `NavController`, `CareLinkController`, `TaskController`, `EventsController` (9 total, 1 instance each, reset on logout).
- **Lazy (`fenix: true`):** `ScheduleController` (deleted on logout).
- **Role-scoped:** `CaregiverDashboardController`, `ReceiverDashboardController`, `ReceiverLocationController`, `ActivityController`, tagged `LocationController(tag: receiverId)`, tagged `ChatController(tag: chatId)`, `DirectChatResolverController`, `ProfileController`, `EditProfileController`, `LinkedUsersController`, `HelpSupportController`, `SplashController` — all deleted cleanly in `AuthController.performLogoutCleanup()`.
- **Cross-user switch bug (verified Phase 02 fix):** `AuthController.fetchRoleAndNavigate()` (`auth_controller.dart:905-930`) now captures `final prevUid = user.value?.id;` **before** assigning `user.value = loadedUser;`, resolving `R-18`.

### B. `IndexedStack` & Google Maps Lifecycle
- `MainScaffold` uses **lazy `_activatedTabs`** inside `IndexedStack` so tabs are not constructed until first visited.
- Once visited, tabs stay mounted in memory (explaining the `+5.8 MB` delta after visiting Chat/Schedule/Profile).
- **`GoogleMap` surface cap:** `NavController.activeMapTab` guarantees at most **one** active `GoogleMap` surface between Caregiver Home (`0`) and Location (`2`). `CaregiverMap` swaps to a lightweight `ColoredBox` placeholder when inactive (`caregiver_map.dart:59-63`), preventing dual OpenGL/Vulkan map surfaces.

### C. Streams & Listeners
- `NotificationService`: `_tokenRefreshSub`, `_onMessageSub`, `_onMessageOpenedAppSub` are ALL stored and cancelled in `cancelTokenRefreshListener()` on logout (`notification_service.dart:257-269`).
- `AuthController`: `_earlyAuthErrorSub`, `_authSubscription` (app-lifetime permanent).
- `CaregiverDashboardController` & `ReceiverDashboardController`: `_authStateSub` cancelled in `onClose()`.
- `WidgetsBindingObserver`s: `ContextStrip`, `ReceiverStatusChips`, `StatusSection` all remove themselves in `dispose()`. `AppLifecycleHandler` is app-lifetime by design.
- `ever()` workers: `MainScaffold._receiverWorker`, `CaregiverDashboard._receiverWorker`, `ReceiverDashboardScreen._moodWorker`, `LocationController._navWorker`, `ChatController._navWorker`, `ChatScreen._messageWorker`, `NavController._tabWorker` — all stored and disposed.

### D. Remaining Memory Risks (Severity-Classified)

| ID | Severity | Finding |
|---|---|---|
| **MEM-01** | **High** | `GoogleMap` + `EGL mtrack` (`197–255 MB`) dominates total app memory on `V2334` (`473–624 MB` PSS). On 2–3 GB Android Go / budget phones, background eviction risk is elevated if the OS reclaims the app while another heavy app runs (native `GeofencingClient` + `AlarmManager` remain independent of the Flutter process!). |
| **MEM-02** | **Medium** | `23.98 MB` of unused files in `assets/` (21 non-audio files ≈ `23.95 MB`) inflate APK/AAB install size (`72.7–84.4 MB` profile APK). |
| **MEM-03** | **Medium** | `ReceiverDashboardController` (2,215 LOC) and `CaregiverDashboardController` (1,460+ LOC) hold all role state, Realtime channels, and caches for the session. |
| **MEM-04** | **Low** | Prolonged 30-min Dart heap snapshot diff (`DevTools Memory` after GC) and 5× automated login/logout live-instance counts were **not run** in this session (requires test credentials + non-destructive account). |
