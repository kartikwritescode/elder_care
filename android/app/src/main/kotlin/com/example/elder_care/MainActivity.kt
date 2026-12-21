package com.example.elder_care

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.NotificationCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun onResume() {
        super.onResume()
        isAppInForeground = true
    }

    override fun onPause() {
        super.onPause()
        isAppInForeground = false
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "scheduleAlarm" -> {
                    val alarmId = call.argument<String>("alarmId")
                    val triggerTime = call.argument<Long>("triggerTime")
                    val title = call.argument<String>("title") ?: "Task Reminder"
                    val dosage = call.argument<String>("dosage")
                    val instructions = call.argument<String>("instructions")
                    val repeatType = call.argument<String>("repeatType") ?: "none"
                    val repeatDays = call.argument<List<String>>("repeatDays") ?: emptyList()

                    if (alarmId != null && triggerTime != null) {
                        AlarmScheduler.schedule(
                            this, 
                            alarmId, 
                            triggerTime, 
                            title, 
                            dosage, 
                            instructions, 
                            repeatType, 
                            repeatDays
                        )
                        
                        // Also schedule advance notification 10 mins before
                        val advanceTime = triggerTime - (10 * 60 * 1000)
                        if (advanceTime > System.currentTimeMillis()) {
                            AlarmScheduler.scheduleAdvanceNotification(this, alarmId, advanceTime, title)
                        }
                        
                        result.success(null)
                    } else {
                        result.error("INVALID_ARGUMENTS", "alarmId or triggerTime was null", null)
                    }
                }
                "cancelAlarm" -> {
                    val alarmId = call.argument<String>("alarmId")
                    if (alarmId != null) {
                        AlarmScheduler.cancel(this, alarmId)
                        result.success(null)
                    } else {
                        result.error("INVALID_ARGUMENTS", "alarmId was null", null)
                    }
                }
                "clearAllAlarms" -> {
                    AlarmScheduler.clearAll(this)
                    result.success(null)
                }
                "getPendingTakenAlarmIds" -> {
                    val prefs = getSharedPreferences(ALARM_PREFS_NAME, Context.MODE_PRIVATE)
                    val ids = prefs.getStringSet(KEY_PENDING_TAKEN_IDS, emptySet())
                        ?.toList()
                        ?: emptyList()
                    result.success(ids)
                }
                "clearPendingTakenAlarmIds" -> {
                    val idsToClear = call.argument<List<String>>("ids") ?: emptyList()
                    if (idsToClear.isNotEmpty()) {
                        val prefs = getSharedPreferences(ALARM_PREFS_NAME, Context.MODE_PRIVATE)
                        val existing = prefs.getStringSet(KEY_PENDING_TAKEN_IDS, emptySet())
                            ?.toMutableSet()
                            ?: mutableSetOf()
                        val changed = existing.removeAll(idsToClear.toSet())
                        if (changed) {
                            prefs.edit().putStringSet(KEY_PENDING_TAKEN_IDS, existing).apply()
                        }
                    }
                    result.success(null)
                }
                "checkBatteryOptimizations" -> {
                    checkBatteryOptimizations()
                    result.success(null)
                }
                "showFullScreenAlarm" -> {
                    val alarmId = call.argument<String>("alarmId") ?: "SOS"
                    val title = call.argument<String>("title") ?: "EMERGENCY"
                    val isSos = call.argument<Boolean>("isSos") ?: false
                    
                    showFullScreenNotification(alarmId, title, isSos)
                    result.success(null)
                }
                else -> {
                    result.notImplemented()
                }
            }
        }

        val gfChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            GEOFENCE_CHANNEL
        )
        geofenceChannel = gfChannel

        gfChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "configureAuthContext" -> {
                    val supabaseUrl = call.argument<String>("supabaseUrl")
                    val supabaseAnonKey = call.argument<String>("supabaseAnonKey")
                    val userId = call.argument<String>("userId")
                    val accessToken = call.argument<String>("accessToken")
                    val refreshToken = call.argument<String>("refreshToken")
                    val tokenExpiresAtMs = call.argument<Number>("tokenExpiresAtMs")?.toLong() ?: 0L
                    val caregiverId = call.argument<String>("caregiverId")

                    if (supabaseUrl.isNullOrBlank() ||
                        supabaseAnonKey.isNullOrBlank() ||
                        userId.isNullOrBlank() ||
                        accessToken.isNullOrBlank()
                    ) {
                        result.error("INVALID_ARGUMENTS", "Missing auth context parameters", null)
                        return@setMethodCallHandler
                    }

                    GeofencePrefs.saveAuthContext(
                        context = this,
                        supabaseUrl = supabaseUrl,
                        supabaseAnonKey = supabaseAnonKey,
                        userId = userId,
                        accessToken = accessToken,
                        refreshToken = refreshToken,
                        tokenExpiresAtMs = tokenExpiresAtMs,
                        caregiverId = caregiverId
                    )
                    result.success(null)
                }
                "registerGeofence" -> {
                    val geofenceId = call.argument<String>("geofenceId")
                    val receiverId = call.argument<String>("receiverId")
                    val latitude = call.argument<Number>("latitude")?.toDouble()
                    val longitude = call.argument<Number>("longitude")?.toDouble()
                    val radius = call.argument<Number>("radius")?.toFloat()
                    val updatedAtMs = call.argument<Number>("updatedAtMs")?.toLong()
                        ?: System.currentTimeMillis()
                    val caregiverId = call.argument<String>("caregiverId")

                    if (geofenceId.isNullOrBlank() ||
                        receiverId.isNullOrBlank() ||
                        latitude == null ||
                        longitude == null ||
                        radius == null
                    ) {
                        result.error("INVALID_ARGUMENTS", "Missing geofence parameters", null)
                        return@setMethodCallHandler
                    }

                    GeofenceManager.registerOrUpdate(
                        context = this,
                        geofenceId = geofenceId,
                        receiverId = receiverId,
                        latitude = latitude,
                        longitude = longitude,
                        radiusMeters = radius,
                        updatedAtMs = updatedAtMs,
                        caregiverId = caregiverId
                    ) { status, message ->
                        runOnUiThread {
                            result.success(mapOf("status" to status, "message" to message))
                        }
                    }
                }
                "removeGeofence" -> {
                    GeofenceManager.remove(this) { ok ->
                        runOnUiThread {
                            result.success(ok)
                        }
                    }
                }
                "restoreGeofence" -> {
                    GeofenceManager.restoreFromStorage(this) { status, message ->
                        runOnUiThread {
                            result.success(mapOf("status" to status, "message" to message))
                        }
                    }
                }
                "clearOnLogout" -> {
                    GeofenceManager.clearOnLogout(this) { ok ->
                        runOnUiThread {
                            result.success(ok)
                        }
                    }
                }
                "getStatus" -> {
                    result.success(GeofenceManager.getStatus(this))
                }
                "consumePendingEvents" -> {
                    result.success(GeofencePrefs.consumePendingEvents(this))
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        geofenceChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun checkBatteryOptimizations() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            if (!pm.isIgnoringBatteryOptimizations(packageName)) {
                try {
                    // Open standard battery optimization settings list without requiring
                    // the Play-Store-restricted REQUEST_IGNORE_BATTERY_OPTIMIZATIONS permission.
                    startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                } catch (_: Exception) {}
            }
        }
    }

    private fun showFullScreenNotification(alarmId: String, title: String, isSos: Boolean) {
        val safeTitle = if (title.isNotBlank()) title.trim() else (if (isSos) "EMERGENCY" else "Task Reminder")

        val intent = Intent(this, AlarmActivity::class.java).apply {
            putExtra("alarm_id", alarmId)
            putExtra("alarm_title", safeTitle)
            putExtra("is_sos", isSos)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }

        val pendingIntent = PendingIntent.getActivity(
            this,
            alarmId.hashCode(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(this, "alarm_channel")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(safeTitle)
            .setContentText(if (isSos) "EMERGENCY - Tap to Respond" else "Time for your task")
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setFullScreenIntent(pendingIntent, true)
            .setOngoing(true)
            .setAutoCancel(false)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)

        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(alarmId.hashCode(), builder.build())
    }

    companion object {
        private const val CHANNEL = "eldercare/alarm"
        private const val GEOFENCE_CHANNEL = "eldercare/geofence"
        private const val ALARM_PREFS_NAME = "elder_care_alarms"
        private const val KEY_PENDING_TAKEN_IDS = "pending_taken_ids"
        private val mainHandler = Handler(Looper.getMainLooper())
        @Volatile
        private var geofenceChannel: MethodChannel? = null
        var isAppInForeground = false

        fun dispatchGeofenceTransitionToFlutter(payload: Map<String, Any?>) {
            val channel = geofenceChannel ?: return
            mainHandler.post {
                try {
                    channel.invokeMethod("onGeofenceTransition", payload)
                } catch (_: Exception) {}
            }
        }
    }
}
