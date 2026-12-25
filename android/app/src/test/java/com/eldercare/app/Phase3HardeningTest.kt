package com.eldercare.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class Phase3HardeningTest {

    @Test
    fun nativeAuthTokenManager_needsRefresh_handlesZeroExpiredAndFuture() {
        val now = 1_700_000_000_000L
        assertTrue(NativeAuthTokenManager.needsRefresh(0L, now))
        assertTrue(NativeAuthTokenManager.needsRefresh(-5L, now))
        assertTrue(NativeAuthTokenManager.needsRefresh(now - 1_000L, now))
        assertTrue(NativeAuthTokenManager.needsRefresh(now + 30_000L, now))
        assertFalse(NativeAuthTokenManager.needsRefresh(now + 120_000L, now))
    }

    @Test
    fun nativeAuthTokenManager_urlValidationAndEncoding() {
        assertTrue(NativeAuthTokenManager.isValidHttpsUrl("https://vcjztyllikszcdmhthvy.supabase.co"))
        assertFalse(NativeAuthTokenManager.isValidHttpsUrl("http://insecure.supabase.co"))
        assertFalse(NativeAuthTokenManager.isValidHttpsUrl(""))
        assertFalse(NativeAuthTokenManager.isValidHttpsUrl(null))

        val encoded = NativeAuthTokenManager.encodeQueryValue("abc&or=(id.eq.1)")
        assertFalse(encoded.contains("&"))
        assertFalse(encoded.contains("="))
    }

    @Test
    fun alarmSyncHelper_outboxDisposition_protectsCaregiverAlertsAndPreventsPoisonPills() {
        // RPC succeeded but caregiver FCM failed -> keep item to retry FCM only!
        assertEquals(
            AlarmSyncHelper.OutboxDisposition.MARK_RPC_CONFIRMED_RETRY_FCM,
            AlarmSyncHelper.computeOutboxDisposition(
                rpcOk = true,
                isDuplicate = false,
                rpcStatus = 200,
                needsCaregiverAlert = true,
                fcmSent = false,
                retryCount = 1,
                ageMs = 5_000L
            )
        )

        // RPC succeeded and FCM sent -> remove
        assertEquals(
            AlarmSyncHelper.OutboxDisposition.REMOVE,
            AlarmSyncHelper.computeOutboxDisposition(
                rpcOk = true,
                isDuplicate = false,
                rpcStatus = 200,
                needsCaregiverAlert = true,
                fcmSent = true,
                retryCount = 1,
                ageMs = 5_000L
            )
        )

        // Permanent 4xx RPC error -> drop immediately (no poison-pill loop)
        for (status in listOf(400, 403, 404, 422)) {
            assertEquals(
                AlarmSyncHelper.OutboxDisposition.REMOVE,
                AlarmSyncHelper.computeOutboxDisposition(
                    rpcOk = false,
                    isDuplicate = false,
                    rpcStatus = status,
                    needsCaregiverAlert = true,
                    fcmSent = false,
                    retryCount = 1,
                    ageMs = 1_000L
                )
            )
        }

        // Transient 503 under retry cap -> retry later
        assertEquals(
            AlarmSyncHelper.OutboxDisposition.RETRY_LATER,
            AlarmSyncHelper.computeOutboxDisposition(
                rpcOk = false,
                isDuplicate = false,
                rpcStatus = 503,
                needsCaregiverAlert = true,
                fcmSent = false,
                retryCount = 2,
                ageMs = 60_000L
            )
        )

        // Transient 503 past retry cap or 24h TTL -> remove
        assertEquals(
            AlarmSyncHelper.OutboxDisposition.REMOVE,
            AlarmSyncHelper.computeOutboxDisposition(
                rpcOk = false,
                isDuplicate = false,
                rpcStatus = 503,
                needsCaregiverAlert = true,
                fcmSent = false,
                retryCount = 5,
                ageMs = 60_000L
            )
        )
        assertEquals(
            AlarmSyncHelper.OutboxDisposition.REMOVE,
            AlarmSyncHelper.computeOutboxDisposition(
                rpcOk = false,
                isDuplicate = false,
                rpcStatus = 503,
                needsCaregiverAlert = true,
                fcmSent = false,
                retryCount = 1,
                ageMs = 25L * 60L * 60L * 1000L
            )
        )
    }

    @Test
    fun alarmService_shouldDeduplicateQueued_usesOccurrenceTimestamp() {
        val base = ActiveAlarmItem(
            alarmId = "42",
            rootTaskId = "42",
            title = "BP Pill",
            dosage = "5mg",
            instructions = null,
            scheduledForMs = 1_700_000_000_000L,
            snoozeCount = 0,
            maxSnoozes = 3,
            snoozeMinutes = 10,
            isSOS = false
        )
        val sameOccurrence = base.copy(alarmId = "snooze:42")
        val differentOccurrence = base.copy(scheduledForMs = 1_700_003_600_000L)
        val sos = base.copy(alarmId = "SOS", rootTaskId = "SOS", isSOS = true)

        assertTrue(AlarmService.shouldDeduplicateQueued(base, sameOccurrence))
        assertFalse(AlarmService.shouldDeduplicateQueued(base, differentOccurrence))
        assertFalse(AlarmService.shouldDeduplicateQueued(base, sos))
    }

    @Test
    fun fcmService_matchesActiveUserPure_failsClosed() {
        assertFalse(MyFirebaseMessagingService.matchesActiveUserPure(null, "u1"))
        assertFalse(MyFirebaseMessagingService.matchesActiveUserPure("", "u1"))
        assertFalse(MyFirebaseMessagingService.matchesActiveUserPure("u1", null))
        assertFalse(MyFirebaseMessagingService.matchesActiveUserPure("u1", ""))
        assertFalse(MyFirebaseMessagingService.matchesActiveUserPure("u1", "u2"))
        assertTrue(MyFirebaseMessagingService.matchesActiveUserPure("u1", "u1"))
    }

    @Test
    fun fcmService_lruDedup_keepsMultipleTasksIndependently() {
        MyFirebaseMessagingService.clearDedupState()
        MyFirebaseMessagingService.recordScheduledVersion("10", 5000L)
        MyFirebaseMessagingService.recordScheduledVersion("20", 6000L)
        MyFirebaseMessagingService.recordScheduledVersion("30", 7000L)

        assertTrue(MyFirebaseMessagingService.shouldSkipRedundantSync("10", 5000L, 5000L))
        assertTrue(MyFirebaseMessagingService.shouldSkipRedundantSync("20", 6000L, 6000L))
        assertTrue(MyFirebaseMessagingService.shouldSkipRedundantSync("30", 7000L, 7000L))
        assertFalse(MyFirebaseMessagingService.shouldSkipRedundantSync("99", 9999L, 9999L))
        MyFirebaseMessagingService.clearDedupState()
    }
}
