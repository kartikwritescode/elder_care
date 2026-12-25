# Phase 06 — Android Permissions Matrix

> **Source Verified:** Freshly merged release manifest [AndroidManifest.xml](file:///c:/Users/Kartik/StudioProjects/elder_care/build/app/intermediates/merged_manifest/release/processReleaseMainManifest/AndroidManifest.xml) (`package="com.eldercare.app"`, `minSdk="26"`, `targetSdk="36"`), generated `2026-12-25`.
> **Total `<uses-permission>` entries in merged release manifest:** **17** (13 declared in app manifest + 4 merged by AndroidX/Play Services/FCM).

---

## 1. Complete Permission Audit

| # | Permission | Purpose | Feature Using It | Necessary? | Runtime Consent Required? | Play Console Declaration? | Policy Implications | Justified by Actual Implementation? |
|---|---|---|---|---|---|---|---|---|
| 1 | `ACCESS_FINE_LOCATION` | Precise GPS latitude/longitude | Live location sharing, Safe Zone geofencing, SOS coordinates (`carereceiver_dashboard_controller.dart`, `GeofenceManager.kt`, `location_service.dart`) | **Yes** | Yes (Android 6+ runtime dialog; after in-app consent gate) | Covered in Data Safety & Location declaration | High sensitivity; must show clear purpose and allow revoking | **Yes** — core feature; also check `SOS-06` so `0.0,0.0` is never mistaken for valid GPS (already uses `valid=true/false` flag in current controller) |
| 2 | `ACCESS_COARSE_LOCATION` | Approximate location (Android 12+ pair with Fine) | Same as Fine Location; fallback when user selects "Approximate" | **Yes** | Yes (Android 6+/12+ location dialog) | Covered in Data Safety | Must gracefully handle approximate-only grant | **Yes** — required alongside `ACCESS_FINE_LOCATION` on Android 12+ |
| 3 | `ACCESS_BACKGROUND_LOCATION` | Safe Zone enter/exit geofence monitoring when app is closed/locked | Native `GeofencingClient` (`GeofenceManager.kt`, `GeofenceBroadcastReceiver.kt`) + `HeartbeatWorker.kt` | **Yes** (if Safe Zone background alerts are core) | Yes — separate Android 11+ "Allow all the time" Settings flow **after** prominent in-app disclosure (`carereceiver_dashboard_controller.dart:655-687`) | **YES — Mandatory Location Permissions Declaration + Demo Video** | **Very high rejection risk.** Must prove core functionality, show *"even when the app is closed or not in use"* verbatim in disclosure, and not use for ads/analytics | **Yes** — uses event-driven Play Services `GeofencingClient` (no plugin FGS `location` service). **Note:** Disclosure dialog exists; confirm video shows full flow + link to Privacy Policy |
| 4 | `POST_NOTIFICATIONS` | Show medication reminders, SOS alerts, chat, mood & Safe Zone alerts | `NotificationService`, `MyFirebaseMessagingService.kt`, `AlarmService.kt` | **Yes** | Yes (Android 13+ / API 33+; deferred until post-login in `main.dart:38`) | No special declaration | Denied state must be handled gracefully (caregiver notif-off banner implemented) | **Yes** |
| 5 | `SCHEDULE_EXACT_ALARM` | Trigger medication reminders at the exact scheduled minute | `AlarmScheduler.kt` (`setAlarmClock` / `setExactAndAllowWhileIdle`) | **Yes** | Special App Access on Android 14+ (denied by default on fresh install; user toggles "Alarms & reminders") | Explain in review notes if prompted (preferred over restricted `USE_EXACT_ALARM`) | **Much safer than `USE_EXACT_ALARM`** (already removed!). Must detect denial via `canScheduleExactAlarms()` and guide user to Settings (`openExactAlarmSettings`) | **Yes** — `AlarmScheduler.kt:378` checks `canScheduleExactAlarms()`, falls back gracefully, and `getAlarmReadiness` exposes status to Flutter |
| 6 | `FOREGROUND_SERVICE` | Base permission for foreground services | `AlarmService.kt` (persistent ringing until dismissed/snoozed) | **Yes** | No (install-time normal) | Paired with typed FGS declaration below | Must pair with explicit `foregroundServiceType` on Android 14+ | **Yes** |
| 7 | `FOREGROUND_SERVICE_SPECIAL_USE` | Android 14+ FGS type for persistent medication/SOS alarm ringing | `AlarmService.kt` + `<property android:name="android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE">` | **Yes** (unless redesigned to `mediaPlayback` — see risk) | No (install-time) | **YES — Mandatory Foreground Service Declaration (`specialUse`) + Demo Video** | **High scrutiny.** Google closely audits `specialUse` to ensure standard types/WorkManager cannot replace it. Explain why looping lock-screen medication/SOS ringing requires uninterrupted execution | **Yes** — only `AlarmService` declares `specialUse`; `GeolocatorLocationService` is cleanly stripped |
| 8 | `RECEIVE_BOOT_COMPLETED` | Reschedule alarms & restore geofences after reboot/app update | `AlarmBootReceiver.kt` (`LOCKED_BOOT_COMPLETED`, `BOOT_COMPLETED`, `MY_PACKAGE_REPLACED`, `TIME_SET`, `TIMEZONE_CHANGED`, `SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED`) | **Yes** | No (install-time normal) | No special declaration | Android 15+ restricts starting certain FGS types from `BOOT_COMPLETED`; confirm `AlarmBootReceiver` only schedules `AlarmManager` + restores `GeofencingClient` and never starts an FGS | **Yes** |
| 9 | `WAKE_LOCK` | Keep CPU briefly awake during ringing alarm | `AlarmService.kt` (bounded wake lock) | **Yes** | No (install-time normal) | No | Keep wake lock strictly bounded (auto-stop timeout enforced in `AlarmService.kt`) | **Yes** |
| 10 | `USE_FULL_SCREEN_INTENT` | Show full-screen wake-up `AlarmActivity` over lock screen for medication alarms & SOS | `AlarmService.kt`, `MyFirebaseMessagingService.kt`, `MainActivity.kt` | **Yes** | Android 14+ **auto-grants ONLY to core calling or alarm apps**; revocable via `ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT` | **YES — Full-Screen Intent Declaration** (if applicable in Play Console) | **High rejection/revocation risk.** Reviewers may classify ElderCare as a reminder/caregiving app rather than a pure alarm clock or dialer. App **must** fall back to a high-priority heads-up notification when `canUseFullScreenIntent()` is `false` | **Conditional Yes** — `MainActivity.openFullScreenIntentSettings()` and `getAlarmReadiness` check it; verify fallback UX on locked Android 14–16 device |
| 11 | `MODIFY_AUDIO_SETTINGS` | Adjust alarm audio routing / focus | `AlarmService.kt` / `audioplayers` | **Yes** | No (install-time normal) | No | Low risk | **Yes** |
| 12 | `VIBRATE` | Tactile alarm & SOS alert vibration | `AlarmService.kt`, `vibration` plugin | **Yes** | No (install-time normal) | No | Low risk | **Yes** |
| 13 | `android.permission.health.READ_STEPS` | Read daily step count from Android Health Connect | `carereceiver_dashboard_controller.dart` (`HealthDataType.STEPS`), `healthconnect_dialog.dart` | **Yes** (if keeping step tracking) | Yes — Health Connect OS permission screen **after** `showHealthConnectDisclosureDialog()` (`healthconnect_dialog.dart:257-286`) | **YES — Mandatory Health Connect Declaration + Health Apps Declaration + Privacy Policy + Demo Video** | **High scrutiny.** Strict Limited Use rules: no ads, marketing, credit, insurance, employment, or unauthorized sharing. Must justify sharing steps with linked caregivers and handle optional denial gracefully | **Yes (optional feature)** — only `READ_STEPS` is requested (no unused vitals/HR/BP/sleep scopes!). If you don't want Health Connect review delay before Jan 27, consider evaluating whether to keep or defer |
| 14 | `INTERNET` | Backend API, Realtime, Maps, Firebase, Cloudinary, DiceBear | Entire app | **Yes** | No (install-time normal) | No | Standard; `usesCleartextTraffic="false"` enforces HTTPS | **Yes** |
| 15 | `ACCESS_NETWORK_STATE` | Check connectivity (merged by Play Services/plugins) | Firebase / Play Services / `http` | **Yes** (transitive) | No (install-time normal) | No | Low risk | **Yes** |
| 16 | `com.google.android.c2dm.permission.RECEIVE` | Receive Firebase Cloud Messaging pushes (merged by FCM) | `firebase_messaging` | **Yes** (transitive) | No (install-time normal) | No | Standard for FCM | **Yes** |
| 17 | `com.eldercare.app.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION` | AndroidX internal signature-level receiver guard (auto-generated) | AndroidX Core | **Yes** (transitive) | No (signature) | No | Security enhancement | **Yes** |

---

## 2. Notable Permissions Correctly **Absent** from Merged Manifest

| Removed / Avoided Permission | Why Good |
|---|---|
| `USE_EXACT_ALARM` | Correctly removed — restricted to dedicated alarm clock/timer/calendar apps |
| `ACTIVITY_RECOGNITION` | Correctly removed — unused leftover from old pedometer plugin |
| `FOREGROUND_SERVICE_LOCATION` | Correctly absent — `GeolocatorLocationService` stripped via `tools:node="remove"` |
| `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` | Correctly avoided — opens `Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS` list instead |
| `READ_CONTACTS` / `READ_CALL_LOG` / `SEND_SMS` / `CALL_PHONE` | Not declared — uses `ACTION_DIAL` (`tel:`) intent |
| `READ_MEDIA_IMAGES` / `READ_EXTERNAL_STORAGE` | Not declared — `image_picker` uses the system Photo Picker |
| `health.READ_HEART_RATE` / `READ_BLOOD_PRESSURE` / `READ_SLEEP` | Not declared — strictly minimized to `READ_STEPS` only |

---

## 3. Gaps / Pre-Submission Actions on Permissions

1. **Background Location prominent disclosure polish:** Verify dialog text in `carereceiver_dashboard_controller.dart:655-687` links or references the Privacy Policy and appears **before** `Permission.locationAlways.request()` (and after foreground location is granted, per Android 11+ guidelines).
2. **Health Connect rationale screen:** Test `ViewPermissionUsageActivity` / `ACTION_SHOW_PERMISSIONS_RATIONALE` on Android 14–16 — currently routes to `MainActivity`, so confirm it does not confuse reviewers expecting a privacy rationale / policy screen!
3. **Full-screen intent fallback:** Verify on Android 14–16 when `USE_FULL_SCREEN_INTENT` is denied/revoked that SOS and medication alarms still produce a loud, high-priority notification with action buttons.
4. **Demo Videos Required for Play Console:** Record unlisted YouTube videos for:
   - `ACCESS_BACKGROUND_LOCATION` (disclosure → "Allow all the time" → app closed → Safe Zone exit → caregiver alert).
   - `android.permission.health.READ_STEPS` (disclosure → Health Connect grant → steps shown on dashboard).
   - `FOREGROUND_SERVICE_SPECIAL_USE` (alarm scheduled → app killed/locked → `AlarmService` + notification + ringing → dismiss stops service).
   - `USE_FULL_SCREEN_INTENT` (if requested by Play Console review form).
