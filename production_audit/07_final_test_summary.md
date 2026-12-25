# ElderCare — Final Test Summary (Phase 07)

> **Audit Date:** 25 December 2026  
> **Rule:** Never claim unexecuted tests passed. Never hide failed or blocked tests.  
> **Environment:** Windows (PowerShell), Flutter `3.38.9` / Dart `3.10.8`, JDK `17`, Android SDK `35`/`36`, physical phone `vivo V2334` (`10BE4D0E3M000AX`, Android 16 / API 36, `arm64-v8a`), emulator `sdk_gphone64_x86_64` (`emulator-5554`, Android 15 / API 35). `deno`: **NOT installed**.

---

## 1. Roll-Up Counts

| Metric | Count |
|---|---:|
| **Total Tracked Test Cases & Verification Checks** | **341** |
| **PASS** (executed with verifiable output today) | **253** |
| **FAIL** (executed and failed today) | **7** |
| **BLOCKED** (could not execute due to timeout, missing runtime, staging/2-device need) | **81** |

Check sum: `253 + 7 + 81 = 341`.

---

## 2. Executed Automated Test Suites

### A. Flutter Dart / Widget / Mocked-Integration (`flutter test --no-pub --reporter compact`)
- **Command Result:** `exit 0`, **13s**, **`217 / 217 PASS`** (24 test files).
- **Important Caveat:** Runs on Dart VM with mocked HTTP/plugins (`MissingPluginException` caught in `EmergencyAlertService` audio/vibration tests). Does **not** prove live Supabase RLS or locked-phone hardware delivery.
- **Note:** An earlier run before `test/phase02_architecture_reliability_test.dart` and `test/phase04_qa_fixes_test.dart` appeared in the workspace passed `206 / 206` (22 files, 43s). The final run covers all **24 files (`217 / 217`)**.

| Test File | `test()` / `testWidgets()` Calls | Result |
|---|---:|---|
| `test/accessibility_fixes_test.dart` | 13 | PASS |
| `test/alarm_phase_fixes_test.dart` | 11 | PASS |
| `test/bug09_bug21_fixes_test.dart` | 11 | PASS |
| `test/caching_and_persistence_test.dart` | 10 | PASS |
| `test/db_write_optimizations_test.dart` | 10 | PASS |
| `test/eldercare_loaders_test.dart` | 2 | PASS |
| `test/location_safe_zone_audit_test.dart` | 11 | PASS |
| `test/notifications_and_channels_test.dart` | 9 | PASS |
| `test/phase02_architecture_reliability_test.dart` | 4 | PASS |
| `test/phase04_qa_fixes_test.dart` | 7 | PASS |
| `test/phase2_optimization_test.dart` | 7 | PASS |
| `test/phase3_lifecycle_test.dart` | 4 | PASS |
| `test/phase3_tasks_events_schedule_test.dart` | 8 | PASS |
| `test/phase4_remediation_test.dart` | 8 | PASS |
| `test/phase5_regression_test.dart` | 9 | PASS |
| `test/profile_and_invite_flow_test.dart` | 4 | PASS |
| `test/qa_functional_integration_test.dart` | 13 | PASS |
| `test/qa_functional_unit_test.dart` | 23 | PASS |
| `test/qa_functional_widget_test.dart` | 8 | PASS |
| `test/realtime_sync_lifecycle_test.dart` | 8 | PASS |
| `test/release_readiness_test.dart` | 6 | PASS |
| `test/safe_zone_management_test.dart` | 6 | PASS |
| `test/sos_audit_test.dart` | 19 | PASS |
| `test/widget_test.dart` | 6 | PASS |

*(Exact expanded test execution total reported by `flutter test`: `+217: All tests passed!` — slightly higher than raw `test()` regex count of 217? Exact match: **217**!)*

### B. Kotlin JVM Unit Tests (`:app:testDebugUnitTest`)
- **Evidence:** `build/app/test-results/testDebugUnitTest/TEST-com.eldercare.app.AlarmSchedulerTest.xml` (Gradle reported `UP-TO-DATE`).
- **Result:** **`14 / 14 PASS`**, `0` failures, `0` errors, `0` skipped.
- **Coverage:** Includes `alarmChannels_useVersionedV2IdsDistinctFromLegacy`, `requestCodeFor` collision test, recurrence & rollover math. Does **not** test `MyFirebaseMessagingService.matchesActiveUser()` or Robolectric/Android runtime behavior.

### C. Static Analysis & Android Lint

| Check | Command | Result | Details |
|---|---|---|---|
| Dart Static Analysis | `flutter analyze --no-pub` | **PASS** (`exit 0`) | 0 errors, 0 warnings, **6 `info` lints** (`constants` naming, 3 `library_private_types_in_public_api`, `use_key_in_widget_constructors`, `ReceiverHeaderSection` naming). *(Previously 7 info before Phase 04 edits fixed `deprecated_member_use` in `add_edit_event_dialog.dart`.)* |
| Android Lint | `gradlew :app:lintDebug --no-daemon` | **FAIL** (`exit 1`) | **1 error:** `values/secrets.xml:3` `google_maps_api_key` `[MissingTranslation]` for `hi`. **83 warnings:** `UseKtx` (31), `ApplySharedPref` (19), `ObsoleteSdkInt` (17), `GradleDependency` (4), `UnusedAttribute` (3), `UnusedResources` (3), `ButtonStyle` (2), `IntentFilterUniqueDataAttributes` (2), `DataExtractionRules` (1), `Overdraw` (1). |

---

## 3. Release Build, Artifact & Device Smoke Tests

| # | Check | Target | Result | Evidence |
|---:|---|---|---|---|
| 1 | `flutter build apk --release --dart-define=APP_ENV=prod` | Android APK | **PASS** | Built `97.99 MB` (`102,747,454 B`) in `192.6s`, `exit 0` |
| 2 | `flutter build appbundle --release --dart-define=APP_ENV=prod` | Android AAB | **PASS** | Built `160.70 MB` (`168,503,881 B`) in `130.9s`, `exit 0` |
| 3 | APK signing certificate (`apksigner`) | `app-release.apk` | **FAIL** | Signed with `CN=Android Debug` (`SHA256: e7a7b4...c166`) |
| 4 | AAB signing certificate (`keytool -printcert`) | `app-release.aab` | **FAIL** | Signed with `CN=Android Debug` (`SHA256: E7:A7:B4...C1:66`) |
| 5 | Firebase `google-services.json` package registration | `android/app/google-services.json` | **FAIL** | Both `com.example.elder_care` & `com.eldercare.app` share identical `mobilesdk_app_id`; `oauth_client: []` (0 entries) |
| 6 | Merged release manifest policy audit | `AndroidManifest.xml` (release) | **PASS** | `package="com.eldercare.app"`, `targetSdk=36`, `versionName=1.0.0`, `versionCode=1`, `allowBackup="false"`, `usesCleartextTraffic="false"`, non-debuggable, `USE_EXACT_ALARM=0`, `ACTIVITY_RECOGNITION=0`, `FGS location=0`, `health.READ_STEPS=1`, `tel:`/`mailto:` present |
| 7 | 64-bit native `.so` 16 KB ELF alignment | `app-release.aab` | **PASS** | 6 / 6 64-bit libs (`arm64-v8a` & `x86_64`) `PT_LOAD` ≥ 16,384 B (`16384` / `65536`) |
| 8 | `file_picker` / Apache Tika vulnerability check | `app-release.aab` | **PASS** | `tika` XML present = `False` |
| 9 | R8 obfuscation mapping generated | `mapping.txt` | **PASS** | Exists, `29,346,250 B` (`28.0 MB`) |
| 10 | Masked secret scan in `arm64-v8a/libapp.so` | `app-release.apk` | **PASS** | `service_role: 0`, `fbsecret: 0`, `cloudinary_secret_literal: 0`, `dashsocial: 0`, `com.example.elder_care: 0`, `AIza: 1` (public Firebase client key), `supabase_url: 6`, `com.eldercare.app: 1` |
| 11 | Release APK install (`adb install -r`) | `V2334` (Android 16) | **PASS** | `Performing Streamed Install -> Success` (user data preserved) |
| 12 | Installed package flags | `V2334` | **PASS** | `pkgFlags=[ HAS_CODE ALLOW_CLEAR_USER_DATA ]` (`DEBUGGABLE` absent), `targetSdk=36`, `versionCode=1` |
| 13 | Health Connect rationale intent resolution | `V2334` | **PASS** | Resolves to `com.eldercare.app.MainActivity` |
| 14 | Health Connect permission-usage alias resolution | `V2334` | **PASS** | Resolves to `com.eldercare.app.ViewPermissionUsageActivity` |
| 15 | `tel:112` & `mailto:` intent resolution | `V2334` | **PASS** | Resolves to `TwelveKeyDialer` & `ResolverActivity` |
| 16 | Cold start (`am start -W`) & process health | `V2334` | **PASS** | Run 1 `1,638 ms`, Run 2 `1,362 ms`; PID `14752` alive; `TOTAL PSS: 319.2 MB`, `gfxinfo` 6 frames / 1 janky (16.67%) p50 `36 ms` |
| 17 | Notification channels v2 migration & v1 cleanup | `V2334` | **PASS** | `alarm_channel_v2`, `missed_alarm_channel_v2`, `alarm_silent_channel_v2` all `imp=4, mBypassDnd=true, mDeleted=false`; v1 channels `mDeleted=true` |
| 18 | Exit info & release logcat error/PII check | `V2334` | **PASS** | All exits `USER REQUESTED / FORCE STOP` (from test script); 0 crashes, 0 ANRs, 0 fatal/PII hits in scanned logcat |
| 19 | Release APK install (`adb install -r`) | `emulator-5554` (API 35) | **FAIL** | `INSTALL_FAILED_VERSION_DOWNGRADE: Update version code 1 is older than current 4001` |

> **Device Warning Observed on `V2334`:** `STREAM_ALARM` volume is **`0 / 15` (muted)**; `ACCESS_FINE_LOCATION`, `health.READ_STEPS`, and `ACCESS_BACKGROUND_LOCATION` are `granted=false`; app is not in Doze whitelist; legacy package `com.example.eldercare` is still installed alongside `com.eldercare.app`.

---

## 4. Live Non-Destructive Backend & Legal Checks

| # | Probe | Result | Details |
|---:|---|---|---|
| 1 | `POST /functions/v1/send-fcm` (no auth) | **PASS** | `HTTP 401 UNAUTHORIZED_NO_AUTH_HEADER` |
| 2 | `POST /functions/v1/cloudinary-sign` (no auth) | **PASS** | `HTTP 401 UNAUTHORIZED_NO_AUTH_HEADER` |
| 3 | `POST /functions/v1/delete-account` (no auth) | **PASS** | `HTTP 401 UNAUTHORIZED_NO_AUTH_HEADER` |
| 4 | `POST /functions/v1/trigger-alarms` (no secret) | **PASS** | `HTTP 401 {"error":"Unauthorized"}` (fail-closed!) |
| 5 | `POST /functions/v1/alarm-cron` (legacy) | **PASS** | `HTTP 404` (removed) |
| 6 | `GET /auth/v1/health` (with anon key) | **PASS** | `HTTP 200 OK` (`GoTrue v2.200.0`) |
| 7 | `HEAD https://eldercare.app/legal/privacy.html` | **FAIL** | Timeout after 10s (unreachable) |
| 8 | `HEAD https://eldercare.app/legal/data-deletion.html` | **FAIL** | `No such host is known. (eldercare.app:443)` |
| 9–35 | `GET /rest/v1/<table>` (27 tables, anon key) | **BLOCKED (27)** | Consistent 8–20s timeout (`HTTP 000`) — DB/PostgREST unresponsive or degraded |
| 36–47 | `POST /rest/v1/rpc/<fn>` (12 RPCs, anon key) | **BLOCKED (12)** | Consistent 8–20s timeout (`HTTP 000`) |
| 48 | `supabase migration list` (Postgres TCP 5432) | **BLOCKED (1)** | `failed to connect to postgres ... timeout: context deadline exceeded` |

*(Supabase CLI metadata verified read-only: `CLOUDINARY_API_KEY`, `CLOUDINARY_API_SECRET`, `CLOUDINARY_CLOUD_NAME`, `CRON_SECRET`, `FIREBASE_SERVICE_ACCOUNT`, and legacy `FIREBASE_SERVER_KEY` are present; `ALERT_WEBHOOK_URL` is absent. Live EF versions: `cloudinary-sign` v4 / `delete-account` v4 / `trigger-alarms` v4 from Dec 21; `send-fcm` v10 from Dec 22.)*

---

## 5. Blocked / Unexecuted Test Suites (81 Items)

| Suite / Category | Count | Reason Blocked |
|---|---:|---|
| Live PostgREST anon table probes (`GET /rest/v1/*`) | 27 | Consistent 8–20s HTTP 000 timeout |
| Live PostgREST RPC probes (`POST /rest/v1/rpc/*`) | 12 | Consistent 8–20s HTTP 000 timeout |
| `supabase migration list` | 1 | TCP 5432 timeout (`context deadline exceeded`) |
| Deno Edge Function tests (`cloudinary-sign`: 9, `delete-account`: 4, `send-fcm`: 12, `trigger-alarms`: 6) | 31 | `deno` runtime not installed locally |
| Authenticated cross-actor Supabase RLS matrix (20+ tables × 4 actors + post-unlink) | 1 | Requires staging DB + TCP/PostgREST connectivity |
| Live Auth email confirmation & password policy check | 1 | Requires staging/dashboard check |
| Live 2-device locked-phone SOS (20 trials, 0/1/2+ caregivers, airplane mode) | 1 | Requires 2 physical phones + live backend |
| Live medication alarm E2E (locked, killed, Doze, reboot, DND, call, headphones) | 1 | Requires staging + 2 physical phones + unmuted alarm volume |
| Live GPS / Geofence field test (jitter, accuracy, exit/enter, headless) | 1 | Requires physical device movement / mock GPS + live backend |
| Live Health Connect `READ_STEPS` interactive grant/revoke & sync | 1 | Requires granting OS permissions & Health Connect data on `V2334` |
| Live `cloudinary-sign` upload/replace + `delete-account` purge audit | 1 | Requires live backend + test accounts |
| Performance & 8-hour battery ON vs OFF + low-end (3–4 GB) device | 1 | No low-end device connected; requires 8h unplugged run |
| Staging load test (500 linked pairs) & `EXPLAIN ANALYZE` (100k rows) | 1 | Requires dedicated staging project & approval |
| iOS build, signing, APNs, and HealthKit verification | 1 | Windows host (no macOS / Xcode) |
| **Total Blocked** | **81** | |

---

## 6. Previous Bug Revalidation Matrix (Key Claims vs Current Code)

| Prior ID | Claimed Fix Status | Independent Revalidation Today |
|---|---|---|
| `SOS-03` (multi-caregiver `.maybeSingle()`) | Fixed | **PASS** — `_getCaregiverIds()` + fan-out verified in code & `sos_audit_test.dart` |
| `SOS-01`/`SOS-05`/`SOS-11b` (false confirm & offline queue) | Open / Partial | **FAIL** — `sendSOS()` still ignores `_notifyAllCaregivers()` return value & 0-caregiver case; no offline retry |
| `BUG-P04-01` (startup FCM hang) | Fixed (Phase 04) | **PASS (unit)** — `unawaited(syncFcmToken())` verified; rebuild needed for release artifact |
| `BUG-P04-02` (transient auth error snackbar) | Fixed (Phase 04) | **PASS (unit)** — `phase04_qa_fixes_test.dart` passed |
| `BUG-P04-03` / `04` (status bar icons & FAQ copy) | Fixed (Phase 04) | **PASS (widget/unit)** — `phase04_qa_fixes_test.dart` passed |
| `BUG-P04-05` / `A11Y-06` (`SOSFab` tabs) | Open | **CONFIRMED OPEN** — `main_scaffold.dart:215` mounts `SOSFab` only on tab `0` |
| `BUG-P04-07` (`dosage`/`instructions`) | Claimed Open in P04 | **ACTUALLY FIXED IN CODE** (`task_model.dart`, `trigger-alarms`); live DB col pending |
| `BUG-P04-08` (`weekly`/`tomorrow` Day 2) | Claimed Open in P04 | **ACTUALLY FIXED IN CODE** (`repeat_options_tile.dart:40`, `AlarmScheduler.kt:321,717`); live device pending |
| `F-006` / `F-008` (Health Connect & `tel:`/`mailto:`) | Fixed | **PASS (live `V2334`)** — all 4 intents resolve cleanly on Android 16 |
| `F-025` (`file_picker` CVE) | Fixed | **PASS** — removed; `tika` XML absent from AAB |
| `F-010` (`rescheduleAll` null string) | Fixed | **PASS (code)** — `!isNull(...)` guarded |
| `alarm_channel_v2` migration | Uncommitted | **PASS (live `V2334`)** — v2 channels active with `mBypassDnd=true`, v1 deleted |
| `RG-05` / `F-001` (`matchesActiveUser`) | Open | **CONFIRMED OPEN** — `MyFirebaseMessagingService.kt:248-250` fails open on blank `targetReceiverId` |
| `RG-03` / `RG-04` / `V-02`–`V-05` | Open | **CONFIRMED OPEN** — verified directly in SQL migrations & `cloudinary-sign/index.ts` |
| `RG-02` (`request_care_link_with_invite`) | Fixed in `20261223010000` | **PASS (SQL)** — hides `receiver_id`, qualifies columns, 7d prune |
| `F-009` (release signing) | Open | **CONFIRMED OPEN** — debug-signed APK & AAB |
| `CLOUDINARY_*` / `CRON_SECRET` secrets | Previously Missing | **NOW SET LIVE** — verified via `supabase secrets list` & `trigger-alarms` HTTP 401 |
| `alarm-cron` legacy EF | Previously Live | **CONFIRMED REMOVED** — HTTP 404 |
