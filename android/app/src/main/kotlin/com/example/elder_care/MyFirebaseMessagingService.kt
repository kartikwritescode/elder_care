package com.example.elder_care

import android.app.ActivityManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.media.AudioAttributes
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

class MyFirebaseMessagingService : FirebaseMessagingService() {
    override fun onMessageReceived(remoteMessage: RemoteMessage) {
        Log.d("FCM_DEBUG", "🔔 Message received from: ${remoteMessage.from}")
        
        createChannels()

        val data = remoteMessage.data
        if (data.isNotEmpty()) {
            val type = data["type"]
            Log.d("FCM_DEBUG", "Payload type: $type")

            when (type) {
                "schedule_alarm" -> {
                    val targetReceiverId = data["receiver_id"]
                    val activeUserId = GeofencePrefs.getAuthUserId(this)
                    if (!targetReceiverId.isNullOrBlank() &&
                        !activeUserId.isNullOrBlank() &&
                        targetReceiverId != activeUserId
                    ) {
                        Log.w("FCM_DEBUG", "Ignoring schedule_alarm for non-active user")
                        return
                    }
                    val alarmId = data["alarm_id"] ?: return
                    val alarmTime = data["alarm_time"]?.toLongOrNull() ?: return
                    val title = data["title"]?.trim()?.takeIf { it.isNotEmpty() } ?: "Task Reminder"
                    val dosage = data["dosage"]
                    val instructions = data["instructions"]
                    val repeatType = data["repeat_type"] ?: "none"
                    val repeatDaysStr = data["repeat_days"] ?: "[]"
                    
                    val repeatDays = try {
                        val arr = JSONArray(repeatDaysStr)
                        val list = mutableListOf<String>()
                        for (i in 0 until arr.length()) {
                            list.add(arr.getString(i))
                        }
                        list
                    } catch (e: JSONException) {
                        emptyList<String>()
                    }
                    
                    Log.d("FCM_DEBUG", "Scheduling local alarm: $alarmId at $alarmTime")
                    AlarmScheduler.schedule(
                        this, 
                        alarmId, 
                        alarmTime, 
                        title, 
                        dosage, 
                        instructions, 
                        repeatType, 
                        repeatDays
                    )
                    
                    val advanceTime = alarmTime - (10 * 60 * 1000)
                    if (advanceTime > System.currentTimeMillis() && repeatType == "none") {
                        AlarmScheduler.scheduleAdvanceNotification(this, alarmId, advanceTime, title)
                    }
                }
                "cancel_alarm" -> {
                    val targetReceiverId = data["receiver_id"]
                    val activeUserId = GeofencePrefs.getAuthUserId(this)
                    if (!targetReceiverId.isNullOrBlank() &&
                        !activeUserId.isNullOrBlank() &&
                        targetReceiverId != activeUserId
                    ) {
                        Log.w("FCM_DEBUG", "Ignoring cancel_alarm for non-active user")
                        return
                    }
                    val alarmId = data["alarm_id"] ?: return
                    Log.d("FCM_DEBUG", "Cancelling local alarm: $alarmId")
                    AlarmScheduler.cancel(this, alarmId)
                }
                "alarm_trigger" -> {
                    val targetReceiverId = data["receiver_id"]
                    val activeUserId = GeofencePrefs.getAuthUserId(this)
                    if (!targetReceiverId.isNullOrBlank() &&
                        !activeUserId.isNullOrBlank() &&
                        targetReceiverId != activeUserId
                    ) {
                        Log.w("FCM_DEBUG", "Ignoring alarm_trigger for non-active user")
                        return
                    }
                    val alarmId = data["alarm_id"]?.takeIf { it.isNotBlank() } ?: "alarm"
                    val title = data["title"]?.trim()?.takeIf { it.isNotEmpty() } ?: "Medication Reminder"
                    val serviceIntent = Intent(this, AlarmService::class.java).apply {
                        putExtra("alarm_id", alarmId)
                        putExtra("alarm_title", title)
                        putExtra("is_sos", false)
                    }
                    try {
                        ContextCompat.startForegroundService(this, serviceIntent)
                    } catch (e: Exception) {
                        Log.w("FCM_DEBUG", "AlarmService start failed; falling back to notification", e)
                        showFullScreenAlarm(alarmId, title, false)
                    }
                }
                "alarm_missed" -> {
                    val title = data["title"]?.trim()?.takeIf { it.isNotEmpty() } ?: "Missed Alarm"
                    showStandardNotification(
                        ALARM_CHANNEL,
                        "Missed Alarm Alert!",
                        "The care receiver did not acknowledge alarm: $title",
                        data["alarm_id"]
                    )
                }
                "sync_geofence" -> {
                    val geofenceId = data["geofence_id"] ?: return
                    val receiverId = data["receiver_id"] ?: GeofencePrefs.getAuthUserId(this) ?: return
                    val lat = data["latitude"]?.toDoubleOrNull() ?: return
                    val lng = data["longitude"]?.toDoubleOrNull() ?: return
                    val radius = data["radius"]?.toFloatOrNull() ?: return
                    val updatedAtMs = data["updated_at_ms"]?.toLongOrNull() ?: System.currentTimeMillis()
                    val caregiverId = data["caregiver_id"]

                    Log.d("FCM_DEBUG", "Syncing native geofence: $geofenceId radius=${radius}m")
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
                    val targetReceiverId = data["receiver_id"]
                    val activeUserId = GeofencePrefs.getAuthUserId(this)
                    if (!targetReceiverId.isNullOrBlank() &&
                        !activeUserId.isNullOrBlank() &&
                        targetReceiverId != activeUserId
                    ) {
                        Log.w("FCM_DEBUG", "Ignoring remove_geofence for non-active user")
                        return
                    }
                    Log.d("FCM_DEBUG", "Removing native geofence from remote caregiver update")
                    GeofenceManager.remove(this)
                }
                "sos" -> {
                    val sosTitle = data["title"]?.trim()?.takeIf { it.isNotEmpty() }
                        ?: "EMERGENCY ALERT"
                    triggerUrgentSosAlarm(sosTitle)
                }
                "chat" -> {
                    // Only show standard notification if not already handled by FCM system tray
                    // (when remoteMessage.notification is present) and not in foreground
                    // (when Flutter's onMessage handles it).
                    if (remoteMessage.notification == null && !isForeground()) {
                        val senderName = data["sender_name"]?.trim()?.takeIf { it.isNotEmpty() }
                            ?: data["title"]?.trim()?.takeIf { it.isNotEmpty() }
                            ?: "New Message"
                        val messageText = data["message"]?.trim()?.takeIf { it.isNotEmpty() }
                            ?: data["body"]?.trim()?.takeIf { it.isNotEmpty() }
                            ?: "You received a chat message"
                        showStandardNotification(
                            "chat_channel",
                            senderName,
                            messageText,
                            data["chat_id"]
                        )
                    } else {
                        Log.d("FCM_DEBUG", "Skipping native chat notification to prevent duplicate (inForeground=${isForeground()}, hasNotification=${remoteMessage.notification != null})")
                    }
                }
                "mood_update", "location_alert", "event_update" -> {
                    if (remoteMessage.notification == null && !isForeground()) {
                        val title = data["title"]?.trim()?.takeIf { it.isNotEmpty() } ?: "Update"
                        val body = data["body"]?.trim()?.takeIf { it.isNotEmpty() } ?: "Update detected"
                        showStandardNotification(
                            "update_channel",
                            title,
                            body,
                            null
                        )
                    } else {
                        Log.d("FCM_DEBUG", "Skipping native update notification to prevent duplicate (inForeground=${isForeground()}, hasNotification=${remoteMessage.notification != null})")
                    }
                }
            }
        }
    }

    private fun isForeground(): Boolean {
        if (MainActivity.isAppInForeground) return true
        return try {
            val am = getSystemService(ACTIVITY_SERVICE) as? ActivityManager ?: return false
            val processes = am.runningAppProcesses ?: return false
            val pkg = packageName
            processes.any {
                it.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND &&
                        it.processName == pkg
            }
        } catch (e: Exception) {
            false
        }
    }

    private fun showFullScreenAlarm(alarmId: String, title: String, isSOS: Boolean) {
        val safeTitle = if (title.isNotBlank()) title.trim() else (if (isSOS) "EMERGENCY ALERT" else "Medicine Reminder")

        val intent = Intent(this, AlarmActivity::class.java).apply {
            putExtra("alarm_id", alarmId)
            putExtra("alarm_title", safeTitle)
            putExtra("is_sos", isSOS)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }

        val pendingIntent = PendingIntent.getActivity(
            this,
            alarmId.hashCode(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = NotificationCompat.Builder(this, ALARM_CHANNEL)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(safeTitle)
            .setContentText(if (isSOS) "EMERGENCY - Tap to Respond" else "Time for your task")
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setFullScreenIntent(pendingIntent, true)
            .setOngoing(true)
            .setAutoCancel(false)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)

        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(alarmId.hashCode(), builder.build())
    }

    private fun showStandardNotification(channelId: String, title: String, body: String, extraId: String?) {
        val trimmedTitle = title.trim()
        val trimmedBody = body.trim()

        // NEVER show blank notifications
        if (trimmedTitle.isEmpty() && trimmedBody.isEmpty()) {
            Log.w("FCM_DEBUG", "⚠️ Skipping blank notification: both title and body are empty")
            return
        }

        val safeTitle = if (trimmedTitle.isNotEmpty()) trimmedTitle else "ElderCare"
        val safeBody = if (trimmedBody.isNotEmpty()) trimmedBody else "You have a new notification"

        val intent = Intent(this, MainActivity::class.java).apply {
            putExtra("extra_id", extraId)
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }

        val pendingIntent = PendingIntent.getActivity(
            this,
            (safeTitle + safeBody).hashCode(),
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
        manager.notify((safeTitle + safeBody).hashCode(), builder.build())
    }

    private fun createChannels() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java)

            val alarmChannel = NotificationChannel(ALARM_CHANNEL, "Alarms", NotificationManager.IMPORTANCE_HIGH).apply {
                enableVibration(true)
                setSound(Settings.System.DEFAULT_ALARM_ALERT_URI, AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .build())
            }

            val chatChannel = NotificationChannel("chat_channel", "Chat Messages", NotificationManager.IMPORTANCE_HIGH)
            val updateChannel = NotificationChannel("update_channel", "Receiver Updates", NotificationManager.IMPORTANCE_HIGH)
            val defaultChannel = NotificationChannel("default_channel", "General Notifications", NotificationManager.IMPORTANCE_HIGH)

            manager.createNotificationChannels(listOf(alarmChannel, chatChannel, updateChannel, defaultChannel))
        }
    }

    private fun triggerUrgentSosAlarm(title: String) {
        val serviceIntent = Intent(this, AlarmService::class.java).apply {
            putExtra("alarm_id", "SOS")
            putExtra("alarm_title", title)
            putExtra("is_sos", true)
        }
        try {
            ContextCompat.startForegroundService(this, serviceIntent)
            Log.i("FCM_DEBUG", "Routed urgent SOS payload to AlarmService")
        } catch (e: Exception) {
            // Fallback to high-priority alarm-usage full-screen notification if FGS start is blocked.
            Log.w("FCM_DEBUG", "AlarmService FGS start failed for SOS; falling back to notification", e)
            showFullScreenAlarm("SOS", title, true)
        }
    }

    override fun onNewToken(token: String) {
        Log.d("FCM_DEBUG", "New FCM token received")
        val appContext = applicationContext
        GeofencePrefs.savePendingFcmToken(appContext, token)

        val auth = GeofencePrefs.getAuthContext(appContext) ?: return
        tokenSyncExecutor.execute {
            syncRefreshedTokenToSupabase(appContext, auth, token)
        }
    }

    private fun syncRefreshedTokenToSupabase(
        context: android.content.Context,
        auth: SupabaseAuthContext,
        token: String
    ) {
        var conn: HttpURLConnection? = null
        try {
            val url = URL("${auth.supabaseUrl}/rest/v1/users?id=eq.${auth.userId}")
            val body = JSONObject().put("fcm_token", token).toString()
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
            if (code in 200..299) {
                GeofencePrefs.clearPendingFcmToken(context, token)
                Log.d("FCM_DEBUG", "Synced refreshed FCM token to Supabase (HTTP $code)")
            } else {
                Log.w("FCM_DEBUG", "Failed syncing refreshed FCM token (HTTP $code); kept pending")
            }
        } catch (e: Exception) {
            Log.w("FCM_DEBUG", "Exception syncing refreshed FCM token; kept pending", e)
        } finally {
            conn?.disconnect()
        }
    }

    companion object {
        const val ALARM_CHANNEL = "alarm_channel"
        private val tokenSyncExecutor = Executors.newSingleThreadExecutor()
    }
}
