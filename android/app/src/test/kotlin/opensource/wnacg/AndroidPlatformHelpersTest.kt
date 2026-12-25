package opensource.wnacg

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.charset.StandardCharsets

class AndroidPlatformHelpersTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun resolveDataLocalPath_handlesDefaultTrimAndInvalidTargets() {
        val defaultDir = tempFolder.newFolder("files")
        assertEquals(defaultDir.absolutePath, AndroidPlatformHelpers.resolveDataLocalPath(defaultDir))

        val customDir = tempFolder.newFolder("custom_data")
        val marker = File(defaultDir, "data.local")
        marker.writeText("  ${customDir.absolutePath}\r\n", StandardCharsets.UTF_8)
        assertEquals(customDir.absolutePath, AndroidPlatformHelpers.resolveDataLocalPath(defaultDir))

        marker.writeText("${File(defaultDir, "missing_dir").absolutePath}\n", StandardCharsets.UTF_8)
        assertEquals(defaultDir.absolutePath, AndroidPlatformHelpers.resolveDataLocalPath(defaultDir))

        val regularFile = tempFolder.newFile("not_a_dir.txt")
        marker.writeText(regularFile.absolutePath, StandardCharsets.UTF_8)
        assertEquals(defaultDir.absolutePath, AndroidPlatformHelpers.resolveDataLocalPath(defaultDir))

        marker.writeText("   \n", StandardCharsets.UTF_8)
        assertEquals(defaultDir.absolutePath, AndroidPlatformHelpers.resolveDataLocalPath(defaultDir))
    }

    @Test
    fun selectPreferredDisplayModeId_handlesEmptyMatchAndMissing() {
        val modes = listOf(
            1 to "{id=1, width=1080, height=2400, fps=60.0}",
            2 to "{id=2, width=1080, height=2400, fps=120.0}",
        )
        assertEquals(0, AndroidPlatformHelpers.selectPreferredDisplayModeId("", modes))
        assertEquals(
            2,
            AndroidPlatformHelpers.selectPreferredDisplayModeId(
                "{id=2, width=1080, height=2400, fps=120.0}",
                modes,
            ),
        )
        assertNull(AndroidPlatformHelpers.selectPreferredDisplayModeId("unknown-mode", modes))
    }

    @Test
    fun clampScreenBrightness_clampsRangeAndHandlesNonFiniteValues() {
        assertEquals(0.01f, AndroidPlatformHelpers.clampScreenBrightness(0.0), 1e-6f)
        assertEquals(0.01f, AndroidPlatformHelpers.clampScreenBrightness(-0.5), 1e-6f)
        assertEquals(0.45f, AndroidPlatformHelpers.clampScreenBrightness(0.45), 1e-6f)
        assertEquals(1.0f, AndroidPlatformHelpers.clampScreenBrightness(1.5), 1e-6f)
        assertEquals(1.0f, AndroidPlatformHelpers.clampScreenBrightness(Double.NaN), 1e-6f)
        assertEquals(1.0f, AndroidPlatformHelpers.clampScreenBrightness(Double.POSITIVE_INFINITY), 1e-6f)
    }

    @Test
    fun resolveDisplayCutoutMode_mapsBooleanToShortEdgesOrNever() {
        assertEquals(1, AndroidPlatformHelpers.resolveDisplayCutoutMode(true, 1, 2))
        assertEquals(2, AndroidPlatformHelpers.resolveDisplayCutoutMode(false, 1, 2))
    }
}
