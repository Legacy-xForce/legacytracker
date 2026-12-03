package com.legacy.legacytracker.tracking

import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.max
import kotlin.math.roundToLong

/**
 * Adds up how long GPS ran each day and why, so battery reports can be compared across phones.
 * [save] receives the totals to persist; hand them back as [saved] after a restart.
 */
class GpsUsage(saved: String?, private val save: (String) -> Unit) {
    private data class Key(val day: String, val cause: String)
    private class Total(var millis: Long = 0, var count: Int = 0)

    private val totals = HashMap<Key, Total>()
    private var cause: String? = null
    private var since = 0L

    init {
        saved?.lineSequence()?.forEach { line ->
            val parts = line.split('\t')
            if (parts.size == 4) {
                totals[Key(parts[0], parts[1])] =
                    Total(parts[2].toLongOrNull() ?: 0, parts[3].toIntOrNull() ?: 0)
            }
        }
    }

    /**
     * What GPS is running for from [nowMs] on; null when it is off. Also saves the time so far, so
     * calling it again with the same cause is a checkpoint.
     */
    fun mark(next: String?, nowMs: Long = System.currentTimeMillis()) {
        if (cause == null && next == null) return
        val day = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date(nowMs))
        cause?.let { total(day, it).millis += max(0L, nowMs - since) }
        if (next != null && next != cause) total(day, next).count++
        cause = next
        since = nowMs
        val days = totals.keys.map { it.day }.distinct().sortedDescending().take(Tuning.GPS_USAGE_DAYS).toSet()
        totals.keys.retainAll { it.day in days }
        save(totals.entries.joinToString("\n") { (k, t) -> "${k.day}\t${k.cause}\t${t.millis}\t${t.count}" })
    }

    fun clear() {
        totals.clear()
        cause = null
    }

    /** Newest day first, biggest consumer first. */
    fun lines(): List<String> = totals.entries
        .sortedWith(compareByDescending<Map.Entry<Key, Total>> { it.key.day }.thenByDescending { it.value.millis })
        .map { (k, t) -> "${k.day}  ${k.cause}: ${(t.millis / 60_000.0).roundToLong()} min, ${t.count}x" }

    private fun total(day: String, cause: String) = totals.getOrPut(Key(day, cause)) { Total() }

    companion object {
        private val DISTANCE = Regex("[0-9]+ m ")

        /** "1234 m from parked spot" and "56 m from parked spot" are the same cause. */
        fun normalize(reason: String) = reason.replace(DISTANCE, "")
    }
}
