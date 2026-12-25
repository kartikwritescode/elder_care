package com.eldercare.app

import android.Manifest
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.LocationManager
import android.os.Build
import android.util.Log
import androidx.core.content.ContextCompat
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofencingClient
import com.google.android.gms.location.GeofencingRequest
import com.google.android.gms.location.LocationServices

/**
 * Manages native Android GeofencingClient registration, updates, removal,
 * and restoration after reboot/app updates without relying on Dart timers.
 */
object GeofenceManager {
    private const val TAG = "GeofenceManager"
    private const val REQUEST_CODE = 40921
    private const val GEOFENCE_ACTION = "com.eldercare.app.ACTION_GEOFENCE_TRANSITION"
    private const val REQUEST_ID_PREFIX = "eldercare_safe_zone_"
    private const val LOITERING_DELAY_MS = 60_000 // 1 minute dwell confirmation
    private const val NOTIFICATION_RESPONSIVENESS_MS = 15_000 // Battery-friendly responsiveness
    private const val MIN_RADIUS_METERS = 50f
    private const val MAX_RADIUS_METERS = 10_000f
    private const val REGISTER_DEDUP_WINDOW_MS = 2_000L

    @Volatile
    private var lastRegisteredKey: String? = null
    @Volatile
    private var lastRegisteredAtMs: Long = 0L
    @Volatile
    private var inFlightKey: String? = null
    @Volatile
    private var inFlightAtMs: Long = 0L

    const val STATUS_SUCCESS = "SUCCESS"
    const val STATUS_INVALID_CONFIG = "INVALID_CONFIG"
    const val STATUS_MISSING_FINE_LOCATION = "MISSING_FINE_LOCATION"
    const val STATUS_MISSING_BACKGROUND_LOCATION = "MISSING_BACKGROUND_LOCATION"
    const val STATUS_LOCATION_DISABLED = "LOCATION_DISABLED"
    const val STATUS_PLAY_SERVICES_ERROR = "PLAY_SERVICES_ERROR"

    fun requestIdFor(receiverId: String): String = "$REQUEST_ID_PREFIX$receiverId"

    fun isManagedRequestId(requestId: String?): Boolean =
        requestId != null && requestId.startsWith(REQUEST_ID_PREFIX)

    private fun getClient(context: Context): GeofencingClient =
        LocationServices.getGeofencingClient(context.applicationContext)

    private fun getPendingIntent(context: Context): PendingIntent {
        val intent = Intent(context.applicationContext, GeofenceBroadcastReceiver::class.java).apply {
            action = GEOFENCE_ACTION
        }
        // Android 12+ (API 31+) REQUIRES FLAG_MUTABLE so Play Services can attach GeofencingEvent extras.
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        return PendingIntent.getBroadcast(
            context.applicationContext,
            REQUEST_CODE,
            intent,
            flags
        )
    }

    fun hasFineLocationPermission(context: Context): Boolean =
        ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED

    fun hasCoarseLocationPermission(context: Context): Boolean =
        ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.ACCESS_COARSE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED

    fun hasBackgroundLocationPermission(context: Context): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.ACCESS_BACKGROUND_LOCATION
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            hasFineLocationPermission(context)
        }
    }

    fun isLocationServicesEnabled(context: Context): Boolean {
        val lm = context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
            ?: return false
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                lm.isLocationEnabled
            } else {
                lm.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                    lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Unable to query location services state", e)
            false
        }
    }

    fun registerOrUpdate(
        context: Context,
        geofenceId: String,
        receiverId: String,
        latitude: Double,
        longitude: Double,
        radiusMeters: Float,
        updatedAtMs: Long = System.currentTimeMillis(),
        caregiverId: String? = null,
        onComplete: ((status: String, message: String?) -> Unit)? = null
    ) {
        val appContext = context.applicationContext

        if (receiverId.isBlank() ||
            geofenceId.isBlank() ||
            !latitude.isFinite() ||
            !longitude.isFinite() ||
            latitude < -90.0 || latitude > 90.0 ||
            longitude < -180.0 || longitude > 180.0 ||
            (latitude == 0.0 && longitude == 0.0) ||
            !radiusMeters.isFinite() ||
            radiusMeters <= 0f
        ) {
            Log.w(TAG, "Invalid geofence config rejected: r=$radiusMeters")
            onComplete?.invoke(STATUS_INVALID_CONFIG, "Invalid geofence coordinates or radius")
            return
        }

        // Guard against cross-account registration if another user is logged in.
        val activeUserId = GeofencePrefs.getAuthUserId(appContext)
        if (!activeUserId.isNullOrEmpty() && activeUserId != receiverId) {
            Log.w(TAG, "Ignoring geofence registration for non-active user")
            onComplete?.invoke(STATUS_INVALID_CONFIG, "Geofence does not match active user")
            return
        }

        val clampedRadius = radiusMeters.coerceIn(MIN_RADIUS_METERS, MAX_RADIUS_METERS)
        val regKey = "$geofenceId|$receiverId|$latitude|$longitude|$clampedRadius|$updatedAtMs"
        val nowMs = System.currentTimeMillis()
        val hasBgNow = hasBackgroundLocationPermission(appContext)
        synchronized(this) {
            if (inFlightKey == regKey && (nowMs - inFlightAtMs) in 0..REGISTER_DEDUP_WINDOW_MS) {
                Log.d(TAG, "Skipping duplicate in-flight geofence registration")
                onComplete?.invoke(
                    if (hasBgNow) STATUS_SUCCESS else STATUS_MISSING_BACKGROUND_LOCATION,
                    null
                )
                return
            }
            if (lastRegisteredKey == "$regKey|$hasBgNow" &&
                (nowMs - lastRegisteredAtMs) in 0..REGISTER_DEDUP_WINDOW_MS
            ) {
                Log.d(TAG, "Skipping duplicate geofence registration within dedup window")
                onComplete?.invoke(
                    if (hasBgNow) STATUS_SUCCESS else STATUS_MISSING_BACKGROUND_LOCATION,
                    null
                )
                return
            }
            inFlightKey = regKey
            inFlightAtMs = nowMs
        }
        val config = GeofenceConfig(
            geofenceId = geofenceId,
            receiverId = receiverId,
            latitude = latitude,
            longitude = longitude,
            radiusMeters = clampedRadius,
            updatedAtMs = updatedAtMs,
            caregiverId = caregiverId
        )

        // Persist configuration first so it can be restored once permissions/GPS are enabled.
        GeofencePrefs.saveGeofenceConfig(appContext, config)

        if (!hasFineLocationPermission(appContext)) {
            Log.w(TAG, "ACCESS_FINE_LOCATION not granted; config saved for deferred registration.")
            synchronized(this) {
                if (inFlightKey == regKey) inFlightKey = null
            }
            onComplete?.invoke(STATUS_MISSING_FINE_LOCATION, "Fine location permission required")
            return
        }

        if (!isLocationServicesEnabled(appContext)) {
            Log.w(TAG, "Location services disabled; config saved for deferred registration.")
            synchronized(this) {
                if (inFlightKey == regKey) inFlightKey = null
            }
            onComplete?.invoke(STATUS_LOCATION_DISABLED, "Device location services are disabled")
            return
        }

        val playStatus = try {
            GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(appContext)
        } catch (_: Exception) {
            ConnectionResult.SUCCESS
        }
        if (playStatus != ConnectionResult.SUCCESS) {
            Log.w(TAG, "Google Play Services unavailable (code=$playStatus); geofence deferred.")
            onComplete?.invoke(STATUS_PLAY_SERVICES_ERROR, "Google Play Services unavailable ($playStatus)")
            return
        }

        val geofence = Geofence.Builder()
            .setRequestId(requestIdFor(receiverId))
            .setCircularRegion(latitude, longitude, clampedRadius)
            .setExpirationDuration(Geofence.NEVER_EXPIRE)
            .setLoiteringDelay(LOITERING_DELAY_MS)
            .setNotificationResponsiveness(NOTIFICATION_RESPONSIVENESS_MS)
            .setTransitionTypes(
                Geofence.GEOFENCE_TRANSITION_ENTER or
                    Geofence.GEOFENCE_TRANSITION_EXIT or
                    Geofence.GEOFENCE_TRANSITION_DWELL
            )
            .build()

        val request = GeofencingRequest.Builder()
            .setInitialTrigger(GeofencingRequest.INITIAL_TRIGGER_ENTER)
            .addGeofence(geofence)
            .build()

        val client = getClient(appContext)
        val pendingIntent = getPendingIntent(appContext)

        // Remove any previous geofence first to ensure updates never duplicate regions.
        client.removeGeofences(pendingIntent).addOnCompleteListener {
            try {
                client.addGeofences(request, pendingIntent)
                    .addOnSuccessListener {
                        val hasBg = hasBackgroundLocationPermission(appContext)
                        synchronized(this) {
                            if (inFlightKey == regKey) inFlightKey = null
                            lastRegisteredKey = "$regKey|$hasBg"
                            lastRegisteredAtMs = System.currentTimeMillis()
                        }
                        Log.i(
                            TAG,
                            "Registered native geofence id=$geofenceId radius=${clampedRadius}m (hasBackground=$hasBg)"
                        )
                        if (hasBg) {
                            onComplete?.invoke(STATUS_SUCCESS, null)
                        } else {
                            onComplete?.invoke(
                                STATUS_MISSING_BACKGROUND_LOCATION,
                                "Registered for foreground; background location permission needed when app is closed."
                            )
                        }
                    }
                    .addOnFailureListener { e ->
                        synchronized(this) {
                            if (inFlightKey == regKey) inFlightKey = null
                        }
                        Log.e(TAG, "Failed to register native geofence", e)
                        onComplete?.invoke(STATUS_PLAY_SERVICES_ERROR, e.message)
                    }
            } catch (sec: SecurityException) {
                synchronized(this) {
                    if (inFlightKey == regKey) inFlightKey = null
                }
                Log.e(TAG, "SecurityException adding geofence", sec)
                onComplete?.invoke(STATUS_MISSING_FINE_LOCATION, sec.message)
            }
        }
    }

    fun remove(context: Context, onComplete: ((Boolean) -> Unit)? = null) {
        val appContext = context.applicationContext
        val client = getClient(appContext)
        val pendingIntent = getPendingIntent(appContext)

        GeofencePrefs.clearGeofenceConfig(appContext)
        synchronized(this) {
            lastRegisteredKey = null
            lastRegisteredAtMs = 0L
            inFlightKey = null
            inFlightAtMs = 0L
        }

        client.removeGeofences(pendingIntent)
            .addOnSuccessListener {
                Log.i(TAG, "Removed native geofences")
                onComplete?.invoke(true)
            }
            .addOnFailureListener { e ->
                Log.w(TAG, "Failed to remove native geofences from client", e)
                onComplete?.invoke(false)
            }
    }

    fun restoreFromStorage(
        context: Context,
        onComplete: ((status: String, message: String?) -> Unit)? = null
    ) {
        val appContext = context.applicationContext
        val config = GeofencePrefs.getGeofenceConfig(appContext)
        if (config == null) {
            Log.d(TAG, "No persisted geofence config to restore.")
            onComplete?.invoke(STATUS_INVALID_CONFIG, "No active geofence")
            return
        }

        val activeUserId = GeofencePrefs.getAuthUserId(appContext)
        if (activeUserId.isNullOrEmpty() || activeUserId != config.receiverId) {
            Log.w(TAG, "Stored geofence does not match active user; clearing stale geofence.")
            remove(appContext)
            onComplete?.invoke(STATUS_INVALID_CONFIG, "Stale user geofence cleared")
            return
        }

        Log.i(TAG, "Restoring persisted geofence config")
        registerOrUpdate(
            context = appContext,
            geofenceId = config.geofenceId,
            receiverId = config.receiverId,
            latitude = config.latitude,
            longitude = config.longitude,
            radiusMeters = config.radiusMeters,
            updatedAtMs = config.updatedAtMs,
            caregiverId = config.caregiverId,
            onComplete = onComplete
        )
    }

    fun clearOnLogout(context: Context, onComplete: ((Boolean) -> Unit)? = null) {
        val appContext = context.applicationContext
        val client = getClient(appContext)
        val pendingIntent = getPendingIntent(appContext)

        HeartbeatWorker.cancel(appContext)
        GeofencePrefs.clearAllOnLogout(appContext)
        synchronized(this) {
            lastRegisteredKey = null
            lastRegisteredAtMs = 0L
            inFlightKey = null
            inFlightAtMs = 0L
        }

        client.removeGeofences(pendingIntent)
            .addOnSuccessListener {
                Log.i(TAG, "Cleared native geofences and credentials on logout")
                onComplete?.invoke(true)
            }
            .addOnFailureListener { e ->
                Log.w(TAG, "Error removing geofences on logout", e)
                onComplete?.invoke(false)
            }
    }

    fun getStatus(context: Context): Map<String, Any?> {
        val appContext = context.applicationContext
        val config = GeofencePrefs.getGeofenceConfig(appContext)
        return mapOf(
            "hasFineLocation" to hasFineLocationPermission(appContext),
            "hasCoarseLocation" to hasCoarseLocationPermission(appContext),
            "hasBackgroundLocation" to hasBackgroundLocationPermission(appContext),
            "locationServicesEnabled" to isLocationServicesEnabled(appContext),
            "hasActiveGeofence" to (config != null),
            "geofenceId" to config?.geofenceId,
            "receiverId" to config?.receiverId,
            "latitude" to config?.latitude,
            "longitude" to config?.longitude,
            "radius" to config?.radiusMeters?.toInt(),
            "lastTransition" to GeofencePrefs.getLastTransition(appContext),
            "lastTransitionAt" to GeofencePrefs.getLastTransitionAt(appContext),
            "isOutside" to GeofencePrefs.isCurrentlyOutside(appContext),
            "pendingEventCount" to GeofencePrefs.getPendingEventsCount(appContext)
        )
    }
}
