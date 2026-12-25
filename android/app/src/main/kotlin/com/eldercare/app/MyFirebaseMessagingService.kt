package com.eldercare.app

import android.app.ActivityManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.google.firebase.messaging.RemoteMessage
import io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingService
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

class MyFirebaseMessagingService : FlutterFirebaseMessagingService() {
    override fun onMessageReceived(remoteMessage: RemoteMessage) {
        Log.d("FCM_DEBUG", "Message received from: ${remoteMessage.from}")
        ensureNotificationChannels(this)

        val data = remoteMessage.data
        if (data.isEmpty()) {
            val notif = remoteMessage.notification
            if (notif != null && !isForeground()) {
                showStandardNotification(
                    "default_channel",
                    notif.title ?: "ElderCare",
                    notif.body ?: "You have a new notification",
                    null
                )
            }
            return
        }

        val type = data["type"]
        Log.d("FCM_DEBUG", "Payload type: $type")

        when (type) {
            "sync_schedules" -> {
                if (!matchesActiveUser(data["receiver_id"], "sync_schedules")) return
                if (isForeground()) {
                    Log.d("FCM_DEBUG", "Skipping native sync_schedules in foreground (Flutter owns reconciliation)")
                    return
                }
                val taskId = data["task_id"]?.trim().orEmpty()
                val updatedAtMs = data["updated_at_ms"]?.toLongOrNull() ?: 0L
                val minVersion = data["min_version"]?.toLongOrNull() ?: 0L
                if (shouldSkipRedundantSync(taskId, updatedAtMs, minVersion)) {
                    Log.d("FCM_DEBUG", "Skipping redundant native sync_schedules for task=$taskId")
                    return
                }
                Log.i("FCM_DEBUG", "Reconciling native alarm schedule from server (background)")
                AlarmSyncHelper.syncSchedulesFromServerAsync(this)
            }
            "schedule_alarm" -> {
                if (!matchesActiveUser(data["receiver_id"], "schedule_alarm")) return
                val alarmId = data["alarm_id"]?.trim()?.takeIf { it.isNotEmpty() } ?: return
                val alarmTime = data["alarm_time"]?.toLongOrNull() ?: return
                val updatedAtMs = data["updated_at_ms"]?.toLongOrNull()
                if (!AlarmScheduler.shouldApplyCommand(this, alarmId, updatedAtMs)) return

                val title = data["title"]?.trim()?.takeIf { it.isNotEmpty() } ?: "Task Reminder"
                val dosage = data["dosage"]?.takeIf { it.isNotBlank() && it != "null" }
                val instructions = data["instructions"]?.takeIf { it.isNotBlank() && it != "null" }
                val repeatType = data["repeat_type"] ?: "none"
                val repeatDaysStr = data["repeat_days"] ?: "[]"
                val localHour = data["local_hour"]?.toIntOrNull()
                val localMinute = data["local_minute"]?.toIntOrNull()
                val timezoneId = data["timezone_id"]?.takeIf { it.isNotBlank() }
                val maxSnoozes = data["max_snoozes"]?.toIntOrNull() ?: AlarmScheduler.DEFAULT_MAX_SNOOZES
                val snoozeMinutes = data["snooze_minutes"]?.toIntOrNull() ?: AlarmScheduler.DEFAULT_SNOOZE_MINUTES

                val repeatDays = try {
                    val arr = JSONArray(repeatDaysStr)
                    buildList {
                        for (i in 0 until arr.length()) add(arr.getString(i))
                    }
                } catch (_: JSONException) {
                    emptyList()
                }

                Log.d("FCM_DEBUG", "Scheduling remote alarm: $alarmId at $alarmTime repeat=$repeatType")
                val scheduled = AlarmScheduler.scheduleRecord(
                    context = this,
                    record = AlarmScheduleRecord(
                        id = alarmId,
                        triggerTime = alarmTime,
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
                        scheduledForMs = alarmTime
                    ),
                    skipIfPast = true,
                    emitMissedIfPast = false
                )
                if (scheduled) {
                    recordScheduledVersion(alarmId, updatedAtMs)
                }
            }
            "cancel_alarm" -> {
                if (!matchesActiveUser(data["receiver_id"], "cancel_alarm")) return
                val alarmId = data["alarm_id"]?.trim()?.takeIf { it.isNotEmpty() } ?: return
                val updatedAtMs = data["updated_at_ms"]?.toLongOrNull()
                if (!AlarmScheduler.shouldApplyCommand(this, alarmId, updatedAtMs)) return

                Log.d("FCM_DEBUG", "Cancelling remote alarm: $alarmId")
                AlarmScheduler.cancel(this, alarmId, versionMs = updatedAtMs)
                try {
                    val stopIntent = Intent(this, AlarmService::class.java).apply {
                        action = AlarmService.ACTION_STOP_ALARM
                        putExtra("alarm_id", alarmId)
                    }
                    startService(stopIntent)
                } catch (_: Exception) {}
            }
            "alarm_trigger" -> {
                if (!matchesActiveUser(data["receiver_id"], "alarm_trigger")) return
                val alarmId = data["alarm_id"]?.trim()?.takeIf { it.isNotBlank() } ?: "alarm"
                val rootTaskId = data["root_task_id"]?.trim()?.takeIf { it.isNotBlank() }
                    ?: AlarmScheduler.rootAlarmId(alarmId)
                val title = data["title"]?.trim()?.takeIf { it.isNotEmpty() } ?: "Medication Reminder"
                val dosage = data["dosage"]?.takeIf { it.isNotBlank() && it != "null" }
                val instructions = data["instructions"]?.takeIf { it.isNotBlank() && it != "null" }
                val scheduledForMs = data["scheduled_for_ms"]?.toLongOrNull() ?: System.currentTimeMillis()
                val snoozeCount = data["snooze_count"]?.toIntOrNull() ?: 0

                if (AlarmScheduler.wasOccurrenceActed(this, rootTaskId, scheduledForMs)) {
                    Log.i("FCM_DEBUG", "Ignoring late alarm_trigger for already-acted $rootTaskId:$scheduledForMs")
                    return
                }

                val serviceIntent = Intent(this, AlarmService::class.java).apply {
                    putExtra("alarm_id", alarmId)
                    putExtra("root_task_id", rootTaskId)
                    putExtra("alarm_title", title)
                    putExtra("dosage", dosage)
                    putExtra("instructions", instructions)
                    putExtra("scheduled_for_ms", scheduledForMs)
                    putExtra("snooze_count", snoozeCount)
                    putExtra("is_sos", false)
                }
                try {
                    ContextCompat.startForegroundService(this, serviceIntent)
                } catch (e: Exception) {
                    Log.w("FCM_DEBUG", "AlarmService start failed; falling back to notification", e)
                    showFullScreenAlarm(alarmId, title, dosage, instructions, false)
                }
            }
            "alarm_missed" -> {
                if (!matchesOptionalTarget(data["target_user_id"] ?: data["receiver_id"], "alarm_missed")) return
                val title = data["title"]?.trim()?.takeIf { it.isNotEmpty() } ?: "Missed Alarm"
                val body = data["body"]?.trim()?.takeIf { it.isNotEmpty() }
                    ?: "The care receiver did not acknowledge alarm: $title"
                if (remoteMessage.notification == null && !isForeground()) {
                    showStandardNotification(ALARM_CHANNEL, "Missed Dose Alert!", body, data["alarm_id"])
                }
            }
            "alarm_snoozed", "alarm_dismissed", "task_completed" -> {
                if (!matchesOptionalTarget(data["target_user_id"] ?: data["receiver_id"], type)) return
                if (remoteMessage.notification == null && !isForeground()) {
                    val title = data["title"]?.trim()?.takeIf { it.isNotEmpty() } ?: "Medication Update"
                    val body = data["body"]?.trim()?.takeIf { it.isNotEmpty() } ?: "Dose status updated"
                    showStandardNotification("update_channel", title, body, data["alarm_id"])
                }
            }
            "sync_geofence" -> {
                val geofenceId = data["geofence_id"] ?: return
                val receiverId = data["receiver_id"] ?: GeofencePrefs.getAuthUserId(this) ?: return
                if (!matchesActiveUser(receiverId, "sync_geofence")) return
                val lat = data["latitude"]?.toDoubleOrNull() ?: return
                val lng = data["longitude"]?.toDoubleOrNull() ?: return
                val radius = data["radius"]?.toFloatOrNull() ?: return
                val updatedAtMs = data["updated_at_ms"]?.toLongOrNull() ?: System.currentTimeMillis()
                val caregiverId = data["caregiver_id"]

                GeofenceManager.registerOrUpdate(
                    context = this,
                    geofenceId = geofenceId,
                    receiverId = receiverId,
                    latitude = lat,
                    longitude = lng,
                    radiusMeters = radius,
                    updatedAtMs = updatedAtMs,
                    caregiverId = caregiverId
                )
            }
            "remove_geofence" -> {
                if (!matchesActiveUser(data["receiver_id"], "remove_geofence")) return
                GeofenceManager.remove(this)
            }
            "sos" -> {
                if (!matchesOptionalTarget(data["target_user_id"] ?: data["receiver_id"], "sos")) return
                val sosAlertId = data["sos_alert_id"]?.trim()?.takeIf { it.isNotEmpty() }
                if (sosAlertId != null && AlarmScheduler.getPendingHandledSosIds(this).contains(sosAlertId)) {
                    Log.i("FCM_DEBUG", "Ignoring duplicate/delayed sos push for already-handled alert")
                    return
                }
                val sosTitle = data["title"]?.trim()?.takeIf { it.isNotEmpty() }
                    ?: "EMERGENCY ALERT"
                val receiverName = data["receiver_name"]?.trim()?.takeIf { it.isNotEmpty() }
                val sosBody = data["body"]?.trim()?.takeIf { it.isNotEmpty() }
                triggerUrgentSosAlarm(
                    title = sosTitle,
                    body = sosBody,
                    receiverName = receiverName,
                    sosAlertId = sosAlertId
                )
            }
            "chat" -> {
                if (!matchesOptionalTarget(data["target_user_id"], "chat")) return
                if (remoteMessage.notification == null && !isForeground()) {
                    val senderName = data["sender_name"]?.trim()?.takeIf { it.isNotEmpty() }
                        ?: data["title"]?.trim()?.takeIf { it.isNotEmpty() }
                        ?: "New Message"
                    val messageText = data["message"]?.trim()?.takeIf { it.isNotEmpty() }
                        ?: data["body"]?.trim()?.takeIf { it.isNotEmpty() }
                        ?: "You received a chat message"
                    showStandardNotification("chat_channel", senderName, messageText, data["chat_id"])
                }
            }
            "mood_update", "location_alert", "event_update" -> {
                if (!matchesOptionalTarget(data["target_user_id"], type)) return
                if (remoteMessage.notification == null && !isForeground()) {
                    val title = data["title"]?.trim()?.takeIf { it.isNotEmpty() } ?: "Update"
                    val body = data["body"]?.trim()?.takeIf { it.isNotEmpty() } ?: "Update detected"
                    showStandardNotification("update_channel", title, body, null)
                }
            }
            "task", "task_added", "task_deleted", "event", "event_added", "event_deleted", "app_opened", "general" -> {
                if (!matchesOptionalTarget(data["target_user_id"], type)) return
                if (remoteMessage.notification == null && !isForeground()) {
                    val title = data["title"]?.trim()?.takeIf { it.isNotEmpty() } ?: "ElderCare"
                    val body = data["body"]?.trim()?.takeIf { it.isNotEmpty() } ?: "You have a new notification"
                    showStandardNotification("default_channel", title, body, data["task_id"] ?: data["event_id"])
                }
            }
        }
    }

    /**
     * Strict guard for receiver-scoped commands (`sync_schedules`, `schedule_alarm`,
     * `cancel_alarm`, `alarm_trigger`, `sync_geofence`, `remove_geofence`).
     * Fails closed when either targetReceiverId or active signed-in user is missing.
     */
    private fun matchesActiveUser(targetReceiverId: String?, cmd: String): Boolean {
        val activeUserId = GeofencePrefs.getAuthUserId(this)
        if (!matchesActiveUserPure(targetReceiverId, activeUserId)) {
            Log.w("FCM_DEBUG", "Ignoring $cmd: missing or mismatched active user context")
            return false
        }
        return true
    }

    /**
     * Guard for user-facing alerts/notifications (`sos`, `alarm_missed`, `chat`, etc.).
     * Always requires an active signed-in user so logged-out devices never leak alerts,
     * and enforces target matching whenever `target_user_id` / `receiver_id` is present
     * (compatible with legacy live `send-fcm` payloads that omit `target_user_id`).
     */
    private fun matchesOptionalTarget(targetUserId: String?, cmd: String): Boolean {
        val activeUserId = GeofencePrefs.getAuthUserId(this)
        if (activeUserId.isNullOrBlank()) {
            Log.w("FCM_DEBUG", "Ignoring $cmd: no active signed-in user context")
            return false
        }
        if (!targetUserId.isNullOrBlank() && targetUserId != activeUserId) {
            Log.w("FCM_DEBUG", "Ignoring $cmd for non-active user")
            return false
        }
        return true
    }

    private fun isForeground(): Boolean = isAppForeground(this)

    private fun showFullScreenAlarm(
        alarmId: String,
        title: String,
        dosage: String?,
        instructions: String?,
        isSOS: Boolean,
        customBody: String? = null,
        sosAlertId: String? = null,
        receiverName: String? = null
    ) {
        val safeTitle = if (title.isNotBlank()) title.trim() else (if (isSOS) "EMERGENCY ALERT" else "Medicine Reminder")
        val notifId = AlarmScheduler.requestCodeFor("fcm_fs_notif", alarmId)

        val intent = Intent(this, AlarmActivity::class.java).apply {
            putExtra("alarm_id", alarmId)
            putExtra("root_task_id", AlarmScheduler.rootAlarmId(alarmId))
            putExtra("alarm_title", safeTitle)
            putExtra("dosage", dosage)
            putExtra("instructions", instructions)
            putExtra("is_sos", isSOS)
            putExtra("sos_alert_id", sosAlertId)
            putExtra("sos_body", customBody)
            putExtra("receiver_name", receiverName)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }

        val pendingIntent = PendingIntent.getActivity(
            this,
            AlarmScheduler.requestCodeFor("fcm_fs_tap", alarmId),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val body = if (isSOS) {
            customBody?.trim()?.takeIf { it.isNotEmpty() } ?: "EMERGENCY - Tap to Respond"
        } else {
            dosage ?: instructions ?: "Time for your task"
        }
        val builder = NotificationCompat.Builder(this, ALARM_CHANNEL)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(safeTitle)
            .setContentText(body)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setFullScreenIntent(pendingIntent, true)
            .setOngoing(true)
            .setAutoCancel(false)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)

        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(notifId, builder.build())
    }

    private fun showStandardNotification(channelId: String, title: String, body: String, extraId: String?) {
        val trimmedTitle = title.trim()
        val trimmedBody = body.trim()
        if (trimmedTitle.isEmpty() && trimmedBody.isEmpty()) return

        val safeTitle = trimmedTitle.ifEmpty { "ElderCare" }
        val safeBody = trimmedBody.ifEmpty { "You have a new notification" }
        val stableKey = "${channelId}:${extraId ?: ""}:$safeTitle:$safeBody"
        val notifId = AlarmScheduler.requestCodeFor("std_notif", stableKey)

        val intent = Intent(this, MainActivity::class.java).apply {
            putExtra("extra_id", extraId)
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }

        val pendingIntent = PendingIntent.getActivity(
            this,
            AlarmScheduler.requestCodeFor("std_tap", stableKey),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(this, channelId)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(safeTitle)
            .setContentText(safeBody)
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setContentIntent(pendingIntent)

        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(notifId, builder.build())
    }

    private fun triggerUrgentSosAlarm(
        title: String,
        body: String? = null,
        receiverName: String? = null,
        sosAlertId: String? = null
    ) {
        if (isForeground() && MainActivity.isForegroundSosActive) {
            Log.i("FCM_DEBUG", "Foreground SOS dialog/siren already active; posting silent notification only.")
            AlarmService.postSilentSosNotification(
                this,
                ActiveAlarmItem(
                    alarmId = "SOS",
                    rootTaskId = "SOS",
                    title = title,
                    dosage = null,
                    instructions = null,
                    scheduledForMs = System.currentTimeMillis(),
                    snoozeCount = 0,
                    maxSnoozes = 0,
                    snoozeMinutes = 0,
                    isSOS = true,
                    sosAlertId = sosAlertId,
                    sosBody = body,
                    receiverName = receiverName
                )
            )
            return
        }

        val serviceIntent = Intent(this, AlarmService::class.java).apply {
            putExtra("alarm_id", "SOS")
            putExtra("root_task_id", "SOS")
            putExtra("alarm_title", title)
            putExtra("sos_body", body)
            putExtra("receiver_name", receiverName)
            putExtra("sos_alert_id", sosAlertId)
            putExtra("is_sos", true)
        }
        try {
            ContextCompat.startForegroundService(this, serviceIntent)
        } catch (e: Exception) {
            Log.w("FCM_DEBUG", "AlarmService FGS start failed for SOS; falling back", e)
            showFullScreenAlarm(
                alarmId = "SOS",
                title = title,
                dosage = null,
                instructions = null,
                isSOS = true,
                customBody = body,
                sosAlertId = sosAlertId,
                receiverName = receiverName
            )
        }
    }

    override fun onNewToken(token: String) {
        super.onNewToken(token)
        Log.d("FCM_DEBUG", "New FCM token received")
        val appContext = applicationContext
        GeofencePrefs.savePendingFcmToken(appContext, token)

        tokenSyncExecutor.execute {
            syncRefreshedTokenToSupabase(appContext, token)
        }
    }

    private fun syncRefreshedTokenToSupabase(
        context: Context,
        token: String
    ) {
        val deviceId = GeofencePrefs.getDeviceId(context)
        val body = JSONObject().put("fcm_token", token).toString()

        val (_, codeOpt) = NativeAuthTokenManager.executeWith401Retry(
            context = context,
            statusOf = { it }
        ) { auth ->
            val guardedUrl = buildFcmTokenPatchUrl(auth.supabaseUrl, auth.userId, deviceId)
            val (code, errorBody) = executeTokenPatch(guardedUrl, auth, body)
            if (code in 200..299) {
                return@executeWith401Retry code
            }

            // Backward-compatible fallback ONLY when the active_device_id column has not
            // been deployed to the live DB yet (PGRST204 / 42703).
            if (!deviceId.isNullOrBlank() &&
                code == 400 &&
                (errorBody.contains("active_device_id") &&
                    (errorBody.contains("42703") || errorBody.contains("PGRST204") || errorBody.contains("does not exist")))
            ) {
                val legacyUrl = buildFcmTokenPatchUrl(auth.supabaseUrl, auth.userId, null)
                val (legacyCode, _) = executeTokenPatch(legacyUrl, auth, body)
                return@executeWith401Retry legacyCode
            }

            if (code != HttpURLConnection.HTTP_UNAUTHORIZED) {
                Log.w("FCM_DEBUG", "FCM token sync returned HTTP $code; kept pending")
            }
            code
        }

        if (codeOpt != null && codeOpt in 200..299) {
            GeofencePrefs.clearPendingFcmToken(context, token)
        }
    }

    private fun executeTokenPatch(
        targetUrl: String,
        auth: SupabaseAuthContext,
        body: String
    ): Pair<Int, String> {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(targetUrl).openConnection() as HttpURLConnection).apply {
                requestMethod = "PATCH"
                connectTimeout = 5_000
                readTimeout = 5_000
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("apikey", auth.supabaseAnonKey)
                setRequestProperty("Authorization", "Bearer ${auth.accessToken}")
                setRequestProperty("Prefer", "return=minimal")
                doOutput = true
                OutputStreamWriter(outputStream, Charsets.UTF_8).use { it.write(body) }
            }
            val code = conn.responseCode
            val errBody = if (code == 400) {
                try {
                    conn.errorStream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() } ?: ""
                } catch (_: Exception) {
                    ""
                }
            } else {
                if (code !in 200..299) {
                    NativeAuthTokenManager.drainErrorStream(conn)
                }
                ""
            }
            Pair(code, errBody)
        } catch (e: Exception) {
            Log.w("FCM_DEBUG", "Exception syncing refreshed FCM token (${e.javaClass.simpleName}); kept pending")
            Pair(-1, "")
        } finally {
            conn?.disconnect()
        }
    }

    companion object {
        const val ALARM_CHANNEL = "alarm_channel_v2"
        val LEGACY_CHANNEL_IDS = listOf(
            "alarm_channel",
            "missed_alarm_channel",
            "alarm_silent_channel"
        )

        /**
         * Builds the Supabase PostgREST PATCH URL for updating `users.fcm_token`.
         * Appends `active_device_id=eq.<deviceId>` when available so a superseded
         * device cannot overwrite the active device's push token.
         */
        internal fun buildFcmTokenPatchUrl(
            supabaseUrl: String,
            userId: String,
            deviceId: String?
        ): String {
            val encodedUid = NativeAuthTokenManager.encodeQueryValue(userId)
            val base = "${supabaseUrl.trimEnd('/')}/rest/v1/users?id=eq.$encodedUid"
            val trimmedDevice = deviceId?.trim()
            return if (!trimmedDevice.isNullOrEmpty()) {
                "$base&active_device_id=eq.${NativeAuthTokenManager.encodeQueryValue(trimmedDevice)}"
            } else {
                base
            }
        }
        private const val SYNC_DEDUP_WINDOW_MS = 10_000L
        private const val MAX_DEDUP_ENTRIES = 50
        private val tokenSyncExecutor = Executors.newSingleThreadExecutor()
        private val dedupLock = Any()

        private val scheduledVersions = object : LinkedHashMap<String, Pair<Long, Long>>(MAX_DEDUP_ENTRIES, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Pair<Long, Long>>?): Boolean =
                size > MAX_DEDUP_ENTRIES
        }
        private val recentSyncKeys = object : LinkedHashMap<String, Long>(MAX_DEDUP_ENTRIES, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Long>?): Boolean =
                size > MAX_DEDUP_ENTRIES
        }

        @JvmStatic
        internal fun matchesActiveUserPure(targetReceiverId: String?, activeUserId: String?): Boolean {
            if (activeUserId.isNullOrBlank()) return false
            if (targetReceiverId.isNullOrBlank()) return false
            return targetReceiverId == activeUserId
        }

        @JvmStatic
        fun isAppForeground(context: Context): Boolean {
            if (MainActivity.isAppInForeground) return true
            return try {
                val am = context.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager ?: return false
                val processes = am.runningAppProcesses ?: return false
                val pkg = context.packageName
                processes.any {
                    it.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND &&
                        it.processName == pkg
                }
            } catch (_: Exception) {
                false
            }
        }

        @JvmStatic
        fun clearDedupState() {
            synchronized(dedupLock) {
                scheduledVersions.clear()
                recentSyncKeys.clear()
            }
        }

        internal fun recordScheduledVersion(alarmId: String, updatedAtMs: Long?) {
            val rootId = AlarmScheduler.rootAlarmId(alarmId)
            val now = System.currentTimeMillis()
            synchronized(dedupLock) {
                scheduledVersions[rootId] = (updatedAtMs ?: 0L) to now
            }
        }

        internal fun shouldSkipRedundantSync(
            taskId: String,
            updatedAtMs: Long,
            minVersion: Long,
            nowMs: Long = System.currentTimeMillis()
        ): Boolean {
            synchronized(dedupLock) {
                if (taskId.isNotBlank()) {
                    val entry = scheduledVersions[taskId]
                    if (entry != null) {
                        val (verMs, atMs) = entry
                        val withinWindow = (nowMs - atMs) in 0..SYNC_DEDUP_WINDOW_MS
                        val versionMatches = minVersion > 0L && verMs >= minVersion
                        if (withinWindow || versionMatches) return true
                    }
                }
                val key = "$taskId:${if (minVersion > 0L) minVersion else updatedAtMs}"
                val prevAt = recentSyncKeys[key]
                if (prevAt != null && (nowMs - prevAt) in 0..SYNC_DEDUP_WINDOW_MS) {
                    return true
                }
                recentSyncKeys[key] = nowMs
                return false
            }
        }

        /**
         * Creates all Android 8+ notification channels used by native FCM, AlarmService,
         * and Flutter local notifications. Safe to call repeatedly.
         */
        fun ensureNotificationChannels(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(NotificationManager::class.java) ?: return

            val alarmChannel = NotificationChannel(
                ALARM_CHANNEL,
                "Alarms",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Urgent medication alarms and SOS alerts"
                enableVibration(true)
                setBypassDnd(true)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                setSound(
                    Settings.System.DEFAULT_ALARM_ALERT_URI,
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
            }
            val alarmSilentChannel = NotificationChannel(
                AlarmService.ALARM_SILENT_CHANNEL,
                "Active Alarm Ringing",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Ongoing notification while an alarm or SOS is ringing"
                enableVibration(true)
                setSound(null, null)
                setBypassDnd(true)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            val missedChannel = NotificationChannel(
                AlarmService.MISSED_CHANNEL,
                "Missed Medication Alerts",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Follow-up alerts for unanswered medication reminders"
                enableVibration(true)
                setBypassDnd(true)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                setSound(
                    Settings.System.DEFAULT_ALARM_ALERT_URI,
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
            }
            val chatChannel = NotificationChannel(
                "chat_channel",
                "Chat Messages",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Messages between caregivers and care receivers"
                enableVibration(true)
            }
            val updateChannel = NotificationChannel(
                "update_channel",
                "Receiver Updates",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Location, mood, and medication status updates"
                enableVibration(true)
            }
            val defaultChannel = NotificationChannel(
                "default_channel",
                "General Notifications",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "General task and event notifications"
                enableVibration(true)
            }

            manager.createNotificationChannels(
                listOf(
                    alarmChannel,
                    alarmSilentChannel,
                    missedChannel,
                    chatChannel,
                    updateChannel,
                    defaultChannel
                )
            )
            // Remove obsolete v1 alarm channels so in-place upgraders don't see
            // duplicate entries or deliver notifications to old non-bypassDnd channels.
            for (legacyId in LEGACY_CHANNEL_IDS) {
                try {
                    manager.deleteNotificationChannel(legacyId)
                } catch (_: Exception) {
                    // Best-effort cleanup; safe no-op if missing.
                }
            }
        }
    }
}
