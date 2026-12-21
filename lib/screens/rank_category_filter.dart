import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../basic/cates.dart';
import '../basic/entities.dart';
import '../basic/methods.dart';
import 'rank_position_store.dart' show RankPropertyReader, RankPropertyWriter;

/// Maximum number of categories selectable together in ranking filter mode.
/// Bounds per-page server requests when merging multiple include streams.
const int maxRankCategorySelections = 6;

/// Maximum number of concurrent category requests when merging include streams.
const int maxConcurrentRankCategoryRequests = 2;

const int _rankFilterPayloadVersion = 1;

/// Ordered list of selectable ranking categories derived from [catesVnMap],
/// excluding the empty "all comics" entry.
final List<({String id, String label})> rankFilterCategories =
    List<({String id, String label})>.unmodifiable([
      for (final entry in catesVnMap.entries)
        if (entry.key.isNotEmpty) (id: entry.key, label: entry.value),
    ]);

final Map<String, int> _categoryOrderIndex = <String, int>{
  for (var i = 0; i < rankFilterCategories.length; i++)
    rankFilterCategories[i].id: i,
};

/// Filter semantics for selected ranking categories.
///
/// The official ranking endpoint supports only a single `cate-<id>` parameter
/// and does not support server-side negation (`NOT`), and [ComicSimple] does
/// not include category metadata. As a result, [include] merges selected
/// category streams safely, while [exclude] fails closed in the UI rather than
/// returning misleading results.
enum RankCategoryFilterMode { include, exclude }

/// Immutable, validated ranking category filter state.
@immutable
class RankCategoryFilter {
  final RankCategoryFilterMode mode;
  final List<String> categoryIds;

  const RankCategoryFilter._({required this.mode, required this.categoryIds});

  const RankCategoryFilter.none()
    : mode = RankCategoryFilterMode.include,
      categoryIds = const <String>[];

  /// Creates a normalized filter keeping only known category IDs from
  /// [catesVnMap], deduplicated in canonical [rankFilterCategories] order and
  /// bounded to [maxRankCategorySelections].
  factory RankCategoryFilter({
    required RankCategoryFilterMode mode,
    required Iterable<String> categoryIds,
  }) {
    final unique = <String>{};
    for (final raw in categoryIds) {
      final sanitized = sanitizeCateValue(raw);
      if (sanitized.isNotEmpty) {
        unique.add(sanitized);
      }
    }
    final ordered = unique.toList(growable: false)
      ..sort(
        (a, b) =>
            (_categoryOrderIndex[a] ?? 0) - (_categoryOrderIndex[b] ?? 0),
      );
    final bounded = ordered.length > maxRankCategorySelections
        ? ordered.sublist(0, maxRankCategorySelections)
        : ordered;
    if (bounded.isEmpty) {
      return const RankCategoryFilter.none();
    }
    return RankCategoryFilter._(
      mode: mode,
      categoryIds: List<String>.unmodifiable(bounded),
    );
  }

  bool get isActive => categoryIds.isNotEmpty;

  bool get isExcludeBlocked =>
      isActive && mode == RankCategoryFilterMode.exclude;

  String get modeLabel =>
      mode == RankCategoryFilterMode.include ? '包含' : '排除';

  String get cacheKey =>
      isActive ? '${mode.name}:${categoryIds.join(',')}' : '';

  List<String> get categoryLabels => List<String>.unmodifiable([
    for (final id in categoryIds) catesVnMap[id] ?? id,
  ]);

  String get summaryText {
    if (!isActive) return '全部分类';
    final labels = categoryLabels.join('、');
    return '$modeLabel：$labels';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'v': _rankFilterPayloadVersion,
    'mode': mode.name,
    'categories': categoryIds,
  };

  String toEncodedJson() => jsonEncode(toJson());

  static RankCategoryFilter? tryParseJson(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map<Object?, Object?>) return null;
      if (decoded['v'] != _rankFilterPayloadVersion) return null;
      final modeRaw = decoded['mode'];
      final mode = switch (modeRaw) {
        'include' => RankCategoryFilterMode.include,
        'exclude' => RankCategoryFilterMode.exclude,
        _ => null,
      };
      if (mode == null) return null;
      final categoriesRaw = decoded['categories'];
      if (categoriesRaw is! List<Object?>) return null;
      final ids = <String>[
        for (final item in categoriesRaw)
          if (item is String) item,
      ];
      return RankCategoryFilter(mode: mode, categoryIds: ids);
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RankCategoryFilter &&
          mode == other.mode &&
          listEquals(categoryIds, other.categoryIds);

  @override
  int get hashCode => Object.hash(mode, Object.hashAll(categoryIds));
}

/// Builds a collision-free property key isolated by host [origin].
String rankCategoryFilterPropertyKey({required String origin}) {
  final normalizedOrigin = origin.trim().toLowerCase();
  return 'rank.category_filter.v1:${Uri.encodeComponent(normalizedOrigin)}';
}

Future<String> _defaultReadFilterProperty(String key) =>
    methods.loadProperty(k: key);

Future<void> _defaultWriteFilterProperty(String key, String value) =>
    methods.saveProperty(k: key, v: value);

/// Persists ranking category filter preferences per host in local properties.
class RankCategoryFilterStore {
  final RankPropertyReader _readProperty;
  final RankPropertyWriter _writeProperty;

  const RankCategoryFilterStore({
    RankPropertyReader readProperty = _defaultReadFilterProperty,
    RankPropertyWriter writeProperty = _defaultWriteFilterProperty,
  }) : _readProperty = readProperty,
       _writeProperty = writeProperty;

  Future<RankCategoryFilter> load({required String origin}) async {
    final key = rankCategoryFilterPropertyKey(origin: origin);
    final raw = await _readProperty(key);
    return RankCategoryFilter.tryParseJson(raw) ??
        const RankCategoryFilter.none();
  }

  Future<void> save({
    required String origin,
    required RankCategoryFilter filter,
  }) async {
    final key = rankCategoryFilterPropertyKey(origin: origin);
    if (!filter.isActive) {
      await _writeProperty(key, '');
      return;
    }
    await _writeProperty(key, filter.toEncodedJson());
  }

  Future<void> clear({required String origin}) async {
    final key = rankCategoryFilterPropertyKey(origin: origin);
    await _writeProperty(key, '');
  }
}

/// Result of fetching a single ranking page under a [RankCategoryFilter].
class RankFilteredPageResult {
  final FetchComicResult page;
  final int requestedStreams;
  final int failedStreams;
  final bool excludeBlocked;

  const RankFilteredPageResult({
    required this.page,
    this.requestedStreams = 1,
    this.failedStreams = 0,
    this.excludeBlocked = false,
  });

  bool get hasPartialFailure => failedStreams > 0 && failedStreams < requestedStreams;
}

/// Merges multiple ranking category pages in deterministic round-robin order,
/// deduplicating by [ComicSimple.id] and keeping the first occurrence.
List<ComicSimple> mergeRankCategoryPages(List<List<ComicSimple>> streams) {
  if (streams.isEmpty) return const <ComicSimple>[];
  var maxLen = 0;
  for (final stream in streams) {
    if (stream.length > maxLen) {
      maxLen = stream.length;
    }
  }
  final seen = <int>{};
  final merged = <ComicSimple>[];
  for (var index = 0; index < maxLen; index++) {
    for (final stream in streams) {
      if (index >= stream.length) continue;
      final comic = stream[index];
      if (seen.add(comic.id)) {
        merged.add(comic);
      }
    }
  }
  return merged;
}

/// Fetches a ranking page according to [filter].
///
/// - When [filter] is inactive, calls [fetchStream] once with `category = null`.
/// - When [filter.mode] is [RankCategoryFilterMode.exclude] and active, fails
///   closed without issuing misleading network requests.
/// - When [filter.mode] is [RankCategoryFilterMode.include], fetches selected
///   category streams with concurrency bounded by [maxConcurrency] and merges
///   them deterministically with deduplication by comic ID.
Future<RankFilteredPageResult> fetchFilteredRankPage({
  required RankCategoryFilter filter,
  required int page,
  required Future<FetchComicResult> Function(int page, String? category)
      fetchStream,
  int maxConcurrency = maxConcurrentRankCategoryRequests,
}) async {
  if (!filter.isActive) {
    final result = await fetchStream(page, null);
    return RankFilteredPageResult(page: result);
  }
  if (filter.isExcludeBlocked) {
    return const RankFilteredPageResult(
      page: FetchComicResult(
        comics: <ComicSimple>[],
        currentPage: 1,
        maxPage: 1,
      ),
      requestedStreams: 0,
      excludeBlocked: true,
    );
  }
  final ids = filter.categoryIds;
  if (ids.length == 1) {
    final result = await fetchStream(page, ids.single);
    return RankFilteredPageResult(page: result);
  }

  final concurrency = maxConcurrency.clamp(1, maxConcurrentRankCategoryRequests);
  final results = List<FetchComicResult?>.filled(ids.length, null);
  Object? firstError;
  StackTrace? firstStackTrace;
  var failedCount = 0;

  for (var start = 0; start < ids.length; start += concurrency) {
    final end = (start + concurrency < ids.length)
        ? start + concurrency
        : ids.length;
    await Future.wait<void>([
      for (var i = start; i < end; i++)
        () async {
          try {
            results[i] = await fetchStream(page, ids[i]);
          } catch (error, stackTrace) {
            failedCount++;
            firstError ??= error;
            firstStackTrace ??= stackTrace;
          }
        }(),
    ]);
  }

  if (failedCount == ids.length) {
    Error.throwWithStackTrace(
      firstError ?? StateError('All category streams failed'),
      firstStackTrace ?? StackTrace.current,
    );
  }

  final streams = <List<ComicSimple>>[];
  var maxPage = 1;
  for (final result in results) {
    if (result == null) continue;
    streams.add(result.comics);
    if (result.maxPage > maxPage) {
      maxPage = result.maxPage;
    }
  }
  final merged = mergeRankCategoryPages(streams);
  return RankFilteredPageResult(
    page: FetchComicResult(
      comics: merged,
      currentPage: page,
      maxPage: maxPage,
    ),
    requestedStreams: ids.length,
    failedStreams: failedCount,
  );
}
