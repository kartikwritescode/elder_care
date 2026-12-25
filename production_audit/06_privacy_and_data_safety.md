# Phase 06 — Privacy & Data Safety Reconciliation

> **Audit Date:** 2026-12-25
> **Compared Sources:** Live codebase (`lib/`, `android/`, `supabase/functions/`), [legal/privacy.html](file:///c:/Users/Kartik/StudioProjects/elder_care/legal/privacy.html), [legal/data-deletion.html](file:///c:/Users/Kartik/StudioProjects/elder_care/legal/data-deletion.html), [policies_screen.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/profile/views/policies_screen.dart), and [play_store_listing.md](file:///c:/Users/Kartik/StudioProjects/elder_care/docs/play_store_listing.md).
> **Important:** This is an engineering reconciliation, **not** legal advice. Have Indian privacy counsel review DPDP Act 2023 / DPDP Rules 2025 obligations before launch.

---

## 1. Data Inventory — Code vs Backend vs Policy vs Data Safety Form

| Data Type | Actually Collected in Code? | Stored / Processed Where | Shared With (Play Definition*) | Purpose | Retention & Deletion | Disclosed in `privacy.html`? | Disclosed in `policies_screen.dart`? |
|---|---|---|---|---|---|---|---|
| **Full name** | Yes | `public.users` | Supabase; linked family members | App functionality, Account management | Until account deletion | Yes | Yes |
| **Email address** | Yes | `auth.users`, `public.users` | Supabase; Google/Meta (OAuth) | Authentication, Account management | Until account deletion | Yes | Yes |
| **Phone number** | Yes (optional) | `public.users.phone` | Supabase; linked caregivers | App functionality (emergency contact) | Until account deletion | Yes | Yes |
| **User ID / Care ID** | Yes | `auth.users`, `public.users`, Crashlytics (`setUserIdentifier` opaque UUID only), DiceBear URL seed | Supabase; Firebase Crashlytics; DiceBear | App functionality, Analytics/diagnostics | Until deleted (Crashlytics 90d) | Yes | Yes |
| **Profile photo / Avatar** | Yes (optional upload) | URL in `public.users.profile_image`; file on **Cloudinary** (`dwfowhzwn`); default from **DiceBear** | Supabase; Cloudinary; DiceBear; linked users | App functionality | Until replaced or account deletion (requires `CLOUDINARY_*` secrets live!) | Yes | Yes |
| **Precise GPS location & Safe Zone transitions** | Yes (with consent + OS permission) | `public.user_locations`, `public.geofences`, Realtime broadcast `tracking:<id>`, encrypted `GeofencePrefs` | Supabase; **Google Maps Platform**; Firebase FCM (alerts); linked caregivers | App functionality, Safety alerts (BG geofencing) | Overwritten / deleted on account deletion | Yes | Yes |
| **SOS alerts** | Yes | `public.sos_alerts` | Supabase; Firebase FCM; linked caregivers | App functionality (emergency coordination) | Until account deletion | Yes | Yes |
| **Daily step count (`READ_STEPS`)** | Yes (optional, Health Connect) | `public.steps_data` | Supabase; linked caregivers *(confirm Health Connect Limited Use disclosure!)* | App functionality (activity progress) — **never ads/credit/insurance/employment** | Until account deletion | Yes | Yes |
| **Mood check-ins** | Yes | `public.mood_tracking` | Supabase; Firebase FCM (mood text in push body); linked caregivers | App functionality | Until account deletion | Yes | Yes |
| **Health vitals / Fitbit / fall detection** | **NO writers in `lib/`** (read-only dead queries in `caregiver_dashboard_controller.dart`) | Table `public.health_vitals` referenced read-only | N/A (none written) | N/A | N/A | `privacy.html` hedges *"(if enabled) optional vitals records"* | Omitted |
| **Medication tasks, dosages, instructions, events, alarm acks** | Yes | `public.tasks`, `public.events`, `public.alarm_instances`; local unencrypted `SharedPreferences` (`elder_care_alarms`) | Supabase; Firebase FCM (alarm titles in push!); linked caregivers | App functionality | Until deleted / account deletion | Yes | Yes |
| **In-app 1:1 chat messages** | Yes | `public.messages`, `chats`, `chat_members` | Supabase; Firebase FCM (preview); chat partner | App functionality | Until account deletion | Yes | Yes |
| **Battery %, charging state, last activity** | Yes | `public.device_status` | Supabase; linked caregivers | App functionality | Until account deletion | Yes | Yes |
| **FCM device push token** | Yes | `public.users.fcm_token`, FCM SDK | Supabase; **Google Firebase (FCM)** | Push notification delivery | Cleared on logout / account deletion | Yes | Yes |
| **Crash diagnostics & device info** | Yes (release mode only, `CrashReporter.init()`) | **Firebase Crashlytics** (Google) | Google Firebase Crashlytics | App functionality / Diagnostics | **90 days** (Crashlytics default) | Yes | Yes |

\*Under Google Play's Data Safety definition, transfers to **service providers** (Supabase, Firebase, Google Maps, Cloudinary) are generally disclosed as *Collected* rather than *Shared* when strictly bound as processors — **HOWEVER**, user-initiated sharing of location/steps/mood/messages with **another user (caregiver)** and **DiceBear** (external URL fetch with UUID) should be evaluated carefully during final form completion. Verify processor agreements (DPAs) with Supabase, Google, Cloudinary, and DiceBear policy.

---

## 2. Third-Party SDK Collection Summary

| SDK / Service | Purpose | Data Touched | Release Status |
|---|---|---|---|
| **Supabase** (`supabase_flutter 2.9.1`) | Auth, Postgres, Realtime, Edge Functions | All app data above, JWTs, IP address (server logs) | Active |
| **Firebase Cloud Messaging** (`firebase_messaging 16.0.4`) | Push notifications (SOS, alarms, chat, mood, location) | FCM token, notification payload, device/app instance ID | Active |
| **Firebase Crashlytics** (`firebase_crashlytics 5.0.5`) | Crash reporting (`kReleaseMode` only) | Crash stack traces, OS/device model, opaque UUID (`setUserIdentifier`), scrubbed breadcrumbs | Active |
| **Google Maps Platform** (`google_maps_flutter 2.12.3`) | Map rendering for Safe Zone & live tracking | Viewport/coordinates, IP address, Maps SDK telemetry | Active |
| **Google / Facebook OAuth** | Optional sign-in | OAuth profile (email, name, provider ID) | Active |
| **Cloudinary** (via `cloudinary-sign` EF) | Signed avatar upload & deletion | Uploaded image bytes, scoped folder `elder_care/avatars/<uid>/` | **Verify `CLOUDINARY_*` secrets live!** |
| **DiceBear** | Default avatar image URL | Opaque user ID seed (via HTTPS GET) | Active |
| **Google Fonts** (`google_fonts 8.0.1`) | Typography | Font file fetch to Google Fonts CDN (IP/User-Agent) unless bundled locally | Active (minor disclosure note) |
| **Ad / Analytics SDKs** | None | **None** (no Firebase Analytics, AdMob, Meta App Events SDK) | Verified absent |

---

## 3. Account & Data Deletion Compliance Assessment

**Are in-app deletion AND an external web deletion request URL required?**
- **YES — BOTH are mandatory** under Google Play's User Data policy because ElderCare allows in-app account creation (`auth_controller.dart`).

### Current Implementation Audit

| Path | Status | Verification & Gaps |
|---|---|---|
| **In-app deletion** (`Profile → Help & Support → Delete Account`) | **IMPLEMENTED (code)** | Calls `delete-account` Edge Function. Deletes `care_links`, `care_connections`, `care_link_consents`, `care_link_invites`, `care_link_redeem_attempts`, `user_consents`, `messages` (by `sender_id`), `chat_members`, orphan `chats`, `task_completions`, `user_locations`, `locations`, `device_status`, `steps_data`, `mood_tracking`, `health_vitals`, `sos_alerts`, `geofences`, `alarm_instances` (by `receiver_id`), `events`, `tasks`, `appointments`, `users`, Cloudinary prefix + legacy avatar, and `auth.users`. |
| **Web deletion page** ([legal/data-deletion.html](file:///c:/Users/Kartik/StudioProjects/elder_care/legal/data-deletion.html)) | **BLOCKED (unhosted + placeholder key)** | Line 64 still contains `const SUPABASE_ANON_KEY = "REPLACE_WITH_PUBLIC_ANON_KEY_WHEN_HOSTING";`. Not hosted on a public HTTPS URL yet. |
| **CORS for web deletion** | **NEEDS CHECK** | Verify `supabase/functions/_shared/cors.ts` allows the exact hosted HTTPS origin of `data-deletion.html` |
| **Edge Function gap (minor)** | **PARTIAL** | [delete-account/index.ts:191](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/functions/delete-account/index.ts#L191) deletes `alarm_instances` where `receiver_id = userId`, but does not clear/null `caregiver_id = userId` if a **caregiver** deletes their account |
| **Cloudinary cleanup** | **UNVERIFIED LIVE** | Requires `CLOUDINARY_CLOUD_NAME`, `CLOUDINARY_API_KEY`, `CLOUDINARY_API_SECRET` set in Supabase Edge Function secrets |
| **OAuth users (Google / Facebook)** | **Handled manually** | `data-deletion.html` Option 3 instructs email deletion within 48 hours for users without a password (or add OAuth re-auth later) |

---

## 4. Discrepancies & Gaps to Fix Before Submission

1. **Placeholder URLs & Keys:**
   - [app_config.dart:38-46](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/core/config/app_config.dart#L38-L46) defaults to `https://eldercare.app/legal/privacy.html` and `https://eldercare.app/legal/data-deletion.html`. Replace via `env/prod.json` once you host on your real domain!
   - [legal/data-deletion.html:64](file:///c:/Users/Kartik/StudioProjects/elder_care/legal/data-deletion.html#L64) placeholder anon key must be populated **at hosting time** (public anon key only — never service role key).
2. **Health Connect Disclosure Accuracy:**
   - Confirm `privacy.html` explicitly names **Health Connect**, states read-only `READ_STEPS`, and confirms Limited Use compliance (it already does in §1!).
   - In Play Console's Data Safety form, **do not** omit steps or mood check-ins; also note Google Play review compares Health Connect permissions in the manifest against Data Safety + Health Apps form.
3. **Google Fonts CDN (minor):**
   - `google_fonts` fetches fonts from Google servers at runtime on first launch (standard IP exposure) — consider bundling the Nunito `.ttf` files in `assets/` later for offline elder reliability & stricter data minimization.
4. **Local Unencrypted Storage Note:**
   - `GeofencePrefs` uses `EncryptedSharedPreferences` (`security-crypto:1.1.0`), whereas `elder_care_alarms` (`AlarmScheduler.kt`) stores task titles/dosages/instructions in standard `MODE_PRIVATE` SharedPreferences (needed for Direct Boot alarm recovery; `allowBackup="false"` protects from backup extraction). Note in privacy review so claims don't say "all on-device data is encrypted".
5. **DPDP Act, 2023 / Legal Review (India):**
   - Grievance officer is listed as `Kartik Kumar <work.kartikkumar@gmail.com>` with 30-day target / 90-day max response. Confirm with Indian privacy counsel regarding lawful guardian verification for elderly users with cognitive impairment, Data Protection Board notification timelines, and cross-border transfer disclosures.
6. **Data Retention Automation:**
   - `privacy.html` states live data is retained *"until you delete it"* (matches current DB behavior — no automated TTL jobs exist). If you later add retention limits, keep the policy & code synchronized.
7. **Dead `health_vitals` / `fitbit_connected` / `fall_detected` UI:**
   - Remove *"and (if enabled) optional vitals records"* from `privacy.html` if shipping without vitals writers so policy matches actual app behavior cleanly.
