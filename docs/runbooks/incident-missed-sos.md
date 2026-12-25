# Runbook: Missed SOS Alert & Personal Data Breach Incident (`REL-13`, `REL-16`, `REL-10`)

## Severity Classification
- **SEV-1 (Critical):** SOS alert saved but push not delivered, `send-fcm` returning `5xx`, `trigger-alarms` down > 3 minutes, or suspected personal data breach.
- **SEV-2 (High):** Delayed notification, single caregiver token missing/stale, OEM battery killing background receiver.

---

## Part A — Missed SOS Triage (0–15 Minutes)
1. **Confirm DB Record:** Check `public.sos_alerts` for the timestamp and `user_id` (was the row inserted?).
   - *No row:* Network/device/GPS/app crash issue — check Crashlytics & receiver device connectivity.
   - *Row exists:* Proceed to step 2.
2. **Check Edge Function & FCM Logs:** Search Supabase Logs (`fn = "send-fcm"`, `event = "recipient_token_missing"` or `"dispatch_failed"`).
   - Check if `users.fcm_token` is `NULL` on caregiver (logged out, reinstalled, or cleared).
   - Check Google Firebase Status Dashboard for FCM outages.
3. **Check Caregiver Device Settings:** Notification permission, `alarm_channel` muted, DND override, Full-Screen Intent special access, OEM battery optimization.
4. **Immediate Mitigation:**
   - If caused by a recent release → **Halt rollout** in Play Console immediately.
   - If caused by missing/broken Edge Function secret or OAuth error → fix secret & redeploy immediately.
   - Remind affected family that for live emergencies they should **call 112 directly**.
5. **Post-Mortem (24–72 Hours):**
   - Document timeline, root cause, affected accounts/OS versions/OEMs, and preventive fix + automated regression test.

---

## Part B — Personal Data Breach Response (India DPDP Rules 2025, Rule 7)
> **Verify final legal obligations with Indian privacy counsel (`REL-10`).**

1. **Contain (0–2 Hours):** Rotate compromised secrets (`SECURITY_REMEDIATION_PHASE1.md`), revoke leaked tokens/sessions, halt affected release, preserve forensic logs (do **not** overwrite).
2. **Assess Scope:** Identify affected users, data categories exposed (location, health/steps, messages, auth), and start/end window.
3. **Notify Without Delay + 72-Hour Follow-Up:**
   - Notify **affected Data Principals** (clear plain-language notice: what happened, likely impact, mitigation, contact email `work.kartikkumar@gmail.com`).
   - Notify the **Data Protection Board of India (DPBI)** with root-cause summary, extent of breach, remedial measures, and preventive actions within **72 hours** (per Rule 7 timelines).
