# Phase 06 — Google Play Store Compliance Checklist

> **Target Launch:** 27 January 2027 (**33 days from 2026-12-25**)
> **Rule:** Complete declarations manually in Google Play Console — **never** fabricate compliance or submit unverified claims.

> [!WARNING]
> **Critical Calendar Alert (27 Jan 2027 Launch):**
> If your Play Developer account is a **personal account created on or after November 13, 2023**, you must run a **Closed Test with ≥ 12 opted-in testers continuously for 14 days** *before* applying for Production access (plus ~3–7 days Google review). Working backward from **27 Jan 2027**:
> - **By ~3 Jan 2027:** Finish keystore, Firebase/OAuth setup, legal URL hosting, migrations, demo videos, and upload signed AAB to Closed Testing.
> - **By ~6 Jan 2027:** Have **≥ 15–20 real testers** opted in continuously (buffer in case a few uninstall/opt out).
> - **~20 Jan 2027:** Submit Production access application.
> - **~27 Jan 2027:** Target launch (if review clears in ≤ 7 days).
> Also check whether Google Play requires an **Organization account (D-U-N-S verified)** for ElderCare's health/medication features — D-U-N-S verification takes 1–4 weeks!

---

## Checklist (22 Mandatory Items)

| # | Play Console Requirement | Status | Current Evidence / Exact Action Required |
|---:|---|---|---|
| 1 | **Developer account verification** | **MANUAL** | Confirm identity verification (and Organization/D-U-N-S status if required for Health Apps) in Play Console |
| 2 | **App name & package ID** | **READY (verify ownership)** | Name: `ElderCare`. Package ID: `com.eldercare.app`. Permanent after first upload — confirm it is available and registered in Firebase/Google Cloud/Meta |
| 3 | **Store listing** | **DRAFT READY** | Draft in [play_store_listing.md](file:///c:/Users/Kartik/StudioProjects/elder_care/docs/play_store_listing.md). **Do NOT** advertise Fitbit, fall detection, or medical vitals monitoring (no writers exist in app) |
| 4 | **Short description** (max 80 chars) | **MANUAL** | Write concise accurate summary (e.g., *"Family caregiving: reminders, Safe Zone alerts, SOS & chat with consent."*) |
| 5 | **Full description** (max 4,000 chars) | **DRAFT READY** | Use [play_store_listing.md](file:///c:/Users/Kartik/StudioProjects/elder_care/docs/play_store_listing.md) including the mandatory **non-medical / non-emergency / call 112 disclaimer** |
| 6 | **App icon** (512×512 PNG, 32-bit, ≤ 1 MB) | **BLOCKED (asset too small)** | [eldercare_logo.png](file:///c:/Users/Kartik/StudioProjects/elder_care/assets/images/eldercare_logo.png) is **386×386 px** — export a crisp **512×512 PNG** store icon (and consider adding Android adaptive icons) |
| 7 | **Feature graphic** (1024×500 PNG/JPG) | **MISSING** | Design and export a 1024×500 feature graphic with no misleading medical claims |
| 8 | **Phone screenshots** (2–8 screenshots, 16:9 or 9:16, 320–3840 px) | **MISSING** | Capture clean screenshots from a real device/emulator (login/home, caregiver dashboard, Safe Zone map, reminders, SOS dialog, chat) — no test PII |
| 9 | **Privacy policy URL** (public HTTPS, non-PDF) | **BLOCKED (unhosted)** | [legal/privacy.html](file:///c:/Users/Kartik/StudioProjects/elder_care/legal/privacy.html) is drafted and matches `policies_screen.dart`, **but NOT hosted yet**. Host on owned HTTPS domain and update `env/prod.json` + `AppConfig.privacyPolicyUrl` (currently defaults to `https://eldercare.app/legal/privacy.html`) |
| 10 | **App access instructions** | **MANUAL** | Provide working **reviewer demo credentials** (1 Caregiver + 1 Care Receiver pre-linked, with sample tasks & Safe Zone, email already verified, 2FA disabled) and explain how to test SOS, Safe Zone, and Health Connect |
| 11 | **Data Safety form** | **DRAFT READY — MANUAL** | Complete using [06_privacy_and_data_safety.md](file:///c:/Users/Kartik/StudioProjects/elder_care/production_audit/06_privacy_and_data_safety.md) verbatim after legal review |
| 12 | **Content rating (IARC)** | **MANUAL** | Answer **Yes** to user interaction (1:1 chat) and physical location sharing (with consent); accurately disclose non-medical reminder app |
| 13 | **Target audience** | **MANUAL** | Select **18+** (adults coordinating elder care). Do **not** include children under 13/18 (matches `privacy.html` §7) |
| 14 | **Ads declaration** | **READY — MANUAL** | Select **No, my app does not contain ads** (verified: zero ad SDKs in `pubspec.lock` or manifest) |
| 15 | **Permissions declaration (`FGS specialUse` & `FSI`)** | **MANUAL + VIDEO** | Submit `FOREGROUND_SERVICE_SPECIAL_USE` declaration + unlisted YouTube demo video for `AlarmService`, and `USE_FULL_SCREEN_INTENT` declaration if prompted |
| 16 | **Health-related app declarations** | **MANUAL + VIDEO** | Complete **Health Apps declaration** (Activity & Fitness + Medication & Treatment Management; *not* a regulated medical device) AND **Health Connect declaration** for `READ_STEPS` (read-only + demo video) |
| 17 | **Background location justification** | **MANUAL + VIDEO** | Submit Location Permissions form with core-feature justification (Safe Zone exit/entry alerts) + unlisted YouTube demo video showing disclosure → "Allow all the time" → closed-app alert |
| 18 | **Exact alarm requirements** | **READY (verify UX)** | `USE_EXACT_ALARM` removed; uses `SCHEDULE_EXACT_ALARM` with `canScheduleExactAlarms()` check + Settings prompt. Explain in App Review notes if asked |
| 19 | **Account deletion** (in-app + web URL) | **PARTIAL / BLOCKED** | In-app exists (`Profile → Help & Support → Delete Account`). Web page [legal/data-deletion.html](file:///c:/Users/Kartik/StudioProjects/elder_care/legal/data-deletion.html) still has placeholder `REPLACE_WITH_PUBLIC_ANON_KEY_WHEN_HOSTING` and is **unhosted**! Configure anon key, host via HTTPS, enter URL in Play Console Data Safety form |
| 20 | **Internal & closed testing** | **MANUAL** | Upload signed AAB to **Internal Testing** first (dogfood on physical devices API 26–36), then promote to **Closed Testing** with ≥ 12 real testers (aim 15–20) |
| 21 | **Production access requirements** | **MANUAL** | If personal account created ≥ Nov 13, 2023, complete 14 continuous days of ≥ 12 opted-in testers, then answer Play Console production readiness questionnaire |
| 22 | **Current Google Play policies** | **VERIFIED (Dec 2026)** | API 36 met (`targetSdk = 36`); 16 KB page size deadline **Feb 1, 2027** (re-verify final signed AAB!); Play App Signing mandatory for `.aab` uploads |

---

## Pre-Submission Do-Not-Forget Checks

- Do **not** submit any health claim implying diagnosis, treatment, or fall detection (`health_vitals` / `fitbit_connected` / `fall_detected` have zero writers).
- Confirm reviewer demo accounts **do not** expire or hit email-confirmation walls.
- Verify **both** `privacy.html` and `data-deletion.html` load cleanly over HTTPS with HTTP `200`, valid TLS certificate, no login wall, and working `delete-account` CORS for your hosted domain (`supabase/functions/_shared/cors.ts`!).
- Confirm `supabase/functions/send-fcm` and `trigger-alarms` (updated to `alarm_channel_v2`) are deployed **before** reviewers test pushes.
