import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:wnacg/backend/cloud_sync/cloud_sync_crypto.dart';

/// Gzip envelope stored by the server.
///
/// Layout before gzip: `WNCS` | version | flags | wrappedLen uint16 |
/// wrapped data key | 24-byte nonce | 16-byte tag | ciphertext.
/// The wrapped key travels with every bucket so a reinstall that still has
/// the recovery code can unwrap the data key without a fifth API.
const int cloudSyncPlainLimitBytes = 2 * 1024 * 1024;
const int cloudSyncHistoryPlainLimitBytes = 4 * 1024 * 1024;
const int cloudSyncEnvelopeFlagPlaintextGzip = 1;
const int _maxUncompressedBytes = 8 * 1024 * 1024;
final ZLibEncoder _envelopeGzipEncoder = ZLibEncoder(gzip: true, level: 0);
final ZLibEncoder _plaintextGzipEncoder = ZLibEncoder(gzip: true, level: 6);

class OpenedCloudSyncEnvelope {
  final Uint8List plaintext;
  final Uint8List wrappedKey;

  const OpenedCloudSyncEnvelope({
    required this.plaintext,
    required this.wrappedKey,
  });
}

Uint8List sealCloudSyncEnvelope({
  required String bucket,
  required List<int> plaintext,
  required Uint8List dataKey,
  Uint8List? wrappedKey,
  Random? random,
}) {
  final limit = bucket == 'history'
      ? cloudSyncHistoryPlainLimitBytes
      : cloudSyncPlainLimitBytes;
  if (plaintext.length > limit) {
    throw CloudSyncCryptoException('同步内容超过单桶大小上限');
  }
  final compressed = _plaintextGzipEncoder.convert(plaintext);
  final usePlaintextGzip = compressed.length < plaintext.length;
  final bodyToEncrypt = usePlaintextGzip
      ? Uint8List.fromList(compressed)
      : Uint8List.fromList(plaintext);
  final flags = usePlaintextGzip ? cloudSyncEnvelopeFlagPlaintextGzip : 0;
  final nonce = cloudSyncRandomBytes(24, random: random);
  final sealed = aeadXChaCha20Poly1305Encrypt(
    key: dataKey,
    nonce: nonce,
    plaintext: bodyToEncrypt,
    aad: bucketAad(bucket),
  );
  final tag = sealed.sublist(sealed.length - 16);
  final ciphertext = sealed.sublist(0, sealed.length - 16);
  final wrap = wrappedKey ?? Uint8List(0);
  if (wrap.length > 0xffff) {
    throw CloudSyncCryptoException('数据密钥包裹过长');
  }
  final env = BytesBuilder(copy: false)
    ..add(utf8.encode('WNCS'))
    ..addByte(1)
    ..addByte(flags)
    ..addByte((wrap.length >> 8) & 0xff)
    ..addByte(wrap.length & 0xff)
    ..add(wrap)
    ..add(nonce)
    ..add(tag)
    ..add(ciphertext);
  return Uint8List.fromList(_envelopeGzipEncoder.convert(env.toBytes()));
}

OpenedCloudSyncEnvelope openCloudSyncEnvelope({
  required String bucket,
  required Uint8List gzipped,
  required Uint8List dataKey,
}) {
  final raw = _gunzip(gzipped);
  if (raw.length < 4 + 1 + 1 + 2 + 24 + 16 ||
      utf8.decode(raw.sublist(0, 4), allowMalformed: false) != 'WNCS' ||
      raw[4] != 1) {
    throw CloudSyncCryptoException('密文已被篡改或密钥不正确');
  }
  final flags = raw[5];
  if ((flags & ~cloudSyncEnvelopeFlagPlaintextGzip) != 0) {
    throw CloudSyncCryptoException('密文已被篡改或密钥不正确');
  }
  final wrapLen = (raw[6] << 8) | raw[7];
  final wrapStart = 8;
  final wrapEnd = wrapStart + wrapLen;
  if (wrapLen < 0 || wrapEnd + 24 + 16 > raw.length) {
    throw CloudSyncCryptoException('密文已被篡改或密钥不正确');
  }
  final wrappedKey = Uint8List.fromList(raw.sublist(wrapStart, wrapEnd));
  final nonce = Uint8List.fromList(raw.sublist(wrapEnd, wrapEnd + 24));
  final tagStart = wrapEnd + 24;
  final tag = raw.sublist(tagStart, tagStart + 16);
  final ciphertext = raw.sublist(tagStart + 16);
  final sealed = Uint8List(ciphertext.length + 16)
    ..setRange(0, ciphertext.length, ciphertext)
    ..setRange(ciphertext.length, ciphertext.length + 16, tag);
  final decrypted = aeadXChaCha20Poly1305Decrypt(
    key: dataKey,
    nonce: nonce,
    sealed: sealed,
    aad: bucketAad(bucket),
  );
  final plaintext = (flags & cloudSyncEnvelopeFlagPlaintextGzip) != 0
      ? _gunzip(decrypted)
      : decrypted;
  return OpenedCloudSyncEnvelope(plaintext: plaintext, wrappedKey: wrappedKey);
}

/// Reads the wrapped data key without decrypting the bucket. Used when a new
/// device has a recovery code but has not stored the wrap yet.
Uint8List peekCloudSyncWrappedKey(Uint8List gzipped) {
  try {
    final raw = _gunzip(gzipped);
    if (raw.length < 8 ||
        utf8.decode(raw.sublist(0, 4), allowMalformed: true) != 'WNCS') {
      return Uint8List(0);
    }
    final length = (raw[6] << 8) | raw[7];
    if (length <= 0 || 8 + length > raw.length) {
      return Uint8List(0);
    }
    return Uint8List.fromList(raw.sublist(8, 8 + length));
  } on CloudSyncCryptoException {
    return Uint8List(0);
  }
}

Uint8List _gunzip(Uint8List bytes) {
  try {
    final chunks = BytesBuilder(copy: false);
    final decoder = ZLibDecoder(gzip: true);
    final output = _BoundedByteSink(
      limit: _maxUncompressedBytes,
      builder: chunks,
    );
    final converter = decoder.startChunkedConversion(output);
    converter.add(bytes);
    converter.close();
    return chunks.toBytes();
  } on CloudSyncCryptoException {
    rethrow;
  } catch (_) {
    throw CloudSyncCryptoException('密文已被篡改或密钥不正确');
  }
}

class _BoundedByteSink implements Sink<List<int>> {
  _BoundedByteSink({required this.limit, required this.builder});

  final int limit;
  final BytesBuilder builder;
  int _total = 0;

  @override
  void add(List<int> data) {
    _total += data.length;
    if (_total > limit) {
      throw CloudSyncCryptoException('密文已被篡改或密钥不正确');
    }
    builder.add(data);
  }

  @override
  void close() {}
}
