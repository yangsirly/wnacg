import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart'
    show kIsWeb, visibleForTesting;
import 'package:sqflite/sqflite.dart' show Database;
import 'package:wnacg/backend/storage.dart';

/// Matches real browsing-history entries in `view_log` (same filter as
/// `lib/backend/history.dart`), excluding metadata-less chapter-progress rows.
const String _realHistoryWhereClause =
    "viewed_at > 0 AND (title != '' OR cover != '')";

/// Filtered query over `recommend_tag_cache` scoped to viewed comics and
/// non-deleting downloads so SQLite uses `idx_recommend_tag_cache_work_id`.
@visibleForTesting
const String readingStatsTagCacheQuerySql =
    '''
  SELECT work_id, page_count, tags_json
  FROM $recommendTagCacheTable
  WHERE work_id IN (
    SELECT comic_id FROM view_log WHERE $_realHistoryWhereClause
    UNION
    SELECT id FROM downloads WHERE deleting = 0
  )
''';

/// Combined `downloadRows` + `tagCacheRows` row count above which pure-Dart
/// aggregation and JSON tag decoding is offloaded to a background isolate.
const int readingStatsIsolateOffloadRows = 64;

/// Download status value representing a completed download (`downloadStatusSuccess`).
const int _completedDownloadStatus = 1;

/// Default number of top local tags returned in [ReadingStatsSnapshot.topTags].
const int defaultTopTagsLimit = 5;

/// Number of calendar months included in [ReadingStatsSnapshot.monthlyCounts].
const int readingStatsMonthWindow = 12;

/// Local tag occurrence count aggregated across cached comic metadata.
class TagFrequency {
  final String tag;
  final int count;

  const TagFrequency({required this.tag, required this.count});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TagFrequency && tag == other.tag && count == other.count;

  @override
  int get hashCode => Object.hash(tag, count);

  @override
  String toString() => 'TagFrequency(tag: $tag, count: $count)';
}

/// Reading count bucket for a single calendar month (`year`-`month`).
class MonthlyReadingCount {
  final int year;
  final int month;
  final int count;

  const MonthlyReadingCount({
    required this.year,
    required this.month,
    required this.count,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MonthlyReadingCount &&
          year == other.year &&
          month == other.month &&
          count == other.count;

  @override
  int get hashCode => Object.hash(year, month, count);

  @override
  String toString() =>
      'MonthlyReadingCount(year: $year, month: $month, count: $count)';
}

/// Immutable snapshot of on-demand local reading statistics computed from
/// existing SQLite tables without network requests or schema changes.
class ReadingStatsSnapshot {
  final int totalComicsRead;
  final int completedCount;
  final int inProgressCount;
  final int unknownCompletionCount;
  final int estimatedPagesRead;
  final int completedDownloadsCount;
  final int cachedDownloadSizeBytes;
  final int uncachedDownloadSizeCount;
  final int bookmarkCount;
  final List<TagFrequency> topTags;
  final List<MonthlyReadingCount> monthlyCounts;
  final DateTime computedAt;

  const ReadingStatsSnapshot({
    required this.totalComicsRead,
    required this.completedCount,
    required this.inProgressCount,
    required this.unknownCompletionCount,
    required this.estimatedPagesRead,
    required this.completedDownloadsCount,
    required this.cachedDownloadSizeBytes,
    required this.uncachedDownloadSizeCount,
    required this.bookmarkCount,
    required this.topTags,
    required this.monthlyCounts,
    required this.computedAt,
  });

  bool get isEmpty =>
      totalComicsRead == 0 &&
      completedDownloadsCount == 0 &&
      bookmarkCount == 0 &&
      topTags.isEmpty;

  bool get hasAnyMonthlyActivity => monthlyCounts.any((m) => m.count > 0);
}

int _asInt(Object? value, [int fallback = 0]) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value.trim()) ?? fallback;
  }
  return fallback;
}

List<String> _decodeTagsJson(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) {
    return const <String>[];
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) {
      return const <String>[];
    }
    final result = <String>[];
    for (final item in decoded) {
      if (item is String) {
        final trimmed = item.trim();
        if (trimmed.isNotEmpty) {
          result.add(trimmed);
        }
      }
    }
    return result;
  } catch (_) {
    return const <String>[];
  }
}

class _ReadingStatsAggregationInput {
  const _ReadingStatsAggregationInput({
    required this.historyRows,
    required this.downloadRows,
    required this.tagCacheRows,
    required this.bookmarkCount,
    required this.now,
    required this.topTagsLimit,
  });

  final List<Map<String, Object?>> historyRows;
  final List<Map<String, Object?>> downloadRows;
  final List<Map<String, Object?>> tagCacheRows;
  final int bookmarkCount;
  final DateTime now;
  final int topTagsLimit;
}

ReadingStatsSnapshot _aggregateLocalReadingStats(
  _ReadingStatsAggregationInput input,
) {
  final historyRows = input.historyRows;
  final downloadRows = input.downloadRows;
  final tagCacheRows = input.tagCacheRows;
  final bookmarkCount = input.bookmarkCount;
  final now = input.now;
  final topTagsLimit = input.topTagsLimit;

  // Build known page_count map (downloads preferred over recommend_tag_cache)
  // and per-comic deduplicated tag sets.
  final knownPageCounts = <int, int>{};
  final tagsByComicId = <int, Set<String>>{};

  var completedDownloadsCount = 0;
  var cachedDownloadSizeBytes = 0;
  var uncachedDownloadSizeCount = 0;

  for (final row in downloadRows) {
    final comicId = _asInt(row['id'], -1);
    final status = _asInt(row['status']);
    final pageCount = _asInt(row['page_count']);
    final sizeBytes = _asInt(row['size_bytes'], -1);

    if (comicId > 0 && pageCount > 0) {
      knownPageCounts[comicId] = pageCount;
    }
    if (status == _completedDownloadStatus) {
      completedDownloadsCount++;
      if (sizeBytes >= 0) {
        cachedDownloadSizeBytes += sizeBytes;
      } else {
        uncachedDownloadSizeCount++;
      }
    }
    if (comicId > 0) {
      final tags = _decodeTagsJson(row['tags_json']);
      if (tags.isNotEmpty) {
        tagsByComicId.putIfAbsent(comicId, () => <String>{}).addAll(tags);
      }
    }
  }

  for (final row in tagCacheRows) {
    final workId = _asInt(row['work_id'], -1);
    if (workId <= 0) {
      continue;
    }
    final pageCount = _asInt(row['page_count']);
    if (pageCount > 0) {
      final existing = knownPageCounts[workId];
      if (existing == null || pageCount > existing) {
        knownPageCounts[workId] = pageCount;
      }
    }
    final tags = _decodeTagsJson(row['tags_json']);
    if (tags.isNotEmpty) {
      tagsByComicId.putIfAbsent(workId, () => <String>{}).addAll(tags);
    }
  }

  // Prepare last-12-months calendar buckets ending with `now`.
  final monthKeys = <(int, int)>[];
  final monthCounts = <(int, int), int>{};
  for (var offset = readingStatsMonthWindow - 1; offset >= 0; offset--) {
    final dt = DateTime(now.year, now.month - offset, 1);
    final key = (dt.year, dt.month);
    monthKeys.add(key);
    monthCounts[key] = 0;
  }

  var completedCount = 0;
  var inProgressCount = 0;
  var unknownCompletionCount = 0;
  var estimatedPagesRead = 0;

  for (final row in historyRows) {
    final comicId = _asInt(row['comic_id'], -1);
    final lastPage = _asInt(row['last_page'], -1);
    final viewedAt = _asInt(row['viewed_at']);
    final knownPages = comicId > 0 ? knownPageCounts[comicId] : null;

    if (knownPages != null && knownPages > 0) {
      if (lastPage >= knownPages - 1 && viewedAt > 0) {
        completedCount++;
      } else {
        inProgressCount++;
      }
    } else {
      unknownCompletionCount++;
    }

    if (lastPage >= 0) {
      var pagesForEntry = lastPage + 1;
      if (knownPages != null && knownPages > 0 && pagesForEntry > knownPages) {
        pagesForEntry = knownPages;
      }
      estimatedPagesRead += pagesForEntry;
    }

    if (viewedAt > 0) {
      final viewedDt = DateTime.fromMillisecondsSinceEpoch(viewedAt);
      final bucketKey = (viewedDt.year, viewedDt.month);
      final current = monthCounts[bucketKey];
      if (current != null) {
        monthCounts[bucketKey] = current + 1;
      }
    }
  }

  // Aggregate tag frequencies across unique comics.
  final tagFrequencies = <String, int>{};
  for (final tags in tagsByComicId.values) {
    for (final tag in tags) {
      tagFrequencies[tag] = (tagFrequencies[tag] ?? 0) + 1;
    }
  }
  final sortedTags =
      tagFrequencies.entries
          .map((entry) => TagFrequency(tag: entry.key, count: entry.value))
          .toList(growable: false)
        ..sort((a, b) {
          final byCount = b.count.compareTo(a.count);
          if (byCount != 0) {
            return byCount;
          }
          return a.tag.compareTo(b.tag);
        });
  final topTags = sortedTags.length > topTagsLimit
      ? sortedTags.sublist(0, topTagsLimit)
      : sortedTags;

  final monthlyCounts = <MonthlyReadingCount>[
    for (final key in monthKeys)
      MonthlyReadingCount(
        year: key.$1,
        month: key.$2,
        count: monthCounts[key] ?? 0,
      ),
  ];

  return ReadingStatsSnapshot(
    totalComicsRead: historyRows.length,
    completedCount: completedCount,
    inProgressCount: inProgressCount,
    unknownCompletionCount: unknownCompletionCount,
    estimatedPagesRead: estimatedPagesRead,
    completedDownloadsCount: completedDownloadsCount,
    cachedDownloadSizeBytes: cachedDownloadSizeBytes,
    uncachedDownloadSizeCount: uncachedDownloadSizeCount,
    bookmarkCount: bookmarkCount,
    topTags: topTags,
    monthlyCounts: monthlyCounts,
    computedAt: now,
  );
}

/// Computes local reading statistics on demand using read-only SQLite queries
/// over `view_log`, `downloads`, `recommend_tag_cache`, and `reader_bookmarks`.
///
/// Performs zero network requests and zero database writes.
Future<ReadingStatsSnapshot> computeLocalReadingStats({
  Database? database,
  DateTime Function()? nowProvider,
  int topTagsLimit = defaultTopTagsLimit,
}) async {
  final targetDb = database ?? db;
  final now = (nowProvider ?? DateTime.now)();

  final queryResults = await Future.wait<List<Map<String, Object?>>>(
    <Future<List<Map<String, Object?>>>>[
      // 1. Read real browsing/reading history entries from `view_log`.
      targetDb.rawQuery('''
        SELECT comic_id, last_page, viewed_at
        FROM view_log
        WHERE $_realHistoryWhereClause
      '''),
      // 2. Read non-deleting download metadata (for page counts, completion
      //    totals, cached sizes, and cached tags).
      targetDb.rawQuery('''
        SELECT id, status, page_count, size_bytes, tags_json
        FROM downloads
        WHERE deleting = 0
      '''),
      // 3. Read cached tags and page counts from `recommend_tag_cache` scoped
      //    to viewed and non-deleting downloaded works.
      targetDb.rawQuery(readingStatsTagCacheQuerySql),
      // 4. Count saved reader bookmarks.
      targetDb.rawQuery('SELECT COUNT(*) AS cnt FROM $readerBookmarksTable'),
    ],
  );

  final historyRows = queryResults[0];
  final downloadRows = queryResults[1];
  final tagCacheRows = queryResults[2];
  final bookmarkCountRows = queryResults[3];
  final bookmarkCount = bookmarkCountRows.isNotEmpty
      ? _asInt(bookmarkCountRows.first['cnt'])
      : 0;

  final input = _ReadingStatsAggregationInput(
    historyRows: historyRows,
    downloadRows: downloadRows,
    tagCacheRows: tagCacheRows,
    bookmarkCount: bookmarkCount,
    now: now,
    topTagsLimit: topTagsLimit,
  );

  final shouldOffload =
      downloadRows.length + tagCacheRows.length >
      readingStatsIsolateOffloadRows;
  if (shouldOffload && !kIsWeb) {
    try {
      return await Isolate.run(() => _aggregateLocalReadingStats(input));
    } on UnsupportedError {
      return _aggregateLocalReadingStats(input);
    }
  }
  return _aggregateLocalReadingStats(input);
}
