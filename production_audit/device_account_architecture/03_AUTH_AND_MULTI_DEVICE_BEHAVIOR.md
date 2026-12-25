# 03. Authentication & Multi-Device Behavior

## 1. Verdict (`VERIFIED`)

ElderCare matches **Scenario C**:
> **Has no explicit device restriction and relies solely on default Supabase Auth behavior.**

Multiple phones and tablets can simultaneously authenticate into the same caregiver account or the same care-receiver account. Supabase Auth issues independent sessions/refresh tokens per client installation. **However, several downstream subsystems implicitly assume one device per account**, causing silent failures when multiple devices are logged in simultaneously.

---

## 2. Conceptual Distinction

| Concept | How ElderCare Models It Today | Multi-Instance Support |
|---|---|---|
| **User Account** | Row in `auth.users` + `public.users` (`id UUID`) | 1 per user |
| **Auth Session** | Supabase GoTrue JWT + refresh token per client (`supabase_flutter` default storage + Android `GeofencePrefs`) | Multiple concurrent sessions allowed |
| **Physical Device / App Installation** | **NOT modeled.** No `device_id` or `installation_id` exists. | Broken (overwrites `users.fcm_token`, `device_status`, `device_alarm_health`) |
| **FCM Registration Token** | Single column `public.users.fcm_token` | Only 1 active token per account (last writer wins) |
| **Caregiving Relationship** | Row in `public.care_links (caregiver_id, receiver_id)` | M:N supported |

---

## 3. Complete Authentication Lifecycle Trace (`VERIFIED`)

### A. Initialization & Early Error Guard
- `lib/main.dart:28-32` calls `Supabase.initialize(url: AppConfig.supabaseUrl, anonKey: AppConfig.supabaseAnonKey)` with default session persistence (`supabase_flutter` uses `SharedPreferences` / local storage by default).
- `AuthController.installEarlyAuthErrorGuard()` (`lib/modules/auth/controllers/auth_controller.dart:167-180`) buffers non-transient cold-start OAuth deep-link errors before `AuthController` mounts.

### B. Sign-Up
- `AuthController.signUp()` (`auth_controller.dart:293-366`) calls `supabase.auth.signUp(email, password, data: {'full_name': fullName})`.
- If email confirmation is required (`response.session == null`), it defers DB profile creation until first confirmed sign-in.
- Otherwise, it upserts `public.users` (`role` omitted / `NULL`), assigns a legacy 6-digit `care_id` (`generateAndAssignCareId`), and routes to `RoleSelectionView`.
- Local config note: `supabase/config.toml:169` has `enable_refresh_token_rotation = true`, `refresh_token_reuse_interval = 10`, `jwt_expiry = 3600`, `minimum_password_length = 6`. **Live production Supabase Auth dashboard settings are `NOT VERIFIED`.**

### C. Login (Email/Password & OAuth)
- Email/password: `AuthController.logIn()` (`auth_controller.dart:370-409`) calls `signInWithPassword()`.
- OAuth: `signInWithGoogle()` (`auth_controller.dart:413-444`) and `signInWithFacebook()` (`auth_controller.dart:448-477`) call `signInWithOAuth()` with redirect `io.supabase.flutter://login-callback/`.
- `onAuthStateChange` handles `AuthChangeEvent.signedIn` (`auth_controller.dart:256-274`), calls `insertUserIfNew(session.user)`, and routes via `fetchRoleAndNavigate(session.user.id)`.
- **No device limit check or prior-session revocation occurs on login.**

### D. Session Restoration & Token Refresh
- `SplashController._initApp()` (`lib/modules/splash/controllers/splash_controller.dart:21-109`):
  1. Checks `supabase.auth.currentSession`.
  2. Calls `supabase.auth.refreshSession().timeout(10s)`.
  3. On non-5xx `AuthException`, calls `performLogoutCleanup()`, signs out, and redirects to `LoginScreen`.
  4. On network/offline error, allows launch only if `cache:user:<uid>:profile` exists.
- Native Android background auth context is mirrored into Keystore-backed `EncryptedSharedPreferences` by `_syncNativeAuthContext()` (`caregiver_dashboard_controller.dart:126-143`, `carereceiver_dashboard_controller.dart:322-348`).
- `HeartbeatWorker.kt:55-61` proactively refreshes expired access tokens before hitting Supabase REST endpoints.
- **Note:** Because `enable_refresh_token_rotation = true` (local config), each device holds its own independent refresh-token family; refreshing on Device A does **not** invalidate Device B.

### E. Logout (Critical Multi-Device Side Effect)
- `AuthController.logOut()` (`auth_controller.dart:664-689`) calls:
  1. `performLogoutCleanup(userId: currentUid)` — flushes pending dose events, clears native alarms/geofences, closes Realtime channels, calls `NotificationService.clearTokenOnLogout(currentUid)`.
  2. `supabase.auth.signOut()` — note that in `supabase_flutter`, the default `SignOutScope` is `global` in Supabase Auth v2 unless `SignOutScope.local` is explicitly passed! **Important:** Verify `supabase_flutter` installed version default scope; explicit `scope: SignOutScope.local` is NOT specified at `auth_controller.dart:672` (`await supabase.auth.signOut().timeout(const Duration(seconds: 10));`), `auth_controller.dart:713`, or `auth_controller.dart:827`.
  3. Regardless of `signOut()` scope, `NotificationService.clearTokenOnLogout()` (`lib/core/services/notification_service.dart:283-312`) unconditionally executes:
     ```dart
     await _supabase.from('users').update({'fcm_token': null, ...}).eq('id', effectiveUid)
     ```
     **This wipes the FCM token for the entire user account**, breaking push notifications on any other device still signed in!

### F. Password Reset
- `AuthController.resetPassword()` (`auth_controller.dart:738-776`) calls `resetPasswordForEmail(..., redirectTo: "io.supabase.flutter://reset-callback/")`.
- `AuthController.setNewPassword()` (`auth_controller.dart:780-839`) calls `updateUser(UserAttributes(password: ...))`, cleans up locally, and signs out.

### G. Account Switching
- Switching accounts on the same phone requires logout then login. `performLogoutCleanup()` wipes user-namespaced `CacheService` keys (`cache:user:<uid>:*`), linked receiver caches, `AppImageCacheManager`, native alarms, native geofences, and `GeofencePrefs`.
- `fetchRoleAndNavigate()` (`auth_controller.dart:918-921`) also guards against `prevUid != userId` by clearing native geofences and Realtime channels.
- **No explicit UI switcher exists for multiple logged-in accounts simultaneously.**

### H. Session Revocation
- **No in-app "Active Devices" or "Log out other devices" feature exists.**
- Revoking a lost/stolen device requires password reset or admin `auth.admin` intervention (`NOT VERIFIED` whether Supabase global logout is configured as intended).
