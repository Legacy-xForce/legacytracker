package com.legacy.legacytracker.tracking

import org.junit.Assert.assertEquals
import org.junit.Test

class GpsUsageTest {
    private val noon = 1_800_000_000_000L
    private val minute = 60_000L

    @Test
    fun addsUpTimeAndSessionsPerCauseAndSurvivesARestart() {
        var saved: String? = null
        val usage = GpsUsage(null) { saved = it }
        usage.mark("trip: visit ended", noon)
        usage.mark("trip: visit ended", noon + 2 * minute) // checkpoint, not a new session
        usage.mark("app on screen", noon + 5 * minute)
        usage.mark(null, noon + 6 * minute)
        usage.mark(null, noon + 60 * minute) // off time counts for nothing

        val lines = GpsUsage(saved) {}.lines().map { it.substringAfter("  ") }
        assertEquals(listOf("trip: visit ended: 5 min, 1x", "app on screen: 1 min, 1x"), lines)
    }

    @Test
    fun keepsOnlyTheLastWeek() {
        val usage = GpsUsage(null) {}
        for (day in 0..9) {
            val start = noon + day * 24 * 60 * minute
            usage.mark("ping: app opened", start)
            usage.mark(null, start + minute)
        }
        assertEquals(Tuning.GPS_USAGE_DAYS, usage.lines().size)
    }

    @Test
    fun distancesDoNotSplitACause() {
        assertEquals("significant change from parked spot", GpsUsage.normalize("significant change 1234 m from parked spot"))
    }

    @Test
    fun roadSpeedBuysATunnelMoreTime() {
        assertEquals(Tuning.NO_FIX_TIMEOUT_MS, Tuning.noFixTimeoutMs(-1f))
        assertEquals(Tuning.NO_FIX_TIMEOUT_MS, Tuning.noFixTimeoutMs(1.5f))
        assertEquals(Tuning.NO_FIX_TIMEOUT_FAST_MS, Tuning.noFixTimeoutMs(25f))
    }
}
