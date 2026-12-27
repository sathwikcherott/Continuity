package local.continuity

import android.app.Notification
import org.junit.Assert.assertEquals
import org.junit.Test

class NotificationPreviewTest {
    @Test fun privatePreviewsRequireOptInWhileLocked() {
        assertEquals(PreviewMode.PUBLIC_ONLY, previewMode(Notification.VISIBILITY_PRIVATE, true, false))
        assertEquals(PreviewMode.FULL, previewMode(Notification.VISIBILITY_PRIVATE, true, true))
        assertEquals(PreviewMode.PUBLIC_ONLY, previewMode(42, true, true))
    }

    @Test fun secretAlertsNeverMirrorAndPublicAlertsRemainVisible() {
        for (locked in listOf(false, true)) {
            for (optIn in listOf(false, true)) {
                assertEquals(PreviewMode.SKIP, previewMode(Notification.VISIBILITY_SECRET, locked, optIn))
                assertEquals(PreviewMode.FULL, previewMode(Notification.VISIBILITY_PUBLIC, locked, optIn))
                if (!locked) assertEquals(PreviewMode.FULL, previewMode(Notification.VISIBILITY_PRIVATE, locked, optIn))
            }
        }
    }
}
