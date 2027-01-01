package opensource.wnacg

import org.junit.Assert.assertEquals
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

    @Test
    fun resolveWindowPrivacyPolicy_handlesApi33AndLegacyAndroid() {
        // Android 13+ (API 33+): background blur hides Recents without FLAG_SECURE.
        assertEquals(
            AndroidPlatformHelpers.WindowPrivacyPolicy(
                setFlagSecure = false,
                recentsScreenshotEnabled = false,
            ),
            AndroidPlatformHelpers.resolveWindowPrivacyPolicy(
                sdkInt = 33,
                hideRecents = true,
                blockScreenshots = false,
            ),
        )
        // Android 13+: strict screenshot blocking sets FLAG_SECURE and disables Recents snapshots.
        assertEquals(
            AndroidPlatformHelpers.WindowPrivacyPolicy(
                setFlagSecure = true,
                recentsScreenshotEnabled = false,
            ),
            AndroidPlatformHelpers.resolveWindowPrivacyPolicy(
                sdkInt = 34,
                hideRecents = false,
                blockScreenshots = true,
            ),
        )
        // Android 13+: both disabled clears FLAG_SECURE and re-enables Recents snapshots.
        assertEquals(
            AndroidPlatformHelpers.WindowPrivacyPolicy(
                setFlagSecure = false,
                recentsScreenshotEnabled = true,
            ),
            AndroidPlatformHelpers.resolveWindowPrivacyPolicy(
                sdkInt = 33,
                hideRecents = false,
                blockScreenshots = false,
            ),
        )
        // Below Android 13 (API 32): either toggle falls back to FLAG_SECURE.
        assertEquals(
            AndroidPlatformHelpers.WindowPrivacyPolicy(
                setFlagSecure = true,
                recentsScreenshotEnabled = null,
            ),
            AndroidPlatformHelpers.resolveWindowPrivacyPolicy(
                sdkInt = 32,
                hideRecents = true,
                blockScreenshots = false,
            ),
        )
        assertEquals(
            AndroidPlatformHelpers.WindowPrivacyPolicy(
                setFlagSecure = false,
                recentsScreenshotEnabled = null,
            ),
            AndroidPlatformHelpers.resolveWindowPrivacyPolicy(
                sdkInt = 32,
                hideRecents = false,
                blockScreenshots = false,
            ),
        )
    }

    @Test
    fun buildDownloadVolumeMaps_deduplicatesFiltersUnmountedAndLabelsVolumes() {
        val maps = AndroidPlatformHelpers.buildDownloadVolumeMaps(
            listOf(
                AndroidPlatformHelpers.StorageVolumeCandidate(
                    canonicalPath = "/data/user/0/opensource.wnacg/files",
                    isInternal = true,
                    isRemovable = false,
                    isEmulated = false,
                    mounted = true,
                    writable = true,
                    totalBytes = 64_000_000_000L,
                    availableBytes = 12_000_000_000L,
                ),
                AndroidPlatformHelpers.StorageVolumeCandidate(
                    canonicalPath = "/data/user/0/opensource.wnacg/files",
                    isInternal = true,
                    isRemovable = false,
                    isEmulated = false,
                    mounted = true,
                    writable = true,
                    totalBytes = 64_000_000_000L,
                    availableBytes = 12_000_000_000L,
                ),
                AndroidPlatformHelpers.StorageVolumeCandidate(
                    canonicalPath = "/storage/unmounted/Android/data/opensource.wnacg/files",
                    isInternal = false,
                    isRemovable = true,
                    isEmulated = false,
                    mounted = false,
                    writable = false,
                    totalBytes = 128_000_000_000L,
                    availableBytes = 80_000_000_000L,
                ),
                AndroidPlatformHelpers.StorageVolumeCandidate(
                    canonicalPath = "/storage/ABCD-1234/Android/data/opensource.wnacg/files",
                    isInternal = false,
                    isRemovable = true,
                    isEmulated = false,
                    mounted = true,
                    writable = true,
                    totalBytes = 128_000_000_000L,
                    availableBytes = 80_000_000_000L,
                    systemDescription = null,
                ),
                AndroidPlatformHelpers.StorageVolumeCandidate(
                    canonicalPath = "/storage/EFGH-5678/Android/data/opensource.wnacg/files",
                    isInternal = false,
                    isRemovable = true,
                    isEmulated = false,
                    mounted = true,
                    writable = false,
                    totalBytes = 32_000_000_000L,
                    availableBytes = 4_000_000_000L,
                    systemDescription = "SanDisk SD",
                ),
            ),
        )
        assertEquals(3, maps.size)
        assertEquals("内部存储", maps[0]["label"])
        assertEquals(true, maps[0]["isInternal"])
        assertEquals("SD 卡", maps[1]["label"])
        assertEquals(true, maps[1]["writable"])
        assertEquals(true, maps[1]["isRemovable"])
        assertEquals("SanDisk SD", maps[2]["label"])
        assertEquals(false, maps[2]["writable"])
    }
}
