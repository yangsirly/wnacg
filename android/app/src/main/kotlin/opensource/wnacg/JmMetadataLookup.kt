package opensource.wnacg

import io.github.jukomu.jmcomic.api.enums.ClientType
import io.github.jukomu.jmcomic.api.exception.ResourceNotFoundException
import io.github.jukomu.jmcomic.api.exception.ResponseException
import io.github.jukomu.jmcomic.core.JmComic
import io.github.jukomu.jmcomic.core.client.impl.JmApiClient
import io.github.jukomu.jmcomic.core.config.JmConfiguration
import java.io.IOException
import java.io.InterruptedIOException
import java.net.HttpRetryException
import java.net.SocketTimeoutException
import java.time.Duration
import java.util.Collections
import java.util.IdentityHashMap
import java.util.concurrent.CancellationException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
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

/** Anonymous metadata source; never shares application cookies. */
internal fun interface JmMetadataSource : AutoCloseable {
    fun fetch(id: String): JmMetadata?
    override fun close() {}
}

/** Minimal client contract so JmSdkMetadataSource can be tested on the JVM without live IO. */
internal interface JmSdkClient : AutoCloseable {
    fun getAlbum(id: String): JmMetadata?
}

/** No Android dependency: central QA can use this exact adapter on a JVM. */
internal class JmMetadataLookup(
    private val source: JmMetadataSource = JmSdkMetadataSource(),
) : AutoCloseable {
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

    override fun close() {
        source.close()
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

internal class JmSdkMetadataSource(
    private val keyProvider: () -> ClientCacheKey = ClientCacheKey::currentDefault,
    private val clientFactory: (ClientCacheKey) -> CompletableFuture<out JmSdkClient> = ::createDefaultClientAsync,
    private val closeDispatcher: (Runnable) -> Unit = ::dispatchClose,
    private val initTimeoutMs: Long = DEFAULT_INIT_TIMEOUT_MS,
) : JmMetadataSource {
    internal data class ProxySnapshot(
        val httpHost: String? = null,
        val httpPort: String? = null,
        val httpsHost: String? = null,
        val httpsPort: String? = null,
        val nonProxyHosts: String? = null,
        val socksHost: String? = null,
        val socksPort: String? = null,
        val useSystemProxies: String? = null,
    ) {
        companion object {
            fun current(): ProxySnapshot = ProxySnapshot(
                httpHost = readProperty("http.proxyHost"),
                httpPort = readProperty("http.proxyPort"),
                httpsHost = readProperty("https.proxyHost"),
                httpsPort = readProperty("https.proxyPort"),
                nonProxyHosts = readProperty("http.nonProxyHosts"),
                socksHost = readProperty("socksProxyHost"),
                socksPort = readProperty("socksProxyPort"),
                useSystemProxies = readProperty("java.net.useSystemProxies"),
            )

            private fun readProperty(name: String): String? =
                runCatching { System.getProperty(name) }
                    .getOrNull()
                    ?.trim()
                    ?.takeIf(String::isNotEmpty)
        }
    }

    internal data class ClientCacheKey(
        val timeoutSeconds: Long = 8L,
        val retryTimes: Int = 0,
        val downloadThreadPoolSize: Int = 1,
        val domainProbeIntervalMs: Long = 600_000L,
        val domainProbeTimeoutMs: Long = 2_000L,
        val closeTimeoutMs: Long = 1_000L,
        val proxy: ProxySnapshot = ProxySnapshot.current(),
    ) {
        fun toJmConfiguration(): JmConfiguration = JmConfiguration.Builder()
            .clientType(ClientType.API)
            .timeout(Duration.ofSeconds(timeoutSeconds))
            .retryTimes(retryTimes)
            .downloadThreadPoolSize(downloadThreadPoolSize)
            .domainProbeIntervalMs(domainProbeIntervalMs)
            .domainProbeTimeoutMs(domainProbeTimeoutMs)
            .closeTimeoutMs(closeTimeoutMs)
            .build()

        companion object {
            fun currentDefault(): ClientCacheKey = ClientCacheKey(proxy = ProxySnapshot.current())
        }
    }

    private class CachedClient(
        val key: ClientCacheKey,
        val client: JmSdkClient,
    )

    private class RealJmSdkClient(
        private val delegate: JmApiClient,
    ) : JmSdkClient {
        override fun getAlbum(id: String): JmMetadata? {
            val album = delegate.getAlbum(id) ?: return null
            return JmMetadata(
                album.id(),
                album.title().orEmpty(),
                album.authors()?.mapNotNull { it?.trim()?.takeIf(String::isNotEmpty) }
                    ?.joinToString(", ")?.takeIf(String::isNotEmpty),
            )
        }

        override fun close() {
            delegate.close()
        }
    }

    private val cacheLock = Any()
    private var cachedEntry: CachedClient? = null
    private var closed = false

    companion object {
        private const val DEFAULT_INIT_TIMEOUT_MS = 20_000L

        // Across engine recreation, permit only one cold initialization at a time. The 35s lease
        // bounds a stuck SDK future; late completion closes its client and cannot clear a newer lease.
        private val activeLease = AtomicLong(0)
        private val nextLease = AtomicLong(0)
        private val leaseTimer = Executors.newSingleThreadScheduledExecutor { runnable ->
            Thread(runnable, "wnacg-jm-lease").apply { isDaemon = true }
        }
        private val closeExecutor = ThreadPoolExecutor(
            1,
            1,
            15,
            TimeUnit.SECONDS,
            LinkedBlockingQueue(),
        ) { runnable ->
            Thread(runnable, "wnacg-jm-close").apply { isDaemon = true }
        }.apply {
            allowCoreThreadTimeOut(true)
        }

        private fun createDefaultClientAsync(key: ClientCacheKey): CompletableFuture<JmSdkClient> {
            // No explicit proxy; default Android transport follows the OS ProxySelector.
            return JmComic.newApiClientAsync(key.toJmConfiguration())
                .thenApply { apiClient -> RealJmSdkClient(apiClient) }
        }

        private fun dispatchClose(task: Runnable) {
            closeExecutor.execute(task)
        }

        internal fun shouldEvictClient(error: Throwable): Boolean {
            val seen = Collections.newSetFromMap(IdentityHashMap<Throwable, Boolean>())
            var current: Throwable? = error
            while (current != null && seen.add(current)) {
                when (current) {
                    is ResourceNotFoundException,
                    is ResponseException,
                    is HttpRetryException -> return false
                    is SocketTimeoutException,
                    is TimeoutException,
                    is InterruptedException,
                    is CancellationException,
                    is InterruptedIOException,
                    is IOException -> return true
                }
                current = current.cause
            }
            return false
        }
    }

    override fun fetch(id: String): JmMetadata? {
        val key = keyProvider()
        val entry = getOrCreateClient(key)
        return try {
            entry.client.getAlbum(id)
        } catch (error: Exception) {
            if (shouldEvictClient(error)) {
                evictIfSame(entry)
            }
            throw error
        }
    }

    override fun close() {
        val detached = synchronized(cacheLock) {
            closed = true
            cachedEntry.also { cachedEntry = null }
        }
        if (detached != null) {
            closeAsync(detached.client)
        }
    }

    private fun getOrCreateClient(key: ClientCacheKey): CachedClient {
        var stale: CachedClient? = null
        val hit = synchronized(cacheLock) {
            if (closed) {
                throw JmMetadataException(JmMetadataError.UNAVAILABLE)
            }
            val current = cachedEntry
            if (current != null && current.key == key) {
                current
            } else {
                stale = current
                cachedEntry = null
                null
            }
        }
        if (stale != null) {
            closeAsync(stale!!.client)
        }
        if (hit != null) {
            return hit
        }

        val client = createClientWithLease(key)
        var replaced: CachedClient? = null
        val newEntry = synchronized(cacheLock) {
            if (closed) {
                null
            } else {
                replaced = cachedEntry
                CachedClient(key, client).also { cachedEntry = it }
            }
        }
        if (newEntry == null) {
            closeAsync(client)
            throw JmMetadataException(JmMetadataError.UNAVAILABLE)
        }
        if (replaced != null && replaced!!.client !== client) {
            closeAsync(replaced!!.client)
        }
        return newEntry
    }

    private fun createClientWithLease(key: ClientCacheKey): JmSdkClient {
        val token = nextLease.incrementAndGet().coerceAtLeast(1)
        if (!activeLease.compareAndSet(0, token)) {
            throw JmMetadataException(JmMetadataError.RATE_LIMITED)
        }
        val leaseExpiry = leaseTimer.schedule({ activeLease.compareAndSet(token, 0) }, 35, TimeUnit.SECONDS)
        val abandoned = AtomicBoolean(false)
        val leaseReleased = AtomicBoolean(false)
        val cleaned = AtomicBoolean(false)

        fun releaseLease() {
            if (leaseReleased.compareAndSet(false, true)) {
                activeLease.compareAndSet(token, 0)
                leaseExpiry.cancel(false)
            }
        }

        fun cleanupAbandoned(client: AutoCloseable?) {
            if (cleaned.compareAndSet(false, true)) {
                try {
                    closeQuietly(client)
                } finally {
                    releaseLease()
                }
            }
        }

        try {
            val pending = clientFactory(key)
            pending.whenComplete { client, _ ->
                if (abandoned.get()) cleanupAbandoned(client)
            }
            val client = try {
                pending.get(initTimeoutMs, TimeUnit.MILLISECONDS)
            } catch (error: Exception) {
                abandoned.set(true)
                if (pending.isDone) {
                    cleanupAbandoned(
                        if (pending.isCompletedExceptionally || pending.isCancelled) null
                        else pending.getNow(null),
                    )
                }
                throw error
            }
            releaseLease()
            return client
        } catch (error: Exception) {
            // A timed-out pending future holds the lease only until late completion or 35s.
            if (!abandoned.get()) releaseLease()
            throw error
        }
    }

    private fun evictIfSame(entry: CachedClient) {
        val removed = synchronized(cacheLock) {
            if (cachedEntry?.client === entry.client) {
                cachedEntry = null
                true
            } else {
                false
            }
        }
        if (removed) {
            closeAsync(entry.client)
        }
    }

    private fun closeAsync(client: AutoCloseable?) {
        if (client == null) return
        try {
            closeDispatcher(Runnable { closeQuietly(client) })
        } catch (_: Exception) {
            closeQuietly(client)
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
