package opensource.wnacg

import java.net.URLDecoder
import java.util.Locale

internal object SafExportHelpers {
    private const val MAX_CONFLICT_ATTEMPTS = 10000

    fun isTreeUriString(uriString: String?): Boolean {
        if (uriString.isNullOrBlank()) return false
        val trimmed = uriString.trim()
        if (trimmed != uriString) return false
        if (!trimmed.startsWith("content://")) return false
        if (trimmed.any { it.code < 0x20 || it.code == 0x7f }) return false
        val afterScheme = trimmed.removePrefix("content://")
        val slashIndex = afterScheme.indexOf('/')
        if (slashIndex <= 0) return false
        val path = afterScheme.substring(slashIndex)
        return path.startsWith("/tree/") && path.length > "/tree/".length
    }

    fun buildReadableTreeLabel(
        treeUriString: String,
        queriedDisplayName: String? = null,
    ): String {
        val treeId = extractTreeDocumentId(treeUriString)
        if (!treeId.isNullOrBlank()) {
            val colonIndex = treeId.indexOf(':')
            if (colonIndex >= 0) {
                val volume = treeId.substring(0, colonIndex).trim()
                val rawRelative = treeId.substring(colonIndex + 1).trim().trim('/')
                val relativeSegments = rawRelative
                    .split('/')
                    .map { it.trim() }
                    .filter { it.isNotEmpty() }

                if (volume.equals("primary", ignoreCase = true)) {
                    if (relativeSegments.isEmpty()) {
                        return "内部存储"
                    }
                    return relativeSegments.joinToString(" / ")
                }
                if (volume.isNotEmpty()) {
                    if (relativeSegments.isEmpty()) {
                        return volume
                    }
                    return (listOf(volume) + relativeSegments).joinToString(" / ")
                }
            }
        }

        val cleanedQuery = queriedDisplayName?.trim().orEmpty()
        if (cleanedQuery.isNotEmpty()) {
            return cleanedQuery
        }

        if (!treeId.isNullOrBlank()) {
            val fallbackSegments = treeId
                .trim('/')
                .split('/')
                .map { it.trim() }
                .filter { it.isNotEmpty() }
            if (fallbackSegments.isNotEmpty()) {
                return fallbackSegments.joinToString(" / ")
            }
        }

        return "已授权文件夹"
    }

    fun extractTreeDocumentId(treeUriString: String): String? {
        val marker = "/tree/"
        val idx = treeUriString.indexOf(marker)
        if (idx < 0) return null
        var raw = treeUriString.substring(idx + marker.length)
        val docIdx = raw.indexOf("/document/")
        if (docIdx >= 0) {
            raw = raw.substring(0, docIdx)
        }
        val queryIdx = raw.indexOf('?')
        if (queryIdx >= 0) {
            raw = raw.substring(0, queryIdx)
        }
        val fragmentIdx = raw.indexOf('#')
        if (fragmentIdx >= 0) {
            raw = raw.substring(0, fragmentIdx)
        }
        if (raw.isEmpty()) return null
        return runCatching { URLDecoder.decode(raw, "UTF-8") }.getOrDefault(raw)
    }

    fun resolveUniqueDisplayName(
        baseName: String,
        extension: String,
        existingNames: Set<String>,
        maxAttempts: Int = MAX_CONFLICT_ATTEMPTS,
    ): String {
        val normalizedExisting = existingNames
            .asSequence()
            .map { it.trim().lowercase(Locale.ROOT) }
            .filter { it.isNotEmpty() }
            .toHashSet()

        val limit = maxAttempts.coerceAtLeast(1)
        for (suffix in 0 until limit) {
            val candidate = if (suffix == 0) {
                "$baseName$extension"
            } else {
                "$baseName ($suffix)$extension"
            }
            if (!normalizedExisting.contains(candidate.lowercase(Locale.ROOT))) {
                return candidate
            }
        }
        throw IllegalStateException(
            "Unable to allocate a unique output filename for \"$baseName$extension\".",
        )
    }
}
