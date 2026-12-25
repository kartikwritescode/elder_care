# ElderCare — Phase 6: Android Release & Google Play Store Readiness

> **Date:** 2026-12-25  
> **Target Package:** `com.eldercare.app`  
> **Official Policy Sources Verified Online (2026-12-25):**  
> - Google Play target API level requirements (effective Aug 31, 2026: **API 36 / Android 16** for new apps & updates)  
> - Google Play 16 KB memory page size requirement (hard enforcement **Feb 1, 2027** for 64-bit native `.so` targeting API 35+)  
> - Google Play Account Deletion policy (both in-app deletion path AND public web deletion link in Data Safety)

---

## 1. Android Release Configuration Audit

| Setting | Current Value | Official Requirement | Status |
|---|---|---|---|
| `applicationId` / `namespace` | `com.eldercare.app` | Valid reverse-DNS ID | **PASS** |
| App name (`android:label`) | `ElderCare` | Clear, matches listing | **PASS** |
| `versionName` / `versionCode` | `1.0.0` / `1` (`pubspec.yaml`) | Monotonic integer (`1` valid for first upload) | **PASS** |
| `minSdk` | `26` (Android 8.0) | Health Connect & notification channels compatible | **PASS** |
| `targetSdk` | `36` (Android 16) | **API 36 mandatory since Aug 31, 2026** | **PASS** |
| `compileSdk` | `36` | Matches `targetSdk` | **PASS** |
| `isMinifyEnabled` / `isShrinkResources` | `true` / `true` | Recommended for release | **PASS** |
| `proguard-rules.pro` | Keeps ElderCare components, strips `Log.v/d/i` | Keep `mapping.txt` per release | **PASS** (`Log.w/e` still kept) |
| `ndk.debugSymbolLevel` | `"FULL"` | Play symbolication (Play strips before delivery) | **PASS** |
| 16 KB ELF alignment (Feb 1, 2027) | All 6 64-bit `.so` aligned (Phase 07 check: `16384`/`65536`) | Required Feb 1, 2027 | **PASS** (re-verify on final signed AAB) |
| `android:allowBackup` | `"false"` | Prevents leaking tokens/health prefs via ADB/cloud backup | **PASS** |
| `android:usesCleartextTraffic` | `"false"` | HTTPS-only networking | **PASS** |
| `android:enableOnBackInvokedCallback` | `"true"` | Predictive back Android 14–16 | **PASS** |
| Release signing (`android/key.properties`) | **MISSING** (debug fallback in `build.gradle.kts:84-89`) | Upload keystore mandatory (Play rejects `CN=Android Debug`) | **FAIL (Blocker — `EC-001`)** |
| `android/app/google-services.json` | Duplicates `mobilesdk_app_id` across `com.example.elder_care` & `com.eldercare.app`, `oauth_client: []` | Clean package-specific app + OAuth SHA-1 | **FAIL (Blocker — `EC-006`)** |
| `android/app/src/main/res/values/secrets.xml` | Active Maps key + commented legacy key; missing `translatable="false"` | Clean Lint + package/SHA-1 restriction | **FAIL (`EC-029`, `EC-005`)** |
| Deep links (`io.supabase.flutter://`) | `autoVerify="false"` custom scheme | Verified HTTPS App Links recommended | **WARN (`EC-030`)** |
| `:app:lintDebug` | Re-running in Phase 6 (`task-112`) | Zero lint errors recommended | **PENDING RESULT** |

---

## 2. Manifest Permissions Requiring Play Console Declarations

| Permission / Declaration | Present? | Play Console Declaration & Evidence Required |
|---|---|---|
| `ACCESS_BACKGROUND_LOCATION` | Yes | **YES** — Prominent disclosure + **unlisted YouTube demo video** (closed-app Safe Zone alert) |
| `android.permission.health.READ_STEPS` | Yes | **YES** — Health Connect declaration + **demo video** + rationale/usage intents (both verified resolving on `V2334`) |
| `FOREGROUND_SERVICE_SPECIAL_USE` (`AlarmService`) | Yes | **YES** — FGS `specialUse` subtype explanation + **demo video** (killed/locked alarm ringing & stop) |
| `USE_FULL_SCREEN_INTENT` | Yes | **YES** — Declare medication/emergency alarm justification (Android 14+ may reject by default; app has readiness banner) |
| `SCHEDULE_EXACT_ALARM` | Yes | No restricted policy form (unlike removed `USE_EXACT_ALARM`), but user-facing Settings prompt required on Android 14+ |
| `POST_NOTIFICATIONS` | Yes | Runtime prompt (Android 13+) |
| `RECEIVE_BOOT_COMPLETED` / `LOCKED_BOOT_COMPLETED` | Yes | Direct Boot alarm recovery (`AlarmBootReceiver`) |
| `FOREGROUND_SERVICE_LOCATION` / `GeolocatorLocationService` | **Removed (`tools:node="remove"`)** | **PASS** — avoids unapproved FGS location declaration |
| `USE_EXACT_ALARM` / `ACTIVITY_RECOGNITION` | **Removed** | **PASS** |
| `<queries>` `tel:` / `mailto:` / `com.google.android.apps.healthdata` | Yes | Verified resolving on `V2334` (Android 16) |

---

## 3. Store Listing, Privacy, Data Safety & Account Deletion

| Requirement | Status | Details |
|---|---|---|
| Privacy Policy URL (`https://eldercare.app/legal/privacy.html`) | **FAIL (Blocker — `EC-003`)** | Live `GET` returned `HTTP 000` (unreachable). File exists locally at `legal/privacy.html`. |
| Account Deletion — In-app path | **PASS (code)** | `delete-account` Edge Function + UI button exist (`EC-012` caregiver reference cleanup to fix in Phase 7). |
| Account Deletion — Web link (`data-deletion.html`) | **FAIL (Blocker — `EC-003`)** | Live `GET` returned `HTTP 000`; `legal/data-deletion.html:64` still holds placeholder anon key. |
| Data Safety form accuracy | **WARN (`EC-017`)** | Exclude unimplemented `health_vitals`/`fall_detected`/`fitbit` claims; declare location, steps, messages, medications, email/name/phone, crash logs, FCM tokens. |
| Non-medical / `call 112` disclaimer | **PASS (drafted)** | Present in `docs/play_store_listing.md` and in-app SOS snackbar. |
| Store graphics (512×512 icon, 1024×500 graphic, 2–8 screenshots) | **PENDING (Manual — `EC-004`)** | Current logo asset is 386×386. |
| Reviewer demo accounts (1 linked Caregiver + 1 Receiver) | **PENDING (Manual — `EC-004`)** | Required in Play Console **App Access** (no 2FA). |
| Personal account 14-day × 12-tester Closed Test gate | **CHECK REQUIRED** | Mandatory for personal developer accounts created on/after Nov 13, 2023. |
| Adaptive launcher icons (`mipmap-anydpi-v26/`) | **Low / Polish** | Recommended for modern Android launchers. |
| Legal / DPDP Act 2023 review | **PENDING (Manual)** | Recommended before public launch in India. |
