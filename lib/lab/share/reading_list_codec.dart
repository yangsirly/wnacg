import 'dart:convert';

import 'package:wnacg/configs/host.dart' as host_config;

/// Maximum number of works accepted in a shared reading list.
const int maxSharedWorks = 500;

const String _prefixV1 = 'WNACG1:';
// WNACG2 is kept unsupported because existing tests assert `WNACG2:W10=` fails
// with '版本不支持'. WNACG3 adds the canonical host field for cross-site lists.
const String _prefixV3 = 'WNACG3:';
const int _maxTitleRunes = 200;
const int _maxHostLength = 128;
const int _maxWorkId = 0x7FFFFFFF;
// Worst case for maxSharedWorks entries with 200 four-byte runes per title.
const int _maxEncodedTextLengthV1 = 550000;
// Worst case for WNACG3 adds up to 128-byte canonical host per entry.
const int _maxEncodedTextLengthV3 = 680000;

final RegExp _base64UrlBodyPattern = RegExp(r'^[A-Za-z0-9_-]+={0,2}$');

/// Canonicalizes a site origin URL or hostname for composite dedup keys.
String canonicalizeReadingListHost(String? raw) {
  if (raw == null) {
    return '';
  }
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return '';
  }
  final uri = Uri.tryParse(
    trimmed.contains('://') ? trimmed : 'https://$trimmed',
  );
  final host = (uri != null && uri.host.isNotEmpty ? uri.host : trimmed)
      .trim()
      .toLowerCase();
  if (host.isEmpty || host.length > _maxHostLength) {
    return '';
  }
  for (var i = 0; i < host.length; i++) {
    final unit = host.codeUnitAt(i);
    if (_isForbiddenControl(unit) || unit == 0x20 || unit == 0x23) {
      return '';
    }
  }
  return host;
}

/// Builds a dedup key from numeric work [id] and optional normalized [sourceHost].
String readingListCompositeKey(int id, {String? sourceHost}) {
  final host = canonicalizeReadingListHost(sourceHost);
  if (host.isEmpty) {
    return '$id';
  }
  return '$host#$id';
}

/// Returns true when two normalized hosts refer to the same site, belong to
/// the same official wnacg preset mirror family, or when either side lacks
/// host provenance (backward compatibility with legacy `WNACG1:`).
bool readingListHostsCompatible(String a, String b) {
  final na = canonicalizeReadingListHost(a);
  final nb = canonicalizeReadingListHost(b);
  if (na.isEmpty || nb.isEmpty || na == nb) {
    return true;
  }
  return host_config.areSameWnacgMirrorFamily(na, nb);
}

/// A single work reference inside a shared reading list.
class SharedWork {
  const SharedWork({
    required this.id,
    required this.title,
    this.sourceHost = '',
  });

  final int id;
  final String title;
  final String sourceHost;

  String get compositeKey =>
      readingListCompositeKey(id, sourceHost: sourceHost);
}

/// Result of single-pass reading list encoding with its normalized works.
class EncodedReadingList {
  const EncodedReadingList({required this.encoded, required this.works});

  final String encoded;
  final List<SharedWork> works;
}

/// Validates, deduplicates, and canonicalizes [works] in a single pass,
/// returning both the compact encoded payload and the normalized work list.
///
/// Uses legacy `WNACG1:` (`[id, title]`, deduped by `id`) when no entry has a
/// non-empty [SharedWork.sourceHost]. Uses `WNACG3:` (`[id, title, host]`,
/// deduped by composite key `host#id`) whenever any entry carries host
/// provenance so cross-site items with the same numeric id are preserved.
EncodedReadingList encodeReadingListWithNormalizedWorks(
  Iterable<SharedWork> works,
) {
  final snapshot = works.toList(growable: false);
  final includeHost = snapshot.any(
    (work) => canonicalizeReadingListHost(work.sourceHost).isNotEmpty,
  );
  if (!includeHost) {
    final seenIds = <int>{};
    final entries = <List<Object>>[];
    final normalizedWorks = <SharedWork>[];
    for (final work in snapshot) {
      _validateId(work.id);
      _validateTitle(work.title);
      if (!seenIds.add(work.id)) {
        continue;
      }
      if (entries.length >= maxSharedWorks) {
        throw const FormatException('列表过大');
      }
      entries.add(<Object>[work.id, work.title]);
      normalizedWorks.add(SharedWork(id: work.id, title: work.title));
    }
    final json = jsonEncode(entries);
    final body = base64Url.encode(utf8.encode(json));
    return EncodedReadingList(
      encoded: '$_prefixV1$body',
      works: List<SharedWork>.unmodifiable(normalizedWorks),
    );
  }

  final seenKeys = <String>{};
  final entries = <List<Object>>[];
  final normalizedWorks = <SharedWork>[];
  for (final work in snapshot) {
    _validateId(work.id);
    _validateTitle(work.title);
    final host = canonicalizeReadingListHost(work.sourceHost);
    final key = readingListCompositeKey(work.id, sourceHost: host);
    if (!seenKeys.add(key)) {
      continue;
    }
    if (entries.length >= maxSharedWorks) {
      throw const FormatException('列表过大');
    }
    entries.add(<Object>[work.id, work.title, host]);
    normalizedWorks.add(
      SharedWork(id: work.id, title: work.title, sourceHost: host),
    );
  }
  final json = jsonEncode(entries);
  final body = base64Url.encode(utf8.encode(json));
  return EncodedReadingList(
    encoded: '$_prefixV3$body',
    works: List<SharedWork>.unmodifiable(normalizedWorks),
  );
}

/// Encodes [works] as a compact, single-line payload.
///
/// Uses legacy `WNACG1:` (`[id, title]`, deduped by `id`) when no entry has a
/// non-empty [SharedWork.sourceHost]. Uses `WNACG3:` (`[id, title, host]`,
/// deduped by composite key `host#id`) whenever any entry carries host
/// provenance so cross-site items with the same numeric id are preserved.
String encodeReadingList(Iterable<SharedWork> works) {
  return encodeReadingListWithNormalizedWorks(works).encoded;
}

/// Decodes a `WNACG1:` or `WNACG3:` reading list payload.
///
/// The input must be exactly one canonical, versioned payload with no wrapper
/// text, whitespace, or extra fields. Duplicate keys keep the first entry.
/// Invalid or over-limit input throws a [FormatException] with a short Chinese
/// reason.
List<SharedWork> decodeReadingList(String text) {
  final bool isV3;
  final String body;
  if (text.startsWith(_prefixV1)) {
    if (text.length > _maxEncodedTextLengthV1) {
      throw const FormatException('列表过大');
    }
    isV3 = false;
    body = text.substring(_prefixV1.length);
  } else if (text.startsWith(_prefixV3)) {
    if (text.length > _maxEncodedTextLengthV3) {
      throw const FormatException('列表过大');
    }
    isV3 = true;
    body = text.substring(_prefixV3.length);
  } else {
    if (text.length > _maxEncodedTextLengthV3) {
      throw const FormatException('列表过大');
    }
    if (text.startsWith('WNACG') && text.contains(':')) {
      throw const FormatException('版本不支持');
    }
    throw const FormatException('分享内容无效');
  }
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
  final seenKeys = <String>{};
  final result = <SharedWork>[];
  for (final entry in decoded) {
    if (entry is! List || entry.length != (isV3 ? 3 : 2)) {
      throw const FormatException('分享内容无效');
    }
    final id = entry[0];
    final title = entry[1];
    if (id is! int || title is! String) {
      throw const FormatException('分享内容无效');
    }
    _validateId(id);
    _validateTitle(title);
    var host = '';
    if (isV3) {
      final rawHost = entry[2];
      if (rawHost is! String) {
        throw const FormatException('分享内容无效');
      }
      if (rawHost.isNotEmpty) {
        host = canonicalizeReadingListHost(rawHost);
        if (host.isEmpty || host != rawHost) {
          throw const FormatException('分享内容无效');
        }
      }
    }
    final key = isV3 ? readingListCompositeKey(id, sourceHost: host) : '$id';
    if (!seenKeys.add(key)) {
      continue;
    }
    result.add(SharedWork(id: id, title: title, sourceHost: host));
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
