package opensource.wnacg

import android.app.Activity
import android.app.AlertDialog
import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.Context
import android.content.DialogInterface
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.TextWatcher
import android.text.method.PasswordTransformationMethod
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.lang.ref.WeakReference
import java.nio.CharBuffer
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.RejectedExecutionException

/**
 * Android-side handler for MethodChannel `wnacg/jm_preferences`.
 *
 * Flow:
 * 1. Opens read-only, local-only SAF picker (`ACTION_OPEN_DOCUMENT`) without
 *    broad storage permissions or persistable URI grants.
 * 2. Off UI thread: reads the selected document with a strict in-memory byte
 *    cap and validates the v6 outer envelope before prompting for a password.
 * 3. Shows a native masked password dialog (`FLAG_SECURE`, no autofill, no
 *    saved state, no keyboard learning, single attempt, never sent to Dart),
 *    switching in-place to a lightweight busy indicator while decrypting.
 * 4. Off UI thread: derives key, authenticates/decrypts in memory, allowlists
 *    only `orderedTags` and `excludedTags`, wipes all sensitive buffers, and
 *    returns only `Map<String, List<String>>` (or `null` on cancellation).
 */
internal class JmPreferencesChannel(
    activity: Activity,
) : MethodChannel.MethodCallHandler {

    private enum class SessionState {
        AWAITING_DOCUMENT,
        READING_ENVELOPE,
        AWAITING_PASSWORD,
        DECRYPTING,
        COMPLETED,
    }

    private class ImportSession(
        val id: Long,
        val result: MethodChannel.Result,
        var state: SessionState,
        var envelope: ValidatedV6Envelope? = null,
    )

    private val appContext: Context = activity.applicationContext
    private val activityRef = WeakReference(activity)
    private val uiHandler = Handler(Looper.getMainLooper())

    private var channel: MethodChannel? = null
    private var workerExecutor: ExecutorService? = null
    private var activeSession: ImportSession? = null
    private var activeFuture: Future<*>? = null
    private var activeDialog: AlertDialog? = null
    private var activePasswordInput: EditText? = null
    private var nextSessionId = 1L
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

        activeSession?.let { session ->
            session.state = SessionState.COMPLETED
            session.envelope?.wipe()
            session.envelope = null
        }
        activeSession = null

        activeFuture?.cancel(true)
        activeFuture = null

        dismissActiveDialog()

        workerExecutor?.shutdownNow()
        workerExecutor = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != METHOD_PICK_PREFERENCES) {
            result.notImplemented()
            return
        }
        if (call.arguments != null) {
            result.error(
                JmImportErrorCode.INVALID.wireCode,
                JmImportErrorCode.INVALID.publicMessage,
                null,
            )
            return
        }
        val host = currentActivity()
        if (disposed || host == null) {
            result.success(null)
            return
        }
        if (activeSession != null) {
            result.error(
                JmImportErrorCode.BUSY.wireCode,
                JmImportErrorCode.BUSY.publicMessage,
                null,
            )
            return
        }

        val session = ImportSession(
            id = nextSessionId++,
            result = result,
            state = SessionState.AWAITING_DOCUMENT,
        )
        activeSession = session

        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, false)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }

        try {
            @Suppress("DEPRECATION")
            host.startActivityForResult(intent, REQUEST_CODE_PICK_JM_PREFERENCES)
        } catch (_: ActivityNotFoundException) {
            finishError(session, JmImportErrorCode.UNSUPPORTED)
        } catch (_: SecurityException) {
            finishError(session, JmImportErrorCode.IO)
        } catch (_: RuntimeException) {
            finishError(session, JmImportErrorCode.IO)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE_PICK_JM_PREFERENCES) {
            return false
        }
        val session = activeSession ?: return true
        if (session.state != SessionState.AWAITING_DOCUMENT) {
            return true
        }
        if (resultCode != Activity.RESULT_OK) {
            finishCancelled(session)
            return true
        }
        val uri = data?.data
        if (uri == null) {
            finishCancelled(session)
            return true
        }
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) {
            finishError(session, JmImportErrorCode.IO)
            return true
        }

        session.state = SessionState.READING_ENVELOPE
        startEnvelopeRead(session, uri)
        return true
    }

    private fun startEnvelopeRead(session: ImportSession, uri: Uri) {
        val executor = getWorkerExecutor()
        val sessionId = session.id
        val channelRef = WeakReference(this)
        try {
            activeFuture = executor.submit(
                createEnvelopeReadTask(
                    appContext = appContext,
                    uri = uri,
                    uiHandler = uiHandler,
                    channelRef = channelRef,
                    sessionId = sessionId,
                ),
            )
        } catch (_: RejectedExecutionException) {
            finishCancelled(session)
        }
    }

    private fun onEnvelopeReadFinished(
        sessionId: Long,
        envelopeResult: ValidatedV6Envelope?,
        failure: JmImportErrorCode?,
    ) {
        val session = activeSession
        if (disposed || session == null || session.id != sessionId ||
            session.state != SessionState.READING_ENVELOPE
        ) {
            envelopeResult?.wipe()
            return
        }
        activeFuture = null
        if (failure != null || envelopeResult == null) {
            envelopeResult?.wipe()
            finishError(session, failure ?: JmImportErrorCode.INVALID)
        } else {
            session.envelope = envelopeResult
            session.state = SessionState.AWAITING_PASSWORD
            showPasswordDialog(session)
        }
    }

    private fun showPasswordDialog(session: ImportSession) {
        val host = currentActivity()
        if (disposed || host == null) {
            finishCancelled(session)
            return
        }

        val isNight = (host.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
        val themeRes = if (isNight) {
            android.R.style.Theme_DeviceDefault_Dialog_Alert
        } else {
            android.R.style.Theme_DeviceDefault_Light_Dialog_Alert
        }
        val builder = AlertDialog.Builder(host, themeRes)
        val dialogContext = builder.context

        val input = EditText(dialogContext).apply {
            inputType = InputType.TYPE_CLASS_TEXT or
                InputType.TYPE_TEXT_VARIATION_PASSWORD or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            maxLines = 1
            setHorizontallyScrolling(true)
            isSaveEnabled = false
            hint = "备份密码（至少 12 位）"
            // +2 ensures even a trailing high-surrogate trim inside Android's LengthFilter
            // still leaves > MAX_PASSWORD_CHARS so decryptAndExtract fast-fails with too_large
            // instead of silently truncating oversized pastes.
            filters = arrayOf(
                InputFilter.LengthFilter(JmV6PreferenceImporter.MAX_PASSWORD_CHARS + 2),
            )
            imeOptions = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                EditorInfo.IME_ACTION_DONE or
                    EditorInfo.IME_FLAG_NO_EXTRACT_UI or
                    EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            } else {
                EditorInfo.IME_ACTION_DONE or EditorInfo.IME_FLAG_NO_EXTRACT_UI
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
            }
            // Explicitly apply PasswordTransformationMethod LAST after all EditText config
            // (never call isSingleLine = true, which resets transformationMethod to plaintext).
            transformationMethod = PasswordTransformationMethod.getInstance()
        }

        val busyRow = LinearLayout(dialogContext).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            visibility = View.GONE
            val verticalPaddingPx = dpToPx(dialogContext, 8)
            setPadding(0, verticalPaddingPx, 0, verticalPaddingPx)
            val progressBar = ProgressBar(
                dialogContext,
                null,
                android.R.attr.progressBarStyleSmall,
            ).apply {
                isIndeterminate = true
            }
            val busyLabel = TextView(dialogContext).apply {
                text = "正在本地解密，请稍候…"
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            }
            addView(
                progressBar,
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ),
            )
            addView(
                busyLabel,
                LinearLayout.LayoutParams(
                    0,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    1f,
                ).apply {
                    marginStart = dpToPx(dialogContext, 12)
                },
            )
        }

        val horizontalPaddingPx = dpToPx(dialogContext, 24)
        val topPaddingPx = dpToPx(dialogContext, 8)
        val container = FrameLayout(dialogContext).apply {
            setPadding(horizontalPaddingPx, topPaddingPx, horizontalPaddingPx, 0)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
            }
            addView(
                input,
                FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    FrameLayout.LayoutParams.WRAP_CONTENT,
                ),
            )
            addView(
                busyRow,
                FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT,
                    FrameLayout.LayoutParams.WRAP_CONTENT,
                ),
            )
        }

        val dialog = builder
            .setTitle("输入备份密码")
            .setMessage("仅在本地内存中一次性解密所选 v6 备份，只提取标签偏好，不保存密码或其余内容。")
            .setView(container)
            .setCancelable(true)
            .setPositiveButton("解密导入", null)
            .setNegativeButton("取消", null)
            .create()

        fun submitOnce() {
            if (disposed || activeSession !== session ||
                session.state != SessionState.AWAITING_PASSWORD
            ) {
                return
            }
            if (input.text.isNullOrEmpty()) return
            val passwordChars = extractAndWipeEditText(input)
            if (activePasswordInput === input) {
                activePasswordInput = null
            }
            hideSoftKeyboard(appContext, input)
            input.isEnabled = false
            input.visibility = View.GONE
            busyRow.visibility = View.VISIBLE
            dialog.getButton(DialogInterface.BUTTON_POSITIVE)?.isEnabled = false
            startDecrypt(session, passwordChars)
        }

        fun cancelOnce() {
            if (session.state == SessionState.COMPLETED) return
            wipeEditText(input)
            if (session.state == SessionState.DECRYPTING) {
                activeFuture?.cancel(true)
                activeFuture = null
            }
            finishCancelled(session)
        }

        dialog.setCanceledOnTouchOutside(false)
        dialog.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)

        dialog.setOnCancelListener { cancelOnce() }
        dialog.setOnDismissListener {
            wipeEditText(input)
            if (activeDialog === dialog) {
                activeDialog = null
                activePasswordInput = null
            }
            if (session.state == SessionState.AWAITING_PASSWORD ||
                session.state == SessionState.DECRYPTING
            ) {
                cancelOnce()
            }
        }

        dialog.setOnShowListener {
            if (disposed || activeSession !== session ||
                session.state != SessionState.AWAITING_PASSWORD
            ) {
                return@setOnShowListener
            }
            val positiveButton = dialog.getButton(DialogInterface.BUTTON_POSITIVE)
            val negativeButton = dialog.getButton(DialogInterface.BUTTON_NEGATIVE)
            positiveButton?.isEnabled = !input.text.isNullOrEmpty()
            positiveButton?.setOnClickListener { submitOnce() }
            negativeButton?.setOnClickListener { cancelOnce() }
            input.addTextChangedListener(
                object : TextWatcher {
                    override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                    override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) = Unit
                    override fun afterTextChanged(s: Editable?) {
                        positiveButton?.isEnabled =
                            session.state == SessionState.AWAITING_PASSWORD && !s.isNullOrEmpty()
                    }
                },
            )
            input.setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_DONE) {
                    if (session.state == SessionState.AWAITING_PASSWORD && !input.text.isNullOrEmpty()) {
                        submitOnce()
                    }
                    true
                } else {
                    false
                }
            }
        }

        activeDialog = dialog
        activePasswordInput = input
        try {
            dialog.show()
        } catch (_: RuntimeException) {
            wipeEditText(input)
            activeDialog = null
            activePasswordInput = null
            finishCancelled(session)
        }
    }

    private fun startDecrypt(session: ImportSession, passwordChars: CharArray) {
        if (disposed || activeSession !== session ||
            session.state != SessionState.AWAITING_PASSWORD
        ) {
            passwordChars.fill('\u0000')
            return
        }
        val envelope = session.envelope
        session.envelope = null
        if (envelope == null) {
            passwordChars.fill('\u0000')
            finishError(session, JmImportErrorCode.INVALID)
            return
        }

        session.state = SessionState.DECRYPTING
        val executor = getWorkerExecutor()
        val sessionId = session.id
        val channelRef = WeakReference(this)
        try {
            activeFuture = executor.submit(
                createDecryptTask(
                    envelope = envelope,
                    passwordChars = passwordChars,
                    uiHandler = uiHandler,
                    channelRef = channelRef,
                    sessionId = sessionId,
                ),
            )
        } catch (_: RejectedExecutionException) {
            passwordChars.fill('\u0000')
            envelope.wipe()
            finishCancelled(session)
        }
    }

    private fun onDecryptFinished(
        sessionId: Long,
        tags: JmPreferenceTags?,
        failure: JmImportErrorCode?,
    ) {
        val session = activeSession
        if (disposed || session == null || session.id != sessionId ||
            session.state != SessionState.DECRYPTING
        ) {
            return
        }
        activeFuture = null
        if (failure != null || tags == null) {
            finishError(session, failure ?: JmImportErrorCode.INVALID)
        } else {
            finishSuccess(session, tags)
        }
    }

    private fun finishSuccess(session: ImportSession, tags: JmPreferenceTags) {
        if (!completeSession(session)) return
        session.result.success(tags.toChannelMap())
    }

    private fun finishCancelled(session: ImportSession) {
        if (!completeSession(session)) return
        session.result.success(null)
    }

    private fun finishError(session: ImportSession, code: JmImportErrorCode) {
        if (!completeSession(session)) return
        session.result.error(code.wireCode, code.publicMessage, null)
    }

    private fun completeSession(session: ImportSession): Boolean {
        if (session.state == SessionState.COMPLETED) {
            return false
        }
        session.state = SessionState.COMPLETED
        session.envelope?.wipe()
        session.envelope = null
        if (activeSession === session) {
            activeSession = null
            activeFuture = null
            dismissActiveDialog()
        }
        return !disposed
    }

    private fun dismissActiveDialog() {
        activePasswordInput?.let(::wipeEditText)
        activePasswordInput = null
        val dialog = activeDialog
        activeDialog = null
        if (dialog != null) {
            runCatching { dialog.dismiss() }
        }
    }

    private fun currentActivity(): Activity? {
        val host = activityRef.get() ?: return null
        if (host.isFinishing || host.isDestroyed) return null
        return host
    }

    private fun getWorkerExecutor(): ExecutorService {
        return workerExecutor ?: Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "wnacg-jm-pref-import").apply {
                isDaemon = true
                priority = Thread.NORM_PRIORITY - 1
            }
        }.also { workerExecutor = it }
    }

    private fun extractAndWipeEditText(input: EditText): CharArray {
        val editable = input.text ?: return CharArray(0)
        val chars = CharArray(editable.length)
        if (chars.isNotEmpty()) {
            editable.getChars(0, chars.size, chars, 0)
        }
        wipeEditText(input)
        return chars
    }

    private fun wipeEditText(input: EditText) {
        val editable = input.text ?: return
        val len = editable.length
        if (len > 0) {
            val zeros = CharArray(len)
            runCatching {
                editable.replace(0, len, CharBuffer.wrap(zeros))
            }
            editable.clear()
        }
        input.setText("")
    }

    companion object {
        const val CHANNEL_NAME = "wnacg/jm_preferences"
        const val METHOD_PICK_PREFERENCES = "pickPreferences"
        private const val REQUEST_CODE_PICK_JM_PREFERENCES = 0x4A4D

        private fun createEnvelopeReadTask(
            appContext: Context,
            uri: Uri,
            uiHandler: Handler,
            channelRef: WeakReference<JmPreferencesChannel>,
            sessionId: Long,
        ): Runnable = Runnable {
            var parsedEnvelope: ValidatedV6Envelope? = null
            var errorCode: JmImportErrorCode? = null
            try {
                checkReportedSizeOrThrow(appContext, uri)
                val rawBytes = readUriCapped(appContext, uri)
                try {
                    parsedEnvelope = JmV6PreferenceImporter.parseOuterEnvelope(rawBytes)
                } finally {
                    rawBytes.fill(0)
                }
            } catch (e: JmImportException) {
                errorCode = e.code
            } catch (_: SecurityException) {
                errorCode = JmImportErrorCode.IO
            } catch (_: IOException) {
                errorCode = JmImportErrorCode.IO
            } catch (_: OutOfMemoryError) {
                errorCode = JmImportErrorCode.TOO_LARGE
            } catch (_: Throwable) {
                errorCode = JmImportErrorCode.INVALID
            }

            val envelopeResult = parsedEnvelope
            val failure = errorCode
            val posted = uiHandler.post {
                val target = channelRef.get()
                if (target == null) {
                    envelopeResult?.wipe()
                    return@post
                }
                target.onEnvelopeReadFinished(sessionId, envelopeResult, failure)
            }
            if (!posted) {
                envelopeResult?.wipe()
            }
        }

        private fun createDecryptTask(
            envelope: ValidatedV6Envelope,
            passwordChars: CharArray,
            uiHandler: Handler,
            channelRef: WeakReference<JmPreferencesChannel>,
            sessionId: Long,
        ): Runnable = Runnable {
            var resultTags: JmPreferenceTags? = null
            var errorCode: JmImportErrorCode? = null
            try {
                resultTags = JmV6PreferenceImporter.decryptAndExtract(envelope, passwordChars)
            } catch (e: JmImportException) {
                errorCode = e.code
            } catch (_: OutOfMemoryError) {
                errorCode = JmImportErrorCode.TOO_LARGE
            } catch (_: Throwable) {
                errorCode = JmImportErrorCode.INVALID
            } finally {
                passwordChars.fill('\u0000')
                envelope.wipe()
            }

            val tags = resultTags
            val failure = errorCode
            uiHandler.post {
                channelRef.get()?.onDecryptFinished(sessionId, tags, failure)
            }
        }

        private fun checkReportedSizeOrThrow(appContext: Context, uri: Uri) {
            val reportedSize = runCatching {
                appContext.contentResolver.query(
                    uri,
                    arrayOf(OpenableColumns.SIZE),
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    if (!cursor.moveToFirst()) return@use null
                    val colIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (colIndex < 0 || cursor.isNull(colIndex)) return@use null
                    cursor.getLong(colIndex)
                }
            }.getOrNull()

            if (reportedSize != null && reportedSize > JmV6PreferenceImporter.MAX_ENVELOPE_BYTES.toLong()) {
                throw JmImportException(JmImportErrorCode.TOO_LARGE)
            }
        }

        private fun readUriCapped(appContext: Context, uri: Uri): ByteArray {
            val stream = try {
                appContext.contentResolver.openInputStream(uri)
            } catch (_: SecurityException) {
                throw JmImportException(JmImportErrorCode.IO)
            } catch (_: IOException) {
                throw JmImportException(JmImportErrorCode.IO)
            } catch (_: RuntimeException) {
                throw JmImportException(JmImportErrorCode.IO)
            } ?: throw JmImportException(JmImportErrorCode.IO)

            return stream.use { input ->
                JmV6PreferenceImporter.readCapped(
                    input = input,
                    maxBytes = JmV6PreferenceImporter.MAX_ENVELOPE_BYTES,
                )
            }
        }

        private fun hideSoftKeyboard(appContext: Context, view: View) {
            runCatching {
                val imm = appContext.getSystemService(InputMethodManager::class.java)
                imm?.hideSoftInputFromWindow(view.windowToken, 0)
            }
        }

        private fun dpToPx(context: Context, dp: Int): Int = TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            dp.toFloat(),
            context.resources.displayMetrics,
        ).toInt()
    }
}
