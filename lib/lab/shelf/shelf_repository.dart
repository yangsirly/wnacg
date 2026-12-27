import 'dart:convert';

import 'package:sqflite/sqflite.dart' show Database;
import 'package:wnacg/backend/storage.dart' as storage;

import 'later_controller.dart';
import 'shelf_models.dart';
import 'shelf_store.dart';

/// Default initial number of browsing-history rows loaded on demand.
const int defaultShelfHistoryLimit = 300;

/// Increment applied when the user explicitly taps "加载更多历史".
const int shelfHistoryPageIncrement = 300;

const String _viewLogTable = 'view_log';
const String _downloadsTable = 'downloads';
const String _browsingHistoryWhereClause =
    "viewed_at > 0 AND (title != '' OR cover != '')";
const int _inQueryChunkSize = 500;

/// Immutable keyset pagination cursor pointing to the last browsing-history
/// row fetched from `view_log` (ordered by `viewed_at DESC, comic_id DESC`).
class ShelfHistoryCursor {
  final int viewedAt;
  final int comicId;

  const ShelfHistoryCursor({required this.viewedAt, required this.comicId});

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ShelfHistoryCursor &&
        other.viewedAt == viewedAt &&
        other.comicId == comicId;
  }

  @override
  int get hashCode => Object.hash(viewedAt, comicId);

  @override
  String toString() =>
      'ShelfHistoryCursor(viewedAt: $viewedAt, comicId: $comicId)';
}

/// Immutable snapshot of local shelf data loaded on demand.
class ShelfSnapshot {
  final List<ShelfHistoryRecord> histories;
  final List<ShelfDownloadRecord> downloads;
  final Map<int, ShelfMarker> markers;
  final List<ShelfItem> items;
  final bool hasMoreHistory;
  final int loadedHistoryLimit;
  final ShelfHistoryCursor? historyCursor;
  final ShelfMarkerStorageException? storageIssue;

  const ShelfSnapshot({
    required this.histories,
    required this.downloads,
    required this.markers,
    required this.items,
    required this.hasMoreHistory,
    required this.loadedHistoryLimit,
    this.historyCursor,
    this.storageIssue,
  });

  ShelfSnapshot withUpdatedMarkers(
    Map<int, ShelfMarker> nextMarkers, {
    ShelfMarkerStorageException? storageIssue,
  }) {
    final unmodifiableMarkers = Map<int, ShelfMarker>.unmodifiable(nextMarkers);
    return ShelfSnapshot(
      histories: histories,
      downloads: downloads,
      markers: unmodifiableMarkers,
      items: mergeShelfItems(
        histories: histories,
        downloads: downloads,
        markers: unmodifiableMarkers,
      ),
      hasMoreHistory: hasMoreHistory,
      loadedHistoryLimit: loadedHistoryLimit,
      historyCursor: historyCursor,
      storageIssue: storageIssue,
    );
  }

  ShelfSnapshot withStorageIssue(ShelfMarkerStorageException? issue) {
    return ShelfSnapshot(
      histories: histories,
      downloads: downloads,
      markers: markers,
      items: items,
      hasMoreHistory: hasMoreHistory,
      loadedHistoryLimit: loadedHistoryLimit,
      historyCursor: historyCursor,
      storageIssue: issue,
    );
  }
}

/// Local-only repository backing [ShelfScreen].
abstract class ShelfRepository {
  Future<ShelfSnapshot> load({int historyLimit = defaultShelfHistoryLimit});

  Future<ShelfLaterMutationResult> setReadLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
  });

  Future<Map<int, ShelfMarker>> undoLaterMutation(
    ShelfLaterMutationResult mutation,
  );

  Future<Map<int, ShelfMarker>> setTags(int comicId, Iterable<String> tags);

  Future<Map<int, ShelfMarker>> removeMarker(int comicId);

  Future<Map<int, ShelfMarker>> clearAllReadLater();

  Future<Map<int, ShelfMarker>> clearAllMarkers();

  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
  });

  Future<Map<int, ShelfMarker>> undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  );

  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  });

  Future<Map<int, ShelfMarker>> removeMarkersBatch(Iterable<int> comicIds);
}

/// Optional capability interface for [ShelfRepository] implementations that
/// support incremental keyset pagination of browsing history.
abstract class IncrementalShelfHistoryRepository implements ShelfRepository {
  Future<ShelfSnapshot> loadMoreHistory(
    ShelfSnapshot current, {
    int pageSize = shelfHistoryPageIncrement,
  });
}

/// Backward-compatible incremental pagination entry point for any
/// [ShelfRepository]. Repositories implementing
/// [IncrementalShelfHistoryRepository] run keyset pagination; legacy
/// implementations and test fakes fall back to [ShelfRepository.load].
extension ShelfRepositoryHistoryPagination on ShelfRepository {
  Future<ShelfSnapshot> loadMoreHistory(
    ShelfSnapshot current, {
    int pageSize = shelfHistoryPageIncrement,
  }) {
    final self = this;
    if (self is IncrementalShelfHistoryRepository) {
      return self.loadMoreHistory(current, pageSize: pageSize);
    }
    final safePageSize = pageSize < 1 ? shelfHistoryPageIncrement : pageSize;
    final baseLimit = current.loadedHistoryLimit < 1
        ? defaultShelfHistoryLimit
        : current.loadedHistoryLimit;
    return load(historyLimit: baseLimit + safePageSize);
  }
}

/// Default repository reading existing SQLite `view_log` and `downloads` tables
/// on demand (read-only) and persisting minimal shelf markers in the existing
/// `properties` KV table.
class SqliteShelfRepository implements IncrementalShelfHistoryRepository {
  final ShelfLaterController _controller;
  final Database Function() _databaseProvider;

  SqliteShelfRepository({
    ShelfMarkerStore? markerStore,
    ShelfLaterController? controller,
    Database Function()? databaseProvider,
  }) : _controller =
           controller ??
           (markerStore != null
               ? ShelfLaterController(store: markerStore)
               : labShelfLaterController),
       _databaseProvider = databaseProvider ?? _defaultDatabaseProvider;

  static Database _defaultDatabaseProvider() => storage.db;

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
  }) async {
    final safeLimit = historyLimit < 1
        ? defaultShelfHistoryLimit
        : historyLimit;
    final database = _databaseProvider();

    final markers = await _controller.ensureLoaded(forceReload: true);
    final downloads = await _queryActiveDownloads(database);
    final historyPage = await _queryRecentHistories(database, safeLimit);

    final historyById = <int, ShelfHistoryRecord>{
      for (final record in historyPage.records) record.comicId: record,
    };

    // Fetch any remaining `view_log` rows (including progress-only rows for
    // offline reading or older history entries) matching downloaded or marked
    // comics so reading progress signals stay strictly accurate.
    final missingIds = <int>{
      for (final d in downloads)
        if (!historyById.containsKey(d.id)) d.id,
      for (final id in markers.keys)
        if (!historyById.containsKey(id)) id,
    }.toList(growable: false);

    if (missingIds.isNotEmpty) {
      final supplemental = await _queryViewLogsByIds(database, missingIds);
      for (final record in supplemental) {
        historyById[record.comicId] = record;
      }
    }

    final histories = historyById.values.toList(growable: false);
    final items = mergeShelfItems(
      histories: histories,
      downloads: downloads,
      markers: markers,
    );

    final historyCursor = historyPage.records.isNotEmpty
        ? ShelfHistoryCursor(
            viewedAt: historyPage.records.last.viewedAt,
            comicId: historyPage.records.last.comicId,
          )
        : null;

    return ShelfSnapshot(
      histories: histories,
      downloads: downloads,
      markers: Map<int, ShelfMarker>.unmodifiable(markers),
      items: items,
      hasMoreHistory: historyPage.hasMore,
      loadedHistoryLimit: safeLimit,
      historyCursor: historyCursor,
      storageIssue: _controller.storageIssue,
    );
  }

  @override
  Future<ShelfSnapshot> loadMoreHistory(
    ShelfSnapshot current, {
    int pageSize = shelfHistoryPageIncrement,
  }) async {
    if (!current.hasMoreHistory) {
      return current;
    }
    final safePageSize = pageSize < 1 ? shelfHistoryPageIncrement : pageSize;
    final baseLimit = current.loadedHistoryLimit < 1
        ? defaultShelfHistoryLimit
        : current.loadedHistoryLimit;
    final nextLoadedLimit = baseLimit + safePageSize;
    final cursor = current.historyCursor;
    if (cursor == null) {
      return load(historyLimit: nextLoadedLimit);
    }

    final database = _databaseProvider();
    final historyPage = await _queryRecentHistoriesAfterCursor(
      database,
      cursor,
      safePageSize,
    );

    final historyById = <int, ShelfHistoryRecord>{
      for (final record in current.histories) record.comicId: record,
    };
    for (final record in historyPage.records) {
      historyById[record.comicId] = record;
    }

    final mergedHistories = historyById.values.toList(growable: false);
    final items = mergeShelfItems(
      histories: mergedHistories,
      downloads: current.downloads,
      markers: current.markers,
    );
    final nextCursor = historyPage.records.isNotEmpty
        ? ShelfHistoryCursor(
            viewedAt: historyPage.records.last.viewedAt,
            comicId: historyPage.records.last.comicId,
          )
        : cursor;

    return ShelfSnapshot(
      histories: mergedHistories,
      downloads: current.downloads,
      markers: current.markers,
      items: items,
      hasMoreHistory: historyPage.hasMore,
      loadedHistoryLimit: nextLoadedLimit,
      historyCursor: nextCursor,
      storageIssue: current.storageIssue,
    );
  }

  /// Lightweight read-only query returning every positive `comic_id` present in
  /// `view_log` with `viewed_at > 0` without hydrating full [ShelfItem] rows or
  /// capping at [defaultShelfHistoryLimit].
  Future<Set<int>> loadAllViewedComicIds() async {
    final database = _databaseProvider();
    final rows = await database.rawQuery(
      'SELECT comic_id FROM $_viewLogTable WHERE viewed_at > 0',
    );
    final ids = <int>{};
    for (final row in rows) {
      final id = row['comic_id'];
      if (id is int && id > 0) {
        ids.add(id);
      }
    }
    return Set<int>.unmodifiable(ids);
  }

  @override
  Future<ShelfLaterMutationResult> setReadLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
  }) {
    return _controller.setLater(
      comicId,
      readLater,
      titleSnapshot: titleSnapshot,
    );
  }

  @override
  Future<Map<int, ShelfMarker>> undoLaterMutation(
    ShelfLaterMutationResult mutation,
  ) {
    return _controller.undoLaterMutation(mutation);
  }

  @override
  Future<Map<int, ShelfMarker>> setTags(int comicId, Iterable<String> tags) {
    return _controller.setTags(comicId, tags);
  }

  @override
  Future<Map<int, ShelfMarker>> removeMarker(int comicId) {
    return _controller.removeMarker(comicId);
  }

  @override
  Future<Map<int, ShelfMarker>> clearAllReadLater() {
    return _controller.clearAllLater();
  }

  @override
  Future<Map<int, ShelfMarker>> clearAllMarkers() {
    return _controller.clearAllMarkers();
  }

  @override
  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
  }) {
    return _controller.setLaterBatch(
      comicIds,
      readLater,
      titleSnapshots: titleSnapshots,
    );
  }

  @override
  Future<Map<int, ShelfMarker>> undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  ) {
    return _controller.undoBatchLaterMutation(mutation);
  }

  @override
  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) {
    return _controller.updateTagsBatch(
      comicIds,
      addTags: addTags,
      removeTags: removeTags,
    );
  }

  @override
  Future<Map<int, ShelfMarker>> removeMarkersBatch(Iterable<int> comicIds) {
    return _controller.removeMarkersBatch(comicIds);
  }

  Future<List<ShelfDownloadRecord>> _queryActiveDownloads(
    Database database,
  ) async {
    final rows = await database.query(
      _downloadsTable,
      columns: const <String>[
        'id',
        'host',
        'cover',
        'title',
        'status',
        'cover_download',
        'fetched_info',
        'fetch_page',
        'page_count',
        'page_down',
        'deleting',
        'cover_path',
        'labels_json',
        'tags_json',
        'created_at',
        'updated_at',
      ],
      where: 'deleting = 0',
      orderBy: 'created_at DESC, id DESC',
    );
    return rows.map(_mapDownloadRow).toList(growable: false);
  }

  Future<({List<ShelfHistoryRecord> records, bool hasMore})>
  _queryRecentHistories(Database database, int limit) async {
    final rows = await database.query(
      _viewLogTable,
      columns: const <String>[
        'comic_id',
        'title',
        'cover',
        'last_page',
        'viewed_at',
      ],
      where: _browsingHistoryWhereClause,
      orderBy: 'viewed_at DESC, comic_id DESC',
      limit: limit + 1,
    );
    final hasMore = rows.length > limit;
    final trimmed = hasMore ? rows.sublist(0, limit) : rows;
    return (
      records: trimmed.map(_mapHistoryRow).toList(growable: false),
      hasMore: hasMore,
    );
  }

  Future<({List<ShelfHistoryRecord> records, bool hasMore})>
  _queryRecentHistoriesAfterCursor(
    Database database,
    ShelfHistoryCursor cursor,
    int limit,
  ) async {
    final rows = await database.query(
      _viewLogTable,
      columns: const <String>[
        'comic_id',
        'title',
        'cover',
        'last_page',
        'viewed_at',
      ],
      where:
          '$_browsingHistoryWhereClause AND '
          '(viewed_at < ? OR (viewed_at = ? AND comic_id < ?))',
      whereArgs: <Object>[cursor.viewedAt, cursor.viewedAt, cursor.comicId],
      orderBy: 'viewed_at DESC, comic_id DESC',
      limit: limit + 1,
    );
    final hasMore = rows.length > limit;
    final trimmed = hasMore ? rows.sublist(0, limit) : rows;
    return (
      records: trimmed.map(_mapHistoryRow).toList(growable: false),
      hasMore: hasMore,
    );
  }

  Future<List<ShelfHistoryRecord>> _queryViewLogsByIds(
    Database database,
    List<int> ids,
  ) async {
    final result = <ShelfHistoryRecord>[];
    for (var start = 0; start < ids.length; start += _inQueryChunkSize) {
      final end = start + _inQueryChunkSize < ids.length
          ? start + _inQueryChunkSize
          : ids.length;
      final chunk = ids.sublist(start, end);
      final placeholders = List<String>.filled(chunk.length, '?').join(', ');
      final rows = await database.rawQuery(
        'SELECT comic_id, title, cover, last_page, viewed_at '
        'FROM $_viewLogTable WHERE comic_id IN ($placeholders)',
        chunk,
      );
      for (final row in rows) {
        result.add(_mapHistoryRow(row));
      }
    }
    return result;
  }

  ShelfHistoryRecord _mapHistoryRow(Map<String, Object?> row) {
    return ShelfHistoryRecord(
      comicId: _asInt(row['comic_id']),
      title: _asString(row['title']),
      cover: _asString(row['cover']),
      lastPage: _asInt(row['last_page']),
      viewedAt: _asInt(row['viewed_at']),
    );
  }

  ShelfDownloadRecord _mapDownloadRow(Map<String, Object?> row) {
    return ShelfDownloadRecord(
      id: _asInt(row['id']),
      host: _asString(row['host']),
      cover: _asString(row['cover']),
      title: _asString(row['title']),
      status: _asInt(row['status']),
      coverDownload: _asBool(row['cover_download']),
      fetchedInfo: _asBool(row['fetched_info']),
      fetchPage: _asBool(row['fetch_page']),
      pageCount: _asInt(row['page_count']),
      pageDown: _asInt(row['page_down']),
      deleting: _asBool(row['deleting']),
      coverPath: _asString(row['cover_path']),
      labels: _decodeStringList(_asString(row['labels_json'])),
      tags: _decodeStringList(_asString(row['tags_json'])),
      createdAt: _asInt(row['created_at']),
      updatedAt: _asInt(row['updated_at']),
    );
  }
}

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  return 0;
}

bool _asBool(Object? value) => _asInt(value) != 0;

String _asString(Object? value) => value is String ? value : '';

List<String> _decodeStringList(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed == '[]') {
    return const <String>[];
  }
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! List) return const <String>[];
    final items = <String>[];
    for (final entry in decoded) {
      if (entry is String) {
        final t = entry.trim();
        if (t.isNotEmpty) items.add(t);
      }
    }
    return List<String>.unmodifiable(items);
  } catch (_) {
    return const <String>[];
  }
}
