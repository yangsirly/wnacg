import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Client-side authenticated encryption for cloud sync.
///
/// `package:crypto` in this app only provides hashes and HMAC. It does not
/// provide AES-GCM or ChaCha. This file implements IETF XChaCha20-Poly1305
/// (RFC 8439 ChaCha20-Poly1305, extended by the 192-bit nonce construction in
/// draft-irtf-cfrg-xchacha) so sync payloads can be sealed without a new
/// pubspec dependency.
///
/// The data key is random. A one-time recovery code is stretched with
/// HKDF-SHA256 and used only to wrap that data key. A wrong recovery code or
/// a flipped ciphertext byte fails the Poly1305 tag check and is rejected.
const int cloudSyncDataKeyLength = 32;

const String _wrapAadText = 'wnacg.cloud_sync.wrap.v1';
const String _pairAadText = 'wnacg.cloud_sync.pair.v1';

/// Crockford Base32 without I, L, O, U. Thirty-two symbols, five bits each.
const String cloudSyncRecoveryAlphabet = '0123456789ABCDEFGHJKMNPQRSTUVWXYZ';

final BigInt _polyP = (BigInt.one << 130) - BigInt.from(5);
final BigInt _two128 = BigInt.one << 128;

Uint8List cloudSyncRandomBytes(int length, {Random? random}) {
  final source = random ?? Random.secure();
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = source.nextInt(256);
  }
  return out;
}

Uint8List generateDataKey({Random? random}) {
  return cloudSyncRandomBytes(cloudSyncDataKeyLength, random: random);
}

/// Human-readable recovery code: `WNCG-XXXX-XXXX-...` (8 groups, 160 bits).
String generateRecoveryCode({Random? random}) {
  return formatRecoveryCode(
    cloudSyncRandomBytes(20, random: random),
  );
}

String formatRecoveryCode(Uint8List secret) {
  if (secret.length != 20) {
    throw CloudSyncCryptoException('恢复码原始长度不正确');
  }
  final chars = _encodeBase32(secret);
  final groups = <String>[];
  for (var i = 0; i < chars.length; i += 4) {
    groups.add(chars.substring(i, i + 4));
  }
  return 'WNCG-${groups.join('-')}';
}

/// Accepts spaces, dashes, lowercase, and Crockford confusables O/I/L.
Uint8List decodeRecoveryCode(String raw) {
  var text = raw.trim().toUpperCase().replaceAll(RegExp(r'[\s-]'), '');
  if (text.startsWith('WNCG')) {
    text = text.substring(4);
  }
  final mapped = StringBuffer();
  for (final unit in text.codeUnits) {
    final char = String.fromCharCode(unit);
    if (char == 'O') {
      mapped.write('0');
    } else if (char == 'I' || char == 'L') {
      mapped.write('1');
    } else {
      mapped.write(char);
    }
  }
  final normalized = mapped.toString();
  if (normalized.length != 32) {
    throw CloudSyncCryptoException('恢复码格式不正确');
  }
  for (final unit in normalized.codeUnits) {
    if (!cloudSyncRecoveryAlphabet.contains(String.fromCharCode(unit))) {
      throw CloudSyncCryptoException('恢复码格式不正确');
    }
  }
  final bytes = _decodeBase32(normalized);
  if (bytes.length != 20) {
    throw CloudSyncCryptoException('恢复码格式不正确');
  }
  return bytes;
}

Uint8List wrapDataKey({
  required Uint8List dataKey,
  required String recoveryCode,
  Random? random,
}) {
  _requireDataKey(dataKey);
  final wrappingKey = _recoveryWrappingKey(recoveryCode);
  // includeNonce stores the 24-byte nonce after the version byte.
  // XChaCha cannot unwrap a data key unless that nonce travels with it.
  final sealed = aeadXChaCha20Poly1305Encrypt(
    key: wrappingKey,
    nonce: cloudSyncRandomBytes(24, random: random),
    plaintext: dataKey,
    aad: Uint8List.fromList(utf8.encode(_wrapAadText)),
    includeNonce: true,
  );
  final out = Uint8List(1 + sealed.length);
  out[0] = 1;
  out.setRange(1, out.length, sealed);
  return out;
}

Uint8List unwrapDataKey({
  required Uint8List wrapped,
  required String recoveryCode,
}) {
  if (wrapped.length < 1 + 24 + 16 || wrapped[0] != 1) {
    throw CloudSyncCryptoException('数据密钥包裹已损坏');
  }
  try {
    final key = aeadXChaCha20Poly1305Decrypt(
      key: _recoveryWrappingKey(recoveryCode),
      nonce: wrapped.sublist(1, 25),
      sealed: wrapped.sublist(25),
      aad: Uint8List.fromList(utf8.encode(_wrapAadText)),
    );
    _requireDataKey(key);
    return key;
  } on CloudSyncCryptoException catch (error) {
    if (error.message == '恢复码格式不正确') {
      rethrow;
    }
    throw CloudSyncCryptoException('恢复码无法解开数据密钥');
  }
}

/// Iterations for PBKDF2-HMAC-SHA256 used to slow down offline guesses on
/// the short-lived 6-digit pairing blob.
const int cloudSyncPairPbkdf2Iterations = 100000;
const int cloudSyncPairSaltLength = 16;

/// Short-lived wrap used while a 6-digit pairing code is on screen.
/// The code is not a password; the blob is single-use, rides on
/// `POST /v1/pair` (which already requires a site session), and is hardened
/// with a per-wrap random salt and PBKDF2-HMAC-SHA256.
/// Layout: `version(2) | salt(16) | nonce(24) | ciphertext | tag(16)`.
Uint8List wrapDataKeyForPairCode({
  required Uint8List dataKey,
  required String code,
  Random? random,
}) {
  _requireDataKey(dataKey);
  final salt = cloudSyncRandomBytes(cloudSyncPairSaltLength, random: random);
  final sealed = aeadXChaCha20Poly1305Encrypt(
    key: _pairWrappingKey(code, salt),
    nonce: cloudSyncRandomBytes(24, random: random),
    plaintext: dataKey,
    aad: Uint8List.fromList(utf8.encode(_pairAadText)),
    includeNonce: true,
  );
  final out = Uint8List(1 + salt.length + sealed.length);
  out[0] = 2;
  out.setRange(1, 1 + salt.length, salt);
  out.setRange(1 + salt.length, out.length, sealed);
  return out;
}

Uint8List unwrapDataKeyForPairCode({
  required Uint8List wrapped,
  required String code,
}) {
  if (wrapped.length < 1 + cloudSyncPairSaltLength + 24 + 16 || wrapped[0] != 2) {
    throw CloudSyncCryptoException('配对数据已损坏');
  }
  final saltEnd = 1 + cloudSyncPairSaltLength;
  final salt = wrapped.sublist(1, saltEnd);
  final nonceEnd = saltEnd + 24;
  try {
    final key = aeadXChaCha20Poly1305Decrypt(
      key: _pairWrappingKey(code, salt),
      nonce: wrapped.sublist(saltEnd, nonceEnd),
      sealed: wrapped.sublist(nonceEnd),
      aad: Uint8List.fromList(utf8.encode(_pairAadText)),
    );
    _requireDataKey(key);
    return key;
  } on CloudSyncCryptoException catch (error) {
    if (error.message == '配对码必须是 6 位数字') {
      rethrow;
    }
    throw CloudSyncCryptoException('配对码无法解开数据密钥');
  }
}

Uint8List _recoveryWrappingKey(String recoveryCode) {
  return hkdfSha256(
    ikm: decodeRecoveryCode(recoveryCode),
    salt: utf8.encode('wnacg-cloud-sync-recovery-v1'),
    info: utf8.encode('data-key-wrap'),
  );
}

Uint8List _pairWrappingKey(String code, Uint8List salt) {
  final normalized = code.trim();
  if (!RegExp(r'^\d{6}$').hasMatch(normalized)) {
    throw CloudSyncCryptoException('配对码必须是 6 位数字');
  }
  final domainSalt = BytesBuilder(copy: false)
    ..add(utf8.encode('wnacg-cloud-sync-pair-v2:'))
    ..add(salt);
  return pbkdf2HmacSha256(
    password: utf8.encode(normalized),
    salt: domainSalt.toBytes(),
    iterations: cloudSyncPairPbkdf2Iterations,
    length: cloudSyncDataKeyLength,
  );
}

/// PBKDF2-HMAC-SHA256 (RFC 8018 / PKCS #5 v2.1). Built on [Hmac] from
/// `package:crypto`.
Uint8List pbkdf2HmacSha256({
  required List<int> password,
  required List<int> salt,
  required int iterations,
  int length = 32,
}) {
  if (iterations < 1 || length < 1) {
    throw CloudSyncCryptoException('PBKDF2 参数无效');
  }
  final hmac = Hmac(sha256, password);
  const hashLen = 32;
  final blockCount = (length + hashLen - 1) ~/ hashLen;
  final out = Uint8List(blockCount * hashLen);
  for (var blockIndex = 1; blockIndex <= blockCount; blockIndex++) {
    final init = Uint8List(salt.length + 4);
    init.setRange(0, salt.length, salt);
    init[salt.length] = (blockIndex >> 24) & 0xff;
    init[salt.length + 1] = (blockIndex >> 16) & 0xff;
    init[salt.length + 2] = (blockIndex >> 8) & 0xff;
    init[salt.length + 3] = blockIndex & 0xff;
    var u = Uint8List.fromList(hmac.convert(init).bytes);
    final t = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = Uint8List.fromList(hmac.convert(u).bytes);
      for (var j = 0; j < hashLen; j++) {
        t[j] ^= u[j];
      }
    }
    out.setRange((blockIndex - 1) * hashLen, blockIndex * hashLen, t);
  }
  return Uint8List.fromList(out.sublist(0, length));
}

/// HKDF-SHA256 (RFC 5869), 32-byte output. Built on [Hmac] from `package:crypto`.
Uint8List hkdfSha256({
  required List<int> ikm,
  required List<int> salt,
  required List<int> info,
  int length = 32,
}) {
  final effectiveSalt = salt.isEmpty ? Uint8List(32) : Uint8List.fromList(salt);
  final prk = Uint8List.fromList(Hmac(sha256, effectiveSalt).convert(ikm).bytes);
  final out = BytesBuilder(copy: false);
  var previous = Uint8List(0);
  var counter = 1;
  while (out.length < length) {
    final block = BytesBuilder(copy: false)
      ..add(previous)
      ..add(info)
      ..addByte(counter);
    previous = Uint8List.fromList(
      Hmac(sha256, prk).convert(block.toBytes()).bytes,
    );
    out.add(previous);
    counter++;
    if (counter > 255) {
      throw CloudSyncCryptoException('HKDF 长度超出范围');
    }
  }
  return Uint8List.fromList(out.toBytes().sublist(0, length));
}

/// Encrypts with a 12-byte nonce. Returns `ciphertext || tag`.
/// Exposed so tests can check the RFC 8439 vector directly.
Uint8List aeadChaCha20Poly1305Encrypt({
  required Uint8List key,
  required Uint8List nonce,
  required Uint8List plaintext,
  Uint8List? aad,
}) {
  _requireDataKey(key);
  if (nonce.length != 12) {
    throw CloudSyncCryptoException('ChaCha20-Poly1305 nonce 必须是 12 字节');
  }
  final polyKey = _chacha20Xor(key, 0, nonce, Uint8List(32));
  final ciphertext = _chacha20Xor(key, 1, nonce, plaintext);
  final tag = _poly1305(_macData(aad ?? Uint8List(0), ciphertext), polyKey);
  final out = Uint8List(ciphertext.length + 16);
  out.setRange(0, ciphertext.length, ciphertext);
  out.setRange(ciphertext.length, out.length, tag);
  return out;
}

Uint8List aeadChaCha20Poly1305Decrypt({
  required Uint8List key,
  required Uint8List nonce,
  required Uint8List sealed,
  Uint8List? aad,
}) {
  if (sealed.length < 16) {
    throw CloudSyncCryptoException('密文已被篡改或密钥不正确');
  }
  final ciphertext = sealed.sublist(0, sealed.length - 16);
  final tag = sealed.sublist(sealed.length - 16);
  final polyKey = _chacha20Xor(key, 0, nonce, Uint8List(32));
  final expected = _poly1305(
    _macData(aad ?? Uint8List(0), ciphertext),
    polyKey,
  );
  if (!_fixedEquals(tag, expected)) {
    throw CloudSyncCryptoException('密文已被篡改或密钥不正确');
  }
  return _chacha20Xor(key, 1, nonce, ciphertext);
}

/// Encrypts with a 24-byte nonce. Returns `nonce || ciphertext || tag`
/// when [includeNonce] is true, otherwise `ciphertext || tag` and the caller
/// stores the nonce itself.
Uint8List aeadXChaCha20Poly1305Encrypt({
  required Uint8List key,
  required Uint8List nonce,
  required Uint8List plaintext,
  Uint8List? aad,
  bool includeNonce = false,
}) {
  if (nonce.length != 24) {
    throw CloudSyncCryptoException('XChaCha20-Poly1305 nonce 必须是 24 字节');
  }
  final sealed = aeadChaCha20Poly1305Encrypt(
    key: _xchachaSubkey(key, nonce),
    nonce: _xchachaNonce(nonce),
    plaintext: plaintext,
    aad: aad,
  );
  if (!includeNonce) {
    return sealed;
  }
  final out = Uint8List(24 + sealed.length);
  out.setRange(0, 24, nonce);
  out.setRange(24, out.length, sealed);
  return out;
}

Uint8List aeadXChaCha20Poly1305Decrypt({
  required Uint8List key,
  required Uint8List nonce,
  required Uint8List sealed,
  Uint8List? aad,
}) {
  if (nonce.length != 24) {
    throw CloudSyncCryptoException('密文已被篡改或密钥不正确');
  }
  try {
    return aeadChaCha20Poly1305Decrypt(
      key: _xchachaSubkey(key, nonce),
      nonce: _xchachaNonce(nonce),
      sealed: sealed,
      aad: aad,
    );
  } on CloudSyncCryptoException {
    throw CloudSyncCryptoException('密文已被篡改或密钥不正确');
  }
}

Uint8List bucketAad(String bucket) {
  return Uint8List.fromList(utf8.encode('wnacg.cloud_sync.bucket.v1:$bucket'));
}

Uint8List _xchachaSubkey(Uint8List key, Uint8List nonce24) {
  return _hchacha20(key, nonce24.sublist(0, 16));
}

Uint8List _xchachaNonce(Uint8List nonce24) {
  final nonce12 = Uint8List(12);
  nonce12.setRange(4, 12, nonce24, 16);
  return nonce12;
}

Uint8List _hchacha20(Uint8List key, Uint8List nonce16) {
  final state = _stateWithNonceWords(key, nonce16);
  final working = List<int>.from(state);
  _rounds(working);
  final out = Uint8List(32);
  const words = <int>[0, 1, 2, 3, 12, 13, 14, 15];
  for (var i = 0; i < words.length; i++) {
    _writeU32(out, i * 4, working[words[i]]);
  }
  return out;
}

List<int> _stateWithNonceWords(Uint8List key, Uint8List nonce16) {
  final state = List<int>.filled(16, 0);
  state[0] = 0x61707865;
  state[1] = 0x3320646e;
  state[2] = 0x79622d32;
  state[3] = 0x6b206574;
  for (var i = 0; i < 8; i++) {
    state[4 + i] = _readU32(key, i * 4);
  }
  for (var i = 0; i < 4; i++) {
    state[12 + i] = _readU32(nonce16, i * 4);
  }
  return state;
}

List<int> _chachaState(Uint8List key, int counter, Uint8List nonce12) {
  final state = List<int>.filled(16, 0);
  state[0] = 0x61707865;
  state[1] = 0x3320646e;
  state[2] = 0x79622d32;
  state[3] = 0x6b206574;
  for (var i = 0; i < 8; i++) {
    state[4 + i] = _readU32(key, i * 4);
  }
  state[12] = counter & 0xffffffff;
  state[13] = _readU32(nonce12, 0);
  state[14] = _readU32(nonce12, 4);
  state[15] = _readU32(nonce12, 8);
  return state;
}

Uint8List _chacha20Block(Uint8List key, int counter, Uint8List nonce12) {
  final init = _chachaState(key, counter, nonce12);
  final working = List<int>.from(init);
  _rounds(working);
  final out = Uint8List(64);
  for (var i = 0; i < 16; i++) {
    _writeU32(out, i * 4, (working[i] + init[i]) & 0xffffffff);
  }
  return out;
}

void _rounds(List<int> state) {
  for (var i = 0; i < 10; i++) {
    _quarter(state, 0, 4, 8, 12);
    _quarter(state, 1, 5, 9, 13);
    _quarter(state, 2, 6, 10, 14);
    _quarter(state, 3, 7, 11, 15);
    _quarter(state, 0, 5, 10, 15);
    _quarter(state, 1, 6, 11, 12);
    _quarter(state, 2, 7, 8, 13);
    _quarter(state, 3, 4, 9, 14);
  }
}

void _quarter(List<int> s, int a, int b, int c, int d) {
  s[a] = (s[a] + s[b]) & 0xffffffff;
  s[d] = _rotl(s[d] ^ s[a], 16);
  s[c] = (s[c] + s[d]) & 0xffffffff;
  s[b] = _rotl(s[b] ^ s[c], 12);
  s[a] = (s[a] + s[b]) & 0xffffffff;
  s[d] = _rotl(s[d] ^ s[a], 8);
  s[c] = (s[c] + s[d]) & 0xffffffff;
  s[b] = _rotl(s[b] ^ s[c], 7);
}

int _rotl(int value, int bits) {
  final v = value & 0xffffffff;
  return ((v << bits) | (v >> (32 - bits))) & 0xffffffff;
}

Uint8List _chacha20Xor(
  Uint8List key,
  int counter,
  Uint8List nonce12,
  Uint8List input,
) {
  final out = Uint8List(input.length);
  var offset = 0;
  var blockCounter = counter & 0xffffffff;
  while (offset < input.length) {
    final block = _chacha20Block(key, blockCounter, nonce12);
    final n = input.length - offset < 64 ? input.length - offset : 64;
    for (var i = 0; i < n; i++) {
      out[offset + i] = input[offset + i] ^ block[i];
    }
    offset += n;
    blockCounter = (blockCounter + 1) & 0xffffffff;
  }
  return out;
}

Uint8List _macData(Uint8List aad, Uint8List ciphertext) {
  final out = BytesBuilder(copy: false);
  out.add(aad);
  out.add(Uint8List(_padLength(aad.length)));
  out.add(ciphertext);
  out.add(Uint8List(_padLength(ciphertext.length)));
  out.add(_le64(aad.length));
  out.add(_le64(ciphertext.length));
  return out.toBytes();
}

int _padLength(int length) => (16 - (length % 16)) % 16;

Uint8List _poly1305(Uint8List message, Uint8List key) {
  final rBytes = Uint8List.fromList(key.sublist(0, 16));
  rBytes[3] &= 15;
  rBytes[7] &= 15;
  rBytes[11] &= 15;
  rBytes[15] &= 15;
  rBytes[4] &= 252;
  rBytes[8] &= 252;
  rBytes[12] &= 252;
  final r = _leBigInt(rBytes);
  final s = _leBigInt(Uint8List.fromList(key.sublist(16, 32)));
  var acc = BigInt.zero;
  for (var offset = 0; offset < message.length; offset += 16) {
    final take = message.length - offset < 16 ? message.length - offset : 16;
    final block = Uint8List(take + 1);
    block.setRange(0, take, message, offset);
    block[take] = 1;
    acc = ((acc + _leBigInt(block)) * r) % _polyP;
  }
  acc = (acc + s) % _two128;
  return _bigIntToLe(acc, 16);
}

BigInt _leBigInt(Uint8List bytes) {
  var value = BigInt.zero;
  for (var i = bytes.length - 1; i >= 0; i--) {
    value = (value << 8) | BigInt.from(bytes[i]);
  }
  return value;
}

Uint8List _bigIntToLe(BigInt value, int length) {
  final out = Uint8List(length);
  var current = value;
  final mask = BigInt.from(0xff);
  for (var i = 0; i < length; i++) {
    out[i] = (current & mask).toInt();
    current = current >> 8;
  }
  return out;
}

Uint8List _le64(int value) {
  final out = Uint8List(8);
  var current = value;
  for (var i = 0; i < 8; i++) {
    out[i] = current & 0xff;
    current >>= 8;
  }
  return out;
}

int _readU32(Uint8List bytes, int offset) {
  return bytes[offset] |
      (bytes[offset + 1] << 8) |
      (bytes[offset + 2] << 16) |
      (bytes[offset + 3] << 24);
}

void _writeU32(Uint8List bytes, int offset, int value) {
  final v = value & 0xffffffff;
  bytes[offset] = v & 0xff;
  bytes[offset + 1] = (v >> 8) & 0xff;
  bytes[offset + 2] = (v >> 16) & 0xff;
  bytes[offset + 3] = (v >> 24) & 0xff;
}

bool _fixedEquals(Uint8List a, Uint8List b) {
  if (a.length != b.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

void _requireDataKey(Uint8List key) {
  if (key.length != cloudSyncDataKeyLength) {
    throw CloudSyncCryptoException('数据密钥长度不正确');
  }
}

String _encodeBase32(Uint8List bytes) {
  final out = StringBuffer();
  var buffer = 0;
  var bits = 0;
  for (final byte in bytes) {
    buffer = (buffer << 8) | byte;
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      out.write(cloudSyncRecoveryAlphabet[(buffer >> bits) & 31]);
    }
  }
  if (bits > 0) {
    out.write(cloudSyncRecoveryAlphabet[(buffer << (5 - bits)) & 31]);
  }
  return out.toString();
}

Uint8List _decodeBase32(String text) {
  final out = BytesBuilder(copy: false);
  var buffer = 0;
  var bits = 0;
  for (final unit in text.codeUnits) {
    final index = cloudSyncRecoveryAlphabet.indexOf(String.fromCharCode(unit));
    buffer = (buffer << 5) | index;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.addByte((buffer >> bits) & 0xff);
    }
  }
  return out.toBytes();
}

class CloudSyncCryptoException implements Exception {
  final String message;

  const CloudSyncCryptoException(this.message);

  @override
  String toString() => message;
}
