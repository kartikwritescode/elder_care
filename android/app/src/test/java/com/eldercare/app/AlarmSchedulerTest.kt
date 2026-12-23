package com.eldercare.app

import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar
import java.util.TimeZone

class AlarmSchedulerTest {

    @Test
    fun requestCodeFor_hasZeroCollisionsAcrossIds1To1000AndNamespaces() {
        val namespaces = listOf("main", "advance", "alarm_service_notif", "missed_notif")
        val seenAcrossAll = mutableSetOf<Int>()

        for (ns in namespaces) {
            val seenInNs = mutableSetOf<Int>()
            for (id in 1..1000) {
                val code = AlarmScheduler.requestCodeFor(ns, id.toString())
                assertTrue("Expected positive request code for $ns:$id, got $code", code > 0)
                assertTrue("Collision within namespace $ns for ID $id", seenInNs.add(code))
                assertTrue("Cross-namespace collision for $ns:$id (code=$code)", seenAcrossAll.add(code))
            }
            assertEquals(1000, seenInNs.size)
        }
        assertEquals(4000, seenAcrossAll.size)
    }

    @Test
    fun rootAlarmId_normalizesLegacyAndNestedSnoozeIds() {
        assertEquals("42", AlarmScheduler.rootAlarmId("42"))
        assertEquals("42", AlarmScheduler.rootAlarmId("snooze_42"))
        assertEquals("42", AlarmScheduler.rootAlarmId("snooze_snooze_42"))
        assertEquals("42", AlarmScheduler.rootAlarmId("snooze:42"))
        assertEquals("snooze:42", AlarmScheduler.snoozeIdFor("snooze_snooze_42"))
    }

    @Test
    fun stripSnoozePrefix_removesRepeatedPrefixes() {
        assertEquals("Morning Meds", AlarmScheduler.stripSnoozePrefix("Snoozed: Snoozed: Morning Meds"))
        assertEquals("Task Reminder", AlarmScheduler.stripSnoozePrefix("Snoozed: "))
    }

    @Test
    fun calculateNextOccurrence_dailyAdvancesEvenIfFiredEarly() {
        val tz = TimeZone.getTimeZone("UTC")
        val last = calendarMillis(tz, 2026, Calendar.JANUARY, 10, 8, 30)
        // Fired 500ms early! Must still advance to Jan 11 instead of repeating Jan 10.
        val now = last - 500L

        val next = AlarmScheduler.calculateNextOccurrence(last, "daily", JSONArray(), now, tz)
        val cal = Calendar.getInstance(tz).apply { timeInMillis = next }

        assertEquals(11, cal.get(Calendar.DAY_OF_MONTH))
        assertEquals(8, cal.get(Calendar.HOUR_OF_DAY))
        assertEquals(30, cal.get(Calendar.MINUTE))
    }

    @Test
    fun calculateNextOccurrence_weeklyAdvancesBySevenDays() {
        val tz = TimeZone.getTimeZone("UTC")
        val last = calendarMillis(tz, 2026, Calendar.JANUARY, 5, 9, 15) // Monday
        val now = calendarMillis(tz, 2026, Calendar.JANUARY, 5, 9, 16)

        val next = AlarmScheduler.calculateNextOccurrence(last, "weekly", JSONArray(), now, tz)
        val cal = Calendar.getInstance(tz).apply { timeInMillis = next }

        assertEquals(12, cal.get(Calendar.DAY_OF_MONTH))
        assertEquals(Calendar.MONDAY, cal.get(Calendar.DAY_OF_WEEK))
        assertEquals(9, cal.get(Calendar.HOUR_OF_DAY))
        assertEquals(15, cal.get(Calendar.MINUTE))
    }

    @Test
    fun calculateNextOccurrence_customSelectsNextMatchingDay() {
        val tz = TimeZone.getTimeZone("UTC")
        val last = calendarMillis(tz, 2026, Calendar.JANUARY, 5, 19, 0) // Monday
        val now = calendarMillis(tz, 2026, Calendar.JANUARY, 5, 19, 1)
        val days = JSONArray(listOf("Mon", "wed", "FRI"))

        val next = AlarmScheduler.calculateNextOccurrence(last, "custom", days, now, tz)
        val cal = Calendar.getInstance(tz).apply { timeInMillis = next }

        assertEquals(7, cal.get(Calendar.DAY_OF_MONTH)) // Wednesday
        assertEquals(Calendar.WEDNESDAY, cal.get(Calendar.DAY_OF_WEEK))
        assertEquals(19, cal.get(Calendar.HOUR_OF_DAY))
        assertEquals(0, cal.get(Calendar.MINUTE))
    }

    @Test
    fun calculateNextOccurrence_customWithEmptyDaysReturnsSentinel() {
        val tz = TimeZone.getTimeZone("UTC")
        val last = calendarMillis(tz, 2026, Calendar.JANUARY, 5, 8, 0)
        val now = calendarMillis(tz, 2026, Calendar.JANUARY, 6, 8, 0)

        assertEquals(-1L, AlarmScheduler.calculateNextOccurrence(last, "custom", JSONArray(), now, tz))
    }

    @Test
    fun calculateNextOccurrence_dailyPreservesLocalWallTimeAcrossDstSpringForward() {
        val tz = TimeZone.getTimeZone("America/New_York")
        val last = calendarMillis(tz, 2025, Calendar.MARCH, 8, 9, 0)
        val now = calendarMillis(tz, 2025, Calendar.MARCH, 8, 9, 5)

        val next = AlarmScheduler.calculateNextOccurrence(last, "daily", JSONArray(), now, tz, 9, 0)
        val cal = Calendar.getInstance(tz).apply { timeInMillis = next }

        assertEquals(9, cal.get(Calendar.DAY_OF_MONTH))
        assertEquals(9, cal.get(Calendar.HOUR_OF_DAY))
        assertEquals(0, cal.get(Calendar.MINUTE))
        assertEquals(23L * 60L * 60L * 1000L, next - last)
    }

    @Test
    fun calculateNextOccurrence_dailyPreservesLocalWallTimeAcrossDstFallBack() {
        val tz = TimeZone.getTimeZone("America/New_York")
        val last = calendarMillis(tz, 2025, Calendar.NOVEMBER, 1, 9, 0)
        val now = calendarMillis(tz, 2025, Calendar.NOVEMBER, 1, 9, 5)

        val next = AlarmScheduler.calculateNextOccurrence(last, "daily", JSONArray(), now, tz, 9, 0)
        val cal = Calendar.getInstance(tz).apply { timeInMillis = next }

        assertEquals(2, cal.get(Calendar.DAY_OF_MONTH))
        assertEquals(9, cal.get(Calendar.HOUR_OF_DAY))
        assertEquals(0, cal.get(Calendar.MINUTE))
        assertEquals(25L * 60L * 60L * 1000L, next - last)
    }

    @Test
    fun calculateNextOccurrence_rollsOverYearEndCleanly() {
        val tz = TimeZone.getTimeZone("UTC")
        val last = calendarMillis(tz, 2026, Calendar.DECEMBER, 31, 23, 55)
        val now = calendarMillis(tz, 2026, Calendar.DECEMBER, 31, 23, 56)

        val next = AlarmScheduler.calculateNextOccurrence(last, "daily", JSONArray(), now, tz, 23, 55)
        val cal = Calendar.getInstance(tz).apply { timeInMillis = next }

        assertEquals(2027, cal.get(Calendar.YEAR))
        assertEquals(Calendar.JANUARY, cal.get(Calendar.MONTH))
        assertEquals(1, cal.get(Calendar.DAY_OF_MONTH))
        assertEquals(23, cal.get(Calendar.HOUR_OF_DAY))
        assertEquals(55, cal.get(Calendar.MINUTE))
    }

    private fun calendarMillis(
        tz: TimeZone,
        year: Int,
        month: Int,
        day: Int,
        hour: Int,
        minute: Int
    ): Long {
        return Calendar.getInstance(tz).apply {
            set(Calendar.YEAR, year)
            set(Calendar.MONTH, month)
            set(Calendar.DAY_OF_MONTH, day)
            set(Calendar.HOUR_OF_DAY, hour)
            set(Calendar.MINUTE, minute)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis
    }
}
