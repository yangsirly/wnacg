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

    fun selectPreferredDisplayModeId(
        requestedMode: String,
        supportedModes: List<Pair<Int, String>>,
    ): Int? {
        if (requestedMode.isEmpty()) {
            return 0
        }
        return supportedModes.firstOrNull { it.second == requestedMode }?.first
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
}
