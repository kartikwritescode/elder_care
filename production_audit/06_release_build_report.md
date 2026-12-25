# Phase 06 — Release Build & Verification Report

> **Verification Date:** 2026-12-25
> **Branch / Commit:** `release/production-readiness` (`e1e966a` + 19 modified tracked files, uncommitted)
> **Build Machine:** Windows, JDK `17.0.12`, Flutter `3.38.9` / Dart `3.10.8`, Disk free: `31.13 GB`

---

## 1. Automated Verification Results

| Command | Result | Exit Code | Key Output / Evidence |
|---|---|---|---|
| `flutter analyze --no-fatal-infos` | **PASS** | `0` | **0 errors, 0 warnings**, 7 info hints (21.8s) |
| `flutter test --reporter expanded` | **PASS** | `0` | **206 / 206 tests passed!** (1m 10s; includes `release_readiness_test.dart`, `sos_audit_test.dart`, `notifications_and_channels_test.dart`, `profile_and_invite_flow_test.dart`, `realtime_sync_lifecycle_test.dart`) |
| `gradlew.bat :app:testDebugUnitTest --no-daemon` | **PASS** | `0` | `TEST-com.eldercare.app.AlarmSchedulerTest.xml`: **14 tests, 0 failures, 0 errors, 0 skipped** |
| `gradlew.bat :app:processReleaseMainManifest --no-daemon` | **PASS** | `0` | Fresh merged release manifest generated (`package="com.eldercare.app"`, `versionCode="1"`, `versionName="1.0.0"`, `minSdkVersion="26"`, `targetSdkVersion="36"`, `BUILD SUCCESSFUL in 3m 56s`) |
| `gradlew.bat :app:bundleRelease -PrequireReleaseSigning=true --no-daemon` | **BLOCKED (Expected)** | `1` | Failed cleanly at `android/app/build.gradle.kts:81`: `Release signing credentials required (android/key.properties or KEYSTORE_* env vars).` — **intentionally did NOT fall back to debug signing** |
| `flutter build appbundle --release` (signed) | **NOT RUN (Blocked)** | — | Blocked until real upload keystore + `android/key.properties` (or `KEYSTORE_*` env vars) and `env/prod.json` are provided |
| `flutter build apk --release` (internal testing) | **NOT RUN (Blocked)** | — | Blocked on the same signing credentials + `env/prod.json` |
| `deno test` (Edge Functions) | **NOT RUN** | — | Not run in this phase (`deno` check/CI required before deploying EFs) |

---

## 2. Release Signing Inspection

| Check | Status | Details |
|---|---|---|
| `android/key.properties` exists? | **NO (`False`)** | Required for local signed release builds |
| `KEYSTORE_*` env vars configured? | **NO** | Required for CI signed release builds (`KEYSTORE_PATH`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`) |
| Upload keystore (`.jks` / `.keystore`) present? | **NO** | Must be generated safely and backed up offline (never committed — `.gitignore` covers `*.jks`, `*.keystore`, `android/key.properties`) |
| Local debug fallback risk (`build.gradle.kts:84-89`) | **WARN** | Running plain `flutter build appbundle --release` **without** `CI=true` or `-PrequireReleaseSigning=true` silently signs with `signingConfigs.getByName("debug")`, which Google Play rejects! Recommend making release signing fail-closed unconditionally for bundle/release builds once approved |
| Play App Signing | **Pending** | Enroll during first Play Console upload; add **Play App Signing key** SHA-1/SHA-256 (in addition to upload key) to Firebase & Google Maps API key restrictions |

---

## 3. Environment & Integration Config Inspection (Secrets Masked)

| Config File | Present? | Gitignored? | Notes |
|---|---|---|---|
| `env/prod.json` | **NO (`False`)** | Yes | Copy from [env/prod.example.json](file:///c:/Users/Kartik/StudioProjects/elder_care/env/prod.example.json) and populate real `SUPABASE_ANON_KEY`, `PRIVACY_POLICY_URL`, and `DATA_DELETION_URL` |
| `env/staging.json` | **NO (`False`)** | Yes | Optional staging project config |
| `android/app/google-services.json` | **YES** | Yes | Project `eldercare-3db06` (`748836443201`). **ISSUE:** Contains **both** `com.example.elder_care` and `com.eldercare.app` with identical `mobilesdk_app_id` and **empty `oauth_client` arrays** — regenerate via `flutterfire configure` after proper Firebase Console app registration! |
| `lib/firebase_options.dart` | **YES** | Yes | Android points to `1:748836443201:android:a3b681ed5ee62a0b79a2c0` (same ID currently duplicated in `google-services.json`). Re-run `flutterfire configure` to ensure dedicated app entry for `com.eldercare.app` |
| `android/app/src/main/res/values/secrets.xml` | **YES** | Yes | Active `google_maps_api_key` (`AIza...ZbR0`, len 39) + **commented-out legacy key** (`AIza...[REDACTED]`). Verify Android app restriction (`com.eldercare.app` + SHA-1) and delete/revoke legacy key |
| `lib/app/utils/constants.dart` | **YES** | Yes | Public client values only (Supabase URL, anon key, Cloudinary cloud name `dwfowhzwn`, Google OAuth client IDs, FB app ID, base64 SHA-1). **No private secrets found** |
| Supabase Edge Function secrets | **Unverified live** | Server-side | Must confirm `CLOUDINARY_CLOUD_NAME`, `CLOUDINARY_API_KEY`, `CLOUDINARY_API_SECRET`, `CRON_SECRET`, `FIREBASE_SERVICE_ACCOUNT`, and optional `ALERT_WEBHOOK_URL` are set live (and legacy `FIREBASE_SERVER_KEY` removed) |

---

## 4. Dart Analyzer Info Hints (Non-Blocking, 0 Errors / 0 Warnings)

1. `lib/app/utils/constants.dart:1:7` — `camel_case_types` (`constants`)
2. `lib/modules/auth/views/login_screen.dart:15:5` — `library_private_types_in_public_api`
3. `lib/modules/auth/views/role_selection_screen.dart:8:7` — `use_key_in_widget_constructors`
4. `lib/modules/auth/views/role_selection_screen.dart:10:3` — `library_private_types_in_public_api`
5. `lib/modules/auth/views/signup_screen.dart:14:3` — `library_private_types_in_public_api`
6. `lib/modules/care_receiver/views/carereciever_dashboard.dart:581:10` — `non_constant_identifier_names` (`ReceiverHeaderSection`)
7. `lib/modules/events/widgets/add_edit_event_dialog.dart:204:23` — `deprecated_member_use` (`value` → `initialValue`)

---

## 5. Exact Release Build Commands (Once Keystore & `env/prod.json` Exist)

```powershell
# 1. Production Signed App Bundle (with Dart obfuscation & symbol split)
flutter build appbundle --release `
  --dart-define-from-file=env/prod.json `
  --obfuscate `
  --split-debug-info=build/symbols/1.0.0+1

# 2. Internal Testing Signed APK (optional, same production signing & env)
flutter build apk --release `
  --dart-define-from-file=env/prod.json `
  --obfuscate `
  --split-debug-info=build/symbols/1.0.0+1

# 3. Verify signing certificate is NOT CN=Android Debug
keytool -printcert -jarfile build/app/outputs/bundle/release/app-release.aab
```

**Do NOT forget to archive per release tag:**
- `build/app/outputs/mapping/release/mapping.txt` (R8 ProGuard mapping — upload to Play Console & Crashlytics)
- `build/symbols/1.0.0+1/` (Dart obfuscation symbols)
- Native debug symbols (automatically bundled inside `.aab` via `ndk.debugSymbolLevel = "FULL"`)

**Post-build artifact checks before uploading:**
1. Confirm cert DN is your **upload key**, NOT `CN=Android Debug`.
2. Re-verify 16 KB ELF `PT_LOAD` alignment on **every** 64-bit `.so` inside `build/app/outputs/bundle/release/app-release.aab` (Feb 1, 2027 enforcement).
3. Verify `bundletool` / internal track install works with `isShrinkResources = true` (icons, alarm audio, notifications, Health Connect, Google Maps tiles, Google/Facebook Sign-In).
