package opensource.wnacg

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.CharBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.security.GeneralSecurityException
import java.security.NoSuchAlgorithmException
import java.util.Locale
import javax.crypto.AEADBadTagException
import javax.crypto.BadPaddingException
import javax.crypto.Cipher
import javax.crypto.IllegalBlockSizeException
import javax.crypto.NoSuchPaddingException
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * Clean-room, zero-dependency parser and authenticated decryptor for opt-in
 * `jmcomic-next` v6 tag preference imports.
 *
 * Interoperability attribution:
 * The encrypted v6 envelope schema (`version`, `salt`, `nonce`, `ciphertext`),
 * key derivation input encoding (UTF-8 -> Standard Base64 ASCII ->
 * `PBKDF2WithHmacSHA1` x 1,300,000), AES-256-GCM AAD (`"jm-backup/v6"`), and
 * inner `data.readingPreference.{orderedTags, excludedTags}` field names follow
 * the public backup format of `HongShi2333/jmcomic-next` (GPL-3.0) as a
 * read-only data-format reference. No upstream source code was copied.
 *
 * Security & privacy invariants:
 * - Validates outer size, UTF-8, strict JSON (no duplicate keys/trailing data),
 *   version (`6`), Base64, and cryptographic field lengths BEFORE any KDF work.
 * - Keeps passphrases in mutable `CharArray`s and zeroes intermediate UTF-8,
 *   Base64, derived key, envelope, and decrypted plaintext buffers in `finally`.
 * - Allowlists ONLY `data.readingPreference.{orderedTags, excludedTags}`.
 *   All other sections (`localSetting`, `aiChats`, `aiPersonas`, `comicCache`,
 *   `favoriteTagCounts`, `meta.*Hash`, etc.) are syntax-skipped without
 *   allocating Strings for their values.
 * - Emits only fixed, content-free error codes without raw exception messages.
 */
internal enum class JmImportErrorCode(
    val wireCode: String,
    val publicMessage: String,
) {
    BUSY("busy", "Another preference import is already in progress."),
    INVALID("invalid", "Selected file is not a valid preference backup."),
    UNSUPPORTED("unsupported", "Unsupported backup format or version."),
    TOO_LARGE("too_large", "Selected backup or preference list exceeds size limits."),
    AUTH_FAILED("auth_failed", "Backup password verification failed."),
    EMPTY("empty", "Backup contains no importable tag preferences."),
    IO("io", "Unable to read the selected local file."),
}

internal class JmImportException(
    val code: JmImportErrorCode,
) : Exception(code.wireCode)

internal data class JmPreferenceTags(
    val orderedTags: List<String>,
    val excludedTags: List<String>,
) {
    fun toChannelMap(): Map<String, List<String>> = linkedMapOf(
        "orderedTags" to ArrayList(orderedTags),
        "excludedTags" to ArrayList(excludedTags),
    )
}

internal class ValidatedV6Envelope internal constructor(
    val salt: ByteArray,
    val nonce: ByteArray,
    val ciphertext: ByteArray,
) {
    fun wipe() {
        salt.fill(0)
        nonce.fill(0)
        ciphertext.fill(0)
    }
}

internal object JmV6PreferenceImporter {
    const val SUPPORTED_VERSION = 6
    const val MIN_PASSWORD_CHARS = 12
    const val MAX_PASSWORD_CHARS = 1024

    const val MAX_ENVELOPE_BYTES = 2 * 1024 * 1024 // 2 MiB outer file cap
    const val MAX_PLAINTEXT_BYTES = 2 * 1024 * 1024 // 2 MiB decrypted cap
    const val MAX_WHITELISTED_UTF8_BYTES = 64 * 1024 // 64 KiB extracted tags cap
    const val MAX_TAG_UTF16_UNITS = 100
    const val MAX_TAG_UTF8_BYTES = 300
    const val MAX_UNIQUE_TAGS = 500
    const val MAX_RAW_TAG_ITEMS_PER_LIST = 2000

    private const val SALT_BYTES = 16
    private const val NONCE_BYTES = 12
    private const val GCM_TAG_BYTES = 16
    private const val GCM_TAG_BITS = 128
    private const val AES_KEY_BITS = 256
    private const val PBKDF2_ITERATIONS = 1_300_000
    private const val MAX_JSON_DEPTH = 32

    private const val EXPECTED_SALT_B64_LEN = 24
    private const val EXPECTED_NONCE_B64_LEN = 16
    private const val MIN_CIPHERTEXT_B64_LEN = 24

    private val AAD_V6: ByteArray = "jm-backup/v6".toByteArray(StandardCharsets.UTF_8)

    private val B64_ALPHABET: CharArray =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".toCharArray()

    private val B64_DECODE_TABLE: IntArray = IntArray(128) { -1 }.apply {
        for (i in B64_ALPHABET.indices) {
            this[B64_ALPHABET[i].code] = i
        }
    }

    /**
     * Reads at most [maxBytes] from [input] in memory. Stops immediately if
     * the stream produces more than [maxBytes], wiping its scratch buffers.
     */
    fun readCapped(
        input: InputStream,
        maxBytes: Int = MAX_ENVELOPE_BYTES,
    ): ByteArray {
        val output = WipeableByteArrayOutputStream(minOf(maxBytes, 8192))
        val chunk = ByteArray(8192)
        var total = 0
        return try {
            while (true) {
                val n = input.read(chunk)
                if (n < 0) break
                if (n == 0) continue
                if (n > maxBytes - total) {
                    throw JmImportException(JmImportErrorCode.TOO_LARGE)
                }
                output.write(chunk, 0, n)
                total += n
            }
            output.toByteArray()
        } catch (e: JmImportException) {
            throw e
        } catch (_: IOException) {
            throw JmImportException(JmImportErrorCode.IO)
        } finally {
            chunk.fill(0)
            output.wipe()
        }
    }

    private class WipeableByteArrayOutputStream(
        initialCapacity: Int,
    ) : ByteArrayOutputStream(initialCapacity) {
        fun wipe() {
            buf.fill(0)
            count = 0
        }
    }

    /**
     * Validates outer size, UTF-8, strict JSON structure, v6 version, and
     * Base64 cryptographic field lengths before any password prompt or KDF.
     */
    fun parseOuterEnvelope(rawBytes: ByteArray): ValidatedV6Envelope {
        if (rawBytes.size > MAX_ENVELOPE_BYTES) {
            throw JmImportException(JmImportErrorCode.TOO_LARGE)
        }
        if (rawBytes.isEmpty()) {
            throw JmImportException(JmImportErrorCode.INVALID)
        }

        val chars = decodeUtf8ToCharsStrict(rawBytes, stripBom = true)
        try {
            val reader = StrictJsonReader(chars)
            reader.skipWhitespace()
            if (reader.peek() != '{'.code) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }

            var hasVersion = false
            var versionIsInt = false
            var versionInt = 0
            var hasMeta = false
            var hasData = false
            var hasUnknownKey = false

            var saltB64: String? = null
            var nonceB64: String? = null
            var ciphertextB64: String? = null
            var invalidCryptoField = false

            reader.readObject(trackDuplicates = true) { key ->
                when (key) {
                    "version" -> {
                        hasVersion = true
                        if (reader.isNumberStart()) {
                            val parsed = reader.readExactIntOrSkipNumber()
                            if (parsed != null) {
                                versionIsInt = true
                                versionInt = parsed
                            } else {
                                versionIsInt = false
                            }
                        } else {
                            versionIsInt = false
                            reader.skipValue()
                        }
                    }

                    "salt" -> {
                        if (reader.peek() == '"'.code) {
                            val candidate = reader.readString(maxLength = 64)
                            if (candidate == null) {
                                invalidCryptoField = true
                            } else {
                                saltB64 = candidate
                            }
                        } else {
                            invalidCryptoField = true
                            reader.skipValue()
                        }
                    }

                    "nonce" -> {
                        if (reader.peek() == '"'.code) {
                            val candidate = reader.readString(maxLength = 64)
                            if (candidate == null) {
                                invalidCryptoField = true
                            } else {
                                nonceB64 = candidate
                            }
                        } else {
                            invalidCryptoField = true
                            reader.skipValue()
                        }
                    }

                    "ciphertext" -> {
                        if (reader.peek() == '"'.code) {
                            ciphertextB64 = reader.readString(maxLength = MAX_ENVELOPE_BYTES)
                            if (ciphertextB64 == null) {
                                invalidCryptoField = true
                            }
                        } else {
                            invalidCryptoField = true
                            reader.skipValue()
                        }
                    }

                    "meta" -> {
                        hasMeta = true
                        reader.skipValue()
                    }

                    "data" -> {
                        hasData = true
                        reader.skipValue()
                    }

                    else -> {
                        hasUnknownKey = true
                        reader.skipValue()
                    }
                }
            }
            reader.expectEof()

            if (!hasVersion) {
                if (hasMeta && hasData) {
                    throw JmImportException(JmImportErrorCode.UNSUPPORTED)
                }
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            if (!versionIsInt) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            if (versionInt != SUPPORTED_VERSION) {
                throw JmImportException(JmImportErrorCode.UNSUPPORTED)
            }
            if (hasUnknownKey || hasMeta || hasData || invalidCryptoField) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }

            val saltStr = saltB64 ?: throw JmImportException(JmImportErrorCode.INVALID)
            val nonceStr = nonceB64 ?: throw JmImportException(JmImportErrorCode.INVALID)
            val ctStr = ciphertextB64 ?: throw JmImportException(JmImportErrorCode.INVALID)

            if (saltStr.length != EXPECTED_SALT_B64_LEN ||
                nonceStr.length != EXPECTED_NONCE_B64_LEN ||
                ctStr.length < MIN_CIPHERTEXT_B64_LEN
            ) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }

            val salt = decodeBase64Strict(saltStr)
            val nonce = decodeBase64Strict(nonceStr)
            val ciphertext = decodeBase64Strict(ctStr)
            if (salt.size != SALT_BYTES ||
                nonce.size != NONCE_BYTES ||
                ciphertext.size < GCM_TAG_BYTES
            ) {
                salt.fill(0)
                nonce.fill(0)
                ciphertext.fill(0)
                throw JmImportException(JmImportErrorCode.INVALID)
            }

            return ValidatedV6Envelope(
                salt = salt,
                nonce = nonce,
                ciphertext = ciphertext,
            )
        } finally {
            chars.fill('\u0000')
        }
    }

    /**
     * Authenticates and decrypts a pre-validated v6 envelope using a caller-owned
     * password `CharArray`, extracts ONLY allowlisted tag fields, and zeroes all
     * intermediate sensitive buffers before returning.
     *
     * Note: [passwordChars] is zeroed by this call in `finally`.
     */
    fun decryptAndExtract(
        envelope: ValidatedV6Envelope,
        passwordChars: CharArray,
    ): JmPreferenceTags {
        var passwordUtf8: ByteArray? = null
        var passwordBase64Chars: CharArray? = null
        var derivedKey: ByteArray? = null
        var plaintext: ByteArray? = null

        try {
            if (passwordChars.size > MAX_PASSWORD_CHARS) {
                throw JmImportException(JmImportErrorCode.TOO_LARGE)
            }
            if (passwordChars.size < MIN_PASSWORD_CHARS || isBlankChars(passwordChars)) {
                throw JmImportException(JmImportErrorCode.AUTH_FAILED)
            }

            passwordUtf8 = encodeUtf8StrictForPassword(passwordChars)
            passwordChars.fill('\u0000')

            passwordBase64Chars = encodeBase64Chars(passwordUtf8)
            passwordUtf8.fill(0)
            passwordUtf8 = null

            val keySpec = PBEKeySpec(
                passwordBase64Chars,
                envelope.salt,
                PBKDF2_ITERATIONS,
                AES_KEY_BITS,
            )
            passwordBase64Chars.fill('\u0000')
            passwordBase64Chars = null

            val keyBytes = try {
                val factory = try {
                    SecretKeyFactory.getInstance("PBKDF2WithHmacSHA1")
                } catch (_: NoSuchAlgorithmException) {
                    throw JmImportException(JmImportErrorCode.UNSUPPORTED)
                }
                factory.generateSecret(keySpec).encoded
            } catch (e: JmImportException) {
                throw e
            } catch (_: GeneralSecurityException) {
                throw JmImportException(JmImportErrorCode.AUTH_FAILED)
            } finally {
                keySpec.clearPassword()
            }
            derivedKey = keyBytes

            val cipher = try {
                Cipher.getInstance("AES/GCM/NoPadding")
            } catch (_: NoSuchAlgorithmException) {
                throw JmImportException(JmImportErrorCode.UNSUPPORTED)
            } catch (_: NoSuchPaddingException) {
                throw JmImportException(JmImportErrorCode.UNSUPPORTED)
            }

            val decrypted = try {
                val aesKey = SecretKeySpec(keyBytes, "AES")
                val gcmParams = GCMParameterSpec(GCM_TAG_BITS, envelope.nonce)
                cipher.init(Cipher.DECRYPT_MODE, aesKey, gcmParams)
                cipher.updateAAD(AAD_V6)
                cipher.doFinal(envelope.ciphertext)
            } catch (_: AEADBadTagException) {
                throw JmImportException(JmImportErrorCode.AUTH_FAILED)
            } catch (_: BadPaddingException) {
                throw JmImportException(JmImportErrorCode.AUTH_FAILED)
            } catch (_: IllegalBlockSizeException) {
                throw JmImportException(JmImportErrorCode.AUTH_FAILED)
            } catch (_: GeneralSecurityException) {
                throw JmImportException(JmImportErrorCode.AUTH_FAILED)
            } finally {
                keyBytes.fill(0)
                derivedKey = null
            }
            plaintext = decrypted

            return parseInnerPlaintext(decrypted)
        } finally {
            passwordChars.fill('\u0000')
            passwordUtf8?.fill(0)
            passwordBase64Chars?.fill('\u0000')
            derivedKey?.fill(0)
            plaintext?.fill(0)
        }
    }

    /**
     * Convenience entry point combining outer validation, decryption, and
     * allowlist extraction while wiping all temporary buffers.
     */
    fun importV6Bytes(
        rawBytes: ByteArray,
        passwordChars: CharArray,
    ): JmPreferenceTags {
        var envelope: ValidatedV6Envelope? = null
        return try {
            envelope = parseOuterEnvelope(rawBytes)
            decryptAndExtract(envelope, passwordChars)
        } finally {
            passwordChars.fill('\u0000')
            envelope?.wipe()
        }
    }

    private fun parseInnerPlaintext(plaintext: ByteArray): JmPreferenceTags {
        if (plaintext.size > MAX_PLAINTEXT_BYTES) {
            throw JmImportException(JmImportErrorCode.TOO_LARGE)
        }
        val chars = decodeUtf8ToCharsStrict(plaintext, stripBom = true)
        try {
            val reader = StrictJsonReader(chars)
            reader.skipWhitespace()
            if (reader.peek() != '{'.code) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }

            var hasMeta = false
            var metaHasVersion = false
            var metaVersionIsInt = false
            var metaVersion = 0

            var hasData = false
            var hasReadingPreference = false
            var hasOrderedKey = false
            var hasExcludedKey = false
            var rawOrdered: List<String>? = null
            var rawExcluded: List<String>? = null

            reader.readObject(trackDuplicates = true) { topKey ->
                when (topKey) {
                    "meta" -> {
                        hasMeta = true
                        if (reader.peek() != '{'.code) {
                            throw JmImportException(JmImportErrorCode.INVALID)
                        }
                        reader.readObject(trackDuplicates = true) { metaKey ->
                            if (metaKey == "version") {
                                metaHasVersion = true
                                if (reader.isNumberStart()) {
                                    val parsed = reader.readExactIntOrSkipNumber()
                                    if (parsed != null) {
                                        metaVersionIsInt = true
                                        metaVersion = parsed
                                    } else {
                                        metaVersionIsInt = false
                                    }
                                } else {
                                    metaVersionIsInt = false
                                    reader.skipValue()
                                }
                            } else {
                                reader.skipValue()
                            }
                        }
                    }

                    "data" -> {
                        hasData = true
                        if (reader.peek() != '{'.code) {
                            throw JmImportException(JmImportErrorCode.INVALID)
                        }
                        reader.readObject(trackDuplicates = true) { dataKey ->
                            if (dataKey == "readingPreference") {
                                if (reader.peek() == 'n'.code) {
                                    reader.consumeNull()
                                    hasReadingPreference = false
                                } else if (reader.peek() == '{'.code) {
                                    hasReadingPreference = true
                                    reader.readObject(trackDuplicates = true) { rpKey ->
                                        when (rpKey) {
                                            "orderedTags" -> {
                                                hasOrderedKey = true
                                                rawOrdered = reader.readStringArray(
                                                    maxItems = MAX_RAW_TAG_ITEMS_PER_LIST,
                                                )
                                            }

                                            "excludedTags" -> {
                                                hasExcludedKey = true
                                                rawExcluded = reader.readStringArray(
                                                    maxItems = MAX_RAW_TAG_ITEMS_PER_LIST,
                                                )
                                            }

                                            else -> reader.skipValue()
                                        }
                                    }
                                } else {
                                    throw JmImportException(JmImportErrorCode.INVALID)
                                }
                            } else {
                                reader.skipValue()
                            }
                        }
                    }

                    else -> reader.skipValue()
                }
            }
            reader.expectEof()

            if (!hasMeta || !hasData) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            if (!metaHasVersion || !metaVersionIsInt) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            if (metaVersion != SUPPORTED_VERSION) {
                throw JmImportException(JmImportErrorCode.UNSUPPORTED)
            }
            if (!hasReadingPreference || (!hasOrderedKey && !hasExcludedKey)) {
                throw JmImportException(JmImportErrorCode.EMPTY)
            }

            return buildNormalizedTagPreferences(
                rawOrdered = rawOrdered.orEmpty(),
                rawExcluded = rawExcluded.orEmpty(),
            )
        } finally {
            chars.fill('\u0000')
        }
    }

    private fun buildNormalizedTagPreferences(
        rawOrdered: List<String>,
        rawExcluded: List<String>,
    ): JmPreferenceTags {
        val excludedFinal = ArrayList<String>()
        val seenExcluded = LinkedHashSet<String>()
        for (raw in rawExcluded) {
            val tag = normalizeAndValidateTag(raw)
            if (tag.isNotEmpty() && seenExcluded.add(tag)) {
                excludedFinal.add(tag)
            }
        }

        val orderedFinal = ArrayList<String>()
        val seenOrdered = LinkedHashSet<String>()
        for (raw in rawOrdered) {
            val tag = normalizeAndValidateTag(raw)
            if (tag.isEmpty() || seenExcluded.contains(tag)) {
                continue
            }
            if (seenOrdered.add(tag)) {
                orderedFinal.add(tag)
            }
        }

        val totalUnique = orderedFinal.size + excludedFinal.size
        if (totalUnique == 0) {
            throw JmImportException(JmImportErrorCode.EMPTY)
        }
        if (totalUnique > MAX_UNIQUE_TAGS) {
            throw JmImportException(JmImportErrorCode.TOO_LARGE)
        }
        if (estimateWhitelistedJsonUtf8Bytes(orderedFinal, excludedFinal) > MAX_WHITELISTED_UTF8_BYTES) {
            throw JmImportException(JmImportErrorCode.TOO_LARGE)
        }

        return JmPreferenceTags(
            orderedTags = orderedFinal,
            excludedTags = excludedFinal,
        )
    }

    private fun normalizeAndValidateTag(raw: String): String {
        val tag = trimDartWhitespace(raw)
        if (tag.isEmpty()) {
            return ""
        }
        validateTagChars(tag)
        val lower = tag.lowercase(Locale.ROOT)
        if (tag.contains("://") || lower.startsWith("www.")) {
            throw JmImportException(JmImportErrorCode.INVALID)
        }
        if (tag.length > MAX_TAG_UTF16_UNITS || utf8ByteLength(tag) > MAX_TAG_UTF8_BYTES) {
            throw JmImportException(JmImportErrorCode.INVALID)
        }
        return tag
    }

    private fun validateTagChars(tag: String) {
        var i = 0
        while (i < tag.length) {
            val code = tag[i].code
            if (code < 0x20 || code == 0x7F) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            if (code in 0xD800..0xDBFF) {
                val next = if (i + 1 < tag.length) tag[i + 1].code else -1
                if (next !in 0xDC00..0xDFFF) {
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
                i += 2
                continue
            }
            if (code in 0xDC00..0xDFFF) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            i++
        }
    }

    private fun estimateWhitelistedJsonUtf8Bytes(
        ordered: List<String>,
        excluded: List<String>,
    ): Int {
        // Exact lower/compact bound matching `{"orderedTags":[...],"excludedTags":[...]}`
        var total = "{\"orderedTags\":[],\"excludedTags\":[]}".length
        fun addList(items: List<String>) {
            for (idx in items.indices) {
                if (idx > 0) total += 1
                total += 2 // quotes
                val s = items[idx]
                var i = 0
                while (i < s.length) {
                    val ch = s[i]
                    val code = ch.code
                    when {
                        ch == '"' || ch == '\\' -> total += 2
                        code < 0x80 -> total += 1
                        code < 0x800 -> total += 2
                        code in 0xD800..0xDBFF -> {
                            total += 4
                            i++
                        }
                        else -> total += 3
                    }
                    i++
                }
            }
        }
        addList(ordered)
        addList(excluded)
        return total
    }

    private fun utf8ByteLength(s: String): Int {
        var bytes = 0
        var i = 0
        while (i < s.length) {
            val code = s[i].code
            when {
                code < 0x80 -> bytes += 1
                code < 0x800 -> bytes += 2
                code in 0xD800..0xDBFF -> {
                    bytes += 4
                    i++
                }
                else -> bytes += 3
            }
            i++
        }
        return bytes
    }

    /**
     * Mirrors Dart `String.trim()` whitespace code points so ASCII control
     * separators `0x1C..0x1F` are NOT silently trimmed and remain rejected.
     */
    private fun trimDartWhitespace(s: String): String {
        var start = 0
        var end = s.length
        while (start < end && isDartWhitespace(s[start])) start++
        while (end > start && isDartWhitespace(s[end - 1])) end--
        return if (start == 0 && end == s.length) s else s.substring(start, end)
    }

    private fun isDartWhitespace(ch: Char): Boolean {
        return when (ch.code) {
            in 0x09..0x0D,
            0x20,
            0x85,
            0xA0,
            0x1680,
            in 0x2000..0x200A,
            0x2028,
            0x2029,
            0x202F,
            0x205F,
            0x3000,
            0xFEFF,
            -> true

            else -> false
        }
    }

    private fun isBlankChars(chars: CharArray): Boolean {
        for (ch in chars) {
            if (!ch.isWhitespace()) return false
        }
        return true
    }

    private fun encodeUtf8StrictForPassword(chars: CharArray): ByteArray {
        val encoder = StandardCharsets.UTF_8.newEncoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
        val buffer = try {
            encoder.encode(CharBuffer.wrap(chars))
        } catch (_: CharacterCodingException) {
            throw JmImportException(JmImportErrorCode.AUTH_FAILED)
        }
        val out = ByteArray(buffer.remaining())
        buffer.get(out)
        if (buffer.hasArray()) {
            buffer.array().fill(0)
        }
        return out
    }

    private fun decodeUtf8ToCharsStrict(bytes: ByteArray, stripBom: Boolean): CharArray {
        val offset = if (stripBom &&
            bytes.size >= 3 &&
            bytes[0] == 0xEF.toByte() &&
            bytes[1] == 0xBB.toByte() &&
            bytes[2] == 0xBF.toByte()
        ) {
            3
        } else {
            0
        }
        val decoder = StandardCharsets.UTF_8.newDecoder()
            .onMalformedInput(CodingErrorAction.REPORT)
            .onUnmappableCharacter(CodingErrorAction.REPORT)
        val buffer = try {
            decoder.decode(ByteBuffer.wrap(bytes, offset, bytes.size - offset))
        } catch (_: CharacterCodingException) {
            throw JmImportException(JmImportErrorCode.INVALID)
        }
        val out = CharArray(buffer.remaining())
        buffer.get(out)
        if (buffer.hasArray()) {
            buffer.array().fill('\u0000')
        }
        return out
    }

    internal fun encodeBase64Chars(bytes: ByteArray): CharArray {
        val outLen = ((bytes.size + 2) / 3) * 4
        val out = CharArray(outLen)
        var inPos = 0
        var outPos = 0
        val fullLimit = bytes.size - (bytes.size % 3)
        while (inPos < fullLimit) {
            val b0 = bytes[inPos++].toInt() and 0xFF
            val b1 = bytes[inPos++].toInt() and 0xFF
            val b2 = bytes[inPos++].toInt() and 0xFF
            val triple = (b0 shl 16) or (b1 shl 8) or b2
            out[outPos++] = B64_ALPHABET[(triple ushr 18) and 0x3F]
            out[outPos++] = B64_ALPHABET[(triple ushr 12) and 0x3F]
            out[outPos++] = B64_ALPHABET[(triple ushr 6) and 0x3F]
            out[outPos++] = B64_ALPHABET[triple and 0x3F]
        }
        when (bytes.size - inPos) {
            1 -> {
                val b0 = bytes[inPos].toInt() and 0xFF
                out[outPos++] = B64_ALPHABET[b0 ushr 2]
                out[outPos++] = B64_ALPHABET[(b0 and 0x03) shl 4]
                out[outPos++] = '='
                out[outPos] = '='
            }

            2 -> {
                val b0 = bytes[inPos++].toInt() and 0xFF
                val b1 = bytes[inPos].toInt() and 0xFF
                out[outPos++] = B64_ALPHABET[b0 ushr 2]
                out[outPos++] = B64_ALPHABET[((b0 and 0x03) shl 4) or (b1 ushr 4)]
                out[outPos++] = B64_ALPHABET[(b1 and 0x0F) shl 2]
                out[outPos] = '='
            }
        }
        return out
    }

    internal fun decodeBase64Strict(encoded: String): ByteArray {
        val len = encoded.length
        if (len == 0 || (len and 3) != 0) {
            throw JmImportException(JmImportErrorCode.INVALID)
        }
        val padCount = when {
            encoded[len - 1] != '=' -> 0
            encoded[len - 2] == '=' -> 2
            else -> 1
        }
        val outLen = (len / 4) * 3 - padCount
        val out = ByteArray(outLen)
        var outPos = 0
        var i = 0
        while (i < len) {
            val isLast = (i + 4 == len)
            val c0 = encoded[i]
            val c1 = encoded[i + 1]
            val c2 = encoded[i + 2]
            val c3 = encoded[i + 3]

            val v0 = decodeB64Char(c0)
            val v1 = decodeB64Char(c1)
            if (v0 < 0 || v1 < 0) {
                out.fill(0)
                throw JmImportException(JmImportErrorCode.INVALID)
            }

            if (isLast && c2 == '=') {
                if (c3 != '=' || (v1 and 0x0F) != 0) {
                    out.fill(0)
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
                out[outPos++] = ((v0 shl 2) or (v1 ushr 4)).toByte()
            } else if (isLast && c3 == '=') {
                val v2 = decodeB64Char(c2)
                if (v2 < 0 || (v2 and 0x03) != 0) {
                    out.fill(0)
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
                out[outPos++] = ((v0 shl 2) or (v1 ushr 4)).toByte()
                out[outPos++] = (((v1 and 0x0F) shl 4) or (v2 ushr 2)).toByte()
            } else {
                val v2 = decodeB64Char(c2)
                val v3 = decodeB64Char(c3)
                if (v2 < 0 || v3 < 0) {
                    out.fill(0)
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
                out[outPos++] = ((v0 shl 2) or (v1 ushr 4)).toByte()
                out[outPos++] = (((v1 and 0x0F) shl 4) or (v2 ushr 2)).toByte()
                out[outPos++] = (((v2 and 0x03) shl 6) or v3).toByte()
            }
            i += 4
        }
        return out
    }

    private fun decodeB64Char(ch: Char): Int {
        val code = ch.code
        return if (code < 128) B64_DECODE_TABLE[code] else -1
    }

    /**
     * Minimal strict RFC 8259 JSON reader operating directly over a mutable
     * [CharArray]. Supports O(1)-allocation skipping of non-allowlisted values,
     * duplicate-key rejection on inspected objects, nesting depth capping, and
     * strict validation of string escapes and surrogate pairs.
     */
    private class StrictJsonReader(
        private val chars: CharArray,
    ) {
        private var pos = 0
        private var depth = 0

        fun peek(): Int = if (pos < chars.size) chars[pos].code else -1

        fun skipWhitespace() {
            while (pos < chars.size) {
                when (chars[pos]) {
                    ' ', '\t', '\n', '\r' -> pos++
                    else -> return
                }
            }
        }

        fun expectEof() {
            skipWhitespace()
            if (pos != chars.size) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
        }

        fun isNumberStart(): Boolean {
            val c = peek()
            return c == '-'.code || c in '0'.code..'9'.code
        }

        fun consumeNull() {
            expectLiteral("null")
        }

        fun readObject(
            trackDuplicates: Boolean,
            onField: (key: String) -> Unit,
        ) {
            if (peek() != '{'.code) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            enterContainer()
            pos++
            skipWhitespace()
            if (peek() == '}'.code) {
                pos++
                exitContainer()
                return
            }
            val seenKeys = if (trackDuplicates) HashSet<String>() else null
            while (true) {
                skipWhitespace()
                if (peek() != '"'.code) {
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
                val key = readString(maxLength = 256)
                    ?: throw JmImportException(JmImportErrorCode.INVALID)
                if (seenKeys != null && !seenKeys.add(key)) {
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
                skipWhitespace()
                if (peek() != ':'.code) {
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
                pos++
                skipWhitespace()
                onField(key)
                skipWhitespace()
                when (peek()) {
                    ','.code -> pos++
                    '}'.code -> {
                        pos++
                        exitContainer()
                        return
                    }
                    else -> throw JmImportException(JmImportErrorCode.INVALID)
                }
            }
        }

        fun readStringArray(maxItems: Int): List<String> {
            if (peek() != '['.code) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            enterContainer()
            pos++
            val items = ArrayList<String>()
            skipWhitespace()
            if (peek() == ']'.code) {
                pos++
                exitContainer()
                return items
            }
            while (true) {
                skipWhitespace()
                if (peek() != '"'.code) {
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
                if (items.size >= maxItems) {
                    throw JmImportException(JmImportErrorCode.TOO_LARGE)
                }
                val item = readString(maxLength = MAX_TAG_UTF16_UNITS * 4 + 64)
                    ?: throw JmImportException(JmImportErrorCode.INVALID)
                items.add(item)
                skipWhitespace()
                when (peek()) {
                    ','.code -> pos++
                    ']'.code -> {
                        pos++
                        exitContainer()
                        return items
                    }
                    else -> throw JmImportException(JmImportErrorCode.INVALID)
                }
            }
        }

        /**
         * Reads a JSON string; returns `null` if the string is syntactically valid
         * but exceeds [maxLength] (still consuming the entire string cleanly).
         */
        fun readString(maxLength: Int): String? {
            if (peek() != '"'.code) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            pos++
            var sb: StringBuilder? = StringBuilder()
            var exceeded = false
            while (pos < chars.size) {
                val ch = chars[pos++]
                when {
                    ch == '"' -> return if (exceeded) null else sb.toString()
                    ch == '\\' -> {
                        if (pos >= chars.size) {
                            throw JmImportException(JmImportErrorCode.INVALID)
                        }
                        val esc = chars[pos++]
                        val decoded: Char = when (esc) {
                            '"' -> '"'
                            '\\' -> '\\'
                            '/' -> '/'
                            'b' -> '\b'
                            'f' -> '\u000C'
                            'n' -> '\n'
                            'r' -> '\r'
                            't' -> '\t'
                            'u' -> {
                                val u = readHex4()
                                if (u in 0xD800..0xDBFF) {
                                    if (pos + 6 > chars.size ||
                                        chars[pos] != '\\' ||
                                        chars[pos + 1] != 'u'
                                    ) {
                                        throw JmImportException(JmImportErrorCode.INVALID)
                                    }
                                    pos += 2
                                    val low = readHex4()
                                    if (low !in 0xDC00..0xDFFF) {
                                        throw JmImportException(JmImportErrorCode.INVALID)
                                    }
                                    if (!exceeded) {
                                        if (sb!!.length + 2 > maxLength) {
                                            exceeded = true
                                            sb = null
                                        } else {
                                            sb.append(u.toChar())
                                            sb.append(low.toChar())
                                        }
                                    }
                                    continue
                                }
                                if (u in 0xDC00..0xDFFF) {
                                    throw JmImportException(JmImportErrorCode.INVALID)
                                }
                                u.toChar()
                            }
                            else -> throw JmImportException(JmImportErrorCode.INVALID)
                        }
                        if (!exceeded) {
                            if (sb!!.length + 1 > maxLength) {
                                exceeded = true
                                sb = null
                            } else {
                                sb.append(decoded)
                            }
                        }
                    }

                    ch.code < 0x20 -> throw JmImportException(JmImportErrorCode.INVALID)
                    ch.code in 0xD800..0xDBFF -> {
                        if (pos >= chars.size) {
                            throw JmImportException(JmImportErrorCode.INVALID)
                        }
                        val low = chars[pos++]
                        if (low.code !in 0xDC00..0xDFFF) {
                            throw JmImportException(JmImportErrorCode.INVALID)
                        }
                        if (!exceeded) {
                            if (sb!!.length + 2 > maxLength) {
                                exceeded = true
                                sb = null
                            } else {
                                sb.append(ch)
                                sb.append(low)
                            }
                        }
                    }

                    ch.code in 0xDC00..0xDFFF -> throw JmImportException(JmImportErrorCode.INVALID)
                    else -> {
                        if (!exceeded) {
                            if (sb!!.length + 1 > maxLength) {
                                exceeded = true
                                sb = null
                            } else {
                                sb.append(ch)
                            }
                        }
                    }
                }
            }
            throw JmImportException(JmImportErrorCode.INVALID)
        }

        fun readExactIntOrSkipNumber(): Int? {
            val start = pos
            val hasFracOrExp = consumeNumberSyntax()
            if (hasFracOrExp) {
                return null
            }
            var idx = start
            var negative = false
            if (chars[idx] == '-') {
                negative = true
                idx++
            }
            var acc = 0L
            while (idx < pos) {
                val digit = chars[idx].code - '0'.code
                acc = acc * 10L + digit
                if (!negative && acc > Int.MAX_VALUE.toLong()) return null
                if (negative && -acc < Int.MIN_VALUE.toLong()) return null
                idx++
            }
            return if (negative) (-acc).toInt() else acc.toInt()
        }

        fun skipValue() {
            skipWhitespace()
            when (peek()) {
                '{'.code -> skipObject()
                '['.code -> skipArray()
                '"'.code -> skipString()
                't'.code -> expectLiteral("true")
                'f'.code -> expectLiteral("false")
                'n'.code -> expectLiteral("null")
                '-'.code, in '0'.code..'9'.code -> consumeNumberSyntax()
                else -> throw JmImportException(JmImportErrorCode.INVALID)
            }
        }

        private fun skipObject() {
            enterContainer()
            pos++ // '{'
            skipWhitespace()
            if (peek() == '}'.code) {
                pos++
                exitContainer()
                return
            }
            while (true) {
                skipWhitespace()
                if (peek() != '"'.code) {
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
                skipString()
                skipWhitespace()
                if (peek() != ':'.code) {
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
                pos++
                skipWhitespace()
                skipValue()
                skipWhitespace()
                when (peek()) {
                    ','.code -> pos++
                    '}'.code -> {
                        pos++
                        exitContainer()
                        return
                    }
                    else -> throw JmImportException(JmImportErrorCode.INVALID)
                }
            }
        }

        private fun skipArray() {
            enterContainer()
            pos++ // '['
            skipWhitespace()
            if (peek() == ']'.code) {
                pos++
                exitContainer()
                return
            }
            while (true) {
                skipWhitespace()
                skipValue()
                skipWhitespace()
                when (peek()) {
                    ','.code -> pos++
                    ']'.code -> {
                        pos++
                        exitContainer()
                        return
                    }
                    else -> throw JmImportException(JmImportErrorCode.INVALID)
                }
            }
        }

        private fun skipString() {
            if (peek() != '"'.code) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            pos++
            while (pos < chars.size) {
                val ch = chars[pos++]
                when {
                    ch == '"' -> return
                    ch == '\\' -> {
                        if (pos >= chars.size) {
                            throw JmImportException(JmImportErrorCode.INVALID)
                        }
                        when (chars[pos++]) {
                            '"', '\\', '/', 'b', 'f', 'n', 'r', 't' -> Unit
                            'u' -> {
                                val u = readHex4()
                                if (u in 0xD800..0xDBFF) {
                                    if (pos + 6 > chars.size ||
                                        chars[pos] != '\\' ||
                                        chars[pos + 1] != 'u'
                                    ) {
                                        throw JmImportException(JmImportErrorCode.INVALID)
                                    }
                                    pos += 2
                                    val low = readHex4()
                                    if (low !in 0xDC00..0xDFFF) {
                                        throw JmImportException(JmImportErrorCode.INVALID)
                                    }
                                } else if (u in 0xDC00..0xDFFF) {
                                    throw JmImportException(JmImportErrorCode.INVALID)
                                }
                            }
                            else -> throw JmImportException(JmImportErrorCode.INVALID)
                        }
                    }

                    ch.code < 0x20 -> throw JmImportException(JmImportErrorCode.INVALID)
                    ch.code in 0xD800..0xDBFF -> {
                        if (pos >= chars.size || chars[pos++].code !in 0xDC00..0xDFFF) {
                            throw JmImportException(JmImportErrorCode.INVALID)
                        }
                    }

                    ch.code in 0xDC00..0xDFFF -> throw JmImportException(JmImportErrorCode.INVALID)
                }
            }
            throw JmImportException(JmImportErrorCode.INVALID)
        }

        /** Consumes a valid RFC 8259 JSON number; returns true if fraction/exponent present. */
        private fun consumeNumberSyntax(): Boolean {
            if (peek() == '-'.code) {
                pos++
            }
            val first = peek()
            if (first == '0'.code) {
                pos++
            } else if (first in '1'.code..'9'.code) {
                pos++
                while (peek() in '0'.code..'9'.code) pos++
            } else {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            var hasFracOrExp = false
            if (peek() == '.'.code) {
                hasFracOrExp = true
                pos++
                if (peek() !in '0'.code..'9'.code) {
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
                while (peek() in '0'.code..'9'.code) pos++
            }
            if (peek() == 'e'.code || peek() == 'E'.code) {
                hasFracOrExp = true
                pos++
                if (peek() == '+'.code || peek() == '-'.code) {
                    pos++
                }
                if (peek() !in '0'.code..'9'.code) {
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
                while (peek() in '0'.code..'9'.code) pos++
            }
            return hasFracOrExp
        }

        private fun expectLiteral(literal: String) {
            if (pos + literal.length > chars.size) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            for (i in literal.indices) {
                if (chars[pos + i] != literal[i]) {
                    throw JmImportException(JmImportErrorCode.INVALID)
                }
            }
            pos += literal.length
        }

        private fun readHex4(): Int {
            if (pos + 4 > chars.size) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
            var value = 0
            for (i in 0 until 4) {
                val c = chars[pos++].code
                val digit = when (c) {
                    in '0'.code..'9'.code -> c - '0'.code
                    in 'A'.code..'F'.code -> c - 'A'.code + 10
                    in 'a'.code..'f'.code -> c - 'a'.code + 10
                    else -> throw JmImportException(JmImportErrorCode.INVALID)
                }
                value = (value shl 4) or digit
            }
            return value
        }

        private fun enterContainer() {
            depth++
            if (depth > MAX_JSON_DEPTH) {
                throw JmImportException(JmImportErrorCode.INVALID)
            }
        }

        private fun exitContainer() {
            depth--
        }
    }
}
