package com.eldercare.app

import android.app.AlarmManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.UserManager
import android.util.Log

/**
 * Reschedules alarms and restores geofences after system lifecycle events:
 * - LOCKED_BOOT_COMPLETED (Direct Boot before first PIN unlock!)
 * - BOOT_COMPLETED / QUICKBOOT_POWERON
 * - MY_PACKAGE_REPLACED (app update)
 * - TIME_SET (manual clock change)
 * - TIMEZONE_CHANGED
 * - ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED (user re-grants exact alarms)
 */
class AlarmBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        Log.d("AlarmBootReceiver", "System broadcast received: $action")

        val validActions = buildSet {
            add(Intent.ACTION_BOOT_COMPLETED)
            add(Intent.ACTION_MY_PACKAGE_REPLACED)
            add(Intent.ACTION_TIMEZONE_CHANGED)
            add(Intent.ACTION_TIME_CHANGED)
            add("android.intent.action.QUICKBOOT_POWERON")
            add("com.htc.intent.action.QUICKBOOT_POWERON")
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                add(Intent.ACTION_LOCKED_BOOT_COMPLETED)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                add(AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED)
            }
        }

        if (action in validActions) {
            AlarmScheduler.rescheduleAll(context)

            val isUnlocked = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                (context.getSystemService(Context.USER_SERVICE) as? UserManager)?.isUserUnlocked ?: true
            } else {
                true
            }

            if (isUnlocked && action != Intent.ACTION_LOCKED_BOOT_COMPLETED) {
                GeofenceManager.restoreFromStorage(context)
                AlarmSyncHelper.flushOutboxAsync(context)
            }
        }
    }
}
