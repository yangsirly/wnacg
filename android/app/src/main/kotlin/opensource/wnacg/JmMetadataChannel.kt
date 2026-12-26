package opensource.wnacg

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.FutureTask
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/** One in-flight request, zero queued requests. All Flutter replies are on the main thread. */
internal class JmMetadataChannel {
    private val main = Handler(Looper.getMainLooper())
    private val worker = ThreadPoolExecutor(
        0, 1, 15, TimeUnit.SECONDS, SynchronousQueue(),
        { runnable -> Thread(runnable, "wnacg-jm-metadata").apply { isDaemon = true } },
        ThreadPoolExecutor.AbortPolicy(),
    )
    private val lookupDelegate = lazy { JmMetadataLookup() }
    private val lookup by lookupDelegate
    private var channel: MethodChannel? = null
    private var active: Request? = null
    private var closed = false

    private class Request(val result: MethodChannel.Result) {
        var replied = false
        var task: FutureTask<Unit>? = null
        var deadline: Runnable? = null
    }

    fun attach(messenger: BinaryMessenger) {
        check(channel == null && !closed)
        channel = MethodChannel(messenger, "opensource.wnacg/jm_metadata").also {
            it.setMethodCallHandler { call, result ->
                if (call.method != "lookup") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val id = try {
                    JmMetadataLookup.validateId((call.arguments as? Map<*, *>)?.get("id"))
                } catch (_: JmMetadataException) {
                    fail(result, JmMetadataError.INVALID_ID)
                    return@setMethodCallHandler
                }
                if (closed) {
                    fail(result, JmMetadataError.UNAVAILABLE)
                } else if (active != null) {
                    fail(result, JmMetadataError.RATE_LIMITED)
                } else {
                    start(id, result)
                }
            }
        }
    }

    private fun start(id: String, result: MethodChannel.Result) {
        val request = Request(result)
        active = request
        val deadline = Runnable {
            reply(request, null, JmMetadataError.TIMEOUT)
            request.task?.cancel(true)
            // Retain the busy slot until the worker actually exits, even if IO ignores interrupt.
        }
        request.deadline = deadline
        val task = FutureTask<Unit> {
            var metadata: JmMetadata? = null
            var error: JmMetadataError? = null
            try {
                metadata = lookup.lookup(id)
            } catch (failure: Exception) {
                error = JmMetadataLookup.classify(failure)
            } finally {
                val value = metadata
                val code = error ?: if (value == null) JmMetadataError.UNAVAILABLE else null
                main.post {
                    main.removeCallbacks(deadline)
                    if (active === request) active = null
                    if (!closed) reply(request, value, code)
                }
            }
        }
        request.task = task
        try {
            worker.execute(task)
            main.postDelayed(deadline, 30_000)
        } catch (_: RejectedExecutionException) {
            active = null
            reply(request, null, JmMetadataError.UNAVAILABLE)
        }
    }

    private fun reply(request: Request, metadata: JmMetadata?, code: JmMetadataError?) {
        if (request.replied) return
        request.replied = true
        if (code != null) fail(request.result, code)
        else request.result.success(metadata!!.toMap())
    }

    private fun fail(result: MethodChannel.Result, code: JmMetadataError) {
        result.error(code.name, code.name, null)
    }

    fun dispose() {
        if (closed) return
        closed = true
        channel?.setMethodCallHandler(null)
        channel = null
        active?.let { request ->
            request.deadline?.let(main::removeCallbacks)
            reply(request, null, JmMetadataError.UNAVAILABLE)
            request.task?.cancel(true)
        }
        active = null
        worker.shutdownNow()
        if (lookupDelegate.isInitialized()) {
            // Detaches any cached SDK client and closes it on a daemon thread, never blocking main.
            lookupDelegate.value.close()
        }
    }
}
