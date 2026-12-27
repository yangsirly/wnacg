import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

/// Strict parser for the read-only single-work favorite flag embedded by the
/// official reader template on authenticated slide pages:
///
///   `window.mReader.cfg = { aid, sid, fav, logged, saveFavUrl, favDelUrl, ... }`
///
/// No JavaScript is evaluated. Only a single flat `mReader.cfg` object literal
/// in an inline script is accepted, and only when it explicitly binds the
/// current authenticated session and the exact requested standalone work.
/// Guest pages, challenges, malformed/duplicate fields, cross-origin URLs,
/// mismatched `aid`, or any series (`sid` / chapter-slide redirect) remain
/// unknown (`null`).
bool? parseFavoriteStatusFromSlideHtml(
  String html, {
  required Uri requestUri,
  required Uri originUri,
  required int comicId,
}) {
  if (comicId <= 0) return null;
  if (!isExactSlideUri(requestUri, originUri: originUri, comicId: comicId)) {
    return null;
  }
  if (_looksLikeChallenge(html)) return null;

  return parseFavoriteStatusFromSlideDocument(
    html_parser.parse(html),
    requestUri: requestUri,
    originUri: originUri,
    comicId: comicId,
  );
}

/// Strict parser for the read-only single-work favorite flag from an
/// already-parsed slide [document], avoiding redundant HTML parsing when the
/// caller has already parsed the page (e.g. for auth/challenge checks).
bool? parseFavoriteStatusFromSlideDocument(
  dom.Document document, {
  required Uri requestUri,
  required Uri originUri,
  required int comicId,
  String? rawHtml,
}) {
  if (comicId <= 0) return null;
  if (!isExactSlideUri(requestUri, originUri: originUri, comicId: comicId)) {
    return null;
  }
  if (rawHtml != null && _looksLikeChallenge(rawHtml)) return null;

  String? objectBody;
  for (final script in document.querySelectorAll('script')) {
    if (script.attributes.containsKey('src')) continue;
    final text = script.text;
    if (text.isEmpty || !text.contains('mReader')) continue;
    final matches = _cfgAssignmentPattern.allMatches(text).toList();
    if (matches.isEmpty) continue;
    if (matches.length > 1) return null;
    final match = matches.single;
    final openBrace = match.end - 1;
    if (openBrace < 0 || text[openBrace] != '{') return null;
    final extracted = _extractFlatObjectBody(text, openBrace);
    if (extracted == null) return null;
    if (objectBody != null) return null;
    objectBody = extracted;
  }
  if (objectBody == null) return null;

  final fields = _parseFields(objectBody);
  if (fields == null) return null;

  final loggedField = fields['logged'];
  if (loggedField == null || !loggedField.valid) return null;
  final logged = _parseFlag(loggedField.value);
  if (logged != true) return null;

  final favField = fields['fav'];
  if (favField == null || !favField.valid) return null;
  final fav = _parseFlag(favField.value);
  if (fav == null) return null;

  final aidField = fields['aid'];
  if (aidField == null || !aidField.valid) return null;
  final aid = _asPositiveInt(aidField.value);
  if (aid != comicId) return null;

  if (fields.containsKey('sid')) {
    final sidField = fields['sid'];
    if (sidField == null || !sidField.valid) return null;
    final sid = sidField.value;
    if (sid != null) {
      if (sid is int) {
        if (sid != 0) return null;
      } else if (sid is String) {
        final trimmed = sid.trim();
        if (trimmed.isNotEmpty && trimmed != '0') return null;
      } else {
        return null;
      }
    }
  }

  final saveFavField = fields['saveFavUrl'];
  if (saveFavField == null ||
      !saveFavField.valid ||
      saveFavField.value is! String) {
    return null;
  }
  if (!_isExactOriginPath(
    saveFavField.value as String,
    originUri,
    '/users-save_fav-id-$comicId.html',
  )) {
    return null;
  }

  final favDelField = fields['favDelUrl'];
  if (favDelField == null ||
      !favDelField.valid ||
      favDelField.value is! String) {
    return null;
  }
  if (!_isExactOriginPath(
    favDelField.value as String,
    originUri,
    '/users-fav_del-aid-$comicId.html',
  )) {
    return null;
  }

  return fav;
}

/// True only for the exact verified standalone slide path on [originUri].
bool isExactSlideUri(
  Uri uri, {
  required Uri originUri,
  required int comicId,
}) {
  if (comicId <= 0) return false;
  if (!_sameHttpsOrigin(originUri, uri)) return false;
  return uri.path == '/photos-slide-aid-$comicId.html' &&
      uri.query.isEmpty &&
      uri.fragment.isEmpty;
}

final RegExp _cfgAssignmentPattern = RegExp(
  r'(?:^|[^\w$.])(?:window\s*\.\s*)?mReader\s*\.\s*cfg\s*=\s*\{',
);

final RegExp _memberPattern = RegExp(
  r'''^\s*(?:([A-Za-z_$][A-Za-z0-9_$]*)|"((?:[^"\\]|\\.)*)"|'((?:[^'\\]|\\.)*)')\s*:\s*(.+?)\s*$''',
  dotAll: true,
);

final RegExp _intLiteralPattern = RegExp(r'^-?\d+$');
final RegExp _digitsPattern = RegExp(r'^\d+$');

class _CfgField {
  final bool valid;
  final Object? value;

  const _CfgField(this.valid, this.value);
}

String? _extractFlatObjectBody(String source, int openBrace) {
  var quote = '';
  var escaped = false;
  for (var i = openBrace + 1; i < source.length; i++) {
    final ch = source[i];
    if (quote.isNotEmpty) {
      if (escaped) {
        escaped = false;
        continue;
      }
      if (ch == '\\') {
        escaped = true;
        continue;
      }
      if (ch == quote) quote = '';
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
      continue;
    }
    if (ch == '`') return null;
    if (ch == '{' || ch == '[' || ch == ']') return null;
    if (ch == '}') return source.substring(openBrace + 1, i);
  }
  return null;
}

Map<String, _CfgField>? _parseFields(String body) {
  final members = _splitMembers(body);
  if (members == null) return null;
  final fields = <String, _CfgField>{};
  for (final member in members) {
    final match = _memberPattern.firstMatch(member);
    if (match == null) return null;
    final key =
        match.group(1) ??
        _unescapeQuoted(match.group(2)) ??
        _unescapeQuoted(match.group(3));
    if (key == null || key.isEmpty) return null;
    if (fields.containsKey(key)) return null;
    final rawValue = match.group(4)?.trim();
    if (rawValue == null || rawValue.isEmpty) return null;
    fields[key] = _parseLiteral(rawValue);
  }
  return fields;
}

List<String>? _splitMembers(String body) {
  final members = <String>[];
  final buffer = StringBuffer();
  var quote = '';
  var escaped = false;
  for (var i = 0; i < body.length; i++) {
    final ch = body[i];
    if (quote.isNotEmpty) {
      buffer.write(ch);
      if (escaped) {
        escaped = false;
      } else if (ch == r'\') {
        escaped = true;
      } else if (ch == quote) {
        quote = '';
      }
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
      buffer.write(ch);
      continue;
    }
    if (ch == '`') return null;
    if (ch == ',') {
      final part = buffer.toString().trim();
      if (part.isEmpty) return null;
      members.add(part);
      buffer.clear();
      continue;
    }
    buffer.write(ch);
  }
  if (quote.isNotEmpty) return null;
  final tail = buffer.toString().trim();
  if (tail.isNotEmpty) members.add(tail);
  return members;
}

_CfgField _parseLiteral(String raw) {
  if (raw == 'true') return const _CfgField(true, true);
  if (raw == 'false') return const _CfgField(true, false);
  if (raw == 'null') return const _CfgField(true, null);
  if (raw.length >= 2 &&
      ((raw.startsWith('"') && raw.endsWith('"')) ||
          (raw.startsWith("'") && raw.endsWith("'")))) {
    final unescaped = _unescapeQuoted(raw.substring(1, raw.length - 1));
    if (unescaped == null) return const _CfgField(false, null);
    return _CfgField(true, unescaped);
  }
  if (_intLiteralPattern.hasMatch(raw)) {
    final parsed = int.tryParse(raw);
    if (parsed != null) return _CfgField(true, parsed);
  }
  return const _CfgField(false, null);
}

String? _unescapeQuoted(String? raw) {
  if (raw == null) return null;
  final buffer = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (ch != '\\') {
      buffer.write(ch);
      continue;
    }
    if (i + 1 >= raw.length) return null;
    final next = raw[++i];
    if (next == '\\' || next == '"' || next == "'" || next == '/') {
      buffer.write(next);
    } else {
      return null;
    }
  }
  return buffer.toString();
}

bool? _parseFlag(Object? value) {
  if (value is bool) return value;
  if (value is int) {
    if (value == 1) return true;
    if (value == 0) return false;
  }
  return null;
}

int? _asPositiveInt(Object? value) {
  if (value is int) return value > 0 ? value : null;
  if (value is String && _digitsPattern.hasMatch(value.trim())) {
    final parsed = int.tryParse(value.trim());
    return parsed != null && parsed > 0 ? parsed : null;
  }
  return null;
}

bool _isExactOriginPath(String raw, Uri originUri, String expectedPath) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.contains('\\')) return false;
  final parsed = Uri.tryParse(trimmed);
  if (parsed == null) return false;
  final resolved = originUri.resolveUri(parsed);
  return _sameHttpsOrigin(originUri, resolved) &&
      resolved.path == expectedPath &&
      resolved.query.isEmpty &&
      resolved.fragment.isEmpty;
}

bool _sameHttpsOrigin(Uri a, Uri b) {
  return a.scheme.toLowerCase() == 'https' &&
      b.scheme.toLowerCase() == 'https' &&
      a.host.toLowerCase() == b.host.toLowerCase() &&
      a.port == b.port;
}

bool _looksLikeChallenge(String raw) {
  final lower = raw.toLowerCase();
  const markers = <String>[
    'cf-browser-verification',
    '/cdn-cgi/challenge-platform/',
    'attention required! | cloudflare',
    'just a moment...',
    'checking your browser before accessing',
    '_cf_chl_opt',
  ];
  for (final marker in markers) {
    if (lower.contains(marker)) return true;
  }
  return false;
}
