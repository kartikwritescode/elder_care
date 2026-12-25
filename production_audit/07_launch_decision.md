# ElderCare — Final Launch Decision (Phase 07)

> **Audit Date:** 25 December 2026  
> **Target Public Launch:** 27 January 2027 (33 calendar days remaining)  
> **Auditor Role:** Independent Senior QA Lead & Production Release Manager

---

## Decision: **`NO-GO`**

ElderCare is **NOT ready** for public Google Play Store deployment today.

Per the mandatory decision criteria, **`NO-GO`** is triggered because **critical security, data integrity, stability, compliance, and release blockers remain open** — and critical failures are never averaged away by the `55.2%` composite readiness indicator.

---

## Why the Application Is NOT Ready (Hard-Stop Reasons)

1. **Release Signing Blocker (`F-009` / `REL-02`):** `android/key.properties` does not exist. Both freshly built artifacts (`app-release.apk` and `app-release.aab`) are **signed with `CN=Android Debug`** and will be immediately rejected by Google Play Console.
2. **Live Backend & RLS Unverified (`V-01` / `LIVE-DB`):** On 25 December 2026, all live PostgREST endpoints (`/rest/v1/*`) timed out after 20s (`HTTP 000`) and Postgres TCP 5432 timed out, while GoTrue and Edge Functions responded normally. Because the last verified live DB audit (21 Dec) documented severe `OR true` PII/chat/linking leaks, live RLS isolation **cannot** be certified today.
3. **Critical/High Unresolved Security & Safety Code Defects:**
   - `sendSOS()` falsely displays `"SOS Request Sent"` when `0` caregivers are linked or pushes fail, returns silently when logged out, and has no offline retry queue (`SOS-01`/`05`/`09`/`11b`).
   - `SOSFab` is absent on Chat, Schedule, and Profile receiver tabs (`BUG-P04-05` / `A11Y-06`).
   - `MyFirebaseMessagingService.matchesActiveUser()` fails open on blank `targetReceiverId` (`RG-05` / `F-001`).
   - SQL & Edge Function authorization defects confirmed in repo: `V-02` (`record_dose_event` pre-auth lookup), `V-03` (`cloudinary-sign` avatar delete IDOR), `V-04` (`claim_missed_alarms` post-unlink alert), `V-05` (post-unlink `chat_members` persistence), `V-07`/`RG-04` (`messages_update_member`), and `RG-03` (loose UUID regex).
   - Live Edge Functions (`cloudinary-sign`, `delete-account`, `trigger-alarms`, `send-fcm`) predate Dec 25 code updates (`alarm_channel_v2`, `410` stale-token handling, timeouts).
4. **Firebase Configuration Defect (`REL-01`):** `android/app/google-services.json` duplicates `mobilesdk_app_id` across both `com.example.elder_care` and `com.eldercare.app` with empty `oauth_client` arrays.
5. **Play Store Compliance Blockers (`REL-05`–`REL-10`):** Public legal URLs (`https://eldercare.app/legal/privacy.html` & `data-deletion.html`) are unreachable (timeout / NXDOMAIN); `data-deletion.html:64` still holds a placeholder anon key; Play graphics/demo videos/declarations/reviewer accounts/DPDP legal review are pending.
6. **Build Hygiene & Unproven Hardware Paths:** `:app:lintDebug` fails with `1` `MissingTranslation` error (`values/secrets.xml:3`); **31 Deno Edge Function tests** have never run (`deno` not installed); **49 modified tracked files** remain uncommitted (release APK/AAB predates latest Phase 04 `lib/` edits); zero verified **2-device locked-phone** SOS, alarm, reboot, Doze, or live RLS E2E tests have completed.

---

## What IS Ready (Genuine Verified Progress)

- **Clean Dart/Flutter baseline:** `217 / 217` Flutter tests pass (24 files), `14 / 14` Kotlin JVM unit tests pass, `flutter analyze` has **0 errors / 0 warnings** (6 info lints).
- **Android 16 compliance in manifest & native libs:** `com.eldercare.app`, `targetSdk=36`, `USE_EXACT_ALARM` / `ACTIVITY_RECOGNITION` / `FGS location` removed, `health.READ_STEPS` + rationale/usage intents & `tel:`/`mailto:` verified resolving on `V2334`, 6/6 64-bit `.so` files 16 KB ELF aligned, `file_picker`/`tika` completely removed, `allowBackup="false"`, `usesCleartextTraffic="false"`, 0 private secrets in `libapp.so`.
- **Live Edge Function auth improvements:** `CLOUDINARY_*` and `CRON_SECRET` are now configured live; `send-fcm`, `cloudinary-sign`, `delete-account`, and `trigger-alarms` all return `HTTP 401` unauthenticated; legacy `alarm-cron` returns `HTTP 404`; GoTrue is `v2.200.0` (`HTTP 200`).
- **Physical device smoke check (`V2334`, API 36):** Release APK installed cleanly (`install -r`), non-debuggable, cold-launched in `1,362–1,638 ms`, zero crash exits, `alarm_channel_v2` / `missed_alarm_channel_v2` / `alarm_silent_channel_v2` active with `mBypassDnd=true` and legacy v1 channels deleted.
- **Discrepancies corrected:** Verified `dosage`/`instructions` (`BUG-P04-07`) and `weekly`/`tomorrow` Day 2 (`BUG-P04-08`) are already implemented in current source code.

---

## Conditions Required to Flip `NO-GO` → `CONDITIONAL GO` / `GO`

1. Restore/verify live Supabase DB & PostgREST health, fix & apply all P0 SQL/EF bugs (`V-02`–`V-05`, `V-07`, `V-08`, `V-10`–`V-12`, `RG-03`, `RG-04`), deploy latest Edge Functions, and pass authenticated cross-actor RLS tests (`run_live_security_suite.mjs`) + all **31 Deno tests**.
2. Fix `sendSOS()` truthfulness/offline queue, add SOS access across all 4 receiver tabs, and tighten `MyFirebaseMessagingService.matchesActiveUser()` (`RG-05`).
3. Fix `:app:lintDebug` (`translatable="false"` on `secrets.xml`), regenerate clean `google-services.json` via `flutterfire configure`, configure real upload keystore (`android/key.properties`), commit cleanly, and rebuild & verify upload-key-signed `.aab` + `.apk`.
4. Host `privacy.html` & `data-deletion.html` (with public anon key) on HTTPS, complete Play Console assets/videos/declarations, and confirm 14-day Closed Test gate status.
5. Pass the **2-device locked-phone** manual QA matrix (SOS, alarms, reboot, Doze, account switch, Health Connect, `tel:`/`mailto:`, avatar upload & full account deletion).

---

## Approval Gate

**Do not upload or publish anything.**  
Waiting for your explicit approval before beginning **Phase 08** remediation and release preparation.
