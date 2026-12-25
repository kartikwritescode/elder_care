package com.eldercare.app

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.NotificationCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray

class MainActivity : FlutterFragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        MyFirebaseMessagingService.ensureNotificationChannels(this)
    }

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
                    val triggerTime = call.argument<Number>("triggerTime")?.toLong()
                    val title = call.argument<String>("title") ?: "Task Reminder"
                    val dosage = call.argument<String>("dosage")
                    val instructions = call.argument<String>("instructions")
                    val repeatType = call.argument<String>("repeatType") ?: "none"
                    val repeatDays = call.argument<List<String>>("repeatDays") ?: emptyList()
                    val localHour = call.argument<Number>("localHour")?.toInt()
                    val localMinute = call.argument<Number>("localMinute")?.toInt()
                    val timezoneId = call.argument<String>("timezoneId")
                    val updatedAtMs = call.argument<Number>("updatedAtMs")?.toLong()
                    val maxSnoozes = call.argument<Number>("maxSnoozes")?.toInt()
                        ?: AlarmScheduler.DEFAULT_MAX_SNOOZES
                    val snoozeMinutes = call.argument<Number>("snoozeMinutes")?.toInt()
                        ?: AlarmScheduler.DEFAULT_SNOOZE_MINUTES

                    if (alarmId != null && triggerTime != null) {
                        if (!AlarmScheduler.shouldApplyCommand(this, alarmId, updatedAtMs)) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val scheduled = AlarmScheduler.scheduleRecord(
                            context = this,
                            record = AlarmScheduleRecord(
                                id = alarmId,
                                triggerTime = triggerTime,
                                title = title,
                                dosage = dosage,
                                instructions = instructions,
                                repeatType = repeatType,
                                repeatDays = repeatDays,
                                localHour = localHour,
                                localMinute = localMinute,
                                timezoneId = timezoneId,
                                updatedAtMs = updatedAtMs,
                                maxSnoozes = maxSnoozes,
                                snoozeMinutes = snoozeMinutes,
                                scheduledForMs = triggerTime
                            ),
                            skipIfPast = false
                        )
                        if (scheduled) {
                            MyFirebaseMessagingService.recordScheduledVersion(alarmId, updatedAtMs)
                        }
                        result.success(scheduled)
                    } else {
                        result.error("INVALID_ARGUMENTS", "alarmId or triggerTime was null", null)
                    }
                }
                "syncScheduleSnapshot" -> {
                    val rawList = call.argument<List<Map<String, Any?>>>("alarms") ?: emptyList()
                    val records = rawList.mapNotNull { m ->
                        val id = m["alarmId"]?.toString()?.takeIf { it.isNotBlank() } ?: return@mapNotNull null
                        val triggerTime = (m["triggerTime"] as? Number)?.toLong() ?: return@mapNotNull null
                        val title = m["title"]?.toString() ?: "Task Reminder"
                        val dosage = m["dosage"]?.toString()
                        val instructions = m["instructions"]?.toString()
                        val repeatType = m["repeatType"]?.toString() ?: "none"
                        @Suppress("UNCHECKED_CAST")
                        val repeatDays = (m["repeatDays"] as? List<*>)?.mapNotNull { it?.toString() } ?: emptyList()
                        val localHour = (m["localHour"] as? Number)?.toInt()
                        val localMinute = (m["localMinute"] as? Number)?.toInt()
                        val timezoneId = m["timezoneId"]?.toString()
                        val updatedAtMs = (m["updatedAtMs"] as? Number)?.toLong()
                        val maxSnoozes = (m["maxSnoozes"] as? Number)?.toInt() ?: AlarmScheduler.DEFAULT_MAX_SNOOZES
                        val snoozeMinutes = (m["snoozeMinutes"] as? Number)?.toInt() ?: AlarmScheduler.DEFAULT_SNOOZE_MINUTES
                        AlarmScheduleRecord(
                            id = id,
                            triggerTime = triggerTime,
                            title = title,
                            dosage = dosage,
                            instructions = instructions,
                            repeatType = repeatType,
                            repeatDays = repeatDays,
                            localHour = localHour,
                            localMinute = localMinute,
                            timezoneId = timezoneId,
                            updatedAtMs = updatedAtMs,
                            maxSnoozes = maxSnoozes,
                            snoozeMinutes = snoozeMinutes,
                            scheduledForMs = triggerTime
                        )
                    }
                    result.success(AlarmScheduler.syncSnapshot(this, records))
                }
                "cancelAlarm" -> {
                    val alarmId = call.argument<String>("alarmId")
                    val versionMs = call.argument<Number>("versionMs")?.toLong()
                        ?: call.argument<Number>("updatedAtMs")?.toLong()
                    if (alarmId != null) {
                        AlarmScheduler.cancel(this, alarmId, versionMs = versionMs)
                        try {
                            val stopIntent = Intent(this, AlarmService::class.java).apply {
                                action = AlarmService.ACTION_STOP_ALARM
                                putExtra("alarm_id", alarmId)
                            }
                            startService(stopIntent)
                        } catch (_: Exception) {}
                        result.success(null)
                    } else {
                        result.error("INVALID_ARGUMENTS", "alarmId was null", null)
                    }
                }
                "stopActiveAlarm" -> {
                    val alarmId = call.argument<String>("alarmId")
                    try {
                        if (!alarmId.isNullOrBlank()) {
                            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                            nm?.cancel(AlarmScheduler.requestCodeFor("alarm_service_notif", alarmId))
                            nm?.cancel(AlarmScheduler.requestCodeFor("fcm_fs_notif", alarmId))
                            nm?.cancel(AlarmScheduler.requestCodeFor("missed_notif", AlarmScheduler.rootAlarmId(alarmId)))
                        }
                        val stopIntent = Intent(this, AlarmService::class.java).apply {
                            action = if (alarmId.isNullOrBlank()) AlarmService.ACTION_STOP_ALL else AlarmService.ACTION_STOP_ALARM
                            if (!alarmId.isNullOrBlank()) putExtra("alarm_id", alarmId)
                        }
                        startService(stopIntent)
                    } catch (_: Exception) {}
                    result.success(null)
                }
                "isAlarmActive" -> {
                    val alarmId = call.argument<String>("alarmId")
                    result.success(AlarmService.isAlarmActive(alarmId))
                }
                "setForegroundSosActive" -> {
                    isForegroundSosActive = call.argument<Boolean>("active") ?: false
                    result.success(null)
                }
                "getPendingHandledSosIds" -> {
                    result.success(AlarmScheduler.getPendingHandledSosIds(this).toList())
                }
                "clearPendingHandledSosIds" -> {
                    val ids = call.argument<List<String>>("ids") ?: emptyList()
                    AlarmScheduler.clearPendingHandledSosIds(this, ids.toSet())
                    result.success(null)
                }
                "clearAllAlarms" -> {
                    AlarmScheduler.clearAll(this)
                    result.success(null)
                }
                "claimPendingDoseEvents" -> {
                    val leaseMs = call.argument<Number>("leaseMs")?.toLong()
                        ?: AlarmScheduler.DEFAULT_OUTBOX_LEASE_MS
                    val arr: JSONArray = AlarmScheduler.claimPendingDoseEvents(this, leaseMs)
                    val list = mutableListOf<Map<String, Any?>>()
                    for (i in 0 until arr.length()) {
                        val obj = arr.optJSONObject(i) ?: continue
                        list.add(
                            mapOf(
                                "client_event_id" to obj.optString("client_event_id"),
                                "alarm_id" to obj.optString("alarm_id"),
                                "root_task_id" to obj.optString("root_task_id"),
                                "title" to obj.optString("title"),
                                "scheduled_for_ms" to obj.optLong("scheduled_for_ms"),
                                "local_date" to obj.optString("local_date"),
                                "action" to obj.optString("action"),
                                "acted_at_ms" to obj.optLong("acted_at_ms"),
                                "snooze_count" to obj.optInt("snooze_count")
                            )
                        )
                    }
                    result.success(list)
                }
                "releaseDoseEventClaims" -> {
                    val ids = call.argument<List<String>>("clientEventIds") ?: emptyList()
                    AlarmScheduler.releaseDoseEventClaims(this, ids.toSet())
                    result.success(null)
                }
                "tryClaimDoseNotification" -> {
                    val clientEventId = call.argument<String>("clientEventId") ?: ""
                    result.success(AlarmScheduler.tryClaimDoseNotification(this, clientEventId))
                }
                "releaseDoseNotificationClaim" -> {
                    val clientEventId = call.argument<String>("clientEventId") ?: ""
                    AlarmScheduler.releaseDoseNotificationClaim(this, clientEventId)
                    result.success(null)
                }
                "getPendingDoseEvents" -> {
                    val arr: JSONArray = AlarmScheduler.getPendingDoseEvents(this)
                    val list = mutableListOf<Map<String, Any?>>()
                    for (i in 0 until arr.length()) {
                        val obj = arr.optJSONObject(i) ?: continue
                        list.add(
                            mapOf(
                                "client_event_id" to obj.optString("client_event_id"),
                                "alarm_id" to obj.optString("alarm_id"),
                                "root_task_id" to obj.optString("root_task_id"),
                                "title" to obj.optString("title"),
                                "scheduled_for_ms" to obj.optLong("scheduled_for_ms"),
                                "local_date" to obj.optString("local_date"),
                                "action" to obj.optString("action"),
                                "acted_at_ms" to obj.optLong("acted_at_ms"),
                                "snooze_count" to obj.optInt("snooze_count")
                            )
                        )
                    }
                    result.success(list)
                }
                "clearPendingDoseEvents" -> {
                    val ids = call.argument<List<String>>("clientEventIds") ?: emptyList()
                    AlarmScheduler.clearPendingDoseEvents(this, ids.toSet())
                    result.success(null)
                }
                "getPendingTakenAlarmIds" -> {
                    result.success(AlarmScheduler.getPendingTakenAlarmIds(this))
                }
                "clearPendingTakenAlarmIds" -> {
                    val idsToClear = call.argument<List<String>>("ids") ?: emptyList()
                    AlarmScheduler.clearPendingTakenAlarmIds(this, idsToClear.toSet())
                    result.success(null)
                }
                "getAlarmReadiness" -> {
                    result.success(AlarmScheduler.getAlarmReadiness(this))
                }
                "ensureNotificationChannels" -> {
                    MyFirebaseMessagingService.ensureNotificationChannels(this)
                    result.success(true)
                }
                "checkBatteryOptimizations" -> {
                    checkBatteryOptimizations()
                    result.success(null)
                }
                "openExactAlarmSettings" -> {
                    openExactAlarmSettings()
                    result.success(null)
                }
                "openFullScreenIntentSettings" -> {
                    openFullScreenIntentSettings()
                    result.success(null)
                }
                "openNotificationSettings" -> {
                    openNotificationSettings()
                    result.success(null)
                }
                "openAlarmVolumeSettings" -> {
                    openAlarmVolumeSettings()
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
                "setDeviceId" -> {
                    val deviceId = call.argument<String>("deviceId")
                    if (!deviceId.isNullOrBlank()) {
                        GeofencePrefs.saveDeviceId(this, deviceId)
                    }
                    result.success(null)
                }
                "configureAuthContext" -> {
                    val supabaseUrl = call.argument<String>("supabaseUrl")
                    val supabaseAnonKey = call.argument<String>("supabaseAnonKey")
                    val userId = call.argument<String>("userId")
                    val accessToken = call.argument<String>("accessToken")
                    val refreshToken = call.argument<String>("refreshToken")
                    val tokenExpiresAtMs = call.argument<Number>("tokenExpiresAtMs")?.toLong() ?: 0L
                    val caregiverId = call.argument<String>("caregiverId")
                    val deviceId = call.argument<String>("deviceId")
                    val role = call.argument<String>("role")

                    if (supabaseUrl.isNullOrBlank() ||
                        supabaseAnonKey.isNullOrBlank() ||
                        userId.isNullOrBlank() ||
                        accessToken.isNullOrBlank() ||
                        !NativeAuthTokenManager.isValidHttpsUrl(supabaseUrl)
                    ) {
                        result.error("INVALID_ARGUMENTS", "Missing or invalid auth context parameters", null)
                        return@setMethodCallHandler
                    }

                    if (!deviceId.isNullOrBlank()) {
                        GeofencePrefs.saveDeviceId(this, deviceId)
                    }

                    GeofencePrefs.saveAuthContext(
                        context = this,
                        supabaseUrl = supabaseUrl,
                        supabaseAnonKey = supabaseAnonKey,
                        userId = userId,
                        accessToken = accessToken,
                        refreshToken = refreshToken,
                        tokenExpiresAtMs = tokenExpiresAtMs,
                        caregiverId = caregiverId,
                        role = role
                    )
                    if (role?.trim()?.equals("receiver", ignoreCase = true) == true ||
                        (role == null && GeofencePrefs.getGeofenceConfig(this) != null)
                    ) {
                        HeartbeatWorker.schedulePeriodic(this)
                    }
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
                        runOnUiThread { result.success(ok) }
                    }
                }
                "restoreGeofence" -> {
                    GeofenceManager.restoreFromStorage(this) { status, message ->
                        runOnUiThread { result.success(mapOf("status" to status, "message" to message)) }
                    }
                }
                "clearOnLogout" -> {
                    GeofenceManager.clearOnLogout(this) { ok ->
                        runOnUiThread { result.success(ok) }
                    }
                }
                "getStatus" -> {
                    result.success(GeofenceManager.getStatus(this))
                }
                "consumePendingEvents" -> {
                    result.success(GeofencePrefs.consumePendingEvents(this))
                }
                "peekPendingEvents" -> {
                    result.success(GeofencePrefs.peekPendingEvents(this))
                }
                "ackPendingEvents" -> {
                    val ids = call.argument<List<String>>("ids") ?: emptyList()
                    GeofencePrefs.ackPendingEvents(this, ids.toSet())
                    result.success(null)
                }
                "scheduleHeartbeatNow" -> {
                    HeartbeatWorker.triggerOnce(this)
                    result.success(null)
                }
                "schedulePeriodicHeartbeat" -> {
                    HeartbeatWorker.schedulePeriodic(this)
                    result.success(null)
                }
                "getPendingFcmToken" -> {
                    result.success(GeofencePrefs.getPendingFcmToken(this))
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
        val healthChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            HEALTH_CHANNEL
        )
        healthChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "openHealthConnectSettings" -> {
                    result.success(openHealthConnectSettings())
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        synchronized(channelLock) {
            geofenceChannel = null
        }
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun checkBatteryOptimizations() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            if (!pm.isIgnoringBatteryOptimizations(packageName)) {
                try {
                    startActivity(
                        Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                            data = Uri.parse("package:$packageName")
                        }
                    )
                } catch (_: Exception) {
                    try {
                        startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                    } catch (_: Exception) {}
                }
            }
        }
    }

    private fun openExactAlarmSettings() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                startActivity(
                    Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM).apply {
                        data = Uri.parse("package:$packageName")
                    }
                )
            } catch (_: Exception) {
                openAppDetailsSettings()
            }
        }
    }

    private fun openFullScreenIntentSettings() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            try {
                startActivity(
                    Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT).apply {
                        data = Uri.parse("package:$packageName")
                    }
                )
            } catch (_: Exception) {
                openAppDetailsSettings()
            }
        } else {
            openNotificationSettings()
        }
    }

    private fun openNotificationSettings() {
        try {
            val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                }
            } else {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:$packageName")
                }
            }
            startActivity(intent)
        } catch (_: Exception) {
            openAppDetailsSettings()
        }
    }

    private fun openAlarmVolumeSettings() {
        try {
            startActivity(Intent(Settings.ACTION_SOUND_SETTINGS))
        } catch (_: Exception) {}
    }

    private fun openHealthConnectSettings(): Boolean {
        val candidates = mutableListOf<Intent>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            candidates.add(
                Intent("android.health.connect.action.MANAGE_HEALTH_PERMISSIONS").apply {
                    putExtra(Intent.EXTRA_PACKAGE_NAME, packageName)
                }
            )
        }
        candidates.add(Intent("androidx.health.ACTION_HEALTH_CONNECT_SETTINGS"))
        candidates.add(
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:$packageName")
            }
        )
        for (intent in candidates) {
            try {
                startActivity(intent)
                return true
            } catch (_: Exception) {}
        }
        return false
    }

    private fun openAppDetailsSettings() {
        try {
            startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:$packageName")
                }
            )
        } catch (_: Exception) {}
    }

    private fun showFullScreenNotification(alarmId: String, title: String, isSos: Boolean) {
        val safeTitle = if (title.isNotBlank()) title.trim() else (if (isSos) "EMERGENCY" else "Task Reminder")
        val notifId = AlarmScheduler.requestCodeFor("fs_notif", alarmId)

        val intent = Intent(this, AlarmActivity::class.java).apply {
            putExtra("alarm_id", alarmId)
            putExtra("root_task_id", AlarmScheduler.rootAlarmId(alarmId))
            putExtra("alarm_title", safeTitle)
            putExtra("is_sos", isSos)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }

        val pendingIntent = PendingIntent.getActivity(
            this,
            AlarmScheduler.requestCodeFor("fs_tap", alarmId),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(this, MyFirebaseMessagingService.ALARM_CHANNEL)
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
        manager.notify(notifId, builder.build())
    }

    companion object {
        private const val CHANNEL = "eldercare/alarm"
        private const val GEOFENCE_CHANNEL = "eldercare/geofence"
        private const val HEALTH_CHANNEL = "eldercare/health"
        private const val ALARM_PREFS_NAME = "elder_care_alarms"
        private const val KEY_PENDING_TAKEN_IDS = "pending_taken_ids"
        private val mainHandler = Handler(Looper.getMainLooper())
        private val channelLock = Any()
        @Volatile
        private var geofenceChannel: MethodChannel? = null
        @Volatile
        var isAppInForeground = false
        @Volatile
        var isForegroundSosActive = false

        fun dispatchGeofenceTransitionToFlutter(payload: Map<String, Any?>) {
            mainHandler.post {
                val channel = synchronized(channelLock) { geofenceChannel } ?: return@post
                try {
                    channel.invokeMethod("onGeofenceTransition", payload)
                } catch (_: Exception) {}
            }
        }
    }
}
