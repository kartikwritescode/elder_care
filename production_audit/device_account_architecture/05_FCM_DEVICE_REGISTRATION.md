# 05. FCM & Device Registration Investigation

## 1. Architecture Summary (`VERIFIED`)

ElderCare uses **Firebase Cloud Messaging (HTTP v1)** dispatched through two Supabase Edge Functions:
- `supabase/functions/send-fcm/index.ts` (client-triggered notifications & remote device commands)
- `supabase/functions/trigger-alarms/index.ts` (cron-triggered due alarms & missed-alarm escalations)

Both functions resolve the recipient's token from a **single scalar column**:
```sql
SELECT fcm_token FROM public.users WHERE id = targetId;
```

**Verdict:** The current FCM implementation **cannot safely support multiple devices per account**.

---

## 2. Token Lifecycle Trace (`VERIFIED`)

| Stage | Location | Actual Behavior |
|---|---|---|
| **Generation** | `NotificationService.syncFcmToken()` (`lib/core/services/notification_service.dart:513-532`) | Calls `_fcm.getToken()` and delegates to `_saveTokenToDatabase(token)`. |
| **Storage (Server)** | `NotificationService._saveTokenToDatabase()` (`notification_service.dart:580-583`) | Executes `supabase.from('users').update({'fcm_token': token, 'updated_at': ...}).eq('id', userId)`. **Overwrites any previous device's token.** |
| **Storage (Native Refresh)** | `MyFirebaseMessagingService.onNewToken()` (`MyFirebaseMessagingService.kt:452-493`) | Saves pending token in `GeofencePrefs`, then PATCHes `/rest/v1/users?id=eq.<userId>` with `{"fcm_token": token}`. **Overwrites any other device's token.** |
| **Storage (Local Cache)** | `CacheService` (`cache:user:<uid>:fcm_token`) + `GeofencePrefs` (`fcm_pending_token`) | Scoped locally per app installation and user ID. |
| **Deduplication** | `NotificationService.shouldPersistTokenForSession()` (`notification_service.dart:543-559`) | Writes once per app session or when token changes / `force: true`. |
| **Stale Token Cleanup** | `send-fcm/index.ts:491-499` | On `404:UNREGISTERED` or `400:INVALID_ARGUMENT`, sets `users.fcm_token = null` **only if `fcm_token = staleToken`** (safe conditional clear). |
| **Stale Token in Cron** | `trigger-alarms/index.ts:214-226` | Skips retry on `404:UNREGISTERED` / `400:INVALID_ARGUMENT`, but **does not clear `users.fcm_token`**. |
| **Logout Clearing** | `NotificationService.clearTokenOnLogout()` (`notification_service.dart:283-312`) | Calls `users.update({'fcm_token': null}).eq('id', effectiveUid)` **unconditionally**, then calls `_fcm.deleteToken()`. |

---

## 3. Specific Multi-Device Failure Modes (`VERIFIED`)

1. **Silent Last-Writer-Wins Overwrite:**
   - Caregiver logs into Phone A → `users.fcm_token = TokenA`.
   - Caregiver logs into Phone B → `users.fcm_token = TokenB`.
   - **SOS alerts, missed-dose alerts, and chats stop arriving on Phone A permanently** until Phone A opens/resumes and overwrites `TokenB` (ping-pong loop).
2. **Cross-Device Logout Poisoning:**
   - Caregiver logs out of Tablet B.
   - `clearTokenOnLogout()` sets `users.fcm_token = null` for the entire account (no `.eq('fcm_token', localToken)` guard!).
   - Phone A (still logged in) stops receiving all pushes silently until restarted/resumed.
3. **Care-Receiver Remote Commands Hit Only One Phone:**
   - `schedule_alarm`, `cancel_alarm`, `sync_schedules`, `sync_geofence`, and `remove_geofence` are delivered only to whichever device wrote `users.fcm_token` last.
4. **Cross-Account Protection on Shared Device (Already Good):**
   - `MyFirebaseMessagingService.matchesActiveUser()` (`lines 259-273`) fails closed when `receiver_id` or active signed-in `GeofencePrefs.getAuthUserId()` is missing or mismatched.
   - `matchesOptionalTarget()` (`lines 281-291`) requires an active signed-in user and rejects mismatched `target_user_id`.
   - `send-fcm` binds `outboundData.target_user_id = receiverId` (`send-fcm/index.ts:327-330`) and enforces role-direction allowlists (`CAREGIVER_ONLY_TYPES` vs `RECEIVER_ONLY_TYPES`, `lines 51-70`).
   - Therefore, a caregiver's notification **cannot** accidentally reach an unrelated care receiver as long as `clearTokenOnLogout()` succeeds and the backend `send-fcm` is deployed.
5. **Notification Duplication Risk:**
   - Today, push notifications cannot be duplicated *across devices* because only one token exists.
   - **However**, local medication alarms scheduled by `AlarmSyncService.syncAllAlarmsToDevice()` **will ring simultaneously on every receiver device** that has logged in and synced schedules from Supabase.
