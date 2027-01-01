package opensource.wnacg

import java.io.File
import java.nio.charset.StandardCharsets

internal object AndroidPlatformHelpers {

    fun resolveDataLocalPath(
        defaultDir: File,
        markerFile: File = File(defaultDir, "data.local"),
    ): String {
        if (markerFile.isFile && markerFile.canRead()) {
            val candidate = markerFile.readBytes()
                .toString(StandardCharsets.UTF_8)
                .trim()
            if (candidate.isNotEmpty() && File(candidate).isDirectory) {
                return candidate
            }
        }
        return defaultDir.absolutePath
    }

    const val MIN_SCREEN_BRIGHTNESS = 0.01f
    const val MAX_SCREEN_BRIGHTNESS = 1.0f

    fun clampScreenBrightness(value: Double): Float {
        if (value.isNaN() || value.isInfinite()) {
            return MAX_SCREEN_BRIGHTNESS
        }
        return value.toFloat().coerceIn(MIN_SCREEN_BRIGHTNESS, MAX_SCREEN_BRIGHTNESS)
    }

    fun resolveDisplayCutoutMode(
        showInCutout: Boolean,
        shortEdgesMode: Int,
        neverMode: Int,
    ): Int {
        return if (showInCutout) shortEdgesMode else neverMode
    }

    internal data class WindowPrivacyPolicy(
        val setFlagSecure: Boolean,
        val recentsScreenshotEnabled: Boolean?,
    )

    fun resolveWindowPrivacyPolicy(
        sdkInt: Int,
        hideRecents: Boolean,
        blockScreenshots: Boolean,
    ): WindowPrivacyPolicy {
        if (sdkInt >= 33) {
            return WindowPrivacyPolicy(
                setFlagSecure = blockScreenshots,
                recentsScreenshotEnabled = !(hideRecents || blockScreenshots),
            )
        }
        return WindowPrivacyPolicy(
            setFlagSecure = hideRecents || blockScreenshots,
            recentsScreenshotEnabled = null,
        )
    }

    internal data class StorageVolumeCandidate(
        val canonicalPath: String,
        val isInternal: Boolean,
        val isRemovable: Boolean,
        val isEmulated: Boolean,
        val mounted: Boolean,
        val writable: Boolean,
        val totalBytes: Long,
        val availableBytes: Long,
        val systemDescription: String? = null,
    )

    internal fun buildDownloadVolumeMaps(
        candidates: List<StorageVolumeCandidate>,
    ): List<Map<String, Any>> {
        val seenPaths = LinkedHashSet<String>()
        val result = ArrayList<Map<String, Any>>()
        var sdCardCount = 0
        var externalCount = 0

        for (candidate in candidates) {
            val normalizedPath = candidate.canonicalPath.trim()
            if (normalizedPath.isEmpty() || !candidate.mounted) {
                continue
            }
            if (!seenPaths.add(normalizedPath)) {
                continue
            }
            val label = when {
                candidate.isInternal -> "内部存储"
                candidate.isRemovable -> {
                    sdCardCount += 1
                    val desc = candidate.systemDescription?.trim().orEmpty()
                    if (desc.isNotEmpty() && !desc.equals("Internal shared storage", ignoreCase = true)) {
                        desc
                    } else if (sdCardCount == 1) {
                        "SD 卡"
                    } else {
                        "SD 卡 $sdCardCount"
                    }
                }
                else -> {
                    externalCount += 1
                    val desc = candidate.systemDescription?.trim().orEmpty()
                    if (desc.isNotEmpty() && !desc.equals("Internal shared storage", ignoreCase = true)) {
                        desc
                    } else if (externalCount == 1) {
                        "外部存储"
                    } else {
                        "外部存储 $externalCount"
                    }
                }
            }
            result.add(
                mapOf(
                    "path" to normalizedPath,
                    "label" to label,
                    "totalBytes" to candidate.totalBytes.coerceAtLeast(0L),
                    "availableBytes" to candidate.availableBytes.coerceAtLeast(0L),
                    "writable" to candidate.writable,
                    "isInternal" to candidate.isInternal,
                    "isRemovable" to candidate.isRemovable,
                ),
            )
        }
        return result
    }
}
