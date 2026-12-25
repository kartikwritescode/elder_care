# ElderCare Phase 03 — Privacy, Consent & Data Minimization Audit

> **Audit Date:** 25 December 2026
> **Regulatory Context:** Google Play User Data / Health Connect / Background Location policies + India Digital Personal Data Protection (DPDP) Act, 2023.
> **Note:** This is an engineering privacy audit, not formal legal advice.

---

## 1. Personal & Sensitive Data Inventory

| Data Category | Tables / Stores | Collection & Trigger | Transmission | Storage & Encryption | Retention & Deletion | Gaps / Risks |
|---|---|---|---|---|---|---|
| **Precise & Background Location** | `user_locations`, `locations`, `geofences`, `sos_alerts`, `GeofencePrefs` | GPS foreground + Android `GeofencingClient` + WorkManager `HeartbeatWorker` **after** in-app consent (`ConsentService`) | HTTPS to PostgREST; private Realtime broadcast `tracking:<uid>` (pending DB policy apply) | TLS in transit; Postgres at rest; native auth in `EncryptedSharedPreferences` | `user_locations` overwritten on update; deleted via `delete-account`; **`sos_alerts` keeps historical coords indefinitely until account deletion** | **P0/P1:** Confirm `realtime.messages` policies & "Allow public access = OFF". Add retention policy/TTL for old `sos_alerts` GPS coords. Legacy `locations` table should be deprecated/wiped. |
| **Medication & Reminder Data** | `tasks`, `task_completions`, `alarm_instances`, `dose_logs`, `AlarmScheduler` prefs | Created by receiver or linked caregiver | HTTPS + FCM push payloads (data-only for `alarm_trigger`) | Postgres at rest; **PLAINTEXT** `SharedPreferences` + Direct Boot `DPS_PREFS_NAME` on Android | Retained until deleted or account deletion | **P2 (`V-13`):** Medication `title`, `dosage`, and `instructions` stored in plaintext Device Protected Storage (readable pre-unlock). **P1 (`V-02`):** `client_event_id` IDOR in `record_dose_event`. **P1 (`V-04`):** Revoked caregiver still gets missed-dose pushes. |
| **Health Connect Vitals & Steps** | `steps_data`, `health_vitals` | `READ_STEPS` only after affirmative Health Connect permission (`carereceiver_dashboard_controller.dart`) | HTTPS to Supabase | Postgres at rest | Deleted on account deletion | **Check:** `health_vitals` exists in DB & UI listeners (`heart_rate`, `oxygen`, `fall_detected`) though Health Connect only reads `STEPS`. Update Privacy Policy & Play Data Safety form to accurately reflect any future vitals sources. |
| **Personal Information (PII)** | `auth.users`, `public.users`, Cloudinary avatars, DiceBear | Email, name, phone, role, Care ID, opaque UID | HTTPS; DiceBear avatar URL uses opaque UUID (no email leaked!) | Postgres at rest; Cloudinary hosted | Deleted on account deletion (including Cloudinary prefix + legacy URL) | **P0 (`V-01`):** Dec 21 live `users` RLS leaked `email`, `care_id`, `fcm_token` to any signed-in user. **P1 (`V-03`):** `cloudinary-sign` legacy delete IDOR. **P3:** Personal Gmail grievance contact. |
| **Caregiver Relationship Data** | `care_links`, `care_connections`, `care_link_invites`, `care_link_consents`, `care_link_redeem_attempts` | Expiring 12-char CSPRNG invite + explicit receiver approval (`20261221000000`) | HTTPS RPCs | Invite code stored as SHA-256 hash only | `care_link_redeem_attempts` pruned >7 days (opportunistically); links deleted on unlink/account delete | **P2 (`V-15`):** `is_linked(a, b)` leaks relationship existence. **P1 (`V-04`, `V-05`):** Unlink does not revoke `chat_members` or stale `caregiver_id` pushes. |
| **1:1 Chat Messages** | `chats`, `chat_members`, `messages`, `CacheService` (`failed_messages`) | User-composed text (max 4,000 chars) + FCM push preview | HTTPS + FCM notification body (cleartext preview on lock screen!) | Postgres at rest; **plaintext `SharedPreferences`** for failed messages | Deleted on account deletion (`sender_id` only; partner messages remain unless chat becomes empty) | **P2 (`V-09`):** `failed_messages` keyed by `chatId`, NOT `userId` — **persists on disk after logout**. **P1 (`V-05`):** Unlinked caregivers keep chat access. **P2:** Consider redacting chat body in lock-screen push notifications or warning users. |
| **Device Status & Push Tokens** | `device_status`, `device_alarm_health`, `users.fcm_token` | Battery %, charging, alarm permission readiness, FCM token | HTTPS | Postgres at rest; cleared on logout | Cleared on logout / account deletion | **P2 (`V-11`):** Stale/unregistered `fcm_token` (`410`) is not automatically cleared from `users`. |
| **Consent & Audit Logs** | `user_consents`, `CacheService` (`tracking_consent`, `sharing_paused`) | In-app consent modal + pause/resume toggle | Best-effort HTTPS insert (`ConsentService._syncRemoteAudit`) | Postgres + `SharedPreferences` | Comment says **retain >= 1 year**; `delete-account` **deletes** them! | **P2:** Align DPDP retention requirement vs deletion (`ON DELETE CASCADE` + explicit delete in `delete-account`). **P2:** Offline consent/pause events are silently dropped (no retry queue), and `isSharingPaused` is **not** restored from server on a new device or re-login! |
| **Crash & Diagnostics Logs** | Firebase Crashlytics, Supabase Edge logs, Android logcat | Release `CrashReporter` uses opaque UID + PII scrub; Edge `logger.ts` strips sensitive keys | HTTPS to Google / Supabase | Crashlytics 90 days; Edge logs per plan | Auto-expired | **P3 (`V-20`):** Native Kotlin `Log.*` still emits IDs/HTTP codes/battery in release logcat. |

---

## 2. Consent & Data Minimization Findings

1. **Tracking consent UX is strong** (`ConsentService` + sequential permission setup + visible sharing indicator + pause/resume toggle in [carereceiver_dashboard_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/care_receiver/controllers/carereceiver_dashboard_controller.dart#L731-L785)).
2. **Pause state is device-local only:** Because `isSharingPaused` is read from `SharedPreferences` and cleared on logout, if a care receiver pauses sharing, logs out, and logs back in (or switches phones), sharing **resumes automatically** once consent exists locally? Actually consent is also cleared on logout, so they get re-prompted — good! However, if they grant consent on phone B while paused on phone A, phone A's pause isn't reflected on phone B. Syncing pause state from the latest `user_consents` row fixes this.
3. **Consent audit offline loss:** `ConsentService._syncRemoteAudit` swallows errors silently. If an elder withdraws consent or pauses sharing while offline, no server audit trail is recorded.
4. **Data minimization opportunities:**
   - **Direct Boot (`AlarmScheduler.kt`):** Store only `{alarm_id, trigger_time, repeat_rule}` in Device Protected Storage instead of plaintext medication names/dosages/instructions.
   - **Legacy tables:** Deprecate and drop `care_connections` and `locations` once confirmed unused.
   - **SOS alert retention:** Define automated retention/anonymization (e.g., purge resolved `sos_alerts` GPS coords after 90–180 days).
   - **DiceBear third-party request:** Currently sends the user's opaque UUID to `api.dicebear.com`. Consider replacing with bundled local default avatars to eliminate a third-party processor entirely.
5. **External Legal Pages (`V-21`):**
   - [legal/data-deletion.html](file:///c:/Users/Kartik/StudioProjects/elder_care/legal/data-deletion.html#L65) still contains placeholder `REPLACE_WITH_PUBLIC_ANON_KEY_WHEN_HOSTING` — Play Store Data Deletion URL review will test this page!
   - Confirm `https://eldercare.app/legal/privacy.html` and `https://eldercare.app/legal/data-deletion.html` are actually live over HTTPS before Play submission (otherwise update `AppConfig` and `app_config` table).
   - Note: `policies_screen.dart` states Crashlytics retention 90 days and security logs up to 1 year, which should match actual `user_consents` deletion/anonymization behavior in `delete-account`.

---

## 3. Google Play Launch Readiness Checklist (Privacy)

- [ ] Host verified HTTPS Privacy Policy & functional Web Data Deletion page (replace `REPLACE_WITH_PUBLIC_ANON_KEY_WHEN_HOSTING`).
- [ ] Play Console Data Safety Form: declare Precise Location (background), Health Connect (`READ_STEPS`), Personal Info (name, email, phone, user IDs), Messages (in-app chat), Photos (avatar), App Info & Diagnostics (Crashlytics), Device IDs (FCM token).
- [ ] Play Console Health Connect & Background Location declaration videos demonstrating prominent disclosure (`ConsentService` + `healthconnect_dialog.dart`) and runtime toggle/pause.
- [ ] Confirm `user_consents` retention vs deletion policy matches Privacy Policy wording (DPDP Act 2023).
- [ ] Fix `failed_messages` cache key (`V-09`) and Direct Boot plaintext medication storage (`V-13`).
- [ ] Replace personal Gmail grievance contact with a dedicated support/privacy address (recommended).
