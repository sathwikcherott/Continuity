package local.continuity

internal class TransferRate(startedAtMs: Long) {
    private var previousAtMs = startedAtMs
    private var previousBytes = 0L
    private var rate: Double? = null

    fun sample(bytes: Long, nowMs: Long): Double? {
        val elapsed = nowMs - previousAtMs
        if (elapsed < 500) return rate
        val measured = (bytes - previousBytes) * 1_000.0 / elapsed
        rate = rate?.let { it * 0.6 + measured * 0.4 } ?: measured
        previousAtMs = nowMs
        previousBytes = bytes
        return rate
    }
}
