package opensource.wnacg

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SafExportHelpersTest {

    @Test
    fun isTreeUriStringAcceptsValidSafTreeUrisAndRejectsOthers() {
        assertTrue(
            SafExportHelpers.isTreeUriString(
                "content://com.android.externalstorage.documents/tree/primary%3ADownload%2Fwnacg",
            ),
        )
        assertTrue(
            SafExportHelpers.isTreeUriString(
                "content://com.android.externalstorage.documents/tree/1A2B-3C4D%3AComics",
            ),
        )
        assertFalse(SafExportHelpers.isTreeUriString(""))
        assertFalse(SafExportHelpers.isTreeUriString("/storage/emulated/0/Download"))
        assertFalse(
            SafExportHelpers.isTreeUriString(
                "content://com.android.externalstorage.documents/document/primary%3ADownload",
            ),
        )
        assertFalse(
            SafExportHelpers.isTreeUriString(
                " content://com.android.externalstorage.documents/tree/primary%3ADownload",
            ),
        )
    }

    @Test
    fun buildReadableTreeLabelFormatsPrimaryAndRemovableVolumes() {
        assertEquals(
            "Download / wnacg",
            SafExportHelpers.buildReadableTreeLabel(
                "content://com.android.externalstorage.documents/tree/primary%3ADownload%2Fwnacg",
            ),
        )
        assertEquals(
            "内部存储",
            SafExportHelpers.buildReadableTreeLabel(
                "content://com.android.externalstorage.documents/tree/primary%3A",
            ),
        )
        assertEquals(
            "1A2B-3C4D / Comics",
            SafExportHelpers.buildReadableTreeLabel(
                "content://com.android.externalstorage.documents/tree/1A2B-3C4D%3AComics",
            ),
        )
        assertEquals(
            "My Comics",
            SafExportHelpers.buildReadableTreeLabel(
                "content://org.example.provider/tree/opaque-id",
                queriedDisplayName = "My Comics",
            ),
        )
    }

    @Test
    fun resolveUniqueDisplayNameAvoidsCaseInsensitiveCollisions() {
        val existing = setOf("My Comic.cbz", "my comic (1).cbz")
        assertEquals(
            "My Comic (2).cbz",
            SafExportHelpers.resolveUniqueDisplayName(
                baseName = "My Comic",
                extension = ".cbz",
                existingNames = existing,
            ),
        )
        assertEquals(
            "Fresh Comic.pdf",
            SafExportHelpers.resolveUniqueDisplayName(
                baseName = "Fresh Comic",
                extension = ".pdf",
                existingNames = existing,
            ),
        )
    }

    @Test
    fun resolveUniqueDisplayNameNormalizedMatchesStatelessResolution() {
        val rawExisting = setOf("  My Comic.cbz  ", "MY COMIC (1).CBZ", "other.pdf", "   ")
        val normalized = SafExportHelpers.normalizeDisplayNames(rawExisting)

        assertEquals(
            SafExportHelpers.resolveUniqueDisplayName("My Comic", ".cbz", rawExisting),
            SafExportHelpers.resolveUniqueDisplayNameNormalized("My Comic", ".cbz", normalized),
        )
        assertEquals(
            "My Comic (2).cbz",
            SafExportHelpers.resolveUniqueDisplayNameNormalized("My Comic", ".cbz", normalized),
        )
        assertEquals(
            SafExportHelpers.resolveUniqueDisplayName("OTHER", ".pdf", rawExisting),
            SafExportHelpers.resolveUniqueDisplayNameNormalized("OTHER", ".pdf", normalized),
        )
        assertEquals(
            "OTHER (1).pdf",
            SafExportHelpers.resolveUniqueDisplayNameNormalized("OTHER", ".pdf", normalized),
        )
        assertEquals(
            "Fresh.cbz",
            SafExportHelpers.resolveUniqueDisplayNameNormalized("Fresh", ".cbz", normalized),
        )
    }

    @Test
    fun batchSessionManagerTracksCommittedNamesOnlyAndCleansUpSessions() {
        val manager = SafBatchSessionManager<String>()
        val uri1 = "content://com.android.externalstorage.documents/tree/primary%3ADownload%2Fwnacg"
        val uri2 = "content://com.android.externalstorage.documents/tree/primary%3ADocuments%2Fcomics"

        val session1 = manager.createSession(
            treeUriStr = uri1,
            treeDocId = "primary:Download/wnacg",
            parentDocRef = "parent-1",
            existingNames = listOf("Alpha.cbz", "  ALPHA (1).CBZ "),
        )
        assertEquals(1, manager.activeSessionCount)
        assertNotNull(manager.getSession(session1.sessionId, uri1))
        // Mismatched URI must not reuse session.
        assertNull(manager.getSession(session1.sessionId, uri2))

        // First resolution avoids pre-existing case-insensitive collisions.
        val firstCandidate = manager.resolveUniqueDisplayName(session1, "Alpha", ".cbz")
        assertEquals("Alpha (2).cbz", firstCandidate)

        // If the write fails or is cancelled before commit, the candidate is NOT reserved.
        val retryCandidate = manager.resolveUniqueDisplayName(session1, "Alpha", ".cbz")
        assertEquals("Alpha (2).cbz", retryCandidate)

        // Recording after commit reserves the name for subsequent files in the batch.
        manager.recordCommittedName(session1, firstCandidate)
        val secondCandidate = manager.resolveUniqueDisplayName(session1, "Alpha", ".cbz")
        assertEquals("Alpha (3).cbz", secondCandidate)

        // Ending the session removes it cleanly.
        assertTrue(manager.endSession(session1.sessionId))
        assertFalse(manager.endSession(session1.sessionId))
        assertNull(manager.getSession(session1.sessionId, uri1))
        assertEquals(0, manager.activeSessionCount)

        // invalidateTreeUri removes only sessions matching the released URI.
        val sA = manager.createSession(uri1, "doc1", "p1", emptyList())
        val sB = manager.createSession(uri2, "doc2", "p2", emptyList())
        assertEquals(2, manager.activeSessionCount)
        manager.invalidateTreeUri(uri1)
        assertNull(manager.getSession(sA.sessionId, uri1))
        assertNotNull(manager.getSession(sB.sessionId, uri2))
        assertEquals(1, manager.activeSessionCount)

        // clear() removes all remaining sessions (used on channel dispose).
        manager.clear()
        assertEquals(0, manager.activeSessionCount)
        assertNull(manager.getSession(sB.sessionId, uri2))
    }
}
