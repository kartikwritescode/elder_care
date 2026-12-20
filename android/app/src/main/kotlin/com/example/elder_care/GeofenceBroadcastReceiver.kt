package com.example.elder_care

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

        // Deduplicate repeated transitions.
        val lastTransition = GeofencePrefs.getLastTransition(appContext)
        val lastTransitionAt = GeofencePrefs.getLastTransitionAt(appContext)
        val wasOutside = GeofencePrefs.isCurrentlyOutside(appContext)

        val isDuplicateSameTransition =
            lastTransition == transitionName && (nowMs - lastTransitionAt) < DUPLICATE_WINDOW_MS

        if (isDuplicateSameTransition) {
            Log.d(TAG, "Ignoring duplicate $transitionName within debounce window.")
            return
        }

        val shouldAlertCaregiver: Boolean
        val isNowOutside: Boolean
        val alertTitle: String
        val alertBody: String

        when (transitionName) {
            "EXIT" -> {
                if (wasOutside && (nowMs - GeofencePrefs.getLastAlertSentAt(appContext)) < EXIT_ALERT_COOLDOWN_MS) {
                    Log.d(TAG, "Receiver already marked outside within cooldown; skipping duplicate EXIT alert.")
                    shouldAlertCaregiver = false
                } else {
                    shouldAlertCaregiver = true
                }
                isNowOutside = true
                alertTitle = "Safe Zone Alert!"
                alertBody = "The receiver has left the safe zone."
            }
            "ENTER" -> {
                // Only notify caregiver of return if the receiver had previously exited.
                shouldAlertCaregiver = wasOutside
                isNowOutside = false
                alertTitle = "Safe Zone Update"
                alertBody = "The receiver has returned to the safe zone."
            }
            else -> { // DWELL
                shouldAlertCaregiver = false
                isNowOutside = false
                alertTitle = ""
                alertBody = ""
            }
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
            put("geofence_id", config.geofenceId)
            put("receiver_id", config.receiverId)
            put("transition", transitionName)
            put("is_outside", isNowOutside)
            put("should_alert", shouldAlertCaregiver)
            put("timestamp", isoTimestamp)
            if (triggeringLocation != null) {
                put("latitude", triggeringLocation.latitude)
                put("longitude", triggeringLocation.longitude)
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
            "Native geofence transition=$transitionName receiver=${config.receiverId} " +
                "outside=$isNowOutside alert=$shouldAlertCaregiver loc=${triggeringLocation?.latitude},${triggeringLocation?.longitude}"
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
            } finally {
                pendingResult.finish()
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

        // Proactively refresh expired access token before network requests.
        if (auth.tokenExpiresAtMs in 1..System.currentTimeMillis() + 60_000L) {
            val refreshed = refreshAccessToken(context, auth)
            if (refreshed != null) {
                auth = refreshed
            }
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
        if (shouldAlertCaregiver) {
            val caregiverId = auth.caregiverId ?: config.caregiverId ?: fetchCaregiverId(auth)
            if (caregiverId.isNullOrBlank()) {
                Log.w(TAG, "No linked caregiverId found; queuing alert event.")
                alertSynced = false
            } else {
                val fcmBody = JSONObject().apply {
                    put("receiverId", caregiverId)
                    put(
                        "data",
                        JSONObject().apply {
                            put("type", "location_alert")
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
                val code = executeJsonRequest(
                    urlStr = "${auth.supabaseUrl}/functions/v1/send-fcm",
                    method = "POST",
                    body = fcmBody.toString(),
                    headers = mapOf(
                        "apikey" to auth.supabaseAnonKey,
                        "Authorization" to "Bearer ${auth.accessToken}"
                    )
                )
                alertSynced = code in 200..299
                Log.d(TAG, "Headless send-fcm HTTP $code")
            }
        }

        if (!locationSynced || !alertSynced) {
            Log.w(TAG, "Headless sync incomplete (loc=$locationSynced, alert=$alertSynced); queuing event.")
            GeofencePrefs.enqueuePendingEvent(context, eventPayload)
        }
    }

    private fun refreshAccessToken(
        context: Context,
        auth: SupabaseAuthContext
    ): SupabaseAuthContext? {
        val refreshToken = auth.refreshToken?.takeIf { it.isNotBlank() } ?: return null
        return try {
            val body = JSONObject().put("refresh_token", refreshToken).toString()
            val response = executeJsonRequestWithBody(
                urlStr = "${auth.supabaseUrl}/auth/v1/token?grant_type=refresh_token",
                method = "POST",
                body = body,
                headers = mapOf("apikey" to auth.supabaseAnonKey)
            )
            if (response.first in 200..299 && response.second != null) {
                val json = JSONObject(response.second!!)
                val newAccess = json.optString("access_token")
                val newRefresh = json.optString("refresh_token").takeIf { it.isNotBlank() }
                val expiresInSec = json.optLong("expires_in", 3600L)
                if (newAccess.isNotBlank()) {
                    val newExpiresAt = System.currentTimeMillis() + expiresInSec * 1000L
                    GeofencePrefs.updateTokens(context, newAccess, newRefresh, newExpiresAt)
                    return auth.copy(
                        accessToken = newAccess,
                        refreshToken = newRefresh ?: auth.refreshToken,
                        tokenExpiresAtMs = newExpiresAt
                    )
                }
            }
            null
        } catch (e: Exception) {
            Log.w(TAG, "Token refresh failed during headless sync", e)
            null
        }
    }

    private fun fetchCaregiverId(auth: SupabaseAuthContext): String? {
        return try {
            val response = executeJsonRequestWithBody(
                urlStr = "${auth.supabaseUrl}/rest/v1/care_links?receiver_id=eq.${auth.userId}&select=caregiver_id&limit=1",
                method = "GET",
                body = null,
                headers = mapOf(
                    "apikey" to auth.supabaseAnonKey,
                    "Authorization" to "Bearer ${auth.accessToken}"
                )
            )
            if (response.first in 200..299 && response.second != null) {
                val arr = JSONArray(response.second!!)
                if (arr.length() > 0) {
                    return arr.getJSONObject(0).optString("caregiver_id").takeIf { it.isNotBlank() }
                }
            }
            null
        } catch (e: Exception) {
            Log.w(TAG, "Failed fetching caregiver_id during headless sync", e)
            null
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
        private const val CONNECT_TIMEOUT_MS = 3_500
        private const val READ_TIMEOUT_MS = 3_500
        private const val MAX_DELAYED_EVENT_AGE_MS = 30 * 60 * 1000L
        private const val CLOCK_SKEW_MS = 60 * 1000L
        private const val DUPLICATE_WINDOW_MS = 5 * 60 * 1000L
        private const val EXIT_ALERT_COOLDOWN_MS = 10 * 60 * 1000L

        private val executor = Executors.newSingleThreadExecutor()
    }
}
