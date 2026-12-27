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

const List<String> _fullDownloadColumns = <String>[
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
];

const List<String> _projectedDownloadColumns = <String>[
  'id',
  'title',
  'status',
  'fetched_info',
  'fetch_page',
  'page_count',
  'tags_json',
  'created_at',
  'updated_at',
];

const List<String> _fullHistoryColumns = <String>[
  'comic_id',
  'title',
  'cover',
  'last_page',
  'viewed_at',
];

const List<String> _projectedHistoryColumns = <String>[
  'comic_id',
  'title',
  'last_page',
  'viewed_at',
];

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

/// Optional capability interface for [ShelfRepository] implementations that
/// support per-comic local note mutations.
abstract class ShelfNoteRepository implements ShelfRepository {
  Future<ShelfNoteMutationResult> setNote(int comicId, String? note);

  Future<Map<int, ShelfMarker>> undoNoteMutation(
    ShelfNoteMutationResult mutation,
  );
}

/// Backward-compatible per-comic note entry point for any [ShelfRepository].
extension ShelfRepositoryNoteExtension on ShelfRepository {
  Future<ShelfNoteMutationResult> setNote(int comicId, String? note) {
    final self = this;
    if (self is ShelfNoteRepository) {
      return self.setNote(comicId, note);
    }
    throw UnsupportedError('ShelfRepository does not support setNote.');
  }

  Future<Map<int, ShelfMarker>> undoNoteMutation(
    ShelfNoteMutationResult mutation,
  ) {
    final self = this;
    if (self is ShelfNoteRepository) {
      return self.undoNoteMutation(mutation);
    }
    throw UnsupportedError(
      'ShelfRepository does not support undoNoteMutation.',
    );
  }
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

/// Optional capability interface for [ShelfRepository] implementations that
/// support atomic global custom-tag rename, merge, and delete.
abstract class GlobalTagShelfRepository implements ShelfRepository {
  Future<ShelfGlobalTagMutationResult> renameTagGlobally(
    String oldTag,
    String newTag,
  );

  Future<ShelfGlobalTagMutationResult> mergeTags(
    String sourceTag,
    String targetTag,
  );

  Future<ShelfGlobalTagMutationResult> deleteTagGlobally(String tag);
}

/// Backward-compatible global tag operations for any [ShelfRepository].
/// Repositories implementing [GlobalTagShelfRepository] execute an atomic
/// serialized transaction; legacy test fakes fall back to [updateTagsBatch].
extension ShelfRepositoryGlobalTags on ShelfRepository {
  Future<ShelfGlobalTagMutationResult> renameTagGlobally(
    String oldTag,
    String newTag,
  ) async {
    final self = this;
    if (self is GlobalTagShelfRepository) {
      return self.renameTagGlobally(oldTag, newTag);
    }
    final normalizedOld = normalizeShelfTag(oldTag);
    final normalizedNew = normalizeShelfTag(newTag);
    if (normalizedOld == null || normalizedNew == null) {
      throw const FormatException('标签名称不能为空');
    }
    final oldKey = normalizedOld.toLowerCase();
    final snapshot = await load();
    final affectedIds = <int>[
      for (final entry in snapshot.markers.entries)
        if (entry.value.tags.any((t) => t.toLowerCase() == oldKey)) entry.key,
    ];
    if (affectedIds.isEmpty) {
      return ShelfGlobalTagMutationResult(
        markers: snapshot.markers,
        affectedCount: 0,
      );
    }
    final nextMarkers = await updateTagsBatch(
      affectedIds,
      addTags: <String>[normalizedNew],
      removeTags: <String>[normalizedOld],
    );
    return ShelfGlobalTagMutationResult(
      markers: nextMarkers,
      affectedCount: affectedIds.length,
    );
  }

  Future<ShelfGlobalTagMutationResult> mergeTags(
    String sourceTag,
    String targetTag,
  ) async {
    final self = this;
    if (self is GlobalTagShelfRepository) {
      return self.mergeTags(sourceTag, targetTag);
    }
    final normalizedSource = normalizeShelfTag(sourceTag);
    final normalizedTarget = normalizeShelfTag(targetTag);
    if (normalizedSource == null || normalizedTarget == null) {
      throw const FormatException('标签名称不能为空');
    }
    final sourceKey = normalizedSource.toLowerCase();
    final targetKey = normalizedTarget.toLowerCase();
    if (sourceKey == targetKey) {
      throw const FormatException('源标签和目标标签不能相同');
    }
    final snapshot = await load();
    final affectedIds = <int>[
      for (final entry in snapshot.markers.entries)
        if (entry.value.tags.any((t) => t.toLowerCase() == sourceKey))
          entry.key,
    ];
    if (affectedIds.isEmpty) {
      return ShelfGlobalTagMutationResult(
        markers: snapshot.markers,
        affectedCount: 0,
      );
    }
    final nextMarkers = await updateTagsBatch(
      affectedIds,
      addTags: <String>[normalizedTarget],
      removeTags: <String>[normalizedSource],
    );
    return ShelfGlobalTagMutationResult(
      markers: nextMarkers,
      affectedCount: affectedIds.length,
    );
  }

  Future<ShelfGlobalTagMutationResult> deleteTagGlobally(String tag) async {
    final self = this;
    if (self is GlobalTagShelfRepository) {
      return self.deleteTagGlobally(tag);
    }
    final normalized = normalizeShelfTag(tag);
    if (normalized == null) {
      throw const FormatException('标签名称不能为空');
    }
    final targetKey = normalized.toLowerCase();
    final snapshot = await load();
    final affectedIds = <int>[
      for (final entry in snapshot.markers.entries)
        if (entry.value.tags.any((t) => t.toLowerCase() == targetKey))
          entry.key,
    ];
    if (affectedIds.isEmpty) {
      return ShelfGlobalTagMutationResult(
        markers: snapshot.markers,
        affectedCount: 0,
      );
    }
    final nextMarkers = await updateTagsBatch(
      affectedIds,
      removeTags: <String>[normalized],
    );
    return ShelfGlobalTagMutationResult(
      markers: nextMarkers,
      affectedCount: affectedIds.length,
    );
  }
}

/// Default repository reading existing SQLite `view_log` and `downloads` tables
/// on demand (read-only) and persisting minimal shelf markers in the existing
/// `properties` KV table.
class SqliteShelfRepository
    implements
        IncrementalShelfHistoryRepository,
        ShelfNoteRepository,
        GlobalTagShelfRepository {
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

  /// Projected read-only stage-1 loader for recommendation scoring and
  /// exclusion.
  ///
  /// Loads only scoring/display columns (omitting `host`, `cover`,
  /// `cover_path`, `cover_download`, `page_down`, and `labels_json`), drops
  /// the unused `ORDER BY` on `downloads`, reuses cached markers unless
  /// [forceReloadMarkers] is true, and runs independent SQLite reads in
  /// parallel via [Future.wait].
  Future<
    ({
      Map<int, ShelfMarker> markers,
      List<ShelfDownloadRecord> downloads,
      List<ShelfHistoryRecord> recentHistories,
      bool hasMoreHistory,
      ShelfMarkerStorageException? storageIssue,
    })
  >
  loadProjectedCore({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    final safeLimit = historyLimit < 1
        ? defaultShelfHistoryLimit
        : historyLimit;
    final database = _databaseProvider();

    final markersFuture = _controller.ensureLoaded(
      forceReload: forceReloadMarkers,
    );
    final downloadsFuture = _queryActiveDownloadsProjected(database);
    final historyPageFuture = _queryRecentHistoriesProjected(
      database,
      safeLimit,
    );

    final results = await Future.wait<Object>(<Future<Object>>[
      markersFuture,
      downloadsFuture,
      historyPageFuture,
    ]);

    final markers = results[0] as Map<int, ShelfMarker>;
    final downloads = results[1] as List<ShelfDownloadRecord>;
    final historyPage =
        results[2] as ({List<ShelfHistoryRecord> records, bool hasMore});

    return (
      markers: markers,
      downloads: downloads,
      recentHistories: historyPage.records,
      hasMoreHistory: historyPage.hasMore,
      storageIssue: _controller.storageIssue,
    );
  }

  /// Projected read-only supplemental `view_log` lookup by comic IDs,
  /// omitting `cover`.
  Future<List<ShelfHistoryRecord>> loadProjectedViewLogsByIds(
    List<int> ids,
  ) async {
    if (ids.isEmpty) {
      return const <ShelfHistoryRecord>[];
    }
    final database = _databaseProvider();
    return _queryViewLogsByIdsProjected(database, ids);
  }

  /// Projected read-only [ShelfSnapshot] loader for recommendation scoring.
  ///
  /// Equivalent to [load] for scoring, exclusion, and title display while
  /// omitting unused cover/host/label payload columns and avoiding temp B-tree
  /// sorting on `downloads`.
  Future<ShelfSnapshot> loadProjected({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    final safeLimit = historyLimit < 1
        ? defaultShelfHistoryLimit
        : historyLimit;
    final core = await loadProjectedCore(
      historyLimit: safeLimit,
      forceReloadMarkers: forceReloadMarkers,
    );

    final historyById = <int, ShelfHistoryRecord>{
      for (final record in core.recentHistories) record.comicId: record,
    };

    final missingIds = <int>{
      for (final d in core.downloads)
        if (!historyById.containsKey(d.id)) d.id,
      for (final id in core.markers.keys)
        if (!historyById.containsKey(id)) id,
    }.toList(growable: false);

    if (missingIds.isNotEmpty) {
      final supplemental = await loadProjectedViewLogsByIds(missingIds);
      for (final record in supplemental) {
        historyById[record.comicId] = record;
      }
    }

    final histories = historyById.values.toList(growable: false);
    final items = mergeShelfItems(
      histories: histories,
      downloads: core.downloads,
      markers: core.markers,
    );

    final historyCursor = core.recentHistories.isNotEmpty
        ? ShelfHistoryCursor(
            viewedAt: core.recentHistories.last.viewedAt,
            comicId: core.recentHistories.last.comicId,
          )
        : null;

    return ShelfSnapshot(
      histories: histories,
      downloads: core.downloads,
      markers: Map<int, ShelfMarker>.unmodifiable(core.markers),
      items: items,
      hasMoreHistory: core.hasMoreHistory,
      loadedHistoryLimit: safeLimit,
      historyCursor: historyCursor,
      storageIssue: core.storageIssue,
    );
  }

  /// Single-row primary-key lookup returning the full [ShelfDownloadRecord]
  /// (including `host`, `cover`, `cover_path`, `cover_download`, `page_down`,
  /// and `labels_json`) for [id], or `null` if missing or deleting.
  Future<ShelfDownloadRecord?> loadDownloadById(int id) async {
    if (id <= 0) return null;
    final database = _databaseProvider();
    final rows = await database.query(
      _downloadsTable,
      columns: _fullDownloadColumns,
      where: 'id = ? AND deleting = 0',
      whereArgs: <Object>[id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _mapDownloadRow(rows.first);
  }

  /// Single-row primary-key lookup returning the full [ShelfHistoryRecord]
  /// (including `cover`) for [comicId], or `null` if absent.
  Future<ShelfHistoryRecord?> loadHistoryById(int comicId) async {
    if (comicId <= 0) return null;
    final database = _databaseProvider();
    final rows = await database.query(
      _viewLogTable,
      columns: _fullHistoryColumns,
      where: 'comic_id = ?',
      whereArgs: <Object>[comicId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _mapHistoryRow(rows.first);
  }

  /// Hydrates omitted detail fields (`host`, `cover`, `coverPath`, etc.) on a
  /// projected [ShelfItem] via primary-key lookup when the user opens it.
  ///
  /// Falls back to [item] unchanged if fields are already populated or if the
  /// underlying SQLite database is unavailable.
  Future<ShelfItem> hydrateItemForDetail(ShelfItem item) async {
    if (item.canOpenOfflineDetail && item.download != null) {
      final currentDownload = item.download!;
      final needsDownloadHydration =
          currentDownload.host.isEmpty ||
          currentDownload.cover.isEmpty ||
          currentDownload.coverPath.isEmpty;
      if (!needsDownloadHydration) {
        return item;
      }
      try {
        final fullDownload = await loadDownloadById(currentDownload.id);
        if (fullDownload == null) {
          return item;
        }
        final coverUrl = fullDownload.cover.trim().isNotEmpty
            ? fullDownload.cover.trim()
            : item.coverUrl;
        final hasLocalCover =
            fullDownload.coverDownload &&
            fullDownload.coverPath.trim().isNotEmpty;
        final localCoverPath = hasLocalCover
            ? fullDownload.coverPath.trim()
            : '';
        final title = fullDownload.title.trim().isNotEmpty
            ? fullDownload.title.trim()
            : item.title;
        return ShelfItem(
          comicId: item.comicId,
          title: title,
          coverUrl: coverUrl,
          localCoverPath: localCoverPath,
          hasLocalCover: hasLocalCover,
          history: item.history,
          download: fullDownload,
          marker: item.marker,
          readingState: item.readingState,
          downloadState: item.downloadState,
          classificationBasis: item.classificationBasis,
        );
      } catch (_) {
        return item;
      }
    }

    if (item.coverUrl.isNotEmpty) {
      return item;
    }

    try {
      final fullHistory = await loadHistoryById(item.comicId);
      final fullDownload =
          (item.download != null && item.download!.cover.isEmpty)
          ? await loadDownloadById(item.comicId)
          : item.download;
      final resolvedDownload = fullDownload ?? item.download;
      final resolvedHistory = fullHistory ?? item.history;
      final coverUrl =
          (resolvedDownload != null && resolvedDownload.cover.trim().isNotEmpty)
          ? resolvedDownload.cover.trim()
          : (resolvedHistory != null && resolvedHistory.cover.trim().isNotEmpty)
          ? resolvedHistory.cover.trim()
          : item.coverUrl;
      final title =
          (resolvedDownload != null && resolvedDownload.title.trim().isNotEmpty)
          ? resolvedDownload.title.trim()
          : (resolvedHistory != null && resolvedHistory.title.trim().isNotEmpty)
          ? resolvedHistory.title.trim()
          : item.title;
      final hasLocalCover =
          resolvedDownload != null &&
          resolvedDownload.coverDownload &&
          resolvedDownload.coverPath.trim().isNotEmpty;
      final localCoverPath = hasLocalCover
          ? resolvedDownload.coverPath.trim()
          : item.localCoverPath;
      return ShelfItem(
        comicId: item.comicId,
        title: title,
        coverUrl: coverUrl,
        localCoverPath: localCoverPath,
        hasLocalCover: hasLocalCover || item.hasLocalCover,
        history: resolvedHistory,
        download: resolvedDownload,
        marker: item.marker,
        readingState: item.readingState,
        downloadState: item.downloadState,
        classificationBasis: item.classificationBasis,
      );
    } catch (_) {
      return item;
    }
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
  Future<ShelfNoteMutationResult> setNote(int comicId, String? note) {
    return _controller.setNote(comicId, note);
  }

  @override
  Future<Map<int, ShelfMarker>> undoNoteMutation(
    ShelfNoteMutationResult mutation,
  ) {
    return _controller.undoNoteMutation(mutation);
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

  @override
  Future<ShelfGlobalTagMutationResult> renameTagGlobally(
    String oldTag,
    String newTag,
  ) {
    return _controller.renameTagGlobally(oldTag, newTag);
  }

  @override
  Future<ShelfGlobalTagMutationResult> mergeTags(
    String sourceTag,
    String targetTag,
  ) {
    return _controller.mergeTags(sourceTag, targetTag);
  }

  @override
  Future<ShelfGlobalTagMutationResult> deleteTagGlobally(String tag) {
    return _controller.deleteTagGlobally(tag);
  }

  Future<List<ShelfDownloadRecord>> _queryActiveDownloads(
    Database database,
  ) async {
    final rows = await database.query(
      _downloadsTable,
      columns: _fullDownloadColumns,
      where: 'deleting = 0',
      orderBy: 'created_at DESC, id DESC',
    );
    return rows.map(_mapDownloadRow).toList(growable: false);
  }

  Future<List<ShelfDownloadRecord>> _queryActiveDownloadsProjected(
    Database database,
  ) async {
    final rows = await database.query(
      _downloadsTable,
      columns: _projectedDownloadColumns,
      where: 'deleting = 0',
    );
    return rows.map(_mapProjectedDownloadRow).toList(growable: false);
  }

  Future<({List<ShelfHistoryRecord> records, bool hasMore})>
  _queryRecentHistories(Database database, int limit) async {
    final rows = await database.query(
      _viewLogTable,
      columns: _fullHistoryColumns,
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
  _queryRecentHistoriesProjected(Database database, int limit) async {
    final rows = await database.query(
      _viewLogTable,
      columns: _projectedHistoryColumns,
      where: _browsingHistoryWhereClause,
      orderBy: 'viewed_at DESC, comic_id DESC',
      limit: limit + 1,
    );
    final hasMore = rows.length > limit;
    final trimmed = hasMore ? rows.sublist(0, limit) : rows;
    return (
      records: trimmed.map(_mapProjectedHistoryRow).toList(growable: false),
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
      columns: _fullHistoryColumns,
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

  Future<List<ShelfHistoryRecord>> _queryViewLogsByIdsProjected(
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
        'SELECT comic_id, title, last_page, viewed_at '
        'FROM $_viewLogTable WHERE comic_id IN ($placeholders)',
        chunk,
      );
      for (final row in rows) {
        result.add(_mapProjectedHistoryRow(row));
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

  ShelfHistoryRecord _mapProjectedHistoryRow(Map<String, Object?> row) {
    return ShelfHistoryRecord(
      comicId: _asInt(row['comic_id']),
      title: _asString(row['title']),
      cover: '',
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

  ShelfDownloadRecord _mapProjectedDownloadRow(Map<String, Object?> row) {
    return ShelfDownloadRecord(
      id: _asInt(row['id']),
      host: '',
      cover: '',
      title: _asString(row['title']),
      status: _asInt(row['status']),
      coverDownload: false,
      fetchedInfo: _asBool(row['fetched_info']),
      fetchPage: _asBool(row['fetch_page']),
      pageCount: _asInt(row['page_count']),
      pageDown: 0,
      deleting: false,
      coverPath: '',
      labels: const <String>[],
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
