package com.example.elder_care

import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar
import java.util.TimeZone

class AlarmSchedulerTest {

    @Test
    fun requestCodeFor_hasZeroCollisionsAcrossIds1To1000AndNamespaces() {
        val namespaces = listOf("main", "advance", "alarm_service_notif")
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
        assertEquals(3000, seenAcrossAll.size)
    }

    @Test
    fun requestCodeFor_isDeterministic() {
        val first = AlarmScheduler.requestCodeFor("main", "42")
        val second = AlarmScheduler.requestCodeFor("main", "42")
        assertEquals(first, second)
    }

    @Test
    fun calculateNextOccurrence_dailyAdvancesToNextDayPreservingTime() {
        val tz = TimeZone.getTimeZone("UTC")
        val last = calendarMillis(tz, 2026, Calendar.JANUARY, 10, 8, 30)
        val now = calendarMillis(tz, 2026, Calendar.JANUARY, 10, 8, 31)

        val next = AlarmScheduler.calculateNextOccurrence(last, "daily", JSONArray(), now, tz)
        val cal = Calendar.getInstance(tz).apply { timeInMillis = next }

        assertEquals(2026, cal.get(Calendar.YEAR))
        assertEquals(Calendar.JANUARY, cal.get(Calendar.MONTH))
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
        // 2026-01-05 is Monday
        val last = calendarMillis(tz, 2026, Calendar.JANUARY, 5, 19, 0)
        val now = calendarMillis(tz, 2026, Calendar.JANUARY, 5, 19, 1)
        val days = JSONArray(listOf("mon", "wed", "fri"))

        val next = AlarmScheduler.calculateNextOccurrence(last, "custom", days, now, tz)
        val cal = Calendar.getInstance(tz).apply { timeInMillis = next }

        assertEquals(2026, cal.get(Calendar.YEAR))
        assertEquals(Calendar.JANUARY, cal.get(Calendar.MONTH))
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

        val next = AlarmScheduler.calculateNextOccurrence(last, "custom", JSONArray(), now, tz)
        assertEquals(-1L, next)
    }

    @Test
    fun calculateNextOccurrence_tomorrowAndNoneReturnSentinel() {
        val tz = TimeZone.getTimeZone("UTC")
        val last = calendarMillis(tz, 2026, Calendar.JANUARY, 5, 8, 0)
        val now = calendarMillis(tz, 2026, Calendar.JANUARY, 5, 8, 5)

        assertEquals(-1L, AlarmScheduler.calculateNextOccurrence(last, "tomorrow", JSONArray(), now, tz))
        assertEquals(-1L, AlarmScheduler.calculateNextOccurrence(last, "none", JSONArray(), now, tz))
    }

    @Test
    fun calculateNextOccurrence_dailyPreservesLocalWallTimeAcrossDstSpringForward() {
        val tz = TimeZone.getTimeZone("America/New_York")
        // Spring forward in US occurs Sunday 2025-03-09 at 02:00 EST -> 03:00 EDT
        val last = calendarMillis(tz, 2025, Calendar.MARCH, 8, 9, 0)
        val now = calendarMillis(tz, 2025, Calendar.MARCH, 8, 9, 5)

        val next = AlarmScheduler.calculateNextOccurrence(last, "daily", JSONArray(), now, tz)
        val cal = Calendar.getInstance(tz).apply { timeInMillis = next }

        assertEquals(2025, cal.get(Calendar.YEAR))
        assertEquals(Calendar.MARCH, cal.get(Calendar.MONTH))
        assertEquals(9, cal.get(Calendar.DAY_OF_MONTH))
        assertEquals(9, cal.get(Calendar.HOUR_OF_DAY))
        assertEquals(0, cal.get(Calendar.MINUTE))
        // 23 elapsed hours across spring-forward boundary
        assertEquals(23L * 60L * 60L * 1000L, next - last)
    }

    @Test
    fun calculateNextOccurrence_dailyPreservesLocalWallTimeAcrossDstFallBack() {
        val tz = TimeZone.getTimeZone("America/New_York")
        // Fall back in US occurs Sunday 2025-11-02 at 02:00 EDT -> 01:00 EST
        val last = calendarMillis(tz, 2025, Calendar.NOVEMBER, 1, 9, 0)
        val now = calendarMillis(tz, 2025, Calendar.NOVEMBER, 1, 9, 5)

        val next = AlarmScheduler.calculateNextOccurrence(last, "daily", JSONArray(), now, tz)
        val cal = Calendar.getInstance(tz).apply { timeInMillis = next }

        assertEquals(2025, cal.get(Calendar.YEAR))
        assertEquals(Calendar.NOVEMBER, cal.get(Calendar.MONTH))
        assertEquals(2, cal.get(Calendar.DAY_OF_MONTH))
        assertEquals(9, cal.get(Calendar.HOUR_OF_DAY))
        assertEquals(0, cal.get(Calendar.MINUTE))
        // 25 elapsed hours across fall-back boundary
        assertEquals(25L * 60L * 60L * 1000L, next - last)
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
