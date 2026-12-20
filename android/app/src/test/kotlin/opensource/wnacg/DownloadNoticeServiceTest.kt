package opensource.wnacg

import android.app.Service
import org.junit.Assert.assertEquals
import org.junit.Test

// Needs the Android Gradle unit-test runtime (android.jar default values);
// kept apart so the pure Kotlin tests can run offline without Gradle.
class DownloadNoticeServiceTest {
    @Test
    fun downloadNoticeService_returnsStartNotStickyAndHandlesTimeout() {
        val service = DownloadNoticeService()
        assertEquals(Service.START_NOT_STICKY, service.onStartCommand(null, 0, 1))
        service.onTimeout(1, 1)
        service.onTaskRemoved(null)
        service.onDestroy()
    }
}
