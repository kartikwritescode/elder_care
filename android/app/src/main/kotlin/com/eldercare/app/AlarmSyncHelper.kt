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
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executors

/**
 * Lightweight native background sync helper (zero external dependencies).
 *
 * Phase 3 Hardening:
 *  - Dedicated urgent executor for SOS acknowledgements (never blocked behind sync).
 *  - Uses [NativeAuthTokenManager] (locked refresh, 401 retry once, HTTPS check).
 *  - Splits `dose_outbox` into `rpc_confirmed` vs `fcm_pending` so failed caregiver
 *    FCM alerts are retried without re-calling RPC or losing the alert!
 *  - Retry cap (5) + 24h TTL + permanent 4xx drop to stop poison-pill loops.
 *  - Preserves local `event_*` alarms when `/rest/v1/events` fails during sync.
 *  - URL-encodes dynamic query IDs and scrubs UUIDs/URLs from release Log.w/e.
 */
object AlarmSyncHelper {
    private const val TAG = "AlarmSyncHelper"
    private const val MAX_OUTBOX_RETRIES = 5
    private const val MAX_OUTBOX_AGE_MS = 24 * 60 * 60 * 1000L
    private val syncExecutor = Executors.newSingleThreadExecutor()
    private val sosExecutor = Executors.newSingleThreadExecutor()
    private const val CAREGIVER_CACHE_TTL_MS = 5 * 60 * 1000L
    @Volatile
    private var cachedCaregiverUserId: String = ""
    @Volatile
    private var cachedCaregiverIds: List<String> = emptyList()
    @Volatile
    private var cachedCaregiverAtMs: Long = 0L

    private fun fetchCaregiverIdsCached(auth: SupabaseAuthContext): List<String> {
        val now = System.currentTimeMillis()
        if (cachedCaregiverUserId == auth.userId &&
            cachedCaregiverIds.isNotEmpty() &&
            (now - cachedCaregiverAtMs) in 0 until CAREGIVER_CACHE_TTL_MS
        ) {
            return cachedCaregiverIds
        }
        val encodedUid = NativeAuthTokenManager.encodeQueryValue(auth.userId)
        val (_, pair) = fetchJsonArrayWithStatus(
            auth,
            "${auth.supabaseUrl}/rest/v1/care_links?receiver_id=eq.$encodedUid&select=caregiver_id"
        )
        val fetched = mutableListOf<String>()
        if (pair != null) {
            for (i in 0 until pair.length()) {
                val cid = pair.optJSONObject(i)?.optString("caregiver_id")?.trim().orEmpty()
                if (cid.isNotEmpty() && !fetched.contains(cid)) fetched.add(cid)
            }
        }
        val resolved = fetched.ifEmpty {
            listOfNotNull(auth.caregiverId).filter { it.isNotBlank() }
        }
        if (resolved.isNotEmpty()) {
            cachedCaregiverUserId = auth.userId
            cachedCaregiverIds = resolved
            cachedCaregiverAtMs = now
        }
        return resolved
    }

    fun flushOutboxAsync(context: Context, onComplete: (() -> Unit)? = null) {
        val appContext = context.applicationContext
        syncExecutor.execute {
            try {
                flushOutboxBlocking(appContext)
            } catch (e: Exception) {
                Log.w(TAG, "flushOutboxAsync error (${e.javaClass.simpleName})")
            } finally {
                onComplete?.invoke()
            }
        }
    }

    fun syncSchedulesFromServerAsync(context: Context, onComplete: (() -> Unit)? = null) {
        val appContext = context.applicationContext
        syncExecutor.execute {
            try {
                syncSchedulesFromServerBlocking(appContext)
            } catch (e: Exception) {
                Log.w(TAG, "syncSchedulesFromServerAsync error (${e.javaClass.simpleName})")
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
        sosExecutor.execute {
            try {
                markSosAlertHandledBlocking(appContext, cleanId)
            } catch (e: Exception) {
                Log.w(TAG, "markSosAlertHandledAsync error (${e.javaClass.simpleName})")
                AlarmScheduler.addPendingHandledSosId(appContext, cleanId)
            } finally {
                onComplete?.invoke()
            }
        }
    }

    fun markSosAlertHandledBlocking(context: Context, sosAlertId: String): Boolean {
        val cleanId = sosAlertId.trim()
        if (cleanId.isEmpty()) return false

        val initialAuth = NativeAuthTokenManager.getValidAuth(context)
        if (initialAuth == null) {
            Log.w(TAG, "No valid auth context to mark SOS handled; queuing locally")
            AlarmScheduler.addPendingHandledSosId(context, cleanId)
            return false
        }

        val (_, codeOpt) = NativeAuthTokenManager.executeWith401Retry(
            context = context,
            initialAuth = initialAuth,
            statusOf = { it }
        ) { auth ->
            patchSosHandledHttp(auth, cleanId)
        }
        val code = codeOpt ?: -1

        return when {
            code in 200..299 -> {
                Log.i(TAG, "Marked sos_alerts handled=true (HTTP $code)")
                AlarmScheduler.clearPendingHandledSosIds(context, setOf(cleanId))
                true
            }
            code == 400 || code == 404 -> {
                Log.w(TAG, "sos_alerts PATCH returned HTTP $code; clearing stale pending state")
                AlarmScheduler.clearPendingHandledSosIds(context, setOf(cleanId))
                false
            }
            else -> {
                Log.w(TAG, "sos_alerts PATCH returned HTTP $code; queuing for retry")
                AlarmScheduler.addPendingHandledSosId(context, cleanId)
                false
            }
        }
    }

    private fun patchSosHandledHttp(auth: SupabaseAuthContext, cleanId: String): Int {
        var conn: HttpURLConnection? = null
        return try {
            val encodedId = NativeAuthTokenManager.encodeQueryValue(cleanId)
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
            if (code !in 200..299) NativeAuthTokenManager.drainErrorStream(conn)
            code
        } catch (_: Exception) {
            -1
        } finally {
            conn?.disconnect()
        }
    }

    internal data class DoseRpcResult(
        val ok: Boolean,
        val isDuplicate: Boolean = false,
        val httpStatus: Int = -1
    )

    internal enum class OutboxDisposition {
        REMOVE,
        MARK_RPC_CONFIRMED_RETRY_FCM,
        RETRY_LATER
    }

    /**
     * Pure helper for JVM unit tests determining next state for a dose_outbox item.
     */
    internal fun computeOutboxDisposition(
        rpcOk: Boolean,
        isDuplicate: Boolean,
        rpcStatus: Int,
        needsCaregiverAlert: Boolean,
        fcmSent: Boolean,
        retryCount: Int,
        ageMs: Long
    ): OutboxDisposition {
        val isPermanentClientError = rpcStatus in listOf(400, 403, 404, 422)
        if (!rpcOk) {
            return if (isPermanentClientError || retryCount >= MAX_OUTBOX_RETRIES || ageMs > MAX_OUTBOX_AGE_MS) {
                OutboxDisposition.REMOVE
            } else {
                OutboxDisposition.RETRY_LATER
            }
        }
        if (needsCaregiverAlert && !isDuplicate && !fcmSent) {
            return if (retryCount >= MAX_OUTBOX_RETRIES || ageMs > MAX_OUTBOX_AGE_MS) {
                OutboxDisposition.REMOVE
            } else {
                OutboxDisposition.MARK_RPC_CONFIRMED_RETRY_FCM
            }
        }
        return OutboxDisposition.REMOVE
    }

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
            val initialAuth = NativeAuthTokenManager.getValidAuth(context) ?: return
            var auth: SupabaseAuthContext = initialAuth
            val nowMs = System.currentTimeMillis()

            for (i in 0 until pending.length()) {
                val event = pending.optJSONObject(i) ?: continue
                val clientEventId = event.optString("client_event_id")
                val rootTaskId = event.optString("root_task_id")
                val action = event.optString("action")
                val title = event.optString("title", "Medication")
                val scheduledForMs = event.optLong("scheduled_for_ms", nowMs)
                val localDate = event.optString("local_date", AlarmScheduler.formatLocalDate(scheduledForMs))
                val actedAtMs = event.optLong("acted_at_ms", nowMs)
                val snoozeCount = event.optInt("snooze_count", 0)
                val alreadyRpcConfirmed = event.optBoolean("rpc_confirmed", false)
                val prevRetries = event.optInt("retry_count", 0)
                val ageMs = (nowMs - actedAtMs).coerceAtLeast(0L)

                val taskIdLong = rootTaskId.toLongOrNull()
                val rpcResult = if (alreadyRpcConfirmed) {
                    DoseRpcResult(ok = true, isDuplicate = false, httpStatus = 200)
                } else if (taskIdLong != null) {
                    val (updatedAuth, res) = NativeAuthTokenManager.executeWith401Retry(
                        context = context,
                        initialAuth = auth,
                        statusOf = { it.httpStatus }
                    ) { activeAuth ->
                        callRecordDoseEventRpc(
                            auth = activeAuth,
                            taskId = taskIdLong,
                            scheduledForIso = toUtcIso(scheduledForMs),
                            localDate = localDate,
                            action = action,
                            actedAtIso = toUtcIso(actedAtMs),
                            snoozeCount = snoozeCount,
                            clientEventId = clientEventId,
                            title = title
                        )
                    }
                    if (updatedAuth != null) auth = updatedAuth
                    res ?: DoseRpcResult(ok = false, httpStatus = -1)
                } else {
                    val (updatedAuth, status) = NativeAuthTokenManager.executeWith401Retry(
                        context = context,
                        initialAuth = auth,
                        statusOf = { it }
                    ) { activeAuth ->
                        acknowledgeLegacyAlarmInstance(activeAuth, rootTaskId, toUtcIso(actedAtMs))
                    }
                    if (updatedAuth != null) auth = updatedAuth
                    val code = status ?: -1
                    DoseRpcResult(ok = code in 200..299, httpStatus = code)
                }

                val caregiverIds = if (action in setOf("taken", "snoozed", "missed", "dismissed")) {
                    fetchCaregiverIdsCached(auth)
                } else {
                    emptyList()
                }
                val needsCaregiverAlert = caregiverIds.isNotEmpty()
                var fcmSent = false

                // Notify ALL linked caregivers once per client_event_id and only after confirmed write.
                if (rpcResult.ok && !rpcResult.isDuplicate && needsCaregiverAlert) {
                    if (AlarmScheduler.tryClaimDoseNotification(context, clientEventId)) {
                        val (updatedAuth, sentOpt) = NativeAuthTokenManager.executeWith401Retry(
                            context = context,
                            initialAuth = auth,
                            statusOf = { it.first }
                        ) { activeAuth ->
                            notifyCaregiversBestEffort(
                                auth = activeAuth,
                                caregiverIds = caregiverIds,
                                title = title,
                                action = action,
                                alarmId = rootTaskId,
                                snoozeCount = snoozeCount,
                                clientEventId = clientEventId
                            )
                        }
                        if (updatedAuth != null) auth = updatedAuth
                        fcmSent = sentOpt?.second == true
                        if (!fcmSent) {
                            AlarmScheduler.releaseDoseNotificationClaim(context, clientEventId)
                        }
                    } else {
                        fcmSent = true
                        Log.d(TAG, "Skipping duplicate caregiver push for already-claimed dose event")
                    }
                }

                val nextRetries = prevRetries + 1
                when (
                    computeOutboxDisposition(
                        rpcOk = rpcResult.ok,
                        isDuplicate = rpcResult.isDuplicate,
                        rpcStatus = rpcResult.httpStatus,
                        needsCaregiverAlert = needsCaregiverAlert,
                        fcmSent = fcmSent,
                        retryCount = nextRetries,
                        ageMs = ageMs
                    )
                ) {
                    OutboxDisposition.REMOVE -> {
                        if (clientEventId.isNotBlank()) confirmedIds.add(clientEventId)
                    }
                    OutboxDisposition.MARK_RPC_CONFIRMED_RETRY_FCM -> {
                        if (clientEventId.isNotBlank()) {
                            AlarmScheduler.updateDoseOutboxItem(
                                context = context,
                                clientEventId = clientEventId,
                                rpcConfirmed = true,
                                fcmPending = true,
                                retryCount = nextRetries
                            )
                        }
                    }
                    OutboxDisposition.RETRY_LATER -> {
                        if (clientEventId.isNotBlank()) {
                            AlarmScheduler.updateDoseOutboxItem(
                                context = context,
                                clientEventId = clientEventId,
                                rpcConfirmed = alreadyRpcConfirmed,
                                fcmPending = alreadyRpcConfirmed,
                                retryCount = nextRetries
                            )
                        }
                    }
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
                        BufferedReader(InputStreamReader(conn.inputStream, Charsets.UTF_8)).use { it.readText() }
                    } catch (_: Exception) {
                        ""
                    }
                    val isDup = parseDuplicateFlag(responseText)
                    DoseRpcResult(ok = true, isDuplicate = isDup, httpStatus = code)
                }
                code == HttpURLConnection.HTTP_CONFLICT -> {
                    Log.i(TAG, "record_dose_event returned HTTP 409 (duplicate)")
                    DoseRpcResult(ok = true, isDuplicate = true, httpStatus = code)
                }
                else -> {
                    NativeAuthTokenManager.drainErrorStream(conn)
                    Log.w(TAG, "record_dose_event RPC returned HTTP $code")
                    DoseRpcResult(ok = false, httpStatus = code)
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "record_dose_event RPC failed (${e.javaClass.simpleName})")
            DoseRpcResult(ok = false, httpStatus = -1)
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
    ): Int {
        if (instanceId.startsWith("event_") || instanceId == "SOS") return 400
        var conn: HttpURLConnection? = null
        return try {
            val encodedId = NativeAuthTokenManager.encodeQueryValue(instanceId)
            val url = URL("${auth.supabaseUrl}/rest/v1/alarm_instances?id=eq.$encodedId")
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
            val code = conn.responseCode
            if (code !in 200..299) NativeAuthTokenManager.drainErrorStream(conn)
            code
        } catch (_: Exception) {
            -1
        } finally {
            conn?.disconnect()
        }
    }

    private fun notifyCaregiversBestEffort(
        auth: SupabaseAuthContext,
        caregiverIds: List<String>,
        title: String,
        action: String,
        alarmId: String,
        snoozeCount: Int,
        clientEventId: String = ""
    ): Pair<Int, Boolean> {
        if (caregiverIds.isEmpty()) return 400 to false
        val (type, channelId, notifTitle, notifBody) = when (action) {
            "taken" -> Quad("task_completed", "update_channel", "Dose Taken", "Care receiver took: $title")
            "snoozed" -> Quad("alarm_snoozed", "update_channel", "Dose Snoozed", "Care receiver snoozed $title (#$snoozeCount)")
            "missed" -> Quad("alarm_missed", "alarm_channel", "Missed Dose Alert!", "Care receiver missed: $title")
            "dismissed" -> Quad("alarm_dismissed", "update_channel", "Reminder Dismissed", "Care receiver dismissed $title without marking taken")
            else -> return 400 to false
        }

        val payload = JSONObject().apply {
            put("receiverIds", JSONArray(caregiverIds))
            put("data", JSONObject().apply {
                put("type", type)
                put("channel_id", channelId)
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

        var conn: HttpURLConnection? = null
        return try {
            val url = URL("${auth.supabaseUrl}/functions/v1/send-fcm")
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
            if (code in 200..299) {
                val respText = try {
                    BufferedReader(InputStreamReader(conn.inputStream, Charsets.UTF_8)).use { it.readText() }
                } catch (_: Exception) {
                    ""
                }
                val retryable = HeartbeatWorker.parseRetryableRecipientsFromBatch(respText, caregiverIds)
                Log.d(TAG, "Caregiver batch alert ($type, count=${caregiverIds.size}) HTTP $code")
                return code to retryable.isEmpty()
            }
            NativeAuthTokenManager.drainErrorStream(conn)
            if (code == 400) {
                // Backward-compatible fallback for legacy single-recipient send-fcm.
                var allOk = true
                var lastCode = code
                for (cid in caregiverIds) {
                    val single = JSONObject(payload).apply {
                        remove("receiverIds")
                        put("receiverId", cid)
                    }.toString()
                    val (sc, ok) = postSingleSendFcm(auth, single)
                    lastCode = sc
                    if (!ok) allOk = false
                }
                return lastCode to allOk
            }
            code to false
        } catch (e: Exception) {
            Log.w(TAG, "Caregiver batch alert ($type) failed (${e.javaClass.simpleName})")
            -1 to false
        } finally {
            conn?.disconnect()
        }
    }

    private fun postSingleSendFcm(auth: SupabaseAuthContext, payload: String): Pair<Int, Boolean> {
        var conn: HttpURLConnection? = null
        return try {
            val url = URL("${auth.supabaseUrl}/functions/v1/send-fcm")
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
            if (code !in 200..299) NativeAuthTokenManager.drainErrorStream(conn)
            code to (code in 200..299)
        } catch (_: Exception) {
            -1 to false
        } finally {
            conn?.disconnect()
        }
    }

    private data class Quad<A, B, C, D>(val first: A, val second: B, val third: C, val fourth: D)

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
        val initialAuth = NativeAuthTokenManager.getValidAuth(context) ?: return
        val now = System.currentTimeMillis()
        val records = mutableListOf<AlarmScheduleRecord>()
        val encodedUserId = NativeAuthTokenManager.encodeQueryValue(initialAuth.userId)

        // 1. Fetch active tasks for receiver (with single 401 retry)
        val (authAfterTasks, tasksPair) = NativeAuthTokenManager.executeWith401Retry(
            context = context,
            initialAuth = initialAuth,
            statusOf = { it.first }
        ) { activeAuth ->
            fetchJsonArrayWithStatus(
                activeAuth,
                "${activeAuth.supabaseUrl}/rest/v1/tasks?receiver_id=eq.$encodedUserId&alarm_enabled=eq.true&select=*"
            )
        }
        val tasksArr = tasksPair?.second ?: return // Keep existing alarms untouched on network error
        val auth = authAfterTasks ?: initialAuth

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

        // 2. Fetch upcoming events for receiver (preserve local event_* if this request fails!)
        val nowIso = NativeAuthTokenManager.encodeQueryValue(toUtcIso(now - AlarmScheduler.PAST_GRACE_MS))
        val (_, eventsPair) = NativeAuthTokenManager.executeWith401Retry(
            context = context,
            initialAuth = auth,
            statusOf = { it.first }
        ) { activeAuth ->
            fetchJsonArrayWithStatus(
                activeAuth,
                "${activeAuth.supabaseUrl}/rest/v1/events?receiver_id=eq.$encodedUserId&event_time=gte.$nowIso&select=*"
            )
        }
        val eventsArr = eventsPair?.second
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
        } else {
            Log.w(TAG, "Events fetch failed during sync; preserving existing local event_* alarms")
        }

        AlarmScheduler.syncSnapshot(
            context = context,
            snapshot = records,
            preserveExistingEvents = (eventsArr == null)
        )
    }

    private fun fetchJsonArrayWithStatus(auth: SupabaseAuthContext, urlString: String): Pair<Int, JSONArray?> {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(urlString).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 6_000
                readTimeout = 6_000
                setRequestProperty("apikey", auth.supabaseAnonKey)
                setRequestProperty("Authorization", "Bearer ${auth.accessToken}")
            }
            val code = conn.responseCode
            if (code in 200..299) {
                val text = BufferedReader(InputStreamReader(conn.inputStream, Charsets.UTF_8)).use { it.readText() }
                code to JSONArray(text)
            } else {
                NativeAuthTokenManager.drainErrorStream(conn)
                val safePath = urlString.substringAfter("/rest/v1/", "rest").substringBefore('?')
                Log.w(TAG, "GET $safePath returned HTTP $code")
                code to null
            }
        } catch (e: Exception) {
            val safePath = urlString.substringAfter("/rest/v1/", "rest").substringBefore('?')
            Log.w(TAG, "GET $safePath failed (${e.javaClass.simpleName})")
            -1 to null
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
