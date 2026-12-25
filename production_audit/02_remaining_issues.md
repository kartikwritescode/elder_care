# ElderCare — Phase 02 Remaining Issues & Blockers

> Items below are intentionally left open after Phase 02 because they either belong to backend/Supabase/security/release phases, require product decisions, or would violate minimal-scope rules in Phase 02.

---

## 1. Release Blockers (From Prior `qa/RELEASE_GATE.md` — Unverified / External)

| Priority | Blocker | Details |
|---|---|---|
| **P0 / Critical** | Live Supabase RLS, schema, & Edge Functions | Per `qa/RELEASE_GATE.md` and `SECURITY_REMEDIATION_PHASE1.md`, live project `vcjztyllikszcdmhthvy` had unapplied Phase 1/2 migrations, missing baseline schema for 15+ tables, missing secrets (`CLOUDINARY_*`, `CRON_SECRET`), and unverified Deno test suites. Must be completed and re-verified before Play Store launch. |
| **P0 / Critical** | Credential rotation & dashboard verification | Confirm rotation of historical Cloudinary secret, disabling unsigned preset `dashsocial`, resetting Meta App Secret, and restricting Google Cloud API keys by package name + release SHA-1. |
| **P1 / High** | Release signing (`android/key.properties`) | `android/build.gradle.kts` still falls back to debug signing on local release builds unless `CI=true` or `-PrequireReleaseSigning=true` is passed. Configure release keystore and verify AAB cert is not `CN=Android Debug`. |
| **P1 / High** | Real-device SOS & alarm verification | Locked-phone Doze SOS, `AlarmService` foreground start on Android 14–16, `SCHEDULE_EXACT_ALARM` default-deny onboarding prompt, reboot recovery, and Health Connect `READ_STEPS` grant require physical-device sign-off. |
| **P1 / High** | Pre-existing uncommitted Android/Supabase WIP | 19 modified files + `docs/`, `qa/`, `SECURITY_REMEDIATION_PHASE1.md` exist uncommitted in the working tree (preserved untouched in Phase 02). Need review, verification (Kotlin + Deno tests), and clean commits before release. |

---

## 2. Phase 02 Open Code / Architecture / Dependency Items

| ID | Severity | Area | Description & Recommendation |
|---|---|---|---|
| `ARCH-04` | **High** | SOS Offline Retry | Failed `sos_alerts` insert or failed FCM push while offline is not queued for automatic retry when connectivity resumes (`SOS-11`/`SOS-11b`). Add a durable local outbox (mirroring `AlarmSyncService`) in Phase 03/04. |
| `UI-04` | **Medium** | Accessibility / Touch Targets | `_bannerActionButton` (`carereciever_dashboard.dart`), `CaregiverNotificationsDisabledBanner` `Enable` button (`caregiver_dashboard.dart`), and `StatusSection` Sync chip (`statussection.dart`) are `32–34dp` tall (`< 48dp` recommended). Expand hit target padding (e.g., `MaterialTapTargetSize.padded` / `minHeight: 48` wrapper) and add `Semantics(button: true)` label to `StatusSection` Sync in a dedicated UI/a11y pass. |
| `REL-11` | **Medium** | Feature Completeness (`F-007`) | `health_vitals`, `fall_detected`, and `fitbit_connected` have read paths in `CaregiverDashboardController` but no writer in `lib/`. Decide whether to integrate wearable ingestion or clearly label/hide those sections before Play Store submission. |
| `REL-12` | **Medium** | Deep Links (`F-012`) | OAuth/reset callbacks still use custom URI scheme `io.supabase.flutter://`. Migrate to verified HTTPS Android App Links (`assetlinks.json`) before GA. |
| `ARCH-05` | **Low** | GetX Duplication | Both `MainScaffold` and `CaregiverDashboard` register an `ever<String?>(controller.receiverId, ...)` worker to load tasks. Guarded by `currentReceiverId != rid`; consolidate when refactoring widget tests. |
| `DEP-02` | **Low / Info** | Dependencies | Remove verified unused direct deps (after checking asset/font usage for `cupertino_icons`), move `flutter_launcher_icons` to `dev_dependencies`, remove redundant `supabase` direct entry, plan migration off deprecated `androidx.security:security-crypto:1.1.0`, and track `google_maps_flutter_ios` replacement (`google_maps_flutter_ios_sdk9`) when building iOS. |
| `LINT-01` | **Low** | Code Style (6 analyzer infos) | `constants.dart:1:7` (`camel_case_types`, gitignored), `login_screen.dart:15:5`, `role_selection_screen.dart:8:7,10:3`, `signup_screen.dart:14:3` (`use_key_in_widget_constructors` / `library_private_types_in_public_api`), `carereciever_dashboard.dart:581:10` (`ReceiverHeaderSection` naming). |
| `ARCH-06` | **Informational** | Maintainability | `ReceiverDashboardController` (2,215 lines) and `CaregiverDashboardController` (1,460 lines) should be incrementally decomposed post-launch into focused services/controllers (location, geofencing, Health Connect, SOS, vitals). |
| `PRIV-01` | **Medium** | Release Logging (`F-011`) | `AppLogger.installReleaseDebugPrintGuard()` is installed in `main.dart`, but audit native Kotlin `Log.*` calls and ensure zero coordinates/UIDs/emails leak into logcat/Crashlytics breadcrumbs. |
| `TEST-01` | **Medium** | Test Coverage | Add widget/controller tests for `AuthController` cross-user guard, `CaregiverDashboardController` stale-receiver race, `ReceiverDashboardController.sendSOS()` truthful failure messaging, and `ReceiverStatusChips` exception recovery; run Kotlin unit tests (`:app:testDebugUnitTest`) and Deno Edge Function tests. |

---

## 3. Checks Not Run in Phase 02

- `flutter build appbundle --release` (no release keystore configured locally; debug APK verified).
- Android Kotlin unit tests (`./gradlew :app:testDebugUnitTest`) — pre-existing Kotlin WIP untouched.
- Supabase Edge Function Deno tests — `deno` / Supabase live changes outside Phase 02 Dart scope.
- Live Supabase DB/RLS matrix — external backend environment.
- Real physical Android device tests (Doze, locked screen, reboot, Health Connect, `tel:`/`mailto:`).
- iOS build/signing (Windows host).
