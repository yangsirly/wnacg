package opensource.wnacg

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.lang.ref.WeakReference
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Android-side handler for MethodChannel `wnacg/saf_export`.
 *
 * Manages persisted Android Storage Access Framework (`ACTION_OPEN_DOCUMENT_TREE`)
 * folder grants and streams staged export archives/PDFs into the selected tree off
 * the main thread with cooperative cancellation and partial-document cleanup.
 */
internal class SafExportChannel(
    activity: Activity,
) : MethodChannel.MethodCallHandler {

    private class PendingPick(
        val result: MethodChannel.Result,
        val previousTreeUri: String?,
    )

    private val appContext: Context = activity.applicationContext
    private val activityRef = WeakReference(activity)
    private val uiHandler = Handler(Looper.getMainLooper())
    private val activeTransfers = ConcurrentHashMap<String, AtomicBoolean>()
    private val batchSessions = SafBatchSessionManager<Uri>()

    private var channel: MethodChannel? = null
    private var ioExecutor: ExecutorService? = null
    private var pendingPick: PendingPick? = null
    private var disposed = false

    fun attach(messenger: BinaryMessenger) {
        disposed = false
        channel?.setMethodCallHandler(null)
        channel = MethodChannel(messenger, CHANNEL_NAME).also { ch ->
            ch.setMethodCallHandler(this)
        }
    }

    fun detach() {
        dispose()
    }

    fun dispose() {
        disposed = true
        channel?.setMethodCallHandler(null)
        channel = null

        pendingPick = null
        activeTransfers.values.forEach { it.set(true) }
        activeTransfers.clear()
        batchSessions.clear()

        ioExecutor?.shutdownNow()
        ioExecutor = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            result.error("SAF_DISPOSED", "SAF export channel is disposed.", null)
            return
        }
        when (call.method) {
            METHOD_PICK_TREE -> handlePickTree(call, result)
            METHOD_CHECK_TREE_ACCESS -> handleCheckTreeAccess(call, result)
            METHOD_RELEASE_TREE -> handleReleaseTree(call, result)
            METHOD_BEGIN_BATCH_EXPORT -> handleBeginBatchExport(call, result)
            METHOD_END_BATCH_EXPORT -> handleEndBatchExport(call, result)
            METHOD_WRITE_FILE_TO_TREE -> handleWriteFileToTree(call, result)
            METHOD_CANCEL_TRANSFER -> handleCancelTransfer(call, result)
            else -> result.notImplemented()
        }
    }

    private fun handlePickTree(call: MethodCall, result: MethodChannel.Result) {
        val host = currentActivity()
        if (host == null) {
            result.success(null)
            return
        }
        if (pendingPick != null) {
            result.error("SAF_BUSY", "A folder picker is already open.", null)
            return
        }

        val previousTreeUri = call.argument<String>("previousTreeUri")
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                SafExportHelpers.isTreeUriString(previousTreeUri)
            ) {
                runCatching {
                    val prevUri = Uri.parse(previousTreeUri)
                    val prevDocId = DocumentsContract.getTreeDocumentId(prevUri)
                    val initialDocUri = DocumentsContract.buildDocumentUriUsingTree(prevUri, prevDocId)
                    putExtra(DocumentsContract.EXTRA_INITIAL_URI, initialDocUri)
                }
            }
        }

        val pick = PendingPick(result = result, previousTreeUri = previousTreeUri)
        pendingPick = pick
        try {
            @Suppress("DEPRECATION")
            host.startActivityForResult(intent, REQUEST_CODE_OPEN_EXPORT_TREE)
        } catch (_: ActivityNotFoundException) {
            pendingPick = null
            result.error("SAF_UNSUPPORTED", "System folder picker is not available.", null)
        } catch (e: RuntimeException) {
            pendingPick = null
            result.error("SAF_PICK_FAILED", e.message ?: "Failed to open folder picker.", null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE_OPEN_EXPORT_TREE) {
            return false
        }
        val pick = pendingPick ?: return true
        pendingPick = null

        if (resultCode != Activity.RESULT_OK) {
            postSuccess(pick.result, null)
            return true
        }
        val treeUri = data?.data
        if (treeUri == null || !SafExportHelpers.isTreeUriString(treeUri.toString())) {
            postError(
                pick.result,
                "SAF_INVALID_URI",
                "Selected folder did not return a valid SAF tree URI.",
            )
            return true
        }

        val grantedFlags = data.flags and (
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            )
        val persistFlags = if (grantedFlags != 0) {
            grantedFlags
        } else {
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        }

        runOnIo(pick.result) {
            val resolver = appContext.contentResolver
            try {
                resolver.takePersistableUriPermission(treeUri, persistFlags)
            } catch (e: SecurityException) {
                throw SafOperationException(
                    "SAF_PERMISSION_DENIED",
                    e.message ?: "Unable to persist folder access permission.",
                )
            }

            val newTreeUriStr = treeUri.toString()
            val prevUriStr = pick.previousTreeUri
            if (!prevUriStr.isNullOrBlank() && prevUriStr != newTreeUriStr) {
                batchSessions.invalidateTreeUri(prevUriStr)
                runCatching {
                    resolver.releasePersistableUriPermission(
                        Uri.parse(prevUriStr),
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                    )
                }
            }

            val access = inspectTreeAccess(appContext, treeUri)
            if (!access.accessible) {
                throw SafOperationException(
                    "SAF_NOT_WRITABLE",
                    "Selected folder is not writable.",
                )
            }

            mapOf(
                "treeUri" to newTreeUriStr,
                "displayLabel" to access.displayLabel,
            )
        }
        return true
    }

    private fun handleCheckTreeAccess(call: MethodCall, result: MethodChannel.Result) {
        val treeUriStr = call.argument<String>("treeUri")
        if (!SafExportHelpers.isTreeUriString(treeUriStr)) {
            result.success(
                mapOf(
                    "accessible" to false,
                    "displayLabel" to null,
                    "reason" to "invalid_uri",
                ),
            )
            return
        }

        runOnIo(result) {
            val treeUri = Uri.parse(treeUriStr)
            val access = inspectTreeAccess(appContext, treeUri)
            mapOf(
                "accessible" to access.accessible,
                "displayLabel" to access.displayLabel,
                "reason" to access.reason,
            )
        }
    }

    private fun handleReleaseTree(call: MethodCall, result: MethodChannel.Result) {
        val treeUriStr = call.argument<String>("treeUri")
        if (!SafExportHelpers.isTreeUriString(treeUriStr)) {
            result.success(false)
            return
        }
        batchSessions.invalidateTreeUri(treeUriStr)
        runOnIo(result) {
            runCatching {
                appContext.contentResolver.releasePersistableUriPermission(
                    Uri.parse(treeUriStr),
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                )
            }
            true
        }
    }

    private fun handleBeginBatchExport(call: MethodCall, result: MethodChannel.Result) {
        val treeUriStr = call.argument<String>("treeUri")
        if (!SafExportHelpers.isTreeUriString(treeUriStr)) {
            result.success(
                mapOf(
                    "sessionId" to null,
                    "accessible" to false,
                    "displayLabel" to null,
                    "reason" to "invalid_uri",
                ),
            )
            return
        }
        val validTreeUriStr = treeUriStr!!

        runOnIo(result) {
            val treeUri = Uri.parse(validTreeUriStr)
            val access = inspectTreeAccess(appContext, treeUri)
            if (!access.accessible) {
                return@runOnIo mapOf(
                    "sessionId" to null,
                    "accessible" to false,
                    "displayLabel" to access.displayLabel,
                    "reason" to access.reason,
                )
            }

            val treeDocId = DocumentsContract.getTreeDocumentId(treeUri)
            val parentDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, treeDocId)
            val existingNames = queryChildDisplayNames(appContext, treeUri, treeDocId)
            val session = batchSessions.createSession(
                treeUriStr = validTreeUriStr,
                treeDocId = treeDocId,
                parentDocRef = parentDocUri,
                existingNames = existingNames,
            )

            mapOf(
                "sessionId" to session.sessionId,
                "accessible" to true,
                "displayLabel" to access.displayLabel,
                "reason" to null,
            )
        }
    }

    private fun handleEndBatchExport(call: MethodCall, result: MethodChannel.Result) {
        val sessionId = call.argument<String>("sessionId")
        batchSessions.endSession(sessionId)
        result.success(null)
    }

    private fun handleWriteFileToTree(call: MethodCall, result: MethodChannel.Result) {
        val treeUriStr = call.argument<String>("treeUri")
        val sourcePath = call.argument<String>("sourcePath")
        val baseName = call.argument<String>("baseName")
        val extension = call.argument<String>("extension")
        val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
        val transferId = call.argument<String>("transferId") ?: ""
        val sessionId = call.argument<String>("sessionId")

        if (!SafExportHelpers.isTreeUriString(treeUriStr)) {
            result.error("SAF_INVALID_URI", "Invalid Android SAF tree URI.", null)
            return
        }
        if (sourcePath.isNullOrBlank() || baseName.isNullOrBlank() || extension.isNullOrBlank()) {
            result.error("SAF_INVALID_ARGS", "Missing required SAF export arguments.", null)
            return
        }

        val cancelFlag = AtomicBoolean(false)
        if (transferId.isNotEmpty()) {
            activeTransfers[transferId] = cancelFlag
        }

        runOnIo(result) {
            try {
                if (cancelFlag.get() || Thread.currentThread().isInterrupted) {
                    throw SafOperationException("SAF_CANCELLED", "Export cancelled.")
                }

                val sourceFile = File(sourcePath)
                if (!sourceFile.isFile || !sourceFile.canRead()) {
                    throw SafOperationException(
                        "SAF_SOURCE_MISSING",
                        "Staged export file is missing or unreadable.",
                    )
                }

                val validTreeUriStr = treeUriStr!!
                val resolver = appContext.contentResolver
                val batchSession = batchSessions.getSession(sessionId, validTreeUriStr)
                val parentDocUri: Uri
                val targetName: String
                if (batchSession != null) {
                    parentDocUri = batchSession.parentDocRef
                    targetName = batchSessions.resolveUniqueDisplayName(
                        session = batchSession,
                        baseName = baseName,
                        extension = extension,
                    )
                } else {
                    val treeUri = Uri.parse(validTreeUriStr)
                    val access = inspectTreeAccess(appContext, treeUri)
                    if (!access.accessible) {
                        val code = when (access.reason) {
                            "revoked" -> "SAF_PERMISSION_REVOKED"
                            "not_found" -> "SAF_TREE_NOT_FOUND"
                            else -> "SAF_NOT_WRITABLE"
                        }
                        throw SafOperationException(
                            code,
                            "Android SAF export folder is no longer accessible (${access.reason}).",
                        )
                    }

                    val treeDocId = DocumentsContract.getTreeDocumentId(treeUri)
                    parentDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, treeDocId)
                    val existingNames = queryChildDisplayNames(appContext, treeUri, treeDocId)
                    targetName = SafExportHelpers.resolveUniqueDisplayName(
                        baseName = baseName,
                        extension = extension,
                        existingNames = existingNames,
                    )
                }

                if (cancelFlag.get() || Thread.currentThread().isInterrupted) {
                    throw SafOperationException("SAF_CANCELLED", "Export cancelled.")
                }

                val createdUri = try {
                    DocumentsContract.createDocument(resolver, parentDocUri, mimeType, targetName)
                } catch (e: SecurityException) {
                    throw SafOperationException(
                        "SAF_PERMISSION_REVOKED",
                        e.message ?: "Android SAF folder permission was revoked.",
                    )
                } catch (e: Exception) {
                    throw SafOperationException(
                        "SAF_CREATE_FAILED",
                        e.message ?: "Unable to create file in Android SAF folder.",
                    )
                } ?: throw SafOperationException(
                    "SAF_CREATE_FAILED",
                    "Unable to create file in Android SAF folder.",
                )

                var committed = false
                try {
                    val outputStream = resolver.openOutputStream(createdUri, "w")
                        ?: throw SafOperationException(
                            "SAF_IO_ERROR",
                            "Unable to open output stream for Android SAF document.",
                        )
                    outputStream.use { out ->
                        FileInputStream(sourceFile).use { input ->
                            val buffer = ByteArray(STREAM_BUFFER_BYTES)
                            while (true) {
                                if (cancelFlag.get() || Thread.currentThread().isInterrupted) {
                                    throw SafOperationException("SAF_CANCELLED", "Export cancelled.")
                                }
                                val read = input.read(buffer)
                                if (read <= 0) break
                                out.write(buffer, 0, read)
                            }
                            out.flush()
                        }
                    }
                    if (cancelFlag.get() || Thread.currentThread().isInterrupted) {
                        throw SafOperationException("SAF_CANCELLED", "Export cancelled.")
                    }
                    committed = true
                    if (batchSession != null) {
                        batchSessions.recordCommittedName(batchSession, targetName)
                    }
                } catch (e: SafOperationException) {
                    throw e
                } catch (e: SecurityException) {
                    throw SafOperationException(
                        "SAF_PERMISSION_REVOKED",
                        e.message ?: "Android SAF folder permission was revoked.",
                    )
                } catch (e: IOException) {
                    throw SafOperationException(
                        "SAF_IO_ERROR",
                        e.message ?: "Failed while streaming export file to Android SAF folder.",
                    )
                } finally {
                    if (!committed) {
                        runCatching {
                            DocumentsContract.deleteDocument(resolver, createdUri)
                        }
                    }
                }

                mapOf(
                    "documentUri" to createdUri.toString(),
                    "fileName" to targetName,
                )
            } finally {
                if (transferId.isNotEmpty()) {
                    activeTransfers.remove(transferId)
                }
            }
        }
    }

    private fun handleCancelTransfer(call: MethodCall, result: MethodChannel.Result) {
        val transferId = call.argument<String>("transferId")
        if (!transferId.isNullOrEmpty()) {
            activeTransfers[transferId]?.set(true)
        }
        result.success(null)
    }

    private fun runOnIo(result: MethodChannel.Result, block: () -> Any?) {
        val executor = getIoExecutor()
        try {
            executor.execute {
                try {
                    val data = block()
                    postSuccess(result, data)
                } catch (e: SafOperationException) {
                    postError(result, e.code, e.message)
                } catch (e: Exception) {
                    postError(result, "SAF_IO_ERROR", e.message ?: "Android SAF operation failed.")
                }
            }
        } catch (_: RejectedExecutionException) {
            postError(result, "SAF_DISPOSED", "SAF export executor is shut down.")
        }
    }

    private fun postSuccess(result: MethodChannel.Result, data: Any?) {
        uiHandler.post {
            if (disposed) return@post
            result.success(data)
        }
    }

    private fun postError(result: MethodChannel.Result, code: String, message: String) {
        uiHandler.post {
            if (disposed) return@post
            result.error(code, message, null)
        }
    }

    private fun currentActivity(): Activity? {
        val host = activityRef.get() ?: return null
        if (host.isFinishing || host.isDestroyed) return null
        return host
    }

    private fun getIoExecutor(): ExecutorService {
        return ioExecutor ?: Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "wnacg-saf-export-io").apply {
                isDaemon = true
            }
        }.also { ioExecutor = it }
    }

    private class SafOperationException(
        val code: String,
        override val message: String,
    ) : RuntimeException(message)

    private data class TreeAccessSnapshot(
        val accessible: Boolean,
        val displayLabel: String,
        val reason: String?,
    )

    companion object {
        const val CHANNEL_NAME = "wnacg/saf_export"
        const val METHOD_PICK_TREE = "pickTree"
        const val METHOD_CHECK_TREE_ACCESS = "checkTreeAccess"
        const val METHOD_RELEASE_TREE = "releaseTree"
        const val METHOD_BEGIN_BATCH_EXPORT = "beginBatchExport"
        const val METHOD_END_BATCH_EXPORT = "endBatchExport"
        const val METHOD_WRITE_FILE_TO_TREE = "writeFileToTree"
        const val METHOD_CANCEL_TRANSFER = "cancelTransfer"
        private const val REQUEST_CODE_OPEN_EXPORT_TREE = 0x5341
        private const val STREAM_BUFFER_BYTES = 64 * 1024

        private fun inspectTreeAccess(
            context: Context,
            treeUri: Uri,
        ): TreeAccessSnapshot {
            val resolver = context.contentResolver
            val treeUriStr = treeUri.toString()
            val hasPersistedGrant = resolver.persistedUriPermissions.any { perm ->
                perm.uri == treeUri && perm.isReadPermission && perm.isWritePermission
            }
            if (!hasPersistedGrant) {
                return TreeAccessSnapshot(
                    accessible = false,
                    displayLabel = SafExportHelpers.buildReadableTreeLabel(treeUriStr),
                    reason = "revoked",
                )
            }

            val treeDocId = runCatching {
                DocumentsContract.getTreeDocumentId(treeUri)
            }.getOrNull() ?: return TreeAccessSnapshot(
                accessible = false,
                displayLabel = SafExportHelpers.buildReadableTreeLabel(treeUriStr),
                reason = "invalid_uri",
            )

            val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, treeDocId)
            val projection = arrayOf(
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_FLAGS,
            )

            return try {
                resolver.query(docUri, projection, null, null, null)?.use { cursor ->
                    if (!cursor.moveToFirst()) {
                        return@use TreeAccessSnapshot(
                            accessible = false,
                            displayLabel = SafExportHelpers.buildReadableTreeLabel(treeUriStr),
                            reason = "not_found",
                        )
                    }
                    val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                    val mimeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                    val flagsIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_FLAGS)

                    val displayName = if (nameIdx >= 0 && !cursor.isNull(nameIdx)) {
                        cursor.getString(nameIdx)
                    } else {
                        null
                    }
                    val mimeType = if (mimeIdx >= 0 && !cursor.isNull(mimeIdx)) {
                        cursor.getString(mimeIdx)
                    } else {
                        null
                    }
                    val flags = if (flagsIdx >= 0 && !cursor.isNull(flagsIdx)) {
                        cursor.getInt(flagsIdx)
                    } else {
                        0
                    }

                    val label = SafExportHelpers.buildReadableTreeLabel(treeUriStr, displayName)
                    val isDir = mimeType == DocumentsContract.Document.MIME_TYPE_DIR
                    val canCreate = (flags and DocumentsContract.Document.FLAG_DIR_SUPPORTS_CREATE) != 0
                    if (!isDir) {
                        return@use TreeAccessSnapshot(
                            accessible = false,
                            displayLabel = label,
                            reason = "not_found",
                        )
                    }
                    if (!canCreate) {
                        return@use TreeAccessSnapshot(
                            accessible = false,
                            displayLabel = label,
                            reason = "not_writable",
                        )
                    }
                    TreeAccessSnapshot(
                        accessible = true,
                        displayLabel = label,
                        reason = null,
                    )
                } ?: TreeAccessSnapshot(
                    accessible = false,
                    displayLabel = SafExportHelpers.buildReadableTreeLabel(treeUriStr),
                    reason = "not_found",
                )
            } catch (_: SecurityException) {
                TreeAccessSnapshot(
                    accessible = false,
                    displayLabel = SafExportHelpers.buildReadableTreeLabel(treeUriStr),
                    reason = "revoked",
                )
            } catch (_: Exception) {
                TreeAccessSnapshot(
                    accessible = false,
                    displayLabel = SafExportHelpers.buildReadableTreeLabel(treeUriStr),
                    reason = "not_found",
                )
            }
        }

        private fun queryChildDisplayNames(
            context: Context,
            treeUri: Uri,
            treeDocId: String,
        ): Set<String> {
            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, treeDocId)
            val names = HashSet<String>()
            runCatching {
                context.contentResolver.query(
                    childrenUri,
                    arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                    if (nameIdx >= 0) {
                        while (cursor.moveToNext()) {
                            if (!cursor.isNull(nameIdx)) {
                                val name = cursor.getString(nameIdx)
                                if (!name.isNullOrBlank()) {
                                    names.add(name)
                                }
                            }
                        }
                    }
                }
            }
            return names
        }
    }
}
