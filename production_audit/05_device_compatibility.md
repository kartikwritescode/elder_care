# ElderCare — Phase 05 Device Compatibility & Stress Test Report

- **Audit Date:** 2026-12-25
- **Branch:** `release/production-readiness`
- **Target Launch:** 27 January 2027
- **Android SDK Config:** `minSdk = 26` (Android 8.0), `targetSdk = 36` (Android 16), `compileSdk = 36`, `ndkVersion = 27.0.12077973`

---

## 1. Tested Device Matrix

| Device | OS / API | ABI | Screen / Density | RAM | Role Tested | Checks Completed | Result |
|---|---|---|---|---|---|---|---|
| **`vivo V2334`** (physical, `10BE4D0E3M000AX`) | Android `16` (API `36`) | `arm64-v8a` | `1080×2400 @ 440 dpi` | `7.6 GB` | **Caregiver** (`--profile` AOT) | Install over existing debug APK (`-r`), 5× clean cold start, 10× warm/hot start, `logcat` startup trace, `meminfo`, `gfxinfo`, `batterystats`, `netstats`, `jobscheduler`, standby bucket, unhandled SOS render | **PASS with warnings** (`BLASTBufferQueue` burst on simultaneous Map + SOS dialog; `location` perms denied) |
| **`sdk_gphone64_x86_64`** (emulator, Pixel 8 Pro AVD, `emulator-5554`) | Android `15` (API `35`) | `x86_64` | `1344×2992 @ 480 dpi` | `3.0 GB` (low-RAM proxy) | **Care Receiver** (`DEBUGGABLE`) | Multi-tab memory & nav stress (Home → Chat → Schedule → Profile, 10 rapid loops), UI hierarchy verification, `meminfo`, `SwapPss`, standby bucket, `location` + `ACCESS_BACKGROUND_LOCATION` granted, `SCHEDULE_EXACT_ALARM` denied | **PASS with warnings** (`~463–519 MB` PSS + `20 MB` SwapPss in debug; Chat 1st-visit spike `+56.1 MB`) |
| **Android 8–14 physical devices** | API `26–34` | `arm64-v8a` / `armeabi-v7a` | Various | `2–4 GB` | — | **Not connected / not tested** | **NOT TESTED** |
| **Small 5-inch / 200% font scale** | Simulated widget test | N/A | Widget tests | N/A | Both | Covered by `test/accessibility_fixes_test.dart` (passed inside 217/217 `flutter test`) | **PASS (unit/widget)** |

---

## 2. Permission States Observed on Real Hardware

| Permission | `vivo V2334` (Android 16) | `emulator-5554` (Android 15) | Impact / Verification |
|---|---|---|---|
| `POST_NOTIFICATIONS` | `granted=true` | `granted=true` | OK |
| `ACCESS_FINE_LOCATION` / `COARSE` | `granted=false` | `granted=true` | Expected on caregiver vs receiver; `GoogleMapController` logs `Cannot enable MyLocation layer` cleanly without crashing |
| `ACCESS_BACKGROUND_LOCATION` | `granted=false` | `granted=true` | Required on receiver for native `GeofencingClient` |
| `android.permission.health.READ_STEPS` | `granted=false` | `granted=false` | Declared properly in `AndroidManifest.xml` with `ViewPermissionUsageActivity` alias; live Health Connect grant flow still needs manual test |
| `SCHEDULE_EXACT_ALARM` | Not explicitly denied in dump | **`granted=false` (`USER_SET`)** | Confirms **`R-05`**: fresh Android 14–15+ installs can deny exact alarms by default; onboarding Alarm Readiness prompt is essential! |

---

## 3. Stress Tests Executed vs Not Executed

| Stress Scenario | Device / Method | Measured Result | Status |
|---|---|---|---|
| **Rapid multi-tab navigation (10 loops)** | `emulator-5554`, `Home → Chat → Schedule → Profile` (400 ms/tab) | **No crash, no ANR, no runaway leak** (`489.1 MB` loop 5 → `480.0 MB` loop 10, `+5.8 MB` vs baseline Home; Chat 1st-visit spike **`+56.1 MB`** fixed in code via `cacheWidth: 720` — needs emulator re-measure in release/profile) | **PASS** |
| **Repeated cold launches (10 baseline + 5 after)** | `vivo V2334`, `am force-stop` + `am start -W` | Baseline showed `UNKNOWN (-1)` / `~10.6 s` stalls during contention; post-optimization ran **5/5 clean `COLD` launches** (`1,517–1,801 ms`, median `1,593 ms`) | **PASS** |
| **Repeated warm/hot launches (10 runs)** | `vivo V2334`, `KEYCODE_HOME` + relaunch | **10/10 `HOT`**, median `171.5 ms` (min `133 ms`, max `946 ms`) | **PASS** |
| **App termination + relaunch with active unhandled SOS** | `vivo V2334`, `am force-stop` → relaunch | App cleanly re-entered Caregiver Dashboard and re-triggered `EmergencyAlertService` audio+vibration (`*vibrator*` + `AudioMix` wake locks active). `am force-stop` cleanly stopped all services. | **PASS** |
| **Repeated login / logout (5×)** | Automated test suite (`test/phase02_architecture_reliability_test.dart`, `test/realtime_sync_lifecycle_test.dart`) | Unit/widget cleanup verified; **live 5× manual device loop not executed** (to avoid modifying real test accounts) | **PARTIAL (unit verified; device pending)** |
| **Multiple Realtime updates / Simultaneous caregiver & receiver** | Not simulated concurrently against staging | Automated tests passed; live 2-device test pending | **NOT TESTED LIVE** |
| **Network interruption / Airplane mode cold launch** | Not executed live on `V2334` | Code hardened (`syncFcmToken()` non-blocking + `10 s` timeout; `AppUpdateService` `3 s` fail-open; `refreshSession()` `10 s` timeout) | **PARTIAL (code hardened; live pending)** |
| **GPS interruption / Doze / Battery restrictions** | Verified prior `force-idle` in `BATTERY_OPTIMIZATION_REPORT.md`; not re-run in Phase 05 | `R-12` confirmed: `HeartbeatWorker.schedulePeriodic()` is never called, leaving killed-app periodic heartbeat dead | **WARNING (`R-12`)** |
| **Device restart (Direct Boot / `AlarmBootReceiver`)** | Not executed live in Phase 05 | `AlarmSchedulerTest` JUnit (14/14 in Phase 06) covers scheduling math; live reboot test required before Play Store | **NOT TESTED LIVE** |
| **OEM aggressive battery killers (vivo FuntouchOS / OriginOS)** | `vivo V2334` (`ACTIVE` bucket `10`, not whitelisted) | App stayed healthy in foreground; killed-app background delivery on vivo/Xiaomi/Oppo/Samsung requires real receiver-device test | **NOT TESTED LIVE** |

---

## 4. Compatibility Findings (Severity-Classified)

| ID | Severity | Finding |
|---|---|---|
| **COMPAT-01** | **High** | **`SCHEDULE_EXACT_ALARM` default-deny on Android 14–16** (confirmed `granted=false` on `emulator-5554` API 35). Alarms fall back to inexact `setAndAllowWhileIdle` unless the user completes Alarm Readiness permission flow (`R-05`). |
| **COMPAT-02** | **High** | **No physical low-RAM (2–4 GB `arm64`) Android 10–13 test device available.** Emulator (`3 GB`, `x86_64`) showed `~463–519 MB` PSS (`SwapPss ~20 MB`) in `DEBUGGABLE`; verify release AOT footprint on a real budget phone before launch. |
| **COMPAT-03** | **Medium** | **16 KB ELF page-size alignment** for Play Store enforcement (Feb 1, 2027) must be re-verified on the final signed `app-release.aab` (per Phase 06 `06_release_build_report.md`). |
| **COMPAT-04** | **Medium** | **Storage pressure awareness:** `Device B` had only `914 MB` free (`/data` 85% full) and `Device A` had `7.0 GB` free (94% full). ElderCare itself uses `~73–84 MB` profile APK + caches; trimming `23.95 MB` of unused assets will help low-storage phones install/update smoothly. |
| **COMPAT-05** | **Low** | **`vivo` / OEM `PhenotypeResourceReader` & `perfctl` warnings** observed in logcat are benign vendor/GMS noise on `V2334`. |
| **COMPAT-06** | **Informational** | `MainActivity` enables `enableOnBackInvokedCallback="true"` (Android 13–16 predictive back) and `targetSdk = 36` (Android 16 edge-to-edge enforced). Manually inspect insets on `AlarmActivity`, `ChatScreen`, and `LocationScreen` on Android 15–16. |
