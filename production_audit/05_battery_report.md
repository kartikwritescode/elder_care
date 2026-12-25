# ElderCare — Phase 05 Battery & Background Efficiency Report

- **Audit Date:** 2026-12-25
- **Branch:** `release/production-readiness`
- **Target Launch:** 27 January 2027
- **Safety Constraint:** Zero safety-critical background capabilities (SOS, medication alarms, native geofencing) were disabled or weakened.

---

## 1. Device Battery & Standby Snapshots (Measured)

### `vivo V2334` — Android 16 (API 36), `com.eldercare.app` (`uid=10732` / `u0a732`)
- **Measurement method:** `adb shell dumpsys batterystats --charged com.eldercare.app`, `dumpsys jobscheduler`, `dumpsys alarm`, `dumpsys activity services`, `dumpsys power`, `am get-standby-bucket`.
- **Conditions:** Location permissions `granted=false` (Caregiver account), USB connected (`level: 65%`, `26.7 °C`), active unhandled SOS alert triggered during testing.
- **Measured per-app stats (`u0a732`):**
  - Total attributed charge: **`0.194 mAh`** (`fg: 0.187 mAh / 2m 36.9s`, `bg: 0.00659 mAh`, `cached: 0.000488 mAh / 8.4s`)
  - Breakdown: **`audio=0.194 mAh (21.8 s)`** *(from the unhandled SOS siren during testing!)*, CPU/GPS/wakelock otherwise negligible in this short charged window.
  - Wake locks held while SOS was ringing: `AudioMix` (uid `1041`, WorkSource `10732`) and `*vibrator*` (WorkSource `10732`).
  - After `am force-stop`: `0` running background services for `com.eldercare.app`.
- **Standby bucket & whitelist:**
  - `Device A` (`V2334`): bucket **`10`** (`ACTIVE`), **not** whitelisted for battery optimization exemption (`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` properly absent from manifest).
  - `Device B` (`emulator-5554`): bucket **`5`** (`EXEMPTED` / active default on emulator).
- **JobScheduler / WorkManager:**
  - `Device A`: `Timer<REG>{<0>com.eldercare.app} NOT active, 0 running bg jobs`!

> **Unmeasured:** An **8-hour unplugged discharge test** (location sharing ON vs OFF) was **not run** because `Device A` stayed USB-connected and location permissions are denied on the caregiver test account. Do **not** extrapolate mAh/8h from a 2.5-minute USB session.

---

## 2. Background Architecture & Battery Audit

| Subsystem | Implementation | Interval / Trigger | Background-Safe? | Battery Impact / Finding |
|---|---|---|---|---|
| **Background Safe Zone Monitoring** | Native Play Services `GeofencingClient` (`GeofenceManager.kt`, `GeofenceBroadcastReceiver.kt`) | Event-driven (`ENTER \| EXIT \| DWELL`, `loiteringDelay = 60s`, `notificationResponsiveness = 15s`, `accuracy <= 100m`) | Yes (`goAsync()` + offline queue) | **Optimal** — no persistent `FOREGROUND_SERVICE_LOCATION` |
| **Foreground GPS (Receiver)** | `AdaptiveLocationPolicy` (`carereceiver_dashboard_controller.dart`) | `stationary: 12 min` (`medium`), `moving: 2.5 min` (`medium`), `breach: 25 s` (`high`); **paused in BG when native geofence registered with bg perm** | Yes | Good — note `stationary` uses `LocationAccuracy.medium` (intentionally avoids 500–2000 m cell jumps causing false Safe Zone exits) |
| **Receiver `HeartbeatWorker`** | Native `WorkManager` (`HeartbeatWorker.kt`, `30 min` periodic, `NetworkType.CONNECTED`) | **Defined, NEVER scheduled (`R-12` CONFIRMED!)** | **BROKEN / DEAD** | `0` battery cost today, **but** killed-app battery sync, last location heartbeat, and periodic offline geofence flushes never run! Only `GeofenceManager.clearAllOnLogout()` calls `cancel()`. |
| **Medication Alarms** | `AlarmScheduler` (`AlarmManager`) + `AlarmService` (`START_NOT_STICKY`, `foregroundServiceType="specialUse"`) | Exact alarms (if permitted) with `setAndAllowWhileIdle` fallback | Yes | Bounded `PARTIAL_WAKE_LOCK` (`2m 15s`), `2m` max ring, `STOP_FOREGROUND_REMOVE` — no runaway wakelock risk |
| **Health Connect Step Sync** | `ReceiverDashboardController._stepsFlushTimer` | `Timer.periodic(20 min)`, **paused in BG**, skips unchanged upserts | Yes | Low |
| **Caregiver Freshness Timer** | `CaregiverDashboardController._vitalsFreshnessTimer` | `Timer.periodic(1 min)` | **Previously NOT paused in BG** | **FIXED in Phase 05:** Added `onAppBackgrounded()` to cancel `_vitalsFreshnessTimer` & `_moodReconnectTimer`, restarted on `onAppResumed()` |
| **Caregiver Resume Churn** | `AppLifecycleHandler._handleResume()` | Previously called `LocationRealtimeManager.reconnectAll()` unconditionally on every resume + 4 REST calls with no cooldown | — | **FIXED in Phase 05:** Switched to `ensureConnected()` (no teardown of healthy WS) + `3 s` resume cooldown on `CaregiverDashboardController.onAppResumed()` |
| **UI Tickers** | `ContextStrip` (`7s`), `StatusSection` (`1m`), `ReceiverStatusChips` (`1m`), `ActivityController` (`30s`), `LocationController._timer` (`1m`) | Foreground / visible-tab gated | Yes | Low |
| **Secondary FCM Engine** | `FirebaseMessaging.onBackgroundMessage` | Previously spawned 2nd `FlutterEngine` on every launch | — | **FIXED in Phase 05:** Removed no-op Dart background handler; native `MyFirebaseMessagingService.kt` handles background FCM |
| **Post-Logout Activity** | `AuthController.performLogoutCleanup()` | Cancels native geofences, `HeartbeatWorker`, alarms, clears FCM token (server + local), closes Realtime channels, deletes user-scoped controllers | Yes | Good (cross-user `prevUid` guard also verified fixed in Phase 02) |

---

## 3. Severity-Classified Battery & Background Findings

| ID | Severity | Finding | Status |
|---|---|---|---|
| **BAT-01** | **High** | **`R-12` Confirmed — `HeartbeatWorker.schedulePeriodic()` is never called anywhere** (`lib/` or `android/app/src/main/kotlin/`). Killed-app battery %, last location heartbeat, and offline geofence queue retry never execute periodically. | **Open** — wire `HeartbeatWorker.schedulePeriodic()` when receiver configures auth context with active tracking consent (preserve logout cancellation). |
| **BAT-02** | **Medium** | `CaregiverDashboardController._vitalsFreshnessTimer` (1 min) & `_moodReconnectTimer` kept running in background. | **FIXED in Phase 05** |
| **BAT-03** | **Medium** | `AppLifecycleHandler._handleResume()` tore down and re-subscribed healthy `tracking:<id>` WebSockets on every resume (`reconnectAll()`), waking radio + burning auth/WS frames. | **FIXED in Phase 05** (`ensureConnected()` + `3 s` resume cooldown) |
| **BAT-04** | **Medium** | `LocationController._pollTimer` polls `user_locations` every `120 s` on Location tab even while subscribed to `tracking:<receiverId>` broadcast. | **Open** (intentionally left for WS-drop safety net; consider increasing to `5 min` or gating on WS disconnect) |
| **BAT-05** | **Medium** | `ReceiverDashboardController` still runs its foreground `2.5 min`/`12 min` timer in background **if** `ACCESS_BACKGROUND_LOCATION` is denied or native geofence registration failed (expected fallback, though Android 12+ Doze throttles Dart timers). | **Informational / Expected** |
| **BAT-06** | **Low** | Continuous `breach` mode (`25 s` `LocationAccuracy.high`) can drain battery heavily if a receiver stays outside a Safe Zone for hours. Intentional for safety. | **Informational (Do NOT weaken)** |

---

## 4. Exact 8-Hour Unplugged Test Protocol (Pending)

To record real 8-hour battery drain before Play Store launch:
```powershell
$adb = "$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe"
# Run A (Receiver, Location Sharing OFF) and Run B (Receiver, Location Sharing ON, stationary + 15m walk)
& $adb -s <device_id> shell "dumpsys batterystats --reset"
# Unplug for 8 hours, then reconnect:
& $adb -s <device_id> shell "dumpsys batterystats --charged com.eldercare.app" > batterystats_8h.txt
& $adb -s <device_id> shell "dumpsys alarm | grep -i eldercare"
& $adb -s <device_id> shell "dumpsys jobscheduler | grep -A 5 eldercare"
```
**Recommended targets:** `< 5% / 8h` delta stationary (sharing ON vs OFF); `< 10% / 8h` mixed normal day.
