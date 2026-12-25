# Phase 06 — Pending Manual Actions & Launch Roadmap

> **Target Launch:** 27 January 2027 (**33 calendar days from 2026-12-25**)
> **Priority Order:** Complete Blockers (P0) first so Closed Testing starts no later than **~3–6 January 2027**.

---

## P0 — Hard Release Blockers (Your Action Required)

### 1. Signing Keystore & `android/key.properties`
- Generate a dedicated **upload keystore** (never overwrite an existing one!):
  ```powershell
  keytool -genkey -v -keystore C:\secure-vault\eldercare-upload-keystore.jks `
    -keyalg RSA -keysize 2048 -validity 10000 -alias upload
  ```
- Store **encrypted offline backups** of both the `.jks` file and passwords (losing the upload key is painful; losing passwords blocks updates).
- Copy [android/key.properties.example](file:///c:/Users/Kartik/StudioProjects/elder_care/android/key.properties.example) → `android/key.properties` (gitignored) and populate real paths/passwords.
- Add equivalent GitHub Actions secrets (`KEYSTORE_*`) if building in CI.

### 2. Firebase, Google Cloud Maps & OAuth Registration (`com.eldercare.app`)
- In **Firebase Console** (`eldercare-3db06`):
  - Register `com.eldercare.app` as a **dedicated Android app** (do **not** reuse `com.example.elder_care`'s entry).
  - Add SHA-1 & SHA-256 fingerprints for your **upload key**, and later your **Play App Signing key** once enrolled.
  - Re-run `flutterfire configure` to regenerate clean `android/app/google-services.json` and `lib/firebase_options.dart` (confirm `oauth_client` is populated for Google Sign-In!).
- In **Google Cloud Console**:
  - Restrict the active Maps API key (`AIza...ZbR0`) to Android package `com.eldercare.app` + SHA-1 fingerprints (upload + Play App Signing), restricted to Maps SDK for Android.
  - **Revoke/delete** the commented-out legacy key in `android/app/src/main/res/values/secrets.xml` and remove the comment line.
- In **Meta Developer Console / Supabase Auth**:
  - Reset Meta App Secret (if not already done from `SECURITY_REMEDIATION_PHASE1.md`), store **only** in Supabase Auth → Facebook, and register `com.eldercare.app` + Android release key hash.
  - Confirm **Email Confirmation** is **ON** and password policy (≥ 8 chars + HIBP check) is enabled in Supabase Auth.

### 3. Secrets Rotation, Migrations & Edge Function Deployment (Supabase)
- Confirm completion of [SECURITY_REMEDIATION_PHASE1.md](file:///c:/Users/Kartik/StudioProjects/elder_care/SECURITY_REMEDIATION_PHASE1.md):
  - Revoke old Cloudinary key/secret; disable/sign unsigned preset `dashsocial`; set `CLOUDINARY_CLOUD_NAME`, `CLOUDINARY_API_KEY`, `CLOUDINARY_API_SECRET`, `CRON_SECRET`, and `ALERT_WEBHOOK_URL` in Supabase Edge Function secrets.
  - Remove legacy `FIREBASE_SERVER_KEY` if unused.
- Fix & apply pending migrations in order (`20261221000000`–`20261223010000`), paying special attention to `RG-03` (strict UUID regex at `20261221010000:957`) and `RG-04` (`messages_update_member` at `:382`).
- Deploy updated Edge Functions (`send-fcm`, `trigger-alarms`, `cloudinary-sign`, `delete-account`) so `alarm_channel_v2` matches the Android app!
- Run `deno test` on Edge Functions and `node supabase/tests/run_live_security_suite.mjs` against the live project.

### 4. Host Legal Pages & Create `env/prod.json`
- Purchase/choose your owned HTTPS domain (if `eldercare.app` is not yours).
- Insert your **public Supabase anon key** (never service role!) into [legal/data-deletion.html:64](file:///c:/Users/Kartik/StudioProjects/elder_care/legal/data-deletion.html#L64).
- Host both [legal/privacy.html](file:///c:/Users/Kartik/StudioProjects/elder_care/legal/privacy.html) and [legal/data-deletion.html](file:///c:/Users/Kartik/StudioProjects/elder_care/legal/data-deletion.html) publicly over HTTPS (verify HTTP 200, no login wall).
- Confirm `supabase/functions/_shared/cors.ts` allows your hosted HTTPS domain so the self-service web deletion form works.
- Copy [env/prod.example.json](file:///c:/Users/Kartik/StudioProjects/elder_care/env/prod.example.json) → `env/prod.json` with real `SUPABASE_ANON_KEY`, `PRIVACY_POLICY_URL`, and `DATA_DELETION_URL`.

### 5. Play Console Account Type, Assets & Declarations
- **Verify Play Console developer account type:**
  - Personal created ≥ Nov 13, 2023? → **12+ testers × 14 continuous days** Closed Test required!
  - Organization / D-U-N-S required for Health Apps? → Start verification **immediately**.
- **Produce missing graphic assets:**
  - **512×512 PNG** store icon (current `eldercare_logo.png` is 386×386!).
  - **1024×500** feature graphic.
  - **2–8 clean phone screenshots** (no test PII, no fake medical readings).
- **Record 3–4 unlisted YouTube demo videos:**
  1. `ACCESS_BACKGROUND_LOCATION` (disclosure → "Allow all the time" → closed-app Safe Zone alert).
  2. `health.READ_STEPS` (Health Connect disclosure → OS grant → steps visible).
  3. `FOREGROUND_SERVICE_SPECIAL_USE` (alarm fires from killed/locked state → ringing → dismiss stops service).
  4. `USE_FULL_SCREEN_INTENT` (if requested by Play Console).
- **Prepare Play Console reviewer demo accounts** (1 linked Caregiver + 1 Care Receiver, email verified, realistic demo data, no 2FA).
- **Submit Play Console forms:** Store listing (with non-medical/call 112 disclaimer), Privacy Policy URL, Data Safety (with web Deletion URL), Health Apps, Health Connect, Background Location, FGS `specialUse`, FSI, IARC Content Rating, Target Audience (18+), Ads (`No`).

---

## P1 — Code & Device Verification Before Production Upload

1. **Review & commit the 19 uncommitted modified files** on `release/production-readiness` (currently backed up in tag `recovery/pre-phase06-20261225` + scratch diff).
2. **Fix/decide on open P0/P1 code items** (require your approval before Phase 07 edits):
   - Tighten `MyFirebaseMessagingService.matchesActiveUser()` (fail-closed on blank `targetReceiverId`; guard `alarm_missed` / `sos`).
   - Decide whether to add offline SOS push retry queue (`SOS-11b`).
   - Update `delete-account` to also clear `alarm_instances.caregiver_id` on caregiver deletion.
   - Make `build.gradle.kts` fail-closed unconditionally on missing release signing (prevent accidental debug-signed local AABs).
   - Remove dead `health_vitals`/`fitbit_connected`/`fall_detected` UI or keep excluded from Play listing & declarations.
   - Remove unused `android/app/src/main/res/raw/alarm.mp3` (241 KB) or wire it with `keep.xml`.
3. **Build signed release AAB** (see [06_release_build_report.md](file:///c:/Users/Kartik/StudioProjects/elder_care/production_audit/06_release_build_report.md#L56)), verify cert ≠ `CN=Android Debug`, and re-verify 16 KB ELF alignment on all `.so` files inside the `.aab`.
4. **Run Real-Device Smoke Matrix (Android 12–16, locked phones, 2 devices):**
   - Email signup + confirmation, Google/Facebook Sign-In, role selection, invite/consent linking.
   - Locked-phone SOS (1 caregiver, 2 caregivers, 0 caregivers, airplane mode + reconnect).
   - Medication alarm from locked/killed state, reboot persistence, `SCHEDULE_EXACT_ALARM` denied fallback, `USE_FULL_SCREEN_INTENT` denied fallback.
   - Account switch / logout isolation (zero stale pushes/alarms/geofences).
   - Background Safe Zone transition + headless sync.
   - Health Connect `READ_STEPS` grant & `ViewPermissionUsageActivity` screen check.
   - `tel:` dialer & `mailto:` support intents.
   - Avatar upload + replace + full in-app & web account deletion.
   - Release `adb logcat` check (confirm zero leaked emails, tokens, passwords, GPS coordinates).

---

## P2 — Legal, Operational & Post-Launch Polish

- **Indian privacy lawyer review** (DPDP Act 2023 / DPDP Rules 2025, lawful guardian consent, CDSCO non-medical check, DPAs, cross-border transfers).
- **Database backups & restore drill:** Confirm Supabase Pro+ plan, enable nightly off-site `pg_dump`, execute & document a restore drill (`docs/runbooks/release-rollback.md`).
- **Delete stray JVM crash logs** (`android/hs_err_pid*.log`, `android/replay_pid*.log`).
- **Android adaptive icons** (`mipmap-anydpi-v26/`) for crisp modern launcher appearance.
- **Bundle Nunito fonts** locally instead of runtime `google_fonts` fetch (offline reliability + tighter privacy).
- **Migrate off `androidx.security:security-crypto:1.1.0`** (deprecated) and move custom URI OAuth redirects to verified **HTTPS App Links (`autoVerify="true"`)**.
- **Clean up remaining 7 `flutter analyze` info hints** and scrub `Log.w/e` URLs in `AlarmSyncHelper.kt:597`.
