package com.example.elder_care

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.app.AlarmManagerCompat
import org.json.JSONArray
import org.json.JSONObject
import java.util.Calendar

object AlarmScheduler {
    private const val TAG = "AlarmScheduler"
    private const val PREFS_NAME = "elder_care_alarms"
    private const val KEY_ALARMS = "active_alarms"

    /**
     * Generates collision-resistant PendingIntent / notification request codes
     * so sequential task IDs ("1", "2", "3") never collide across main/advance/snooze.
     */
    @JvmStatic
    fun requestCodeFor(namespace: String, alarmId: String): Int {
        val raw = "$namespace:$alarmId".hashCode()
        return if (raw == 0) 1 else (raw and 0x7FFFFFFF)
    }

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
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            if (!alarmManager.canScheduleExactAlarms()) {
                Log.w(TAG, "Cannot schedule exact alarms; fallback will be used if needed.")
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
        }

        // Persist alarm data for reboot recovery
        saveAlarm(context, alarmId, triggerTime, title, dosage, instructions, repeatType, repeatDays)

        val intent = Intent(context, AlarmReceiver::class.java).apply {
            putExtra("alarm_id", alarmId)
            putExtra("alarm_title", title)
            putExtra("dosage", dosage)
            putExtra("instructions", instructions)
            putExtra("type", "ALARM_TRIGGER")
        }

        val pendingIntent = PendingIntent.getBroadcast(
            context,
            requestCodeFor("main", alarmId),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        // Using setAlarmClock is the most reliable way for "Clock-like" alarms
        val info = AlarmManager.AlarmClockInfo(triggerTime, pendingIntent)
        try {
            alarmManager.setAlarmClock(info, pendingIntent)
            Log.d(TAG, "Alarm scheduled using setAlarmClock for $alarmId at $triggerTime ($title)")
        } catch (e: SecurityException) {
            Log.e(TAG, "SecurityException scheduling exact alarm; falling back to inexact allow-while-idle", e)
            try {
                AlarmManagerCompat.setExactAndAllowWhileIdle(
                    alarmManager,
                    AlarmManager.RTC_WAKEUP,
                    triggerTime,
                    pendingIntent
                )
            } catch (exactErr: SecurityException) {
                Log.w(TAG, "Exact alarm fallback denied; using setAndAllowWhileIdle", exactErr)
                AlarmManagerCompat.setAndAllowWhileIdle(
                    alarmManager,
                    AlarmManager.RTC_WAKEUP,
                    triggerTime,
                    pendingIntent
                )
            }
        }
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

        // For advance notifications, we don't need setAlarmClock, setAndAllowWhileIdle is enough
        AlarmManagerCompat.setAndAllowWhileIdle(
            alarmManager,
            AlarmManager.RTC_WAKEUP,
            triggerTime,
            pendingIntent
        )
        Log.d(TAG, "Advance notification scheduled for $alarmId at $triggerTime")
    }

    @JvmStatic
    fun cancel(context: Context, alarmId: String) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager

        val intent = Intent(context, AlarmReceiver::class.java)

        val pendingIntent = PendingIntent.getBroadcast(
            context,
            requestCodeFor("main", alarmId),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val advancePendingIntent = PendingIntent.getBroadcast(
            context,
            requestCodeFor("advance", alarmId),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val snoozeId = "snooze_$alarmId"
        val snoozePendingIntent = PendingIntent.getBroadcast(
            context,
            requestCodeFor("main", snoozeId),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        alarmManager.cancel(pendingIntent)
        alarmManager.cancel(advancePendingIntent)
        alarmManager.cancel(snoozePendingIntent)

        removeAlarm(context, alarmId)
        removeAlarm(context, snoozeId)
        Log.d(TAG, "Alarm, advance notification, and snooze canceled for $alarmId")
    }

    /**
     * Cancels every persisted alarm, advance notification, and snooze, and
     * wipes `elder_care_alarms` (including `pending_taken_ids`) on logout/account switch.
     */
    @JvmStatic
    fun clearAll(context: Context) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val alarmsJson = prefs.getString(KEY_ALARMS, "[]")
        try {
            val arr = JSONArray(alarmsJson)
            val ids = mutableListOf<String>()
            for (i in 0 until arr.length()) {
                val id = arr.getJSONObject(i).optString("id")
                if (id.isNotBlank()) ids.add(id)
            }
            for (id in ids) {
                cancel(context, id)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Error cancelling alarms during clearAll", e)
        }
        prefs.edit().clear().apply()
        Log.i(TAG, "Cleared all scheduled alarms and pending ack IDs")
    }

    /**
     * Reschedules the next occurrence of a repeating alarm immediately after it fires.
     * Prevents recurring medication alarms from stopping after the first day.
     */
    @JvmStatic
    fun rescheduleNextAfterTrigger(context: Context, alarmId: String) {
        if (alarmId.startsWith("snooze_")) return
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val alarmsJson = prefs.getString(KEY_ALARMS, "[]")
        val alarmsArray = try {
            JSONArray(alarmsJson)
        } catch (e: Exception) {
            Log.e(TAG, "Corrupt alarms JSON", e)
            return
        }

        for (i in 0 until alarmsArray.length()) {
            val alarm = alarmsArray.getJSONObject(i)
            if (alarm.optString("id") != alarmId) continue

            val repeatType = alarm.optString("repeatType", "none")
            if (repeatType == "none" || repeatType == "tomorrow") {
                removeAlarm(context, alarmId)
                return
            }

            val repeatDays = alarm.optJSONArray("repeatDays") ?: JSONArray()
            val nextTime = calculateNextOccurrence(
                alarm.optLong("time", System.currentTimeMillis()),
                repeatType,
                repeatDays
            )
            if (nextTime <= System.currentTimeMillis()) {
                Log.w(TAG, "No valid next occurrence for repeating alarm $alarmId ($repeatType)")
                return
            }

            val title = alarm.optString("title", "Task Reminder")
            val dosage = if (alarm.has("dosage") && !alarm.isNull("dosage")) alarm.getString("dosage") else null
            val instructions = if (alarm.has("instructions") && !alarm.isNull("instructions")) alarm.getString("instructions") else null

            schedule(
                context,
                alarmId,
                nextTime,
                title,
                dosage,
                instructions,
                repeatType,
                jsonArrayToList(repeatDays)
            )
            val advanceTime = nextTime - (10 * 60 * 1000)
            if (advanceTime > System.currentTimeMillis()) {
                scheduleAdvanceNotification(context, alarmId, advanceTime, title)
            }
            Log.i(TAG, "Rescheduled next occurrence for repeating alarm $alarmId at $nextTime")
            return
        }
    }

    @JvmStatic
    fun rescheduleAll(context: Context) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val alarmsJson = prefs.getString(KEY_ALARMS, "[]")
        val alarmsArray = JSONArray(alarmsJson)
        
        Log.d(TAG, "Rescheduling ${alarmsArray.length()} alarms after boot/update")
        
        val now = System.currentTimeMillis()
        
        for (i in 0 until alarmsArray.length()) {
            val alarm = alarmsArray.getJSONObject(i)
            val id = alarm.getString("id")
            val title = alarm.getString("title")
            val dosage = if (alarm.has("dosage") && !alarm.isNull("dosage")) alarm.getString("dosage") else null
            val instructions = if (alarm.has("instructions") && !alarm.isNull("instructions")) alarm.getString("instructions") else null
            var triggerTime = alarm.getLong("time")
            val repeatType = alarm.getString("repeatType")
            
            // If it's in the past and not recurring, skip or update
            if (triggerTime < now) {
                if (repeatType == "none" || repeatType == "tomorrow") {
                    continue
                } else {
                    triggerTime = calculateNextOccurrence(
                        triggerTime,
                        repeatType,
                        alarm.optJSONArray("repeatDays") ?: JSONArray()
                    )
                    if (triggerTime <= now) {
                        Log.w(TAG, "Skipping alarm $id: no valid next occurrence for repeatType=$repeatType")
                        continue
                    }
                }
            }
            
            schedule(
                context, 
                id, 
                triggerTime, 
                title, 
                dosage, 
                instructions, 
                repeatType, 
                jsonArrayToList(alarm.getJSONArray("repeatDays"))
            )
            
            val advanceTime = triggerTime - (10 * 60 * 1000)
            if (advanceTime > now) {
                scheduleAdvanceNotification(context, id, advanceTime, title)
            }
        }
    }

    internal fun calculateNextOccurrence(
        lastTime: Long,
        repeatType: String,
        repeatDays: JSONArray,
        nowMillis: Long = System.currentTimeMillis(),
        timeZone: java.util.TimeZone = java.util.TimeZone.getDefault()
    ): Long {
        val calendar = Calendar.getInstance(timeZone)
        calendar.timeInMillis = lastTime

        val now = nowMillis
        val maxIterations = 370
        var iterations = 0

        when (repeatType) {
            "daily" -> {
                while (calendar.timeInMillis <= now && iterations < maxIterations) {
                    calendar.add(Calendar.DAY_OF_YEAR, 1)
                    iterations++
                }
            }
            "weekly" -> {
                while (calendar.timeInMillis <= now && iterations < 60) {
                    calendar.add(Calendar.WEEK_OF_YEAR, 1)
                    iterations++
                }
            }
            "custom" -> {
                val daysList = jsonArrayToList(repeatDays).map { it.lowercase().trim() }.filter { it.isNotEmpty() }
                if (daysList.isEmpty()) {
                    Log.w(TAG, "Custom repeat has empty repeatDays; aborting to prevent ANR loop.")
                    return -1L
                }
                while ((calendar.timeInMillis <= now || !isDayMatch(calendar, daysList)) && iterations < maxIterations) {
                    calendar.add(Calendar.DAY_OF_YEAR, 1)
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

    private fun saveAlarm(
        context: Context, 
        id: String, 
        time: Long, 
        title: String, 
        dosage: String?, 
        instructions: String?, 
        repeatType: String, 
        repeatDays: List<String>
    ) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val alarmsJson = prefs.getString(KEY_ALARMS, "[]")
        val alarmsArray = JSONArray(alarmsJson)
        
        val filtered = JSONArray()
        for (i in 0 until alarmsArray.length()) {
            val a = alarmsArray.getJSONObject(i)
            if (a.getString("id") != id) {
                filtered.put(a)
            }
        }
        
        val newAlarm = JSONObject().apply {
            put("id", id)
            put("time", time)
            put("title", title)
            put("dosage", dosage)
            put("instructions", instructions)
            put("repeatType", repeatType)
            put("repeatDays", JSONArray(repeatDays))
        }
        filtered.put(newAlarm)
        
        prefs.edit().putString(KEY_ALARMS, filtered.toString()).apply()
    }

    private fun removeAlarm(context: Context, id: String) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val alarmsJson = prefs.getString(KEY_ALARMS, "[]")
        val alarmsArray = JSONArray(alarmsJson)
        
        val filtered = JSONArray()
        for (i in 0 until alarmsArray.length()) {
            val a = alarmsArray.getJSONObject(i)
            if (a.getString("id") != id) {
                filtered.put(a)
            }
        }
        prefs.edit().putString(KEY_ALARMS, filtered.toString()).apply()
    }

    private fun jsonArrayToList(array: JSONArray): List<String> {
        val list = mutableListOf<String>()
        for (i in 0 until array.length()) {
            list.add(array.getString(i))
        }
        return list
    }
}
