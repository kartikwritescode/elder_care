package com.eldercare.app

import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import android.util.Log
import android.view.View
import android.view.WindowManager
import android.widget.Button
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.core.content.ContextCompat
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

class AlarmActivity : ComponentActivity() {
    private var tvTime: TextView? = null
    private var tvDate: TextView? = null
    private var tvTitle: TextView? = null
    private var tvDosage: TextView? = null
    private var tvInstructions: TextView? = null
    private var btnStop: Button? = null
    private var btnSnooze: Button? = null
    private var btnTake: Button? = null
    private var receiversRegistered = false

    // Active occurrence bound to all buttons (prevents same-minute mis-attribution).
    private var currentAlarmId: String = "unknown"
    private var currentRootTaskId: String = "unknown"
    private var currentTitle: String = "Task Reminder"
    private var currentDosage: String? = null
    private var currentInstructions: String? = null
    private var currentScheduledForMs: Long = 0L
    private var currentSnoozeCount: Int = 0
    private var currentMaxSnoozes: Int = AlarmScheduler.DEFAULT_MAX_SNOOZES
    private var currentSnoozeMinutes: Int = AlarmScheduler.DEFAULT_SNOOZE_MINUTES
    private var currentIsSOS: Boolean = false
    private var currentSosAlertId: String? = null
    private var currentSosBody: String? = null
    private val hasActed = AtomicBoolean(false)

    private val alarmBroadcastReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                AlarmService.ACTION_DISMISS_ACTIVITY -> {
                    Log.d("ALARM_DEBUG", "Dismiss broadcast received; finishing AlarmActivity")
                    finish()
                }
                AlarmService.ACTION_ALARM_UPDATED -> {
                    Log.d("ALARM_DEBUG", "Alarm updated broadcast received; rebinding UI")
                    bindFromIntent(intent)
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val filter = IntentFilter().apply {
            addAction(AlarmService.ACTION_DISMISS_ACTIVITY)
            addAction(AlarmService.ACTION_ALARM_UPDATED)
        }
        ContextCompat.registerReceiver(
            this,
            alarmBroadcastReceiver,
            filter,
            ContextCompat.RECEIVER_NOT_EXPORTED
        )
        receiversRegistered = true

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
            // Keep screen awake on API 27+ without forcing a PIN/biometric prompt
            // over urgent SOS or medication buttons.
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            )
        }

        setContentView(R.layout.activity_alarm)

        onBackPressedDispatcher.addCallback(
            this,
            object : OnBackPressedCallback(true) {
                override fun handleOnBackPressed() {
                    Log.d("ALARM_DEBUG", "Back press ignored while alarm is active")
                }
            }
        )

        tvTime = findViewById(R.id.tvTime)
        tvDate = findViewById(R.id.tvDate)
        tvTitle = findViewById(R.id.tvTitle)
        tvDosage = findViewById(R.id.tvDosage)
        tvInstructions = findViewById(R.id.tvInstructions)
        btnStop = findViewById(R.id.btnStop)
        btnSnooze = findViewById(R.id.btnSnooze)
        btnTake = findViewById(R.id.btnTake)

        bindFromIntent(intent)

        btnStop?.setOnClickListener {
            if (!hasActed.compareAndSet(false, true)) return@setOnClickListener
            Log.d("ALARM_DEBUG", "Alarm dismissed by user: $currentAlarmId")
            if (currentIsSOS) {
                val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                nm?.cancel(AlarmScheduler.requestCodeFor("fcm_fs_notif", currentAlarmId))
                nm?.cancel(AlarmScheduler.requestCodeFor("alarm_service_notif", currentAlarmId))
                val sosId = currentSosAlertId
                if (!sosId.isNullOrEmpty()) {
                    AlarmScheduler.addPendingHandledSosId(this, sosId)
                    AlarmSyncHelper.markSosAlertHandledAsync(this, sosId)
                }
            } else if (currentRootTaskId != "unknown" &&
                !AlarmScheduler.wasOccurrenceActed(this, currentRootTaskId, currentScheduledForMs)
            ) {
                AlarmScheduler.cancelSnoozesOnly(this, currentRootTaskId)
                AlarmScheduler.enqueueDoseEvent(
                    context = this,
                    alarmId = currentAlarmId,
                    rootTaskId = currentRootTaskId,
                    title = currentTitle,
                    scheduledForMs = currentScheduledForMs,
                    action = "dismissed",
                    actedAtMs = System.currentTimeMillis(),
                    snoozeCount = currentSnoozeCount
                )
                AlarmSyncHelper.flushOutboxAsync(this)
            }
            stopCurrentAlarm()
        }

        btnSnooze?.setOnClickListener {
            if (currentIsSOS || currentSnoozeCount >= currentMaxSnoozes) return@setOnClickListener
            if (!hasActed.compareAndSet(false, true)) return@setOnClickListener
            val nextCount = currentSnoozeCount + 1
            val snoozeTime = System.currentTimeMillis() + (currentSnoozeMinutes * 60 * 1000L)
            val normalizedSnoozeId = AlarmScheduler.snoozeIdFor(currentRootTaskId)

            Log.d("ALARM_DEBUG", "Alarm snoozed ($nextCount/$currentMaxSnoozes) for $currentSnoozeMinutes mins: $normalizedSnoozeId")

            if (!AlarmScheduler.wasOccurrenceActed(this, currentRootTaskId, currentScheduledForMs)) {
                AlarmScheduler.scheduleRecord(
                    context = this,
                    record = AlarmScheduleRecord(
                        id = normalizedSnoozeId,
                        triggerTime = snoozeTime,
                        title = currentTitle,
                        dosage = currentDosage,
                        instructions = currentInstructions,
                        repeatType = "none",
                        snoozeCount = nextCount,
                        maxSnoozes = currentMaxSnoozes,
                        snoozeMinutes = currentSnoozeMinutes,
                        scheduledForMs = currentScheduledForMs
                    ),
                    skipIfPast = false
                )

                AlarmScheduler.enqueueDoseEvent(
                    context = this,
                    alarmId = currentAlarmId,
                    rootTaskId = currentRootTaskId,
                    title = currentTitle,
                    scheduledForMs = currentScheduledForMs,
                    action = "snoozed",
                    actedAtMs = System.currentTimeMillis(),
                    snoozeCount = nextCount
                )
                AlarmSyncHelper.flushOutboxAsync(this)
            }
            stopCurrentAlarm()
        }

        btnTake?.setOnClickListener {
            if (!hasActed.compareAndSet(false, true)) return@setOnClickListener
            Log.d("ALARM_DEBUG", "Medication marked as TAKEN for root=$currentRootTaskId")
            if (currentRootTaskId != "unknown" &&
                !AlarmScheduler.wasOccurrenceActed(this, currentRootTaskId, currentScheduledForMs)
            ) {
                AlarmScheduler.cancelSnoozesOnly(this, currentRootTaskId)
                AlarmScheduler.enqueueDoseEvent(
                    context = this,
                    alarmId = currentAlarmId,
                    rootTaskId = currentRootTaskId,
                    title = currentTitle,
                    scheduledForMs = currentScheduledForMs,
                    action = "taken",
                    actedAtMs = System.currentTimeMillis(),
                    snoozeCount = currentSnoozeCount
                )
                AlarmSyncHelper.flushOutboxAsync(this)
            }
            stopCurrentAlarm()
        }
    }

    override fun onNewIntent(newIntent: Intent) {
        super.onNewIntent(newIntent)
        setIntent(newIntent)
        Log.d("ALARM_DEBUG", "onNewIntent received; rebinding AlarmActivity")
        bindFromIntent(newIntent)
    }

    private fun bindFromIntent(source: Intent?) {
        if (source == null) return
        hasActed.set(false)
        currentAlarmId = source.getStringExtra("alarm_id")?.trim()?.takeIf { it.isNotEmpty() } ?: "unknown"
        currentRootTaskId = source.getStringExtra("root_task_id")?.trim()?.takeIf { it.isNotEmpty() }
            ?: AlarmScheduler.rootAlarmId(currentAlarmId)
        val rawTitle = source.getStringExtra("alarm_title")
            ?: getString(R.string.alarm_default_task_reminder)
        currentTitle = AlarmScheduler.stripSnoozePrefix(rawTitle)
        currentDosage = source.getStringExtra("dosage")?.takeIf { it.isNotBlank() && it != "null" }
        currentInstructions = source.getStringExtra("instructions")?.takeIf { it.isNotBlank() && it != "null" }
        val nowMs = System.currentTimeMillis()
        currentScheduledForMs = source.getLongExtra("scheduled_for_ms", nowMs).let { if (it > 0L) it else nowMs }
        currentSnoozeCount = source.getIntExtra("snooze_count", 0).coerceAtLeast(0)
        currentMaxSnoozes = source.getIntExtra("max_snoozes", AlarmScheduler.DEFAULT_MAX_SNOOZES).coerceIn(0, 10)
        currentSnoozeMinutes = source.getIntExtra("snooze_minutes", AlarmScheduler.DEFAULT_SNOOZE_MINUTES).coerceIn(1, 60)
        currentIsSOS = source.getBooleanExtra("is_sos", false)
        currentSosAlertId = source.getStringExtra("sos_alert_id")?.trim()?.takeIf { it.isNotEmpty() && it != "null" }
        currentSosBody = source.getStringExtra("sos_body")?.trim()?.takeIf { it.isNotEmpty() && it != "null" }

        val now = Date(nowMs)
        tvTime?.text = SimpleDateFormat("HH:mm", Locale.getDefault()).format(now)
        tvDate?.text = SimpleDateFormat("EEEE, MMM dd", Locale.getDefault()).format(now)

        if (currentIsSOS) {
            tvTitle?.text = currentTitle.takeIf { it.isNotBlank() && it != "Task Reminder" }
                ?: getString(R.string.alarm_emergency_sos_title)
            tvTitle?.setTextColor(0xFFFF0000.toInt())
            tvDosage?.visibility = View.GONE
            if (!currentSosBody.isNullOrEmpty()) {
                tvInstructions?.text = currentSosBody
                tvInstructions?.visibility = View.VISIBLE
            } else {
                tvInstructions?.visibility = View.GONE
            }
            btnSnooze?.visibility = View.GONE
            btnTake?.visibility = View.GONE
        } else {
            tvTitle?.text = currentTitle
            tvTitle?.setTextColor(0xFFFFFFFF.toInt())

            if (!currentDosage.isNullOrEmpty()) {
                tvDosage?.text = currentDosage
                tvDosage?.visibility = View.VISIBLE
            } else {
                tvDosage?.visibility = View.GONE
            }

            if (!currentInstructions.isNullOrEmpty()) {
                tvInstructions?.text = currentInstructions
                tvInstructions?.visibility = View.VISIBLE
            } else {
                tvInstructions?.visibility = View.GONE
            }

            btnTake?.visibility = View.VISIBLE
            if (currentSnoozeCount >= currentMaxSnoozes) {
                btnSnooze?.visibility = View.GONE
            } else {
                btnSnooze?.visibility = View.VISIBLE
                btnSnooze?.text = if (currentSnoozeCount > 0) {
                    "${getString(R.string.alarm_action_snooze)} ($currentSnoozeCount/$currentMaxSnoozes)"
                } else {
                    getString(R.string.alarm_action_snooze)
                }
            }
        }
    }

    override fun onDestroy() {
        if (receiversRegistered) {
            try { unregisterReceiver(alarmBroadcastReceiver) } catch (_: Exception) {}
            receiversRegistered = false
        }
        super.onDestroy()
    }

    private fun stopCurrentAlarm() {
        val stopServiceIntent = Intent(this, AlarmService::class.java).apply {
            action = AlarmService.ACTION_STOP_ALARM
            putExtra("alarm_id", currentAlarmId)
        }
        startService(stopServiceIntent)
        finish()
    }
}
