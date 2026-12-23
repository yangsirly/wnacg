package opensource.wnacg

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Document
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

class AndroidManifestConfigTest {

    private val androidNs = "http://schemas.android.com/apk/res/android"
    private val toolsNs = "http://schemas.android.com/tools"

    private fun appDir(): File {
        val direct = File("src/main/AndroidManifest.xml")
        if (direct.isFile) return File(".")
        val nested = File("app/src/main/AndroidManifest.xml")
        if (nested.isFile) return File("app")
        error("Unable to locate android/app directory from ${File(".").absolutePath}")
    }

    private fun parseXml(file: File): Document {
        assertTrue("Missing expected XML file: ${file.absolutePath}", file.isFile)
        val factory = DocumentBuilderFactory.newInstance().apply {
            isNamespaceAware = true
        }
        return factory.newDocumentBuilder().parse(file)
    }

    private fun elements(doc: Document, tag: String): List<Element> {
        val nodes = doc.getElementsByTagName(tag)
        return (0 until nodes.length).map { nodes.item(it) as Element }
    }

    @Test
    fun manifest_enforcesSecurityPermissionsBackGestureAndStartupPolicies() {
        val doc = parseXml(File(appDir(), "src/main/AndroidManifest.xml"))

        val permissions = elements(doc, "uses-permission").associate { el ->
            el.getAttributeNS(androidNs, "name") to el.getAttributeNS(androidNs, "maxSdkVersion")
        }
        assertTrue(permissions.containsKey("android.permission.INTERNET"))
        assertEquals("29", permissions["android.permission.READ_EXTERNAL_STORAGE"])
        assertEquals("29", permissions["android.permission.WRITE_EXTERNAL_STORAGE"])
        assertTrue(permissions.containsKey("android.permission.POST_NOTIFICATIONS"))
        assertTrue(permissions.containsKey("android.permission.FOREGROUND_SERVICE"))
        assertTrue(permissions.containsKey("android.permission.FOREGROUND_SERVICE_DATA_SYNC"))
        assertTrue(permissions.containsKey("android.permission.MANAGE_EXTERNAL_STORAGE"))
        assertTrue(permissions.containsKey("android.permission.REQUEST_INSTALL_PACKAGES"))
        assertFalse(permissions.containsKey("android.permission.USE_BIOMETRIC"))
        assertFalse(permissions.containsKey("android.permission.READ_INTERNAL_STORAGE"))
        assertFalse(permissions.containsKey("android.permission.WRITE_INTERNAL_STORAGE"))

        val app = elements(doc, "application").single()
        assertEquals("${'$'}{appName}", app.getAttributeNS(androidNs, "label"))
        assertEquals("false", app.getAttributeNS(androidNs, "allowBackup"))
        assertEquals("false", app.getAttributeNS(androidNs, "fullBackupContent"))
        assertEquals("@xml/data_extraction_rules", app.getAttributeNS(androidNs, "dataExtractionRules"))
        assertEquals("false", app.getAttributeNS(androidNs, "usesCleartextTraffic"))
        assertEquals("true", app.getAttributeNS(androidNs, "requestLegacyExternalStorage"))
        assertEquals("true", app.getAttributeNS(androidNs, "enableOnBackInvokedCallback"))

        val mainActivity = elements(doc, "activity").single {
            it.getAttributeNS(androidNs, "name") == ".MainActivity"
        }
        assertEquals("true", mainActivity.getAttributeNS(androidNs, "exported"))
        assertEquals("singleTop", mainActivity.getAttributeNS(androidNs, "launchMode"))

        val noticeService = elements(doc, "service").single {
            it.getAttributeNS(androidNs, "name") == ".DownloadNoticeService"
        }
        assertEquals("false", noticeService.getAttributeNS(androidNs, "exported"))
        assertEquals("dataSync", noticeService.getAttributeNS(androidNs, "foregroundServiceType"))

        val updateProvider = elements(doc, "provider").single {
            it.getAttributeNS(androidNs, "name") == "androidx.core.content.FileProvider"
        }
        assertEquals("${'$'}{applicationId}.fileprovider", updateProvider.getAttributeNS(androidNs, "authorities"))
        assertEquals("false", updateProvider.getAttributeNS(androidNs, "exported"))
        assertEquals("true", updateProvider.getAttributeNS(androidNs, "grantUriPermissions"))

        val startupProvider = elements(doc, "provider").single {
            it.getAttributeNS(androidNs, "name") == "androidx.startup.InitializationProvider"
        }
        assertEquals("${'$'}{applicationId}.androidx-startup", startupProvider.getAttributeNS(androidNs, "authorities"))
        assertEquals("false", startupProvider.getAttributeNS(androidNs, "exported"))
        assertEquals("merge", startupProvider.getAttributeNS(toolsNs, "node"))
        val removedEmoji = elements(doc, "meta-data").firstOrNull {
            it.getAttributeNS(androidNs, "name") == "androidx.emoji2.text.EmojiCompatInitializer"
        }
        assertNotNull(removedEmoji)
        assertEquals("remove", removedEmoji!!.getAttributeNS(toolsNs, "node"))

        val queryActions = elements(doc, "queries").flatMap { q ->
            val intents = q.getElementsByTagName("action")
            (0 until intents.length).map { (intents.item(it) as Element).getAttributeNS(androidNs, "name") }
        }
        assertTrue(queryActions.contains("android.intent.action.PROCESS_TEXT"))
        assertFalse(queryActions.contains("android.intent.action.VIEW"))
    }

    @Test
    fun dataExtractionRules_excludesCloudAndDeviceTransfer() {
        val doc = parseXml(File(appDir(), "src/main/res/xml/data_extraction_rules.xml"))
        val cloud = elements(doc, "cloud-backup").single()
        val d2d = elements(doc, "device-transfer").single()
        assertTrue(cloud.getElementsByTagName("exclude").length >= 4)
        assertTrue(d2d.getElementsByTagName("exclude").length >= 4)
    }

    @Test
    fun v28Styles_enableShortEdgesCutoutModeForLightAndNight() {
        for (rel in listOf("src/main/res/values-v28/styles.xml", "src/main/res/values-night-v28/styles.xml")) {
            val doc = parseXml(File(appDir(), rel))
            val styles = elements(doc, "style").associateBy { it.getAttribute("name") }
            for (name in listOf("LaunchTheme", "NormalTheme")) {
                val style = styles[name]
                assertNotNull("Missing style $name in $rel", style)
                val items = style!!.getElementsByTagName("item")
                val cutout = (0 until items.length)
                    .map { items.item(it) as Element }
                    .firstOrNull { it.getAttribute("name") == "android:windowLayoutInDisplayCutoutMode" }
                assertNotNull("Missing cutout mode in $rel/$name", cutout)
                assertEquals("shortEdges", cutout!!.textContent.trim())
            }
        }
    }
}
