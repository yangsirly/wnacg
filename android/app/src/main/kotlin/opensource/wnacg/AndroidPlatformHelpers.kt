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
}
