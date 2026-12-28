package local.continuity

import org.junit.Assert.*
import org.junit.Test

class NotificationThrottleTest {
    @Test fun firstAndFinalProgressBypassRateLimit() {
        val limiter = NotificationThrottle()
        assertTrue(limiter.shouldPost(0, false))
        assertFalse(limiter.shouldPost(100, false))
        assertTrue(limiter.shouldPost(700, false))
        assertTrue(limiter.shouldPost(710, true))
        limiter.reset()
        assertTrue(limiter.shouldPost(720, false))
    }

    @Test fun simultaneousDirectionsAreIndependent() {
        val upload = NotificationThrottle()
        val download = NotificationThrottle()
        assertTrue(upload.shouldPost(100, false))
        assertTrue(download.shouldPost(110, false))
        assertFalse(upload.shouldPost(120, false))
    }
}
