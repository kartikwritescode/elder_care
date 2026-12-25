package com.eldercare.app

import android.app.AlarmManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.UserManager
import android.util.Log
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Reschedules alarms, restores geofences, and restarts periodic heartbeat after:
 * - LOCKED_BOOT_COMPLETED (Direct Boot; defers CE-backed sync until unlocked)
 * - BOOT_COMPLETED / QUICKBOOT_POWERON (ignores spoofable quickboot if logged out)
 * - MY_PACKAGE_REPLACED (app update)
 * - TIME_SET / TIMEZONE_CHANGED (re-anchors TZ without false missed alerts)
 * - ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED
 */
class AlarmBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        Log.d(TAG, "System broadcast received: $action")

        val validActions = buildSet {
            add(Intent.ACTION_BOOT_COMPLETED)
            add(Intent.ACTION_MY_PACKAGE_REPLACED)
            add(Intent.ACTION_TIMEZONE_CHANGED)
            add(Intent.ACTION_TIME_CHANGED)
            add(ACTION_QUICKBOOT_POWERON)
            add(ACTION_HTC_QUICKBOOT_POWERON)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                add(Intent.ACTION_LOCKED_BOOT_COMPLETED)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                add(AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED)
            }
        }
        if (action !in validActions) return

        val appContext = context.applicationContext
        val isUnlocked = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            (appContext.getSystemService(Context.USER_SERVICE) as? UserManager)?.isUserUnlocked ?: true
        } else {
            true
        }

        // Ignore spoofable unprotected QUICKBOOT_POWERON broadcasts when signed out.
        if (isQuickbootAction(action) && isUnlocked && GeofencePrefs.getAuthUserId(appContext).isNullOrBlank()) {
            Log.d(TAG, "Ignoring $action: no active signed-in user context")
            return
        }

        // Debounce repeated boot broadcasts within 30s to prevent battery-drain/DoS loops.
        val nowMs = System.currentTimeMillis()
        if (!shouldProcessBootBroadcast(action, nowMs)) {
            Log.d(TAG, "Debouncing duplicate boot broadcast: $action")
            return
        }

        val isTimezoneChange = action == Intent.ACTION_TIMEZONE_CHANGED
        val pendingResult = goAsync()
        val finished = AtomicBoolean(false)
        val finishOnce = {
            if (finished.compareAndSet(false, true)) {
                try { pendingResult.finish() } catch (_: Exception) {}
            }
        }

        executor.execute {
            try {
                AlarmScheduler.rescheduleAll(appContext, isTimezoneChange = isTimezoneChange)

                if (isUnlocked && action != Intent.ACTION_LOCKED_BOOT_COMPLETED) {
                    GeofenceManager.restoreFromStorage(appContext)

                    val role = GeofencePrefs.getAuthRole(appContext)
                    val hasGeofence = GeofencePrefs.getGeofenceConfig(appContext) != null
                    if (role == "receiver" || (role == null && hasGeofence)) {
                        HeartbeatWorker.schedulePeriodic(appContext)
                    }

                    // Flush durable outbox while goAsync keeps the process alive briefly.
                    AlarmSyncHelper.flushOutboxAsync(appContext) { finishOnce() }
                    return@execute
                }
            } catch (e: Exception) {
                Log.w(TAG, "AlarmBootReceiver error (${e.javaClass.simpleName})")
            }
            finishOnce()
        }
    }

    companion object {
        private const val TAG = "AlarmBootReceiver"
        internal const val ACTION_QUICKBOOT_POWERON = "android.intent.action.QUICKBOOT_POWERON"
        internal const val ACTION_HTC_QUICKBOOT_POWERON = "com.htc.intent.action.QUICKBOOT_POWERON"
        internal const val BOOT_DEBOUNCE_MS = 30_000L
        private val executor = Executors.newSingleThreadExecutor()
        private val debounceLock = Any()
        private var lastAction: String = ""
        private var lastProcessedAtMs: Long = 0L

        internal fun isQuickbootAction(action: String): Boolean =
            action == ACTION_QUICKBOOT_POWERON || action == ACTION_HTC_QUICKBOOT_POWERON

        internal fun resetDebounceForTesting() {
            synchronized(debounceLock) {
                lastAction = ""
                lastProcessedAtMs = 0L
            }
        }

        @JvmStatic
        internal fun shouldProcessBootBroadcast(action: String, nowMs: Long): Boolean {
            synchronized(debounceLock) {
                if (action == lastAction && (nowMs - lastProcessedAtMs) in 0 until BOOT_DEBOUNCE_MS) {
                    return false
                }
                lastAction = action
                lastProcessedAtMs = nowMs
                return true
            }
        }
    }
}
