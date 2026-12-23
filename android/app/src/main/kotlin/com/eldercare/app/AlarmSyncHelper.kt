package com.eldercare.app

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executors

/**
 * Lightweight native background sync helper (zero external dependencies).
 *
 * 1. Immediately flushes `dose_outbox` events (`taken`, `snoozed`, `dismissed`, `missed`)
 *    to Supabase `record_dose_event` RPC even when Flutter is killed.
 * 2. Sends caregiver FCM alerts (`task_completed`, `alarm_snoozed`, `alarm_missed`) via `send-fcm`.
 * 3. Pulls authoritative `tasks` + `events` on `sync_schedules` FCM push to reconcile AlarmManager.
 *
 * All failures safely leave items queued in `dose_outbox` for retry on next app open/resume/alarm.
 */
object AlarmSyncHelper {
    private const val TAG = "AlarmSyncHelper"
    private val executor = Executors.newSingleThreadExecutor()

    fun flushOutboxAsync(context: Context, onComplete: (() -> Unit)? = null) {
        val appContext = context.applicationContext
        executor.execute {
            try {
                flushOutboxBlocking(appContext)
            } catch (e: Exception) {
                Log.w(TAG, "flushOutboxAsync error", e)
            } finally {
                onComplete?.invoke()
            }
        }
    }

    fun syncSchedulesFromServerAsync(context: Context, onComplete: (() -> Unit)? = null) {
        val appContext = context.applicationContext
        executor.execute {
            try {
                syncSchedulesFromServerBlocking(appContext)
            } catch (e: Exception) {
                Log.w(TAG, "syncSchedulesFromServerAsync error", e)
            } finally {
                onComplete?.invoke()
            }
        }
    }

    fun markSosAlertHandledAsync(
        context: Context,
        sosAlertId: String,
        onComplete: (() -> Unit)? = null
    ) {
        val cleanId = sosAlertId.trim()
        if (cleanId.isEmpty()) {
            onComplete?.invoke()
            return
        }
        val appContext = context.applicationContext
        executor.execute {
            try {
                markSosAlertHandledBlocking(appContext, cleanId)
            } catch (e: Exception) {
                Log.w(TAG, "markSosAlertHandledAsync error for $cleanId", e)
                AlarmScheduler.addPendingHandledSosId(appContext, cleanId)
            } finally {
                onComplete?.invoke()
            }
        }
    }

    fun markSosAlertHandledBlocking(context: Context, sosAlertId: String): Boolean {
        val cleanId = sosAlertId.trim()
        if (cleanId.isEmpty()) return false

        val rawAuth = GeofencePrefs.getAuthContext(context)
        if (rawAuth == null) {
            Log.w(TAG, "No auth context available to mark SOS $cleanId handled; queuing locally")
            AlarmScheduler.addPendingHandledSosId(context, cleanId)
            return false
        }

        val auth = refreshTokenIfNeeded(context, rawAuth) ?: rawAuth
        var conn: HttpURLConnection? = null
        return try {
            val encodedId = URLEncoder.encode(cleanId, "UTF-8")
            val url = URL("${auth.supabaseUrl}/rest/v1/sos_alerts?id=eq.$encodedId")
            val body = JSONObject().put("handled", true).toString()
            conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "PATCH"
                connectTimeout = 6_000
                readTimeout = 6_000
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("apikey", auth.supabaseAnonKey)
                setRequestProperty("Authorization", "Bearer ${auth.accessToken}")
                setRequestProperty("Prefer", "return=minimal")
                doOutput = true
                OutputStreamWriter(outputStream, Charsets.UTF_8).use { it.write(body) }
            }
            val code = conn.responseCode
            when {
                code in 200..299 -> {
                    Log.i(TAG, "Marked sos_alerts id=$cleanId handled=true (HTTP $code)")
                    AlarmScheduler.clearPendingHandledSosIds(context, setOf(cleanId))
                    true
                }
                code == 400 || code == 404 -> {
                    // Row no longer exists or ID invalid; clear stale local pending state.
                    Log.w(TAG, "sos_alerts PATCH returned HTTP $code for id=$cleanId; clearing stale pending state")
                    AlarmScheduler.clearPendingHandledSosIds(context, setOf(cleanId))
                    false
                }
                else -> {
                    Log.w(TAG, "sos_alerts PATCH returned HTTP $code for id=$cleanId; queuing for retry")
                    AlarmScheduler.addPendingHandledSosId(context, cleanId)
                    false
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "Failed PATCHing sos_alerts id=$cleanId; queuing for retry", e)
            AlarmScheduler.addPendingHandledSosId(context, cleanId)
            false
        } finally {
            conn?.disconnect()
        }
    }

    private fun refreshTokenIfNeeded(context: Context, auth: SupabaseAuthContext): SupabaseAuthContext? {
        val now = System.currentTimeMillis()
        if (auth.tokenExpiresAtMs > now + 30_000L) return auth
        val refreshToken = auth.refreshToken?.takeIf { it.isNotBlank() } ?: return auth

        var conn: HttpURLConnection? = null
        return try {
            val url = URL("${auth.supabaseUrl}/auth/v1/token?grant_type=refresh_token")
            val body = JSONObject().put("refresh_token", refreshToken).toString()
            conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 6_000
                readTimeout = 6_000
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("apikey", auth.supabaseAnonKey)
                doOutput = true
                OutputStreamWriter(outputStream, Charsets.UTF_8).use { it.write(body) }
            }
            if (conn.responseCode in 200..299) {
                val response = BufferedReader(InputStreamReader(conn.inputStream)).use { it.readText() }
                val json = JSONObject(response)
                val newAccess = json.optString("access_token")
                val newRefresh = json.optString("refresh_token").ifBlank { refreshToken }
                val expiresIn = json.optLong("expires_in", 3600L)
                if (newAccess.isNotBlank()) {
                    val newExpiresAt = System.currentTimeMillis() + expiresIn * 1000L
                    GeofencePrefs.updateTokens(context, newAccess, newRefresh, newExpiresAt)
                    auth.copy(
                        accessToken = newAccess,
                        refreshToken = newRefresh,
                        tokenExpiresAtMs = newExpiresAt
                    )
                } else auth
            } else auth
        } catch (e: Exception) {
            Log.w(TAG, "Token refresh skipped/failed", e)
            auth
        } finally {
            conn?.disconnect()
        }
    }

    private data class DoseRpcResult(val ok: Boolean, val isDuplicate: Boolean = false)

    private fun flushOutboxBlocking(context: Context) {
        val pending = AlarmScheduler.claimPendingDoseEvents(context)
        if (pending.length() == 0) return

        val claimedIds = mutableSetOf<String>()
        for (i in 0 until pending.length()) {
            val eid = pending.optJSONObject(i)?.optString("client_event_id").orEmpty()
            if (eid.isNotBlank()) claimedIds.add(eid)
        }
        val confirmedIds = mutableSetOf<String>()

        try {
            val rawAuth = GeofencePrefs.getAuthContext(context) ?: return
            val auth = refreshTokenIfNeeded(context, rawAuth) ?: return

            for (i in 0 until pending.length()) {
                val event = pending.optJSONObject(i) ?: continue
                val clientEventId = event.optString("client_event_id")
                val rootTaskId = event.optString("root_task_id")
                val action = event.optString("action")
                val title = event.optString("title", "Medication")
                val scheduledForMs = event.optLong("scheduled_for_ms", System.currentTimeMillis())
                val localDate = event.optString("local_date", AlarmScheduler.formatLocalDate(scheduledForMs))
                val actedAtMs = event.optLong("acted_at_ms", System.currentTimeMillis())
                val snoozeCount = event.optInt("snooze_count", 0)

                val taskIdLong = rootTaskId.toLongOrNull()
                val rpcResult = if (taskIdLong != null) {
                    callRecordDoseEventRpc(
                        auth = auth,
                        taskId = taskIdLong,
                        scheduledForIso = toUtcIso(scheduledForMs),
                        localDate = localDate,
                        action = action,
                        actedAtIso = toUtcIso(actedAtMs),
                        snoozeCount = snoozeCount,
                        clientEventId = clientEventId,
                        title = title
                    )
                } else {
                    // Non-numeric ID (e.g., event_<id> or UUID alarm_instances) -> try alarm_instances ack.
                    DoseRpcResult(ok = acknowledgeLegacyAlarmInstance(auth, rootTaskId, toUtcIso(actedAtMs)))
                }

                // Notify caregiver exactly once per client_event_id and only after confirmed new write.
                if (rpcResult.ok && !rpcResult.isDuplicate && !auth.caregiverId.isNullOrBlank()) {
                    if (AlarmScheduler.tryClaimDoseNotification(context, clientEventId)) {
                        val sent = notifyCaregiverBestEffort(
                            auth = auth,
                            caregiverId = auth.caregiverId,
                            title = title,
                            action = action,
                            alarmId = rootTaskId,
                            snoozeCount = snoozeCount,
                            clientEventId = clientEventId
                        )
                        if (!sent) {
                            AlarmScheduler.releaseDoseNotificationClaim(context, clientEventId)
                        }
                    } else {
                        Log.i(TAG, "Skipping duplicate caregiver push for client_event_id=$clientEventId")
                    }
                }

                if (rpcResult.ok && clientEventId.isNotBlank()) {
                    confirmedIds.add(clientEventId)
                }
            }
        } finally {
            if (confirmedIds.isNotEmpty()) {
                AlarmScheduler.clearPendingDoseEvents(context, confirmedIds)
                Log.i(TAG, "Flushed ${confirmedIds.size} dose event(s) natively")
            }
            val unconfirmedIds = claimedIds - confirmedIds
            if (unconfirmedIds.isNotEmpty()) {
                AlarmScheduler.releaseDoseEventClaims(context, unconfirmedIds)
            }
        }
    }

    private fun callRecordDoseEventRpc(
        auth: SupabaseAuthContext,
        taskId: Long,
        scheduledForIso: String,
        localDate: String,
        action: String,
        actedAtIso: String,
        snoozeCount: Int,
        clientEventId: String,
        title: String
    ): DoseRpcResult {
        var conn: HttpURLConnection? = null
        return try {
            val url = URL("${auth.supabaseUrl}/rest/v1/rpc/record_dose_event")
            val body = JSONObject().apply {
                put("p_task_id", taskId)
                put("p_scheduled_for", scheduledForIso)
                put("p_local_date", localDate)
                put("p_action", action)
                put("p_acted_at", actedAtIso)
                put("p_snooze_count", snoozeCount)
                put("p_client_event_id", clientEventId)
                put("p_title_snapshot", title)
            }.toString()
            conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 6_000
                readTimeout = 6_000
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("apikey", auth.supabaseAnonKey)
                setRequestProperty("Authorization", "Bearer ${auth.accessToken}")
                doOutput = true
                OutputStreamWriter(outputStream, Charsets.UTF_8).use { it.write(body) }
            }
            val code = conn.responseCode
            when {
                code in 200..299 -> {
                    val responseText = try {
                        BufferedReader(InputStreamReader(conn.inputStream)).use { it.readText() }
                    } catch (_: Exception) {
                        ""
                    }
                    val isDup = parseDuplicateFlag(responseText)
                    DoseRpcResult(ok = true, isDuplicate = isDup)
                }
                code == HttpURLConnection.HTTP_CONFLICT -> {
                    Log.i(TAG, "record_dose_event returned HTTP 409 (duplicate $clientEventId)")
                    DoseRpcResult(ok = true, isDuplicate = true)
                }
                else -> {
                    Log.w(TAG, "record_dose_event RPC returned HTTP $code; leaving event in outbox")
                    DoseRpcResult(ok = false)
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "record_dose_event RPC failed; leaving event in outbox", e)
            DoseRpcResult(ok = false)
        } finally {
            conn?.disconnect()
        }
    }

    internal fun parseDuplicateFlag(responseText: String): Boolean {
        val trimmed = responseText.trim()
        if (trimmed.isEmpty()) return false
        return try {
            val json = JSONObject(trimmed)
            json.optBoolean("duplicate", false) ||
                json.optBoolean("is_duplicate", false) ||
                (json.has("inserted") && !json.optBoolean("inserted", true))
        } catch (_: Exception) {
            false
        }
    }

    private fun acknowledgeLegacyAlarmInstance(
        auth: SupabaseAuthContext,
        instanceId: String,
        actedAtIso: String
    ): Boolean {
        if (instanceId.startsWith("event_") || instanceId == "SOS") return false
        var conn: HttpURLConnection? = null
        return try {
            val url = URL("${auth.supabaseUrl}/rest/v1/alarm_instances?id=eq.$instanceId")
            val body = JSONObject()
                .put("status", "acknowledged")
                .put("acknowledged_at", actedAtIso)
                .toString()
            conn = (url.openConnection() as HttpURLConnection).apply {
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
            conn.responseCode in 200..299
        } catch (_: Exception) {
            false
        } finally {
            conn?.disconnect()
        }
    }

    private fun notifyCaregiverBestEffort(
        auth: SupabaseAuthContext,
        caregiverId: String,
        title: String,
        action: String,
        alarmId: String,
        snoozeCount: Int,
        clientEventId: String = ""
    ): Boolean {
        val (type, notifTitle, notifBody) = when (action) {
            "taken" -> Triple("task_completed", "Dose Taken", "Care receiver took: $title")
            "snoozed" -> Triple("alarm_snoozed", "Dose Snoozed", "Care receiver snoozed $title (#$snoozeCount)")
            "missed" -> Triple("alarm_missed", "Missed Dose Alert!", "Care receiver missed: $title")
            "dismissed" -> Triple("alarm_dismissed", "Reminder Dismissed", "Care receiver dismissed $title without marking taken")
            else -> return false
        }

        var conn: HttpURLConnection? = null
        return try {
            val url = URL("${auth.supabaseUrl}/functions/v1/send-fcm")
            val payload = JSONObject().apply {
                put("receiverId", caregiverId)
                put("data", JSONObject().apply {
                    put("type", type)
                    put("alarm_id", alarmId)
                    put("title", notifTitle)
                    put("body", notifBody)
                    put("action", action)
                    if (clientEventId.isNotBlank()) put("client_event_id", clientEventId)
                })
                put("notification", JSONObject().apply {
                    put("title", notifTitle)
                    put("body", notifBody)
                })
            }.toString()
            conn = (url.openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 5_000
                readTimeout = 5_000
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("apikey", auth.supabaseAnonKey)
                setRequestProperty("Authorization", "Bearer ${auth.accessToken}")
                doOutput = true
                OutputStreamWriter(outputStream, Charsets.UTF_8).use { it.write(payload) }
            }
            val code = conn.responseCode
            Log.d(TAG, "Caregiver alert ($type) HTTP $code")
            code in 200..299
        } catch (e: Exception) {
            Log.w(TAG, "Caregiver alert ($type) failed", e)
            false
        } finally {
            conn?.disconnect()
        }
    }

    /**
     * Resolves the next valid trigger time for a server-pulled task during reconciliation.
     * Mirrors Dart's `AlarmSyncService.computeNextTriggerTime` so expired one-time tasks
     * (and expired Day-2 `tomorrow` tasks) are skipped instead of emitting false `missed` alerts.
     */
    internal fun resolveSyncTriggerTime(
        repeatType: String,
        parsedMs: Long,
        repeatDays: JSONArray,
        nowMs: Long,
        timeZone: TimeZone = TimeZone.getDefault(),
        localHour: Int,
        localMinute: Int
    ): Long? {
        val normalized = repeatType.lowercase(Locale.US).trim().ifBlank { "none" }
        val minAllowed = nowMs - AlarmScheduler.PAST_GRACE_MS
        return when (normalized) {
            "none" -> if (parsedMs < minAllowed) null else parsedMs
            "tomorrow" -> {
                if (parsedMs >= minAllowed) {
                    parsedMs
                } else {
                    val day2 = Calendar.getInstance(timeZone).apply {
                        timeInMillis = parsedMs
                        add(Calendar.DAY_OF_YEAR, 1)
                        set(Calendar.HOUR_OF_DAY, localHour)
                        set(Calendar.MINUTE, localMinute)
                        set(Calendar.SECOND, 0)
                        set(Calendar.MILLISECOND, 0)
                    }.timeInMillis
                    if (day2 < minAllowed) null else day2
                }
            }
            "daily", "weekly", "custom" -> {
                val candidate = if (parsedMs < minAllowed) {
                    AlarmScheduler.calculateNextOccurrence(
                        lastTime = parsedMs,
                        repeatType = normalized,
                        repeatDays = repeatDays,
                        nowMillis = nowMs,
                        timeZone = timeZone,
                        localHour = localHour,
                        localMinute = localMinute
                    )
                } else {
                    parsedMs
                }
                if (candidate <= 0L) null else candidate
            }
            else -> null
        }
    }

    private fun syncSchedulesFromServerBlocking(context: Context) {
        val rawAuth = GeofencePrefs.getAuthContext(context) ?: return
        val auth = refreshTokenIfNeeded(context, rawAuth) ?: return
        val now = System.currentTimeMillis()
        val records = mutableListOf<AlarmScheduleRecord>()

        // 1. Fetch active tasks for receiver
        val tasksArr = fetchJsonArray(
            auth,
            "${auth.supabaseUrl}/rest/v1/tasks?receiver_id=eq.${auth.userId}&alarm_enabled=eq.true&select=*"
        ) ?: return // Keep existing alarms untouched on network error

        for (i in 0 until tasksArr.length()) {
            val row = tasksArr.optJSONObject(i) ?: continue
            if (!row.isNull("deleted_at")) continue
            val repeatType = row.optString("repeat_type", "none").lowercase(Locale.US).ifBlank { "none" }
            val isCompleted = row.optBoolean("is_completed", false)
            if (repeatType == "none" && isCompleted) continue

            val id = row.opt("id")?.toString() ?: continue
            val title = row.optString("title", "Task Reminder").ifBlank { "Task Reminder" }
            val dosage = if (row.has("dosage") && !row.isNull("dosage")) row.optString("dosage") else null
            val instructions = if (row.has("instructions") && !row.isNull("instructions")) row.optString("instructions") else null
            val repeatDaysArr = row.optJSONArray("repeat_days") ?: JSONArray()
            val repeatDays = mutableListOf<String>()
            for (j in 0 until repeatDaysArr.length()) repeatDays.add(repeatDaysArr.optString(j))
            val dtIso = if (row.has("datetime") && !row.isNull("datetime")) row.optString("datetime") else null
            val parsedMs = dtIso?.let { parseIsoToMillis(it) } ?: continue
            val tz = row.optString("timezone_id", "").takeIf { it.isNotBlank() }?.let { TimeZone.getTimeZone(it) }
                ?: TimeZone.getDefault()
            val cal = Calendar.getInstance(tz).apply { timeInMillis = parsedMs }
            val localTimeStr = if (row.has("local_time") && !row.isNull("local_time")) row.optString("local_time") else null
            val (localHour, localMinute) = parseHourMinute(localTimeStr, cal.get(Calendar.HOUR_OF_DAY), cal.get(Calendar.MINUTE))
            val updatedAtMs = if (row.has("updated_at") && !row.isNull("updated_at")) parseIsoToMillis(row.optString("updated_at")) else null
            val maxSnoozes = row.optInt("max_snoozes", AlarmScheduler.DEFAULT_MAX_SNOOZES).coerceIn(0, 10)
            val snoozeMinutes = row.optInt("snooze_minutes", AlarmScheduler.DEFAULT_SNOOZE_MINUTES).coerceIn(1, 60)

            val nextTrigger = resolveSyncTriggerTime(
                repeatType = repeatType,
                parsedMs = parsedMs,
                repeatDays = repeatDaysArr,
                nowMs = now,
                timeZone = TimeZone.getDefault(),
                localHour = localHour,
                localMinute = localMinute
            ) ?: continue

            val remainingOccurrences = if (repeatType == "tomorrow" && nextTrigger != parsedMs) 0 else null

            records.add(
                AlarmScheduleRecord(
                    id = id,
                    triggerTime = nextTrigger,
                    title = title,
                    dosage = dosage,
                    instructions = instructions,
                    repeatType = repeatType,
                    repeatDays = repeatDays,
                    localHour = localHour,
                    localMinute = localMinute,
                    timezoneId = TimeZone.getDefault().id,
                    remainingOccurrences = remainingOccurrences,
                    updatedAtMs = updatedAtMs,
                    maxSnoozes = maxSnoozes,
                    snoozeMinutes = snoozeMinutes,
                    scheduledForMs = nextTrigger
                )
            )
        }

        // 2. Fetch upcoming events for receiver
        val nowIso = toUtcIso(now - AlarmScheduler.PAST_GRACE_MS)
        val eventsArr = fetchJsonArray(
            auth,
            "${auth.supabaseUrl}/rest/v1/events?receiver_id=eq.${auth.userId}&event_time=gte.$nowIso&select=*"
        )
        if (eventsArr != null) {
            for (i in 0 until eventsArr.length()) {
                val row = eventsArr.optJSONObject(i) ?: continue
                val id = row.opt("id")?.toString() ?: continue
                val eventTimeMs = parseIsoToMillis(row.optString("event_time")) ?: continue
                if (eventTimeMs < now - AlarmScheduler.PAST_GRACE_MS) continue
                val title = row.optString("title", "Event Reminder").ifBlank { "Event Reminder" }
                val notes = if (row.has("notes") && !row.isNull("notes")) row.optString("notes").takeIf { it.isNotBlank() } else null
                val cal = Calendar.getInstance().apply { timeInMillis = eventTimeMs }
                records.add(
                    AlarmScheduleRecord(
                        id = "event_$id",
                        triggerTime = eventTimeMs,
                        title = title,
                        instructions = notes,
                        repeatType = "none",
                        localHour = cal.get(Calendar.HOUR_OF_DAY),
                        localMinute = cal.get(Calendar.MINUTE),
                        timezoneId = TimeZone.getDefault().id,
                        scheduledForMs = eventTimeMs
                    )
                )
            }
        }

        AlarmScheduler.syncSnapshot(context, records)
    }

    private fun fetchJsonArray(auth: SupabaseAuthContext, urlString: String): JSONArray? {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 6_000
                readTimeout = 6_000
                setRequestProperty("apikey", auth.supabaseAnonKey)
                setRequestProperty("Authorization", "Bearer ${auth.accessToken}")
            }
            if (conn.responseCode in 200..299) {
                val text = BufferedReader(InputStreamReader(conn.inputStream)).use { it.readText() }
                JSONArray(text)
            } else {
                Log.w(TAG, "GET $urlString returned HTTP ${conn.responseCode}")
                null
            }
        } catch (e: Exception) {
            Log.w(TAG, "GET $urlString failed", e)
            null
        } finally {
            conn?.disconnect()
        }
    }

    private fun parseHourMinute(raw: String?, fallbackHour: Int, fallbackMinute: Int): Pair<Int, Int> {
        if (raw.isNullOrBlank()) return fallbackHour to fallbackMinute
        val parts = raw.split(":")
        val h = parts.getOrNull(0)?.toIntOrNull() ?: return fallbackHour to fallbackMinute
        val m = parts.getOrNull(1)?.toIntOrNull() ?: return fallbackHour to fallbackMinute
        return h.coerceIn(0, 23) to m.coerceIn(0, 59)
    }

    private fun toUtcIso(ms: Long): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US)
        fmt.timeZone = TimeZone.getTimeZone("UTC")
        return fmt.format(Date(ms))
    }

    private fun parseIsoToMillis(raw: String): Long? {
        val cleaned = raw.trim()
        if (cleaned.isEmpty()) return null
        val patterns = listOf(
            "yyyy-MM-dd'T'HH:mm:ss.SSSXXX",
            "yyyy-MM-dd'T'HH:mm:ssXXX",
            "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'",
            "yyyy-MM-dd'T'HH:mm:ss'Z'"
        )
        val normalized = cleaned.replace(Regex("\\.(\\d{3})\\d+"), ".$1")
        for (pattern in patterns) {
            try {
                val fmt = SimpleDateFormat(pattern, Locale.US)
                if (pattern.endsWith("'Z'")) fmt.timeZone = TimeZone.getTimeZone("UTC")
                val d = fmt.parse(normalized)
                if (d != null) return d.time
            } catch (_: Exception) {}
        }
        return null
    }
}
