# ElderCare — Final Release Artifact Inspection Report (Phase 07)

> **Audit Date:** 25 December 2026  
> **Build Command:** `flutter build apk --release --dart-define=APP_ENV=prod` & `flutter build appbundle --release --dart-define=APP_ENV=prod`  
> **Status:** **`NOT UPLOADABLE — DEBUG-SIGNED & PREDATES LATEST PHASE 04 EDITS`**

---

## 1. Artifact Paths, Sizes & SHA-256 Checksums

| Artifact | Path | Exact Size | Timestamp (Local) | SHA-256 Checksum |
|---|---|---:|---|---|
| **Release APK** | `build\app\outputs\flutter-apk\app-release.apk` | `102,747,454 B` (`97.99 MB`) | `2026-12-25T12:56:51` | `DF5C9D75C23044B9A25150555100670C72CB68A9F235CE46620B5D857A5D72A9` |
| **Release AAB** | `build\app\outputs\bundle\release\app-release.aab` | `168,503,881 B` (`160.70 MB`) | `2026-12-25T12:59:05` | `72FCE8DA7A3A89779C38BC45492FA2BBF7D6CCC230CAF6F1EBA0FA3792833250` |
| **R8 Mapping File** | `build\app\outputs\mapping\release\mapping.txt` | `29,346,250 B` (`27.99 MB`) | `2026-12-25` | *(archive with release tag once signed)* |

> **Source-vs-Artifact Drift Note:** While this audit was executing, additional Phase 04 edits (`notification_service.dart`, `auth_controller.dart`, `policies_screen.dart`, `help_support_screen.dart`, `help_support_controller.dart`, and 2 new test files) were present in the working tree **after** the `12:59` build finished. A fresh **upload-key-signed** rebuild must be produced after committing cleanly.  
> *(Note: AAB grew from `82.4 MB` to `160.7 MB` because `ndk.debugSymbolLevel = "FULL"` embeds native debug symbols for Play Console crash symbolication — Google Play strips them before delivery to end users.)*

---

## 2. Identity, Versioning & Signing Inspection

| Property | Value | Tool Used | Verdict |
|---|---|---|---|
| **Package ID (`applicationId`)** | `com.eldercare.app` | `aapt2 dump badging` & merged manifest | **PASS** |
| **Version Name** | `1.0.0` | `aapt2 dump badging` & `pubspec.yaml` | **PASS** |
| **Version Code** | `1` | `aapt2 dump badging` & `pubspec.yaml` | **PASS** (first upload only) |
| **minSdk / targetSdk / compileSdk** | `26` / `36` / `36` (Android 16) | `aapt2 dump badging` | **PASS** (meets mandatory Play API 36 requirement) |
| **APK Signing Certificate** | `CN=Android Debug` (`SHA256: e7a7b41669d92d9b795fd1489869c30c76bbcef8927432b4e801720eefa9c166`) | `apksigner verify --print-certs` | **FAIL (BLOCKER)** |
| **AAB Signing Certificate** | `CN=Android Debug` (`SHA256: E7:A7:B4:16:69:D9:2D:9B:79:5F:D1:48:98:69:C3:0C:76:BB:CE:F8:92:74:32:B4:E8:01:72:0E:EF:A9:C1:66`, `SHA256withRSA`, valid `2024-11-09`–`2054-11-02`) | `keytool -printcert -jarfile` | **FAIL (BLOCKER)** |
| **`android/key.properties` present?** | `False` | `Test-Path` | **FAIL (BLOCKER)** |

---

## 3. Production Configuration & Security Flags

| Check | Result | Verdict |
|---|---|---|
| `application-debuggable` in APK | **Absent** (`V2334` confirms `pkgFlags=[ HAS_CODE ALLOW_CLEAR_USER_DATA ]`) | **PASS** |
| `android:allowBackup` | `"false"` | **PASS** |
| `android:usesCleartextTraffic` | `"false"` | **PASS** |
| `android:enableOnBackInvokedCallback` | `"true"` | **PASS** |
| `isMinifyEnabled` / `isShrinkResources` | `true` / `true` | **PASS** |
| `AppLogger.installReleaseDebugPrintGuard()` | Active in `lib/main.dart:20` | **PASS** |
| ProGuard Kotlin `Log.v/d/i` stripping | Present (`proguard-rules.pro`); `Log.w/e` retained (`AlarmSyncHelper.kt:597`) | **WARN (P2)** |
| `firebase_messaging` default channel ID | `"alarm_channel_v2"` (matches Kotlin/Dart; **must redeploy Edge Functions to match!**) | **WARN (drift)** |
| `google-services.json` | Lists **both** `com.example.elder_care` & `com.eldercare.app` with same `mobilesdk_app_id` and `oauth_client: []` | **FAIL (BLOCKER)** |
| `secrets.xml` active & commented Maps keys | 1 active key + 1 commented legacy key (`AIza...REDACTED`) | **WARN / LINT ERROR (`MissingTranslation`)** |
| `env/prod.json` / `env/staging.json` | `False` / `False` (built using `constants.dart` fallback + `APP_ENV=prod`) | **WARN (manual)** |
| Deep link `io.supabase.flutter://` | `android:autoVerify="false"` | **WARN (P2 — `F-012`)** |

---

## 4. Permissions & Manifest Integrity (`manifest-merger-release-report.txt` & `aapt2`)

| Permission / Declaration | Present in Release Artifact? | Status |
|---|---:|---|
| `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION` | Yes | **OK** |
| `ACCESS_BACKGROUND_LOCATION` | Yes | **OK (Play Console declaration + video required)** |
| `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SPECIAL_USE` (`AlarmService`) | Yes | **OK (Play Console declaration + video required)** |
| `FOREGROUND_SERVICE_LOCATION` / `GeolocatorLocationService` / `FlutterLocationService` | **0 (Removed)** | **PASS** |
| `USE_EXACT_ALARM` | **0 (Removed)** | **PASS** |
| `ACTIVITY_RECOGNITION` | **0 (Removed)** | **PASS** |
| `SCHEDULE_EXACT_ALARM` | Yes | **OK (Android 14+ denied-by-default UX check)** |
| `USE_FULL_SCREEN_INTENT` | Yes | **OK (Play Console declaration required)** |
| `POST_NOTIFICATIONS` | Yes | **OK** |
| `RECEIVE_BOOT_COMPLETED`, `LOCKED_BOOT_COMPLETED`, `SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED` | Yes | **PASS** |
| `WAKE_LOCK`, `MODIFY_AUDIO_SETTINGS`, `VIBRATE`, `INTERNET`, `ACCESS_NETWORK_STATE`, `c2dm.RECEIVE` | Yes | **OK** |
| `android.permission.health.READ_STEPS` | Yes | **PASS (Health Connect declaration + video required)** |
| `ACTION_SHOW_PERMISSIONS_RATIONALE` / `VIEW_PERMISSION_USAGE` | Yes (verified resolving on `V2334`!) | **PASS** |
| `<queries>` `ACTION_DIAL` (`tel:`), `ACTION_SENDTO` (`mailto:`) | Yes (verified resolving on `V2334`!) | **PASS** |

---

## 5. Native Libraries & 16 KB Page-Size ELF Alignment (`app-release.aab`)

| Library | ABI | File Size (B) | `PT_LOAD` Alignment(s) | 16 KB Ready? |
|---|---|---:|---|---|
| `base/lib/arm64-v8a/libapp.so` | `arm64-v8a` | `9,175,984` | `65536, 65536, 65536` | **PASS** |
| `base/lib/arm64-v8a/libdatastore_shared_counter.so` | `arm64-v8a` | `7,112` | `16384, 16384, 16384` | **PASS** |
| `base/lib/arm64-v8a/libflutter.so` | `arm64-v8a` | `11,107,920` | `65536, 65536, 65536` | **PASS** |
| `base/lib/x86_64/libapp.so` | `x86_64` | `9,503,664` | `65536, 65536, 65536` | **PASS** |
| `base/lib/x86_64/libdatastore_shared_counter.so` | `x86_64` | `6,224` | `16384, 16384` | **PASS** |
| `base/lib/x86_64/libflutter.so` | `x86_64` | `12,344,472` | `65536, 65536, 65536` | **PASS** |
| `base/lib/armeabi-v7a/*.so` (3 libs) | `armeabi-v7a` | `18,308,628` | 32-bit | Exempt |

- **`flutter_assets` entries:** `373`
- **`BUNDLE-METADATA` entries:** `9`
- **Apache Tika (`file_picker` vuln) XML files:** **`False` (0 hits)**
- **Masked Secret Scan (`arm64-v8a/libapp.so`):** `service_role: 0`, `fbsecret: 0`, `cloudinary_secret_literal: 0`, `dashsocial: 0`, `com.example.elder_care: 0`, `AIza: 1` (expected public Firebase client key), `supabase_url: 6`, `com.eldercare.app: 1`.

---

## 6. Release APK Installation Verification

- **`vivo V2334` (`10BE4D0E3M000AX`, Android 16 / API 36):** `adb install -r` → **`Success`** (preserved existing data; `DEBUGGABLE` removed; cold start `1,362–1,638 ms`; PID `14752` alive; v2 alarm channels created with `mBypassDnd=true` and v1 deleted; 0 crashes/ANRs).
- **`emulator-5554` (Android 15 / API 35):** `adb install -r` → **`FAIL`** (`INSTALL_FAILED_VERSION_DOWNGRADE`: existing installed versionCode `4001` > `1`).
