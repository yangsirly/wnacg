import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';

/// Classification of whether a comic is already Chinese-translated.
enum ComicTranslationStatus {
  /// Confirmed Chinese / Chinese-translated comic: AI translation should be hidden.
  chineseTranslated,

  /// Confirmed untranslated / raw / non-Chinese comic: AI translation stays visible.
  untranslated,

  /// Insufficient or ambiguous metadata: preserve AI translation ("未知保留").
  unknown,
}

/// Pure, explainable decision for whether AI translation should be shown.
class ComicTranslationDecision {
  final ComicTranslationStatus status;
  final String reason;

  const ComicTranslationDecision({
    required this.status,
    required this.reason,
  });

  /// `false` only when confirmed Chinese-translated; `true` for untranslated and unknown.
  bool get translationAvailable =>
      status != ComicTranslationStatus.chineseTranslated;

  bool get isChineseTranslated =>
      status == ComicTranslationStatus.chineseTranslated;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComicTranslationDecision &&
          runtimeType == other.runtimeType &&
          status == other.status &&
          reason == other.reason;

  @override
  int get hashCode => Object.hash(status, reason);

  @override
  String toString() =>
      'ComicTranslationDecision(status: $status, reason: $reason)';
}

/// Property key in SQLite `properties` storing only compact `comicId -> "zh"|"raw"`
/// entries (never titles, tags, or descriptions) for standalone quick-resume.
const String comicTranslationStatusCachePropertyKey =
    'comic_translation_status_cache_v1';

/// Small LRU cap so updates stay tiny and never mirror full reading history.
const int _maxCachedStatusEntries = 32;

const ComicTranslationDecision _unknownDecision = ComicTranslationDecision(
  status: ComicTranslationStatus.unknown,
  reason: 'unknown_preserve',
);

final LinkedHashMap<int, ComicTranslationStatus> _memoryCache =
    LinkedHashMap<int, ComicTranslationStatus>();
String? _loadedDataDirPath;
Future<bool>? _diskLoadFuture;
Future<void>? _cacheWriteLock;
int _invalidationEpoch = 0;

/// Monotonic counter bumped on clear/remove/reset to cancel stale async writes.
int get comicTranslationCacheEpoch => _invalidationEpoch;

/// Clears the in-memory cache (for tests or storage switches).
void resetComicTranslationStatusMemoryCache() {
  _invalidationEpoch++;
  _memoryCache.clear();
  _loadedDataDirPath = null;
  _diskLoadFuture = null;
}

/// Synchronous in-memory lookup for a previously evaluated comic status.
ComicTranslationStatus? peekCachedComicTranslationStatus(int comicId) {
  if (comicId <= 0) return null;
  final currentPath = _currentDataDirPath();
  if (currentPath != null &&
      _loadedDataDirPath != null &&
      _loadedDataDirPath != currentPath) {
    _memoryCache.clear();
    _loadedDataDirPath = null;
    _diskLoadFuture = null;
  }
  return _memoryCache[comicId];
}

/// Loads the persisted status for [comicId] from memory or SQLite `properties`.
Future<ComicTranslationStatus?> loadCachedComicTranslationStatus(
  int comicId,
) async {
  if (comicId <= 0) return null;
  await _ensureDiskCacheLoaded();
  return _memoryCache[comicId];
}

/// Records a definitive [status] (`chineseTranslated` or `untranslated`) for
/// [comicId]. Drops stale writes when a clear/remove happened after [expectedEpoch].
Future<void> saveCachedComicTranslationStatus(
  int comicId,
  ComicTranslationStatus status, {
  int? expectedEpoch,
}) async {
  if (comicId <= 0 || status == ComicTranslationStatus.unknown) return;
  final startEpoch = expectedEpoch ?? _invalidationEpoch;
  if (_invalidationEpoch != startEpoch) return;

  await _runCacheWrite(() async {
    if (_invalidationEpoch != startEpoch) return;
    await _ensureDiskCacheLoaded();
    if (_invalidationEpoch != startEpoch) return;
    final existing = _memoryCache[comicId];
    _memoryCache.remove(comicId);
    _memoryCache[comicId] = status;
    while (_memoryCache.length > _maxCachedStatusEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
    if (existing == status && _currentDataDirPath() != null) return;
    await _persistCacheBestEffort();
  });
}

/// Persists a standalone comic's status only when detail metadata adds a
/// Chinese-translated signal that [comic.title] alone cannot infer; removes
/// any stale cached entry otherwise to avoid unnecessary disk writes/footprint.
Future<void> syncStandaloneComicTranslationCache({
  required ComicSimple comic,
  required ComicTranslationDecision decision,
  int? expectedEpoch,
}) {
  final titleOnly = detectComicTranslation(title: comic.title).status;
  if (decision.status == ComicTranslationStatus.chineseTranslated &&
      titleOnly == ComicTranslationStatus.unknown) {
    return saveCachedComicTranslationStatus(
      comic.id,
      decision.status,
      expectedEpoch: expectedEpoch,
    );
  }
  if (peekCachedComicTranslationStatus(comic.id) != null) {
    return removeCachedComicTranslationStatus(comic.id);
  }
  return Future<void>.value();
}

/// Removes a single comic entry from the cache (e.g. when its history is deleted).
Future<void> removeCachedComicTranslationStatus(int comicId) async {
  if (comicId <= 0) return;
  _invalidationEpoch++;
  final removedSync = _memoryCache.remove(comicId) != null;
  await _runCacheWrite(() async {
    await _ensureDiskCacheLoaded();
    final removedAfterLoad = _memoryCache.remove(comicId) != null;
    if (removedSync || removedAfterLoad) {
      await _persistCacheBestEffort();
    }
  });
}

/// Prunes cached IDs that no longer exist in `view_log` (e.g. after auto-expiry).
Future<void> pruneCachedComicTranslationStatusesAgainstViewLog() async {
  await _runCacheWrite(() async {
    if (_currentDataDirPath() == null) return;
    final trimmedOnLoad = await _ensureDiskCacheLoaded();
    if (_memoryCache.isEmpty) {
      if (trimmedOnLoad) await _persistCacheBestEffort();
      return;
    }
    try {
      final ids = _memoryCache.keys.toList(growable: false);
      final placeholders = List<String>.filled(ids.length, '?').join(', ');
      final rows = await storage.db.rawQuery(
        'SELECT comic_id FROM view_log WHERE comic_id IN ($placeholders)',
        ids,
      );
      final aliveIds = <int>{
        for (final row in rows)
          if (row['comic_id'] is num) (row['comic_id'] as num).toInt(),
      };
      var changed = trimmedOnLoad;
      for (final id in ids) {
        if (!aliveIds.contains(id)) {
          _memoryCache.remove(id);
          changed = true;
        }
      }
      if (changed) {
        _invalidationEpoch++;
        await _persistCacheBestEffort();
      }
    } catch (_) {
      // Best-effort cleanup; ignore when storage is closing/uninitialized.
    }
  });
}

/// Clears all persisted and in-memory cached statuses (e.g. on clearHistory).
Future<void> clearCachedComicTranslationStatuses() async {
  _invalidationEpoch++;
  _memoryCache.clear();
  await _runCacheWrite(() async {
    _memoryCache.clear();
    _diskLoadFuture = null;
    _loadedDataDirPath = _currentDataDirPath();
    if (_loadedDataDirPath == null) return;
    try {
      await storage.writeProperty(comicTranslationStatusCachePropertyKey, '');
    } catch (_) {}
  });
}

Future<void> _runCacheWrite(Future<void> Function() action) async {
  final previous = _cacheWriteLock;
  final current = Completer<void>();
  _cacheWriteLock = current.future;
  try {
    if (previous != null) await previous;
    await action();
  } finally {
    if (identical(_cacheWriteLock, current.future)) _cacheWriteLock = null;
    if (!current.isCompleted) current.complete();
  }
}

String? _currentDataDirPath() {
  try {
    return storage.dataDir.path;
  } on StateError {
    return null;
  }
}

Future<bool> _ensureDiskCacheLoaded() async {
  final currentPath = _currentDataDirPath();
  if (currentPath == null) return false;
  if (_loadedDataDirPath == currentPath && _diskLoadFuture == null) {
    return false;
  }
  if (_loadedDataDirPath == currentPath && _diskLoadFuture != null) {
    return _diskLoadFuture!;
  }
  _memoryCache.clear();
  _loadedDataDirPath = currentPath;
  final loadEpoch = _invalidationEpoch;

  final future = () async {
    var trimmed = false;
    try {
      final raw = await storage.readProperty(comicTranslationStatusCachePropertyKey);
      if (_invalidationEpoch != loadEpoch || _loadedDataDirPath != currentPath) {
        return false;
      }
      final decoded = raw.trim().isEmpty ? null : jsonDecode(raw);
      if (decoded is Map) {
        for (final entry in decoded.entries) {
          final id = int.tryParse('${entry.key}');
          if (id == null || id <= 0) continue;
          final value = '${entry.value}'.trim().toLowerCase();
          if (value == 'zh') {
            _memoryCache[id] = ComicTranslationStatus.chineseTranslated;
          } else if (value == 'raw') {
            _memoryCache[id] = ComicTranslationStatus.untranslated;
          }
        }
        while (_memoryCache.length > _maxCachedStatusEntries) {
          _memoryCache.remove(_memoryCache.keys.first);
          trimmed = true;
        }
      }
    } catch (_) {
      // Ignore malformed cache entries; unknown defaults to visible.
    }
    return trimmed;
  }();

  _diskLoadFuture = future;
  try {
    return await future;
  } finally {
    if (identical(_diskLoadFuture, future)) _diskLoadFuture = null;
  }
}

Future<void> _persistCacheBestEffort() async {
  if (_currentDataDirPath() == null) return;
  try {
    final encoded = _memoryCache.isEmpty
        ? ''
        : jsonEncode(<String, String>{
            for (final entry in _memoryCache.entries)
              '${entry.key}':
                  entry.value == ComicTranslationStatus.chineseTranslated
                      ? 'zh'
                      : 'raw',
          });
    await storage.writeProperty(comicTranslationStatusCachePropertyKey, encoded);
  } catch (_) {}
}

/// Evaluates translation visibility for a comic (or chapter within a [series])
/// using only already-available metadata without network calls.
ComicTranslationDecision resolveComicTranslationDecision({
  required ComicSimple comic,
  ComicInfo? comicInfo,
  ComicSimple? series,
  ComicInfo? seriesInfo,
  ComicTranslationStatus? cachedStatus,
}) {
  return detectComicTranslation(
    title: comic.title,
    labels: comicInfo?.labels ?? const <String>[],
    tags: comicInfo?.tags ?? const <String>[],
    seriesTitle: series?.title,
    seriesLabels: seriesInfo?.labels ?? const <String>[],
    seriesTags: seriesInfo?.tags ?? const <String>[],
    cachedStatus: comicInfo == null ? cachedStatus : null,
  );
}

/// Convenience boolean wrapper returning whether AI translation remains available.
bool isAiTranslationAvailableForComic({
  required ComicSimple comic,
  ComicInfo? comicInfo,
  ComicSimple? series,
  ComicInfo? seriesInfo,
  ComicTranslationStatus? cachedStatus,
}) {
  return resolveComicTranslationDecision(
    comic: comic,
    comicInfo: comicInfo,
    series: series,
    seriesInfo: seriesInfo,
    cachedStatus: cachedStatus,
  ).translationAvailable;
}

/// Pure-Dart detector for whether a comic is already Chinese-translated.
///
/// Priority within a scope:
/// 1. Hard raw/untranslated negation (`未汉化`, `生肉`, `raw`, etc.) -> untranslated.
/// 2. Structured site category (`分類：...／漢化` vs `分類：...／日語|English`).
/// 3. Explicit language/scanlation tags and canonical bracketed title markers.
/// 4. Optional [cachedStatus] fallback when own metadata is unknown.
/// 5. Series metadata fallback when chapter metadata is unknown; unknown preserves AI.
ComicTranslationDecision detectComicTranslation({
  String? title,
  Iterable<String> labels = const <String>[],
  Iterable<String> tags = const <String>[],
  String? seriesTitle,
  Iterable<String> seriesLabels = const <String>[],
  Iterable<String> seriesTags = const <String>[],
  ComicTranslationStatus? cachedStatus,
}) {
  final own = _evaluateScope(
    title: title,
    labels: labels,
    tags: tags,
    scope: 'comic',
  );
  if (own.status != ComicTranslationStatus.unknown) return own;

  if (cachedStatus != null && cachedStatus != ComicTranslationStatus.unknown) {
    return ComicTranslationDecision(
      status: cachedStatus,
      reason: 'cached_status:${cachedStatus.name}',
    );
  }
  if ((seriesTitle != null && seriesTitle.trim().isNotEmpty) ||
      seriesLabels.isNotEmpty ||
      seriesTags.isNotEmpty) {
    final inherited = _evaluateScope(
      title: seriesTitle,
      labels: seriesLabels,
      tags: seriesTags,
      scope: 'series',
    );
    if (inherited.status != ComicTranslationStatus.unknown) return inherited;
  }
  return _unknownDecision;
}

/// Ordered by conservatism within a source: hardNegation > negative > positive > none.
enum _TokenSignal { none, positive, negative, hardNegation }

_TokenSignal _maxSignal(_TokenSignal a, _TokenSignal b) =>
    b.index > a.index ? b : a;

ComicTranslationDecision _evaluateScope({
  String? title,
  Iterable<String> labels = const <String>[],
  Iterable<String> tags = const <String>[],
  required String scope,
}) {
  ComicTranslationDecision dec(ComicTranslationStatus status, String tag) =>
      ComicTranslationDecision(status: status, reason: '$scope:$tag');

  final labelSig = _scanCategoryLabels(labels);
  final tagSig = _scanTags(tags);
  final titleSig = _scanTitle(title);

  // 1. Hard negation anywhere in this scope always preserves AI translation.
  if (labelSig == _TokenSignal.hardNegation) {
    return dec(ComicTranslationStatus.untranslated, 'label_negation');
  }
  if (tagSig == _TokenSignal.hardNegation) {
    return dec(ComicTranslationStatus.untranslated, 'tag_negation');
  }
  if (titleSig == _TokenSignal.hardNegation) {
    return dec(ComicTranslationStatus.untranslated, 'title_negation');
  }

  // 2. Structured site category labels (`分類：...`) are authoritative.
  if (labelSig == _TokenSignal.negative) {
    return dec(ComicTranslationStatus.untranslated, 'category_non_chinese');
  }
  if (labelSig == _TokenSignal.positive) {
    return dec(ComicTranslationStatus.chineseTranslated, 'category_chinese');
  }

  // 3. Explicit language/scanlation tags and canonical bracketed title markers.
  if (tagSig == _TokenSignal.negative) {
    return dec(ComicTranslationStatus.untranslated, 'tag_non_chinese');
  }
  if (titleSig == _TokenSignal.negative) {
    return dec(ComicTranslationStatus.untranslated, 'title_non_chinese');
  }
  if (tagSig == _TokenSignal.positive) {
    return dec(ComicTranslationStatus.chineseTranslated, 'tag_chinese');
  }
  if (titleSig == _TokenSignal.positive) {
    return dec(ComicTranslationStatus.chineseTranslated, 'title_chinese_marker');
  }
  return _unknownDecision;
}

_TokenSignal _scanCategoryLabels(Iterable<String> labels) {
  var signal = _TokenSignal.none;
  for (final raw in labels) {
    final norm = _normalizeText(raw);
    if (norm.isEmpty) continue;
    final prefix = _categoryPrefixPattern.firstMatch(norm);
    final body = prefix != null
        ? norm.substring(prefix.end).trim()
        : (_standaloneCategoryPattern.hasMatch(norm) ? norm : '');
    if (body.isEmpty) continue;
    for (final seg in body.split(_categorySplitPattern)) {
      signal = _maxSignal(signal, _classifyToken(seg.trim()));
    }
  }
  return signal;
}

_TokenSignal _scanTags(Iterable<String> tags) {
  var signal = _TokenSignal.none;
  for (final raw in tags) {
    signal = _maxSignal(signal, _classifyToken(_normalizeText(raw)));
  }
  return signal;
}

_TokenSignal _scanTitle(String? title) {
  if (title == null || title.trim().isEmpty) return _TokenSignal.none;
  var signal = _TokenSignal.none;
  for (final segment in _extractBracketSegments(title)) {
    final norm = _normalizeText(segment);
    if (norm.isEmpty || _aiOnlyPattern.hasMatch(norm)) continue;
    final whole = _classifyToken(norm);
    if (whole == _TokenSignal.hardNegation) {
      signal = _TokenSignal.hardNegation;
    } else if (_bracketInnerSplitPattern.hasMatch(norm)) {
      for (final sub in norm.split(_bracketInnerSplitPattern)) {
        signal = _maxSignal(signal, _classifyToken(sub.trim()));
      }
    } else {
      signal = _maxSignal(signal, whole);
    }
  }
  return signal;
}

_TokenSignal _classifyToken(String norm) {
  if (norm.isEmpty || _aiOnlyPattern.hasMatch(norm)) {
    return _TokenSignal.none;
  }
  if (_isHardNegation(norm)) return _TokenSignal.hardNegation;
  if (_nonChineseLanguageTokens.contains(norm)) return _TokenSignal.negative;
  if (_positiveExactTokens.contains(norm) ||
      _zhLocalePattern.hasMatch(norm) ||
      (norm.length <= 32 && _scanlationSuffixes.any(norm.endsWith))) {
    return _TokenSignal.positive;
  }
  return _TokenSignal.none;
}

/// Extracts text inside canonical bracket pairs (`[]`, `【】`, `［］`, `()`, `（）`,
/// `「」`, `『』`) so ordinary unbracketed Chinese titles are never scanned.
List<String> _extractBracketSegments(String input) {
  final results = <String>[];
  final stack = <({int openCode, int start})>[];
  for (var i = 0; i < input.length; i++) {
    final code = input.codeUnitAt(i);
    if (_openBrackets.contains(code)) {
      stack.add((openCode: code, start: i + 1));
      continue;
    }
    final expectedOpen = _closeToOpenBracket[code];
    if (expectedOpen == null || stack.isEmpty) continue;
    for (var j = stack.length - 1; j >= 0; j--) {
      if (stack[j].openCode == expectedOpen) {
        final content = input.substring(stack[j].start, i).trim();
        if (content.isNotEmpty) results.add(content);
        stack.removeRange(j, stack.length);
        break;
      }
    }
  }
  return results;
}

const Map<int, int> _closeToOpenBracket = <int, int>{
  0x005D: 0x005B, // ] -> [
  0x3011: 0x3010, // 】 -> 【
  0xFF3D: 0xFF3B, // ］ -> ［
  0x0029: 0x0028, // ) -> (
  0xFF09: 0xFF08, // ） -> （
  0x300D: 0x300C, // 」 -> 「
  0x300F: 0x300E, // 』 -> 『
};
final Set<int> _openBrackets = _closeToOpenBracket.values.toSet();

final RegExp _categoryPrefixPattern = RegExp(r'^(?:分类|类别)\s*:\s*');
final RegExp _standaloneCategoryPattern =
    RegExp(r'^(?:同人志|单行本|杂志|3d|韩漫).*[/\-|·—>]');
final RegExp _categorySplitPattern = RegExp(r'\s*[/\-|·—>]+\s*');
final RegExp _bracketInnerSplitPattern = RegExp(r'\s*[/|+、,·&;]+\s*');
final RegExp _whitespaceCollapsePattern = RegExp(r'\s+');
final RegExp _zhLocalePattern = RegExp(r'^zh[-_](?:cn|tw|hk|hans|hant)$');

final RegExp _aiOnlyPattern = RegExp(
  r'^(?:ai(?:翻译|译文|机翻)|机翻|hasmtr|mtr)$'
  r'|(?:已有|仅)ai(?:已有)?(?:翻译|译文)|ai已有(?:翻译|译文)|仅机翻译文',
);

final RegExp _hardNegationPattern = RegExp(
  r'(?:未|无|非|不|求|待|禁|没有|还没|尚未|暂未)汉化'
  r'|(?:未|无|非|求|待)翻译|未中文化|(?:无|非)中文'
  r'|(?:^|[\s_\-/])(?:raw|jp\s*raw|untranslated|no\s*tl|no\s*translation)(?:$|[\s_\-/])',
);

bool _isHardNegation(String norm) {
  if (_hardNegationPattern.hasMatch(norm) || norm == '韩肉' || norm == '英肉') {
    return true;
  }
  // `生肉` indicates raw unless explicitly turned into `生肉自汉化`/`生肉汉化`.
  return norm.contains('生肉') && !norm.contains('汉化') && !norm.contains('翻译');
}

const Set<String> _nonChineseLanguageTokens = <String>{
  '日语', '日文', '日本语', '日语版', '日文版', '日文原版', '日语原版',
  '英语', '英文', '英语版', '英文版',
  '韩语', '韩文', '韩语版', '韩文版', '韩国语', '한국어',
  'english', 'english translated', 'english translation', 'eng',
  'japanese', 'jp', 'jpn', 'korean', 'kr', 'kor',
};

const Set<String> _positiveExactTokens = <String>{
  '中文', '中文版', '中国语', '中文译本', '汉译',
  '繁中', '简中', '繁中版', '简中版',
  '繁体', '简体', '繁体版', '简体版', '繁体中文', '简体中文',
  '官中', '官方中文', '台版中文', '港台中文',
  '中日双语', '日汉双语',
  'chinese', 'chinese translated', 'chinese translation', 'chs', 'cht',
};

const List<String> _scanlationSuffixes = <String>[
  '汉化', '汉化组', '汉化社', '汉化部', '汉化菌', '汉化版',
  '个汉', '中译', '中译版', '中文翻译', '中国翻译',
];

/// Synchronous Traditional/Shinjitai -> Simplified + half-width ASCII normalizer.
String _normalizeText(String input) {
  if (input.isEmpty) return '';
  final sb = StringBuffer();
  for (final rune in input.runes) {
    if (rune == 0x3000) {
      sb.writeCharCode(0x20);
    } else if (rune >= 0xFF01 && rune <= 0xFF5E) {
      final ascii = rune - 0xFEE0;
      sb.writeCharCode(ascii >= 0x41 && ascii <= 0x5A ? ascii + 32 : ascii);
    } else if (rune >= 0x41 && rune <= 0x5A) {
      sb.writeCharCode(rune + 32);
    } else {
      sb.writeCharCode(_tradToSimpCodeUnits[rune] ?? rune);
    }
  }
  return sb.toString().trim().replaceAll(_whitespaceCollapsePattern, ' ');
}

const Map<String, String> _tradToSimpChars = <String, String>{
  '漢': '汉', '譯': '译', '訳': '译', '語': '语', '國': '国', '體': '体',
  '簡': '简', '個': '个', '組': '组', '機': '机', '無': '无', '雜': '杂',
  '雑': '杂', '誌': '志', '單': '单', '単': '单', '類': '类', '別': '别',
  '韓': '韩', '雙': '双', '臺': '台', '沒': '没', '還': '还', '僅': '仅',
  '暫': '暂', '碼': '码',
};

final Map<int, int> _tradToSimpCodeUnits = <int, int>{
  for (final e in _tradToSimpChars.entries)
    e.key.codeUnitAt(0): e.value.codeUnitAt(0),
};
