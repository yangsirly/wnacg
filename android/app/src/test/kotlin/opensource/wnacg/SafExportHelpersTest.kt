package opensource.wnacg

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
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
}
