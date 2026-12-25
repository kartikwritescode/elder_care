package com.eldercare.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class Phase4ReliabilityTest {

    @Test
    fun geofenceTransition_rapidEnterAfterExit_resetsOutsideSoNextExitAlerts() {
        val t0 = 1_700_000_000_000L

        // 1. Real EXIT -> outside=true, alert=true
        val exit1 = GeofenceBroadcastReceiver.evaluateTransition(
            transitionName = "EXIT",
            lastTransition = "ENTER",
            lastTransitionAt = t0 - 10 * 60_000L,
            wasOutside = false,
            nowMs = t0
        )
        assertFalse(exit1.shouldIgnore)
        assertTrue(exit1.isNowOutside)
        assertTrue(exit1.shouldAlertCaregiver)

        // 2. Rapid ENTER 30s later (inside 2-min BOUNCE_COOLDOWN_MS)
        //    MUST set isNowOutside=false so a subsequent real EXIT is NOT dropped!
        val rapidEnter = GeofenceBroadcastReceiver.evaluateTransition(
            transitionName = "ENTER",
            lastTransition = "EXIT",
            lastTransitionAt = t0,
            wasOutside = true,
            nowMs = t0 + 30_000L
        )
        assertFalse(rapidEnter.shouldIgnore)
        assertFalse(rapidEnter.isNowOutside)
        assertFalse(rapidEnter.shouldAlertCaregiver)

        // 3. Genuine EXIT 5 min later -> alerts caregiver!
        val exit2 = GeofenceBroadcastReceiver.evaluateTransition(
            transitionName = "EXIT",
            lastTransition = "ENTER",
            lastTransitionAt = t0 + 30_000L,
            wasOutside = rapidEnter.isNowOutside,
            nowMs = t0 + 5 * 60_000L
        )
        assertFalse(exit2.shouldIgnore)
        assertTrue(exit2.isNowOutside)
        assertTrue(exit2.shouldAlertCaregiver)
    }

    @Test
    fun geofenceTransition_duplicateWithinWindow_isIgnored() {
        val t0 = 1_700_000_000_000L
        val dup = GeofenceBroadcastReceiver.evaluateTransition(
            transitionName = "EXIT",
            lastTransition = "EXIT",
            lastTransitionAt = t0,
            wasOutside = true,
            nowMs = t0 + 60_000L
        )
        assertTrue(dup.shouldIgnore)
        assertFalse(dup.shouldAlertCaregiver)
    }

    @Test
    fun heartbeatWorker_retryPolicyAndPerRecipientBatchParsing() {
        // Permanent 4xx must NOT trigger WorkManager infinite retries
        assertFalse(HeartbeatWorker.isRetryableHttpCode(400))
        assertFalse(HeartbeatWorker.isRetryableHttpCode(403))
        assertFalse(HeartbeatWorker.isRetryableHttpCode(404))
        assertFalse(HeartbeatWorker.isRetryableHttpCode(422))
        // Transient errors DO retry
        assertTrue(HeartbeatWorker.isRetryableHttpCode(-1))
        assertTrue(HeartbeatWorker.isRetryableHttpCode(408))
        assertTrue(HeartbeatWorker.isRetryableHttpCode(429))
        assertTrue(HeartbeatWorker.isRetryableHttpCode(500))
        assertTrue(HeartbeatWorker.isRetryableHttpCode(503))

        // Retry cap & 24h TTL drop poison pills
        assertFalse(HeartbeatWorker.shouldDropPendingEvent(2, 60_000L))
        assertTrue(HeartbeatWorker.shouldDropPendingEvent(5, 60_000L))
        assertTrue(HeartbeatWorker.shouldDropPendingEvent(1, 25L * 60L * 60L * 1000L))

        // Per-recipient batch parsing retries ONLY transiently failed recipients
        val batchJson = """
            {
              "success": false,
              "sentCount": 1,
              "failedCount": 2,
              "results": [
                {"receiverId": "cg-1", "ok": true, "status": "sent"},
                {"receiverId": "cg-2", "ok": false, "status": "unregistered"},
                {"receiverId": "cg-3", "ok": false, "status": "failed"}
              ]
            }
        """.trimIndent()
        assertEquals(
            listOf("cg-3"),
            HeartbeatWorker.parseRetryableRecipientsFromBatch(batchJson, listOf("cg-1", "cg-2", "cg-3"))
        )
    }

    @Test
    fun alarmBootReceiver_debouncesRepeatedBroadcastsAndIdentifiesQuickboot() {
        AlarmBootReceiver.resetDebounceForTesting()
        val t0 = 1_700_000_000_000L

        assertTrue(AlarmBootReceiver.isQuickbootAction("android.intent.action.QUICKBOOT_POWERON"))
        assertTrue(AlarmBootReceiver.isQuickbootAction("com.htc.intent.action.QUICKBOOT_POWERON"))
        assertFalse(AlarmBootReceiver.isQuickbootAction("android.intent.action.BOOT_COMPLETED"))

        assertTrue(AlarmBootReceiver.shouldProcessBootBroadcast("android.intent.action.BOOT_COMPLETED", t0))
        assertFalse(AlarmBootReceiver.shouldProcessBootBroadcast("android.intent.action.BOOT_COMPLETED", t0 + 5_000L))
        assertTrue(AlarmBootReceiver.shouldProcessBootBroadcast("android.intent.action.BOOT_COMPLETED", t0 + 35_000L))
        assertTrue(AlarmBootReceiver.shouldProcessBootBroadcast("android.intent.action.TIMEZONE_CHANGED", t0 + 36_000L))
        AlarmBootReceiver.resetDebounceForTesting()
    }
}
