# ElderCare Phase 03 — Authentication & Session Security Audit

> **Audit Date:** 25 December 2026
> **Scope:** [auth_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/auth/controllers/auth_controller.dart), [splash_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/splash/controllers/splash_controller.dart), [edit_profile_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/profile/controllers/edit_profile_controller.dart), [profile_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/profile/controllers/profile_controller.dart), [delete-account/index.ts](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/functions/delete-account/index.ts), [AndroidManifest.xml](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/src/main/AndroidManifest.xml), [GeofencePrefs.kt](file:///c:/Users/Kartik/StudioProjects/elder_care/android/app/src/main/kotlin/com/eldercare/app/GeofencePrefs.kt), and Dec 21 live evidence.
> **Important:** Live GoTrue Auth API flows were **not** re-run today (avoided creating live test accounts against unverified prod DB state). Results below strictly distinguish code inspection from Dec 21 live observations.

---

## 1. Authentication Flow Matrix

| Flow | Client Code Status | Live Verification | Findings / Risks |
|---|---|---|---|
| **Signup (email/password)** | Strong: handles `response.session == null` cleanly (does not write DB before confirmation), validates email (`isValidEmail`) & password (`8–128` chars + weak-default denylist), seeds DiceBear avatar with opaque UUID, sets role via `assign_user_role` RPC. | **FAIL (Dec 21):** Email confirmation was **OFF** (`session=IMMEDIATE`). Unverified today. | **P1 (`V-06`):** Enable **Confirm email** in Supabase Auth Dashboard before launch. Server-side password min length & leaked-password check unverified. |
| **Login (email/password)** | `_isLoggingIn` re-entrancy guard, 20s timeout, clears fields on success, maps errors to generic messages (prevents account enumeration). | Prior run: OK (21 Dec) | Verify Supabase Auth brute-force/rate limits in Dashboard. |
| **OAuth (Google / Facebook)** | `_isOAuthInFlight` guard, PKCE stream error guard (`installEarlyAuthErrorGuard`) handles verifier mismatch cleanly. | Unverified on release build | **P2 (`V-17`):** Uses unverified custom scheme `io.supabase.flutter://login-callback/` (`android:autoVerify="false"`). Migrate to verified HTTPS App Links. |
| **Logout** | Centralized idempotent `performLogoutCleanup()`: flushes pending dose events (4s timeout), clears native geofences + alarms + encrypted prefs, closes `LocationRealtimeManager` + all chat channels, clears FCM token server/local, deletes GetX controllers, clears user cache & image cache, calls `supabase.auth.signOut()` (10s timeout). | Local tests exist (`test/`); live device re-test recommended | **Minor (`V-09`):** `cache:user:<chatId>:failed_messages` is keyed by `chatId`, **not** `userId`, so logout leaves unsent messages on disk! **Minor:** `signOut()` scope not explicitly set to `SignOutScope.global` vs `local` — verify whether revoking only current device or all devices is intended. |
| **Session persistence** | Supabase Flutter SDK persists session; native headless Android workers mirror auth context into Keystore-backed `EncryptedSharedPreferences` (`GeofencePrefs.kt`). | Unverified on device restart | `security-crypto:1.1.0` deprecated (**V-18**). Check `GeofencePrefs.saveAuthContext`: clears previous user data on UID change, **but** never clears `KEY_CAREGIVER_ID` when blank. |
| **Token refresh** | `SplashController._initApp()` calls `supabase.auth.refreshSession()` with 10s timeout. Native `GeofenceBroadcastReceiver` / `AlarmSyncHelper` refresh tokens when needed. | Unverified live | Good: offline fallback only allowed when `cachedProfile != null` and error looks offline/5xx. Minor risk: a revoked user remains in cached UI while offline until connectivity returns. |
| **Expired / revoked session** | `SplashController` treats `AuthException` (non-5xx) as invalid → runs `performLogoutCleanup()`, `signOut()`, redirects to `LoginScreen`. | Unverified live | Good fail-closed behavior. Ensure mid-session 401 token refresh failures also route cleanly to `LoginScreen` via `onAuthStateChange(signedOut)`. |
| **Password reset** | `resetPassword()` validates email, uses generic success message (prevents email enumeration!), sets `isPasswordRecovery` flag on `AuthChangeEvent.passwordRecovery` so Splash won't overwrite `NewPasswordScreen`. `setNewPassword()` validates password, updates via `auth.updateUser`, forces full logout + `signOut()`. | Unverified live | **P2 (`V-17`):** Uses unverified `io.supabase.flutter://reset-callback/`. Ensure Supabase Redirect URLs allowlist contains only exact app links. |
| **Invalid credentials** | Sets `wrongPassword.value = true`, shows generic `"Invalid email or password."`. | Unverified live | Good. |
| **App restart** | `SplashController` checks `AppUpdateService` (fail-open on network error), checks `isPasswordRecovery`, validates session, resolves role + link status, navigates accordingly. | Unverified live | Good ordering in `main.dart` (SDKs initialized before `AppLifecycleHandler`). |
| **Unauthorized navigation** | `fetchRoleAndNavigate()` enforces role selection when `role` is null/invalid, enforces `CareLinkScreen` / `CareIdDisplayScreen` when unlinked. | Unverified live | **Note:** Client navigation guards are UX only — backend RLS (`V-01`) is the real boundary! |
| **Account deletion** | `ProfileController.onDeleteAccountTap()` shows confirmation dialog → `AuthController.deleteAccount()` invokes `delete-account` Edge Function → `performLogoutCleanup()` + `signOut()`. | Live Dec 21: 5/5 QA accounts deleted `HTTP 200`; unauth POST today: `HTTP 401`. | **P2 (`V-12`):** See Section 2 below. |

---

## 2. Detailed `delete-account` Audit Findings (`V-12`)

File: [supabase/functions/delete-account/index.ts](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/functions/delete-account/index.ts)

1. **No step-up / recent re-authentication:** A stolen or unattended unlocked device/session token can permanently delete the entire account (and all caregiving records) with a single `POST`/`DELETE` request (zero confirmation token, password re-entry, or recent `amr`/`iat` check).
2. **Non-atomic deletion order:** `deleteUserData(userId)` runs *before* `deleteAuthUser(userId)`. If `deleteAuthUser` fails (transient Auth API error), all profile/caregiving rows are already erased while the user can still sign in as a ghost auth account. Consider soft-disabling/banning the Auth user or deleting Auth first after capturing `legacyProfileImageUrl` (note: FK cascades still work when deleting `users` after Auth, or wrap DB cleanup in an RPC transaction!).
3. **Missing explicit cleanup tables:** Does not explicitly delete `dose_logs` or `device_alarm_health` (relies entirely on `ON DELETE CASCADE` from `users(id)`). Also does not null out `caregiver_id` references cleanly across unowned tables if cascade/set-null differs on live schema.
4. **Silent `task_completions.user_id` mismatch:** Line 184 calls `.from("task_completions").delete().eq("user_id", userId)` while RLS (`20261221010000`) assumes `task_completions` joins via `task_id` — error `42703` is silently swallowed. Verify live column name.
5. **Retention contradiction:** Line 181 deletes `user_consents` rows even though [20261221030000_release_readiness_config_consent.sql](file:///c:/Users/Kartik/StudioProjects/elder_care/supabase/migrations/20261221030000_release_readiness_config_consent.sql#L71) specifies retaining consent audit logs `>= 1 year as required by law`. Align legal policy + schema (e.g., pseudonymize/detach vs delete).
6. **Cloudinary Admin API pagination & timeout:** Prefix delete only deletes up to 100 assets per call and has no `AbortSignal.timeout`.
7. **No rate limiting:** Unlike `send-fcm` and `cloudinary-sign`, `delete-account` has no rate limit.

---

## 3. Profile Email Desync Observation

In [edit_profile_controller.dart](file:///c:/Users/Kartik/StudioProjects/elder_care/lib/modules/profile/controllers/edit_profile_controller.dart#L253-L263), changing email calls `supabase.auth.updateUser(UserAttributes(email: newEmail))` without updating `public.users.email` (good for security — avoids spoofing unconfirmed email!). However, confirm whether a DB trigger on `auth.users` syncs confirmed email changes back into `public.users.email`; otherwise the displayed profile email will stay stale after confirmation.

---

## 4. Recommended Auth Dashboard Checks

- **Email Confirmation:** ON (`Confirm email`).
- **Password Policy:** Min length ≥ 8 (recommend 10–12), reject compromised passwords (HIBP check if on Pro).
- **Rate Limits:** Verify signup, login, token refresh, and password recovery rate limits in Supabase Auth.
- **Session Lifetime:** Review JWT expiry (default 3600s) and refresh-token reuse detection / rotation (ON).
- **Redirect URLs:** Exact allowlist only; remove any wildcard `*` entries.
- **OAuth Providers:** Confirm Google/Facebook client secrets are set only in Supabase Auth Dashboard and Meta App Secret was rotated.
- **MFA:** Consider optional TOTP MFA for caregivers post-launch.
