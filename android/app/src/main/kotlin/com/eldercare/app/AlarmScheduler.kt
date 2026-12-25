package com.eldercare.app

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.os.UserManager
import android.provider.Settings
import android.util.Log
import androidx.core.app.AlarmManagerCompat
import androidx.core.app.NotificationManagerCompat
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID

data class AlarmScheduleRecord(
    val id: String,
    val triggerTime: Long,
    val title: String,
    val dosage: String? = null,
    val instructions: String? = null,
    val repeatType: String = "none",
    val repeatDays: List<String> = emptyList(),
    val localHour: Int? = null,
    val localMinute: Int? = null,
    val timezoneId: String? = null,
    val remainingOccurrences: Int? = null,
    val updatedAtMs: Long? = null,
    val maxSnoozes: Int = AlarmScheduler.DEFAULT_MAX_SNOOZES,
    val snoozeMinutes: Int = AlarmScheduler.DEFAULT_SNOOZE_MINUTES,
    val snoozeCount: Int = 0,
    val scheduledForMs: Long? = null
)

object AlarmScheduler {
    private const val TAG = "AlarmScheduler"
    private const val PREFS_NAME = "elder_care_alarms"
    private const val DPS_PREFS_NAME = "elder_care_alarms_dps"
    private const val KEY_ALARMS = "active_alarms"
    private const val KEY_DOSE_OUTBOX = "dose_outbox"
    private const val KEY_PENDING_TAKEN_IDS = "pending_taken_ids"
    private const val KEY_PENDING_HANDLED_SOS_IDS = "pending_handled_sos_ids"
    private const val MAX_PENDING_HANDLED_SOS = 50
    private const val KEY_TOMBSTONES = "cancelled_versions"
    private const val KEY_ACTED_OCCURRENCES = "acted_occurrences"
    private const val KEY_OUTBOX_IN_FLIGHT = "outbox_in_flight_ids"
    private const val KEY_SENT_DOSE_NOTIF_IDS = "sent_dose_notif_ids"

    const val DEFAULT_MAX_SNOOZES = 3
    const val DEFAULT_SNOOZE_MINUTES = 10
    const val PAST_GRACE_MS = 5 * 60 * 1000L // 5 minutes
    const val DEFAULT_OUTBOX_LEASE_MS = 30_000L
    private const val MAX_OUTBOX_EVENTS = 200
    private const val MAX_ACTED_OCCURRENCES = 200
    private const val MAX_SENT_DOSE_NOTIF_IDS = 200
    private const val MAX_TOMBSTONES = 300
    private const val ADVANCE_LEAD_MS = 10 * 60 * 1000L
    private val outboxLock = Any()

    /**
     * Generates collision-resistant PendingIntent / notification request codes
     * so sequential task IDs ("1", "2", "3") never collide across namespaces.
     */
    @JvmStatic
    fun requestCodeFor(namespace: String, alarmId: String): Int {
        val raw = "$namespace:$alarmId".hashCode()
        return if (raw == 0) 1 else (raw and 0x7FFFFFFF)
    }

    /**
     * Normalizes legacy nested snooze IDs (`snooze_snooze_42`, `snooze:42`)
     * back to the canonical root alarm ID (`42`).
     */
    @JvmStatic
    fun rootAlarmId(alarmId: String): String {
        var current = alarmId.trim()
        while (current.startsWith("snooze_") || current.startsWith("snooze:")) {
            current = when {
                current.startsWith("snooze_") -> current.removePrefix("snooze_")
                else -> current.removePrefix("snooze:")
            }
        }
        return current
    }

    @JvmStatic
    fun isSnoozeId(alarmId: String): Boolean {
        val trimmed = alarmId.trim()
        return trimmed.startsWith("snooze_") || trimmed.startsWith("snooze:")
    }

    @JvmStatic
    fun snoozeIdFor(rootId: String): String = "snooze:${rootAlarmId(rootId)}"

    @JvmStatic
    fun stripSnoozePrefix(title: String): String {
        var clean = title.trim()
        while (clean.startsWith("Snoozed:", ignoreCase = true)) {
            clean = clean.substringAfter(":").trim()
        }
        return clean.ifEmpty { "Task Reminder" }
    }

    @JvmStatic
    fun formatLocalDate(timeMs: Long, tz: TimeZone = TimeZone.getDefault()): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd", Locale.US)
        fmt.timeZone = tz
        return fmt.format(Date(timeMs))
    }

    @JvmStatic
    fun occurrenceKey(rootId: String, scheduledForMs: Long): String {
        // Bucket to the minute so minor millisecond drift still dedups reliably.
        val minuteBucket = scheduledForMs / 60_000L
        return "${rootAlarmId(rootId)}:$minuteBucket"
    }

    private fun isUserUnlocked(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return true
        val um = context.getSystemService(Context.USER_SERVICE) as? UserManager
        return um?.isUserUnlocked ?: true
    }

    private fun alarmPrefs(context: Context): SharedPreferences {
        return if (isUserUnlocked(context)) {
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        } else {
            dpsPrefs(context)
        }
    }

    private fun dpsPrefs(context: Context): SharedPreferences {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            context.createDeviceProtectedStorageContext()
                .getSharedPreferences(DPS_PREFS_NAME, Context.MODE_PRIVATE)
        } else {
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        }
    }

    private fun readAlarmsJson(context: Context): String {
        if (isUserUnlocked(context)) {
            val primary = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .getString(KEY_ALARMS, null)
            if (!primary.isNullOrBlank()) return primary
        }
        return dpsPrefs(context).getString(KEY_ALARMS, "[]") ?: "[]"
    }

    private fun redactForDeviceProtectedStorage(array: JSONArray): JSONArray {
        val redacted = JSONArray()
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            val copy = JSONObject(obj.toString())
            copy.put("title", "Scheduled Reminder")
            copy.remove("dosage")
            copy.remove("instructions")
            redacted.put(copy)
        }
        return redacted
    }

    private fun writeAlarmsArray(context: Context, array: JSONArray) {
        val serialized = array.toString()
        if (isUserUnlocked(context)) {
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_ALARMS, serialized)
                .commit()
        }
        try {
            val dpsSerialized = redactForDeviceProtectedStorage(array).toString()
            dpsPrefs(context)
                .edit()
                .putString(KEY_ALARMS, dpsSerialized)
                .commit()
        } catch (e: Exception) {
            Log.w(TAG, "Failed mirroring alarms to device-protected storage", e)
        }
    }

    private fun readTombstones(context: Context): JSONObject {
        if (!isUserUnlocked(context)) return JSONObject()
        val raw = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_TOMBSTONES, "{}") ?: "{}"
        return try {
            JSONObject(raw)
        } catch (_: Exception) {
            JSONObject()
        }
    }

    private fun recordTombstone(context: Context, rootId: String, versionMs: Long) {
        if (!isUserUnlocked(context)) return
        val obj = readTombstones(context)
        obj.put(rootId, versionMs)
        // Bound size by removing oldest entries when exceeding MAX_TOMBSTONES
        if (obj.length() > MAX_TOMBSTONES) {
            val entries = mutableListOf<Pair<String, Long>>()
            val keys = obj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                entries.add(k to obj.optLong(k, 0L))
            }
            val keep = entries.sortedByDescending { it.second }.take(MAX_TOMBSTONES)
            val trimmed = JSONObject()
            for ((k, v) in keep) trimmed.put(k, v)
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putString(KEY_TOMBSTONES, trimmed.toString()).apply()
        } else {
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit().putString(KEY_TOMBSTONES, obj.toString()).apply()
        }
    }

    /**
     * Checks whether a remote FCM command with [incomingUpdatedAtMs] is newer than
     * the currently stored alarm or cancellation tombstone for [alarmId].
     */
    @JvmStatic
    fun shouldApplyCommand(context: Context, alarmId: String, incomingUpdatedAtMs: Long?): Boolean {
        if (incomingUpdatedAtMs == null || incomingUpdatedAtMs <= 0L) return true
        val rootId = rootAlarmId(alarmId)
        val tombstones = readTombstones(context)
        val lastCancelled = tombstones.optLong(rootId, 0L)
        if (lastCancelled > incomingUpdatedAtMs) {
            Log.d(TAG, "Ignoring stale command for $rootId ($incomingUpdatedAtMs < cancelled $lastCancelled)")
            return false
        }
        val arr = parseJsonArraySafe(readAlarmsJson(context))
        for (i in 0 until arr.length()) {
            val item = arr.optJSONObject(i) ?: continue
            val itemId = item.optString("id")
            if (itemId == alarmId || rootAlarmId(itemId) == rootId) {
                val storedVersion = item.optLong("updatedAtMs", 0L)
                if (storedVersion > incomingUpdatedAtMs) {
                    Log.d(TAG, "Ignoring stale command for $alarmId ($incomingUpdatedAtMs < stored $storedVersion)")
                    return false
                }
            }
        }
        return true
    }

    @JvmStatic
    fun markOccurrenceActed(context: Context, rootId: String, scheduledForMs: Long) {
        if (!isUserUnlocked(context) || scheduledForMs <= 0L) return
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val arr = parseJsonArraySafe(prefs.getString(KEY_ACTED_OCCURRENCES, "[]"))
        val key = occurrenceKey(rootId, scheduledForMs)
        for (i in 0 until arr.length()) {
            if (arr.optString(i) == key) return
        }
        arr.put(key)
        val trimmed = JSONArray()
        val start = (arr.length() - MAX_ACTED_OCCURRENCES).coerceAtLeast(0)
        for (i in start until arr.length()) trimmed.put(arr.getString(i))
        prefs.edit().putString(KEY_ACTED_OCCURRENCES, trimmed.toString()).commit()
    }

    @JvmStatic
    fun wasOccurrenceActed(context: Context, rootId: String, scheduledForMs: Long): Boolean {
        if (!isUserUnlocked(context) || scheduledForMs <= 0L) return false
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val arr = parseJsonArraySafe(prefs.getString(KEY_ACTED_OCCURRENCES, "[]"))
        val key = occurrenceKey(rootId, scheduledForMs)
        for (i in 0 until arr.length()) {
            if (arr.optString(i) == key) return true
        }
        return false
    }

    /**
     * Backward-compatible schedule overload for existing Kotlin callers.
     */
    @JvmStatic
    fun schedule(
        context: Context,
        alarmId: String,
        triggerTime: Long,
        title: String,
        dosage: String? = null,
        instructions: String? = null,
        repeatType: String = "none",
        repeatDays: List<String> = emptyList()
    ) {
        scheduleRecord(
            context = context,
            record = AlarmScheduleRecord(
                id = alarmId,
                triggerTime = triggerTime,
                title = title,
                dosage = dosage,
                instructions = instructions,
                repeatType = repeatType,
                repeatDays = repeatDays
            ),
            skipIfPast = false
        )
    }

    @JvmStatic
    fun scheduleRecord(
        context: Context,
        record: AlarmScheduleRecord,
        skipIfPast: Boolean = false,
        emitMissedIfPast: Boolean = true
    ): Boolean {
        val now = System.currentTimeMillis()
        val normalizedId = if (isSnoozeId(record.id)) snoozeIdFor(record.id) else record.id.trim()
        if (normalizedId.isEmpty()) return false
        val rootId = rootAlarmId(normalizedId)
        val cleanTitle = stripSnoozePrefix(record.title)

        // Resolve local wall-clock hour/minute so timezone changes keep the intended clock time.
        val tz = record.timezoneId?.takeIf { it.isNotBlank() }?.let { TimeZone.getTimeZone(it) }
            ?: TimeZone.getDefault()
        val cal = Calendar.getInstance(tz).apply { timeInMillis = record.triggerTime }
        val localHour = record.localHour ?: cal.get(Calendar.HOUR_OF_DAY)
        val localMinute = record.localMinute ?: cal.get(Calendar.MINUTE)

        var effectiveTrigger = record.triggerTime
        val normalizedRepeat = record.repeatType.lowercase(Locale.US).trim().ifEmpty { "none" }
        val effectiveRemaining = when {
            normalizedRepeat == "tomorrow" && record.remainingOccurrences == null -> 1
            else -> record.remainingOccurrences
        }

        if (effectiveTrigger < now - PAST_GRACE_MS) {
            if (normalizedRepeat == "none" || (normalizedRepeat == "tomorrow" && (effectiveRemaining ?: 0) <= 0)) {
                if (skipIfPast) {
                    if (emitMissedIfPast) {
                        Log.w(TAG, "Skipping past one-time alarm $normalizedId ($effectiveTrigger); logging missed.")
                        enqueueDoseEvent(
                            context = context,
                            alarmId = normalizedId,
                            rootTaskId = rootId,
                            title = cleanTitle,
                            scheduledForMs = effectiveTrigger,
                            action = "missed",
                            actedAtMs = now,
                            snoozeCount = record.snoozeCount
                        )
                    } else {
                        Log.d(TAG, "Skipping past one-time alarm $normalizedId ($effectiveTrigger) during sync without emitting missed.")
                    }
                    return false
                }
            } else {
                val advanced = calculateNextOccurrence(
                    lastTime = effectiveTrigger,
                    repeatType = normalizedRepeat,
                    repeatDays = JSONArray(record.repeatDays),
                    nowMillis = now,
                    timeZone = TimeZone.getDefault(),
                    localHour = localHour,
                    localMinute = localMinute
                )
                if (advanced <= now) {
                    Log.w(TAG, "No valid future occurrence for $normalizedId ($normalizedRepeat)")
                    return false
                }
                effectiveTrigger = advanced
            }
        }

        val scheduledForMs = record.scheduledForMs ?: effectiveTrigger
        val effectiveRecord = record.copy(
            id = normalizedId,
            title = cleanTitle,
            triggerTime = effectiveTrigger,
            repeatType = normalizedRepeat,
            localHour = localHour,
            localMinute = localMinute,
            timezoneId = tz.id,
            remainingOccurrences = effectiveRemaining,
            scheduledForMs = scheduledForMs
        )

        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && !alarmManager.canScheduleExactAlarms()) {
            Log.w(TAG, "Exact alarm permission not granted; falling back to inexact allow-while-idle (accuracy reduced).")
            if (context is android.app.Activity) {
                try {
                    val intent = Intent(Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM).apply {
                        data = Uri.parse("package:${context.packageName}")
                    }
                    context.startActivity(intent)
                } catch (e: Exception) {
                    Log.w(TAG, "Unable to open exact alarm settings", e)
                }
            }
        }

        // Persist before arming so reboot/crash always has the latest schedule state.
        saveAlarm(context, effectiveRecord)

        val intent = Intent(context, AlarmReceiver::class.java).apply {
            putExtra("alarm_id", effectiveRecord.id)
            putExtra("root_task_id", rootId)
            putExtra("alarm_title", effectiveRecord.title)
            putExtra("dosage", effectiveRecord.dosage)
            putExtra("instructions", effectiveRecord.instructions)
            putExtra("scheduled_for_ms", scheduledForMs)
            putExtra("snooze_count", effectiveRecord.snoozeCount)
            putExtra("max_snoozes", effectiveRecord.maxSnoozes)
            putExtra("snooze_minutes", effectiveRecord.snoozeMinutes)
            putExtra("type", "ALARM_TRIGGER")
        }

        val pendingIntent = PendingIntent.getBroadcast(
            context,
            requestCodeFor("main", effectiveRecord.id),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val showIntent = Intent(context, MainActivity::class.java).apply {
            putExtra("alarm_id", effectiveRecord.id)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val showPendingIntent = PendingIntent.getActivity(
            context,
            requestCodeFor("show_clock", effectiveRecord.id),
            showIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val info = AlarmManager.AlarmClockInfo(effectiveRecord.triggerTime, showPendingIntent)
        try {
            alarmManager.setAlarmClock(info, pendingIntent)
            Log.d(TAG, "Alarm scheduled (setAlarmClock) id=${effectiveRecord.id} at=${effectiveRecord.triggerTime} repeat=${effectiveRecord.repeatType}")
        } catch (e: SecurityException) {
            Log.e(TAG, "SecurityException in setAlarmClock; falling back", e)
            try {
                AlarmManagerCompat.setExactAndAllowWhileIdle(
                    alarmManager,
                    AlarmManager.RTC_WAKEUP,
                    effectiveRecord.triggerTime,
                    pendingIntent
                )
            } catch (exactErr: SecurityException) {
                Log.w(TAG, "Exact fallback denied; using setAndAllowWhileIdle", exactErr)
                AlarmManagerCompat.setAndAllowWhileIdle(
                    alarmManager,
                    AlarmManager.RTC_WAKEUP,
                    effectiveRecord.triggerTime,
                    pendingIntent
                )
            }
        }

        // Schedule / cancel advance notification so edits never leave stale reminders.
        if (!isSnoozeId(effectiveRecord.id)) {
            val advanceTime = effectiveRecord.triggerTime - ADVANCE_LEAD_MS
            if (advanceTime > now) {
                scheduleAdvanceNotification(context, effectiveRecord.id, advanceTime, effectiveRecord.title)
            } else {
                cancelAdvanceNotification(context, effectiveRecord.id)
            }
        }

        return true
    }

    @JvmStatic
    fun scheduleAdvanceNotification(context: Context, alarmId: String, triggerTime: Long, title: String) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager

        val intent = Intent(context, AlarmReceiver::class.java).apply {
            putExtra("alarm_id", alarmId)
            putExtra("alarm_title", title)
            putExtra("type", "ADVANCE_NOTIFICATION")
        }

        val pendingIntent = PendingIntent.getBroadcast(
            context,
            requestCodeFor("advance", alarmId),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val canExact = Build.VERSION.SDK_INT < Build.VERSION_CODES.S || alarmManager.canScheduleExactAlarms()
        if (canExact) {
            try {
                AlarmManagerCompat.setExactAndAllowWhileIdle(
                    alarmManager,
                    AlarmManager.RTC_WAKEUP,
                    triggerTime,
                    pendingIntent
                )
            } catch (_: SecurityException) {
                AlarmManagerCompat.setAndAllowWhileIdle(
                    alarmManager,
                    AlarmManager.RTC_WAKEUP,
                    triggerTime,
                    pendingIntent
                )
            }
        } else {
            AlarmManagerCompat.setAndAllowWhileIdle(
                alarmManager,
                AlarmManager.RTC_WAKEUP,
                triggerTime,
                pendingIntent
            )
        }
        Log.d(TAG, "Advance notification scheduled for $alarmId at $triggerTime (exact=$canExact)")
    }

    @JvmStatic
    fun cancelAdvanceNotification(context: Context, alarmId: String) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val intent = Intent(context, AlarmReceiver::class.java)
        val advancePendingIntent = PendingIntent.getBroadcast(
            context,
            requestCodeFor("advance", alarmId),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        alarmManager.cancel(advancePendingIntent)
        advancePendingIntent.cancel()
    }

    @JvmStatic
    fun cancel(context: Context, alarmId: String, versionMs: Long? = null) {
        val rootId = rootAlarmId(alarmId)
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val idsToCancel = linkedSetOf(
            alarmId,
            rootId,
            snoozeIdFor(rootId),
            "snooze_$rootId",
            "snooze_snooze_$rootId"
        )

        // Also sweep any persisted nested legacy snooze entries matching rootId.
        val arr = parseJsonArraySafe(readAlarmsJson(context))
        for (i in 0 until arr.length()) {
            val existingId = arr.optJSONObject(i)?.optString("id") ?: continue
            if (rootAlarmId(existingId) == rootId) {
                idsToCancel.add(existingId)
            }
        }

        val baseIntent = Intent(context, AlarmReceiver::class.java)
        for (id in idsToCancel) {
            val pi = PendingIntent.getBroadcast(
                context,
                requestCodeFor("main", id),
                baseIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            alarmManager.cancel(pi)
            pi.cancel()
            cancelAdvanceNotification(context, id)
            removeAlarm(context, id)
        }

        // Dismiss any leftover missed-dose notification for this root task.
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            nm?.cancel(requestCodeFor("missed_notif", rootId))
            nm?.cancel(requestCodeFor("advance_notif", rootId))
        } catch (_: Exception) {}

        if (versionMs != null && versionMs > 0L) {
            recordTombstone(context, rootId, versionMs)
        }
        Log.d(TAG, "Canceled alarm + advance + all snoozes for root=$rootId")
    }

    @JvmStatic
    fun cancelSnoozesOnly(context: Context, alarmId: String) {
        val rootId = rootAlarmId(alarmId)
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val baseIntent = Intent(context, AlarmReceiver::class.java)
        val arr = parseJsonArraySafe(readAlarmsJson(context))
        val snoozeIds = linkedSetOf(snoozeIdFor(rootId), "snooze_$rootId", "snooze_snooze_$rootId")
        for (i in 0 until arr.length()) {
            val existingId = arr.optJSONObject(i)?.optString("id") ?: continue
            if (isSnoozeId(existingId) && rootAlarmId(existingId) == rootId) {
                snoozeIds.add(existingId)
            }
        }
        for (sid in snoozeIds) {
            val pi = PendingIntent.getBroadcast(
                context,
                requestCodeFor("main", sid),
                baseIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            alarmManager.cancel(pi)
            pi.cancel()
            removeAlarm(context, sid)
        }
    }

    /**
     * Reconciles the local AlarmManager state to exactly match the authoritative
     * server [snapshot] (used on login, resume, reconnect, Force Stop recovery, and `sync_schedules`).
     */
    @JvmStatic
    fun syncSnapshot(
        context: Context,
        snapshot: List<AlarmScheduleRecord>,
        preserveExistingEvents: Boolean = false
    ): Map<String, Int> {
        val incomingRootIds = snapshot.map { rootAlarmId(it.id) }.toSet()
        val existingArr = parseJsonArraySafe(readAlarmsJson(context))
        var removed = 0
        var scheduled = 0
        var skippedPast = 0

        for (i in 0 until existingArr.length()) {
            val existing = existingArr.optJSONObject(i) ?: continue
            val existingId = existing.optString("id")
            if (existingId.isBlank()) continue
            val root = rootAlarmId(existingId)
            // Never wipe local event_* alarms when a partial sync failed to fetch /events.
            if (preserveExistingEvents && root.startsWith("event_")) {
                continue
            }
            if (root !in incomingRootIds) {
                cancel(context, existingId)
                removed++
            }
        }

        for (record in snapshot) {
            val ok = scheduleRecord(context, record, skipIfPast = true, emitMissedIfPast = false)
            if (ok) scheduled++ else skippedPast++
        }

        Log.i(TAG, "syncSnapshot complete: scheduled=$scheduled removed=$removed skippedPast=$skippedPast")
        return mapOf("scheduled" to scheduled, "removed" to removed, "skippedPast" to skippedPast)
    }

    /**
     * Cancels every persisted alarm, advance notification, and snooze, stops any
     * active ringing AlarmService, and wipes both CE and DE alarm stores.
     */
    @JvmStatic
    fun addPendingHandledSosId(context: Context, sosAlertId: String) {
        val clean = sosAlertId.trim()
        if (clean.isEmpty() || !isUserUnlocked(context)) return
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val arr = parseJsonArraySafe(prefs.getString(KEY_PENDING_HANDLED_SOS_IDS, "[]"))
        for (i in 0 until arr.length()) {
            if (arr.optString(i) == clean) return
        }
        arr.put(clean)
        val trimmed = JSONArray()
        val start = (arr.length() - MAX_PENDING_HANDLED_SOS).coerceAtLeast(0)
        for (i in start until arr.length()) trimmed.put(arr.getString(i))
        prefs.edit().putString(KEY_PENDING_HANDLED_SOS_IDS, trimmed.toString()).commit()
    }

    @JvmStatic
    fun getPendingHandledSosIds(context: Context): Set<String> {
        if (!isUserUnlocked(context)) return emptySet()
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val arr = parseJsonArraySafe(prefs.getString(KEY_PENDING_HANDLED_SOS_IDS, "[]"))
        val out = linkedSetOf<String>()
        for (i in 0 until arr.length()) {
            val id = arr.optString(i).trim()
            if (id.isNotEmpty()) out.add(id)
        }
        return out
    }

    @JvmStatic
    fun clearPendingHandledSosIds(context: Context, idsToClear: Set<String>) {
        if (idsToClear.isEmpty() || !isUserUnlocked(context)) return
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val arr = parseJsonArraySafe(prefs.getString(KEY_PENDING_HANDLED_SOS_IDS, "[]"))
        val remaining = JSONArray()
        for (i in 0 until arr.length()) {
            val id = arr.optString(i).trim()
            if (id.isNotEmpty() && !idsToClear.contains(id)) {
                remaining.put(id)
            }
        }
        if (remaining.length() == 0) {
            prefs.edit().remove(KEY_PENDING_HANDLED_SOS_IDS).commit()
        } else {
            prefs.edit().putString(KEY_PENDING_HANDLED_SOS_IDS, remaining.toString()).commit()
        }
    }

    @JvmStatic
    fun clearAll(context: Context) {
        try {
            val arr = parseJsonArraySafe(readAlarmsJson(context))
            val ids = mutableListOf<String>()
            for (i in 0 until arr.length()) {
                val id = arr.optJSONObject(i)?.optString("id") ?: ""
                if (id.isNotBlank()) ids.add(id)
            }
            for (id in ids) {
                cancel(context, id)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error cancelling alarms during clearAll", e)
        }

        try {
            val stopIntent = Intent(context, AlarmService::class.java).apply {
                action = AlarmService.ACTION_STOP_ALL
            }
            context.startService(stopIntent)
        } catch (_: Exception) {}

        if (isUserUnlocked(context)) {
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).edit().clear().commit()
        }
        try {
            dpsPrefs(context).edit().clear().commit()
        } catch (_: Exception) {}
        Log.i(TAG, "Cleared all scheduled alarms, pending acks, and outbox")
    }

    /**
     * Reschedules the next occurrence of a repeating alarm (including Day 2 of `tomorrow`)
     * immediately after it fires. Never reschedules snooze alarms.
     */
    @JvmStatic
    fun rescheduleNextAfterTrigger(context: Context, alarmId: String) {
        if (isSnoozeId(alarmId)) {
            removeAlarm(context, alarmId)
            return
        }
        val alarmsArray = parseJsonArraySafe(readAlarmsJson(context))

        for (i in 0 until alarmsArray.length()) {
            val alarm = alarmsArray.optJSONObject(i) ?: continue
            if (alarm.optString("id") != alarmId) continue

            val record = jsonToRecord(alarm) ?: continue
            val repeatType = record.repeatType

            if (repeatType == "none") {
                removeAlarm(context, alarmId)
                return
            }

            if (repeatType == "tomorrow") {
                val remaining = record.remainingOccurrences ?: 0
                if (remaining <= 0) {
                    removeAlarm(context, alarmId)
                    return
                }
                val tz = TimeZone.getDefault()
                val cal = Calendar.getInstance(tz).apply {
                    timeInMillis = record.triggerTime
                    add(Calendar.DAY_OF_YEAR, 1)
                    record.localHour?.let { set(Calendar.HOUR_OF_DAY, it) }
                    record.localMinute?.let { set(Calendar.MINUTE, it) }
                    set(Calendar.SECOND, 0)
                    set(Calendar.MILLISECOND, 0)
                }
                scheduleRecord(
                    context,
                    record.copy(
                        triggerTime = cal.timeInMillis,
                        scheduledForMs = cal.timeInMillis,
                        timezoneId = tz.id,
                        remainingOccurrences = remaining - 1
                    ),
                    skipIfPast = false
                )
                Log.i(TAG, "Scheduled Day 2 for 'tomorrow' alarm $alarmId at ${cal.timeInMillis}")
                return
            }

            val repeatDaysJson = JSONArray(record.repeatDays)
            val now = System.currentTimeMillis()
            val nextTime = calculateNextOccurrence(
                lastTime = record.triggerTime,
                repeatType = repeatType,
                repeatDays = repeatDaysJson,
                nowMillis = now,
                timeZone = TimeZone.getDefault(),
                localHour = record.localHour,
                localMinute = record.localMinute
            )
            if (nextTime <= 0L || nextTime <= now) {
                Log.w(TAG, "No valid next occurrence for repeating alarm $alarmId ($repeatType); removing invalid entry")
                removeAlarm(context, alarmId)
                return
            }

            scheduleRecord(
                context,
                record.copy(
                    triggerTime = nextTime,
                    scheduledForMs = nextTime,
                    timezoneId = TimeZone.getDefault().id
                ),
                skipIfPast = false
            )
            Log.i(TAG, "Rescheduled next occurrence for $alarmId at $nextTime")
            return
        }
    }

    /**
     * Re-arms all persisted alarms after boot, Direct Boot, package update, clock change,
     * timezone change, or exact-alarm permission change. Fault-isolated per alarm entry.
     */
    @JvmStatic
    @JvmOverloads
    fun rescheduleAll(context: Context, isTimezoneChange: Boolean = false) {
        val alarmsArray = parseJsonArraySafe(readAlarmsJson(context))
        Log.d(TAG, "Rescheduling ${alarmsArray.length()} alarm(s) (tzChange=$isTimezoneChange)")

        val now = System.currentTimeMillis()
        val currentTz = TimeZone.getDefault()

        for (i in 0 until alarmsArray.length()) {
            try {
                val obj = alarmsArray.optJSONObject(i) ?: continue
                val record = jsonToRecord(obj) ?: continue
                var triggerTime = record.triggerTime

                // Re-project wall-clock time into the current timezone if TZ changed.
                if (record.localHour != null && record.localMinute != null &&
                    !isSnoozeId(record.id) &&
                    record.timezoneId != null && record.timezoneId != currentTz.id
                ) {
                    val oldCal = Calendar.getInstance(TimeZone.getTimeZone(record.timezoneId)).apply {
                        timeInMillis = record.triggerTime
                    }
                    val newCal = Calendar.getInstance(currentTz).apply {
                        set(Calendar.YEAR, oldCal.get(Calendar.YEAR))
                        set(Calendar.MONTH, oldCal.get(Calendar.MONTH))
                        set(Calendar.DAY_OF_MONTH, oldCal.get(Calendar.DAY_OF_MONTH))
                        set(Calendar.HOUR_OF_DAY, record.localHour)
                        set(Calendar.MINUTE, record.localMinute)
                        set(Calendar.SECOND, 0)
                        set(Calendar.MILLISECOND, 0)
                    }
                    triggerTime = newCal.timeInMillis
                }

                if (triggerTime < now - PAST_GRACE_MS) {
                    // On timezone travel (TIMEZONE_CHANGED), re-anchor repeating alarms
                    // to the new timezone WITHOUT emitting false "missed" dose alerts!
                    if (isTimezoneChange && record.repeatType in setOf("daily", "weekly", "custom")) {
                        val nextInNewTz = calculateNextOccurrence(
                            lastTime = triggerTime,
                            repeatType = record.repeatType,
                            repeatDays = JSONArray(record.repeatDays),
                            nowMillis = now,
                            timeZone = currentTz,
                            localHour = record.localHour,
                            localMinute = record.localMinute
                        )
                        if (nextInNewTz > now) {
                            scheduleRecord(
                                context,
                                record.copy(
                                    triggerTime = nextInNewTz,
                                    scheduledForMs = nextInNewTz,
                                    timezoneId = currentTz.id
                                ),
                                skipIfPast = false
                            )
                        }
                        continue
                    }

                    val isOneShot = record.repeatType == "none" ||
                        isSnoozeId(record.id) ||
                        (record.repeatType == "tomorrow" && (record.remainingOccurrences ?: 0) <= 0)

                    if (isOneShot) {
                        Log.i(TAG, "Expired past one-time alarm ${record.id}; recording missed & removing.")
                        enqueueDoseEvent(
                            context = context,
                            alarmId = record.id,
                            rootTaskId = rootAlarmId(record.id),
                            title = record.title,
                            scheduledForMs = record.scheduledForMs ?: record.triggerTime,
                            action = "missed",
                            actedAtMs = now,
                            snoozeCount = record.snoozeCount
                        )
                        removeAlarm(context, record.id)
                        continue
                    }

                    if (record.repeatType == "tomorrow" && (record.remainingOccurrences ?: 0) > 0) {
                        val nextDay = Calendar.getInstance(currentTz).apply {
                            timeInMillis = triggerTime
                            add(Calendar.DAY_OF_YEAR, 1)
                            record.localHour?.let { set(Calendar.HOUR_OF_DAY, it) }
                            record.localMinute?.let { set(Calendar.MINUTE, it) }
                            set(Calendar.SECOND, 0)
                            set(Calendar.MILLISECOND, 0)
                        }.timeInMillis
                        if (nextDay > now - PAST_GRACE_MS) {
                            enqueueDoseEvent(
                                context = context,
                                alarmId = record.id,
                                rootTaskId = rootAlarmId(record.id),
                                title = record.title,
                                scheduledForMs = record.triggerTime,
                                action = "missed",
                                actedAtMs = now,
                                snoozeCount = 0
                            )
                            scheduleRecord(
                                context,
                                record.copy(
                                    triggerTime = nextDay,
                                    scheduledForMs = nextDay,
                                    timezoneId = currentTz.id,
                                    remainingOccurrences = 0
                                ),
                                skipIfPast = false
                            )
                        } else {
                            // Both Day 1 and Day 2 expired during downtime -> record Day 1 and Day 2.
                            enqueueDoseEvent(
                                context = context,
                                alarmId = record.id,
                                rootTaskId = rootAlarmId(record.id),
                                title = record.title,
                                scheduledForMs = record.triggerTime,
                                action = "missed",
                                actedAtMs = now,
                                snoozeCount = 0
                            )
                            enqueueDoseEvent(
                                context = context,
                                alarmId = record.id,
                                rootTaskId = rootAlarmId(record.id),
                                title = record.title,
                                scheduledForMs = nextDay,
                                action = "missed",
                                actedAtMs = now,
                                snoozeCount = 0
                            )
                            removeAlarm(context, record.id)
                        }
                        continue
                    }

                    // Repeating alarm missed during downtime: log missed and advance to next occurrence.
                    enqueueDoseEvent(
                        context = context,
                        alarmId = record.id,
                        rootTaskId = rootAlarmId(record.id),
                        title = record.title,
                        scheduledForMs = triggerTime,
                        action = "missed",
                        actedAtMs = now,
                        snoozeCount = 0
                    )
                    triggerTime = calculateNextOccurrence(
                        lastTime = triggerTime,
                        repeatType = record.repeatType,
                        repeatDays = JSONArray(record.repeatDays),
                        nowMillis = now,
                        timeZone = currentTz,
                        localHour = record.localHour,
                        localMinute = record.localMinute
                    )
                    if (triggerTime <= now) {
                        Log.w(TAG, "Skipping alarm ${record.id}: no valid next occurrence for repeatType=${record.repeatType}")
                        continue
                    }
                }

                scheduleRecord(
                    context,
                    record.copy(
                        triggerTime = triggerTime,
                        timezoneId = currentTz.id,
                        scheduledForMs = if (isSnoozeId(record.id)) record.scheduledForMs else triggerTime
                    ),
                    skipIfPast = false
                )
            } catch (e: Exception) {
                Log.e(TAG, "Failed rescheduling alarm index $i; continuing with remaining alarms", e)
            }
        }
    }

    /**
     * Computes the strictly future next occurrence after [lastTime] and [nowMillis].
     * Preserves local wall-clock time across DST boundaries.
     */
    internal fun calculateNextOccurrence(
        lastTime: Long,
        repeatType: String,
        repeatDays: JSONArray,
        nowMillis: Long = System.currentTimeMillis(),
        timeZone: TimeZone = TimeZone.getDefault(),
        localHour: Int? = null,
        localMinute: Int? = null
    ): Long {
        val calendar = Calendar.getInstance(timeZone)
        calendar.timeInMillis = lastTime
        if (localHour != null) calendar.set(Calendar.HOUR_OF_DAY, localHour)
        if (localMinute != null) calendar.set(Calendar.MINUTE, localMinute)
        calendar.set(Calendar.SECOND, 0)
        calendar.set(Calendar.MILLISECOND, 0)

        val minTarget = maxOf(lastTime, nowMillis)
        val maxIterations = 370
        var iterations = 0

        when (repeatType) {
            "daily" -> {
                while (calendar.timeInMillis <= minTarget && iterations < maxIterations) {
                    calendar.add(Calendar.DAY_OF_YEAR, 1)
                    if (localHour != null) calendar.set(Calendar.HOUR_OF_DAY, localHour)
                    if (localMinute != null) calendar.set(Calendar.MINUTE, localMinute)
                    iterations++
                }
            }
            "weekly" -> {
                while (calendar.timeInMillis <= minTarget && iterations < 60) {
                    calendar.add(Calendar.WEEK_OF_YEAR, 1)
                    if (localHour != null) calendar.set(Calendar.HOUR_OF_DAY, localHour)
                    if (localMinute != null) calendar.set(Calendar.MINUTE, localMinute)
                    iterations++
                }
            }
            "custom" -> {
                val daysList = jsonArrayToList(repeatDays)
                    .map { it.lowercase(Locale.US).trim() }
                    .filter { it.isNotEmpty() }
                if (daysList.isEmpty()) {
                    Log.w(TAG, "Custom repeat has empty repeatDays; aborting.")
                    return -1L
                }
                while ((calendar.timeInMillis <= minTarget || !isDayMatch(calendar, daysList)) && iterations < maxIterations) {
                    calendar.add(Calendar.DAY_OF_YEAR, 1)
                    if (localHour != null) calendar.set(Calendar.HOUR_OF_DAY, localHour)
                    if (localMinute != null) calendar.set(Calendar.MINUTE, localMinute)
                    iterations++
                }
                if (iterations >= maxIterations) {
                    Log.w(TAG, "No matching custom repeat day found within $maxIterations days.")
                    return -1L
                }
            }
            else -> return -1L
        }
        return calendar.timeInMillis
    }

    private fun isDayMatch(calendar: Calendar, days: List<String>): Boolean {
        val dayOfWeek = when (calendar.get(Calendar.DAY_OF_WEEK)) {
            Calendar.MONDAY -> "mon"
            Calendar.TUESDAY -> "tue"
            Calendar.WEDNESDAY -> "wed"
            Calendar.THURSDAY -> "thu"
            Calendar.FRIDAY -> "fri"
            Calendar.SATURDAY -> "sat"
            Calendar.SUNDAY -> "sun"
            else -> ""
        }
        return days.contains(dayOfWeek)
    }

    // ------------------------------------------------------------------------
    // Durable Dose Outbox (taken / snoozed / dismissed / missed)
    // ------------------------------------------------------------------------

    @JvmStatic
    fun enqueueDoseEvent(
        context: Context,
        alarmId: String,
        rootTaskId: String,
        title: String,
        scheduledForMs: Long,
        action: String,
        actedAtMs: Long = System.currentTimeMillis(),
        snoozeCount: Int = 0,
        clientEventId: String = UUID.randomUUID().toString()
    ): JSONObject {
        val normalizedRoot = rootAlarmId(rootTaskId)
        val effectiveScheduled = if (scheduledForMs > 0L) scheduledForMs else actedAtMs
        val localDate = formatLocalDate(effectiveScheduled)

        val event = JSONObject().apply {
            put("client_event_id", clientEventId)
            put("alarm_id", alarmId)
            put("root_task_id", normalizedRoot)
            put("title", stripSnoozePrefix(title))
            put("scheduled_for_ms", effectiveScheduled)
            put("local_date", localDate)
            put("action", action)
            put("acted_at_ms", actedAtMs)
            put("snooze_count", snoozeCount)
        }

        if (action == "taken" || action == "dismissed") {
            markOccurrenceActed(context, normalizedRoot, effectiveScheduled)
        }

        if (!isUserUnlocked(context)) {
            // Buffer in DPS until unlocked.
            synchronized(outboxLock) {
                val dps = dpsPrefs(context)
                val arr = parseJsonArraySafe(dps.getString(KEY_DOSE_OUTBOX, "[]"))
                arr.put(event)
                dps.edit().putString(KEY_DOSE_OUTBOX, trimOutbox(arr).toString()).commit()
            }
            return event
        }

        synchronized(outboxLock) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val arr = parseJsonArraySafe(prefs.getString(KEY_DOSE_OUTBOX, "[]"))
            // Merge any DPS-buffered events first.
            drainDpsOutboxInto(context, arr)
            var duplicate = false
            for (i in 0 until arr.length()) {
                if (arr.optJSONObject(i)?.optString("client_event_id") == clientEventId) {
                    duplicate = true
                    break
                }
            }
            if (!duplicate) {
                arr.put(event)
            }
            prefs.edit().putString(KEY_DOSE_OUTBOX, trimOutbox(arr).toString()).commit()

            // Keep legacy pending_taken_ids mirrored for backward compatibility on `taken`.
            if (action == "taken" && normalizedRoot.isNotEmpty() && normalizedRoot != "unknown") {
                val existingTaken = prefs.getStringSet(KEY_PENDING_TAKEN_IDS, emptySet())?.toMutableSet()
                    ?: mutableSetOf()
                existingTaken.add(normalizedRoot)
                prefs.edit().putStringSet(KEY_PENDING_TAKEN_IDS, existingTaken).commit()
            }
        }

        return event
    }

    private fun drainDpsOutboxInto(context: Context, target: JSONArray): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return false
        return try {
            val dps = dpsPrefs(context)
            val raw = dps.getString(KEY_DOSE_OUTBOX, null) ?: return false
            val dpsArr = parseJsonArraySafe(raw)
            if (dpsArr.length() == 0) return false
            val existingIds = mutableSetOf<String>()
            for (i in 0 until target.length()) {
                val eid = target.optJSONObject(i)?.optString("client_event_id").orEmpty()
                if (eid.isNotBlank()) existingIds.add(eid)
            }
            var added = false
            for (i in 0 until dpsArr.length()) {
                val obj = dpsArr.optJSONObject(i) ?: continue
                val eid = obj.optString("client_event_id")
                if (eid.isBlank() || existingIds.add(eid)) {
                    target.put(obj)
                    added = true
                }
            }
            dps.edit().remove(KEY_DOSE_OUTBOX).commit()
            added
        } catch (_: Exception) {
            false
        }
    }

    @JvmStatic
    fun getPendingDoseEvents(context: Context): JSONArray {
        synchronized(outboxLock) {
            if (!isUserUnlocked(context)) {
                return parseJsonArraySafe(dpsPrefs(context).getString(KEY_DOSE_OUTBOX, "[]"))
            }
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val arr = parseJsonArraySafe(prefs.getString(KEY_DOSE_OUTBOX, "[]"))
            val drained = drainDpsOutboxInto(context, arr)
            if (drained) {
                // Persist into CE prefs so a Flutter crash cannot lose drained DPS events.
                prefs.edit().putString(KEY_DOSE_OUTBOX, trimOutbox(arr).toString()).commit()
            }
            return arr
        }
    }

    @JvmStatic
    fun updateDoseOutboxItem(
        context: Context,
        clientEventId: String,
        rpcConfirmed: Boolean,
        fcmPending: Boolean,
        retryCount: Int
    ) {
        if (clientEventId.isBlank() || !isUserUnlocked(context)) return
        synchronized(outboxLock) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val arr = parseJsonArraySafe(prefs.getString(KEY_DOSE_OUTBOX, "[]"))
            var changed = false
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                if (item.optString("client_event_id") == clientEventId) {
                    item.put("rpc_confirmed", rpcConfirmed)
                    item.put("fcm_pending", fcmPending)
                    item.put("retry_count", retryCount)
                    changed = true
                    break
                }
            }
            if (changed) {
                prefs.edit().putString(KEY_DOSE_OUTBOX, arr.toString()).commit()
            }
        }
    }

    @JvmStatic
    fun getPendingTakenAlarmIds(context: Context): List<String> {
        if (!isUserUnlocked(context)) return emptyList()
        synchronized(outboxLock) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            return prefs.getStringSet(KEY_PENDING_TAKEN_IDS, emptySet())
                ?.toList()
                ?: emptyList()
        }
    }

    @JvmStatic
    fun clearPendingTakenAlarmIds(context: Context, idsToClear: Set<String>) {
        if (idsToClear.isEmpty() || !isUserUnlocked(context)) return
        synchronized(outboxLock) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val existing = prefs.getStringSet(KEY_PENDING_TAKEN_IDS, emptySet())
                ?.toMutableSet()
                ?: mutableSetOf()
            if (existing.removeAll(idsToClear)) {
                prefs.edit().putStringSet(KEY_PENDING_TAKEN_IDS, existing).commit()
            }
        }
    }

    /**
     * Atomically claims pending `dose_outbox` entries not currently leased by another
     * thread/isolate (native `AlarmSyncHelper` or Flutter `AlarmSyncService`).
     * Persists lease expiration timestamps synchronously so concurrent flushers cannot
     * double-send `record_dose_event` or Caregiver FCM notifications.
     */
    @JvmStatic
    fun claimPendingDoseEvents(
        context: Context,
        leaseMs: Long = DEFAULT_OUTBOX_LEASE_MS,
        nowMs: Long = System.currentTimeMillis()
    ): JSONArray {
        synchronized(outboxLock) {
            val claimed = JSONArray()
            if (!isUserUnlocked(context)) return claimed

            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val arr = parseJsonArraySafe(prefs.getString(KEY_DOSE_OUTBOX, "[]"))
            drainDpsOutboxInto(context, arr)
            if (arr.length() == 0) return claimed

            // Persist merged DPS events before leasing.
            val inFlightObj = try {
                JSONObject(prefs.getString(KEY_OUTBOX_IN_FLIGHT, "{}") ?: "{}")
            } catch (_: Exception) {
                JSONObject()
            }

            // Prune expired leases.
            val activeInFlight = JSONObject()
            val pendingIds = mutableSetOf<String>()
            for (i in 0 until arr.length()) {
                val eid = arr.optJSONObject(i)?.optString("client_event_id") ?: ""
                if (eid.isNotBlank()) pendingIds.add(eid)
            }
            val keys = inFlightObj.keys()
            while (keys.hasNext()) {
                val k = keys.next()
                val exp = inFlightObj.optLong(k, 0L)
                if (exp > nowMs && k in pendingIds) {
                    activeInFlight.put(k, exp)
                }
            }

            val leaseUntil = nowMs + leaseMs.coerceAtLeast(1_000L)
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                val eid = item.optString("client_event_id")
                if (eid.isBlank()) {
                    claimed.put(item)
                    continue
                }
                if (activeInFlight.optLong(eid, 0L) > nowMs) {
                    continue
                }
                activeInFlight.put(eid, leaseUntil)
                claimed.put(item)
            }

            prefs.edit()
                .putString(KEY_DOSE_OUTBOX, trimOutbox(arr).toString())
                .putString(KEY_OUTBOX_IN_FLIGHT, activeInFlight.toString())
                .commit()

            return claimed
        }
    }

    @JvmStatic
    fun releaseDoseEventClaims(context: Context, clientEventIds: Set<String>) {
        if (clientEventIds.isEmpty() || !isUserUnlocked(context)) return
        synchronized(outboxLock) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val inFlightObj = try {
                JSONObject(prefs.getString(KEY_OUTBOX_IN_FLIGHT, "{}") ?: "{}")
            } catch (_: Exception) {
                JSONObject()
            }
            var changed = false
            for (eid in clientEventIds) {
                if (inFlightObj.has(eid)) {
                    inFlightObj.remove(eid)
                    changed = true
                }
            }
            if (changed) {
                prefs.edit().putString(KEY_OUTBOX_IN_FLIGHT, inFlightObj.toString()).commit()
            }
        }
    }

    /**
     * Atomically reserves the right to send a Caregiver FCM notification for [clientEventId].
     * Returns `false` if a notification for this exact event was already sent or reserved.
     */
    @JvmStatic
    fun tryClaimDoseNotification(context: Context, clientEventId: String): Boolean {
        if (clientEventId.isBlank()) return true
        if (!isUserUnlocked(context)) return true
        synchronized(outboxLock) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val arr = parseJsonArraySafe(prefs.getString(KEY_SENT_DOSE_NOTIF_IDS, "[]"))
            for (i in 0 until arr.length()) {
                if (arr.optString(i) == clientEventId) return false
            }
            arr.put(clientEventId)
            val trimmed = JSONArray()
            val start = (arr.length() - MAX_SENT_DOSE_NOTIF_IDS).coerceAtLeast(0)
            for (i in start until arr.length()) trimmed.put(arr.getString(i))
            prefs.edit().putString(KEY_SENT_DOSE_NOTIF_IDS, trimmed.toString()).commit()
            return true
        }
    }

    @JvmStatic
    fun releaseDoseNotificationClaim(context: Context, clientEventId: String) {
        if (clientEventId.isBlank() || !isUserUnlocked(context)) return
        synchronized(outboxLock) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val arr = parseJsonArraySafe(prefs.getString(KEY_SENT_DOSE_NOTIF_IDS, "[]"))
            val kept = JSONArray()
            var changed = false
            for (i in 0 until arr.length()) {
                val id = arr.optString(i)
                if (id == clientEventId) {
                    changed = true
                } else if (id.isNotBlank()) {
                    kept.put(id)
                }
            }
            if (changed) {
                prefs.edit().putString(KEY_SENT_DOSE_NOTIF_IDS, kept.toString()).commit()
            }
        }
    }

    @JvmStatic
    fun clearPendingDoseEvents(context: Context, clientEventIds: Set<String>) {
        if (clientEventIds.isEmpty() || !isUserUnlocked(context)) return
        synchronized(outboxLock) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val arr = parseJsonArraySafe(prefs.getString(KEY_DOSE_OUTBOX, "[]"))
            val kept = JSONArray()
            val clearedRoots = mutableSetOf<String>()
            for (i in 0 until arr.length()) {
                val item = arr.optJSONObject(i) ?: continue
                val eid = item.optString("client_event_id")
                if (eid in clientEventIds) {
                    if (item.optString("action") == "taken") {
                        clearedRoots.add(item.optString("root_task_id"))
                    }
                } else {
                    kept.put(item)
                }
            }
            val inFlightObj = try {
                JSONObject(prefs.getString(KEY_OUTBOX_IN_FLIGHT, "{}") ?: "{}")
            } catch (_: Exception) {
                JSONObject()
            }
            for (eid in clientEventIds) {
                inFlightObj.remove(eid)
            }
            prefs.edit()
                .putString(KEY_DOSE_OUTBOX, kept.toString())
                .putString(KEY_OUTBOX_IN_FLIGHT, inFlightObj.toString())
                .commit()
            val stillPendingRoots = mutableSetOf<String>()
            for (i in 0 until kept.length()) {
                val item = kept.optJSONObject(i) ?: continue
                if (item.optString("action") == "taken") {
                    stillPendingRoots.add(item.optString("root_task_id"))
                }
            }
            // Clear a root from legacy pending_taken_ids ONLY when no sibling occurrence remains pending.
            val safeToClear = clearedRoots - stillPendingRoots
            if (safeToClear.isNotEmpty()) {
                val remainingTaken = prefs.getStringSet(KEY_PENDING_TAKEN_IDS, emptySet())
                    ?.toMutableSet() ?: mutableSetOf()
                remainingTaken.removeAll(safeToClear)
                prefs.edit().putStringSet(KEY_PENDING_TAKEN_IDS, remainingTaken).commit()
            }
        }
    }

    private fun trimOutbox(arr: JSONArray): JSONArray {
        if (arr.length() <= MAX_OUTBOX_EVENTS) return arr
        val trimmed = JSONArray()
        val start = arr.length() - MAX_OUTBOX_EVENTS
        for (i in start until arr.length()) trimmed.put(arr.get(i))
        return trimmed
    }

    // ------------------------------------------------------------------------
    // Alarm Readiness Diagnostics (surfaced to receiver + caregiver)
    // ------------------------------------------------------------------------

    @JvmStatic
    fun getAlarmReadiness(context: Context): Map<String, Any> {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        val am = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager

        val exactAlarmGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            alarmManager.canScheduleExactAlarms()
        } else {
            true
        }
        val fullScreenGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            nm.canUseFullScreenIntent()
        } else {
            true
        }
        val notificationsGranted = NotificationManagerCompat.from(context).areNotificationsEnabled()
        val batteryOptExempt = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            pm.isIgnoringBatteryOptimizations(context.packageName)
        } else {
            true
        }
        val alarmVolume = am.getStreamVolume(AudioManager.STREAM_ALARM)
        val alarmMaxVolume = am.getStreamMaxVolume(AudioManager.STREAM_ALARM)
        val dndBypassGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            nm.isNotificationPolicyAccessGranted
        } else {
            true
        }
        val zenMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            nm.currentInterruptionFilter
        } else {
            NotificationManager.INTERRUPTION_FILTER_ALL
        }
        val persistedCount = parseJsonArraySafe(readAlarmsJson(context)).length()
        val pendingOutboxCount = getPendingDoseEvents(context).length()

        return mapOf(
            "exactAlarmGranted" to exactAlarmGranted,
            "fullScreenGranted" to fullScreenGranted,
            "notificationsGranted" to notificationsGranted,
            "batteryOptExempt" to batteryOptExempt,
            "alarmStreamVolume" to alarmVolume,
            "alarmStreamMaxVolume" to alarmMaxVolume,
            "dndBypassGranted" to dndBypassGranted,
            "zenMode" to zenMode,
            "persistedAlarmCount" to persistedCount,
            "pendingDoseEventCount" to pendingOutboxCount,
            "manufacturer" to (Build.MANUFACTURER ?: ""),
            "model" to (Build.MODEL ?: "")
        )
    }

    // ------------------------------------------------------------------------
    // JSON Persistence Helpers
    // ------------------------------------------------------------------------

    private fun saveAlarm(context: Context, record: AlarmScheduleRecord) {
        val alarmsArray = parseJsonArraySafe(readAlarmsJson(context))
        val filtered = JSONArray()
        for (i in 0 until alarmsArray.length()) {
            val a = alarmsArray.optJSONObject(i) ?: continue
            if (a.optString("id") != record.id) {
                filtered.put(a)
            }
        }

        val newAlarm = JSONObject().apply {
            put("id", record.id)
            put("time", record.triggerTime)
            put("title", record.title)
            if (record.dosage != null) put("dosage", record.dosage) else put("dosage", JSONObject.NULL)
            if (record.instructions != null) put("instructions", record.instructions) else put("instructions", JSONObject.NULL)
            put("repeatType", record.repeatType)
            put("repeatDays", JSONArray(record.repeatDays))
            if (record.localHour != null) put("localHour", record.localHour)
            if (record.localMinute != null) put("localMinute", record.localMinute)
            if (record.timezoneId != null) put("timezoneId", record.timezoneId)
            if (record.remainingOccurrences != null) put("remainingOccurrences", record.remainingOccurrences)
            if (record.updatedAtMs != null) put("updatedAtMs", record.updatedAtMs)
            put("maxSnoozes", record.maxSnoozes)
            put("snoozeMinutes", record.snoozeMinutes)
            put("snoozeCount", record.snoozeCount)
            if (record.scheduledForMs != null) put("scheduledForMs", record.scheduledForMs)
        }
        filtered.put(newAlarm)
        writeAlarmsArray(context, filtered)
    }

    private fun removeAlarm(context: Context, id: String) {
        val alarmsArray = parseJsonArraySafe(readAlarmsJson(context))
        val filtered = JSONArray()
        for (i in 0 until alarmsArray.length()) {
            val a = alarmsArray.optJSONObject(i) ?: continue
            if (a.optString("id") != id) {
                filtered.put(a)
            }
        }
        writeAlarmsArray(context, filtered)
    }

    private fun jsonToRecord(obj: JSONObject): AlarmScheduleRecord? {
        val id = obj.optString("id").takeIf { it.isNotBlank() } ?: return null
        val triggerTime = obj.optLong("time", -1L)
        if (triggerTime <= 0L) return null
        val title = obj.optString("title", "Task Reminder").ifBlank { "Task Reminder" }
        val dosage = if (obj.has("dosage") && !obj.isNull("dosage")) obj.getString("dosage") else null
        val instructions = if (obj.has("instructions") && !obj.isNull("instructions")) obj.getString("instructions") else null
        val repeatType = obj.optString("repeatType", "none").ifBlank { "none" }
        val repeatDays = jsonArrayToList(obj.optJSONArray("repeatDays") ?: JSONArray())
        val localHour = if (obj.has("localHour") && !obj.isNull("localHour")) obj.optInt("localHour") else null
        val localMinute = if (obj.has("localMinute") && !obj.isNull("localMinute")) obj.optInt("localMinute") else null
        val timezoneId = if (obj.has("timezoneId") && !obj.isNull("timezoneId")) obj.optString("timezoneId") else null
        val remaining = if (obj.has("remainingOccurrences") && !obj.isNull("remainingOccurrences")) obj.optInt("remainingOccurrences") else null
        val updatedAtMs = if (obj.has("updatedAtMs") && !obj.isNull("updatedAtMs")) obj.optLong("updatedAtMs") else null
        val maxSnoozes = obj.optInt("maxSnoozes", DEFAULT_MAX_SNOOZES).coerceIn(0, 10)
        val snoozeMinutes = obj.optInt("snoozeMinutes", DEFAULT_SNOOZE_MINUTES).coerceIn(1, 60)
        val snoozeCount = obj.optInt("snoozeCount", 0).coerceAtLeast(0)
        val scheduledForMs = if (obj.has("scheduledForMs") && !obj.isNull("scheduledForMs")) obj.optLong("scheduledForMs") else null

        return AlarmScheduleRecord(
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
            remainingOccurrences = remaining,
            updatedAtMs = updatedAtMs,
            maxSnoozes = maxSnoozes,
            snoozeMinutes = snoozeMinutes,
            snoozeCount = snoozeCount,
            scheduledForMs = scheduledForMs
        )
    }

    private fun parseJsonArraySafe(raw: String?): JSONArray {
        if (raw.isNullOrBlank()) return JSONArray()
        return try {
            JSONArray(raw)
        } catch (e: Exception) {
            Log.e(TAG, "Corrupt alarms JSON; resetting safely", e)
            JSONArray()
        }
    }

    private fun jsonArrayToList(array: JSONArray): List<String> {
        val list = mutableListOf<String>()
        for (i in 0 until array.length()) {
            val v = array.optString(i)
            if (v.isNotBlank()) list.add(v)
        }
        return list
    }
}
