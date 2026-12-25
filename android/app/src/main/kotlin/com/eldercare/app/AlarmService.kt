package com.eldercare.app

import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.*
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import java.util.ArrayDeque

data class ActiveAlarmItem(
    val alarmId: String,
    val rootTaskId: String,
    val title: String,
    val dosage: String?,
    val instructions: String?,
    val scheduledForMs: Long,
    val snoozeCount: Int,
    val maxSnoozes: Int,
    val snoozeMinutes: Int,
    val isSOS: Boolean,
    val sosAlertId: String? = null,
    val sosBody: String? = null,
    val receiverName: String? = null
)

/**
 * Foreground service handling ordered multi-alarm ringing, vibration,
 * phone-call-safe volume, DND-aware vibration attributes, bounded wake lock,
 * and persistent Missed Dose escalation when unanswered after 2 minutes.
 */
class AlarmService : Service() {
    private var mediaPlayer: MediaPlayer? = null
    private var vibrator: Vibrator? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var audioManager: AudioManager? = null
    private var audioFocusRequest: AudioFocusRequest? = null

    private var activeAlarm: ActiveAlarmItem? = null
    private val pendingQueue = ArrayDeque<ActiveAlarmItem>()
    private val mainHandler = Handler(Looper.getMainLooper())

    private val autoStopRunnable = Runnable {
        val current = activeAlarm ?: return@Runnable
        Log.i(TAG, "Max ringing duration reached for ${current.alarmId}; marking missed.")
        handleUnansweredTimeout(current)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null) {
            Log.w(TAG, "Received null intent; stopping safely.")
            if (activeAlarm == null && pendingQueue.isEmpty()) {
                enterMinimalForegroundThenStop()
            }
            return START_NOT_STICKY
        }

        val action = intent.action
        val rawAlarmId = intent.getStringExtra("alarm_id")?.trim()

        if (action == ACTION_STOP_ALL) {
            Log.d(TAG, "Stopping all active and queued alarms")
            stopAllAndService()
            return START_NOT_STICKY
        }

        if (action == ACTION_STOP_ALARM) {
            handleStopRequest(rawAlarmId)
            return START_NOT_STICKY
        }

        if (rawAlarmId.isNullOrEmpty()) {
            Log.w(TAG, "Received alarm start without valid alarm_id; ignoring.")
            if (activeAlarm == null) {
                enterMinimalForegroundThenStop()
            }
            return START_NOT_STICKY
        }

        val isSOS = intent.getBooleanExtra("is_sos", false)
        val rootTaskId = intent.getStringExtra("root_task_id")?.trim()?.takeIf { it.isNotEmpty() }
            ?: AlarmScheduler.rootAlarmId(rawAlarmId)
        val title = intent.getStringExtra("alarm_title")?.trim()?.takeIf { it.isNotEmpty() }
            ?: if (isSOS) "EMERGENCY ALERT" else "Task Reminder"
        val dosage = intent.getStringExtra("dosage")?.takeIf { it.isNotBlank() && it != "null" }
        val instructions = intent.getStringExtra("instructions")?.takeIf { it.isNotBlank() && it != "null" }
        val scheduledForMs = intent.getLongExtra("scheduled_for_ms", System.currentTimeMillis())
        val snoozeCount = intent.getIntExtra("snooze_count", 0).coerceAtLeast(0)
        val maxSnoozes = intent.getIntExtra("max_snoozes", AlarmScheduler.DEFAULT_MAX_SNOOZES).coerceIn(0, 10)
        val snoozeMinutes = intent.getIntExtra("snooze_minutes", AlarmScheduler.DEFAULT_SNOOZE_MINUTES).coerceIn(1, 60)
        val sosAlertId = intent.getStringExtra("sos_alert_id")?.trim()?.takeIf { it.isNotEmpty() && it != "null" }
        val sosBody = intent.getStringExtra("sos_body")?.trim()?.takeIf { it.isNotEmpty() && it != "null" }
        val receiverName = intent.getStringExtra("receiver_name")?.trim()?.takeIf { it.isNotEmpty() && it != "null" }

        val incoming = ActiveAlarmItem(
            alarmId = rawAlarmId,
            rootTaskId = rootTaskId,
            title = AlarmScheduler.stripSnoozePrefix(title),
            dosage = dosage,
            instructions = instructions,
            scheduledForMs = scheduledForMs,
            snoozeCount = snoozeCount,
            maxSnoozes = maxSnoozes,
            snoozeMinutes = snoozeMinutes,
            isSOS = isSOS,
            sosAlertId = sosAlertId,
            sosBody = sosBody,
            receiverName = receiverName
        )

        if (isSOS && MyFirebaseMessagingService.isAppForeground(this) && MainActivity.isForegroundSosActive) {
            Log.i(TAG, "Foreground SOS alert already active; posting silent notification without competing siren.")
            postSilentSosNotification(this, incoming)
            if (activeAlarm == null && pendingQueue.isEmpty()) {
                enterMinimalForegroundThenStop()
            }
            return START_NOT_STICKY
        }

        val current = activeAlarm
        if (current != null) {
            // Dedup exact same active alarm.
            if (current.alarmId == incoming.alarmId ||
                (!isSOS && current.rootTaskId == incoming.rootTaskId &&
                    AlarmScheduler.occurrenceKey(current.rootTaskId, current.scheduledForMs) ==
                    AlarmScheduler.occurrenceKey(incoming.rootTaskId, incoming.scheduledForMs))
            ) {
                Log.d(TAG, "Alarm ${incoming.alarmId} is already ringing; ignoring duplicate.")
                return START_NOT_STICKY
            }

            if (isSOS && !current.isSOS) {
                // Preempt non-SOS alarm with urgent SOS, pushing medicine alarm back to queue head.
                pendingQueue.addFirst(current)
                postQueuedNotification(current)
                Log.i(TAG, "SOS preempting ${current.alarmId}; pushed back to queue head.")
                startItem(incoming, isPreempt = true)
            } else {
                // Avoid duplicate queue entries for the same (rootTaskId, scheduledForMs) occurrence.
                val alreadyQueued = pendingQueue.any { existing ->
                    shouldDeduplicateQueued(existing, incoming)
                }
                if (!alreadyQueued) {
                    pendingQueue.addLast(incoming)
                    postQueuedNotification(incoming)
                    Log.i(TAG, "Queued same-minute alarm ${incoming.alarmId} behind ${current.alarmId} (queue=${pendingQueue.size})")
                }
            }
            return START_NOT_STICKY
        }

        startItem(incoming, isPreempt = false)
        return START_NOT_STICKY
    }

    /**
     * Satisfies Android 8+ startForegroundService() contract on early-exit paths
     * so the OS never throws ForegroundServiceDidNotStartInTimeException.
     */
    private fun enterMinimalForegroundThenStop() {
        try {
            ensureChannels()
            val placeholder = NotificationCompat.Builder(this, ALARM_SILENT_CHANNEL)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle("ElderCare")
                .setContentText("Checking alert status")
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setSilent(true)
                .build()
            startForegroundCompat(TRANSIENT_NOTIF_ID, placeholder)
        } catch (e: Exception) {
            Log.w(TAG, "Transient startForeground skipped (${e.javaClass.simpleName})")
        } finally {
            try {
                ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            } catch (_: Exception) {}
            stopSelf()
        }
    }

    private fun startForegroundCompat(notifId: Int, notification: Notification): Boolean {
        return try {
            val fgsType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            } else {
                0
            }
            ServiceCompat.startForeground(this, notifId, notification, fgsType)
            true
        } catch (e: Exception) {
            Log.e(TAG, "startForeground failed (${e.javaClass.simpleName})", e)
            false
        }
    }

    private fun startItem(item: ActiveAlarmItem, isPreempt: Boolean) {
        activeAlarm = item
        activeAlarmId = item.alarmId
        activeIsSos = item.isSOS
        val notifId = notificationIdFor(item.alarmId)

        Log.d(TAG, "Starting alarm ${item.alarmId} (root=${item.rootTaskId}, isSOS=${item.isSOS})")

        // Enter foreground immediately before audio/vibration setup.
        // Guard against Android 14+ ForegroundServiceStartNotAllowedException / SecurityException.
        val notification = buildRingingNotification(this, item, notifId)
        if (!startForegroundCompat(notifId, notification)) {
            // Post notification fallback so the alarm is never silently dropped.
            try {
                val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                nm?.notify(notifId, notification)
            } catch (_: Exception) {}
            activeAlarm = null
            activeAlarmId = null
            activeIsSos = false
            stopSelf()
            return
        }

        acquireWakeLock()
        startAlarmMediaAndVibration(item.isSOS)
        scheduleAutoStop()

        // Notify AlarmActivity (if already open via singleInstance) to bind this alarm.
        broadcastAlarmUpdated(item)
    }

    private fun handleStopRequest(requestedAlarmId: String?) {
        val current = activeAlarm
        if (current != null && (requestedAlarmId.isNullOrEmpty() ||
                current.alarmId == requestedAlarmId ||
                current.rootTaskId == AlarmScheduler.rootAlarmId(requestedAlarmId))
        ) {
            val finishedNotifId = notificationIdFor(current.alarmId)
            mainHandler.removeCallbacks(autoStopRunnable)
            stopMediaAndVibration()
            cancelNotification(finishedNotifId)
            cancelNotification(AlarmScheduler.requestCodeFor("missed_notif", current.rootTaskId))
            activeAlarm = null
            activeAlarmId = null
            activeIsSos = false
            advanceQueueOrStop()
            return
        }

        // Stop may target a queued alarm instead of the currently ringing one.
        if (!requestedAlarmId.isNullOrEmpty()) {
            val rootReq = AlarmScheduler.rootAlarmId(requestedAlarmId)
            val iter = pendingQueue.iterator()
            while (iter.hasNext()) {
                val q = iter.next()
                if (q.alarmId == requestedAlarmId || q.rootTaskId == rootReq) {
                    iter.remove()
                    cancelNotification(notificationIdFor(q.alarmId))
                }
            }
            cancelNotification(AlarmScheduler.requestCodeFor("missed_notif", rootReq))
        }

        if (activeAlarm == null && pendingQueue.isEmpty()) {
            stopAllAndService()
        }
    }

    private fun handleUnansweredTimeout(timedOut: ActiveAlarmItem) {
        stopMediaAndVibration()
        cancelNotification(notificationIdFor(timedOut.alarmId))
        activeAlarm = null
        activeAlarmId = null
        activeIsSos = false

        if (!timedOut.isSOS) {
            // Persist `missed` in durable outbox and alert caregiver immediately.
            AlarmScheduler.enqueueDoseEvent(
                context = this,
                alarmId = timedOut.alarmId,
                rootTaskId = timedOut.rootTaskId,
                title = timedOut.title,
                scheduledForMs = timedOut.scheduledForMs,
                action = "missed",
                actedAtMs = System.currentTimeMillis(),
                snoozeCount = timedOut.snoozeCount
            )
            AlarmSyncHelper.flushOutboxAsync(this)
            showPersistentMissedNotification(timedOut)
        } else {
            showPersistentMissedNotification(timedOut)
        }

        advanceQueueOrStop()
    }

    private fun advanceQueueOrStop() {
        val next = pendingQueue.pollFirst()
        if (next != null) {
            Log.i(TAG, "Advancing queue to alarm ${next.alarmId} (${pendingQueue.size} remaining)")
            startItem(next, isPreempt = true)
        } else {
            releaseWakeLock()
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            sendBroadcast(Intent(ACTION_DISMISS_ACTIVITY).setPackage(packageName))
            stopSelf()
        }
    }

    private fun stopAllAndService() {
        mainHandler.removeCallbacks(autoStopRunnable)
        val currentId = activeAlarm?.alarmId
        activeAlarm = null
        activeAlarmId = null
        activeIsSos = false
        val queuedIds = pendingQueue.map { it.alarmId }
        pendingQueue.clear()

        try {
            stopMediaAndVibration()
        } finally {
            releaseWakeLock()
        }

        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        currentId?.let { cancelNotification(notificationIdFor(it)) }
        queuedIds.forEach { cancelNotification(notificationIdFor(it)) }
        sendBroadcast(Intent(ACTION_DISMISS_ACTIVITY).setPackage(packageName))
        stopSelf()
    }

    private fun notificationIdFor(alarmId: String): Int =
        AlarmScheduler.requestCodeFor("alarm_service_notif", alarmId)

    private fun ensureChannels() {
        MyFirebaseMessagingService.ensureNotificationChannels(this)
    }

    private fun postQueuedNotification(item: ActiveAlarmItem) {
        val notifId = notificationIdFor(item.alarmId)
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(notifId, buildRingingNotification(this, item, notifId))
    }

    private fun showPersistentMissedNotification(item: ActiveAlarmItem) {
        ensureChannels()
        val notifId = AlarmScheduler.requestCodeFor("missed_notif", item.rootTaskId)
        val openIntent = Intent(this, MainActivity::class.java).apply {
            putExtra("alarm_id", item.rootTaskId)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val openPi = PendingIntent.getActivity(
            this,
            AlarmScheduler.requestCodeFor("missed_open", item.rootTaskId),
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val body = buildString {
            if (item.isSOS) {
                append(item.sosBody?.takeIf { it.isNotBlank() } ?: "EMERGENCY ALERT - unanswered.")
            } else {
                append(item.title)
                if (!item.dosage.isNullOrBlank()) append(" • ${item.dosage}")
                append(" — unanswered. Tap TAKE NOW if you took it.")
            }
        }

        val builder = NotificationCompat.Builder(this, MISSED_CHANNEL)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(if (item.isSOS) "Missed ${item.title}" else "Missed Reminder: ${item.title}")
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setAutoCancel(false)
            .setOngoing(false)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setContentIntent(openPi)

        if (!item.isSOS) {
            val takenIntent = Intent(this, AlarmReceiver::class.java).apply {
                action = AlarmReceiver.ACTION_MARK_TAKEN
                putExtra("alarm_id", item.alarmId)
                putExtra("root_task_id", item.rootTaskId)
                putExtra("alarm_title", item.title)
                putExtra("scheduled_for_ms", item.scheduledForMs)
                putExtra("snooze_count", item.snoozeCount)
            }
            val takenPi = PendingIntent.getBroadcast(
                this,
                AlarmScheduler.requestCodeFor("missed_taken", item.rootTaskId),
                takenIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            builder.addAction(android.R.drawable.checkbox_on_background, "TAKE NOW", takenPi)
        } else {
            val dismissIntent = Intent(this, AlarmReceiver::class.java).apply {
                action = AlarmReceiver.ACTION_DISMISS_SOS
                putExtra("alarm_id", item.alarmId)
                if (!item.sosAlertId.isNullOrBlank()) {
                    putExtra("sos_alert_id", item.sosAlertId)
                }
            }
            val dismissPi = PendingIntent.getBroadcast(
                this,
                AlarmScheduler.requestCodeFor("missed_sos_dismiss", item.alarmId),
                dismissIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            builder.addAction(android.R.drawable.ic_menu_close_clear_cancel, "DISMISS", dismissPi)
        }

        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(notifId, builder.build())
    }

    private fun broadcastAlarmUpdated(item: ActiveAlarmItem) {
        val updateIntent = Intent(ACTION_ALARM_UPDATED).apply {
            setPackage(packageName)
            putExtra("alarm_id", item.alarmId)
            putExtra("root_task_id", item.rootTaskId)
            putExtra("alarm_title", item.title)
            putExtra("dosage", item.dosage)
            putExtra("instructions", item.instructions)
            putExtra("scheduled_for_ms", item.scheduledForMs)
            putExtra("snooze_count", item.snoozeCount)
            putExtra("max_snoozes", item.maxSnoozes)
            putExtra("snooze_minutes", item.snoozeMinutes)
            putExtra("is_sos", item.isSOS)
            putExtra("sos_alert_id", item.sosAlertId)
            putExtra("sos_body", item.sosBody)
            putExtra("receiver_name", item.receiverName)
        }
        sendBroadcast(updateIntent)
    }

    private fun acquireWakeLock() {
        releaseWakeLock()
        val powerManager = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
        val lock = powerManager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKE_LOCK_TAG).apply {
            setReferenceCounted(false)
        }
        try {
            lock.acquire(MAX_WAKE_LOCK_MS)
            wakeLock = lock
        } catch (e: Exception) {
            Log.e(TAG, "Failed to acquire wake lock", e)
            wakeLock = null
        }
    }

    private fun releaseWakeLock() {
        val lock = wakeLock
        wakeLock = null
        if (lock != null) {
            try {
                if (lock.isHeld) lock.release()
            } catch (e: Exception) {
                Log.w(TAG, "Error releasing wake lock", e)
            }
        }
    }

    private fun scheduleAutoStop() {
        mainHandler.removeCallbacks(autoStopRunnable)
        mainHandler.postDelayed(autoStopRunnable, MAX_RING_DURATION_MS)
    }

    private fun requestAlarmAudioFocus(am: AudioManager): Boolean {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_ALARM)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build()
                    )
                    .setOnAudioFocusChangeListener { /* keep ringing for safety */ }
                    .build()
                audioFocusRequest = req
                am.requestAudioFocus(req) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            } else {
                @Suppress("DEPRECATION")
                am.requestAudioFocus(
                    null,
                    AudioManager.STREAM_ALARM,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK
                ) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            }
        } catch (e: Exception) {
            Log.w(TAG, "Audio focus request failed", e)
            false
        }
    }

    private fun abandonAlarmAudioFocus() {
        val am = audioManager ?: return
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                audioFocusRequest?.let { am.abandonAudioFocusRequest(it) }
                audioFocusRequest = null
            } else {
                @Suppress("DEPRECATION")
                am.abandonAudioFocus(null)
            }
        } catch (_: Exception) {}
    }

    private fun startAlarmMediaAndVibration(isSOS: Boolean) {
        try {
            stopMediaAndVibration()

            val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            audioManager = am
            val isInCall = am != null && (
                am.mode == AudioManager.MODE_IN_CALL ||
                    am.mode == AudioManager.MODE_IN_COMMUNICATION
                )
            if (am != null) {
                requestAlarmAudioFocus(am)
            }

            val fallbackUris = listOfNotNull(
                RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM),
                RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
                RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            ).distinct()

            startMediaPlayerWithFallback(fallbackUris, isInCall)

            startVibration(isSOS)
        } catch (e: Exception) {
            Log.e(TAG, "Error starting alarm sound/vibration; ensuring vibration fallback", e)
            val player = mediaPlayer
            mediaPlayer = null
            try { player?.release() } catch (_: Exception) {}
            try { startVibration(isSOS) } catch (_: Exception) {}
        }
    }

    private fun startMediaPlayerWithFallback(uris: List<android.net.Uri>, isInCall: Boolean, startIdx: Int = 0) {
        if (startIdx >= uris.size) {
            Log.w(TAG, "No playable alarm/ringtone/notification URI succeeded; relying on vibration.")
            return
        }
        val uri = uris[startIdx]
        try {
            mediaPlayer = MediaPlayer().apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ALARM)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build()
                )
                setDataSource(this@AlarmService, uri)
                isLooping = true
                if (isInCall) {
                    setVolume(0.25f, 0.25f)
                    Log.i(TAG, "Active phone call detected; reducing alarm volume to 25% + vibrating.")
                } else {
                    setVolume(1.0f, 1.0f)
                }
                setOnErrorListener { mp, what, extra ->
                    Log.e(TAG, "MediaPlayer error what=$what extra=$extra; trying fallback URI")
                    try { mp.release() } catch (_: Exception) {}
                    if (mediaPlayer === mp) mediaPlayer = null
                    mainHandler.post {
                        if (activeAlarm != null) {
                            startMediaPlayerWithFallback(uris, isInCall, startIdx + 1)
                        }
                    }
                    true
                }
                prepare()
                start()
            }
        } catch (e: Exception) {
            Log.w(TAG, "MediaPlayer failed for URI index=$startIdx; trying next fallback")
            try { mediaPlayer?.release() } catch (_: Exception) {}
            mediaPlayer = null
            startMediaPlayerWithFallback(uris, isInCall, startIdx + 1)
        }
    }

    private fun startVibration(isSOS: Boolean) {
        vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val vm = getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager
            vm.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
        }

        val pattern = if (isSOS) longArrayOf(0, 1000, 200) else longArrayOf(0, 500, 500)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val attrs = VibrationAttributes.Builder()
                .setUsage(VibrationAttributes.USAGE_ALARM)
                .build()
            vibrator?.vibrate(VibrationEffect.createWaveform(pattern, 0), attrs)
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            vibrator?.vibrate(VibrationEffect.createWaveform(pattern, 0))
        } else {
            @Suppress("DEPRECATION")
            vibrator?.vibrate(pattern, 0)
        }
    }

    private fun stopMediaAndVibration() {
        val player = mediaPlayer
        mediaPlayer = null
        if (player != null) {
            try {
                if (player.isPlaying) player.stop()
            } catch (e: Exception) {
                Log.w(TAG, "Error stopping MediaPlayer", e)
            } finally {
                try { player.release() } catch (_: Exception) {}
            }
        }

        try {
            vibrator?.cancel()
        } catch (e: Exception) {
            Log.w(TAG, "Error cancelling vibrator", e)
        }
        vibrator = null
        abandonAlarmAudioFocus()
    }

    private fun cancelNotification(notifId: Int) {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            nm?.cancel(notifId)
        } catch (e: Exception) {
            Log.w(TAG, "Error canceling notification $notifId", e)
        }
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(autoStopRunnable)
        activeAlarm = null
        activeAlarmId = null
        activeIsSos = false
        pendingQueue.clear()
        try {
            stopMediaAndVibration()
        } finally {
            releaseWakeLock()
        }
        Log.d(TAG, "AlarmService destroyed and resources released")
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        private const val TAG = "AlarmService"
        private const val WAKE_LOCK_TAG = "ElderCare:AlarmWakeLock"
        private const val TRANSIENT_NOTIF_ID = 990011
        const val ALARM_SILENT_CHANNEL = "alarm_silent_channel_v2"
        const val MISSED_CHANNEL = "missed_alarm_channel_v2"
        const val ACTION_DISMISS_ACTIVITY = "com.eldercare.app.DISMISS_ALARM_ACTIVITY"
        const val ACTION_ALARM_UPDATED = "com.eldercare.app.ALARM_UPDATED"
        const val ACTION_STOP_ALARM = "com.eldercare.app.STOP_ALARM"
        const val ACTION_STOP_ALL = "com.eldercare.app.STOP_ALL_ALARMS"
        const val MAX_RING_DURATION_MS = 2 * 60 * 1000L // 2 minutes max ring
        const val MAX_WAKE_LOCK_MS = MAX_RING_DURATION_MS + 15_000L

        @JvmStatic
        internal fun shouldDeduplicateQueued(
            existing: ActiveAlarmItem,
            incoming: ActiveAlarmItem
        ): Boolean {
            if (existing.alarmId == incoming.alarmId) {
                return existing.isSOS == incoming.isSOS &&
                    (incoming.isSOS ||
                        AlarmScheduler.occurrenceKey(existing.rootTaskId, existing.scheduledForMs) ==
                        AlarmScheduler.occurrenceKey(incoming.rootTaskId, incoming.scheduledForMs))
            }
            if (incoming.isSOS || existing.isSOS) return false
            return existing.rootTaskId == incoming.rootTaskId &&
                AlarmScheduler.occurrenceKey(existing.rootTaskId, existing.scheduledForMs) ==
                AlarmScheduler.occurrenceKey(incoming.rootTaskId, incoming.scheduledForMs)
        }

        @Volatile
        private var activeAlarmId: String? = null

        @Volatile
        private var activeIsSos: Boolean = false

        @JvmStatic
        fun isAlarmActive(alarmId: String? = null): Boolean {
            val current = activeAlarmId ?: return false
            if (alarmId.isNullOrBlank()) return true
            if (alarmId == "SOS") return activeIsSos || current == "SOS"
            return current == alarmId || AlarmScheduler.rootAlarmId(current) == AlarmScheduler.rootAlarmId(alarmId)
        }

        @JvmStatic
        fun buildRingingNotification(
            context: Context,
            item: ActiveAlarmItem,
            notifId: Int,
            includeFullScreenIntent: Boolean = true
        ): Notification {
            MyFirebaseMessagingService.ensureNotificationChannels(context)

            val fullScreenIntent = Intent(context, AlarmActivity::class.java).apply {
                putExtra("alarm_id", item.alarmId)
                putExtra("root_task_id", item.rootTaskId)
                putExtra("alarm_title", item.title)
                putExtra("dosage", item.dosage)
                putExtra("instructions", item.instructions)
                putExtra("scheduled_for_ms", item.scheduledForMs)
                putExtra("snooze_count", item.snoozeCount)
                putExtra("max_snoozes", item.maxSnoozes)
                putExtra("snooze_minutes", item.snoozeMinutes)
                putExtra("is_sos", item.isSOS)
                putExtra("sos_alert_id", item.sosAlertId)
                putExtra("sos_body", item.sosBody)
                putExtra("receiver_name", item.receiverName)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_USER_ACTION)
            }

            val fullScreenPendingIntent = PendingIntent.getActivity(
                context,
                notifId,
                fullScreenIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )

            val stopPendingIntent = if (item.isSOS) {
                val dismissIntent = Intent(context, AlarmReceiver::class.java).apply {
                    action = AlarmReceiver.ACTION_DISMISS_SOS
                    putExtra("alarm_id", item.alarmId)
                    if (!item.sosAlertId.isNullOrBlank()) {
                        putExtra("sos_alert_id", item.sosAlertId)
                    }
                }
                PendingIntent.getBroadcast(
                    context,
                    AlarmScheduler.requestCodeFor("alarm_stop_sos", item.alarmId),
                    dismissIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
            } else {
                val dismissMedIntent = Intent(context, AlarmReceiver::class.java).apply {
                    action = AlarmReceiver.ACTION_DISMISS_MED
                    putExtra("alarm_id", item.alarmId)
                    putExtra("root_task_id", item.rootTaskId)
                    putExtra("alarm_title", item.title)
                    putExtra("scheduled_for_ms", item.scheduledForMs)
                    putExtra("snooze_count", item.snoozeCount)
                }
                PendingIntent.getBroadcast(
                    context,
                    AlarmScheduler.requestCodeFor("alarm_stop", item.alarmId),
                    dismissMedIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
            }

            val contentTitle = if (item.isSOS) {
                val raw = item.title.trim()
                when {
                    raw.isEmpty() -> "EMERGENCY ALERT"
                    !item.receiverName.isNullOrBlank() &&
                        !raw.contains(item.receiverName, ignoreCase = true) ->
                        "$raw — ${item.receiverName}"
                    else -> raw
                }
            } else {
                item.title
            }

            val contentText = buildString {
                if (item.isSOS) {
                    val body = item.sosBody?.trim()
                    if (!body.isNullOrEmpty()) {
                        append(body)
                    } else if (!item.receiverName.isNullOrBlank()) {
                        append("${item.receiverName} triggered an SOS alert - Tap to Respond")
                    } else {
                        append("EMERGENCY ALERT - Tap to Respond")
                    }
                } else {
                    append(item.title)
                    if (!item.dosage.isNullOrBlank()) append(" • ${item.dosage}")
                    if (!item.instructions.isNullOrBlank()) append(" (${item.instructions})")
                }
            }

            val builder = NotificationCompat.Builder(context, ALARM_SILENT_CHANNEL)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(contentTitle)
                .setContentText(contentText)
                .setPriority(NotificationCompat.PRIORITY_MAX)
                .setCategory(NotificationCompat.CATEGORY_ALARM)
                .setContentIntent(fullScreenPendingIntent)
                .setOngoing(true)
                .setAutoCancel(false)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)

            if (item.isSOS) {
                builder.setStyle(NotificationCompat.BigTextStyle().bigText(contentText))
            }

            if (includeFullScreenIntent) {
                builder.setFullScreenIntent(fullScreenPendingIntent, true)
            }

            if (!item.isSOS) {
                val takenIntent = Intent(context, AlarmReceiver::class.java).apply {
                    action = AlarmReceiver.ACTION_MARK_TAKEN
                    putExtra("alarm_id", item.alarmId)
                    putExtra("root_task_id", item.rootTaskId)
                    putExtra("alarm_title", item.title)
                    putExtra("scheduled_for_ms", item.scheduledForMs)
                    putExtra("snooze_count", item.snoozeCount)
                }
                val takenPendingIntent = PendingIntent.getBroadcast(
                    context,
                    AlarmScheduler.requestCodeFor("alarm_taken_notif", item.alarmId),
                    takenIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
                builder.addAction(android.R.drawable.checkbox_on_background, "TAKE NOW", takenPendingIntent)
            }
            builder.addAction(android.R.drawable.ic_menu_close_clear_cancel, "DISMISS", stopPendingIntent)

            return builder.build()
        }

        @JvmStatic
        fun postSilentSosNotification(context: Context, item: ActiveAlarmItem) {
            val notifId = AlarmScheduler.requestCodeFor("alarm_service_notif", item.alarmId)
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            nm.notify(notifId, buildRingingNotification(context, item, notifId, includeFullScreenIntent = false))
        }
    }
}
