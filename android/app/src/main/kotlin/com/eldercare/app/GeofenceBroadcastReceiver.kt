package com.eldercare.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.location.Location
import android.util.Log
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofenceStatusCodes
import com.google.android.gms.location.GeofencingEvent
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
import java.util.concurrent.Executors

/**
 * Receives native Google Play Services geofence transitions (ENTER, EXIT, DWELL)
 * independently of the Flutter UI isolate or app process state.
 *
 * Syncs actual transition locations to existing Supabase tables (`user_locations`)
 * and triggers caregiver alerts via the existing `send-fcm` Edge Function.
 * When offline or auth is expired, events are queued safely in [GeofencePrefs]
 * for retry upon app resume / reconnect.
 */
class GeofenceBroadcastReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val appContext = context.applicationContext
        val event = GeofencingEvent.fromIntent(intent)
        if (event == null) {
            Log.w(TAG, "Received null GeofencingEvent; ignoring.")
            return
        }

        if (event.hasError()) {
            val message = GeofenceStatusCodes.getStatusCodeString(event.errorCode)
            Log.e(TAG, "GeofencingEvent error (${event.errorCode}): $message")
            return
        }

        val transition = event.geofenceTransition
        val transitionName = when (transition) {
            Geofence.GEOFENCE_TRANSITION_ENTER -> "ENTER"
            Geofence.GEOFENCE_TRANSITION_EXIT -> "EXIT"
            Geofence.GEOFENCE_TRANSITION_DWELL -> "DWELL"
            else -> {
                Log.w(TAG, "Ignoring unhandled geofence transition type: $transition")
                return
            }
        }

        val triggeringGeofences = event.triggeringGeofences
        if (triggeringGeofences.isNullOrEmpty() ||
            triggeringGeofences.none { GeofenceManager.isManagedRequestId(it.requestId) }
        ) {
            Log.w(TAG, "Ignoring transition for unmanaged geofence request IDs.")
            return
        }

        val config = GeofencePrefs.getGeofenceConfig(appContext)
        if (config == null) {
            Log.w(TAG, "No active geofence config persisted; ignoring stale transition $transitionName.")
            return
        }

        val activeUserId = GeofencePrefs.getAuthUserId(appContext)
        if (!activeUserId.isNullOrEmpty() && activeUserId != config.receiverId) {
            Log.w(TAG, "Transition user mismatch; ignoring and clearing stale geofence.")
            GeofenceManager.remove(appContext)
            return
        }

        val triggeringLocation: Location? = event.triggeringLocation
        val nowMs = System.currentTimeMillis()
        val eventTimeMs = triggeringLocation?.time?.takeIf { it > 0L } ?: nowMs

        // Ignore severely delayed events (> 30 min old) or events predating the current geofence config.
        if (nowMs - eventTimeMs > MAX_DELAYED_EVENT_AGE_MS) {
            Log.w(TAG, "Ignoring stale geofence $transitionName event (age=${nowMs - eventTimeMs}ms).")
            return
        }
        if (config.updatedAtMs > 0L && eventTimeMs + CLOCK_SKEW_MS < config.updatedAtMs) {
            Log.w(TAG, "Ignoring geofence $transitionName event predating current config.")
            return
        }

        // Accuracy filter (GEO-04): reject coarse/cell-tower fixes (e.g., 500 m) that cause false transitions.
        if (triggeringLocation != null && triggeringLocation.hasAccuracy()) {
            val maxAcc = minOf(
                MAX_ACCEPTABLE_ACCURACY_METERS,
                maxOf(50f, config.radiusMeters * 0.5f)
            )
            if (triggeringLocation.accuracy > maxAcc) {
                Log.w(
                    TAG,
                    "Ignoring low-accuracy geofence $transitionName (acc=${triggeringLocation.accuracy}m > max=${maxAcc}m)."
                )
                return
            }
        }

        // Deduplicate repeated transitions without leaving isOutside stuck true
        // after a rapid return (which would silently suppress the next real EXIT).
        val lastTransition = GeofencePrefs.getLastTransition(appContext)
        val lastTransitionAt = GeofencePrefs.getLastTransitionAt(appContext)
        val wasOutside = GeofencePrefs.isCurrentlyOutside(appContext)

        val decision = evaluateTransition(
            transitionName = transitionName,
            lastTransition = lastTransition,
            lastTransitionAt = lastTransitionAt,
            wasOutside = wasOutside,
            nowMs = nowMs
        )
        if (decision.shouldIgnore) {
            Log.d(TAG, "Ignoring $transitionName (${decision.reason})")
            return
        }

        val shouldAlertCaregiver = decision.shouldAlertCaregiver
        val isNowOutside = decision.isNowOutside
        val alertTitle = when (transitionName) {
            "EXIT" -> "Safe Zone Alert!"
            "ENTER" -> "Safe Zone Update"
            else -> ""
        }
        val alertBody = when (transitionName) {
            "EXIT" -> "The receiver has left the safe zone."
            "ENTER" -> "The receiver has returned to the safe zone."
            else -> ""
        }

        GeofencePrefs.recordTransition(
            context = appContext,
            transition = transitionName,
            timestampMs = nowMs,
            isOutside = isNowOutside,
            alertSent = shouldAlertCaregiver
        )

        val isoTimestamp = formatUtcIso(eventTimeMs)
        val eventPayload = JSONObject().apply {
            put("event_id", java.util.UUID.randomUUID().toString())
            put("geofence_id", config.geofenceId)
            put("receiver_id", config.receiverId)
            put("transition", transitionName)
            put("is_outside", isNowOutside)
            put("should_alert", shouldAlertCaregiver)
            put("timestamp", isoTimestamp)
            if (triggeringLocation != null) {
                put("latitude", triggeringLocation.latitude)
                put("longitude", triggeringLocation.longitude)
                if (triggeringLocation.hasAccuracy()) {
                    put("accuracy", triggeringLocation.accuracy.toDouble())
                }
            }
        }

        // Notify active Flutter UI immediately if attached (non-blocking).
        MainActivity.dispatchGeofenceTransitionToFlutter(
            mapOf(
                "geofenceId" to config.geofenceId,
                "receiverId" to config.receiverId,
                "transition" to transitionName,
                "isOutside" to isNowOutside,
                "timestamp" to isoTimestamp,
                "latitude" to triggeringLocation?.latitude,
                "longitude" to triggeringLocation?.longitude
            )
        )

        Log.i(
            TAG,
            "Native geofence transition=$transitionName outside=$isNowOutside alert=$shouldAlertCaregiver hasLoc=${triggeringLocation != null}"
        )

        val pendingResult = goAsync()
        executor.execute {
            try {
                syncTransitionToBackend(
                    context = appContext,
                    config = config,
                    eventPayload = eventPayload,
                    transitionName = transitionName,
                    isNowOutside = isNowOutside,
                    shouldAlertCaregiver = shouldAlertCaregiver,
                    alertTitle = alertTitle,
                    alertBody = alertBody,
                    triggeringLocation = triggeringLocation,
                    isoTimestamp = isoTimestamp
                )
            } catch (e: Exception) {
                Log.e(TAG, "Unexpected error syncing geofence event", e)
                GeofencePrefs.enqueuePendingEvent(appContext, eventPayload)
                HeartbeatWorker.triggerOnce(appContext)
            } finally {
                try {
                    pendingResult.finish()
                } catch (_: Exception) {}
            }
        }
    }

    private fun syncTransitionToBackend(
        context: Context,
        config: GeofenceConfig,
        eventPayload: JSONObject,
        transitionName: String,
        isNowOutside: Boolean,
        shouldAlertCaregiver: Boolean,
        alertTitle: String,
        alertBody: String,
        triggeringLocation: Location?,
        isoTimestamp: String
    ) {
        var auth = GeofencePrefs.getAuthContext(context)
        if (auth == null || auth.userId != config.receiverId) {
            Log.w(TAG, "No valid auth context available for headless sync; queuing event.")
            GeofencePrefs.enqueuePendingEvent(context, eventPayload)
            return
        }

        // Proactively refresh expired/unknown-expiry access token via shared lock.
        val validAuth = NativeAuthTokenManager.getValidAuth(context, forceRefresh = false)
        if (validAuth != null && validAuth.userId == config.receiverId) {
            auth = validAuth
        }

        var locationSynced = true
        if (triggeringLocation != null &&
            triggeringLocation.latitude.isFinite() &&
            triggeringLocation.longitude.isFinite() &&
            !(triggeringLocation.latitude == 0.0 && triggeringLocation.longitude == 0.0)
        ) {
            val locBody = JSONObject().apply {
                put("user_id", config.receiverId)
                put("latitude", triggeringLocation.latitude)
                put("longitude", triggeringLocation.longitude)
                put("last_activity_at", isoTimestamp)
                put("updated_at", isoTimestamp)
            }
            var code = executeJsonRequest(
                urlStr = "${auth.supabaseUrl}/rest/v1/user_locations?on_conflict=user_id",
                method = "POST",
                body = locBody.toString(),
                headers = mapOf(
                    "apikey" to auth.supabaseAnonKey,
                    "Authorization" to "Bearer ${auth.accessToken}",
                    "Prefer" to "resolution=merge-duplicates"
                )
            )
            if (code == 401) {
                val refreshed = refreshAccessToken(context, auth)
                if (refreshed != null) {
                    auth = refreshed
                    code = executeJsonRequest(
                        urlStr = "${auth.supabaseUrl}/rest/v1/user_locations?on_conflict=user_id",
                        method = "POST",
                        body = locBody.toString(),
                        headers = mapOf(
                            "apikey" to auth.supabaseAnonKey,
                            "Authorization" to "Bearer ${auth.accessToken}",
                            "Prefer" to "resolution=merge-duplicates"
                        )
                    )
                }
            }
            locationSynced = code in 200..299
            Log.d(TAG, "Headless user_locations upsert HTTP $code")
        }

        var alertSynced = true
        var pendingRecipients: List<String> = emptyList()
        if (shouldAlertCaregiver) {
            val caregiverIds = fetchCaregiverIds(auth).ifEmpty {
                listOfNotNull(auth.caregiverId ?: config.caregiverId).filter { it.isNotBlank() }
            }
            if (caregiverIds.isEmpty()) {
                Log.w(TAG, "No linked caregiverIds found; queuing alert event.")
                alertSynced = false
            } else {
                // Single batched send-fcm call stays well within Android's 10s goAsync() limit.
                val fcmBody = JSONObject().apply {
                    put("receiverIds", JSONArray(caregiverIds))
                    put(
                        "data",
                        JSONObject().apply {
                            put("type", "location_alert")
                            put("channel_id", "update_channel")
                            put("title", alertTitle)
                            put("body", alertBody)
                            put("transition", transitionName)
                            put("is_outside", isNowOutside.toString())
                            put("geofence_id", config.geofenceId)
                        }
                    )
                    put(
                        "notification",
                        JSONObject().apply {
                            put("title", alertTitle)
                            put("body", alertBody)
                        }
                    )
                }
                val (code, respText) = executeJsonRequestWithBody(
                    urlStr = "${auth.supabaseUrl}/functions/v1/send-fcm",
                    method = "POST",
                    body = fcmBody.toString(),
                    headers = mapOf(
                        "apikey" to auth.supabaseAnonKey,
                        "Authorization" to "Bearer ${auth.accessToken}"
                    )
                )
                if (code in 200..299 && !respText.isNullOrBlank()) {
                    pendingRecipients = HeartbeatWorker.parseRetryableRecipientsFromBatch(respText, caregiverIds)
                    alertSynced = pendingRecipients.isEmpty()
                } else {
                    pendingRecipients = caregiverIds
                    alertSynced = false
                }
                Log.d(TAG, "Headless batch send-fcm (${caregiverIds.size} recipients) HTTP $code")
            }
        }

        if (!locationSynced || !alertSynced) {
            Log.w(TAG, "Headless sync incomplete (loc=$locationSynced, alert=$alertSynced); queuing for HeartbeatWorker.")
            eventPayload.put("location_synced", locationSynced)
            if (pendingRecipients.isNotEmpty()) {
                eventPayload.put("pending_recipient_ids", JSONArray(pendingRecipients))
            }
            GeofencePrefs.enqueuePendingEvent(context, eventPayload)
            HeartbeatWorker.triggerOnce(context)
        }
    }

    private fun refreshAccessToken(
        context: Context,
        @Suppress("UNUSED_PARAMETER") auth: SupabaseAuthContext
    ): SupabaseAuthContext? = NativeAuthTokenManager.getValidAuth(context, forceRefresh = true)

    private fun fetchCaregiverIds(auth: SupabaseAuthContext): List<String> {
        return try {
            val encodedUid = NativeAuthTokenManager.encodeQueryValue(auth.userId)
            val response = executeJsonRequestWithBody(
                urlStr = "${auth.supabaseUrl}/rest/v1/care_links?receiver_id=eq.$encodedUid&select=caregiver_id",
                method = "GET",
                body = null,
                headers = mapOf(
                    "apikey" to auth.supabaseAnonKey,
                    "Authorization" to "Bearer ${auth.accessToken}"
                )
            )
            if (response.first in 200..299 && response.second != null) {
                val arr = JSONArray(response.second!!)
                val ids = mutableListOf<String>()
                for (i in 0 until arr.length()) {
                    val cid = arr.optJSONObject(i)?.optString("caregiver_id")
                    if (!cid.isNullOrBlank() && !ids.contains(cid)) {
                        ids.add(cid)
                    }
                }
                return ids
            }
            emptyList()
        } catch (e: Exception) {
            Log.w(TAG, "Failed fetching caregiver_ids during headless sync", e)
            emptyList()
        }
    }

    private fun executeJsonRequest(
        urlStr: String,
        method: String,
        body: String?,
        headers: Map<String, String>
    ): Int = executeJsonRequestWithBody(urlStr, method, body, headers).first

    private fun executeJsonRequestWithBody(
        urlStr: String,
        method: String,
        body: String?,
        headers: Map<String, String>
    ): Pair<Int, String?> {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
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
        } catch (e: Exception) {
            Log.w(TAG, "HTTP $method failed: ${e.message}")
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
        private const val TAG = "GeofenceReceiver"
        // Keep well within Android's ~10s goAsync() broadcast limit.
        private const val CONNECT_TIMEOUT_MS = 2_000
        private const val READ_TIMEOUT_MS = 2_000
        private const val MAX_DELAYED_EVENT_AGE_MS = 30 * 60 * 1000L
        private const val CLOCK_SKEW_MS = 60 * 1000L
        private const val DUPLICATE_WINDOW_MS = 5 * 60 * 1000L
        internal const val BOUNCE_COOLDOWN_MS = 2 * 60 * 1000L
        private const val MAX_ACCEPTABLE_ACCURACY_METERS = 100f

        private val executor = Executors.newSingleThreadExecutor()

        internal data class TransitionDecision(
            val shouldIgnore: Boolean,
            val isNowOutside: Boolean,
            val shouldAlertCaregiver: Boolean,
            val reason: String = ""
        )

        /**
         * Pure transition evaluator (unit-testable):
         * - Suppresses duplicate alert storms during rapid edge bounces,
         * - NEVER leaves `isOutside = true` after a genuine ENTER so a subsequent
         *   real EXIT is never silently dropped!
         */
        @JvmStatic
        internal fun evaluateTransition(
            transitionName: String,
            lastTransition: String?,
            lastTransitionAt: Long,
            wasOutside: Boolean,
            nowMs: Long
        ): TransitionDecision {
            val isDuplicate = lastTransition == transitionName &&
                (nowMs - lastTransitionAt) in 0 until DUPLICATE_WINDOW_MS
            if (isDuplicate) {
                return TransitionDecision(
                    shouldIgnore = true,
                    isNowOutside = wasOutside,
                    shouldAlertCaregiver = false,
                    reason = "duplicate_within_window"
                )
            }

            val isRapidBounce = lastTransition != null &&
                lastTransition != transitionName &&
                (nowMs - lastTransitionAt) in 0 until BOUNCE_COOLDOWN_MS

            return when (transitionName) {
                "EXIT" -> TransitionDecision(
                    shouldIgnore = false,
                    isNowOutside = true,
                    shouldAlertCaregiver = !wasOutside && !isRapidBounce,
                    reason = if (isRapidBounce) "rapid_bounce_muted" else "exit"
                )
                "ENTER" -> TransitionDecision(
                    shouldIgnore = false,
                    isNowOutside = false,
                    shouldAlertCaregiver = wasOutside && !isRapidBounce,
                    reason = if (isRapidBounce) "rapid_bounce_state_synced" else "enter"
                )
                else -> TransitionDecision(
                    shouldIgnore = false,
                    isNowOutside = false,
                    shouldAlertCaregiver = false,
                    reason = "dwell"
                )
            }
        }
    }
}
