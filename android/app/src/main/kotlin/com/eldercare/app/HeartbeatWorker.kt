package com.eldercare.app

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.location.Location
import android.os.BatteryManager
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import com.google.android.gms.location.LocationServices
import com.google.android.gms.tasks.Tasks
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.TimeUnit

/**
 * Low-battery periodic background worker (Option B, 30-min minimum interval):
 *  1. Flushes pending offline geofence events with per-recipient retry tracking & TTL.
 *  2. Flushes stranded `pending_handled_sos_ids` and `fcm_pending_token`.
 *  3. Syncs battery level & charging state (`device_status`).
 *  4. Uploads last known location using its REAL `location.time` + `last_activity_at`.
 */
class HeartbeatWorker(
    appContext: Context,
    params: WorkerParameters
) : Worker(appContext, params) {

    override fun doWork(): Result {
        val auth = NativeAuthTokenManager.getValidAuth(applicationContext, forceRefresh = false)
        if (auth == null) {
            if (GeofencePrefs.getAuthContext(applicationContext) == null) {
                Log.d(TAG, "No active auth context; cancelling heartbeat work.")
                cancel(applicationContext)
                return Result.success()
            }
            return Result.retry()
        }

        var hadRetryableFailure = false

        // 1. Flush ack-based pending offline geofence events.
        try {
            if (flushPendingEvents(auth)) hadRetryableFailure = true
        } catch (e: Exception) {
            hadRetryableFailure = true
            Log.w(TAG, "Pending geofence flush failed (${e.javaClass.simpleName})")
        }

        // 2. Flush stranded pending_handled_sos_ids queue.
        try {
            val pendingSosIds = AlarmScheduler.getPendingHandledSosIds(applicationContext)
            for (sosId in pendingSosIds) {
                AlarmSyncHelper.markSosAlertHandledBlocking(applicationContext, sosId)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Pending SOS ack flush failed (${e.javaClass.simpleName})")
        }

        // 3. Flush stranded fcm_pending_token queue.
        try {
            val pendingToken = GeofencePrefs.getPendingFcmToken(applicationContext)
            if (!pendingToken.isNullOrBlank()) {
                val encodedUid = NativeAuthTokenManager.encodeQueryValue(auth.userId)
                val code = executeHttp(
                    urlStr = "${auth.supabaseUrl}/rest/v1/users?id=eq.$encodedUid",
                    method = "PATCH",
                    body = JSONObject().put("fcm_token", pendingToken).toString(),
                    headers = mapOf(
                        "apikey" to auth.supabaseAnonKey,
                        "Authorization" to "Bearer ${auth.accessToken}",
                        "Prefer" to "return=minimal"
                    )
                ).first
                if (code in 200..299) {
                    GeofencePrefs.clearPendingFcmToken(applicationContext, pendingToken)
                } else if (isRetryableHttpCode(code)) {
                    hadRetryableFailure = true
                }
            }
        } catch (e: Exception) {
            hadRetryableFailure = true
            Log.w(TAG, "Pending FCM token sync failed (${e.javaClass.simpleName})")
        }

        // 4. Sync battery & charging status (`device_status`).
        try {
            val (level, isCharging) = readBatteryState(applicationContext)
            if (level in 0..100) {
                val nowIso = formatUtcIso(System.currentTimeMillis())
                val body = JSONObject().apply {
                    put("user_id", auth.userId)
                    put("battery_level", level)
                    put("charging", isCharging)
                    put("updated_at", nowIso)
                }
                val code = postUpsert(
                    auth = auth,
                    url = "${auth.supabaseUrl}/rest/v1/device_status?on_conflict=user_id",
                    body = body.toString()
                )
                if (isRetryableHttpCode(code)) hadRetryableFailure = true
                Log.d(TAG, "Heartbeat device_status HTTP $code (bat=$level%, chg=$isCharging)")
            }
        } catch (e: Exception) {
            hadRetryableFailure = true
            Log.w(TAG, "Heartbeat battery sync failed (${e.javaClass.simpleName})")
        }

        // 5. Sync last known location using its REAL fix timestamp + fresh `last_activity_at`.
        try {
            val loc = readLastKnownLocation(applicationContext)
            val nowIso = formatUtcIso(System.currentTimeMillis())
            val body = JSONObject().apply {
                put("user_id", auth.userId)
                put("last_activity_at", nowIso)
                if (loc != null && isValidCoord(loc.latitude, loc.longitude)) {
                    put("latitude", loc.latitude)
                    put("longitude", loc.longitude)
                    val fixTimeMs = loc.time.takeIf { it > 0L } ?: System.currentTimeMillis()
                    put("updated_at", formatUtcIso(fixTimeMs))
                }
            }
            val code = postUpsert(
                auth = auth,
                url = "${auth.supabaseUrl}/rest/v1/user_locations?on_conflict=user_id",
                body = body.toString()
            )
            if (isRetryableHttpCode(code)) hadRetryableFailure = true
            Log.d(TAG, "Heartbeat user_locations HTTP $code (hasLoc=${loc != null})")
        } catch (e: Exception) {
            hadRetryableFailure = true
            Log.w(TAG, "Heartbeat location sync failed (${e.javaClass.simpleName})")
        }

        return if (hadRetryableFailure) Result.retry() else Result.success()
    }

    /**
     * Returns true when any event failed transiently and should trigger a worker retry.
     */
    private fun flushPendingEvents(auth: SupabaseAuthContext): Boolean {
        val raw = GeofencePrefs.peekPendingEvents(applicationContext)
        val arr = try {
            JSONArray(raw)
        } catch (_: Exception) {
            return false
        }
        if (arr.length() == 0) return false

        val ackedIds = mutableSetOf<String>()
        val fetchedCaregivers = fetchCaregiverIds(auth).ifEmpty {
            listOfNotNull(auth.caregiverId).filter { it.isNotBlank() }
        }
        val nowMs = System.currentTimeMillis()
        var needsRetry = false

        for (i in 0 until arr.length()) {
            val event = arr.optJSONObject(i) ?: continue
            val eventId = event.optString("event_id")
            val receiverId = event.optString("receiver_id")
            val retryCount = event.optInt("retry_count", 0)
            val queuedAtMs = event.optLong("queued_at_ms", nowMs)
            val ageMs = (nowMs - queuedAtMs).coerceAtLeast(0L)

            if (receiverId.isNotBlank() && receiverId != auth.userId) {
                if (eventId.isNotBlank()) ackedIds.add(eventId)
                continue
            }

            // Drop expired (>24h) or exhausted (>5 retries) events to avoid poison pills.
            if (shouldDropPendingEvent(retryCount, ageMs)) {
                if (eventId.isNotBlank()) ackedIds.add(eventId)
                Log.w(TAG, "Dropping stale/exhausted geofence event (retries=$retryCount, ageMs=$ageMs)")
                continue
            }

            var locOk = event.optBoolean("location_synced", false)
            val eventTs = event.optString("timestamp").takeIf { it.isNotBlank() }
                ?: formatUtcIso(queuedAtMs)
            if (!locOk) {
                if (event.has("latitude") && event.has("longitude")) {
                    val lat = event.optDouble("latitude", Double.NaN)
                    val lng = event.optDouble("longitude", Double.NaN)
                    if (isValidCoord(lat, lng)) {
                        val body = JSONObject().apply {
                            put("user_id", auth.userId)
                            put("latitude", lat)
                            put("longitude", lng)
                            // Use the event's ACTUAL timestamp instead of now().
                            put("last_activity_at", eventTs)
                            put("updated_at", eventTs)
                        }
                        val code = postUpsert(
                            auth = auth,
                            url = "${auth.supabaseUrl}/rest/v1/user_locations?on_conflict=user_id",
                            body = body.toString()
                        )
                        locOk = code in 200..299 || !isRetryableHttpCode(code)
                    } else {
                        locOk = true
                    }
                } else {
                    locOk = true
                }
            }

            val existingPending = readStringList(event.optJSONArray("pending_recipient_ids"))
            val targetRecipients = if (existingPending.isNotEmpty()) existingPending else fetchedCaregivers
            var remainingRecipients: List<String> = emptyList()
            var alertOk = true

            if (event.optBoolean("should_alert", false)) {
                if (targetRecipients.isEmpty()) {
                    // Do not loop forever for unlinked receivers — count retry toward cap.
                    alertOk = false
                } else {
                    val transition = event.optString("transition")
                    val isOutside = event.optBoolean("is_outside", false)
                    val geofenceId = event.optString("geofence_id")
                    val title = if (transition == "EXIT") "Safe Zone Alert!" else "Safe Zone Update"
                    val bodyText = if (transition == "EXIT") {
                        "The receiver has left the safe zone."
                    } else {
                        "The receiver has returned to the safe zone."
                    }
                    remainingRecipients = sendGeofenceBatchAlert(
                        auth = auth,
                        recipientIds = targetRecipients,
                        title = title,
                        body = bodyText,
                        transition = transition,
                        isOutside = isOutside,
                        geofenceId = geofenceId
                    )
                    alertOk = remainingRecipients.isEmpty()
                }
            }

            if (locOk && alertOk && eventId.isNotBlank()) {
                ackedIds.add(eventId)
            } else if (eventId.isNotBlank()) {
                val nextRetries = retryCount + 1
                if (shouldDropPendingEvent(nextRetries, ageMs)) {
                    ackedIds.add(eventId)
                } else {
                    GeofencePrefs.updatePendingEvent(
                        context = applicationContext,
                        eventId = eventId,
                        retryCount = nextRetries,
                        locationSynced = locOk,
                        pendingRecipientIds = remainingRecipients
                    )
                    needsRetry = true
                }
            }
        }

        GeofencePrefs.ackPendingEvents(applicationContext, ackedIds)
        return needsRetry
    }

    /**
     * Sends a batched `send-fcm` request for [recipientIds] and returns ONLY
     * the recipient IDs that failed transiently and must be retried later.
     */
    private fun sendGeofenceBatchAlert(
        auth: SupabaseAuthContext,
        recipientIds: List<String>,
        title: String,
        body: String,
        transition: String,
        isOutside: Boolean,
        geofenceId: String
    ): List<String> {
        val fcmBody = JSONObject().apply {
            put("receiverIds", JSONArray(recipientIds))
            put("data", JSONObject().apply {
                put("type", "location_alert")
                put("channel_id", "update_channel")
                put("title", title)
                put("body", body)
                put("transition", transition)
                put("is_outside", isOutside.toString())
                if (geofenceId.isNotBlank()) put("geofence_id", geofenceId)
            })
            put("notification", JSONObject().apply {
                put("title", title)
                put("body", body)
            })
        }
        val (code, respText) = executeHttp(
            urlStr = "${auth.supabaseUrl}/functions/v1/send-fcm",
            method = "POST",
            body = fcmBody.toString(),
            headers = mapOf(
                "apikey" to auth.supabaseAnonKey,
                "Authorization" to "Bearer ${auth.accessToken}"
            )
        )
        if (code in 200..299 && !respText.isNullOrBlank()) {
            return parseRetryableRecipientsFromBatch(respText, recipientIds)
        }
        if (code == 400) {
            // Backward-compatible fallback if old single-recipient send-fcm is still deployed.
            val failed = mutableListOf<String>()
            for (cid in recipientIds) {
                val singleBody = JSONObject(fcmBody.toString()).apply {
                    remove("receiverIds")
                    put("receiverId", cid)
                }
                val singleCode = executeHttp(
                    urlStr = "${auth.supabaseUrl}/functions/v1/send-fcm",
                    method = "POST",
                    body = singleBody.toString(),
                    headers = mapOf(
                        "apikey" to auth.supabaseAnonKey,
                        "Authorization" to "Bearer ${auth.accessToken}"
                    )
                ).first
                if (isRetryableHttpCode(singleCode)) failed.add(cid)
            }
            return failed
        }
        return if (isRetryableHttpCode(code)) recipientIds else emptyList()
    }

    private fun readStringList(arr: JSONArray?): List<String> {
        if (arr == null) return emptyList()
        val out = mutableListOf<String>()
        for (i in 0 until arr.length()) {
            val s = arr.optString(i).trim()
            if (s.isNotEmpty()) out.add(s)
        }
        return out
    }

    private fun readBatteryState(context: Context): Pair<Int, Boolean> {
        val intent = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            ?: return Pair(-1, false)
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100).coerceAtLeast(1)
        val pct = if (level >= 0) ((level * 100f) / scale).toInt().coerceIn(0, 100) else -1
        val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
        val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL
        return Pair(pct, charging)
    }

    private fun readLastKnownLocation(context: Context): Location? {
        if (!GeofenceManager.hasFineLocationPermission(context) &&
            !GeofenceManager.hasCoarseLocationPermission(context)
        ) {
            return null
        }
        return try {
            val client = LocationServices.getFusedLocationProviderClient(context)
            Tasks.await(client.lastLocation, 5, TimeUnit.SECONDS)
        } catch (e: Exception) {
            Log.d(TAG, "Fused lastLocation unavailable in worker: ${e.message}")
            null
        }
    }

    private fun isValidCoord(lat: Double, lng: Double): Boolean {
        return lat.isFinite() && lng.isFinite() &&
            lat in -90.0..90.0 && lng in -180.0..180.0 &&
            !(lat == 0.0 && lng == 0.0)
    }

    private fun postUpsert(auth: SupabaseAuthContext, url: String, body: String): Int {
        return executeHttp(
            urlStr = url,
            method = "POST",
            body = body,
            headers = mapOf(
                "apikey" to auth.supabaseAnonKey,
                "Authorization" to "Bearer ${auth.accessToken}",
                "Prefer" to "resolution=merge-duplicates"
            )
        ).first
    }

    private fun fetchCaregiverIds(auth: SupabaseAuthContext): List<String> {
        val encodedUid = NativeAuthTokenManager.encodeQueryValue(auth.userId)
        val resp = executeHttp(
            urlStr = "${auth.supabaseUrl}/rest/v1/care_links?receiver_id=eq.$encodedUid&select=caregiver_id",
            method = "GET",
            body = null,
            headers = mapOf(
                "apikey" to auth.supabaseAnonKey,
                "Authorization" to "Bearer ${auth.accessToken}"
            )
        )
        if (resp.first !in 200..299 || resp.second == null) return emptyList()
        return try {
            val arr = JSONArray(resp.second!!)
            val ids = mutableListOf<String>()
            for (i in 0 until arr.length()) {
                val cid = arr.optJSONObject(i)?.optString("caregiver_id")
                if (!cid.isNullOrBlank() && !ids.contains(cid)) ids.add(cid)
            }
            ids
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun executeHttp(
        urlStr: String,
        method: String,
        body: String?,
        headers: Map<String, String>
    ): Pair<Int, String?> {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                connectTimeout = 5_000
                readTimeout = 5_000
                setRequestProperty("Content-Type", "application/json")
                headers.forEach { (k, v) -> setRequestProperty(k, v) }
                if (body != null) {
                    doOutput = true
                    OutputStreamWriter(outputStream, Charsets.UTF_8).use { it.write(body) }
                }
            }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val text = stream?.let { BufferedReader(InputStreamReader(it, Charsets.UTF_8)).use { r -> r.readText() } }
            Pair(code, text)
        } catch (_: Exception) {
            Pair(-1, null)
        } finally {
            conn?.disconnect()
        }
    }

    private fun formatUtcIso(epochMs: Long): String {
        val sdf = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
        sdf.timeZone = TimeZone.getTimeZone("UTC")
        return sdf.format(Date(epochMs))
    }

    companion object {
        private const val TAG = "HeartbeatWorker"
        private const val PERIODIC_WORK_NAME = "eldercare_location_heartbeat"
        private const val IMMEDIATE_WORK_NAME = "eldercare_location_heartbeat_now"
        internal const val MAX_PENDING_EVENT_RETRIES = 5
        internal const val MAX_PENDING_EVENT_AGE_MS = 24L * 60L * 60L * 1000L

        @JvmStatic
        internal fun isRetryableHttpCode(code: Int): Boolean {
            return code == -1 || code == 408 || code == 429 || code >= 500
        }

        @JvmStatic
        internal fun shouldDropPendingEvent(retryCount: Int, ageMs: Long): Boolean {
            return retryCount >= MAX_PENDING_EVENT_RETRIES || ageMs > MAX_PENDING_EVENT_AGE_MS
        }

        @JvmStatic
        internal fun parseRetryableRecipientsFromBatch(
            responseJson: String,
            fallbackAll: List<String>
        ): List<String> {
            return try {
                val obj = JSONObject(responseJson)
                val results = obj.optJSONArray("results") ?: return emptyList()
                val retry = mutableListOf<String>()
                for (i in 0 until results.length()) {
                    val r = results.optJSONObject(i) ?: continue
                    val status = r.optString("status")
                    val rid = r.optString("receiverId")
                    if (status == "failed" && rid.isNotBlank()) {
                        retry.add(rid)
                    }
                }
                retry
            } catch (_: Exception) {
                fallbackAll
            }
        }

        fun schedulePeriodic(context: Context) {
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()
            val request = PeriodicWorkRequestBuilder<HeartbeatWorker>(30, TimeUnit.MINUTES)
                .setConstraints(constraints)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context.applicationContext).enqueueUniquePeriodicWork(
                PERIODIC_WORK_NAME,
                ExistingPeriodicWorkPolicy.KEEP,
                request
            )
        }

        fun triggerOnce(context: Context) {
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()
            val request = OneTimeWorkRequestBuilder<HeartbeatWorker>()
                .setConstraints(constraints)
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
                .build()
            WorkManager.getInstance(context.applicationContext).enqueueUniqueWork(
                IMMEDIATE_WORK_NAME,
                ExistingWorkPolicy.REPLACE,
                request
            )
        }

        fun cancel(context: Context) {
            val wm = WorkManager.getInstance(context.applicationContext)
            wm.cancelUniqueWork(PERIODIC_WORK_NAME)
            wm.cancelUniqueWork(IMMEDIATE_WORK_NAME)
        }
    }
}
