// Experimental pure-Dart opt-in parser for importing tag preferences
// (`EXP-05` exploration, wnacg Lab).
//
// Scope & boundaries:
// - Zero external dependencies, no I/O, no network, no platform channels.
//   Callers pass already-pasted text; this library never reads files.
// - Privacy: format errors are fixed Chinese sentences that never echo any
//   part of the input. Pastes that look like full third-party backups (which
//   may embed tokens, salts or hashes) are rejected without reflecting their
//   content back to the UI or logs.
// - Accepted inputs:
//     1. Newline-separated tags (each non-empty line becomes one ordered
//        tag); exclusion requires the JSON form below.
//     2. Strict JSON whose top level is an object containing only the
//        optional keys `orderedTags` / `excludedTags`, each mapping to an
//        array of plain strings. Unknown fields, duplicate keys, non-string
//        array items, trailing content, raw or escaped control characters and
//        lone surrogates are all rejected.
// - Hard bounds: total input <= 64 KiB (UTF-8 bytes), each tag <= 100 chars
//   / 300 UTF-8 bytes, at most 500 unique tags in total.
// - Rejected content: URLs (any `scheme://` and `www.` hosts), control
//   characters, oversized inputs, and unsupported backup envelopes (e.g. a
//   `jmcomic-next` v6 `version/salt/nonce/ciphertext` wrapper or any object
//   carrying fields beyond the two whitelisted keys).
// - Negative wins: after per-list dedup (exact match after trim; case and
//   simplified/traditional folding are deliberately left to the engine
//   layer, mirroring `defaultCanonicalizeTag` in `tag_engine.dart`), any
//   ordered tag that also appears in `excludedTags` is dropped from
//   `orderedTags`. Exclusions always win.
// - Attribution: the `orderedTags` / `excludedTags` field names follow the
//   public backup structure of HongShi2333/jmcomic-next (GPL-3.0), used as a
//   read-only data-shape reference only; no upstream source code was copied.

/// Immutable result of a successful tag preference import.
class TagImport {
  /// Preferred tags in first-occurrence order, deduplicated, with any tag
  /// that also appears in [excludedTags] removed (negative wins).
  final List<String> orderedTags;

  /// Excluded tags in first-occurrence order, deduplicated.
  final List<String> excludedTags;

  /// Ordered tags dropped because they exactly matched an entry in
  /// [excludedTags] (in first-occurrence order, deduplicated).
  final List<String> conflictDroppedOrderedTags;

  TagImport._(
    List<String> ordered,
    List<String> excluded, {
    List<String> conflictDropped = const <String>[],
  })  : orderedTags = List<String>.unmodifiable(ordered),
        excludedTags = List<String>.unmodifiable(excluded),
        conflictDroppedOrderedTags = List<String>.unmodifiable(conflictDropped);
}

/// Max accepted input size in UTF-8 bytes (64 KiB).
const int _maxInputBytes = 64 * 1024;

/// Cheap char-count pre-guard so [_utf8Length] never scans absurd inputs.
const int _maxInputChars = 256 * 1024;

/// Max length of a single tag: 100 UTF-16 code units / 300 UTF-8 bytes.
const int _maxTagChars = 100;
const int _maxTagBytes = 300;

/// Max number of unique tags across both lists combined.
const int _maxTagCount = 500;

final RegExp _lineBreakPattern = RegExp(r'\r\n|\r|\n');

/// Keys of the strict JSON form we accept.
const String _keyOrdered = 'orderedTags';
const String _keyExcluded = 'excludedTags';

/// Top-level fields that identify a full third-party backup envelope rather
/// than a plain tag list. Rejected with a dedicated (content-free) message.
const Set<String> _backupEnvelopeKeys = <String>{
  'version',
  'meta',
  'data',
  'ciphertext',
  'salt',
  'nonce',
  'localSetting',
  'aiChats',
  'aiPersonas',
  'comicCache',
  'readingPreference',
};

/// Parses user-pasted tag preferences.
///
/// Throws [FormatException] with a fixed, content-free Chinese message on any
/// rejected input. Never echoes input content, keys, or offsets.
TagImport parseTagImport(String text) {
  if (text.isEmpty) {
    throw const FormatException('输入为空，请粘贴标签后再导入');
  }
  var source = text;
  if (source.startsWith('\uFEFF')) {
    source = source.substring(1);
  }
  if (source.length > _maxInputChars) {
    throw const FormatException('输入超过大小限制');
  }
  if (_utf8Length(source) > _maxInputBytes) {
    throw const FormatException('输入超过大小限制');
  }
  final trimmed = source.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('输入为空，请粘贴标签后再导入');
  }
  if (trimmed.startsWith('{')) {
    return _JsonParser(trimmed).parseTopLevel();
  }
  if (trimmed.startsWith('[') ||
      trimmed.startsWith('"') ||
      trimmed == 'null') {
    throw const FormatException('JSON 顶层必须是对象');
  }
  return _parseTagLines(trimmed);
}

TagImport _parseTagLines(String trimmed) {
  final ordered = <String>[];
  for (final line in trimmed.split(_lineBreakPattern)) {
    final tag = _normalizeTag(line);
    if (tag.isNotEmpty) {
      ordered.add(tag);
    }
  }
  return _applyNegativeWins(ordered, const <String>[]);
}

/// Trims, validates and returns one candidate tag; empty string means "skip".
///
/// Validation rejects control characters, invalid surrogate encoding, URLs,
/// and over-long tags, always with fixed Chinese messages.
String _normalizeTag(String raw) {
  final tag = raw.trim();
  if (tag.isEmpty) {
    return tag;
  }
  _validateTagChars(tag);
  final lower = tag.toLowerCase();
  if (tag.contains('://') || lower.startsWith('www.')) {
    throw const FormatException('标签不能是链接地址');
  }
  if (tag.length > _maxTagChars || _utf8Length(tag) > _maxTagBytes) {
    throw const FormatException('单个标签过长');
  }
  return tag;
}

void _validateTagChars(String tag) {
  final units = tag.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final cu = units[i];
    if (cu < 0x20 || cu == 0x7F) {
      throw const FormatException('标签包含不允许的控制字符');
    }
    if (cu >= 0xD800 && cu <= 0xDBFF) {
      final next = i + 1 < units.length ? units[i + 1] : -1;
      if (next < 0xDC00 || next > 0xDFFF) {
        throw const FormatException('标签包含无效字符');
      }
      i++;
    } else if (cu >= 0xDC00 && cu <= 0xDFFF) {
      throw const FormatException('标签包含无效字符');
    }
  }
}

/// Deduplicates both lists (first occurrence wins) and enforces the
/// negative-wins rule plus the total unique-tag bound.
TagImport _applyNegativeWins(List<String> ordered, List<String> excluded) {
  final excludedFinal = <String>[];
  final seenExcluded = <String>{};
  for (final tag in excluded) {
    if (tag.isNotEmpty && seenExcluded.add(tag)) {
      excludedFinal.add(tag);
    }
  }
  final orderedFinal = <String>[];
  final seenOrdered = <String>{};
  final conflictDropped = <String>[];
  final seenConflict = <String>{};
  for (final tag in ordered) {
    if (tag.isEmpty) {
      continue;
    }
    if (seenExcluded.contains(tag)) {
      if (seenConflict.add(tag)) {
        conflictDropped.add(tag);
      }
      continue;
    }
    if (seenOrdered.add(tag)) {
      orderedFinal.add(tag);
    }
  }
  if (seenOrdered.length + seenExcluded.length > _maxTagCount) {
    throw const FormatException('标签数量超过限制');
  }
  return TagImport._(
    orderedFinal,
    excludedFinal,
    conflictDropped: conflictDropped,
  );
}

/// Conservative UTF-8 byte length without any external dependency.
int _utf8Length(String s) {
  var bytes = 0;
  for (var i = 0; i < s.length; i++) {
    final cu = s.codeUnitAt(i);
    if (cu < 0x80) {
      bytes++;
    } else if (cu < 0x800) {
      bytes += 2;
    } else if (cu >= 0xD800 && cu <= 0xDBFF) {
      bytes += 4;
      i++; // Count the (assumed) low surrogate together with the lead.
    } else {
      bytes += 3;
    }
  }
  return bytes;
}

/// Minimal strict JSON scanner for the whitelisted tag-list object.
///
/// Unlike `jsonDecode`, this rejects duplicate keys, unknown top-level
/// fields, non-string array items, raw/escaped control characters, lone
/// surrogates and trailing content, and never materializes arbitrary JSON
/// values.
class _JsonParser {
  _JsonParser(this._source);

  final String _source;
  int _pos = 0;

  int get _peek => _pos < _source.length ? _source.codeUnitAt(_pos) : -1;

  Never _fail(String message) => throw FormatException(message);

  TagImport parseTopLevel() {
    _skipWs();
    if (_peek != 0x7B /* { */) {
      _fail('JSON 顶层必须是对象');
    }
    _pos++;
    final seenKeys = <String>{};
    List<String>? ordered;
    List<String>? excluded;

    _skipWs();
    if (_peek == 0x7D /* } */) {
      _pos++;
    } else {
      while (true) {
        _skipWs();
        final key = _parseString();
        if (key.isEmpty || !_knownField(key)) {
          if (_backupEnvelopeKeys.contains(key)) {
            _fail('暂不支持导入该备份格式，请仅粘贴标签列表');
          }
          _fail('JSON 包含不支持的字段');
        }
        if (!seenKeys.add(key)) {
          _fail('JSON 字段重复');
        }
        _skipWs();
        if (_peek != 0x3A /* : */) {
          _fail('JSON 格式不正确');
        }
        _pos++;
        _skipWs();
        if (key == _keyOrdered) {
          ordered = _parseTagArray();
        } else {
          excluded = _parseTagArray();
        }
        _skipWs();
        final cu = _peek;
        if (cu == 0x2C /* , */) {
          _pos++;
          continue;
        }
        if (cu == 0x7D /* } */) {
          _pos++;
          break;
        }
        _fail('JSON 格式不正确');
      }
    }
    _skipWs();
    if (_pos != _source.length) {
      _fail('JSON 末尾有多余内容');
    }
    return _applyNegativeWins(ordered ?? const <String>[], excluded ?? const <String>[]);
  }

  bool _knownField(String key) => key == _keyOrdered || key == _keyExcluded;

  List<String> _parseTagArray() {
    if (_peek != 0x5B /* [ */) {
      _fail('JSON 字段值必须是字符串数组');
    }
    _pos++;
    final tags = <String>[];
    _skipWs();
    if (_peek == 0x5D /* ] */) {
      _pos++;
      return tags;
    }
    while (true) {
      _skipWs();
      if (_peek != 0x22 /* " */) {
        if (_peek == -1) {
          _fail('JSON 格式不正确');
        }
        _fail('JSON 数组元素必须是字符串');
      }
      final raw = _parseString();
      final tag = _normalizeTag(raw);
      if (tag.isNotEmpty) {
        tags.add(tag);
      }
      _skipWs();
      final cu = _peek;
      if (cu == 0x2C /* , */) {
        _pos++;
        continue;
      }
      if (cu == 0x5D /* ] */) {
        _pos++;
        return tags;
      }
      _fail('JSON 格式不正确');
    }
  }

  /// Parses a JSON string with `_pos` on its opening quote (or fails with
  /// 'JSON 格式不正确'). Escape sequences are fully validated.
  String _parseString() {
    if (_peek != 0x22) {
      _fail('JSON 格式不正确');
    }
    _pos++;
    final buffer = StringBuffer();
    while (true) {
      if (_pos >= _source.length) {
        _fail('JSON 字符串格式不正确');
      }
      final cu = _source.codeUnitAt(_pos);
      if (cu == 0x22 /* " */) {
        _pos++;
        return buffer.toString();
      }
      if (cu == 0x5C /* \ */) {
        _pos++;
        if (_pos >= _source.length) {
          _fail('JSON 字符串格式不正确');
        }
        final esc = _source.codeUnitAt(_pos);
        _pos++;
        switch (esc) {
          case 0x22: // "
            buffer.writeCharCode(0x22);
          case 0x5C: // \
            buffer.writeCharCode(0x5C);
          case 0x2F: // /
            buffer.writeCharCode(0x2F);
          case 0x62: // b (control char; tag validation rejects it later)
            buffer.writeCharCode(0x08);
          case 0x66: // f
            buffer.writeCharCode(0x0C);
          case 0x6E: // n
            buffer.writeCharCode(0x0A);
          case 0x72: // r
            buffer.writeCharCode(0x0D);
          case 0x74: // t
            buffer.writeCharCode(0x09);
          case 0x75: // u
            _pos = _readUnicodeEscape(_pos, buffer);
          default:
            _fail('JSON 字符串格式不正确');
        }
        continue;
      }
      if (cu < 0x20) {
        _fail('JSON 字符串包含不允许的控制字符');
      }
      buffer.writeCharCode(cu);
      _pos++;
    }
  }

  /// Reads `\uXXXX` starting at the first hex digit ([pos]); returns the new
  /// `_pos` just past the escape. Rejects lone surrogates.
  int _readUnicodeEscape(int pos, StringBuffer buffer) {
    if (pos + 4 > _source.length) {
      _fail('JSON 字符串格式不正确');
    }
    final value = _parseHex4(pos);
    if (value >= 0xD800 && value <= 0xDBFF) {
      if (pos + 10 > _source.length ||
          _source.codeUnitAt(pos + 4) != 0x5C ||
          _source.codeUnitAt(pos + 5) != 0x75) {
        _fail('JSON 字符串包含无效字符');
      }
      final low = _parseHex4(pos + 6);
      if (low < 0xDC00 || low > 0xDFFF) {
        _fail('JSON 字符串包含无效字符');
      }
      buffer.writeCharCode(0x10000 + ((value - 0xD800) << 10) + (low - 0xDC00));
      return pos + 10;
    }
    if (value >= 0xDC00 && value <= 0xDFFF) {
      _fail('JSON 字符串包含无效字符');
    }
    buffer.writeCharCode(value);
    return pos + 4;
  }

  int _parseHex4(int start) {
    var value = 0;
    for (var i = 0; i < 4; i++) {
      if (start + i >= _source.length) {
        _fail('JSON 字符串格式不正确');
      }
      final cu = _source.codeUnitAt(start + i);
      int digit;
      if (cu >= 0x30 && cu <= 0x39) {
        digit = cu - 0x30;
      } else if (cu >= 0x41 && cu <= 0x46) {
        digit = cu - 0x37;
      } else if (cu >= 0x61 && cu <= 0x66) {
        digit = cu - 0x57;
      } else {
        _fail('JSON 编码无效');
      }
      value = (value << 4) | digit;
    }
    return value;
  }

  void _skipWs() {
    while (_pos < _source.length) {
      final cu = _source.codeUnitAt(_pos);
      if (cu == 0x20 || cu == 0x09 || cu == 0x0A || cu == 0x0D) {
        _pos++;
      } else {
        break;
      }
    }
  }
}
