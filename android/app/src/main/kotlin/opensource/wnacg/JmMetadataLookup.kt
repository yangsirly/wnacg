package opensource.wnacg

import io.github.jukomu.jmcomic.api.enums.ClientType
import io.github.jukomu.jmcomic.api.exception.ResourceNotFoundException
import io.github.jukomu.jmcomic.api.exception.ResponseException
import io.github.jukomu.jmcomic.core.JmComic
import io.github.jukomu.jmcomic.core.config.JmConfiguration
import java.io.InterruptedIOException
import java.net.HttpRetryException
import java.net.SocketTimeoutException
import java.time.Duration
import java.util.Collections
import java.util.IdentityHashMap
import java.util.concurrent.CancellationException
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicLong

/** Deliberately excludes response text, URLs, IDs and SDK exception messages. */
internal enum class JmMetadataError {
    NOT_FOUND, RATE_LIMITED, BLOCKED, UNAVAILABLE, TIMEOUT, INVALID_ID
}

internal class JmMetadataException(val code: JmMetadataError) : Exception(code.name)

internal data class JmMetadata(val id: String, val title: String, val author: String? = null) {
    fun toMap(): Map<String, String> = buildMap {
        put("id", id)
        put("title", title)
        author?.let { put("author", it) }
    }
}

/** A fresh anonymous, request-scoped source; never shares application cookies. */
internal fun interface JmMetadataSource {
    fun fetch(id: String): JmMetadata?
}

/** No Android dependency: central QA can use this exact adapter on a JVM. */
internal class JmMetadataLookup(
    private val source: JmMetadataSource = JmSdkMetadataSource(),
) {
    fun lookup(id: Any?): JmMetadata {
        val normalized = validateId(id)
        try {
            val metadata = source.fetch(normalized)
                ?: throw JmMetadataException(JmMetadataError.NOT_FOUND)
            if (metadata.id != normalized || metadata.title.isBlank()) {
                throw JmMetadataException(JmMetadataError.UNAVAILABLE)
            }
            return metadata.copy(
                title = metadata.title.trim(),
                author = metadata.author?.trim()?.takeIf { it.isNotEmpty() },
            )
        } catch (error: Exception) {
            if (error is InterruptedException) Thread.currentThread().interrupt()
            throw JmMetadataException(classify(error))
        }
    }

    companion object {
        fun validateId(value: Any?): String {
            if (value !is String || !value.matches(Regex("[1-9][0-9]{0,17}"))) {
                throw JmMetadataException(JmMetadataError.INVALID_ID)
            }
            return value
        }

        fun classify(error: Throwable): JmMetadataError {
            val seen = Collections.newSetFromMap(IdentityHashMap<Throwable, Boolean>())
            var current: Throwable? = error
            while (current != null && seen.add(current)) {
                when (current) {
                    is JmMetadataException -> return current.code
                    is SocketTimeoutException, is TimeoutException,
                    is InterruptedException, is CancellationException,
                    is InterruptedIOException -> return JmMetadataError.TIMEOUT
                    is ResourceNotFoundException -> return JmMetadataError.NOT_FOUND
                    is ResponseException -> return when (current.errorCode) {
                        404, 410 -> JmMetadataError.NOT_FOUND
                        429 -> JmMetadataError.RATE_LIMITED
                        401, 403, 451 -> JmMetadataError.BLOCKED
                        else -> JmMetadataError.UNAVAILABLE
                    }
                    is HttpRetryException -> return when (current.responseCode()) {
                        404, 410 -> JmMetadataError.NOT_FOUND
                        429 -> JmMetadataError.RATE_LIMITED
                        401, 403, 451 -> JmMetadataError.BLOCKED
                        else -> JmMetadataError.UNAVAILABLE
                    }
                }
                current = current.cause
            }
            return JmMetadataError.UNAVAILABLE
        }
    }
}

internal class JmSdkMetadataSource : JmMetadataSource {
    companion object {
        // Across engine recreation, permit only one initialization. The 35s lease bounds
        // a stuck SDK future; late completion closes its client and cannot clear a newer lease.
        private val activeLease = AtomicLong(0)
        private val nextLease = AtomicLong(0)
        private val leaseTimer = Executors.newSingleThreadScheduledExecutor { runnable ->
            Thread(runnable, "wnacg-jm-lease").apply { isDaemon = true }
        }
    }

    override fun fetch(id: String): JmMetadata? {
        val token = nextLease.incrementAndGet().coerceAtLeast(1)
        if (!activeLease.compareAndSet(0, token)) {
            throw JmMetadataException(JmMetadataError.RATE_LIMITED)
        }
        val leaseExpiry = leaseTimer.schedule({ activeLease.compareAndSet(token, 0) }, 35, TimeUnit.SECONDS)
        val abandoned = java.util.concurrent.atomic.AtomicBoolean(false)
        val cleaned = java.util.concurrent.atomic.AtomicBoolean(false)
        fun cleanup(client: AutoCloseable?) {
            if (cleaned.compareAndSet(false, true)) {
                try {
                    closeQuietly(client)
                } finally {
                    activeLease.compareAndSet(token, 0)
                    leaseExpiry.cancel(false)
                }
            }
        }
        try {
            val config = JmConfiguration.Builder()
                .clientType(ClientType.API)
                .timeout(Duration.ofSeconds(8))
                .retryTimes(0)
                .downloadThreadPoolSize(1)
                .domainProbeIntervalMs(600_000)
                .domainProbeTimeoutMs(2_000)
                .closeTimeoutMs(1_000)
                .build()
            // No explicit proxy; default Android transport follows the OS ProxySelector.
            val pending = JmComic.newApiClientAsync(config)
            pending.whenComplete { client, _ ->
                if (abandoned.get()) cleanup(client)
            }
            val client = try {
                pending.get(20, TimeUnit.SECONDS)
            } catch (error: Exception) {
                abandoned.set(true)
                if (pending.isDone) {
                    cleanup(if (pending.isCompletedExceptionally || pending.isCancelled) null
                        else pending.getNow(null))
                }
                throw error
            }
            try {
                val album = client.getAlbum(id) ?: return null
                return JmMetadata(
                    album.id(),
                    album.title().orEmpty(),
                    album.authors()?.mapNotNull { it?.trim()?.takeIf(String::isNotEmpty) }
                        ?.joinToString(", ")?.takeIf(String::isNotEmpty),
                )
            } finally {
                cleanup(client)
            }
        } catch (error: Exception) {
            // A timed-out pending future holds the lease only until late completion or 35s.
            if (!abandoned.get()) cleanup(null)
            throw error
        }
    }

    private fun closeQuietly(client: AutoCloseable?) {
        try {
            client?.close()
        } catch (_: Exception) {
            // Never emit raw SDK errors or metadata to logs.
        }
    }
}
