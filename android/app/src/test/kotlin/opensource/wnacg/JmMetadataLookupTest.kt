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
import java.util.concurrent.CompletionException
import java.util.concurrent.TimeoutException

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
