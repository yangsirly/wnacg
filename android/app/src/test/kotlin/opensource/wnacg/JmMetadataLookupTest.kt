package opensource.wnacg

import io.github.jukomu.jmcomic.api.exception.AlbumNotFoundException
import io.github.jukomu.jmcomic.api.exception.ResourceNotFoundException
import io.github.jukomu.jmcomic.api.exception.ResponseException
import org.junit.Assert.*
import org.junit.Test
import java.lang.reflect.Modifier
import java.io.IOException
import java.net.HttpRetryException
import java.net.SocketTimeoutException
import java.util.concurrent.CancellationException
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CompletionException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicInteger

class JmMetadataLookupTest {
    @Test fun validMetadataIsTrimmedAndOnlyContractKeysAreReturned() {
        val lookup = JmMetadataLookup(JmMetadataSource { id ->
            JmMetadata(id, "  Synthetic title  ", "  Synthetic author  ")
        })
        assertEquals(
            mapOf("id" to "123", "title" to "Synthetic title", "author" to "Synthetic author"),
            lookup.lookup("123").toMap(),
        )
    }

    @Test fun absentOrBlankAuthorIsOmitted() {
        for (author in listOf(null, "", "  ")) {
            val result = JmMetadataLookup(JmMetadataSource { JmMetadata(it, "Title", author) })
                .lookup("123").toMap()
            assertEquals(setOf("id", "title"), result.keys)
        }
    }

    @Test fun invalidArgumentsNeverReachSource() {
        var calls = 0
        val lookup = JmMetadataLookup(JmMetadataSource {
            calls++
            JmMetadata(it, "Title")
        })
        for (id in listOf(null, 123, "", "0", "0123", " 123", "123 ", "-1", "1.0",
            "1e3", "１２３", "1\n", "1234567890123456789", mapOf("id" to "123"))) {
            expect(JmMetadataError.INVALID_ID) { lookup.lookup(id) }
        }
        assertEquals(0, calls)
        assertEquals("123456789012345678", JmMetadataLookup.validateId("123456789012345678"))
    }

    @Test fun missingAlbumIsNotFound() {
        expect(JmMetadataError.NOT_FOUND) {
            JmMetadataLookup(JmMetadataSource { null }).lookup("123")
        }
    }

    @Test fun wrongIdOrEmptyTitleIsUnavailable() {
        for (metadata in listOf(JmMetadata("456", "Title"), JmMetadata("123", " \n "))) {
            expect(JmMetadataError.UNAVAILABLE) {
                JmMetadataLookup(JmMetadataSource { metadata }).lookup("123")
            }
        }
    }

    @Test fun knownTransportStatusesUseStableCodes() {
        for ((status, code) in mapOf(
            404 to JmMetadataError.NOT_FOUND, 410 to JmMetadataError.NOT_FOUND,
            429 to JmMetadataError.RATE_LIMITED, 401 to JmMetadataError.BLOCKED,
            403 to JmMetadataError.BLOCKED, 451 to JmMetadataError.BLOCKED,
            500 to JmMetadataError.UNAVAILABLE,
        )) {
            assertEquals(code, JmMetadataLookup.classify(
                CompletionException(HttpRetryException("Private response", status)),
            ))
        }
    }

    @Test fun sdkTypedNotFoundExceptionMapsToNotFound() {
        val failure = publicException(AlbumNotFoundException::class.java)
        assertTrue(failure is ResourceNotFoundException)
        assertEquals(JmMetadataError.NOT_FOUND, JmMetadataLookup.classify(failure))
    }

    @Test fun sdkResponseExceptionCodesMapWithoutReadingMessages() {
        for ((status, expected) in mapOf(
            404 to JmMetadataError.NOT_FOUND, 410 to JmMetadataError.NOT_FOUND,
            429 to JmMetadataError.RATE_LIMITED, 401 to JmMetadataError.BLOCKED,
            403 to JmMetadataError.BLOCKED, 451 to JmMetadataError.BLOCKED,
            500 to JmMetadataError.UNAVAILABLE,
        )) {
            val failure = publicException(ResponseException::class.java, status) as ResponseException
            assertEquals(expected, JmMetadataLookup.classify(failure))
        }
    }

    @Test fun timeoutCausesAreUnwrapped() {
        for (failure in listOf(SocketTimeoutException("private"), TimeoutException("private"))) {
            assertEquals(JmMetadataError.TIMEOUT,
                JmMetadataLookup.classify(CompletionException(failure)))
        }
    }

    @Test fun rawMessagesCannotBecomeChannelErrorsOrStatusGuesses() {
        for (message in listOf("Private title", "HTTP 403", "404", "429", "timeout")) {
            val lookup = JmMetadataLookup(JmMetadataSource { throw IOException(message) })
            expect(JmMetadataError.UNAVAILABLE) { lookup.lookup("123") }
        }
    }

    @Test fun interruptIsPreservedAndSanitized() {
        try {
            expect(JmMetadataError.TIMEOUT) {
                JmMetadataLookup(JmMetadataSource { throw InterruptedException("private") })
                    .lookup("123")
            }
            assertTrue(Thread.currentThread().isInterrupted)
        } finally {
            Thread.interrupted()
        }
    }

    @Test fun typedFailuresRemainStable() {
        for (code in JmMetadataError.values()) {
            expect(code) {
                JmMetadataLookup(JmMetadataSource { throw JmMetadataException(code) }).lookup("123")
            }
        }
    }

    @Test fun sdkSourceReusesCachedClientAcrossConsecutiveLookups() {
        val created = mutableListOf<FakeSdkClient>()
        val key = JmSdkMetadataSource.ClientCacheKey(proxy = JmSdkMetadataSource.ProxySnapshot())
        val source = JmSdkMetadataSource(
            keyProvider = { key },
            clientFactory = {
                val client = FakeSdkClient { id -> JmMetadata(id, "Title $id", "Author $id") }
                created += client
                CompletableFuture.completedFuture(client)
            },
            closeDispatcher = { it.run() },
        )
        val lookup = JmMetadataLookup(source)

        assertEquals("Title 101", lookup.lookup("101").title)
        assertEquals("Title 202", lookup.lookup("202").title)
        assertEquals("Title 303", lookup.lookup("303").title)

        assertEquals(1, created.size)
        assertEquals(3, created[0].albumCalls.get())
        assertEquals(0, created[0].closeCalls.get())

        lookup.close()
        assertEquals(1, created[0].closeCalls.get())
    }

    @Test fun sdkSourceEvictsAndClosesClientWhenProxyOrConfigChanges() {
        val created = mutableListOf<FakeSdkClient>()
        var currentKey = JmSdkMetadataSource.ClientCacheKey(
            timeoutSeconds = 8L,
            domainProbeIntervalMs = 600_000L,
            proxy = JmSdkMetadataSource.ProxySnapshot(),
        )
        val source = JmSdkMetadataSource(
            keyProvider = { currentKey },
            clientFactory = {
                val client = FakeSdkClient { id -> JmMetadata(id, "Title $id") }
                created += client
                CompletableFuture.completedFuture(client)
            },
            closeDispatcher = { it.run() },
        )
        val lookup = JmMetadataLookup(source)

        assertEquals("Title 1", lookup.lookup("1").title)
        assertEquals(1, created.size)
        assertEquals(0, created[0].closeCalls.get())

        // Proxy change evicts and closes the previous client.
        currentKey = currentKey.copy(
            proxy = JmSdkMetadataSource.ProxySnapshot(httpHost = "127.0.0.1", httpPort = "7890"),
        )
        assertEquals("Title 2", lookup.lookup("2").title)
        assertEquals(2, created.size)
        assertEquals(1, created[0].closeCalls.get())
        assertEquals(0, created[1].closeCalls.get())

        // SDK config change also evicts and closes the previous client.
        currentKey = currentKey.copy(domainProbeIntervalMs = 120_000L)
        assertEquals("Title 3", lookup.lookup("3").title)
        assertEquals(3, created.size)
        assertEquals(1, created[1].closeCalls.get())
        assertEquals(0, created[2].closeCalls.get())

        lookup.close()
        assertEquals(1, created[2].closeCalls.get())
    }

    @Test fun sdkSourceEvictsAndClosesClientOnFatalTransportErrors() {
        val transportFailures = listOf(
            SocketTimeoutException("read timed out") to JmMetadataError.TIMEOUT,
            CompletionException(TimeoutException("deadline")) to JmMetadataError.TIMEOUT,
            CancellationException("cancelled") to JmMetadataError.TIMEOUT,
            InterruptedException("interrupted") to JmMetadataError.TIMEOUT,
            IOException("connection reset") to JmMetadataError.UNAVAILABLE,
        )
        val key = JmSdkMetadataSource.ClientCacheKey(proxy = JmSdkMetadataSource.ProxySnapshot())
        for ((failure, expectedCode) in transportFailures) {
            val created = mutableListOf<FakeSdkClient>()
            var shouldFail = true
            val source = JmSdkMetadataSource(
                keyProvider = { key },
                clientFactory = {
                    val client = FakeSdkClient { id ->
                        if (shouldFail) throw failure
                        JmMetadata(id, "Recovered $id")
                    }
                    created += client
                    CompletableFuture.completedFuture(client)
                },
                closeDispatcher = { it.run() },
            )
            val lookup = JmMetadataLookup(source)

            try {
                expect(expectedCode) { lookup.lookup("100") }
            } finally {
                Thread.interrupted()
            }
            assertEquals(1, created.size)
            assertEquals(1, created[0].closeCalls.get())

            shouldFail = false
            assertEquals("Recovered 101", lookup.lookup("101").title)
            assertEquals(2, created.size)
            assertEquals(0, created[1].closeCalls.get())

            lookup.close()
            assertEquals(1, created[1].closeCalls.get())
        }
    }

    @Test fun sdkSourceRetainsCachedClientOnNotFoundAndResponseExceptions() {
        val created = mutableListOf<FakeSdkClient>()
        val key = JmSdkMetadataSource.ClientCacheKey(proxy = JmSdkMetadataSource.ProxySnapshot())
        var behavior: (String) -> JmMetadata? = { null }
        val source = JmSdkMetadataSource(
            keyProvider = { key },
            clientFactory = {
                val client = FakeSdkClient { id -> behavior(id) }
                created += client
                CompletableFuture.completedFuture(client)
            },
            closeDispatcher = { it.run() },
        )
        val lookup = JmMetadataLookup(source)

        // Null album -> NOT_FOUND, client stays warm.
        expect(JmMetadataError.NOT_FOUND) { lookup.lookup("10") }
        assertEquals(1, created.size)
        assertEquals(0, created[0].closeCalls.get())

        // ResourceNotFoundException -> NOT_FOUND, client stays warm.
        behavior = { throw publicException(AlbumNotFoundException::class.java) }
        expect(JmMetadataError.NOT_FOUND) { lookup.lookup("11") }
        assertEquals(1, created.size)
        assertEquals(0, created[0].closeCalls.get())

        // ResponseException (e.g. 429) -> RATE_LIMITED, client stays warm.
        behavior = { throw publicException(ResponseException::class.java, 429) }
        expect(JmMetadataError.RATE_LIMITED) { lookup.lookup("12") }
        assertEquals(1, created.size)
        assertEquals(0, created[0].closeCalls.get())

        // Subsequent normal lookup reuses the same client.
        behavior = { id -> JmMetadata(id, "Warm $id") }
        assertEquals("Warm 13", lookup.lookup("13").title)
        assertEquals(1, created.size)
        assertEquals(4, created[0].albumCalls.get())
        assertEquals(0, created[0].closeCalls.get())

        lookup.close()
        assertEquals(1, created[0].closeCalls.get())
    }

    @Test fun sdkSourceCloseDetachesOffThreadIsIdempotentAndRejectsFutureLookups() {
        val created = mutableListOf<FakeSdkClient>()
        val closeTasks = mutableListOf<Runnable>()
        val key = JmSdkMetadataSource.ClientCacheKey(proxy = JmSdkMetadataSource.ProxySnapshot())
        val source = JmSdkMetadataSource(
            keyProvider = { key },
            clientFactory = {
                val client = FakeSdkClient { id -> JmMetadata(id, "Title $id") }
                created += client
                CompletableFuture.completedFuture(client)
            },
            closeDispatcher = { task -> closeTasks += task },
        )
        val lookup = JmMetadataLookup(source)

        assertEquals("Title 42", lookup.lookup("42").title)
        assertEquals(1, created.size)
        assertEquals(0, closeTasks.size)

        // close() does not run client.close() synchronously on the caller thread.
        lookup.close()
        assertEquals(1, closeTasks.size)
        assertEquals(0, created[0].closeCalls.get())

        // Calling close() again is a safe no-op.
        lookup.close()
        assertEquals(1, closeTasks.size)

        // Running the dispatched task closes the detached client once.
        closeTasks[0].run()
        assertEquals(1, created[0].closeCalls.get())

        // Lookups after close() fail with UNAVAILABLE without creating a new client.
        expect(JmMetadataError.UNAVAILABLE) { lookup.lookup("43") }
        assertEquals(1, created.size)
    }

    @Test fun sdkSourceReleasesLeaseAfterColdInitAndClosesAbandonedLateFuture() {
        val key = JmSdkMetadataSource.ClientCacheKey(proxy = JmSdkMetadataSource.ProxySnapshot())
        val inFlightAlbumEntered = CountDownLatch(1)
        val allowAlbumFinish = CountDownLatch(1)
        val blockingClient = FakeSdkClient { id ->
            inFlightAlbumEntered.countDown()
            assertTrue(allowAlbumFinish.await(5, TimeUnit.SECONDS))
            JmMetadata(id, "First $id")
        }
        val firstSource = JmSdkMetadataSource(
            keyProvider = { key },
            clientFactory = { CompletableFuture.completedFuture(blockingClient) },
            closeDispatcher = { it.run() },
        )

        val firstResult = CompletableFuture.supplyAsync { JmMetadataLookup(firstSource).lookup("1") }
        assertTrue(inFlightAlbumEntered.await(5, TimeUnit.SECONDS))

        // Cold init of firstSource has already released activeLease before getAlbum completes.
        val secondClient = FakeSdkClient { id -> JmMetadata(id, "Second $id") }
        val secondSource = JmSdkMetadataSource(
            keyProvider = { key },
            clientFactory = { CompletableFuture.completedFuture(secondClient) },
            closeDispatcher = { it.run() },
        )
        assertEquals("Second 2", JmMetadataLookup(secondSource).lookup("2").title)

        allowAlbumFinish.countDown()
        assertEquals("First 1", firstResult.get(5, TimeUnit.SECONDS).title)
        firstSource.close()
        secondSource.close()

        // Timed-out cold init marks future abandoned; late completion closes it and releases lease.
        val stuckFuture = CompletableFuture<JmSdkClient>()
        val lateClient = FakeSdkClient { id -> JmMetadata(id, "Late $id") }
        val timeoutSource = JmSdkMetadataSource(
            keyProvider = { key },
            clientFactory = { stuckFuture },
            closeDispatcher = { it.run() },
            initTimeoutMs = 50L,
        )
        expect(JmMetadataError.TIMEOUT) { JmMetadataLookup(timeoutSource).lookup("3") }
        assertEquals(0, lateClient.closeCalls.get())

        stuckFuture.complete(lateClient)
        assertEquals(1, lateClient.closeCalls.get())

        // Lease is now released, so a fresh cold init succeeds.
        val freshClient = FakeSdkClient { id -> JmMetadata(id, "Fresh $id") }
        val recoveredSource = JmSdkMetadataSource(
            keyProvider = { key },
            clientFactory = { CompletableFuture.completedFuture(freshClient) },
            closeDispatcher = { it.run() },
        )
        assertEquals("Fresh 4", JmMetadataLookup(recoveredSource).lookup("4").title)
        recoveredSource.close()
        timeoutSource.close()
    }

    @Test fun sdkSourceEvictionChecksClientInstanceIdentity() {
        val created = mutableListOf<FakeSdkClient>()
        val firstEntered = CountDownLatch(1)
        val allowFirstFail = CountDownLatch(1)
        var currentKey = JmSdkMetadataSource.ClientCacheKey(
            proxy = JmSdkMetadataSource.ProxySnapshot(httpHost = "proxy-a"),
        )
        val source = JmSdkMetadataSource(
            keyProvider = { currentKey },
            clientFactory = {
                val index = created.size
                val client = FakeSdkClient { id ->
                    if (index == 0) {
                        firstEntered.countDown()
                        assertTrue(allowFirstFail.await(5, TimeUnit.SECONDS))
                        throw IOException("stale client failed")
                    }
                    JmMetadata(id, "ClientB $id")
                }
                created += client
                CompletableFuture.completedFuture(client)
            },
            closeDispatcher = { it.run() },
        )
        val lookup = JmMetadataLookup(source)

        val firstLookup = CompletableFuture.runAsync {
            expect(JmMetadataError.UNAVAILABLE) { lookup.lookup("1") }
        }
        assertTrue(firstEntered.await(5, TimeUnit.SECONDS))

        // Replace cached entry with client B via proxy change while client A is still in flight.
        currentKey = currentKey.copy(proxy = JmSdkMetadataSource.ProxySnapshot(httpHost = "proxy-b"))
        assertEquals("ClientB 2", lookup.lookup("2").title)
        assertEquals(2, created.size)
        assertEquals(1, created[0].closeCalls.get())
        assertEquals(0, created[1].closeCalls.get())

        // Let client A fail with IOException; it must NOT evict or close client B.
        allowFirstFail.countDown()
        firstLookup.get(5, TimeUnit.SECONDS)
        assertEquals(0, created[1].closeCalls.get())

        // Subsequent lookup still reuses client B.
        assertEquals("ClientB 3", lookup.lookup("3").title)
        assertEquals(2, created.size)
        assertEquals(2, created[1].albumCalls.get())

        lookup.close()
        assertEquals(1, created[1].closeCalls.get())
    }

    @Test fun proxySnapshotReadsAndNormalizesSystemProperties() {
        val originalHost = System.getProperty("http.proxyHost")
        val originalPort = System.getProperty("http.proxyPort")
        try {
            System.clearProperty("http.proxyHost")
            System.clearProperty("http.proxyPort")
            val direct = JmSdkMetadataSource.ClientCacheKey.currentDefault()

            System.setProperty("http.proxyHost", "  127.0.0.1  ")
            System.setProperty("http.proxyPort", "8080")
            val proxied = JmSdkMetadataSource.ClientCacheKey.currentDefault()

            assertNotEquals(direct, proxied)
            assertEquals("127.0.0.1", proxied.proxy.httpHost)
            assertEquals("8080", proxied.proxy.httpPort)

            System.setProperty("http.proxyHost", "   ")
            System.clearProperty("http.proxyPort")
            val cleared = JmSdkMetadataSource.ClientCacheKey.currentDefault()
            assertEquals(direct, cleared)
        } finally {
            if (originalHost == null) System.clearProperty("http.proxyHost")
            else System.setProperty("http.proxyHost", originalHost)
            if (originalPort == null) System.clearProperty("http.proxyPort")
            else System.setProperty("http.proxyPort", originalPort)
        }
    }

    @Test fun sdkSourceCloseDuringColdInitClosesNewlyCreatedClientWithoutCaching() {
        val key = JmSdkMetadataSource.ClientCacheKey(proxy = JmSdkMetadataSource.ProxySnapshot())
        val pending = CompletableFuture<JmSdkClient>()
        val factoryStarted = CountDownLatch(1)
        val source = JmSdkMetadataSource(
            keyProvider = { key },
            clientFactory = {
                factoryStarted.countDown()
                pending
            },
            closeDispatcher = { it.run() },
        )
        val lookup = JmMetadataLookup(source)

        val asyncLookup = CompletableFuture.runAsync {
            expect(JmMetadataError.UNAVAILABLE) { lookup.lookup("99") }
        }
        assertTrue(factoryStarted.await(5, TimeUnit.SECONDS))

        // Close the source before the cold client future finishes.
        lookup.close()

        val client = FakeSdkClient { id -> JmMetadata(id, "ShouldNotRun $id") }
        pending.complete(client)
        asyncLookup.get(5, TimeUnit.SECONDS)

        assertEquals(0, client.albumCalls.get())
        assertEquals(1, client.closeCalls.get())
    }

    private class FakeSdkClient(
        private val handler: (String) -> JmMetadata?,
    ) : JmSdkClient {
        val albumCalls = AtomicInteger(0)
        val closeCalls = AtomicInteger(0)

        override fun getAlbum(id: String): JmMetadata? {
            albumCalls.incrementAndGet()
            return handler(id)
        }

        override fun close() {
            closeCalls.incrementAndGet()
        }
    }

    private fun <T : Throwable> publicException(type: Class<T>, status: Int = 0): T {
        val constructor = type.constructors.firstOrNull { candidate ->
            candidate.parameterTypes.any { it == Int::class.javaPrimitiveType || it == Int::class.javaObjectType } &&
                (status == 0 || candidate.parameterTypes.any { it == String::class.java })
        } ?: if (status == 0) type.constructors.firstOrNull()
            ?: error("No public constructor for SDK exception")
        else error("No public status/message constructor for SDK response exception")
        val args = constructor.parameterTypes.mapIndexed { index, parameter ->
            when {
                parameter == Int::class.javaPrimitiveType || parameter == Int::class.javaObjectType -> status
                parameter == String::class.java -> "synthetic"
                parameter == java.lang.Boolean.TYPE -> false
                parameter == java.lang.Long.TYPE -> 0L
                parameter == java.lang.Double.TYPE -> 0.0
                parameter == java.lang.Float.TYPE -> 0.0f
                parameter == java.lang.Short.TYPE -> 0.toShort()
                parameter == java.lang.Byte.TYPE -> 0.toByte()
                parameter == java.lang.Character.TYPE -> '\u0000'
                parameter.isEnum -> parameter.enumConstants.first()
                else -> if (parameter.isPrimitive) error("Unsupported public SDK constructor parameter #$index") else null
            }
        }.toTypedArray()
        assertTrue("Expected a public SDK constructor", Modifier.isPublic(constructor.modifiers))
        @Suppress("UNCHECKED_CAST")
        return constructor.newInstance(*args) as T
    }

    private fun expect(code: JmMetadataError, action: () -> Unit) {
        try {
            action()
            fail("Expected " + code.name)
        } catch (failure: JmMetadataException) {
            assertEquals(code, failure.code)
            assertEquals(code.name, failure.message)
            assertNull(failure.cause)
        }
    }
}
