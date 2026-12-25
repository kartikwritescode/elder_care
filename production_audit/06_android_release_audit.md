# Phase 06 — Android Release Audit

> **Audit Date:** 2026-12-25
> **Target Launch:** 2027-01-27 (33 calendar days remaining)
> **Git Branch:** `release/production-readiness` (HEAD `e1e966a`, **dirty working tree** — 19 modified tracked files + untracked `SECURITY_REMEDIATION_PHASE1.md`, `docs/`, `qa/`, preserved intact)
> **Recovery Point Created:** Git tag `recovery/pre-phase06-20261225` at `e1e966a` + uncommitted diff backup saved outside repo in conversation scratch (`uncommitted_pre_phase06.patch`)
> **Prior Audits Reviewed:** `qa/RELEASE_GATE.md`, `qa/09_release.md`, `SECURITY_REMEDIATION_PHASE1.md`, `docs/play_store_listing.md`, `legal/privacy.html`, `legal/data-deletion.html` (no prior `production_audit/` directory existed)

---

## 1. Executive Summary

ElderCare's Android source configuration is **substantially hardened** compared to the older `qa/RELEASE_GATE.md` snapshot (`ebf3c41`): `applicationId` is renamed to `com.eldercare.app`, `targetSdk` is `36` (Android 16), `USE_EXACT_ALARM` / `ACTIVITY_RECOGNITION` / plugin `foregroundServiceType="location"` services are removed from the freshly merged release manifest, `allowBackup="false"` and `usesCleartextTraffic="false"` are enabled, `isMinifyEnabled = true` and `isShrinkResources = true` are set, `flutter analyze` passes with 0 errors/0 warnings, `flutter test` passes **206/206**, and `:app:testDebugUnitTest` passes **14/14**.

**Release readiness verdict: BLOCKED on signing credentials, Firebase/OAuth registration, external legal hosting, Play Console declarations/videos, and remaining security/code items below.** Do **not** upload a release artifact yet.

---

## 2. Core Android & Toolchain Configuration

| Setting | Current Value | Source | Status vs Google Play (Dec 2026 / Jan 2027) |
|---|---|---|---|
| `applicationId` | `com.eldercare.app` | [build.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/build.gradle.kts#L51) | **PASS** (zero `com.example.elder_care` refs left in `lib/`, `android/`, `test/`, `docs/`, `legal/`, `env/`, `supabase/`, `.github/`) — verify ownership & Play Console availability before first upload |
| `namespace` | `com.eldercare.app` | [build.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/build.gradle.kts#L35) | **PASS** |
| `versionName` | `1.0.0` | [pubspec.yaml](file:///c:/Users/Kartik/StudioProjects/elder_care/pubspec.yaml#L8) via `flutter.versionName` | **PASS** (`help_support_screen.dart` now reads dynamically via `package_info_plus`) |
| `versionCode` | `1` | [pubspec.yaml](file:///c:/Users/Kartik/StudioProjects/elder_care/pubspec.yaml#L8) via `flutter.versionCode` | **PASS** for first upload (establish monotonic increment in CI/release process) |
| `minSdkVersion` | `26` (Android 8.0) | [build.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/build.gradle.kts#L52) | **PASS** (required by Health Connect / modern notifications / `java.time` desugaring) |
| `targetSdkVersion` | `36` (Android 16) | [build.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/build.gradle.kts#L53) | **PASS** — meets mandatory Google Play API 36 requirement (effective **Aug 31, 2026**; extension deadline **Nov 1, 2026** passed) |
| `compileSdkVersion` | `36` | [build.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/build.gradle.kts#L36) | **PASS** |
| `ndkVersion` | `27.0.12077973` | [build.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/build.gradle.kts#L37) | **OK (watch)** — NDK r28+ is recommended for automatic 16 KB alignment; current 64-bit `.so` files already align ≥ 16 KB (see §6). Do **not** blindly bump without testing |
| Gradle Wrapper | `8.12-all` | [gradle-wrapper.properties](file:///c:/Users/Kartik/StudioProjects/elder_care/android/gradle/wrapper/gradle-wrapper.properties#L5) | **PASS** |
| Android Gradle Plugin | `8.9.1` | [settings.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/settings.gradle.kts#L21) | **PASS** (≥ 8.5.1 recommended for 16 KB page alignment) |
| Kotlin | `2.1.0` | [settings.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/settings.gradle.kts#L26) | **PASS** |
| Google Services / Crashlytics Gradle Plugins | `4.4.2` / `3.0.3` | [settings.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/settings.gradle.kts#L23-L24) | **PASS** |
| Java Compatibility | `JavaVersion.VERSION_11` + `coreLibraryDesugaring` (`desugar_jdk_libs:2.1.5`) | [build.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/build.gradle.kts#L39-L48) | **PASS** (JDK 17.0.12 installed on build machine) |
| Flutter / Dart | Flutter `3.38.9` / Dart `3.10.8` | Local toolchain | **PASS** |
| `debugSymbolLevel` | `"FULL"` | [build.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/build.gradle.kts#L57) | **PASS** (uploads native symbols inside `.aab`) |

### Official Google Play Requirements Verified (as of Dec 2026)

- **Target API Level:** Starting **August 31, 2026**, all new apps and app updates on phones/tablets must target **Android 16 (API level 36)** or higher (extension window ended Nov 1, 2026). Next threshold (API 37) expected Aug 2027. ([developer.android.com/google/play/requirements/target-sdk](https://developer.android.com/google/play/requirements/target-sdk))
- **16 KB Memory Page Sizes:** Apps targeting API 35+ with native libraries must support 16 KB page sizes; starting **February 1, 2027** (5 days after your Jan 27 launch!), Google Play blocks updates that do not support 16 KB page sizes. ([developer.android.com/guide/practices/page-sizes](https://developer.android.com/guide/practices/page-sizes))
- **Testing Gate:** Personal developer accounts created on or after **November 13, 2023** require a **Closed test with ≥ 12 opted-in testers continuously for 14 days** before applying for Production access. ([support.google.com/googleplay/android-developer/answer/14151465](https://support.google.com/googleplay/android-developer/answer/14151465))
- **Health Apps:** Every app must complete the Health Apps declaration form. Note: Google Play policy requires **organization developer accounts** (with D-U-N-S verification) for apps offering regulated health/medical or human-subjects research functionality — verify account eligibility in Play Console before launch.

---

## 3. AndroidManifest.xml & Merged Release Manifest Audit

Verified against the freshly generated merged release manifest:
[AndroidManifest.xml (merged release)](file:///c:/Users/Kartik/StudioProjects/elder_care/build/app/intermediates/merged_manifest/release/processReleaseMainManifest/AndroidManifest.xml)

| Attribute / Section | Value | Verdict |
|---|---|---|
| `android:allowBackup` | `"false"` | **PASS** (prevents ADB/cloud backup exfiltration of prefs/tokens) |
| `android:usesCleartextTraffic` | `"false"` | **PASS** (HTTPS/TLS enforced; zero insecure `http://` endpoints in `lib/`) |
| `android:enableOnBackInvokedCallback` | `"true"` | **PASS** (Android 16 predictive back ready — still requires real-device UX check on GetX dialogs/sheets) |
| `android:extractNativeLibs` | `"false"` (merged) | **PASS** (required for uncompressed 16 KB-aligned `.so` loading) |
| `com.google.android.geo.API_KEY` | `@string/google_maps_api_key` | **WARN** — `android/app/src/main/res/values/secrets.xml` is gitignored and contains a **commented-out legacy Maps key** alongside the active key. Delete/revoke the commented key in Google Cloud Console and confirm Android package (`com.eldercare.app`) + SHA-1 restrictions |
| `com.google.firebase.messaging.default_notification_channel_id` | `"alarm_channel_v2"` | **PASS** — matches `notification_service.dart`, `MyFirebaseMessagingService.kt`, and `supabase/functions/send-fcm/index.ts` (note: changes are **uncommitted**; ensure Edge Functions are deployed!) |
| `com.baseflow.geolocator.GeolocatorLocationService` | Removed via `tools:node="remove"` | **PASS** — confirmed **0** `foregroundServiceType="location"` services in merged release manifest |
| Only `foregroundServiceType` present | `specialUse` on `com.eldercare.app.AlarmService` with `PROPERTY_SPECIAL_USE_FGS_SUBTYPE` | **PASS (manifest)** — Play Console declaration + demo video still required |
| Exported Components | `MainActivity` (launcher/deep links/Health rationale), `ViewPermissionUsageActivity` (protected by `START_VIEW_PERMISSION_USAGE`), `AlarmBootReceiver` (`directBootAware="true"`), `FlutterFirebaseMessagingReceiver` & `FirebaseInstanceIdReceiver` (`c2dm.permission.SEND`), `SystemJobService` (`BIND_JOB_SERVICE`), `HealthDataSdkService`, `ProfileInstallReceiver` (`DUMP`) | **PASS** — `AlarmActivity`, `AlarmService`, `AlarmReceiver`, `GeofenceBroadcastReceiver`, `MyFirebaseMessagingService` are all `exported="false"` |
| `<queries>` | `PROCESS_TEXT`, `DIAL` (`tel:`), `SENDTO` (`mailto:`), `com.google.android.apps.healthdata`, `com.google.android.apps.maps` | **PASS** |
| `<uses-feature>` | `glEsVersion="0x00020000" required="true"` (from Google Maps) | **OK** — excludes only ultra-legacy OpenGL ES < 2.0 devices |
| Adaptive Icons | **Missing `mipmap-anydpi-v26/`** (only legacy `mipmap-*/ic_launcher.png`, xxxhdpi = 192×192) | **WARN (P3)** — Android 8+ shows icons in a white circle/frame. Recommended before launch |

---

## 4. Deep Links & Intent Filters

- **OAuth / Password Reset Custom Scheme:** `io.supabase.flutter://login-callback` and `io.supabase.flutter://reset-callback` with `android:autoVerify="false"` ([AndroidManifest.xml](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/src/main/AndroidManifest.xml#L70-L76), [auth_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/auth/controllers/auth_controller.dart#L418-L452)).
  - **Risk (`F-012`, P2):** Custom URI schemes can be intercepted by another malicious app registering the same scheme. PKCE mitigates token theft partially, but migrating to verified **Android App Links (`https://` + `assetlinks.json`, `android:autoVerify="true"`)** is recommended post-launch (do not break OAuth redirects right before launch without testing).
- **Health Connect Rationale / Usage:**
  - `androidx.health.ACTION_SHOW_PERMISSIONS_RATIONALE` on `MainActivity`.
  - `ViewPermissionUsageActivity` `<activity-alias>` with `android.intent.action.VIEW_PERMISSION_USAGE` and `android.intent.category.HEALTH_PERMISSIONS`, protected by `android.permission.START_VIEW_PERMISSION_USAGE`.
  - **Note:** Verify on a physical Android 14–16 device that tapping "Privacy policy" / "Permission usage" in Health Connect opens ElderCare cleanly without crashing or showing a blank screen.

---

## 5. R8 / ProGuard & Resource Shrinking

- `isMinifyEnabled = true` and `isShrinkResources = true` ([build.gradle.kts](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/build.gradle.kts#L87-L88)).
- [proguard-rules.pro](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/proguard-rules.pro):
  - Keeps Flutter embedding, all 14 `com.eldercare.app.*` native classes, Firebase, Play Services Location, AndroidX Security Crypto / Tink, and Kotlin metadata.
  - Strips `android.util.Log.v/d/i` via `-assumenosideeffects`.
  - **Gap (`F-011`, P2):** `Log.w` and `Log.e` are **NOT** stripped in release builds. Audit findings show [AlarmSyncHelper.kt:597](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/src/main/kotlin/com/eldercare/app/AlarmSyncHelper.kt#L597) logs `"GET $urlString returned HTTP ..."` (URL can contain `receiver_id=eq.<uuid>`), and `AlarmSyncHelper.kt:75,120,125,131` log alert IDs. Dart has 330 `debugPrint(` calls in `lib/`, safely silenced in release builds via `AppLogger.installReleaseDebugPrintGuard()` in [main.dart:20](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/main.dart#L20) (0 `print(` calls).
  - **Unused raw asset:** `android/app/src/main/res/raw/alarm.mp3` (241 KB) has **zero references** in Dart, Kotlin, or XML (`AlarmService.kt` uses `RingtoneManager.getDefaultUri(TYPE_ALARM)`). There is no `res/raw/keep.xml`, so `isShrinkResources = true` will likely strip it during release packaging (verify in final AAB — and delete or wire it intentionally).
  - **Smoke test required:** Because `isShrinkResources = true` is newly enabled, test all notification icons, launcher icons, and alarm ringing on a physical device using the final signed release AAB/APK.

---

## 6. Native Libraries & 16 KB Page Size Alignment

Checked ELF `PT_LOAD` segment alignment of freshly compiled release Dart AOT libs (`build/app/intermediates/flutter/release/**/app.so`) and debug native libs (`build/app/intermediates/stripped_native_libs/debug/**/*.so`):

| ABI | Library | Architecture | Min `PT_LOAD` Alignment | Status |
|---|---|---|---|---|
| `arm64-v8a` | `app.so` (release) | 64-bit | `65536` (64 KB) | **PASS** |
| `arm64-v8a` | `libflutter.so` | 64-bit | `65536` (64 KB) | **PASS** |
| `arm64-v8a` | `libdatastore_shared_counter.so` | 64-bit | `16384` (16 KB) | **PASS** |
| `x86_64` | `app.so` (release) | 64-bit | `65536` (64 KB) | **PASS** |
| `x86_64` | `libflutter.so` | 64-bit | `65536` (64 KB) | **PASS** |
| `x86_64` | `libdatastore_shared_counter.so` | 64-bit | `16384` (16 KB) | **PASS** |
| `armeabi-v7a` / `x86` | `app.so`, `libflutter.so`, `libdatastore_shared_counter.so` | 32-bit | N/A | Exempt (32-bit) |

> **Re-verify** every `.so` inside the **final signed `app-release.aab`** once signing credentials are configured (before Feb 1, 2027 enforcement).

---

## 7. Plugin & Dependency Compatibility

Key resolved Android dependencies (`pubspec.lock`):
`firebase_core 4.2.1`, `firebase_crashlytics 5.0.5`, `firebase_messaging 16.0.4`, `supabase 2.8.0`, `supabase_flutter 2.9.1`, `google_maps_flutter 2.12.3`, `geolocator 14.0.2`, `health 13.3.1`, `permission_handler 12.0.1`, `image_picker 1.2.1`, `image_cropper 11.0.0`, `cached_network_image 3.4.1`, `flutter_cache_manager 3.4.5`, `google_fonts 8.0.1`, `audioplayers 6.5.1`, `vibration 3.1.4`, `battery_plus 7.0.0`, `package_info_plus 8.3.1`, `url_launcher 6.3.2`, `flutter_local_notifications 19.5.0`, `app_links 6.4.1`, `get 4.7.2` (GetX preserved!), `shared_preferences 2.5.4`, `timezone 0.10.1`, `http 1.6.0`.

- `file_picker` and `location` were already removed (resolves prior manifest collision).
- **Watch items:**
  - `androidx.security:security-crypto:1.1.0` ([build.gradle.kts:116](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/build.gradle.kts#L116)) is deprecated upstream — plan migration to Tink / DataStore + Keystore post-launch (do **not** swap blindly before launch).
  - Uncommitted Firebase/Google Services check: `android/app/google-services.json` lists **both** `com.example.elder_care` and `com.eldercare.app` with the **exact same `mobilesdk_app_id`** (`1:748836443201:android:a3b681ed5ee62a0b79a2c0`) and **empty `oauth_client` arrays**. This strongly suggests a manual JSON duplication rather than a real Firebase Console registration — regenerate via `flutterfire configure` after registering `com.eldercare.app` + release/upload/Play App Signing SHA-1 & SHA-256 fingerprints in Firebase!
  - Stray JVM crash dumps (`android/hs_err_pid*.log`, `android/replay_pid*.log`) exist in `android/` — safe to delete after review (gitignored).

---

## 8. Unresolved Code / Security Findings Carried Over from Prior Phases

Status re-checked directly against the current working tree on `2026-12-25`:

| ID | Status Today | Evidence / Note |
|---|---|---|
| `SOS-03` (multi-caregiver `.maybeSingle()`) | **FIXED (working tree + test)** | [sos_audit_test.dart:442](file:///c:/Users/Kartik/StudioProjects/elder_care/test/sos_audit_test.dart#L442) passes (`SOS-03: three linked caregivers -> all 3 pushed`) |
| `SOS-11b` (offline SOS push retry) | **OPEN (P1)** | [sos_audit_test.dart:710](file:///c:/Users/Kartik/StudioProjects/elder_care/test/sos_audit_test.dart#L710) still asserts offline failed push is permanently lost |
| `F-001` / `RG-05` (`MyFirebaseMessagingService.matchesActiveUser`) | **OPEN (P0/P1)** | [MyFirebaseMessagingService.kt:248](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/src/main/kotlin/com/eldercare/app/MyFirebaseMessagingService.kt#L248) still returns `true` when `targetReceiverId.isNullOrBlank()`; `alarm_missed` and `sos` do not call `matchesActiveUser` |
| `F-007` (dead `health_vitals` / `fitbit_connected` / `fall_detected` reads) | **OPEN (P1)** | 13 references remain in `caregiver_dashboard_controller.dart` and `statussection.dart` with zero writers — hide/remove or do not claim in Play Store listing/Data Safety |
| `RG-03` (UUID regex in `20261221010000`) | **OPEN (SQL)** | Line 957 still uses `^[0-9a-fA-F-]{36}$` instead of strict UUID pattern; confirm whether migrations `20261221000000`–`20261223010000` are applied live |
| `RG-04` (`messages_update_member` policy in `20261221010000`) | **OPEN (SQL)** | Line 382 still allows either chat member to update message rows broadly — verify live RLS |
| `F-009` (Release signing) | **OPEN (Blocker)** | `android/key.properties` absent; local `build.gradle.kts` still falls back to debug signing unless `CI=true` or `-PrequireReleaseSigning=true` |
| `F-011` (Kotlin `Log.w/e` PII) | **PARTIAL (P2)** | Dart `debugPrint` guarded in release; Kotlin `Log.w`/`Log.e` retained in release (e.g. `AlarmSyncHelper.kt:597`) |
| `F-014` (Secret rotation + commented Maps key) | **UNVERIFIED (Blocker)** | Confirm Cloudinary/Meta rotation, unsigned preset `dashsocial` disabled, and commented Maps key deleted |
| `delete-account` `caregiver_id` cleanup | **PARTIAL (P2)** | [delete-account/index.ts:191](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/functions/delete-account/index.ts#L191) deletes `alarm_instances` by `receiver_id`, not `caregiver_id` |
| Uncommitted changes (19 tracked files) | **UNCOMMITTED** | Must be reviewed, tested on device, and committed cleanly before cutting the signed release build; `supabase/functions/send-fcm` & `trigger-alarms` updated to `alarm_channel_v2` must be deployed in sync with the app |
