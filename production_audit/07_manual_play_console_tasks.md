# ElderCare — Exact Manual Actions & Play Console Tasks (Phase 07)

> **Owner:** Kartik Kumar (requires account/console/legal authority that no agent can perform)  
> **Target Launch:** 27 January 2027 (**33 calendar days remaining**)  
> **Critical Calendar Constraint:** If your Google Play Developer account is a **personal account created on/after 13 Nov 2023**, you must run a **Closed Test with ≥12 opted-in testers continuously for 14 days** — start no later than **~6–10 January 2027**.

---

## 1. Release Keystore & Signing (`P0`)

1. Generate your dedicated **upload keystore** outside the repository:
   ```powershell
   keytool -genkey -v -keystore C:\secure-vault\eldercare-upload-keystore.jks `
     -keyalg RSA -keysize 2048 -validity 10000 -alias upload
   ```
2. Back up the `.jks` file and passwords to **two encrypted offline locations** (password manager + secondary vault).
3. Copy `android/key.properties.example` → `android/key.properties` (gitignored) and populate real paths/passwords (and matching GitHub Actions secrets `KEYSTORE_*` for CI).
4. During first Play Console upload, enroll in **Play App Signing**.

---

## 2. Firebase, Google Cloud & OAuth Consoles (`P0`)

1. **Firebase Console (`eldercare-3db06`):**
   - Register `com.eldercare.app` as a **new Android app** (do **not** reuse `com.example.elder_care`).
   - Add **SHA-1 & SHA-256** fingerprints for your upload key (and later Play App Signing key).
   - Run `flutterfire configure` locally to regenerate clean `android/app/google-services.json` and `lib/firebase_options.dart` — verify `oauth_client` is **non-empty** (currently `0` entries!).
2. **Google Cloud Console:**
   - Restrict active Maps API key (`AIza...ZbR0`) to package `com.eldercare.app` + release SHA-1, limited to *Maps SDK for Android*.
   - **Revoke & delete** the commented legacy Maps key in `android/app/src/main/res/values/secrets.xml`, then delete that comment line.
   - Add `translatable="false"` to the active `<string name="google_maps_api_key">` entry (fixes `:app:lintDebug` error).
3. **Meta Developer Console (if Facebook Login remains enabled):**
   - Confirm Meta App Secret was reset and updated **only** in Supabase Auth → Providers → Facebook.
   - Register package `com.eldercare.app` + release Android key hash.

---

## 3. Supabase Dashboard, Secrets & Migrations (`P0`)

1. **Check DB / PostgREST health NOW:** In Supabase Dashboard (`vcjztyllikszcdmhthvy`), inspect **Project Status / Reports / Database Logs** to find why `/rest/v1/*` timed out (20s, HTTP 000) today while GoTrue (`/auth/v1/health`) and Edge Functions responded normally. Confirm project is not paused/throttled/connection-exhausted.
2. **Set / rotate remaining secrets:**
   - Confirm `CLOUDINARY_API_KEY` & `CLOUDINARY_API_SECRET` were rotated after legacy exposure (and disable/delete unsigned preset `dashsocial` in Cloudinary Console).
   - Set `ALERT_WEBHOOK_URL` (Slack/Discord/email webhook) for ops & missed-SOS alerts.
   - Delete legacy unused **`FIREBASE_SERVER_KEY`** from Supabase secrets.
3. **Export baseline schema & apply hardened migrations:**
   - Run `supabase db dump --schema public --file supabase/migrations/00000000000000_baseline_schema.sql` from a network permitting TCP 5432/6543 (or export via SQL Editor).
   - After Phase 08 SQL fixes (`RG-03`, `RG-04`/`V-07`, `V-02`, `V-04`, `V-05`, `V-08`, `V-10`, `V-15`, `V-19`), apply all migrations to a **staging project first**, then production, and run `VALIDATE CONSTRAINT` on all `NOT VALID` constraints.
   - Run `supabase/tests/rls_audit.sql` and verify **0 tables without RLS** and **0 `anon` EXECUTE grants on private RPCs**.
4. **Auth, Realtime, Storage & Cron settings:**
   - **Auth → Providers / Security:** Confirm **Confirm email = ON**, password min ≥ 8–12, leaked-password check (if plan supports). Delete any orphaned QA users from `tag=bf138b2f` (Dec 21).
   - **Realtime → Settings:** Disable **Allow public access** so `realtime.messages` policies enforce private `tracking:<uid>` channels.
   - **Storage:** Confirm no unintended public Supabase Storage buckets exist.
   - **pg_cron + Vault:** Confirm `trigger-alarms` cron runs every minute with Vault-backed `cron_secret`, and verify `cron_heartbeats.last_run_at` age < 3 min.
5. **Backups & Restore Drill (`REL-14`):** Confirm Supabase **Pro+** plan, set up nightly off-site encrypted `pg_dump`, and execute/document 1 restore drill.

---

## 4. Host Public Legal Pages & Create `env/prod.json` (`P0`)

1. Secure/configure your HTTPS domain (currently `eldercare.app` does **not** resolve — `No such host is known` / timeout).
2. Replace `REPLACE_WITH_PUBLIC_ANON_KEY_WHEN_HOSTING` at `legal/data-deletion.html:64` with your **public Supabase anon key** (never service role!).
3. Host both `legal/privacy.html` and `legal/data-deletion.html` publicly over HTTPS (verify `HTTP 200`, no login wall).
4. Tighten `supabase/functions/_shared/cors.ts` if restricting origins to your legal/app domain (ensure the self-service web deletion form works!).
5. Copy `env/prod.example.json` → `env/prod.json` with real `SUPABASE_ANON_KEY`, `PRIVACY_POLICY_URL`, and `DATA_DELETION_URL`.

---

## 5. Google Play Console Setup, Assets & Declarations (`P0`)

1. **Developer Account Check:** Verify Personal vs Organization (D-U-N-S) status and creation date (for the 12-tester × 14-day gate and Health Apps rules).
2. **Store Listing Assets:**
   - **512×512 PNG** store icon (current `eldercare_logo.png` is `386×386`).
   - **1024×500 PNG/JPG** feature graphic.
   - **2–8 clean phone screenshots** (no real PII, no fake medical claims).
   - Copy store description from [docs/play_store_listing.md](file:///c:/Users/Kartik/StudioProjects/elder_care/docs/play_store_listing.md) verbatim (includes mandatory non-medical / `call 112` disclaimer).
3. **Record 3–4 Unlisted YouTube Demo Videos:**
   - **Background Location (`ACCESS_BACKGROUND_LOCATION`):** prominent disclosure → Android "Allow all the time" → app closed → Safe Zone exit alert received by caregiver.
   - **Health Connect (`READ_STEPS`):** disclosure → OS grant → steps shown on dashboard.
   - **Foreground Service `specialUse` (`AlarmService`):** alarm fires from killed/locked screen → ringing → Dismiss stops service.
   - **Full-Screen Intent (`USE_FULL_SCREEN_INTENT`):** if requested by Play Console.
4. **Submit App Content & Policy Forms:**
   - Privacy Policy URL (`privacy.html`).
   - Data Safety form (with public `data-deletion.html` URL; **exclude** dead `health_vitals`/`fall_detected`/`fitbit` claims).
   - Health Apps Declaration (*Activity & fitness*, *Medication & treatment management*; **not** a regulated medical device).
   - Health Connect Declaration (`READ_STEPS` read-only justification).
   - Background Location, FGS `specialUse`, and Full-Screen Intent declarations.
   - IARC Content Rating (disclose 1:1 chat & location sharing), Target Audience (18+), Ads (`No`).
5. **Reviewer Demo Accounts:** Create 1 linked Caregiver + 1 Care Receiver account (email verified, no 2FA, realistic sample data) and enter credentials in Play Console **App Access**.

---

## 6. Real-Device Manual QA Matrix (Post-Phase 08 Signed Build)

Run on **2 physical phones** (including `V2334` Android 16 with **alarm volume turned up** and a second caregiver phone):
1. Email signup + confirmation email required, Google Sign-In, Facebook Login, role selection, 12-char invite → consent → approve.
2. **SOS (locked screen, Wi-Fi & mobile data):** 0 caregivers (truthful message), 1 caregiver, 2 caregivers (both ring ≤10s), airplane mode + reconnect (queued retry), `Call 112`.
3. **Medication alarms (locked, swiped away, Doze, reboot):** verify ringing with dosage/instructions, `TAKE NOW` ack sync, `SNOOZE`, 2-min missed-dose notification + caregiver alert, reboot recovery, `SCHEDULE_EXACT_ALARM` denied UX, `USE_FULL_SCREEN_INTENT` denied UX.
4. **Account switch / logout:** User A logs out → send push to User A token / wait for User A alarm → verify zero leaks to User B.
5. **Safe Zone / GPS:** move outside zone with screen off → headless exit alert + return notice; verify unlinked outsider cannot subscribe to `tracking:<receiverId>`.
6. **Health Connect:** grant `READ_STEPS` → verify steps sync; open permission-usage screen from Android Health Connect settings.
7. **External intents & deletion:** `tel:` dialer, `mailto:` support email, upload JPG avatar / reject PDF, replace avatar, delete account (in-app & web) → verify DB & Cloudinary purged.
8. **Optional cleanup on `V2334`:** Uninstall legacy `com.example.eldercare` once data migration isn't needed.

---

## 7. Legal Review (India DPDP Act 2023 & Rules 2025)

- Engage qualified **Indian privacy counsel** (`REL-10`) before public launch to review: lawful guardian consent for elders with cognitive impairment, CDSCO non-medical classification, regional-language notice readiness, processor DPAs (Supabase, Firebase, Google Maps, Cloudinary, DiceBear), cross-border transfer rules, 1-year security log retention vs `delete-account` erasure of `user_consents`, and 72h DPBI breach reporting procedures.
