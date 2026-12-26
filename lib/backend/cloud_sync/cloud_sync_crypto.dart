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
const String _wrapPassphraseAadText = 'wnacg.cloud_sync.wrap.passphrase.v3';
const String _pairAadText = 'wnacg.cloud_sync.pair.v1';

const int cloudSyncPassphraseMinLength = 8;
const int cloudSyncPassphrasePbkdf2Iterations = 100000;
const int cloudSyncPassphraseSaltLength = 16;

/// Crockford Base32 without I, L, O, U. Thirty-two symbols, five bits each.
const String cloudSyncRecoveryAlphabet = '0123456789ABCDEFGHJKMNPQRSTUVWXYZ';

final Uint8List _emptyBytes = Uint8List(0);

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
  return formatRecoveryCode(cloudSyncRandomBytes(20, random: random));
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

/// Returns true when [raw] matches the canonical generated `WNCG-XXXX-...`
/// Base32 recovery code format (case-, space-, and dash-insensitive).
bool isFormattedRecoveryCode(String raw) {
  try {
    decodeRecoveryCode(raw);
    return true;
  } on CloudSyncCryptoException {
    return false;
  }
}

Uint8List wrapDataKey({
  required Uint8List dataKey,
  required String recoveryCode,
  Random? random,
}) {
  _requireDataKey(dataKey);
  final trimmed = recoveryCode.trim();
  if (isFormattedRecoveryCode(trimmed)) {
    final wrappingKey = _recoveryWrappingKey(trimmed);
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
  return wrapDataKeyForPassphrase(
    dataKey: dataKey,
    passphrase: trimmed,
    random: random,
  );
}

/// Wraps [dataKey] using a user-chosen custom passphrase hardened with a
/// per-wrap random 16-byte salt and PBKDF2-HMAC-SHA256.
/// Layout: `version(3) | salt(16) | nonce(24) | ciphertext | tag(16)`.
Uint8List wrapDataKeyForPassphrase({
  required Uint8List dataKey,
  required String passphrase,
  Random? random,
}) {
  _requireDataKey(dataKey);
  final normalized = passphrase.trim();
  if (normalized.runes.length < cloudSyncPassphraseMinLength) {
    throw const CloudSyncCryptoException('自定义口令至少需要 $cloudSyncPassphraseMinLength 位');
  }
  final salt = cloudSyncRandomBytes(
    cloudSyncPassphraseSaltLength,
    random: random,
  );
  final sealed = aeadXChaCha20Poly1305Encrypt(
    key: _passphraseWrappingKey(normalized, salt),
    nonce: cloudSyncRandomBytes(24, random: random),
    plaintext: dataKey,
    aad: Uint8List.fromList(utf8.encode(_wrapPassphraseAadText)),
    includeNonce: true,
  );
  final out = Uint8List(1 + salt.length + sealed.length);
  out[0] = 3;
  out.setRange(1, 1 + salt.length, salt);
  out.setRange(1 + salt.length, out.length, sealed);
  return out;
}

Uint8List unwrapDataKey({
  required Uint8List wrapped,
  required String recoveryCode,
}) {
  if (wrapped.isEmpty) {
    throw CloudSyncCryptoException('数据密钥包裹已损坏');
  }
  final trimmed = recoveryCode.trim();
  if (wrapped[0] == 3) {
    final saltEnd = 1 + cloudSyncPassphraseSaltLength;
    final nonceEnd = saltEnd + 24;
    if (wrapped.length < nonceEnd + 16) {
      throw CloudSyncCryptoException('数据密钥包裹已损坏');
    }
    if (trimmed.isEmpty) {
      throw CloudSyncCryptoException('请输入恢复码或自定义口令');
    }
    final salt = wrapped.sublist(1, saltEnd);
    try {
      final key = aeadXChaCha20Poly1305Decrypt(
        key: _passphraseWrappingKey(trimmed, salt),
        nonce: wrapped.sublist(saltEnd, nonceEnd),
        sealed: wrapped.sublist(nonceEnd),
        aad: Uint8List.fromList(utf8.encode(_wrapPassphraseAadText)),
      );
      _requireDataKey(key);
      return key;
    } on CloudSyncCryptoException {
      throw CloudSyncCryptoException('口令不正确或数据密钥包裹已损坏');
    }
  }
  if (wrapped.length < 1 + 24 + 16 || wrapped[0] != 1) {
    throw CloudSyncCryptoException('数据密钥包裹已损坏');
  }
  try {
    final key = aeadXChaCha20Poly1305Decrypt(
      key: _recoveryWrappingKey(trimmed),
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
  if (wrapped.length < 1 + cloudSyncPairSaltLength + 24 + 16 ||
      wrapped[0] != 2) {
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

Uint8List _passphraseWrappingKey(String passphrase, Uint8List salt) {
  final domainSalt = BytesBuilder(copy: false)
    ..add(utf8.encode('wnacg-cloud-sync-passphrase-v3:'))
    ..add(salt);
  return pbkdf2HmacSha256(
    password: utf8.encode(passphrase),
    salt: domainSalt.toBytes(),
    iterations: cloudSyncPassphrasePbkdf2Iterations,
    length: cloudSyncDataKeyLength,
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
  final prk = Uint8List.fromList(
    Hmac(sha256, effectiveSalt).convert(ikm).bytes,
  );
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
  final base = _chachaBaseState(key, 0, nonce);
  final block = Uint8List(64);
  _chacha20BlockInto(base, block);
  final polyKey = Uint8List.fromList(Uint8List.sublistView(block, 0, 32));

  final out = Uint8List(plaintext.length + 16);
  base[12] = 1;
  _chacha20XorInto(base, block, plaintext, out);
  final ciphertextView = Uint8List.sublistView(out, 0, plaintext.length);
  _poly1305AeadTagInto(
    aad ?? _emptyBytes,
    ciphertextView,
    polyKey,
    out,
    plaintext.length,
  );
  return out;
}

Uint8List aeadChaCha20Poly1305Decrypt({
  required Uint8List key,
  required Uint8List nonce,
  required Uint8List sealed,
  Uint8List? aad,
}) {
  _requireDataKey(key);
  if (nonce.length != 12) {
    throw CloudSyncCryptoException('ChaCha20-Poly1305 nonce 必须是 12 字节');
  }
  if (sealed.length < 16) {
    throw CloudSyncCryptoException('密文已被篡改或密钥不正确');
  }
  final ciphertextLength = sealed.length - 16;
  final ciphertext = Uint8List.sublistView(sealed, 0, ciphertextLength);
  final tag = Uint8List.sublistView(sealed, ciphertextLength);

  final base = _chachaBaseState(key, 0, nonce);
  final block = Uint8List(64);
  _chacha20BlockInto(base, block);
  final polyKey = Uint8List.sublistView(block, 0, 32);

  final expected = Uint8List(16);
  _poly1305AeadTagInto(aad ?? _emptyBytes, ciphertext, polyKey, expected, 0);
  if (!_fixedEquals(tag, expected)) {
    throw CloudSyncCryptoException('密文已被篡改或密钥不正确');
  }
  final plaintext = Uint8List(ciphertextLength);
  base[12] = 1;
  _chacha20XorInto(base, block, ciphertext, plaintext);
  return plaintext;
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
  return _hchacha20(key, Uint8List.sublistView(nonce24, 0, 16));
}

Uint8List _xchachaNonce(Uint8List nonce24) {
  final nonce12 = Uint8List(12);
  nonce12.setRange(4, 12, nonce24, 16);
  return nonce12;
}

Uint8List _hchacha20(Uint8List key, Uint8List nonce16) {
  final working = Uint32List(16);
  working[0] = 0x61707865;
  working[1] = 0x3320646e;
  working[2] = 0x79622d32;
  working[3] = 0x6b206574;
  for (var i = 0; i < 8; i++) {
    working[4 + i] = _readU32(key, i * 4);
  }
  for (var i = 0; i < 4; i++) {
    working[12 + i] = _readU32(nonce16, i * 4);
  }
  _chachaRounds(working);
  final out = Uint8List(32);
  _writeU32(out, 0, working[0]);
  _writeU32(out, 4, working[1]);
  _writeU32(out, 8, working[2]);
  _writeU32(out, 12, working[3]);
  _writeU32(out, 16, working[12]);
  _writeU32(out, 20, working[13]);
  _writeU32(out, 24, working[14]);
  _writeU32(out, 28, working[15]);
  return out;
}

Uint32List _chachaBaseState(Uint8List key, int counter, Uint8List nonce12) {
  final state = Uint32List(16);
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

void _chachaRounds(Uint32List s) {
  var x0 = s[0];
  var x1 = s[1];
  var x2 = s[2];
  var x3 = s[3];
  var x4 = s[4];
  var x5 = s[5];
  var x6 = s[6];
  var x7 = s[7];
  var x8 = s[8];
  var x9 = s[9];
  var x10 = s[10];
  var x11 = s[11];
  var x12 = s[12];
  var x13 = s[13];
  var x14 = s[14];
  var x15 = s[15];

  for (var i = 0; i < 10; i++) {
    // Column rounds
    x0 = (x0 + x4) & 0xffffffff;
    x12 ^= x0;
    x12 = ((x12 << 16) | (x12 >> 16)) & 0xffffffff;
    x8 = (x8 + x12) & 0xffffffff;
    x4 ^= x8;
    x4 = ((x4 << 12) | (x4 >> 20)) & 0xffffffff;
    x0 = (x0 + x4) & 0xffffffff;
    x12 ^= x0;
    x12 = ((x12 << 8) | (x12 >> 24)) & 0xffffffff;
    x8 = (x8 + x12) & 0xffffffff;
    x4 ^= x8;
    x4 = ((x4 << 7) | (x4 >> 25)) & 0xffffffff;

    x1 = (x1 + x5) & 0xffffffff;
    x13 ^= x1;
    x13 = ((x13 << 16) | (x13 >> 16)) & 0xffffffff;
    x9 = (x9 + x13) & 0xffffffff;
    x5 ^= x9;
    x5 = ((x5 << 12) | (x5 >> 20)) & 0xffffffff;
    x1 = (x1 + x5) & 0xffffffff;
    x13 ^= x1;
    x13 = ((x13 << 8) | (x13 >> 24)) & 0xffffffff;
    x9 = (x9 + x13) & 0xffffffff;
    x5 ^= x9;
    x5 = ((x5 << 7) | (x5 >> 25)) & 0xffffffff;

    x2 = (x2 + x6) & 0xffffffff;
    x14 ^= x2;
    x14 = ((x14 << 16) | (x14 >> 16)) & 0xffffffff;
    x10 = (x10 + x14) & 0xffffffff;
    x6 ^= x10;
    x6 = ((x6 << 12) | (x6 >> 20)) & 0xffffffff;
    x2 = (x2 + x6) & 0xffffffff;
    x14 ^= x2;
    x14 = ((x14 << 8) | (x14 >> 24)) & 0xffffffff;
    x10 = (x10 + x14) & 0xffffffff;
    x6 ^= x10;
    x6 = ((x6 << 7) | (x6 >> 25)) & 0xffffffff;

    x3 = (x3 + x7) & 0xffffffff;
    x15 ^= x3;
    x15 = ((x15 << 16) | (x15 >> 16)) & 0xffffffff;
    x11 = (x11 + x15) & 0xffffffff;
    x7 ^= x11;
    x7 = ((x7 << 12) | (x7 >> 20)) & 0xffffffff;
    x3 = (x3 + x7) & 0xffffffff;
    x15 ^= x3;
    x15 = ((x15 << 8) | (x15 >> 24)) & 0xffffffff;
    x11 = (x11 + x15) & 0xffffffff;
    x7 ^= x11;
    x7 = ((x7 << 7) | (x7 >> 25)) & 0xffffffff;

    // Diagonal rounds
    x0 = (x0 + x5) & 0xffffffff;
    x15 ^= x0;
    x15 = ((x15 << 16) | (x15 >> 16)) & 0xffffffff;
    x10 = (x10 + x15) & 0xffffffff;
    x5 ^= x10;
    x5 = ((x5 << 12) | (x5 >> 20)) & 0xffffffff;
    x0 = (x0 + x5) & 0xffffffff;
    x15 ^= x0;
    x15 = ((x15 << 8) | (x15 >> 24)) & 0xffffffff;
    x10 = (x10 + x15) & 0xffffffff;
    x5 ^= x10;
    x5 = ((x5 << 7) | (x5 >> 25)) & 0xffffffff;

    x1 = (x1 + x6) & 0xffffffff;
    x12 ^= x1;
    x12 = ((x12 << 16) | (x12 >> 16)) & 0xffffffff;
    x11 = (x11 + x12) & 0xffffffff;
    x6 ^= x11;
    x6 = ((x6 << 12) | (x6 >> 20)) & 0xffffffff;
    x1 = (x1 + x6) & 0xffffffff;
    x12 ^= x1;
    x12 = ((x12 << 8) | (x12 >> 24)) & 0xffffffff;
    x11 = (x11 + x12) & 0xffffffff;
    x6 ^= x11;
    x6 = ((x6 << 7) | (x6 >> 25)) & 0xffffffff;

    x2 = (x2 + x7) & 0xffffffff;
    x13 ^= x2;
    x13 = ((x13 << 16) | (x13 >> 16)) & 0xffffffff;
    x8 = (x8 + x13) & 0xffffffff;
    x7 ^= x8;
    x7 = ((x7 << 12) | (x7 >> 20)) & 0xffffffff;
    x2 = (x2 + x7) & 0xffffffff;
    x13 ^= x2;
    x13 = ((x13 << 8) | (x13 >> 24)) & 0xffffffff;
    x8 = (x8 + x13) & 0xffffffff;
    x7 ^= x8;
    x7 = ((x7 << 7) | (x7 >> 25)) & 0xffffffff;

    x3 = (x3 + x4) & 0xffffffff;
    x14 ^= x3;
    x14 = ((x14 << 16) | (x14 >> 16)) & 0xffffffff;
    x9 = (x9 + x14) & 0xffffffff;
    x4 ^= x9;
    x4 = ((x4 << 12) | (x4 >> 20)) & 0xffffffff;
    x3 = (x3 + x4) & 0xffffffff;
    x14 ^= x3;
    x14 = ((x14 << 8) | (x14 >> 24)) & 0xffffffff;
    x9 = (x9 + x14) & 0xffffffff;
    x4 ^= x9;
    x4 = ((x4 << 7) | (x4 >> 25)) & 0xffffffff;
  }

  s[0] = x0;
  s[1] = x1;
  s[2] = x2;
  s[3] = x3;
  s[4] = x4;
  s[5] = x5;
  s[6] = x6;
  s[7] = x7;
  s[8] = x8;
  s[9] = x9;
  s[10] = x10;
  s[11] = x11;
  s[12] = x12;
  s[13] = x13;
  s[14] = x14;
  s[15] = x15;
}

void _chacha20BlockInto(Uint32List base, Uint8List out) {
  final b0 = base[0];
  final b1 = base[1];
  final b2 = base[2];
  final b3 = base[3];
  final b4 = base[4];
  final b5 = base[5];
  final b6 = base[6];
  final b7 = base[7];
  final b8 = base[8];
  final b9 = base[9];
  final b10 = base[10];
  final b11 = base[11];
  final b12 = base[12];
  final b13 = base[13];
  final b14 = base[14];
  final b15 = base[15];

  var x0 = b0;
  var x1 = b1;
  var x2 = b2;
  var x3 = b3;
  var x4 = b4;
  var x5 = b5;
  var x6 = b6;
  var x7 = b7;
  var x8 = b8;
  var x9 = b9;
  var x10 = b10;
  var x11 = b11;
  var x12 = b12;
  var x13 = b13;
  var x14 = b14;
  var x15 = b15;

  for (var i = 0; i < 10; i++) {
    // Column rounds
    x0 = (x0 + x4) & 0xffffffff;
    x12 ^= x0;
    x12 = ((x12 << 16) | (x12 >> 16)) & 0xffffffff;
    x8 = (x8 + x12) & 0xffffffff;
    x4 ^= x8;
    x4 = ((x4 << 12) | (x4 >> 20)) & 0xffffffff;
    x0 = (x0 + x4) & 0xffffffff;
    x12 ^= x0;
    x12 = ((x12 << 8) | (x12 >> 24)) & 0xffffffff;
    x8 = (x8 + x12) & 0xffffffff;
    x4 ^= x8;
    x4 = ((x4 << 7) | (x4 >> 25)) & 0xffffffff;

    x1 = (x1 + x5) & 0xffffffff;
    x13 ^= x1;
    x13 = ((x13 << 16) | (x13 >> 16)) & 0xffffffff;
    x9 = (x9 + x13) & 0xffffffff;
    x5 ^= x9;
    x5 = ((x5 << 12) | (x5 >> 20)) & 0xffffffff;
    x1 = (x1 + x5) & 0xffffffff;
    x13 ^= x1;
    x13 = ((x13 << 8) | (x13 >> 24)) & 0xffffffff;
    x9 = (x9 + x13) & 0xffffffff;
    x5 ^= x9;
    x5 = ((x5 << 7) | (x5 >> 25)) & 0xffffffff;

    x2 = (x2 + x6) & 0xffffffff;
    x14 ^= x2;
    x14 = ((x14 << 16) | (x14 >> 16)) & 0xffffffff;
    x10 = (x10 + x14) & 0xffffffff;
    x6 ^= x10;
    x6 = ((x6 << 12) | (x6 >> 20)) & 0xffffffff;
    x2 = (x2 + x6) & 0xffffffff;
    x14 ^= x2;
    x14 = ((x14 << 8) | (x14 >> 24)) & 0xffffffff;
    x10 = (x10 + x14) & 0xffffffff;
    x6 ^= x10;
    x6 = ((x6 << 7) | (x6 >> 25)) & 0xffffffff;

    x3 = (x3 + x7) & 0xffffffff;
    x15 ^= x3;
    x15 = ((x15 << 16) | (x15 >> 16)) & 0xffffffff;
    x11 = (x11 + x15) & 0xffffffff;
    x7 ^= x11;
    x7 = ((x7 << 12) | (x7 >> 20)) & 0xffffffff;
    x3 = (x3 + x7) & 0xffffffff;
    x15 ^= x3;
    x15 = ((x15 << 8) | (x15 >> 24)) & 0xffffffff;
    x11 = (x11 + x15) & 0xffffffff;
    x7 ^= x11;
    x7 = ((x7 << 7) | (x7 >> 25)) & 0xffffffff;

    // Diagonal rounds
    x0 = (x0 + x5) & 0xffffffff;
    x15 ^= x0;
    x15 = ((x15 << 16) | (x15 >> 16)) & 0xffffffff;
    x10 = (x10 + x15) & 0xffffffff;
    x5 ^= x10;
    x5 = ((x5 << 12) | (x5 >> 20)) & 0xffffffff;
    x0 = (x0 + x5) & 0xffffffff;
    x15 ^= x0;
    x15 = ((x15 << 8) | (x15 >> 24)) & 0xffffffff;
    x10 = (x10 + x15) & 0xffffffff;
    x5 ^= x10;
    x5 = ((x5 << 7) | (x5 >> 25)) & 0xffffffff;

    x1 = (x1 + x6) & 0xffffffff;
    x12 ^= x1;
    x12 = ((x12 << 16) | (x12 >> 16)) & 0xffffffff;
    x11 = (x11 + x12) & 0xffffffff;
    x6 ^= x11;
    x6 = ((x6 << 12) | (x6 >> 20)) & 0xffffffff;
    x1 = (x1 + x6) & 0xffffffff;
    x12 ^= x1;
    x12 = ((x12 << 8) | (x12 >> 24)) & 0xffffffff;
    x11 = (x11 + x12) & 0xffffffff;
    x6 ^= x11;
    x6 = ((x6 << 7) | (x6 >> 25)) & 0xffffffff;

    x2 = (x2 + x7) & 0xffffffff;
    x13 ^= x2;
    x13 = ((x13 << 16) | (x13 >> 16)) & 0xffffffff;
    x8 = (x8 + x13) & 0xffffffff;
    x7 ^= x8;
    x7 = ((x7 << 12) | (x7 >> 20)) & 0xffffffff;
    x2 = (x2 + x7) & 0xffffffff;
    x13 ^= x2;
    x13 = ((x13 << 8) | (x13 >> 24)) & 0xffffffff;
    x8 = (x8 + x13) & 0xffffffff;
    x7 ^= x8;
    x7 = ((x7 << 7) | (x7 >> 25)) & 0xffffffff;

    x3 = (x3 + x4) & 0xffffffff;
    x14 ^= x3;
    x14 = ((x14 << 16) | (x14 >> 16)) & 0xffffffff;
    x9 = (x9 + x14) & 0xffffffff;
    x4 ^= x9;
    x4 = ((x4 << 12) | (x4 >> 20)) & 0xffffffff;
    x3 = (x3 + x4) & 0xffffffff;
    x14 ^= x3;
    x14 = ((x14 << 8) | (x14 >> 24)) & 0xffffffff;
    x9 = (x9 + x14) & 0xffffffff;
    x4 ^= x9;
    x4 = ((x4 << 7) | (x4 >> 25)) & 0xffffffff;
  }

  _writeU32(out, 0, (x0 + b0) & 0xffffffff);
  _writeU32(out, 4, (x1 + b1) & 0xffffffff);
  _writeU32(out, 8, (x2 + b2) & 0xffffffff);
  _writeU32(out, 12, (x3 + b3) & 0xffffffff);
  _writeU32(out, 16, (x4 + b4) & 0xffffffff);
  _writeU32(out, 20, (x5 + b5) & 0xffffffff);
  _writeU32(out, 24, (x6 + b6) & 0xffffffff);
  _writeU32(out, 28, (x7 + b7) & 0xffffffff);
  _writeU32(out, 32, (x8 + b8) & 0xffffffff);
  _writeU32(out, 36, (x9 + b9) & 0xffffffff);
  _writeU32(out, 40, (x10 + b10) & 0xffffffff);
  _writeU32(out, 44, (x11 + b11) & 0xffffffff);
  _writeU32(out, 48, (x12 + b12) & 0xffffffff);
  _writeU32(out, 52, (x13 + b13) & 0xffffffff);
  _writeU32(out, 56, (x14 + b14) & 0xffffffff);
  _writeU32(out, 60, (x15 + b15) & 0xffffffff);
}

void _chacha20XorInto(
  Uint32List base,
  Uint8List block,
  Uint8List input,
  Uint8List out,
) {
  final length = input.length;
  var offset = 0;
  var blockCounter = base[12];
  final b0 = base[0];
  final b1 = base[1];
  final b2 = base[2];
  final b3 = base[3];
  final b4 = base[4];
  final b5 = base[5];
  final b6 = base[6];
  final b7 = base[7];
  final b8 = base[8];
  final b9 = base[9];
  final b10 = base[10];
  final b11 = base[11];
  final b13 = base[13];
  final b14 = base[14];
  final b15 = base[15];

  while (offset + 64 <= length) {
    final b12 = blockCounter;
    var x0 = b0;
    var x1 = b1;
    var x2 = b2;
    var x3 = b3;
    var x4 = b4;
    var x5 = b5;
    var x6 = b6;
    var x7 = b7;
    var x8 = b8;
    var x9 = b9;
    var x10 = b10;
    var x11 = b11;
    var x12 = b12;
    var x13 = b13;
    var x14 = b14;
    var x15 = b15;

    for (var i = 0; i < 10; i++) {
      x0 = (x0 + x4) & 0xffffffff;
      x12 ^= x0;
      x12 = ((x12 << 16) | (x12 >> 16)) & 0xffffffff;
      x8 = (x8 + x12) & 0xffffffff;
      x4 ^= x8;
      x4 = ((x4 << 12) | (x4 >> 20)) & 0xffffffff;
      x0 = (x0 + x4) & 0xffffffff;
      x12 ^= x0;
      x12 = ((x12 << 8) | (x12 >> 24)) & 0xffffffff;
      x8 = (x8 + x12) & 0xffffffff;
      x4 ^= x8;
      x4 = ((x4 << 7) | (x4 >> 25)) & 0xffffffff;

      x1 = (x1 + x5) & 0xffffffff;
      x13 ^= x1;
      x13 = ((x13 << 16) | (x13 >> 16)) & 0xffffffff;
      x9 = (x9 + x13) & 0xffffffff;
      x5 ^= x9;
      x5 = ((x5 << 12) | (x5 >> 20)) & 0xffffffff;
      x1 = (x1 + x5) & 0xffffffff;
      x13 ^= x1;
      x13 = ((x13 << 8) | (x13 >> 24)) & 0xffffffff;
      x9 = (x9 + x13) & 0xffffffff;
      x5 ^= x9;
      x5 = ((x5 << 7) | (x5 >> 25)) & 0xffffffff;

      x2 = (x2 + x6) & 0xffffffff;
      x14 ^= x2;
      x14 = ((x14 << 16) | (x14 >> 16)) & 0xffffffff;
      x10 = (x10 + x14) & 0xffffffff;
      x6 ^= x10;
      x6 = ((x6 << 12) | (x6 >> 20)) & 0xffffffff;
      x2 = (x2 + x6) & 0xffffffff;
      x14 ^= x2;
      x14 = ((x14 << 8) | (x14 >> 24)) & 0xffffffff;
      x10 = (x10 + x14) & 0xffffffff;
      x6 ^= x10;
      x6 = ((x6 << 7) | (x6 >> 25)) & 0xffffffff;

      x3 = (x3 + x7) & 0xffffffff;
      x15 ^= x3;
      x15 = ((x15 << 16) | (x15 >> 16)) & 0xffffffff;
      x11 = (x11 + x15) & 0xffffffff;
      x7 ^= x11;
      x7 = ((x7 << 12) | (x7 >> 20)) & 0xffffffff;
      x3 = (x3 + x7) & 0xffffffff;
      x15 ^= x3;
      x15 = ((x15 << 8) | (x15 >> 24)) & 0xffffffff;
      x11 = (x11 + x15) & 0xffffffff;
      x7 ^= x11;
      x7 = ((x7 << 7) | (x7 >> 25)) & 0xffffffff;

      x0 = (x0 + x5) & 0xffffffff;
      x15 ^= x0;
      x15 = ((x15 << 16) | (x15 >> 16)) & 0xffffffff;
      x10 = (x10 + x15) & 0xffffffff;
      x5 ^= x10;
      x5 = ((x5 << 12) | (x5 >> 20)) & 0xffffffff;
      x0 = (x0 + x5) & 0xffffffff;
      x15 ^= x0;
      x15 = ((x15 << 8) | (x15 >> 24)) & 0xffffffff;
      x10 = (x10 + x15) & 0xffffffff;
      x5 ^= x10;
      x5 = ((x5 << 7) | (x5 >> 25)) & 0xffffffff;

      x1 = (x1 + x6) & 0xffffffff;
      x12 ^= x1;
      x12 = ((x12 << 16) | (x12 >> 16)) & 0xffffffff;
      x11 = (x11 + x12) & 0xffffffff;
      x6 ^= x11;
      x6 = ((x6 << 12) | (x6 >> 20)) & 0xffffffff;
      x1 = (x1 + x6) & 0xffffffff;
      x12 ^= x1;
      x12 = ((x12 << 8) | (x12 >> 24)) & 0xffffffff;
      x11 = (x11 + x12) & 0xffffffff;
      x6 ^= x11;
      x6 = ((x6 << 7) | (x6 >> 25)) & 0xffffffff;

      x2 = (x2 + x7) & 0xffffffff;
      x13 ^= x2;
      x13 = ((x13 << 16) | (x13 >> 16)) & 0xffffffff;
      x8 = (x8 + x13) & 0xffffffff;
      x7 ^= x8;
      x7 = ((x7 << 12) | (x7 >> 20)) & 0xffffffff;
      x2 = (x2 + x7) & 0xffffffff;
      x13 ^= x2;
      x13 = ((x13 << 8) | (x13 >> 24)) & 0xffffffff;
      x8 = (x8 + x13) & 0xffffffff;
      x7 ^= x8;
      x7 = ((x7 << 7) | (x7 >> 25)) & 0xffffffff;

      x3 = (x3 + x4) & 0xffffffff;
      x14 ^= x3;
      x14 = ((x14 << 16) | (x14 >> 16)) & 0xffffffff;
      x9 = (x9 + x14) & 0xffffffff;
      x4 ^= x9;
      x4 = ((x4 << 12) | (x4 >> 20)) & 0xffffffff;
      x3 = (x3 + x4) & 0xffffffff;
      x14 ^= x3;
      x14 = ((x14 << 8) | (x14 >> 24)) & 0xffffffff;
      x9 = (x9 + x14) & 0xffffffff;
      x4 ^= x9;
      x4 = ((x4 << 7) | (x4 >> 25)) & 0xffffffff;
    }

    _xorU32(input, out, offset, (x0 + b0) & 0xffffffff);
    _xorU32(input, out, offset + 4, (x1 + b1) & 0xffffffff);
    _xorU32(input, out, offset + 8, (x2 + b2) & 0xffffffff);
    _xorU32(input, out, offset + 12, (x3 + b3) & 0xffffffff);
    _xorU32(input, out, offset + 16, (x4 + b4) & 0xffffffff);
    _xorU32(input, out, offset + 20, (x5 + b5) & 0xffffffff);
    _xorU32(input, out, offset + 24, (x6 + b6) & 0xffffffff);
    _xorU32(input, out, offset + 28, (x7 + b7) & 0xffffffff);
    _xorU32(input, out, offset + 32, (x8 + b8) & 0xffffffff);
    _xorU32(input, out, offset + 36, (x9 + b9) & 0xffffffff);
    _xorU32(input, out, offset + 40, (x10 + b10) & 0xffffffff);
    _xorU32(input, out, offset + 44, (x11 + b11) & 0xffffffff);
    _xorU32(input, out, offset + 48, (x12 + b12) & 0xffffffff);
    _xorU32(input, out, offset + 52, (x13 + b13) & 0xffffffff);
    _xorU32(input, out, offset + 56, (x14 + b14) & 0xffffffff);
    _xorU32(input, out, offset + 60, (x15 + b15) & 0xffffffff);

    offset += 64;
    blockCounter = (blockCounter + 1) & 0xffffffff;
  }
  if (offset < length) {
    base[12] = blockCounter;
    _chacha20BlockInto(base, block);
    final remaining = length - offset;
    for (var i = 0; i < remaining; i++) {
      out[offset + i] = input[offset + i] ^ block[i];
    }
  }
}

void _xorU32(Uint8List input, Uint8List out, int offset, int word) {
  out[offset] = input[offset] ^ (word & 0xff);
  out[offset + 1] = input[offset + 1] ^ ((word >> 8) & 0xff);
  out[offset + 2] = input[offset + 2] ^ ((word >> 16) & 0xff);
  out[offset + 3] = input[offset + 3] ^ ((word >> 24) & 0xff);
}

/// Computes a 16-byte Poly1305 authenticator using 26-bit limb arithmetic.
/// Exposed so tests can verify RFC 8439 and carry-edge vectors directly.
Uint8List poly1305Mac(Uint8List message, Uint8List key) {
  final state = _Poly1305State(key);
  final fullLength = message.length & ~15;
  for (var offset = 0; offset < fullLength; offset += 16) {
    state.processBlock(message, offset, 1 << 24);
  }
  final remaining = message.length - fullLength;
  if (remaining > 0) {
    final tail = Uint8List(16);
    for (var i = 0; i < remaining; i++) {
      tail[i] = message[fullLength + i];
    }
    tail[remaining] = 1;
    state.processBlock(tail, 0, 0);
  }
  final tag = Uint8List(16);
  state.finishInto(tag, 0);
  return tag;
}

void _poly1305AeadTagInto(
  Uint8List aad,
  Uint8List ciphertext,
  Uint8List polyKey,
  Uint8List out,
  int outOffset,
) {
  final state = _Poly1305State(polyKey);
  final tail = Uint8List(16);
  state.updatePadded(aad, tail);
  state.updatePadded(ciphertext, tail);
  _writeU64Le(tail, 0, aad.length);
  _writeU64Le(tail, 8, ciphertext.length);
  state.processBlock(tail, 0, 1 << 24);
  state.finishInto(out, outOffset);
}

class _Poly1305State {
  _Poly1305State(Uint8List key) {
    final t0 = _readU32(key, 0);
    final t1 = _readU32(key, 4);
    final t2 = _readU32(key, 8);
    final t3 = _readU32(key, 12);

    _r0 = t0 & 0x3ffffff;
    _r1 = ((t0 >> 26) | (t1 << 6)) & 0x3ffff03;
    _r2 = ((t1 >> 20) | (t2 << 12)) & 0x3ffc0ff;
    _r3 = ((t2 >> 14) | (t3 << 18)) & 0x3f03fff;
    _r4 = (t3 >> 8) & 0x00fffff;

    _s1 = _r1 * 5;
    _s2 = _r2 * 5;
    _s3 = _r3 * 5;
    _s4 = _r4 * 5;

    _pad0 = _readU32(key, 16);
    _pad1 = _readU32(key, 20);
    _pad2 = _readU32(key, 24);
    _pad3 = _readU32(key, 28);
  }

  late final int _r0;
  late final int _r1;
  late final int _r2;
  late final int _r3;
  late final int _r4;
  late final int _s1;
  late final int _s2;
  late final int _s3;
  late final int _s4;
  late final int _pad0;
  late final int _pad1;
  late final int _pad2;
  late final int _pad3;

  int _h0 = 0;
  int _h1 = 0;
  int _h2 = 0;
  int _h3 = 0;
  int _h4 = 0;

  void updatePadded(Uint8List data, Uint8List tail) {
    final fullLength = data.length & ~15;
    if (fullLength > 0) {
      final r0 = _r0;
      final r1 = _r1;
      final r2 = _r2;
      final r3 = _r3;
      final r4 = _r4;
      final s1 = _s1;
      final s2 = _s2;
      final s3 = _s3;
      final s4 = _s4;
      var h0 = _h0;
      var h1 = _h1;
      var h2 = _h2;
      var h3 = _h3;
      var h4 = _h4;
      for (var offset = 0; offset < fullLength; offset += 16) {
        final m0 =
            data[offset] |
            (data[offset + 1] << 8) |
            (data[offset + 2] << 16) |
            (data[offset + 3] << 24);
        final m1 =
            data[offset + 4] |
            (data[offset + 5] << 8) |
            (data[offset + 6] << 16) |
            (data[offset + 7] << 24);
        final m2 =
            data[offset + 8] |
            (data[offset + 9] << 8) |
            (data[offset + 10] << 16) |
            (data[offset + 11] << 24);
        final m3 =
            data[offset + 12] |
            (data[offset + 13] << 8) |
            (data[offset + 14] << 16) |
            (data[offset + 15] << 24);

        h0 += m0 & 0x3ffffff;
        h1 += ((m0 >> 26) | (m1 << 6)) & 0x3ffffff;
        h2 += ((m1 >> 20) | (m2 << 12)) & 0x3ffffff;
        h3 += ((m2 >> 14) | (m3 << 18)) & 0x3ffffff;
        h4 += (m3 >> 8) | (1 << 24);

        final d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1;
        final d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2;
        final d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3;
        final d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4;
        final d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0;

        var c = d0 >> 26;
        h0 = d0 & 0x3ffffff;
        final d1c = d1 + c;
        c = d1c >> 26;
        h1 = d1c & 0x3ffffff;
        final d2c = d2 + c;
        c = d2c >> 26;
        h2 = d2c & 0x3ffffff;
        final d3c = d3 + c;
        c = d3c >> 26;
        h3 = d3c & 0x3ffffff;
        final d4c = d4 + c;
        c = d4c >> 26;
        h4 = d4c & 0x3ffffff;
        h0 += c * 5;
        c = h0 >> 26;
        h0 &= 0x3ffffff;
        h1 += c;
      }
      _h0 = h0;
      _h1 = h1;
      _h2 = h2;
      _h3 = h3;
      _h4 = h4;
    }
    final remaining = data.length - fullLength;
    if (remaining > 0) {
      for (var i = 0; i < remaining; i++) {
        tail[i] = data[fullLength + i];
      }
      for (var i = remaining; i < 16; i++) {
        tail[i] = 0;
      }
      processBlock(tail, 0, 1 << 24);
    }
  }

  void processBlock(Uint8List bytes, int offset, int hibit) {
    final m0 = _readU32(bytes, offset);
    final m1 = _readU32(bytes, offset + 4);
    final m2 = _readU32(bytes, offset + 8);
    final m3 = _readU32(bytes, offset + 12);

    final h0 = _h0 + (m0 & 0x3ffffff);
    final h1 = _h1 + (((m0 >> 26) | (m1 << 6)) & 0x3ffffff);
    final h2 = _h2 + (((m1 >> 20) | (m2 << 12)) & 0x3ffffff);
    final h3 = _h3 + (((m2 >> 14) | (m3 << 18)) & 0x3ffffff);
    final h4 = _h4 + ((m3 >> 8) | hibit);

    final d0 = h0 * _r0 + h1 * _s4 + h2 * _s3 + h3 * _s2 + h4 * _s1;
    final d1 = h0 * _r1 + h1 * _r0 + h2 * _s4 + h3 * _s3 + h4 * _s2;
    final d2 = h0 * _r2 + h1 * _r1 + h2 * _r0 + h3 * _s4 + h4 * _s3;
    final d3 = h0 * _r3 + h1 * _r2 + h2 * _r1 + h3 * _r0 + h4 * _s4;
    final d4 = h0 * _r4 + h1 * _r3 + h2 * _r2 + h3 * _r1 + h4 * _r0;

    var c = d0 >> 26;
    var nh0 = d0 & 0x3ffffff;
    final d1c = d1 + c;
    c = d1c >> 26;
    var nh1 = d1c & 0x3ffffff;
    final d2c = d2 + c;
    c = d2c >> 26;
    final nh2 = d2c & 0x3ffffff;
    final d3c = d3 + c;
    c = d3c >> 26;
    final nh3 = d3c & 0x3ffffff;
    final d4c = d4 + c;
    c = d4c >> 26;
    final nh4 = d4c & 0x3ffffff;
    nh0 += c * 5;
    c = nh0 >> 26;
    nh0 &= 0x3ffffff;
    nh1 += c;

    _h0 = nh0;
    _h1 = nh1;
    _h2 = nh2;
    _h3 = nh3;
    _h4 = nh4;
  }

  void finishInto(Uint8List out, int outOffset) {
    var h0 = _h0;
    var h1 = _h1;
    var h2 = _h2;
    var h3 = _h3;
    var h4 = _h4;

    var c = h1 >> 26;
    h1 &= 0x3ffffff;
    h2 += c;
    c = h2 >> 26;
    h2 &= 0x3ffffff;
    h3 += c;
    c = h3 >> 26;
    h3 &= 0x3ffffff;
    h4 += c;
    c = h4 >> 26;
    h4 &= 0x3ffffff;
    h0 += c * 5;
    c = h0 >> 26;
    h0 &= 0x3ffffff;
    h1 += c;

    var g0 = h0 + 5;
    c = g0 >> 26;
    g0 &= 0x3ffffff;
    var g1 = h1 + c;
    c = g1 >> 26;
    g1 &= 0x3ffffff;
    var g2 = h2 + c;
    c = g2 >> 26;
    g2 &= 0x3ffffff;
    var g3 = h3 + c;
    c = g3 >> 26;
    g3 &= 0x3ffffff;
    final g4 = h4 + c - (1 << 26);

    final mask = ~(g4 >> 63);
    h0 = (h0 & ~mask) | (g0 & mask);
    h1 = (h1 & ~mask) | (g1 & mask);
    h2 = (h2 & ~mask) | (g2 & mask);
    h3 = (h3 & ~mask) | (g3 & mask);
    h4 = (h4 & ~mask) | (g4 & mask);

    final w0 = (h0 | (h1 << 26)) & 0xffffffff;
    final w1 = ((h1 >> 6) | (h2 << 20)) & 0xffffffff;
    final w2 = ((h2 >> 12) | (h3 << 14)) & 0xffffffff;
    final w3 = ((h3 >> 18) | (h4 << 8)) & 0xffffffff;

    var f = w0 + _pad0;
    final f0 = f & 0xffffffff;
    f = w1 + _pad1 + (f >> 32);
    final f1 = f & 0xffffffff;
    f = w2 + _pad2 + (f >> 32);
    final f2 = f & 0xffffffff;
    f = w3 + _pad3 + (f >> 32);
    final f3 = f & 0xffffffff;

    _writeU32(out, outOffset, f0);
    _writeU32(out, outOffset + 4, f1);
    _writeU32(out, outOffset + 8, f2);
    _writeU32(out, outOffset + 12, f3);
  }
}

void _writeU64Le(Uint8List bytes, int offset, int value) {
  var current = value;
  for (var i = 0; i < 8; i++) {
    bytes[offset + i] = current & 0xff;
    current >>= 8;
  }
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
