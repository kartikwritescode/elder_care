package com.example.elder_care

import android.app.*
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.*
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat

/**
 * Foreground service to handle alarm ringing and vibration.
 * Uses START_NOT_STICKY because alarms are independently scheduled and
 * persisted by [AlarmScheduler] + [AlarmBootReceiver].
 */
class AlarmService : Service() {
    private var mediaPlayer: MediaPlayer? = null
    private var vibrator: Vibrator? = null
    private var wakeLock: PowerManager.WakeLock? = null

    private var currentAlarmId: String? = null
    private var currentNotificationId: Int? = null
    private var isCurrentlySOS: Boolean = false
    private var isCurrentlyRinging: Boolean = false

    private val mainHandler = Handler(Looper.getMainLooper())
    private val autoStopRunnable = Runnable {
        Log.i(TAG, "Max ringing duration reached for $currentAlarmId; auto-stopping alarm.")
        stopAlarmAndService(currentNotificationId)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Never ring a phantom alarm on null intent (e.g., unexpected OS restart).
        if (intent == null) {
            Log.w(TAG, "Received null intent; stopping service safely.")
            stopAlarmAndService(currentNotificationId)
            return START_NOT_STICKY
        }

        val action = intent.action
        val alarmId = intent.getStringExtra("alarm_id")?.trim()

        if (action == ACTION_STOP_ALARM) {
            Log.d(TAG, "Stopping alarm service for ${alarmId ?: currentAlarmId ?: "current"}")
            val notifId = alarmId?.let { notificationIdFor(it) } ?: currentNotificationId
            stopAlarmAndService(notifId)
            return START_NOT_STICKY
        }

        // Ignore invalid triggers without a real alarm ID.
        if (alarmId.isNullOrEmpty()) {
            Log.w(TAG, "Received alarm start without valid alarm_id; ignoring.")
            if (!isCurrentlyRinging) {
                stopAlarmAndService(currentNotificationId)
            }
            return START_NOT_STICKY
        }

        val isSOS = intent.getBooleanExtra("is_sos", false)
        val title = intent.getStringExtra("alarm_title")?.trim()?.takeIf { it.isNotEmpty() }
            ?: if (isSOS) "EMERGENCY ALERT" else "Task Reminder"
        val dosage = intent.getStringExtra("dosage")
        val instructions = intent.getStringExtra("instructions")

        // Guard against duplicate triggers for the exact same active alarm.
        if (isCurrentlyRinging && currentAlarmId == alarmId && (!isSOS || isCurrentlySOS)) {
            Log.d(TAG, "Alarm $alarmId is already ringing; ignoring duplicate trigger.")
            return START_NOT_STICKY
        }

        // If a higher-priority SOS or another alarm arrives while one is ringing,
        // cleanly tear down prior playback/vibration/wake lock first.
        if (isCurrentlyRinging) {
            Log.d(TAG, "Replacing active alarm $currentAlarmId with $alarmId (isSOS=$isSOS)")
            stopMediaAndVibration()
            mainHandler.removeCallbacks(autoStopRunnable)
            if (currentNotificationId != null && currentNotificationId != notificationIdFor(alarmId)) {
                cancelNotification(currentNotificationId!!)
            }
        }

        currentAlarmId = alarmId
        isCurrentlySOS = isSOS
        isCurrentlyRinging = true
        val notifId = notificationIdFor(alarmId)
        currentNotificationId = notifId

        Log.d(TAG, "Starting alarm service for $alarmId (isSOS=$isSOS)")

        // Enter foreground immediately before audio/vibration setup.
        showNotification(notifId, alarmId, title, dosage, instructions, isSOS)
        acquireWakeLock()
        startAlarm(isSOS)
        scheduleAutoStop()

        return START_NOT_STICKY
    }

    private fun notificationIdFor(alarmId: String): Int {
        return AlarmScheduler.requestCodeFor("alarm_service_notif", alarmId)
    }

    private fun acquireWakeLock() {
        // Guarantee no overlapping or leaked wake locks.
        releaseWakeLock()

        val powerManager = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
        val lock = powerManager.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            WAKE_LOCK_TAG
        ).apply {
            setReferenceCounted(false)
        }

        try {
            lock.acquire(MAX_WAKE_LOCK_MS)
            wakeLock = lock
            Log.d(TAG, "Acquired bounded PARTIAL_WAKE_LOCK (${MAX_WAKE_LOCK_MS}ms)")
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
                if (lock.isHeld) {
                    lock.release()
                    Log.d(TAG, "Released alarm wake lock")
                }
            } catch (e: Exception) {
                Log.w(TAG, "Error releasing wake lock", e)
            }
        }
    }

    private fun scheduleAutoStop() {
        mainHandler.removeCallbacks(autoStopRunnable)
        mainHandler.postDelayed(autoStopRunnable, MAX_RING_DURATION_MS)
    }

    private fun showNotification(
        notifId: Int,
        alarmId: String,
        title: String,
        dosage: String?,
        instructions: String?,
        isSOS: Boolean
    ) {
        val fullScreenIntent = Intent(this, AlarmActivity::class.java).apply {
            putExtra("alarm_id", alarmId)
            putExtra("alarm_title", title)
            putExtra("dosage", dosage)
            putExtra("instructions", instructions)
            putExtra("is_sos", isSOS)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_USER_ACTION)
        }

        val fullScreenPendingIntent = PendingIntent.getActivity(
            this,
            notifId,
            fullScreenIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val stopIntent = Intent(this, AlarmService::class.java).apply {
            action = ACTION_STOP_ALARM
            putExtra("alarm_id", alarmId)
        }
        val stopPendingIntent = PendingIntent.getService(
            this,
            AlarmScheduler.requestCodeFor("alarm_stop", alarmId),
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        // Use a dedicated silent channel so FCM's immutable sound-enabled alarm_channel
        // never plays duplicate overlapping audio alongside MediaPlayer.
        val channelId = ALARM_SILENT_CHANNEL

        // Ensure notification channel exists.
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (manager.getNotificationChannel(channelId) == null) {
                val newChannel = NotificationChannel(
                    channelId,
                    "Alarms",
                    NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    enableVibration(true)
                    setSound(null, null) // Sound is handled by MediaPlayer in Service
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                }
                manager.createNotificationChannel(newChannel)
            }
        }

        val notification = NotificationCompat.Builder(this, channelId)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(
                if (isSOS) "EMERGENCY ALERT - Action Required" else "Time for your task: $title"
            )
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setFullScreenIntent(fullScreenPendingIntent, true)
            .setOngoing(true)
            .setAutoCancel(false)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "DISMISS", stopPendingIntent)
            .build()

        startForeground(notifId, notification)
    }

    private fun startAlarm(isSOS: Boolean) {
        try {
            stopMediaAndVibration()

            val alarmUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)

            if (alarmUri != null) {
                mediaPlayer = MediaPlayer().apply {
                    setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_ALARM)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build()
                    )
                    setDataSource(this@AlarmService, alarmUri)
                    isLooping = true
                    setOnErrorListener { mp, what, extra ->
                        Log.e(TAG, "MediaPlayer error what=$what extra=$extra")
                        try {
                            mp.release()
                        } catch (_: Exception) {}
                        if (mediaPlayer === mp) mediaPlayer = null
                        true
                    }
                    prepare()
                    start()
                }
            } else {
                Log.w(TAG, "No default alarm or ringtone URI available on device.")
            }

            vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vibratorManager =
                    getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager
                vibratorManager.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }

            val pattern = if (isSOS) longArrayOf(0, 1000, 200) else longArrayOf(0, 500, 500)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                vibrator?.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                @Suppress("DEPRECATION")
                vibrator?.vibrate(pattern, 0)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error starting alarm sound/vibration", e)
            // Keep foreground notification active for user visibility, but don't leak wake lock forever.
            stopMediaAndVibration()
            releaseWakeLock()
        }
    }

    private fun stopMediaAndVibration() {
        val player = mediaPlayer
        mediaPlayer = null
        if (player != null) {
            try {
                if (player.isPlaying) {
                    player.stop()
                }
            } catch (e: Exception) {
                Log.w(TAG, "Error stopping MediaPlayer", e)
            } finally {
                try {
                    player.release()
                } catch (_: Exception) {}
            }
        }

        try {
            vibrator?.cancel()
        } catch (e: Exception) {
            Log.w(TAG, "Error cancelling vibrator", e)
        }
        vibrator = null
    }

    private fun cancelNotification(notifId: Int) {
        try {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            manager?.cancel(notifId)
        } catch (e: Exception) {
            Log.w(TAG, "Error canceling notification $notifId", e)
        }
    }

    private fun stopAlarmAndService(notifId: Int?) {
        mainHandler.removeCallbacks(autoStopRunnable)
        isCurrentlyRinging = false
        isCurrentlySOS = false
        currentAlarmId = null
        currentNotificationId = null

        try {
            stopMediaAndVibration()
        } finally {
            releaseWakeLock()
        }

        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        if (notifId != null) {
            cancelNotification(notifId)
        }
        // Close AlarmActivity if it is currently displayed on screen.
        sendBroadcast(
            Intent(ACTION_DISMISS_ACTIVITY).setPackage(packageName)
        )
        stopSelf()
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(autoStopRunnable)
        isCurrentlyRinging = false
        isCurrentlySOS = false
        currentAlarmId = null
        currentNotificationId = null
        try {
            stopMediaAndVibration()
        } finally {
            releaseWakeLock()
        }
        Log.d(TAG, "Alarm service stopped and resources released")
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        private const val TAG = "AlarmService"
        private const val WAKE_LOCK_TAG = "ElderCare:AlarmWakeLock"
        const val ALARM_SILENT_CHANNEL = "alarm_silent_channel"
        const val ACTION_DISMISS_ACTIVITY = "com.example.elder_care.DISMISS_ALARM_ACTIVITY"
        const val MAX_RING_DURATION_MS = 2 * 60 * 1000L // 2 minutes max ring
        const val MAX_WAKE_LOCK_MS = MAX_RING_DURATION_MS + 15_000L // bounded safety margin
        const val ACTION_STOP_ALARM = "com.example.elder_care.STOP_ALARM"
    }
}
