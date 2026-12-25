# Phase 04 — Regression Test Results

> **Date:** 2026-12-25  
> **Branch:** `release/production-readiness` (Recovery tag: `recovery/pre-phase04-qa`)  
> **Working Tree Preserved:** Yes (all pre-existing uncommitted changes preserved untouched; concurrent workspace edits were also preserved and included in the final test run).

---

## 1. Pre-Fix vs. Post-Fix Automated Verification

| Check | Pre-Fix Baseline | Post-Fix Regression | Result |
|---|---|---|---|
| `flutter analyze --no-fatal-infos` | `0` errors, `0` warnings, `7` info issues (`21.9s`) | **`0` errors, `0` warnings, `6` info issues (`33.9s`)** | **PASS** |
| `flutter test --reporter=compact` | `206 / 206 PASS` (`1m 13s`) | **`217 / 217 PASS` (`26s`)** *(includes 7 new tests in `test/phase04_qa_fixes_test.dart`)* | **PASS** |
| `android/gradlew.bat :app:testDebugUnitTest --no-daemon` | `14 / 14 PASS` (after clearing stale `build/app/intermediates/assets/debug/mergeDebugAssets`) | `14 / 14 PASS` *(no Kotlin/Android files edited in Phase 04)* | **PASS** |
| Live Supabase `anon` RLS & EF Auth Probe | 22/22 private tables `HTTP 401`, 4/4 EFs `HTTP 401`, `alarm-cron` `HTTP 404` | Unchanged (no backend files modified) | **PASS** |

---

## 2. New Regression Tests Added (`test/phase04_qa_fixes_test.dart`)

| Test | Bug Covered | Result |
|---|---|---|
| `classifies retryable 504/network/timeout errors as transient` | `BUG-P04-02` | **PASS** |
| `does not classify PKCE or auth credential errors as transient` | `BUG-P04-02` | **PASS** |
| `handleAuthStreamError suppresses Sign-In Error snackbar for background 504` | `BUG-P04-02` | **PASS** |
| `handleAuthStreamError shows snackbar for PKCE code-verifier error` | `BUG-P04-02` | **PASS** |
| `PoliciesScreen sets dark statusBarIconBrightness` | `BUG-P04-03` | **PASS** |
| `HelpSupportScreen sets dark statusBarIconBrightness` | `BUG-P04-03` | **PASS** |
| `references My Caregivers / Invite Code and omits removed UI paths` | `BUG-P04-04` | **PASS** |

> Note: `BUG-P04-01` (`unawaited(syncFcmToken())` + 10s timeouts inside `NotificationService`) was verified via code diff, `flutter analyze`, and full `flutter test` regression; rebuild & reinstall onto `emulator-5554` is queued for Phase 05 to confirm cold-start splash timing under simulated timeout.

---

## 3. Remaining Analyzer Info Items (Non-Blocking)

```text
info - lib\app\utils\constants.dart:1:7 - camel_case_types
info - lib\modules\auth\views\login_screen.dart:15:5 - library_private_types_in_public_api
info - lib\modules\auth\views\role_selection_screen.dart:8:7 - use_key_in_widget_constructors
info - lib\modules\auth\views\role_selection_screen.dart:10:3 - library_private_types_in_public_api
info - lib\modules\auth\views\signup_screen.dart:14:3 - library_private_types_in_public_api
info - lib\modules\care_receiver\views\carereciever_dashboard.dart:581:10 - non_constant_identifier_names
```

---

## 4. Prior Phase Findings Re-Verification Summary

| Prior Finding | Current Status | Evidence |
|---|---|---|
| `F-006` (Health Connect `READ_STEPS` & intents) | **Resolved on device (`V2334`)** | Both Health Connect intents resolve cleanly |
| `F-008` (`tel:` / `mailto:` `<queries>`) | **Resolved on device (`V2334`)** | `TwelveKeyDialer` & `ResolverActivity` resolve |
| `F-027` / `F-029` / `F-032` (`anon` RLS & legacy `alarm-cron`) | **Resolved for `anon`/unauth**; auth'd cross-actor RLS still pending isolated JWTs | 22/22 tables `401`, 4/4 EFs `401`, `alarm-cron` `404` |
| `F-009` / `REL-02` (Release keystore) | **Still OPEN** | `android/key.properties` absent |
| `F-007` (Vitals/Fall/Fitbit writers) | **Still OPEN** (`BUG-P04-10`) | Zero write paths in `lib/` |
| `A11Y-06` (SOS dialog `barrierDismissible`) | **Resolved on emulator** | Outside tap does not dismiss (`13`–`14` PNGs) |
| `A11Y-06` (SOS on all tabs & overlap) | **Still OPEN** (`BUG-P04-05`) | Tab 0 only, overlaps task checkbox |
| `ALM-02` / `ALM-05` / `ALM-15` / `ALM-17` | **Still OPEN** (`BUG-P04-07`, `08`, `09`) | See `04_bug_register.md` |
| `TASK-02` (Concurrent edits) | **Still OPEN** (`BUG-P04-06`) | No server `updated_at` CAS |
| `REL-07` (Public legal URLs) | **Still OPEN** (`EXT-02`) | `eldercare.app/legal/*.html` DNS `HTTP:000` |
| `BUG-08` (Versioned `v2` alarm channels) | **Resolved on emulator** | `v2` active, `v1` marked `mDeleted=true` |

---

## 5. Git & Build Hygiene

- **Working branch:** `release/production-readiness` (not merged into `main`).
- **Recovery tag created:** `recovery/pre-phase04-qa` + backup diff saved outside workspace.
- **No app published or uploaded.**
- **Note on Gradle asset cache:** Earlier `:app:testDebugUnitTest` hit a stale `build/app/intermediates/assets/debug/mergeDebugAssets/flutter_assets/NativeAssetsManifest.json` error; removing only that stale intermediate directory resolved it cleanly (`BUILD SUCCESSFUL`).
- **Status:** Ready for user review and approval before Phase 05.
