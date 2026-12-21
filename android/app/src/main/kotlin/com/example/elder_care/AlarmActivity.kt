package com.example.elder_care

import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.core.content.ContextCompat
import android.util.Log
import android.view.WindowManager
import android.widget.Button
import android.widget.TextView
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class AlarmActivity : ComponentActivity() {
    private var tvTime: TextView? = null
    private var tvDate: TextView? = null
    private var tvTitle: TextView? = null
    private var tvDosage: TextView? = null
    private var tvInstructions: TextView? = null
    private var btnStop: Button? = null
    private var btnSnooze: Button? = null
    private var btnTake: Button? = null
    private var dismissReceiverRegistered = false

    private val dismissReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AlarmService.ACTION_DISMISS_ACTIVITY) {
                Log.d("ALARM_DEBUG", "Dismiss broadcast received; finishing AlarmActivity")
                finish()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ContextCompat.registerReceiver(
            this,
            dismissReceiver,
            IntentFilter(AlarmService.ACTION_DISMISS_ACTIVITY),
            ContextCompat.RECEIVER_NOT_EXPORTED
        )
        dismissReceiverRegistered = true
        val alarmId = intent.getStringExtra("alarm_id") ?: "unknown"
        Log.d("ALARM_DEBUG", "🚀 AlarmActivity launched for ID: $alarmId")

        // Professional Unlock & Wake Screen logic for Alarms
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
            val keyguardManager = getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
            keyguardManager.requestDismissKeyguard(this, null)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                        WindowManager.LayoutParams.FLAG_DISMISS_KEYGUARD or
                        WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON or
                        WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            )
        }

        setContentView(R.layout.activity_alarm)

        // Block accidental back-button / predictive back-gesture dismissal while
        // the alarm is active so the user must tap TAKE NOW, SNOOZE, or DISMISS.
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

        val now = Date()
        val timeFormat = SimpleDateFormat("HH:mm", Locale.getDefault())
        val dateFormat = SimpleDateFormat("EEEE, MMM dd", Locale.getDefault())

        tvTime?.text = timeFormat.format(now)
        tvDate?.text = dateFormat.format(now)

        val alarmTitle = intent.getStringExtra("alarm_title")
        val dosage = intent.getStringExtra("dosage")
        val instructions = intent.getStringExtra("instructions")
        val isSOS = intent.getBooleanExtra("is_sos", false)

        if (isSOS) {
            tvTitle?.text = "EMERGENCY ALERT (SOS)"
            tvTitle?.setTextColor(0xFFFF0000.toInt())
            btnSnooze?.visibility = android.view.View.GONE
            btnTake?.visibility = android.view.View.GONE
        } else {
            if (!alarmTitle.isNullOrEmpty()) {
                tvTitle?.text = alarmTitle
            }
            if (!dosage.isNullOrEmpty()) {
                tvDosage?.text = dosage
                tvDosage?.visibility = android.view.View.VISIBLE
            }
            if (!instructions.isNullOrEmpty()) {
                tvInstructions?.text = instructions
                tvInstructions?.visibility = android.view.View.VISIBLE
            }
        }

        btnStop?.setOnClickListener {
            Log.d("ALARM_DEBUG", "Alarm dismissed by user")
            stopAlarm()
        }

        btnSnooze?.setOnClickListener {
            Log.d("ALARM_DEBUG", "Alarm snoozed (10 mins)")
            val safeTitle = alarmTitle?.takeIf { it.isNotBlank() } ?: "Task Reminder"
            val snoozeTime = System.currentTimeMillis() + (10 * 60 * 1000)
            AlarmScheduler.schedule(
                this,
                "snooze_$alarmId",
                snoozeTime,
                "Snoozed: $safeTitle",
                dosage,
                instructions
            )
            stopAlarm()
        }

        btnTake?.setOnClickListener {
            Log.d("ALARM_DEBUG", "Medication marked as TAKEN for $alarmId")
            // Persist locally so Flutter reconciles Supabase completion cleanly on resume
            // (and dispatches immediately if the Flutter engine is alive).
            val prefs = getSharedPreferences("elder_care_alarms", Context.MODE_PRIVATE)
            val existing = prefs.getStringSet("pending_taken_ids", emptySet())?.toMutableSet()
                ?: mutableSetOf()
            if (alarmId != "unknown") {
                existing.add(alarmId)
                prefs.edit().putStringSet("pending_taken_ids", existing).apply()
            }
            stopAlarm()
        }
    }

    override fun onDestroy() {
        if (dismissReceiverRegistered) {
            try {
                unregisterReceiver(dismissReceiver)
            } catch (_: Exception) {}
            dismissReceiverRegistered = false
        }
        super.onDestroy()
    }

    private fun stopAlarm() {
        val alarmId = intent.getStringExtra("alarm_id")
        val stopServiceIntent = Intent(this, AlarmService::class.java).apply {
            action = AlarmService.ACTION_STOP_ALARM
            if (!alarmId.isNullOrEmpty()) {
                putExtra("alarm_id", alarmId)
            }
        }
        startService(stopServiceIntent)
        finish()
    }
}
