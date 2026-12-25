package com.eldercare.app

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.util.Log
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import org.json.JSONArray
import org.json.JSONObject
import java.security.KeyStore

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
 * Encrypted persistent local storage for native Android geofencing configuration,
 * deduplication state, offline pending transition events, and the active
 * receiver's Supabase auth context (cleared completely on logout/account switch).
 *
 * Uses Android Keystore-backed [EncryptedSharedPreferences] with automatic
 * one-time migration from legacy plaintext preferences and safe recovery on
 * corrupted keystore/preference files (never silently downgrades secrets to plaintext).
 */
@Suppress("DEPRECATION")
object GeofencePrefs {
    private const val TAG = "GeofencePrefs"
    private const val LEGACY_PREFS_NAME = "elder_care_geofence"
    private const val ENCRYPTED_PREFS_NAME = "elder_care_geofence_encrypted"
    private const val KEY_MIGRATED = "_migrated_from_legacy"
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
    private const val KEY_AUTH_ROLE = "sb_auth_role"

    // Pending refreshed FCM token synced when network/auth is available
    private const val KEY_PENDING_FCM_TOKEN = "fcm_pending_token"

    // Stable per-installation UUID v4 (preserved across logout & account switch)
    private const val KEY_INSTALLATION_DEVICE_ID = "app_installation_device_id"

    private val pendingEventsLock = Any()

    @Volatile
    private var cachedEncryptedPrefs: SharedPreferences? = null

    private fun prefs(context: Context): SharedPreferences {
        cachedEncryptedPrefs?.let { return it }
        synchronized(this) {
            cachedEncryptedPrefs?.let { return it }
            val appContext = context.applicationContext
            val created = openOrRecoverEncryptedPrefs(appContext)
            if (created != null) {
                migrateLegacyPlaintextPrefsIfNeeded(appContext, created)
                cachedEncryptedPrefs = created
                return created
            }
            // Fail closed rather than persisting tokens in plaintext.
            Log.e(TAG, "EncryptedSharedPreferences unavailable; using volatile in-memory store.")
            val volatileStore = InMemorySharedPreferences()
            cachedEncryptedPrefs = volatileStore
            return volatileStore
        }
    }

    private fun createEncryptedPrefs(appContext: Context): SharedPreferences {
        val masterKey = MasterKey.Builder(appContext)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()

        return EncryptedSharedPreferences.create(
            appContext,
            ENCRYPTED_PREFS_NAME,
            masterKey,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
        )
    }

    private fun openOrRecoverEncryptedPrefs(appContext: Context): SharedPreferences? {
        return try {
            createEncryptedPrefs(appContext)
        } catch (e: Exception) {
            Log.w(TAG, "EncryptedSharedPreferences corrupted or keystore invalidated; resetting store.", e)
            try {
                deletePrefsFile(appContext, ENCRYPTED_PREFS_NAME)
                val keyStore = KeyStore.getInstance("AndroidKeyStore")
                keyStore.load(null)
                if (keyStore.containsAlias(MasterKey.DEFAULT_MASTER_KEY_ALIAS)) {
                    keyStore.deleteEntry(MasterKey.DEFAULT_MASTER_KEY_ALIAS)
                }
            } catch (cleanupErr: Exception) {
                Log.w(TAG, "Error cleaning corrupted keystore entry", cleanupErr)
            }
            try {
                createEncryptedPrefs(appContext)
            } catch (retryErr: Exception) {
                Log.e(TAG, "Failed recreating EncryptedSharedPreferences after reset.", retryErr)
                null
            }
        }
    }

    private fun migrateLegacyPlaintextPrefsIfNeeded(
        appContext: Context,
        encrypted: SharedPreferences
    ) {
        if (encrypted.getBoolean(KEY_MIGRATED, false)) return

        val legacy = appContext.getSharedPreferences(LEGACY_PREFS_NAME, Context.MODE_PRIVATE)
        val entries = legacy.all
        val editor = encrypted.edit()

        for ((key, value) in entries) {
            when (value) {
                is String -> editor.putString(key, value)
                is Long -> editor.putLong(key, value)
                is Int -> editor.putInt(key, value)
                is Float -> editor.putFloat(key, value)
                is Boolean -> editor.putBoolean(key, value)
                is Set<*> -> {
                    @Suppress("UNCHECKED_CAST")
                    editor.putStringSet(key, (value as Set<String>).toSet())
                }
            }
        }
        editor.putBoolean(KEY_MIGRATED, true)

        if (editor.commit()) {
            if (entries.isNotEmpty()) {
                Log.i(TAG, "Migrated ${entries.size} legacy geofence preference(s) to encrypted storage.")
            }
            legacy.edit().clear().commit()
            deletePrefsFile(appContext, LEGACY_PREFS_NAME)
        } else {
            Log.w(TAG, "Failed committing migration to EncryptedSharedPreferences; will retry next launch.")
        }
    }

    private fun deletePrefsFile(appContext: Context, name: String) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                appContext.deleteSharedPreferences(name)
            } else {
                appContext.getSharedPreferences(name, Context.MODE_PRIVATE).edit().clear().commit()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed deleting SharedPreferences file: $name", e)
        }
    }

    fun saveAuthContext(
        context: Context,
        supabaseUrl: String,
        supabaseAnonKey: String,
        userId: String,
        accessToken: String,
        refreshToken: String?,
        tokenExpiresAtMs: Long,
        caregiverId: String?,
        role: String? = null
    ) {
        if (!NativeAuthTokenManager.isValidHttpsUrl(supabaseUrl)) {
            Log.w(TAG, "Refusing non-HTTPS supabaseUrl in saveAuthContext")
            return
        }

        val p = prefs(context)
        val previousUserId = p.getString(KEY_AUTH_USER_ID, null)
        val switchingAccount = !previousUserId.isNullOrEmpty() && previousUserId != userId
        val editor = p.edit()

        // If switching accounts, wipe prior user's geofence config, pending events,
        // alarms, heartbeat worker, and FCM dedup state so zero data leaks cross-account.
        if (switchingAccount) {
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
                .remove(KEY_PENDING_FCM_TOKEN)
        }

        editor
            .putString(KEY_SUPABASE_URL, supabaseUrl.trim().trimEnd('/'))
            .putString(KEY_SUPABASE_ANON_KEY, supabaseAnonKey)
            .putString(KEY_AUTH_USER_ID, userId)
            .putString(KEY_ACCESS_TOKEN, accessToken)
            .putString(KEY_REFRESH_TOKEN, refreshToken)
            .putLong(KEY_TOKEN_EXPIRES_AT, tokenExpiresAtMs)

        if (!caregiverId.isNullOrBlank()) {
            editor.putString(KEY_CAREGIVER_ID, caregiverId)
        } else {
            editor.remove(KEY_CAREGIVER_ID)
        }

        if (!role.isNullOrBlank()) {
            editor.putString(KEY_AUTH_ROLE, role.trim().lowercase())
        }

        editor.commit()

        if (switchingAccount) {
            try { AlarmScheduler.clearAll(context) } catch (_: Exception) {}
            try { HeartbeatWorker.cancel(context) } catch (_: Exception) {}
            try { GeofenceManager.remove(context) } catch (_: Exception) {}
            try { MyFirebaseMessagingService.clearDedupState() } catch (_: Exception) {}
        }
    }

    fun updateTokens(
        context: Context,
        accessToken: String,
        refreshToken: String?,
        tokenExpiresAtMs: Long
    ) {
        updateTokensCommit(context, accessToken, refreshToken, tokenExpiresAtMs)
    }

    fun updateTokensCommit(
        context: Context,
        accessToken: String,
        refreshToken: String?,
        tokenExpiresAtMs: Long
    ): Boolean {
        val editor = prefs(context).edit()
            .putString(KEY_ACCESS_TOKEN, accessToken)
            .putLong(KEY_TOKEN_EXPIRES_AT, tokenExpiresAtMs)
        if (!refreshToken.isNullOrBlank()) {
            editor.putString(KEY_REFRESH_TOKEN, refreshToken)
        }
        return editor.commit()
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

    fun saveDeviceId(context: Context, deviceId: String) {
        val trimmed = deviceId.trim()
        if (trimmed.isEmpty()) return
        prefs(context).edit().putString(KEY_INSTALLATION_DEVICE_ID, trimmed).apply()
    }

    fun getDeviceId(context: Context): String? =
        prefs(context).getString(KEY_INSTALLATION_DEVICE_ID, null)?.takeIf { it.isNotBlank() }

    fun savePendingFcmToken(context: Context, token: String) {
        prefs(context).edit().putString(KEY_PENDING_FCM_TOKEN, token).apply()
    }

    fun getPendingFcmToken(context: Context): String? =
        prefs(context).getString(KEY_PENDING_FCM_TOKEN, null)?.takeIf { it.isNotBlank() }

    fun clearPendingFcmToken(context: Context, expectedToken: String) {
        val p = prefs(context)
        if (p.getString(KEY_PENDING_FCM_TOKEN, null) == expectedToken) {
            p.edit().remove(KEY_PENDING_FCM_TOKEN).apply()
        }
    }

    fun getAuthRole(context: Context): String? =
        prefs(context).getString(KEY_AUTH_ROLE, null)?.takeIf { it.isNotBlank() }

    fun saveGeofenceConfig(context: Context, config: GeofenceConfig) {
        val p = prefs(context)
        val prevId = p.getString(KEY_GEOFENCE_ID, null)
        val isNewZone = !prevId.isNullOrBlank() && prevId != config.geofenceId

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

        // Preserve isOutside when editing radius/coords of the SAME safe zone so an
        // outside receiver isn't falsely flipped back inside. Reset only on a new zone ID.
        if (isNewZone) {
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
        val p = prefs(context)
        val preservedDeviceId = p.getString(KEY_INSTALLATION_DEVICE_ID, null)
        val editor = p.edit().clear().putBoolean(KEY_MIGRATED, true)
        if (!preservedDeviceId.isNullOrBlank()) {
            editor.putString(KEY_INSTALLATION_DEVICE_ID, preservedDeviceId)
        }
        editor.commit()
        try { MyFirebaseMessagingService.clearDedupState() } catch (_: Exception) {}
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
        synchronized(pendingEventsLock) {
            val p = prefs(context)
            val existing = try {
                JSONArray(p.getString(KEY_PENDING_EVENTS, "[]"))
            } catch (_: Exception) {
                JSONArray()
            }

            if (!eventJson.has("event_id") || eventJson.optString("event_id").isBlank()) {
                eventJson.put("event_id", java.util.UUID.randomUUID().toString())
            }
            if (!eventJson.has("queued_at_ms")) {
                eventJson.put("queued_at_ms", System.currentTimeMillis())
            }
            val newEventId = eventJson.optString("event_id")
            var alreadyQueued = false
            for (i in 0 until existing.length()) {
                val item = existing.optJSONObject(i)
                if (item != null && item.optString("event_id") == newEventId) {
                    alreadyQueued = true
                    break
                }
            }
            if (!alreadyQueued) {
                existing.put(eventJson)
            }

            val trimmed = JSONArray()
            val start = (existing.length() - MAX_PENDING_EVENTS).coerceAtLeast(0)
            for (i in start until existing.length()) {
                trimmed.put(existing.get(i))
            }

            p.edit().putString(KEY_PENDING_EVENTS, trimmed.toString()).commit()
        }
    }

    fun getPendingEventsCount(context: Context): Int {
        synchronized(pendingEventsLock) {
            return try {
                JSONArray(prefs(context).getString(KEY_PENDING_EVENTS, "[]")).length()
            } catch (_: Exception) {
                0
            }
        }
    }

    fun peekPendingEvents(context: Context): String {
        synchronized(pendingEventsLock) {
            val p = prefs(context)
            val existing = try {
                JSONArray(p.getString(KEY_PENDING_EVENTS, "[]"))
            } catch (_: Exception) {
                JSONArray()
            }
            var mutated = false
            for (i in 0 until existing.length()) {
                val obj = existing.optJSONObject(i) ?: continue
                if (!obj.has("event_id") || obj.optString("event_id").isBlank()) {
                    obj.put("event_id", java.util.UUID.randomUUID().toString())
                    mutated = true
                }
            }
            if (mutated) {
                p.edit().putString(KEY_PENDING_EVENTS, existing.toString()).commit()
            }
            return existing.toString()
        }
    }

    fun updatePendingEvent(
        context: Context,
        eventId: String,
        retryCount: Int,
        locationSynced: Boolean? = null,
        pendingRecipientIds: List<String>? = null
    ) {
        if (eventId.isBlank()) return
        synchronized(pendingEventsLock) {
            val p = prefs(context)
            val existing = try {
                JSONArray(p.getString(KEY_PENDING_EVENTS, "[]"))
            } catch (_: Exception) {
                return
            }
            var changed = false
            for (i in 0 until existing.length()) {
                val obj = existing.optJSONObject(i) ?: continue
                if (obj.optString("event_id") == eventId) {
                    obj.put("retry_count", retryCount)
                    if (locationSynced != null) obj.put("location_synced", locationSynced)
                    if (pendingRecipientIds != null) {
                        obj.put("pending_recipient_ids", JSONArray(pendingRecipientIds))
                    }
                    changed = true
                    break
                }
            }
            if (changed) {
                p.edit().putString(KEY_PENDING_EVENTS, existing.toString()).commit()
            }
        }
    }

    fun ackPendingEvents(context: Context, ackedIds: Set<String>) {
        if (ackedIds.isEmpty()) return
        synchronized(pendingEventsLock) {
            val p = prefs(context)
            val existing = try {
                JSONArray(p.getString(KEY_PENDING_EVENTS, "[]"))
            } catch (_: Exception) {
                JSONArray()
            }
            val remaining = JSONArray()
            for (i in 0 until existing.length()) {
                val obj = existing.optJSONObject(i) ?: continue
                val id = obj.optString("event_id")
                if (id.isBlank() || !ackedIds.contains(id)) {
                    remaining.put(obj)
                }
            }
            if (remaining.length() == 0) {
                p.edit().remove(KEY_PENDING_EVENTS).commit()
            } else {
                p.edit().putString(KEY_PENDING_EVENTS, remaining.toString()).commit()
            }
        }
    }

    fun consumePendingEvents(context: Context): String {
        synchronized(pendingEventsLock) {
            val raw = peekPendingEvents(context)
            prefs(context).edit().remove(KEY_PENDING_EVENTS).commit()
            return raw
        }
    }

    fun getAuthUserId(context: Context): String? =
        prefs(context).getString(KEY_AUTH_USER_ID, null)?.takeIf { it.isNotBlank() }

    /**
     * Volatile fail-closed fallback used only if the device Keystore is completely
     * unavailable. Prevents crashing background receivers while never writing
     * secrets to plaintext disk storage.
     */
    private class InMemorySharedPreferences : SharedPreferences {
        private val data = mutableMapOf<String, Any?>()
        private val listeners = mutableSetOf<SharedPreferences.OnSharedPreferenceChangeListener>()

        override fun getAll(): MutableMap<String, *> = synchronized(data) { HashMap(data) }
        override fun getString(key: String?, defValue: String?): String? =
            synchronized(data) { (data[key] as? String) ?: defValue }
        @Suppress("UNCHECKED_CAST")
        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? =
            synchronized(data) { (data[key] as? Set<String>)?.toMutableSet() ?: defValues }
        override fun getInt(key: String?, defValue: Int): Int =
            synchronized(data) { (data[key] as? Int) ?: defValue }
        override fun getLong(key: String?, defValue: Long): Long =
            synchronized(data) { (data[key] as? Long) ?: defValue }
        override fun getFloat(key: String?, defValue: Float): Float =
            synchronized(data) { (data[key] as? Float) ?: defValue }
        override fun getBoolean(key: String?, defValue: Boolean): Boolean =
            synchronized(data) { (data[key] as? Boolean) ?: defValue }
        override fun contains(key: String?): Boolean = synchronized(data) { data.containsKey(key) }
        override fun edit(): SharedPreferences.Editor = InMemoryEditor()
        override fun registerOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) {
            if (listener != null) synchronized(listeners) { listeners.add(listener) }
        }
        override fun unregisterOnSharedPreferenceChangeListener(listener: SharedPreferences.OnSharedPreferenceChangeListener?) {
            if (listener != null) synchronized(listeners) { listeners.remove(listener) }
        }

        private inner class InMemoryEditor : SharedPreferences.Editor {
            private val pending = mutableMapOf<String, Any?>()
            private var clearAll = false

            override fun putString(key: String?, value: String?) = apply { if (key != null) pending[key] = value }
            override fun putStringSet(key: String?, values: MutableSet<String>?) = apply { if (key != null) pending[key] = values?.toSet() }
            override fun putInt(key: String?, value: Int) = apply { if (key != null) pending[key] = value }
            override fun putLong(key: String?, value: Long) = apply { if (key != null) pending[key] = value }
            override fun putFloat(key: String?, value: Float) = apply { if (key != null) pending[key] = value }
            override fun putBoolean(key: String?, value: Boolean) = apply { if (key != null) pending[key] = value }
            override fun remove(key: String?) = apply { if (key != null) pending[key] = null }
            override fun clear() = apply { clearAll = true }

            override fun commit(): Boolean {
                val changedKeys = mutableListOf<String>()
                synchronized(data) {
                    if (clearAll) {
                        changedKeys.addAll(data.keys)
                        data.clear()
                    }
                    for ((k, v) in pending) {
                        if (v == null) {
                            data.remove(k)
                        } else {
                            data[k] = v
                        }
                        changedKeys.add(k)
                    }
                }
                val snapshot = synchronized(listeners) { listeners.toList() }
                for (l in snapshot) {
                    for (k in changedKeys) {
                        l.onSharedPreferenceChanged(this@InMemorySharedPreferences, k)
                    }
                }
                return true
            }

            override fun apply() {
                commit()
            }
        }
    }
}
