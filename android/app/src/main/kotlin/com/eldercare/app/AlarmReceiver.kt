package com.eldercare.app

import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat

class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val pendingResult = goAsync()
        var finishInCallback = false
        try {
            val action = intent.action
            if (action == ACTION_MARK_TAKEN) {
                finishInCallback = handleMarkTakenAction(context, intent, pendingResult)
                return
            }
            if (action == ACTION_DISMISS_MED) {
                finishInCallback = handleDismissMedAction(context, intent, pendingResult)
                return
            }
            if (action == ACTION_DISMISS_SOS) {
                finishInCallback = handleDismissSosAction(context, intent, pendingResult)
                return
            }

            val type = intent.getStringExtra("type") ?: "ALARM_TRIGGER"
            val alarmId = intent.getStringExtra("alarm_id") ?: "default"
            val rootTaskId = intent.getStringExtra("root_task_id") ?: AlarmScheduler.rootAlarmId(alarmId)
            val title = intent.getStringExtra("alarm_title") ?: "Task Reminder"
            val dosage = intent.getStringExtra("dosage")
            val instructions = intent.getStringExtra("instructions")
            val scheduledForMs = intent.getLongExtra("scheduled_for_ms", System.currentTimeMillis())
            val snoozeCount = intent.getIntExtra("snooze_count", 0)
            val maxSnoozes = intent.getIntExtra("max_snoozes", AlarmScheduler.DEFAULT_MAX_SNOOZES)
            val snoozeMinutes = intent.getIntExtra("snooze_minutes", AlarmScheduler.DEFAULT_SNOOZE_MINUTES)

            Log.d("AlarmReceiver", "Received broadcast: $type for $alarmId (root=$rootTaskId)")

            when (type) {
                "ALARM_TRIGGER" -> {
                    // Always reschedule next repeating occurrence first so a service crash cannot break recurrence.
                    AlarmScheduler.rescheduleNextAfterTrigger(context, alarmId)

                    // Guard against re-ringing an occurrence already marked taken/dismissed.
                    if (AlarmScheduler.wasOccurrenceActed(context, rootTaskId, scheduledForMs)) {
                        Log.i("AlarmReceiver", "Occurrence $rootTaskId:$scheduledForMs already acted on; skipping ring.")
                        return
                    }

                    startAlarmService(
                        context = context,
                        alarmId = alarmId,
                        rootTaskId = rootTaskId,
                        title = title,
                        dosage = dosage,
                        instructions = instructions,
                        scheduledForMs = scheduledForMs,
                        snoozeCount = snoozeCount,
                        maxSnoozes = maxSnoozes,
                        snoozeMinutes = snoozeMinutes,
                        isSOS = false
                    )
                }
                "SOS_TRIGGER" -> {
                    startAlarmService(
                        context = context,
                        alarmId = "SOS",
                        rootTaskId = "SOS",
                        title = "EMERGENCY ALERT",
                        dosage = null,
                        instructions = null,
                        scheduledForMs = System.currentTimeMillis(),
                        snoozeCount = 0,
                        maxSnoozes = 0,
                        snoozeMinutes = 0,
                        isSOS = true
                    )
                }
                "ADVANCE_NOTIFICATION" -> {
                    showAdvanceNotification(context, alarmId, title)
                }
            }
        } catch (e: Exception) {
            Log.e("AlarmReceiver", "Error handling broadcast", e)
        } finally {
            if (!finishInCallback) {
                pendingResult.finish()
            }
        }
    }

    private fun handleDismissSosAction(
        context: Context,
        intent: Intent,
        pendingResult: PendingResult
    ): Boolean {
        val alarmId = intent.getStringExtra("alarm_id")?.trim()?.takeIf { it.isNotEmpty() } ?: "SOS"
        val sosAlertId = intent.getStringExtra("sos_alert_id")?.trim()?.takeIf { it.isNotEmpty() }

        Log.i("AlarmReceiver", "SOS DISMISS tapped (alarmId=$alarmId)")

        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        nm?.cancel(AlarmScheduler.requestCodeFor("alarm_service_notif", alarmId))
        nm?.cancel(AlarmScheduler.requestCodeFor("fcm_fs_notif", alarmId))
        nm?.cancel(AlarmScheduler.requestCodeFor("missed_notif", AlarmScheduler.rootAlarmId(alarmId)))

        val stopService = Intent(context, AlarmService::class.java).apply {
            action = AlarmService.ACTION_STOP_ALARM
            putExtra("alarm_id", alarmId)
        }
        try {
            context.startService(stopService)
        } catch (_: Exception) {}

        if (sosAlertId != null) {
            AlarmScheduler.addPendingHandledSosId(context, sosAlertId)
            val finished = java.util.concurrent.atomic.AtomicBoolean(false)
            val finishOnce = {
                if (finished.compareAndSet(false, true)) {
                    try { pendingResult.finish() } catch (_: Exception) {}
                }
            }
            AlarmSyncHelper.markSosAlertHandledAsync(context, sosAlertId) { finishOnce() }
            return true
        }
        return false
    }

    private fun handleDismissMedAction(
        context: Context,
        intent: Intent,
        pendingResult: PendingResult
    ): Boolean {
        val alarmId = intent.getStringExtra("alarm_id") ?: return false
        val rootTaskId = intent.getStringExtra("root_task_id") ?: AlarmScheduler.rootAlarmId(alarmId)
        val title = intent.getStringExtra("alarm_title") ?: "Task Reminder"
        val scheduledForMs = intent.getLongExtra("scheduled_for_ms", System.currentTimeMillis())
        val snoozeCount = intent.getIntExtra("snooze_count", 0)

        AlarmScheduler.cancelSnoozesOnly(context, rootTaskId)
        val shouldLog = rootTaskId != "unknown" &&
            !AlarmScheduler.wasOccurrenceActed(context, rootTaskId, scheduledForMs)
        if (shouldLog) {
            AlarmScheduler.enqueueDoseEvent(
                context = context,
                alarmId = alarmId,
                rootTaskId = rootTaskId,
                title = title,
                scheduledForMs = scheduledForMs,
                action = "dismissed",
                actedAtMs = System.currentTimeMillis(),
                snoozeCount = snoozeCount
            )
        }

        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        nm?.cancel(AlarmScheduler.requestCodeFor("alarm_service_notif", alarmId))
        nm?.cancel(AlarmScheduler.requestCodeFor("missed_notif", rootTaskId))

        val stopService = Intent(context, AlarmService::class.java).apply {
            action = AlarmService.ACTION_STOP_ALARM
            putExtra("alarm_id", alarmId)
        }
        try {
            context.startService(stopService)
        } catch (_: Exception) {}

        if (shouldLog) {
            val finished = java.util.concurrent.atomic.AtomicBoolean(false)
            val finishOnce = {
                if (finished.compareAndSet(false, true)) {
                    try { pendingResult.finish() } catch (_: Exception) {}
                }
            }
            AlarmSyncHelper.flushOutboxAsync(context) { finishOnce() }
            return true
        }
        return false
    }

    private fun handleMarkTakenAction(
        context: Context,
        intent: Intent,
        pendingResult: PendingResult
    ): Boolean {
        val alarmId = intent.getStringExtra("alarm_id") ?: return false
        val rootTaskId = intent.getStringExtra("root_task_id") ?: AlarmScheduler.rootAlarmId(alarmId)
        val title = intent.getStringExtra("alarm_title") ?: "Task Reminder"
        val scheduledForMs = intent.getLongExtra("scheduled_for_ms", System.currentTimeMillis())
        val snoozeCount = intent.getIntExtra("snooze_count", 0)

        AlarmScheduler.cancelSnoozesOnly(context, rootTaskId)
        val shouldLog = !AlarmScheduler.wasOccurrenceActed(context, rootTaskId, scheduledForMs)
        if (shouldLog) {
            AlarmScheduler.enqueueDoseEvent(
                context = context,
                alarmId = alarmId,
                rootTaskId = rootTaskId,
                title = title,
                scheduledForMs = scheduledForMs,
                action = "taken",
                actedAtMs = System.currentTimeMillis(),
                snoozeCount = snoozeCount
            )
        }

        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
        nm?.cancel(AlarmScheduler.requestCodeFor("missed_notif", rootTaskId))

        val stopService = Intent(context, AlarmService::class.java).apply {
            action = AlarmService.ACTION_STOP_ALARM
            putExtra("alarm_id", alarmId)
        }
        try {
            context.startService(stopService)
        } catch (_: Exception) {}

        if (shouldLog) {
            val finished = java.util.concurrent.atomic.AtomicBoolean(false)
            val finishOnce = {
                if (finished.compareAndSet(false, true)) {
                    try { pendingResult.finish() } catch (_: Exception) {}
                }
            }
            AlarmSyncHelper.flushOutboxAsync(context) { finishOnce() }
            return true
        }
        return false
    }

    private fun startAlarmService(
        context: Context,
        alarmId: String,
        rootTaskId: String,
        title: String,
        dosage: String?,
        instructions: String?,
        scheduledForMs: Long,
        snoozeCount: Int,
        maxSnoozes: Int,
        snoozeMinutes: Int,
        isSOS: Boolean
    ) {
        val serviceIntent = Intent(context, AlarmService::class.java).apply {
            putExtra("alarm_id", alarmId)
            putExtra("root_task_id", rootTaskId)
            putExtra("alarm_title", title)
            putExtra("dosage", dosage)
            putExtra("instructions", instructions)
            putExtra("scheduled_for_ms", scheduledForMs)
            putExtra("snooze_count", snoozeCount)
            putExtra("max_snoozes", maxSnoozes)
            putExtra("snooze_minutes", snoozeMinutes)
            putExtra("is_sos", isSOS)
        }

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(serviceIntent)
            } else {
                context.startService(serviceIntent)
            }
        } catch (e: Exception) {
            // Fallback high-priority notification if Android blocks FGS start.
            Log.e("AlarmReceiver", "Failed to start AlarmService; posting fallback notification", e)
            val fallbackIntent = Intent(context, AlarmActivity::class.java).apply {
                putExtras(serviceIntent)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            }
            val pi = PendingIntent.getActivity(
                context,
                AlarmScheduler.requestCodeFor("fallback_alarm", alarmId),
                fallbackIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val builder = NotificationCompat.Builder(context, MyFirebaseMessagingService.ALARM_CHANNEL)
                .setSmallIcon(R.mipmap.ic_launcher)
                .setContentTitle(title)
                .setContentText(dosage ?: instructions ?: "Time for your reminder")
                .setPriority(NotificationCompat.PRIORITY_MAX)
                .setCategory(NotificationCompat.CATEGORY_ALARM)
                .setFullScreenIntent(pi, true)
                .setOngoing(true)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            MyFirebaseMessagingService.ensureNotificationChannels(context)
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(AlarmScheduler.requestCodeFor("fallback_alarm_notif", alarmId), builder.build())
        }
    }

    private fun showAdvanceNotification(context: Context, alarmId: String, title: String) {
        val intent = Intent(context, MainActivity::class.java).apply {
            putExtra("alarm_id", alarmId)
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }

        val pendingIntent = PendingIntent.getActivity(
            context,
            AlarmScheduler.requestCodeFor("advance_tap", alarmId),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(context, "update_channel")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Upcoming: $title")
            .setContentText("Due in 10 minutes. Tap to view details.")
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)

        MyFirebaseMessagingService.ensureNotificationChannels(context)
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(AlarmScheduler.requestCodeFor("advance_notif", alarmId), builder.build())
    }

    companion object {
        const val ALARM_CHANNEL = "alarm_channel_v2"
        const val ACTION_MARK_TAKEN = "com.eldercare.app.ACTION_MARK_TAKEN"
        const val ACTION_DISMISS_MED = "com.eldercare.app.ACTION_DISMISS_MED"
        const val ACTION_DISMISS_SOS = "com.eldercare.app.ACTION_DISMISS_SOS"
    }
}
