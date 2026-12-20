import 'dart:convert';

/// Maximum number of works accepted in a shared reading list.
const int maxSharedWorks = 500;

const String _prefix = 'WNACG1:';
const int _maxTitleRunes = 200;
const int _maxWorkId = 0x7FFFFFFF;
// Worst case for maxSharedWorks entries with 200 four-byte runes per title.
const int _maxEncodedTextLength = 550000;

final RegExp _base64UrlBodyPattern = RegExp(r'^[A-Za-z0-9_-]+={0,2}$');

/// A single work reference inside a shared reading list.
class SharedWork {
  const SharedWork({required this.id, required this.title});

  final int id;
  final String title;
}

/// Encodes [works] as a compact, single-line `WNACG1:` payload.
///
/// Only the numeric work id and title are serialized. Duplicate ids keep the
/// first title in iteration order. Invalid or over-limit input throws a
/// [FormatException] with a short Chinese reason.
String encodeReadingList(Iterable<SharedWork> works) {
  final seenIds = <int>{};
  final entries = <List<Object>>[];
  for (final work in works) {
    _validateId(work.id);
    _validateTitle(work.title);
    if (!seenIds.add(work.id)) {
      continue;
    }
    if (entries.length >= maxSharedWorks) {
      throw const FormatException('列表过大');
    }
    entries.add(<Object>[work.id, work.title]);
  }
  final json = jsonEncode(entries);
  final body = base64Url.encode(utf8.encode(json));
  return '$_prefix$body';
}

/// Decodes a `WNACG1:` reading list payload.
///
/// The input must be exactly one canonical, versioned payload with no wrapper
/// text, whitespace, or extra fields. Duplicate ids keep the first entry.
/// Invalid or over-limit input throws a [FormatException] with a short Chinese
/// reason.
List<SharedWork> decodeReadingList(String text) {
  if (text.length > _maxEncodedTextLength) {
    throw const FormatException('列表过大');
  }
  if (!text.startsWith(_prefix)) {
    if (text.startsWith('WNACG') && text.contains(':')) {
      throw const FormatException('版本不支持');
    }
    throw const FormatException('分享内容无效');
  }
  final body = text.substring(_prefix.length);
  if (body.isEmpty ||
      body.length % 4 != 0 ||
      !_base64UrlBodyPattern.hasMatch(body)) {
    throw const FormatException('分享内容无效');
  }
  final List<int> bytes;
  try {
    bytes = base64Url.decode(body);
  } on FormatException {
    throw const FormatException('分享内容无效');
  }
  if (base64Url.encode(bytes) != body) {
    throw const FormatException('分享内容无效');
  }
  final String json;
  try {
    json = utf8.decode(bytes);
  } on FormatException {
    throw const FormatException('分享内容无效');
  }
  _checkJsonShape(json);
  final Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    throw const FormatException('分享内容无效');
  }
  final String canonicalJson;
  try {
    canonicalJson = jsonEncode(decoded);
  } on JsonUnsupportedObjectError {
    throw const FormatException('分享内容无效');
  }
  if (canonicalJson != json || decoded is! List) {
    throw const FormatException('分享内容无效');
  }
  if (decoded.length > maxSharedWorks) {
    throw const FormatException('列表过大');
  }
  final seenIds = <int>{};
  final result = <SharedWork>[];
  for (final entry in decoded) {
    if (entry is! List || entry.length != 2) {
      throw const FormatException('分享内容无效');
    }
    final id = entry[0];
    final title = entry[1];
    if (id is! int || title is! String) {
      throw const FormatException('分享内容无效');
    }
    _validateId(id);
    _validateTitle(title);
    if (!seenIds.add(id)) {
      continue;
    }
    result.add(SharedWork(id: id, title: title));
  }
  return result;
}

void _validateId(int id) {
  if (id <= 0 || id > _maxWorkId) {
    throw const FormatException('编号无效');
  }
}

void _validateTitle(String title) {
  if (title.isEmpty || title.trim().isEmpty) {
    throw const FormatException('标题无效');
  }
  var count = 0;
  for (var i = 0; i < title.length; i++) {
    final unit = title.codeUnitAt(i);
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      if (i + 1 >= title.length) {
        throw const FormatException('标题无效');
      }
      final low = title.codeUnitAt(i + 1);
      if (low < 0xDC00 || low > 0xDFFF) {
        throw const FormatException('标题无效');
      }
      i++;
    } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
      throw const FormatException('标题无效');
    } else if (_isForbiddenControl(unit)) {
      throw const FormatException('标题无效');
    }
    count++;
    if (count > _maxTitleRunes) {
      throw const FormatException('标题过长');
    }
  }
}

bool _isForbiddenControl(int unit) {
  return unit <= 0x1F ||
      (unit >= 0x7F && unit <= 0x9F) ||
      unit == 0x2028 ||
      unit == 0x2029;
}

// Rejects objects and deep nesting before handing hostile JSON to the decoder.
void _checkJsonShape(String json) {
  var depth = 0;
  var inString = false;
  var escaped = false;
  for (var i = 0; i < json.length; i++) {
    final unit = json.codeUnitAt(i);
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (unit == 0x5C) {
        escaped = true;
      } else if (unit == 0x22) {
        inString = false;
      }
      continue;
    }
    if (unit == 0x22) {
      inString = true;
    } else if (unit == 0x7B) {
      throw const FormatException('分享内容无效');
    } else if (unit == 0x5B) {
      depth++;
      if (depth > 2) {
        throw const FormatException('分享内容无效');
      }
    } else if (unit == 0x5D) {
      depth--;
      if (depth < 0) {
        throw const FormatException('分享内容无效');
      }
    }
  }
}
