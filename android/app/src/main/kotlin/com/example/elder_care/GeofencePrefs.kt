package com.example.elder_care

import android.content.Context
import android.content.SharedPreferences
import org.json.JSONArray
import org.json.JSONObject

data class GeofenceConfig(
    val geofenceId: String,
    val receiverId: String,
    val latitude: Double,
    val longitude: Double,
    val radiusMeters: Float,
    val updatedAtMs: Long,
    val caregiverId: String?
)

data class SupabaseAuthContext(
    val supabaseUrl: String,
    val supabaseAnonKey: String,
    val userId: String,
    val accessToken: String,
    val refreshToken: String?,
    val tokenExpiresAtMs: Long,
    val caregiverId: String?
)

/**
 * Persistent local storage for native Android geofencing configuration,
 * deduplication state, offline pending transition events, and the active
 * receiver's Supabase auth context (cleared completely on logout/account switch).
 */
object GeofencePrefs {
    private const val PREFS_NAME = "elder_care_geofence"
    private const val MAX_PENDING_EVENTS = 20

    // Geofence config keys
    private const val KEY_ACTIVE = "gf_active"
    private const val KEY_GEOFENCE_ID = "gf_id"
    private const val KEY_RECEIVER_ID = "gf_receiver_id"
    private const val KEY_LAT = "gf_lat"
    private const val KEY_LNG = "gf_lng"
    private const val KEY_RADIUS = "gf_radius"
    private const val KEY_UPDATED_AT = "gf_updated_at"
    private const val KEY_CAREGIVER_ID = "gf_caregiver_id"

    // Deduplication / status keys
    private const val KEY_LAST_TRANSITION = "gf_last_transition"
    private const val KEY_LAST_TRANSITION_AT = "gf_last_transition_at"
    private const val KEY_LAST_ALERT_SENT_AT = "gf_last_alert_sent_at"
    private const val KEY_IS_OUTSIDE = "gf_is_outside"

    // Pending offline events queue
    private const val KEY_PENDING_EVENTS = "gf_pending_events"

    // Auth context for headless background sync
    private const val KEY_SUPABASE_URL = "sb_url"
    private const val KEY_SUPABASE_ANON_KEY = "sb_anon_key"
    private const val KEY_AUTH_USER_ID = "sb_user_id"
    private const val KEY_ACCESS_TOKEN = "sb_access_token"
    private const val KEY_REFRESH_TOKEN = "sb_refresh_token"
    private const val KEY_TOKEN_EXPIRES_AT = "sb_token_expires_at"

    private fun prefs(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun saveAuthContext(
        context: Context,
        supabaseUrl: String,
        supabaseAnonKey: String,
        userId: String,
        accessToken: String,
        refreshToken: String?,
        tokenExpiresAtMs: Long,
        caregiverId: String?
    ) {
        val p = prefs(context)
        val previousUserId = p.getString(KEY_AUTH_USER_ID, null)
        val editor = p.edit()

        // If switching accounts, wipe prior user's geofence config & pending events first.
        if (!previousUserId.isNullOrEmpty() && previousUserId != userId) {
            editor
                .remove(KEY_ACTIVE)
                .remove(KEY_GEOFENCE_ID)
                .remove(KEY_RECEIVER_ID)
                .remove(KEY_LAT)
                .remove(KEY_LNG)
                .remove(KEY_RADIUS)
                .remove(KEY_UPDATED_AT)
                .remove(KEY_CAREGIVER_ID)
                .remove(KEY_LAST_TRANSITION)
                .remove(KEY_LAST_TRANSITION_AT)
                .remove(KEY_LAST_ALERT_SENT_AT)
                .remove(KEY_IS_OUTSIDE)
                .remove(KEY_PENDING_EVENTS)
        }

        editor
            .putString(KEY_SUPABASE_URL, supabaseUrl.trimEnd('/'))
            .putString(KEY_SUPABASE_ANON_KEY, supabaseAnonKey)
            .putString(KEY_AUTH_USER_ID, userId)
            .putString(KEY_ACCESS_TOKEN, accessToken)
            .putString(KEY_REFRESH_TOKEN, refreshToken)
            .putLong(KEY_TOKEN_EXPIRES_AT, tokenExpiresAtMs)

        if (!caregiverId.isNullOrBlank()) {
            editor.putString(KEY_CAREGIVER_ID, caregiverId)
        }

        editor.apply()
    }

    fun updateTokens(
        context: Context,
        accessToken: String,
        refreshToken: String?,
        tokenExpiresAtMs: Long
    ) {
        val editor = prefs(context).edit()
            .putString(KEY_ACCESS_TOKEN, accessToken)
            .putLong(KEY_TOKEN_EXPIRES_AT, tokenExpiresAtMs)
        if (!refreshToken.isNullOrBlank()) {
            editor.putString(KEY_REFRESH_TOKEN, refreshToken)
        }
        editor.apply()
    }

    fun getAuthContext(context: Context): SupabaseAuthContext? {
        val p = prefs(context)
        val url = p.getString(KEY_SUPABASE_URL, null)?.takeIf { it.isNotBlank() } ?: return null
        val anonKey = p.getString(KEY_SUPABASE_ANON_KEY, null)?.takeIf { it.isNotBlank() } ?: return null
        val userId = p.getString(KEY_AUTH_USER_ID, null)?.takeIf { it.isNotBlank() } ?: return null
        val accessToken = p.getString(KEY_ACCESS_TOKEN, null)?.takeIf { it.isNotBlank() } ?: return null

        return SupabaseAuthContext(
            supabaseUrl = url,
            supabaseAnonKey = anonKey,
            userId = userId,
            accessToken = accessToken,
            refreshToken = p.getString(KEY_REFRESH_TOKEN, null),
            tokenExpiresAtMs = p.getLong(KEY_TOKEN_EXPIRES_AT, 0L),
            caregiverId = p.getString(KEY_CAREGIVER_ID, null)?.takeIf { it.isNotBlank() }
        )
    }

    fun saveGeofenceConfig(context: Context, config: GeofenceConfig) {
        val p = prefs(context)
        val prevLat = java.lang.Double.longBitsToDouble(p.getLong(KEY_LAT, java.lang.Double.doubleToRawLongBits(Double.NaN)))
        val prevLng = java.lang.Double.longBitsToDouble(p.getLong(KEY_LNG, java.lang.Double.doubleToRawLongBits(Double.NaN)))
        val prevRadius = p.getFloat(KEY_RADIUS, -1f)
        val prevId = p.getString(KEY_GEOFENCE_ID, null)

        val changed = prevId != config.geofenceId ||
            prevLat != config.latitude ||
            prevLng != config.longitude ||
            prevRadius != config.radiusMeters

        val editor = p.edit()
            .putBoolean(KEY_ACTIVE, true)
            .putString(KEY_GEOFENCE_ID, config.geofenceId)
            .putString(KEY_RECEIVER_ID, config.receiverId)
            .putLong(KEY_LAT, java.lang.Double.doubleToRawLongBits(config.latitude))
            .putLong(KEY_LNG, java.lang.Double.doubleToRawLongBits(config.longitude))
            .putFloat(KEY_RADIUS, config.radiusMeters)
            .putLong(KEY_UPDATED_AT, config.updatedAtMs)

        if (!config.caregiverId.isNullOrBlank()) {
            editor.putString(KEY_CAREGIVER_ID, config.caregiverId)
        }

        // Reset deduplication state only when the geofence boundary actually changes.
        if (changed) {
            editor
                .remove(KEY_LAST_TRANSITION)
                .remove(KEY_LAST_TRANSITION_AT)
                .remove(KEY_LAST_ALERT_SENT_AT)
                .putBoolean(KEY_IS_OUTSIDE, false)
        }

        editor.apply()
    }

    fun getGeofenceConfig(context: Context): GeofenceConfig? {
        val p = prefs(context)
        if (!p.getBoolean(KEY_ACTIVE, false)) return null

        val geofenceId = p.getString(KEY_GEOFENCE_ID, null)?.takeIf { it.isNotBlank() } ?: return null
        val receiverId = p.getString(KEY_RECEIVER_ID, null)?.takeIf { it.isNotBlank() } ?: return null
        val lat = java.lang.Double.longBitsToDouble(p.getLong(KEY_LAT, java.lang.Double.doubleToRawLongBits(Double.NaN)))
        val lng = java.lang.Double.longBitsToDouble(p.getLong(KEY_LNG, java.lang.Double.doubleToRawLongBits(Double.NaN)))
        val radius = p.getFloat(KEY_RADIUS, -1f)

        if (!lat.isFinite() || !lng.isFinite() || radius <= 0f) return null
        if (lat < -90.0 || lat > 90.0 || lng < -180.0 || lng > 180.0) return null
        if (lat == 0.0 && lng == 0.0) return null

        return GeofenceConfig(
            geofenceId = geofenceId,
            receiverId = receiverId,
            latitude = lat,
            longitude = lng,
            radiusMeters = radius,
            updatedAtMs = p.getLong(KEY_UPDATED_AT, 0L),
            caregiverId = p.getString(KEY_CAREGIVER_ID, null)?.takeIf { it.isNotBlank() }
        )
    }

    fun clearGeofenceConfig(context: Context) {
        prefs(context).edit()
            .remove(KEY_ACTIVE)
            .remove(KEY_GEOFENCE_ID)
            .remove(KEY_RECEIVER_ID)
            .remove(KEY_LAT)
            .remove(KEY_LNG)
            .remove(KEY_RADIUS)
            .remove(KEY_UPDATED_AT)
            .remove(KEY_LAST_TRANSITION)
            .remove(KEY_LAST_TRANSITION_AT)
            .remove(KEY_LAST_ALERT_SENT_AT)
            .remove(KEY_IS_OUTSIDE)
            .apply()
    }

    fun clearAllOnLogout(context: Context) {
        prefs(context).edit().clear().apply()
    }

    fun getLastTransition(context: Context): String? =
        prefs(context).getString(KEY_LAST_TRANSITION, null)

    fun getLastTransitionAt(context: Context): Long =
        prefs(context).getLong(KEY_LAST_TRANSITION_AT, 0L)

    fun getLastAlertSentAt(context: Context): Long =
        prefs(context).getLong(KEY_LAST_ALERT_SENT_AT, 0L)

    fun isCurrentlyOutside(context: Context): Boolean =
        prefs(context).getBoolean(KEY_IS_OUTSIDE, false)

    fun recordTransition(
        context: Context,
        transition: String,
        timestampMs: Long,
        isOutside: Boolean,
        alertSent: Boolean
    ) {
        val editor = prefs(context).edit()
            .putString(KEY_LAST_TRANSITION, transition)
            .putLong(KEY_LAST_TRANSITION_AT, timestampMs)
            .putBoolean(KEY_IS_OUTSIDE, isOutside)
        if (alertSent) {
            editor.putLong(KEY_LAST_ALERT_SENT_AT, timestampMs)
        }
        editor.apply()
    }

    fun enqueuePendingEvent(context: Context, eventJson: JSONObject) {
        val p = prefs(context)
        val existing = try {
            JSONArray(p.getString(KEY_PENDING_EVENTS, "[]"))
        } catch (_: Exception) {
            JSONArray()
        }

        existing.put(eventJson)

        // Keep queue bounded to the newest MAX_PENDING_EVENTS entries.
        val trimmed = JSONArray()
        val start = (existing.length() - MAX_PENDING_EVENTS).coerceAtLeast(0)
        for (i in start until existing.length()) {
            trimmed.put(existing.get(i))
        }

        p.edit().putString(KEY_PENDING_EVENTS, trimmed.toString()).apply()
    }

    fun getPendingEventsCount(context: Context): Int {
        return try {
            JSONArray(prefs(context).getString(KEY_PENDING_EVENTS, "[]")).length()
        } catch (_: Exception) {
            0
        }
    }

    fun consumePendingEvents(context: Context): String {
        val p = prefs(context)
        val raw = p.getString(KEY_PENDING_EVENTS, "[]") ?: "[]"
        p.edit().remove(KEY_PENDING_EVENTS).apply()
        return raw
    }

    fun getAuthUserId(context: Context): String? =
        prefs(context).getString(KEY_AUTH_USER_ID, null)?.takeIf { it.isNotBlank() }
}
