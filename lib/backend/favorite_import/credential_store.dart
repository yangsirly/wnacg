import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Structured E-Hentai session credentials stored securely.
///
/// Never include passwords or log these values.
class EhCredentials {
  const EhCredentials({
    required this.ipbMemberId,
    required this.ipbPassHash,
    this.igneous,
    this.extraCookies = const <String, String>{},
  });

  final String ipbMemberId;
  final String ipbPassHash;
  final String? igneous;
  final Map<String, String> extraCookies;

  String? get _normalizedIgneous {
    final value = _cleanCookieValue(igneous);
    return value.isEmpty ? null : value;
  }

  /// Formats the HTTP `Cookie` header value. Includes `igneous` only when
  /// non-empty.
  String toCookieHeader() {
    final id = _cleanCookieValue(ipbMemberId);
    final hash = _cleanCookieValue(ipbPassHash);
    if (id.isEmpty || hash.isEmpty) {
      return '';
    }
    final parts = <String>['ipb_member_id=$id', 'ipb_pass_hash=$hash'];
    final ig = _normalizedIgneous;
    if (ig != null) {
      parts.add('igneous=$ig');
    }
    for (final entry in extraCookies.entries) {
      final key = entry.key.trim().toLowerCase();
      if (key == 'ipb_member_id' ||
          key == 'ipb_pass_hash' ||
          key == 'igneous') {
        continue;
      }
      final val = _cleanCookieValue(entry.value);
      if (key.isNotEmpty && val.isNotEmpty) {
        parts.add('$key=$val');
      }
    }
    return parts.join('; ');
  }

  Map<String, String> toJson() {
    final map = <String, String>{
      'ipb_member_id': _cleanCookieValue(ipbMemberId),
      'ipb_pass_hash': _cleanCookieValue(ipbPassHash),
    };
    final ig = _normalizedIgneous;
    if (ig != null) {
      map['igneous'] = ig;
    }
    if (extraCookies.isNotEmpty) {
      final header = toCookieHeader();
      if (header.isNotEmpty) {
        map['cookie'] = header;
      }
    }
    return map;
  }

  /// Parses structured JSON or legacy `{"cookie": "ipb_member_id=..."}` JSON.
  static EhCredentials? fromJson(Map<dynamic, dynamic> json) {
    final rawMemberId = json['ipb_member_id'];
    final rawPassHash = json['ipb_pass_hash'];
    final rawIgneous = json['igneous'];
    final rawCookie = json['cookie'];

    if (rawMemberId is String && rawPassHash is String) {
      final id = _cleanCookieValue(rawMemberId);
      final hash = _cleanCookieValue(rawPassHash);
      if (id.isNotEmpty && hash.isNotEmpty) {
        final ig = rawIgneous is String ? _cleanCookieValue(rawIgneous) : '';
        final extras = <String, String>{};
        if (rawCookie is String && rawCookie.trim().isNotEmpty) {
          final parsed = parseEhCookieMap(rawCookie);
          for (final entry in parsed.entries) {
            if (entry.key != 'ipb_member_id' &&
                entry.key != 'ipb_pass_hash' &&
                entry.key != 'igneous') {
              extras[entry.key] = entry.value;
            }
          }
        }
        return EhCredentials(
          ipbMemberId: id,
          ipbPassHash: hash,
          igneous: ig.isEmpty ? null : ig,
          extraCookies: extras,
        );
      }
    }

    if (rawCookie is String && rawCookie.trim().isNotEmpty) {
      return EhCredentials.tryParse(rawCookie);
    }
    return null;
  }

  /// Builds credentials from the three form fields, returning `null` if either
  /// required field is empty.
  static EhCredentials? tryFromFields({
    required String ipbMemberId,
    required String ipbPassHash,
    String? igneous,
  }) {
    final id = _cleanCookieValue(ipbMemberId);
    final hash = _cleanCookieValue(ipbPassHash);
    if (id.isEmpty || hash.isEmpty) {
      return null;
    }
    final ig = _cleanCookieValue(igneous);
    return EhCredentials(
      ipbMemberId: id,
      ipbPassHash: hash,
      igneous: ig.isEmpty ? null : ig,
    );
  }

  /// Parses pasted cookie text in either `key: value` / `key：value` lines or
  /// semicolon-separated `key=value; ...` format.
  static EhCredentials? tryParse(String raw) {
    final map = parseEhCookieMap(raw);
    final id = map['ipb_member_id'] ?? '';
    final hash = map['ipb_pass_hash'] ?? '';
    if (id.isEmpty || hash.isEmpty) {
      return null;
    }
    final ig = map['igneous'] ?? '';
    final extras = <String, String>{};
    for (final entry in map.entries) {
      if (entry.key == 'ipb_session_id' || entry.key == 'sk') {
        extras[entry.key] = entry.value;
      }
    }
    return EhCredentials(
      ipbMemberId: id,
      ipbPassHash: hash,
      igneous: ig.isEmpty ? null : ig,
      extraCookies: extras,
    );
  }
}

/// Extracts recognized E-Hentai cookie fields from pasted text.
///
/// Supports:
/// - Line-separated `key: value` or `key：value`
/// - Semicolon-separated `key=value; key2=value2`
/// Ignores case, surrounding whitespace, surrounding quotes, and unrelated
/// fields.
Map<String, String> parseEhCookieMap(String raw) {
  const recognized = <String>{
    'ipb_member_id',
    'ipb_pass_hash',
    'ipb_session_id',
    'igneous',
    'sk',
  };
  final result = <String, String>{};
  final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  for (final line in normalized.split('\n')) {
    final trimmedLine = line.trim();
    if (trimmedLine.isEmpty) {
      continue;
    }
    final segments = trimmedLine.split(';');
    for (final segment in segments) {
      final part = segment.trim();
      if (part.isEmpty) {
        continue;
      }
      final sep = _findCookieSeparator(part);
      if (sep <= 0) {
        continue;
      }
      var key = part.substring(0, sep).trim().toLowerCase();
      if (key.startsWith('cookie:')) {
        key = key.substring('cookie:'.length).trim();
      }
      key = _stripQuotes(key).trim().toLowerCase();
      if (!recognized.contains(key)) {
        continue;
      }
      final value = _cleanCookieValue(part.substring(sep + 1));
      if (value.isNotEmpty) {
        result[key] = value;
      }
    }
  }
  return result;
}

int _findCookieSeparator(String part) {
  final eq = part.indexOf('=');
  final colon = part.indexOf(':');
  final fullColon = part.indexOf('：');
  var best = -1;
  for (final index in <int>[eq, colon, fullColon]) {
    if (index > 0 && (best == -1 || index < best)) {
      best = index;
    }
  }
  return best;
}

String _stripQuotes(String input) {
  var value = input.trim();
  while (value.length >= 2) {
    final first = value[0];
    final last = value[value.length - 1];
    final matchedDouble = first == '"' && last == '"';
    final matchedSingle = first == "'" && last == "'";
    final matchedSmartDouble = first == '“' && last == '”';
    final matchedSmartSingle = first == '‘' && last == '’';
    if (!matchedDouble &&
        !matchedSingle &&
        !matchedSmartDouble &&
        !matchedSmartSingle) {
      break;
    }
    value = value.substring(1, value.length - 1).trim();
  }
  return value;
}

String _cleanCookieValue(String? raw) {
  if (raw == null) {
    return '';
  }
  var value = raw.replaceAll(RegExp(r'[\r\n;]+'), '').trim();
  value = _stripQuotes(value);
  return value.replaceAll(RegExp(r'\s+'), '');
}

/// Separate from the WNACG origin session. Values are tokens or cookie
/// headers, never passwords.
class ExternalCredentialStore {
  ExternalCredentialStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const String picaKey = 'wnacg.favimport.pica.v1';
  static const String ehKey = 'wnacg.favimport.eh.v1';

  final FlutterSecureStorage _storage;

  Future<void> _writeField({
    required String key,
    required String field,
    required String value,
  }) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return _storage.delete(key: key);
    }
    return _storage.write(
      key: key,
      value: jsonEncode(<String, String>{field: trimmed}),
    );
  }

  Future<String?> _readField({
    required String key,
    required String field,
  }) async {
    final raw = await _storage.read(key: key);
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      final value = decoded is Map ? decoded[field] : null;
      if (value is! String || value.trim().isEmpty) {
        return null;
      }
      return value.trim();
    } catch (_) {
      return null;
    }
  }

  Future<void> writePicaToken(String token) =>
      _writeField(key: picaKey, field: 'token', value: token);

  Future<String?> readPicaToken() =>
      _readField(key: picaKey, field: 'token');

  Future<void> writeEhCredentials(EhCredentials credentials) {
    final header = credentials.toCookieHeader();
    if (header.isEmpty) {
      return _storage.delete(key: ehKey);
    }
    return _storage.write(
      key: ehKey,
      value: jsonEncode(credentials.toJson()),
    );
  }

  Future<EhCredentials?> readEhCredentials() async {
    final raw = await _storage.read(key: ehKey);
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return null;
      }
      return EhCredentials.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<void> writeEhCookie(String cookie) {
    final trimmed = cookie.trim();
    if (trimmed.isEmpty) {
      return _storage.delete(key: ehKey);
    }
    final parsed = EhCredentials.tryParse(trimmed);
    if (parsed != null) {
      return writeEhCredentials(parsed);
    }
    return _writeField(key: ehKey, field: 'cookie', value: trimmed);
  }

  Future<String?> readEhCookie() async {
    final creds = await readEhCredentials();
    if (creds != null) {
      final header = creds.toCookieHeader();
      return header.isEmpty ? null : header;
    }
    return _readField(key: ehKey, field: 'cookie');
  }

  Future<void> clearEhCredentials() => _storage.delete(key: ehKey);

  Future<void> clear() async {
    await _storage.delete(key: picaKey);
    await _storage.delete(key: ehKey);
  }
}
