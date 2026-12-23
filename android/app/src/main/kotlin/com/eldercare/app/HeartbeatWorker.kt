package com.eldercare.app

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.location.Location
import android.os.BatteryManager
import android.util.Log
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
 * Option B Hybrid Heartbeat Worker (optimal battery / cost / Play-policy choice).
 *
 * Complements event-driven native `GeofencingClient` with a lightweight,
 * OS-scheduled `WorkManager` heartbeat every 30 minutes (no persistent FGS
 * notification, no `FOREGROUND_SERVICE_LOCATION` Play review cost):
 *  1. Flushes any queued offline geofence events (ack-after-2xx only).
 *  2. Syncs battery level & charging state (`device_status`).
 *  3. Uploads last known / balanced location with its REAL `location.time`
 *     (never re-stamping an old fix as "now") + `last_activity_at` heartbeat.
 */
class HeartbeatWorker(
    appContext: Context,
    params: WorkerParameters
) : Worker(appContext, params) {

    override fun doWork(): Result {
        var auth = GeofencePrefs.getAuthContext(applicationContext)
        if (auth == null) {
            Log.d(TAG, "No active auth context; cancelling heartbeat work.")
            cancel(applicationContext)
            return Result.success()
        }

        // Proactively refresh expired access token before hitting Supabase.
        if (auth.tokenExpiresAtMs in 1..System.currentTimeMillis() + 60_000L) {
            val refreshed = refreshAccessToken(applicationContext, auth)
            if (refreshed != null) {
                auth = refreshed
            }
        }

        var hadTransientFailure = false

        // 1. Flush ack-based pending offline geofence events.
        try {
            flushPendingEvents(auth)
        } catch (e: Exception) {
            hadTransientFailure = true
            Log.w(TAG, "Pending geofence flush failed: ${e.message}")
        }

        // 2. Sync battery & charging status (`device_status`).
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
                if (code !in 200..299) hadTransientFailure = true
                Log.d(TAG, "Heartbeat device_status HTTP $code (bat=$level%, chg=$isCharging)")
            }
        } catch (e: Exception) {
            hadTransientFailure = true
            Log.w(TAG, "Heartbeat battery sync failed: ${e.message}")
        }

        // 3. Sync last known location using its REAL fix timestamp + fresh `last_activity_at`.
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
            if (code !in 200..299) hadTransientFailure = true
            Log.d(TAG, "Heartbeat user_locations HTTP $code (hasLoc=${loc != null})")
        } catch (e: Exception) {
            hadTransientFailure = true
            Log.w(TAG, "Heartbeat location sync failed: ${e.message}")
        }

        return if (hadTransientFailure) Result.retry() else Result.success()
    }

    private fun flushPendingEvents(auth: SupabaseAuthContext) {
        val raw = GeofencePrefs.peekPendingEvents(applicationContext)
        val arr = try {
            JSONArray(raw)
        } catch (_: Exception) {
            return
        }
        if (arr.length() == 0) return

        val ackedIds = mutableSetOf<String>()
        val caregiverIds = fetchCaregiverIds(auth)

        for (i in 0 until arr.length()) {
            val event = arr.optJSONObject(i) ?: continue
            val eventId = event.optString("event_id")
            val receiverId = event.optString("receiver_id")
            if (receiverId.isNotBlank() && receiverId != auth.userId) {
                if (eventId.isNotBlank()) ackedIds.add(eventId)
                continue
            }

            var locOk = true
            if (event.has("latitude") && event.has("longitude")) {
                val lat = event.optDouble("latitude", Double.NaN)
                val lng = event.optDouble("longitude", Double.NaN)
                val ts = event.optString("timestamp").takeIf { it.isNotBlank() }
                    ?: formatUtcIso(System.currentTimeMillis())
                if (isValidCoord(lat, lng)) {
                    val body = JSONObject().apply {
                        put("user_id", auth.userId)
                        put("latitude", lat)
                        put("longitude", lng)
                        put("last_activity_at", formatUtcIso(System.currentTimeMillis()))
                        put("updated_at", ts)
                    }
                    val code = postUpsert(
                        auth = auth,
                        url = "${auth.supabaseUrl}/rest/v1/user_locations?on_conflict=user_id",
                        body = body.toString()
                    )
                    locOk = code in 200..299
                }
            }

            var alertOk = true
            if (event.optBoolean("should_alert", false)) {
                val transition = event.optString("transition")
                val isOutside = event.optBoolean("is_outside", false)
                val geofenceId = event.optString("geofence_id")
                val title = if (transition == "EXIT") "Safe Zone Alert!" else "Safe Zone Update"
                val bodyText = if (transition == "EXIT") {
                    "The receiver has left the safe zone."
                } else {
                    "The receiver has returned to the safe zone."
                }
                if (caregiverIds.isEmpty()) {
                    alertOk = false
                } else {
                    for (cid in caregiverIds) {
                        val fcmBody = JSONObject().apply {
                            put("receiverId", cid)
                            put("data", JSONObject().apply {
                                put("type", "location_alert")
                                put("title", title)
                                put("body", bodyText)
                                put("transition", transition)
                                put("is_outside", isOutside.toString())
                                if (geofenceId.isNotBlank()) put("geofence_id", geofenceId)
                            })
                            put("notification", JSONObject().apply {
                                put("title", title)
                                put("body", bodyText)
                            })
                        }
                        val code = executeHttp(
                            urlStr = "${auth.supabaseUrl}/functions/v1/send-fcm",
                            method = "POST",
                            body = fcmBody.toString(),
                            headers = mapOf(
                                "apikey" to auth.supabaseAnonKey,
                                "Authorization" to "Bearer ${auth.accessToken}"
                            )
                        ).first
                        if (code !in 200..299) alertOk = false
                    }
                }
            }

            if (locOk && alertOk && eventId.isNotBlank()) {
                ackedIds.add(eventId)
            }
        }

        GeofencePrefs.ackPendingEvents(applicationContext, ackedIds)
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
        val resp = executeHttp(
            urlStr = "${auth.supabaseUrl}/rest/v1/care_links?receiver_id=eq.${auth.userId}&select=caregiver_id",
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

    private fun refreshAccessToken(
        context: Context,
        auth: SupabaseAuthContext
    ): SupabaseAuthContext? {
        val refreshToken = auth.refreshToken?.takeIf { it.isNotBlank() } ?: return null
        return try {
            val body = JSONObject().put("refresh_token", refreshToken).toString()
            val resp = executeHttp(
                urlStr = "${auth.supabaseUrl}/auth/v1/token?grant_type=refresh_token",
                method = "POST",
                body = body,
                headers = mapOf("apikey" to auth.supabaseAnonKey)
            )
            if (resp.first in 200..299 && resp.second != null) {
                val json = JSONObject(resp.second!!)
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
        } catch (_: Exception) {
            null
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
        } catch (e: Exception) {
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

        fun schedulePeriodic(context: Context) {
            val constraints = Constraints.Builder()
                .setRequiredNetworkType(NetworkType.CONNECTED)
                .build()
            val request = PeriodicWorkRequestBuilder<HeartbeatWorker>(30, TimeUnit.MINUTES)
                .setConstraints(constraints)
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
