package local.continuity

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TransferProgressTest {
    @Test fun rateWaitsForASampleAndSmoothsChanges() {
        val rate = TransferRate(startedAtMs = 1_000)
        assertNull(rate.sample(bytes = 250, nowMs = 1_250))
        assertEquals(1_000.0, requireNotNull(rate.sample(bytes = 500, nowMs = 1_500)), 0.01)
        assertEquals(1_400.0, requireNotNull(rate.sample(bytes = 1_500, nowMs = 2_000)), 0.01)
    }

    @Test fun estimateRequiresAKnownSizeAndAnActiveTransfer() {
        val progress = PhoneConnection.Progress(bytes = 500, total = 1_000, bytesPerSecond = 400.0)
        assertEquals(0.5f, requireNotNull(progress.fraction), 0.001f)
        assertEquals(2L, progress.estimatedSeconds)
        assertNull(progress.copy(total = null).estimatedSeconds)
        assertNull(progress.copy(bytesPerSecond = null).estimatedSeconds)
        assertNull(progress.copy(finishing = true).estimatedSeconds)
    }
}
