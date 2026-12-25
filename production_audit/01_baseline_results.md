# ElderCare — Phase 01 Baseline Verification Results

- **Audit Date:** 2026-12-25
- **Branch at Completion:** `release/production-readiness` at `e1e966a` (dirty worktree: 19 unstaged modified tracked files + untracked docs/qa/audit files)
- **Disk Space (`C:`):** `20.22 GB` free (`454.49 GB` used)
- **Mode:** Strictly non-destructive, inspection-only. No source code modified, no secrets printed.

---

## 1. Baseline Command Summary

| Command | Exit Code | Duration | Result |
|---|---:|---:|---|
| `flutter doctor -v` | `0` | `11s` | **WARN** — 2 categories with issues (Android licenses; incomplete Visual Studio Windows build tools) |
| `flutter pub get` | `0` | ~`18s` | **PASS** — `Got dependencies! 157 packages have newer versions incompatible with dependency constraints.` |
| `flutter analyze` | `1` | `19.1s` | **INFO ONLY** — **0 errors, 0 warnings, 7 info** issues |
| `flutter test` | `0` | `27s` | **PASS** — **206 / 206 tests passed** across 22 test files |
| `flutter build apk --debug` | `0` | `322.7s` (wall `5m28s`) | **PASS** — `Built build\app\outputs\flutter-apk\app-debug.apk` |
| `deno test` (Edge Functions) | N/A | N/A | **NOT RUN** — `deno` is not installed locally |
| `./gradlew :app:testDebugUnitTest` | N/A | N/A | **NOT RUN** separately (14 JUnit test methods exist in `AlarmSchedulerTest.kt`) |
| `supabase db dump` / live RLS probe | N/A | N/A | **NOT RUN** (inspection-only offline check; no destructive/live mutations) |

---

## 2. Exact Outputs & Evidence

### A. `flutter doctor -v`
- `[√] Flutter (Channel stable, 3.38.9, on Microsoft Windows [Version 10.0.26300.9974], locale en-IN)` — Dart `3.10.8`, DevTools `2.51.1`
- `[√] Windows Version (Windows 11 or higher, 26H2, 2009)`
- `[!] Android toolchain - develop for Android devices (Android SDK version 35.0.0)`
  - SDK: `C:\Users\Kartik\AppData\Local\Android\sdk`, Platform `android-36`, build-tools `35.0.0`, Emulator `36.3.10.0`
  - Java: OpenJDK `21.0.8+-14196175-b1038.72` (Android Studio bundled JBR)
  - Warning: `! Some Android licenses not accepted. To resolve this, run: flutter doctor --android-licenses`
- `[√] Chrome - develop for the web`
- `[!] Visual Studio - develop Windows apps` — incomplete Visual Studio Build Tools 2026 (does not affect Android Play Store target)
- `[√] Connected device (5 available)`:
  - `V2334` (`10BE4D0E3M000AX`) — `android-arm64`, Android 16 (API 36)
  - `sdk gphone64 x86 64` (`emulator-5554`) — `android-x64`, Android 15 (API 35)
  - Windows, Chrome, Edge
- `[√] Network resources`

### B. `flutter pub get`
- Exit code `0`: `Got dependencies!`
- `157 packages have newer versions incompatible with dependency constraints.`
- Notable major version gaps: `firebase_core` `4.2.1 -> 5.3.0`, `firebase_crashlytics` `5.0.5 -> 6.2.0`, `firebase_messaging` `16.0.4 -> 17.2.0`, `flutter_local_notifications` `19.5.0 -> 23.2.0`, `health` `13.3.1 -> 14.0.0`, `image_cropper` `11.0.0 -> 14.1.0`, `package_info_plus` `8.3.1 -> 10.2.2`, `google_fonts` `8.0.1 -> 9.0.0`, `fl_chart` `0.69.2 -> 1.3.2`, `syncfusion_flutter_gauges` `31.1.19 -> 36.1.30`, `permission_handler` `12.0.1 -> 13.1.1`, `supabase_flutter` `2.9.1 -> 2.18.6`, `google_maps_flutter` `2.12.3 -> 2.20.1`.

### C. `flutter analyze`
Exit code `1` (**0 errors, 0 warnings, 7 info**; note `.github/workflows/ci.yml` uses `flutter analyze --no-fatal-infos`):

1. `info` — `camel_case_types` — `lib\app\utils\constants.dart:1:7` — `The type name 'constants' isn't an UpperCamelCase identifier`
2. `info` — `library_private_types_in_public_api` — `lib\modules\auth\views\login_screen.dart:15:5`
3. `info` — `use_key_in_widget_constructors` — `lib\modules\auth\views\role_selection_screen.dart:8:7`
4. `info` — `library_private_types_in_public_api` — `lib\modules\auth\views\role_selection_screen.dart:10:3`
5. `info` — `library_private_types_in_public_api` — `lib\modules\auth\views\signup_screen.dart:14:3`
6. `info` — `non_constant_identifier_names` — `lib\modules\care_receiver\views\carereciever_dashboard.dart:581:10` — `ReceiverHeaderSection`
7. `info` — `deprecated_member_use` — `lib\modules\events\widgets\add_edit_event_dialog.dart:204:23` — `'value' is deprecated and shouldn't be used. Use initialValue instead.`

### D. `flutter test`
Exit code `0`, duration `27s`, final line: **`00:20 +206: All tests passed!`**

Test file inventory (22 files):
- `test/accessibility_fixes_test.dart`
- `test/alarm_phase_fixes_test.dart`
- `test/bug09_bug21_fixes_test.dart`
- `test/caching_and_persistence_test.dart`
- `test/db_write_optimizations_test.dart`
- `test/eldercare_loaders_test.dart`
- `test/location_safe_zone_audit_test.dart`
- `test/notifications_and_channels_test.dart`
- `test/phase2_optimization_test.dart`
- `test/phase3_lifecycle_test.dart`
- `test/phase3_tasks_events_schedule_test.dart`
- `test/phase4_remediation_test.dart`
- `test/phase5_regression_test.dart`
- `test/profile_and_invite_flow_test.dart`
- `test/qa_functional_integration_test.dart`
- `test/qa_functional_unit_test.dart`
- `test/qa_functional_widget_test.dart`
- `test/realtime_sync_lifecycle_test.dart`
- `test/release_readiness_test.dart`
- `test/safe_zone_management_test.dart`
- `test/sos_audit_test.dart`
- `test/widget_test.dart`

> **Caveat:** Test logs include expected `MissingPluginException` warnings for `audioplayers`, `vibration`, and `eldercare/alarm` platform channels because `flutter test` executes on the Dart VM with mocked/stubbed services — **not** on a physical Android OS runtime.

### E. `flutter build apk --debug`
- Exit code `0`
- Gradle `assembleDebug` completed in `322.7s` (wall time `5m28s`)
- Output: `√ Built build\app\outputs\flutter-apk\app-debug.apk`
- **Note:** Release AAB (`flutter build appbundle --release`) was **not** run in Phase 01 because `android/key.properties` is absent (would silently fall back to debug signing).

---

## 3. Code & Tooling Availability Check

- **Supabase CLI:** Installed (`C:\Users\Kartik\scoop\shims\supabase.exe`)
- **Deno CLI:** **Not installed** (cannot run `supabase/functions/*_test.ts` locally)
- **Gitignored local config presence (contents NOT printed):**
  - `lib/app/utils/constants.dart`: present
  - `lib/firebase_options.dart`: present
  - `android/app/google-services.json`: present
  - `android/app/src/main/res/values/secrets.xml`: present
  - `android/key.properties`: **missing**
  - `env/prod.json`: **missing**
  - `env/staging.json`: **missing**
- **Git tracking check:** Confirmed none of `constants.dart`, `google-services.json`, `secrets.xml`, or `key.properties` are tracked in the git index.
- **Native Kotlin unit tests:** `android/app/src/test/java/com/eldercare/app/AlarmSchedulerTest.kt` contains 14 `@Test` methods (not re-executed separately in this turn).
- **CI workflow gap:** `.github/workflows/ci.yml` triggers only on `main` and `bug_fixes` (PRs to `main`), so pushes to `release/production-readiness` do not trigger CI automatically.
