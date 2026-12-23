import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../basic/entities.dart';
import 'cache.dart' as cache;
import 'site.dart' as site;
import 'storage.dart';

/// UI and storage status code for a queued or actively running download.
const int downloadStatusPending = 0;

/// UI and storage status code for a completed download.
const int downloadStatusSuccess = 1;

/// UI and storage status code for a failed download.
const int downloadStatusFailed = 2;

/// UI and storage status code for a paused download.
const int downloadStatusPaused = 3;

/// Minimum allowed download concurrency.
const int minDownloadThreadCount = 1;

/// Maximum allowed download concurrency.
const int maxDownloadThreadCount = 5;

/// Persisted default concurrency when unset or invalid.
const int defaultDownloadThreadCount = 3;

/// Isolated subdirectory under [dataDir] used exclusively for downloaded files.
const String downloadsDirName = 'downloads';

const String _downloadsTable = 'downloads';
const String _downloadPagesTable = 'download_pages';
const String _threadCountPropertyKey = 'download_thread_count';
const int _defaultMaxRetryAttempts = 3;
const Duration _defaultRetryBaseDelay = Duration(milliseconds: 300);
const int _reconcileStatConcurrency = 16;
const int _maxActiveQueryIncludeIds = 200;
const List<String> _downloadListColumns = <String>[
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
];

/// Fetches comic metadata (labels, tags, description) for [id] on [host].
typedef DownloadComicInfoFetcher = Future<ComicInfoResult> Function({
  required String host,
  required int id,
});

/// Fetches comic page URLs and captions for [id] on [host].
typedef DownloadComicPagesFetcher = Future<ComicPagesResult> Function({
  required String host,
  required int id,
});

/// Downloads and caches an image [url] for [host], returning its local file
/// path and pixel dimensions.
typedef DownloadImageCacher = Future<CacheImageResult> Function({
  required String host,
  required String url,
});

/// Injectable remote/cache data sources used by the download queue.
class DownloadDataSource {
  final DownloadComicInfoFetcher fetchComicInfo;
  final DownloadComicPagesFetcher fetchComicPages;
  final DownloadImageCacher cacheImage;

  const DownloadDataSource({
    required this.fetchComicInfo,
    required this.fetchComicPages,
    required this.cacheImage,
  });
}

Future<ComicInfoResult> _defaultFetchComicInfo({
  required String host,
  required int id,
}) {
  return site.comicInfo(host: host, id: id);
}

Future<ComicPagesResult> _defaultFetchComicPages({
  required String host,
  required int id,
}) {
  return site.comicPages(host: host, id: id);
}

Future<CacheImageResult> _defaultCacheImage({
  required String host,
  required String url,
}) {
  return cache.cacheImage(host: host, url: url);
}

/// Default production data source backed by `site.dart` and `cache.dart`.
const DownloadDataSource defaultDownloadDataSource = DownloadDataSource(
  fetchComicInfo: _defaultFetchComicInfo,
  fetchComicPages: _defaultFetchComicPages,
  cacheImage: _defaultCacheImage,
);

/// Notifies listeners whenever the download queue transitions between idle
/// (`false`) and actively processing or holding pending downloads (`true`).
final ValueNotifier<bool> downloadBusy = ValueNotifier<bool>(false);

final _DownloadManager _manager = _DownloadManager();

/// Overrides data sources or retry parameters (primarily for unit tests).
void configureDownloadManager({
  DownloadDataSource? dataSource,
  int? maxRetryAttempts,
  Duration? retryBaseDelay,
}) {
  _manager.configure(
    dataSource: dataSource,
    maxRetryAttempts: maxRetryAttempts,
    retryBaseDelay: retryBaseDelay,
  );
}

/// Restores default data sources and retry configuration.
void resetDownloadManagerConfig() {
  _manager.resetConfig();
}

/// Resumes any pending (`status == 0`) downloads persisted in SQLite and cleans
/// up interrupted deletions left behind by previous runs.
///
/// Safe to call at app startup; does nothing and makes no network requests when
/// no pending downloads exist.
Future<void> resumeDownloads() => _manager.resumeDownloads();

/// Stops all in-memory download scheduling, cancels retry timers, and waits for
/// in-progress local disk/SQLite writes to finish cleanly.
Future<void> stopDownloads() => _manager.stopDownloads();

/// Waits until all currently queued downloads have settled (succeeded, failed,
/// or been cancelled/deleted) and their final status is committed to SQLite.
Future<void> waitForDownloadsIdle() => _manager.waitForDownloadsIdle();

/// Enqueues [comics] under [host] for offline download and starts the queue.
Future<void> pushToDownloads({
  required String host,
  required List<ComicSimple> comics,
}) {
  return _manager.pushToDownloads(host: host, comics: comics);
}

/// Returns all persisted download entries ordered newest-first.
Future<ComicDownloadsRes> downloads() => _manager.downloads();

/// Returns currently active (`status == pending` or `deleting`) download
/// entries plus any entries whose IDs are in [includeIds], ordered
/// newest-first. Falls back to [downloads] when [includeIds] is large.
Future<ComicDownloadsRes> activeDownloads({
  Iterable<int> includeIds = const <int>[],
}) =>
    _manager.activeDownloads(includeIds: includeIds);

/// Returns full persisted metadata for download [id], including labels, tags,
/// and description.
Future<ComicDownloadInfoDto> downloadInfo({required int id}) {
  return _manager.downloadInfo(id: id);
}

/// Returns persisted page metadata and offline file paths for download [id]
/// ordered by `page_index ASC`.
Future<DownloadComicPages> downloadPages({required int id}) {
  return _manager.downloadPages(id: id);
}

/// Returns `true` if comic [id] exists in the downloads table and is not being
/// deleted.
Future<bool> hasDownload({required int id}) => _manager.hasDownload(id: id);

/// Resets failed downloads (`status == 2`) and failed pages back to pending
/// (`status == 0`) while preserving already downloaded pages, then resumes.
Future<void> resetDownload() => _manager.resetDownload();

/// Persists and applies the download concurrency limit, clamped to `1..5`.
Future<void> setDownloadThread({required int count}) {
  return _manager.setDownloadThread(count: count);
}

/// Reads the persisted download concurrency limit (`1..5`), falling back to
/// [defaultDownloadThreadCount].
Future<int> getDownloadThread() => _manager.getDownloadThread();

/// Cancels any active work for comic [id], removes its offline directory under
/// `dataDir/downloads/<id>`, and deletes its SQLite rows.
Future<void> deleteDownloadById({required int id}) {
  return _manager.deleteDownloadById(id: id);
}

/// Cancels active work for comic [id] and marks it paused (`status == 3`)
/// while preserving already downloaded pages and cover files on disk.
Future<void> pauseDownloadById({required int id}) {
  return _manager.pauseDownloadById(id: id);
}

/// Resumes a paused download (`status == 3`) back to pending (`status == 0`),
/// cleaning up partial temp files and downloading only incomplete pages.
Future<void> resumeDownloadById({required int id}) {
  return _manager.resumeDownloadById(id: id);
}

/// Pauses all currently pending downloads (`status == 0`) without altering
/// completed or failed items.
Future<void> pauseAllDownloads() => _manager.pauseAllDownloads();

/// Resumes all currently paused downloads (`status == 3`) without altering
/// completed or failed items.
Future<void> resumePausedDownloads() => _manager.resumePausedDownloads();

/// Cancels active work and deletes files and SQLite rows for all comics in
/// [ids].
Future<void> deleteDownloadsByIds({required Iterable<int> ids}) {
  return _manager.deleteDownloadsByIds(ids: ids);
}

class _CancelledException implements Exception {
  const _CancelledException();
}

class _ComicWorkState {
  _ComicWorkState({
    required this.id,
    required this.host,
    required this.cover,
    required this.runId,
    required this.fetchedInfo,
    required this.fetchPage,
    required this.coverDownload,
  });

  final int id;
  final String host;
  final String cover;
  final int runId;

  bool fetchedInfo;
  bool fetchPage;
  bool coverDownload;

  bool infoInFlight = false;
  bool pagesInFlight = false;
  bool coverInFlight = false;
  bool hasFatalFailure = false;
  bool finalizing = false;

  final Queue<int> pendingPages = ListQueue<int>();
  final Map<int, ComicPage> pageMeta = <int, ComicPage>{};
  final Set<int> inFlightPages = <int>{};

  final Completer<void> _cancelCompleter = Completer<void>();
  bool _cancelled = false;

  bool get isCancelled => _cancelled;
  Future<void> get onCancel => _cancelCompleter.future;

  void cancel() {
    if (!_cancelled) {
      _cancelled = true;
      if (!_cancelCompleter.isCompleted) {
        _cancelCompleter.complete();
      }
    }
  }

  int get inFlightCount =>
      (infoInFlight ? 1 : 0) +
      (pagesInFlight ? 1 : 0) +
      (coverInFlight ? 1 : 0) +
      inFlightPages.length;

  bool get needsCover => cover.trim().isNotEmpty && !coverDownload;

  bool get hasNextWork {
    if (isCancelled || hasFatalFailure || finalizing) {
      return false;
    }
    if (!fetchedInfo) {
      return !infoInFlight;
    }
    if (!fetchPage) {
      return !pagesInFlight;
    }
    if (needsCover && !coverInFlight) {
      return true;
    }
    return pendingPages.isNotEmpty;
  }

  bool get isCompletelyDone {
    if (isCancelled || hasFatalFailure) {
      return false;
    }
    return fetchedInfo &&
        fetchPage &&
        !needsCover &&
        pendingPages.isEmpty &&
        inFlightCount == 0;
  }
}

class _DownloadManager {
  DownloadDataSource _dataSource = defaultDownloadDataSource;
  int _maxRetryAttempts = _defaultMaxRetryAttempts;
  Duration _retryBaseDelay = _defaultRetryBaseDelay;

  Database? _boundDb;
  String? _boundDataDirPath;

  int _concurrency = defaultDownloadThreadCount;
  bool _concurrencyLoaded = false;

  int _nextRunId = 1;
  int _inFlightGlobal = 0;
  bool _pumping = false;
  bool _pumpAgain = false;

  final Map<int, _ComicWorkState> _activeComics = <int, _ComicWorkState>{};
  final List<int> _scheduleOrder = <int>[];
  final Set<int> _finalizingRunIds = <int>{};
  final List<Completer<void>> _idleCompleters = <Completer<void>>[];

  final Map<int, Future<void>> _localIoLocks = <int, Future<void>>{};
  Future<void> _dbWriteLock = Future<void>.value();
  int _stopGeneration = 0;

  void configure({
    DownloadDataSource? dataSource,
    int? maxRetryAttempts,
    Duration? retryBaseDelay,
  }) {
    if (dataSource != null) {
      _dataSource = dataSource;
    }
    if (maxRetryAttempts != null) {
      _maxRetryAttempts = maxRetryAttempts < 1 ? 1 : maxRetryAttempts;
    }
    if (retryBaseDelay != null) {
      _retryBaseDelay =
          retryBaseDelay.isNegative ? Duration.zero : retryBaseDelay;
    }
  }

  void resetConfig() {
    _dataSource = defaultDownloadDataSource;
    _maxRetryAttempts = _defaultMaxRetryAttempts;
    _retryBaseDelay = _defaultRetryBaseDelay;
  }

  bool get _isBusy =>
      _activeComics.values.any((state) => !state.isCancelled) ||
      _inFlightGlobal > 0 ||
      _finalizingRunIds.isNotEmpty;

  void _syncBusyState() {
    final busy = _isBusy;
    if (downloadBusy.value != busy) {
      downloadBusy.value = busy;
    }
    if (!busy && _idleCompleters.isNotEmpty) {
      final waiters = List<Completer<void>>.from(_idleCompleters);
      _idleCompleters.clear();
      for (final waiter in waiters) {
        if (!waiter.isCompleted) {
          waiter.complete();
        }
      }
    }
  }

  Database _ensureBoundToCurrentStorage() {
    final currentDb = db;
    final currentDirPath = dataDir.path;
    if (!identical(_boundDb, currentDb) || _boundDataDirPath != currentDirPath) {
      _cancelAllInMemoryUnlocked();
      _boundDb = currentDb;
      _boundDataDirPath = currentDirPath;
      _concurrencyLoaded = false;
      _concurrency = defaultDownloadThreadCount;
      _syncBusyState();
    }
    return currentDb;
  }

  bool _isStorageActive(Database expectedDb) {
    return identical(_boundDb, expectedDb) && expectedDb.isOpen;
  }

  void _cancelAllInMemoryUnlocked() {
    _stopGeneration++;
    for (final state in _activeComics.values) {
      state.cancel();
    }
    _activeComics.clear();
    _scheduleOrder.clear();
    _finalizingRunIds.clear();
  }

  Future<void> stopDownloads() async {
    _cancelAllInMemoryUnlocked();
    while (_localIoLocks.isNotEmpty || _inFlightGlobal > 0) {
      final ioFutures = List<Future<void>>.from(_localIoLocks.values);
      if (ioFutures.isNotEmpty) {
        await Future.wait(ioFutures);
      }
      await _dbWriteLock;
      await Future<void>.delayed(Duration.zero);
    }
    await _dbWriteLock;
    _localIoLocks.clear();
    _syncBusyState();
  }

  Future<void> waitForDownloadsIdle() async {
    await Future<void>.delayed(Duration.zero);
    while (_isBusy) {
      final completer = Completer<void>();
      _idleCompleters.add(completer);
      await completer.future;
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<int> getDownloadThread() async {
    _ensureBoundToCurrentStorage();
    final raw = await readProperty(_threadCountPropertyKey);
    final parsed = int.tryParse(raw.trim());
    final resolved = parsed == null
        ? defaultDownloadThreadCount
        : parsed.clamp(minDownloadThreadCount, maxDownloadThreadCount);
    _concurrency = resolved;
    _concurrencyLoaded = true;
    return resolved;
  }

  Future<void> setDownloadThread({required int count}) async {
    _ensureBoundToCurrentStorage();
    final clamped = count.clamp(minDownloadThreadCount, maxDownloadThreadCount);
    await writeProperty(_threadCountPropertyKey, '$clamped');
    _concurrency = clamped;
    _concurrencyLoaded = true;
    _pump();
  }

  Future<void> _ensureConcurrencyLoaded() async {
    if (!_concurrencyLoaded) {
      await getDownloadThread();
    }
  }

  Future<bool> hasDownload({required int id}) async {
    final database = _ensureBoundToCurrentStorage();
    final rows = await database.query(
      _downloadsTable,
      columns: const <String>['id'],
      where: 'id = ? AND deleting = 0',
      whereArgs: <Object?>[id],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<ComicDownloadsRes> downloads() async {
    final database = _ensureBoundToCurrentStorage();
    final rows = await database.query(
      _downloadsTable,
      columns: _downloadListColumns,
      orderBy: 'created_at DESC, id DESC',
    );
    final list = rows.map(_mapDownloadDto).toList(growable: false);
    return ComicDownloadsRes(downloads: list);
  }

  Future<ComicDownloadsRes> activeDownloads({
    Iterable<int> includeIds = const <int>[],
  }) async {
    final database = _ensureBoundToCurrentStorage();
    final uniqueIds = includeIds.toSet().toList(growable: false);
    if (uniqueIds.length > _maxActiveQueryIncludeIds) {
      return downloads();
    }
    final String where;
    final List<Object?> whereArgs;
    if (uniqueIds.isEmpty) {
      where = 'status = ? OR deleting = 1';
      whereArgs = <Object?>[downloadStatusPending];
    } else {
      final placeholders = List<String>.filled(uniqueIds.length, '?').join(',');
      where = 'status = ? OR deleting = 1 OR id IN ($placeholders)';
      whereArgs = <Object?>[downloadStatusPending, ...uniqueIds];
    }
    final rows = await database.query(
      _downloadsTable,
      columns: _downloadListColumns,
      where: where,
      whereArgs: whereArgs,
      orderBy: 'created_at DESC, id DESC',
    );
    final list = rows.map(_mapDownloadDto).toList(growable: false);
    return ComicDownloadsRes(downloads: list);
  }

  Future<ComicDownloadInfoDto> downloadInfo({required int id}) async {
    final database = _ensureBoundToCurrentStorage();
    final rows = await database.query(
      _downloadsTable,
      where: 'id = ?',
      whereArgs: <Object?>[id],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw StateError('Download comic $id not found.');
    }
    return _mapDownloadInfoDto(rows.first);
  }

  Future<DownloadComicPages> downloadPages({required int id}) async {
    final database = _ensureBoundToCurrentStorage();
    final rows = await database.query(
      _downloadPagesTable,
      where: 'comic_id = ?',
      whereArgs: <Object?>[id],
      orderBy: 'page_index ASC',
    );
    final pages = rows.map(_mapDownloadPageDto).toList(growable: false);
    return DownloadComicPages(pages: pages);
  }

  Future<void> pushToDownloads({
    required String host,
    required List<ComicSimple> comics,
  }) async {
    final database = _ensureBoundToCurrentStorage();
    if (comics.isEmpty) {
      return;
    }
    await _ensureConcurrencyLoaded();

    final trimmedHost = host.trim();
    final seenIds = <int>{};
    final baseNow = DateTime.now().millisecondsSinceEpoch;
    var offset = 0;

    for (final comic in comics) {
      if (!seenIds.add(comic.id)) {
        continue;
      }
      final now = baseNow + offset;
      offset++;

      var shouldEnqueue = false;
      await _runComicIoLock(comic.id, () async {
        if (!_isStorageActive(database)) {
          return;
        }
        final existing = await database.query(
          _downloadsTable,
          where: 'id = ?',
          whereArgs: <Object?>[comic.id],
          limit: 1,
        );
        if (existing.isEmpty) {
          await _runDbWrite(database, (d) async {
            await d.insert(
              _downloadsTable,
              <String, Object?>{
                'id': comic.id,
                'host': trimmedHost,
                'cover': comic.cover,
                'title': comic.title,
                'status': downloadStatusPending,
                'cover_download': 0,
                'fetched_info': 0,
                'fetch_page': 0,
                'page_count': 0,
                'page_down': 0,
                'deleting': 0,
                'cover_path': '',
                'labels_json': '[]',
                'tags_json': '[]',
                'description': '',
                'created_at': now,
                'updated_at': now,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          });
          shouldEnqueue = true;
          return;
        }

        final row = existing.first;
        final deleting = _asBool(row['deleting']);
        final status = _asInt(row['status']);

        if (deleting) {
          final active = _activeComics[comic.id];
          if (active != null) {
            active.cancel();
          }
          await _deleteComicFilesAndRowsUnlocked(database, comic.id);
          _removeActiveState(comic.id, active);
          final prevUpdatedAt = _asInt(row['updated_at']);
          final updatedAt = now > prevUpdatedAt ? now : prevUpdatedAt + 1;
          await _runDbWrite(database, (d) async {
            await d.insert(
              _downloadsTable,
              <String, Object?>{
                'id': comic.id,
                'host': trimmedHost,
                'cover': comic.cover,
                'title': comic.title,
                'status': downloadStatusPending,
                'cover_download': 0,
                'fetched_info': 0,
                'fetch_page': 0,
                'page_count': 0,
                'page_down': 0,
                'deleting': 0,
                'cover_path': '',
                'labels_json': '[]',
                'tags_json': '[]',
                'description': '',
                'created_at': now,
                'updated_at': updatedAt,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          });
          shouldEnqueue = true;
          return;
        }

        if (status == downloadStatusSuccess) {
          shouldEnqueue = false;
          return;
        }

        if (status == downloadStatusFailed || status == downloadStatusPaused) {
          final resolvedHost = trimmedHost.isNotEmpty
              ? trimmedHost
              : _asString(row['host']);
          final resolvedCover = _asString(row['cover']).isNotEmpty
              ? _asString(row['cover'])
              : comic.cover;
          final resolvedTitle = _asString(row['title']).isNotEmpty
              ? _asString(row['title'])
              : comic.title;
          await _runDbWrite(database, (d) async {
            await d.transaction((txn) async {
              await txn.rawUpdate(
                'UPDATE $_downloadsTable '
                'SET host = ?, cover = ?, title = ?, status = ?, '
                'updated_at = MAX(updated_at, ?) '
                'WHERE id = ?',
                <Object?>[
                  resolvedHost,
                  resolvedCover,
                  resolvedTitle,
                  downloadStatusPending,
                  now,
                  comic.id,
                ],
              );
              if (status == downloadStatusFailed) {
                await txn.update(
                  _downloadPagesTable,
                  <String, Object?>{'status': downloadStatusPending},
                  where: 'comic_id = ? AND status = ?',
                  whereArgs: <Object?>[comic.id, downloadStatusFailed],
                );
              }
            });
          });
          shouldEnqueue = true;
          return;
        }

        // status == downloadStatusPending: preserve progress and ensure active.
        shouldEnqueue = true;
      });

      if (shouldEnqueue && _isStorageActive(database)) {
        await _enqueueComicFromDb(database, comic.id);
      }
    }

    _syncBusyState();
    _pump();
  }

  Future<void> resetDownload() async {
    final database = _ensureBoundToCurrentStorage();
    await _ensureConcurrencyLoaded();
    await _cleanupStaleDeletingRows(database);

    final now = DateTime.now().millisecondsSinceEpoch;
    await _runDbWrite(database, (d) async {
      await d.transaction((txn) async {
        await txn.rawUpdate(
          'UPDATE $_downloadsTable '
          'SET status = ?, updated_at = MAX(updated_at, ?) '
          'WHERE status = ? AND deleting = 0',
          <Object?>[downloadStatusPending, now, downloadStatusFailed],
        );
        await txn.rawUpdate(
          '''
          UPDATE $_downloadPagesTable
          SET status = ?
          WHERE status = ?
            AND comic_id IN (
              SELECT id FROM $_downloadsTable WHERE deleting = 0
            )
          ''',
          <Object?>[downloadStatusPending, downloadStatusFailed],
        );
      });
    });

    await _enqueueAllPendingFromDb(database);
    _syncBusyState();
    _pump();
  }

  Future<void> resumeDownloads() async {
    final database = _ensureBoundToCurrentStorage();
    await _ensureConcurrencyLoaded();
    await _cleanupStaleDeletingRows(database);
    await _enqueueAllPendingFromDb(database);
    _syncBusyState();
    _pump();
  }

  Future<void> deleteDownloadById({required int id}) async {
    final database = _ensureBoundToCurrentStorage();

    final existingState = _activeComics[id];
    if (existingState != null) {
      existingState.cancel();
    }

    await _runComicIoLock(id, () async {
      if (!_isStorageActive(database)) {
        return;
      }
      final current = _activeComics[id];
      if (current != null) {
        current.cancel();
      }

      final now = DateTime.now().millisecondsSinceEpoch;
      await _runDbWrite(database, (d) async {
        await d.rawUpdate(
          'UPDATE $_downloadsTable '
          'SET deleting = 1, '
          'updated_at = CASE WHEN updated_at >= ? THEN updated_at + 1 ELSE ? END '
          'WHERE id = ?',
          <Object?>[now, now, id],
        );
      });

      await _deleteComicFilesAndRowsUnlocked(database, id);
      _removeActiveState(id, current);
    });

    _syncBusyState();
    _pump();
  }

  Future<void> pauseDownloadById({required int id}) async {
    final database = _ensureBoundToCurrentStorage();

    final existingState = _activeComics[id];
    if (existingState != null) {
      existingState.cancel();
    }

    await _pauseComicByIdLocked(database, id);

    _syncBusyState();
    _pump();
  }

  Future<void> _pauseComicByIdLocked(Database database, int id) async {
    await _runComicIoLock(id, () async {
      if (!_isStorageActive(database)) {
        return;
      }
      final current = _activeComics[id];
      if (current != null) {
        current.cancel();
      }

      final now = DateTime.now().millisecondsSinceEpoch;
      await _runDbWrite(database, (d) async {
        await d.rawUpdate(
          'UPDATE $_downloadsTable '
          'SET status = ?, updated_at = MAX(updated_at, ?) '
          'WHERE id = ? AND deleting = 0 AND status = ?',
          <Object?>[downloadStatusPaused, now, id, downloadStatusPending],
        );
      });

      await _cleanPartFiles(_comicDirectory(id));
      _removeActiveState(id, current);
    });
  }

  Future<void> resumeDownloadById({required int id}) async {
    final database = _ensureBoundToCurrentStorage();
    await _ensureConcurrencyLoaded();

    var shouldEnqueue = false;
    await _runComicIoLock(id, () async {
      if (!_isStorageActive(database)) {
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      final updated = await _runDbWrite(database, (d) async {
        return d.rawUpdate(
          'UPDATE $_downloadsTable '
          'SET status = ?, updated_at = MAX(updated_at, ?) '
          'WHERE id = ? AND deleting = 0 AND status = ?',
          <Object?>[downloadStatusPending, now, id, downloadStatusPaused],
        );
      });
      shouldEnqueue = updated > 0;
    });

    if (shouldEnqueue && _isStorageActive(database)) {
      await _enqueueComicFromDb(database, id);
    }

    _syncBusyState();
    _pump();
  }

  Future<void> pauseAllDownloads() async {
    final database = _ensureBoundToCurrentStorage();
    final rows = await database.query(
      _downloadsTable,
      columns: const <String>['id'],
      where: 'status = ? AND deleting = 0',
      whereArgs: <Object?>[downloadStatusPending],
    );
    if (!_isStorageActive(database)) {
      return;
    }

    final targetIds = <int>{
      for (final row in rows) _asInt(row['id']),
      ..._activeComics.keys,
    };
    if (targetIds.isEmpty) {
      return;
    }

    for (final id in targetIds) {
      _activeComics[id]?.cancel();
    }

    for (final id in targetIds) {
      if (!_isStorageActive(database)) {
        break;
      }
      await _pauseComicByIdLocked(database, id);
    }

    _syncBusyState();
    _pump();
  }

  Future<void> resumePausedDownloads() async {
    final database = _ensureBoundToCurrentStorage();
    await _ensureConcurrencyLoaded();

    final rows = await database.query(
      _downloadsTable,
      columns: const <String>['id'],
      where: 'status = ? AND deleting = 0',
      whereArgs: <Object?>[downloadStatusPaused],
      orderBy: 'created_at ASC, id ASC',
    );
    if (!_isStorageActive(database) || rows.isEmpty) {
      return;
    }

    final targetIds = rows.map((row) => _asInt(row['id'])).toList(growable: false);
    for (final id in targetIds) {
      if (!_isStorageActive(database)) {
        break;
      }
      var shouldEnqueue = false;
      await _runComicIoLock(id, () async {
        if (!_isStorageActive(database)) {
          return;
        }
        final now = DateTime.now().millisecondsSinceEpoch;
        final updated = await _runDbWrite(database, (d) async {
          return d.rawUpdate(
            'UPDATE $_downloadsTable '
            'SET status = ?, updated_at = MAX(updated_at, ?) '
            'WHERE id = ? AND deleting = 0 AND status = ?',
            <Object?>[downloadStatusPending, now, id, downloadStatusPaused],
          );
        });
        shouldEnqueue = updated > 0;
      });
      if (shouldEnqueue && _isStorageActive(database)) {
        await _enqueueComicFromDb(database, id);
      }
    }

    _syncBusyState();
    _pump();
  }

  Future<void> deleteDownloadsByIds({required Iterable<int> ids}) async {
    final database = _ensureBoundToCurrentStorage();
    final uniqueIds = ids.toSet().toList(growable: false);
    if (uniqueIds.isEmpty) {
      return;
    }

    for (final id in uniqueIds) {
      _activeComics[id]?.cancel();
    }

    for (final id in uniqueIds) {
      if (!_isStorageActive(database)) {
        break;
      }
      await _runComicIoLock(id, () async {
        if (!_isStorageActive(database)) {
          return;
        }
        final current = _activeComics[id];
        if (current != null) {
          current.cancel();
        }

        final now = DateTime.now().millisecondsSinceEpoch;
        await _runDbWrite(database, (d) async {
          await d.rawUpdate(
            'UPDATE $_downloadsTable '
            'SET deleting = 1, '
            'updated_at = CASE WHEN updated_at >= ? THEN updated_at + 1 ELSE ? END '
            'WHERE id = ?',
            <Object?>[now, now, id],
          );
        });

        await _deleteComicFilesAndRowsUnlocked(database, id);
        _removeActiveState(id, current);
      });
    }

    _syncBusyState();
    _pump();
  }

  Future<void> _cleanupStaleDeletingRows(Database database) async {
    if (!_isStorageActive(database)) {
      return;
    }
    final deletingRows = await database.query(
      _downloadsTable,
      columns: const <String>['id', 'created_at', 'updated_at'],
      where: 'deleting = 1',
    );
    if (!_isStorageActive(database) || deletingRows.isEmpty) {
      return;
    }
    for (final row in deletingRows) {
      final comicId = _asInt(row['id']);
      final expectedCreatedAt = _asInt(row['created_at']);
      final expectedUpdatedAt = _asInt(row['updated_at']);
      await _runComicIoLock(comicId, () async {
        if (!_isStorageActive(database)) {
          return;
        }
        // Recheck under this comic's lock so a concurrent re-add or newer
        // lifecycle transition cannot be deleted by an earlier sweep.
        final currentRows = await database.query(
          _downloadsTable,
          columns: const <String>['id'],
          where: 'id = ? AND deleting = 1 AND created_at = ? AND updated_at = ?',
          whereArgs: <Object?>[comicId, expectedCreatedAt, expectedUpdatedAt],
          limit: 1,
        );
        if (!_isStorageActive(database) || currentRows.isEmpty) {
          return;
        }
        final active = _activeComics[comicId];
        if (active != null) {
          active.cancel();
        }
        await _deleteComicFilesAndRowsUnlocked(database, comicId);
        _removeActiveState(comicId, active);
      });
    }
  }

  Future<void> _enqueueAllPendingFromDb(Database database) async {
    if (!_isStorageActive(database)) {
      return;
    }
    final pendingRows = await database.query(
      _downloadsTable,
      columns: const <String>['id'],
      where: 'status = ? AND deleting = 0',
      whereArgs: <Object?>[downloadStatusPending],
      orderBy: 'created_at ASC, id ASC',
    );
    for (final row in pendingRows) {
      final comicId = _asInt(row['id']);
      await _enqueueComicFromDb(database, comicId);
    }
  }

  Future<void> _enqueueComicFromDb(Database database, int comicId) async {
    final existing = _activeComics[comicId];
    if (existing != null && !existing.isCancelled) {
      return;
    }

    final startStopGeneration = _stopGeneration;
    _ComicWorkState? createdState;

    await _runComicIoLock(comicId, () async {
      if (!_isStorageActive(database) ||
          _stopGeneration != startStopGeneration) {
        return;
      }
      final current = _activeComics[comicId];
      if (current != null && !current.isCancelled) {
        return;
      }

      final rows = await database.query(
        _downloadsTable,
        where: 'id = ? AND deleting = 0 AND status = ?',
        whereArgs: <Object?>[comicId, downloadStatusPending],
        limit: 1,
      );
      if (rows.isEmpty ||
          !_isStorageActive(database) ||
          _stopGeneration != startStopGeneration) {
        return;
      }

      final row = rows.first;
      final comicDir = _comicDirectory(comicId);
      await _cleanPartFiles(comicDir);
      if (!_isStorageActive(database) ||
          _stopGeneration != startStopGeneration) {
        return;
      }

      final host = _asString(row['host']);
      final cover = _asString(row['cover']);
      var coverDownload = _asBool(row['cover_download']);
      final coverPath = _asString(row['cover_path']);
      final fetchedInfo = _asBool(row['fetched_info']);
      final fetchPage = _asBool(row['fetch_page']);

      // Reconcile cover file on disk asynchronously.
      if (coverDownload && !await _isValidFile(coverPath)) {
        if (!_isStorageActive(database) ||
            _stopGeneration != startStopGeneration) {
          return;
        }
        coverDownload = false;
        final now = DateTime.now().millisecondsSinceEpoch;
        await _runDbWrite(database, (d) async {
          await d.rawUpdate(
            "UPDATE $_downloadsTable "
            "SET cover_download = 0, cover_path = '', "
            'updated_at = MAX(updated_at, ?) '
            'WHERE id = ?',
            <Object?>[now, comicId],
          );
        });
      }

      final state = _ComicWorkState(
        id: comicId,
        host: host,
        cover: cover,
        runId: _nextRunId++,
        fetchedInfo: fetchedInfo,
        fetchPage: fetchPage,
        coverDownload: coverDownload,
      );

      // Reconcile per-page state on disk with bounded async stat when page
      // list has already been fetched.
      if (fetchPage) {
        final pageRows = await database.query(
          _downloadPagesTable,
          where: 'comic_id = ?',
          whereArgs: <Object?>[comicId],
          orderBy: 'page_index ASC',
        );
        if (!_isStorageActive(database) ||
            _stopGeneration != startStopGeneration) {
          return;
        }

        final successPaths = <String>[];
        for (final pRow in pageRows) {
          final pageIndex = _asInt(pRow['page_index']);
          final pageStatus = _asInt(pRow['status']);
          state.pageMeta[pageIndex] = ComicPage(
            caption: _asString(pRow['caption']),
            url: _asString(pRow['url']),
          );
          if (pageStatus == downloadStatusSuccess) {
            successPaths.add(_asString(pRow['path']));
          }
        }

        final validFlags = await _validateFilesBounded(successPaths);
        if (!_isStorageActive(database) ||
            _stopGeneration != startStopGeneration) {
          return;
        }

        final missingDonePages = <int>[];
        final failedPagesToReset = <int>[];
        var validDoneCount = 0;
        var successIdx = 0;

        for (final pRow in pageRows) {
          final pageIndex = _asInt(pRow['page_index']);
          final pageStatus = _asInt(pRow['status']);

          if (pageStatus == downloadStatusSuccess) {
            if (validFlags[successIdx++]) {
              validDoneCount++;
            } else {
              missingDonePages.add(pageIndex);
              state.pendingPages.add(pageIndex);
            }
          } else {
            if (pageStatus == downloadStatusFailed) {
              failedPagesToReset.add(pageIndex);
            }
            state.pendingPages.add(pageIndex);
          }
        }

        final storedPageCount = _asInt(row['page_count']);
        final storedPageDown = _asInt(row['page_down']);
        final actualPageCount = pageRows.length;

        if (missingDonePages.isNotEmpty ||
            failedPagesToReset.isNotEmpty ||
            storedPageCount != actualPageCount ||
            storedPageDown != validDoneCount) {
          final now = DateTime.now().millisecondsSinceEpoch;
          await _runDbWrite(database, (d) async {
            await d.transaction((txn) async {
              for (final idx in missingDonePages) {
                await txn.update(
                  _downloadPagesTable,
                  <String, Object?>{
                    'width': 0,
                    'height': 0,
                    'format': '',
                    'path': '',
                    'status': downloadStatusPending,
                  },
                  where: 'comic_id = ? AND page_index = ?',
                  whereArgs: <Object?>[comicId, idx],
                );
              }
              for (final idx in failedPagesToReset) {
                await txn.update(
                  _downloadPagesTable,
                  <String, Object?>{'status': downloadStatusPending},
                  where: 'comic_id = ? AND page_index = ?',
                  whereArgs: <Object?>[comicId, idx],
                );
              }
              await txn.rawUpdate(
                'UPDATE $_downloadsTable '
                'SET page_count = ?, page_down = ?, '
                'updated_at = MAX(updated_at, ?) '
                'WHERE id = ?',
                <Object?>[actualPageCount, validDoneCount, now, comicId],
              );
            });
          });
        }
      }

      if (!_isStorageActive(database) ||
          _stopGeneration != startStopGeneration) {
        return;
      }

      if (state.isCompletelyDone) {
        final now = DateTime.now().millisecondsSinceEpoch;
        await _runDbWrite(database, (d) async {
          await d.rawUpdate(
            'UPDATE $_downloadsTable '
            'SET status = ?, updated_at = MAX(updated_at, ?) '
            'WHERE id = ? AND deleting = 0',
            <Object?>[downloadStatusSuccess, now, comicId],
          );
        });
        return;
      }

      _activeComics[comicId] = state;
      if (!_scheduleOrder.contains(comicId)) {
        _scheduleOrder.add(comicId);
      }
      createdState = state;
    });

    if (createdState != null) {
      _syncBusyState();
    }
  }

  void _pump() {
    if (_pumping) {
      _pumpAgain = true;
      return;
    }
    _pumping = true;
    try {
      do {
        _pumpAgain = false;
        final database = _boundDb;
        if (database == null || !database.isOpen) {
          break;
        }

        while (_inFlightGlobal < _concurrency && _scheduleOrder.isNotEmpty) {
          final nextState = _pickNextWorkState();
          if (nextState == null) {
            break;
          }
          _dispatchOneUnit(database, nextState);
        }

        // Check if any active comic is ready to finalize.
        final snapshot = List<_ComicWorkState>.from(_activeComics.values);
        for (final state in snapshot) {
          _maybeFinalizeComic(database, state);
        }
      } while (_pumpAgain);
    } finally {
      _pumping = false;
      _syncBusyState();
    }
  }

  _ComicWorkState? _pickNextWorkState() {
    final len = _scheduleOrder.length;
    for (var i = 0; i < len; i++) {
      final comicId = _scheduleOrder[i];
      final state = _activeComics[comicId];
      if (state == null || state.isCancelled) {
        continue;
      }
      if (state.hasNextWork) {
        // Round-robin: rotate chosen comic to the tail so other comics share
        // concurrency slots fairly.
        _scheduleOrder.removeAt(i);
        _scheduleOrder.add(comicId);
        return state;
      }
    }
    return null;
  }

  void _dispatchOneUnit(Database database, _ComicWorkState state) {
    if (!state.fetchedInfo && !state.infoInFlight) {
      state.infoInFlight = true;
      _launchSlot(database, state, () => _runFetchInfo(database, state));
      return;
    }
    if (!state.fetchPage && !state.pagesInFlight) {
      state.pagesInFlight = true;
      _launchSlot(database, state, () => _runFetchPages(database, state));
      return;
    }
    if (state.needsCover && !state.coverInFlight) {
      state.coverInFlight = true;
      _launchSlot(database, state, () => _runFetchCover(database, state));
      return;
    }
    if (state.pendingPages.isNotEmpty) {
      final pageIndex = state.pendingPages.removeFirst();
      state.inFlightPages.add(pageIndex);
      _launchSlot(
        database,
        state,
        () => _runFetchPage(database, state, pageIndex),
      );
    }
  }

  void _launchSlot(
    Database database,
    _ComicWorkState state,
    Future<void> Function() work,
  ) {
    _inFlightGlobal++;
    _syncBusyState();
    unawaited(
      work().catchError((Object _, StackTrace _) {}).whenComplete(() {
        _inFlightGlobal--;
        _maybeFinalizeComic(database, state);
        _syncBusyState();
        _pump();
      }),
    );
  }

  Future<void> _runFetchInfo(Database database, _ComicWorkState state) async {
    try {
      final infoResult = await _withRetries(
        state,
        () => _dataSource.fetchComicInfo(host: state.host, id: state.id),
      );
      if (state.isCancelled || !_isStorageActive(database)) {
        return;
      }

      await _runComicIoLock(state.id, () async {
        if (state.isCancelled || !_isStorageActive(database)) {
          return;
        }
        final now = DateTime.now().millisecondsSinceEpoch;
        await _runDbWrite(database, (d) async {
          await d.rawUpdate(
            'UPDATE $_downloadsTable '
            'SET fetched_info = 1, labels_json = ?, tags_json = ?, '
            'description = ?, updated_at = MAX(updated_at, ?) '
            'WHERE id = ? AND deleting = 0',
            <Object?>[
              jsonEncode(infoResult.comicInfo.labels),
              jsonEncode(infoResult.comicInfo.tags),
              infoResult.comicInfo.description,
              now,
              state.id,
            ],
          );
        });
        state.fetchedInfo = true;
      });
    } on _CancelledException {
      // Cancelled; ignore cleanly.
    } catch (_) {
      if (!state.isCancelled) {
        state.hasFatalFailure = true;
      }
    } finally {
      state.infoInFlight = false;
    }
  }

  Future<void> _runFetchPages(Database database, _ComicWorkState state) async {
    try {
      final pagesResult = await _withRetries(
        state,
        () => _dataSource.fetchComicPages(host: state.host, id: state.id),
      );
      if (state.isCancelled || !_isStorageActive(database)) {
        return;
      }

      await _runComicIoLock(state.id, () async {
        if (state.isCancelled || !_isStorageActive(database)) {
          return;
        }
        final pages = pagesResult.pages;
        final now = DateTime.now().millisecondsSinceEpoch;

        final pendingIndices = <int>[];
        await _runDbWrite(database, (d) async {
          await d.transaction((txn) async {
            for (var i = 0; i < pages.length; i++) {
              final page = pages[i];
              await txn.insert(
                _downloadPagesTable,
                <String, Object?>{
                  'comic_id': state.id,
                  'page_index': i,
                  'width': 0,
                  'height': 0,
                  'format': '',
                  'path': '',
                  'url': page.url,
                  'caption': page.caption,
                  'status': downloadStatusPending,
                },
                conflictAlgorithm: ConflictAlgorithm.ignore,
              );
            }
            final existingRows = await txn.query(
              _downloadPagesTable,
              columns: const <String>['page_index', 'status'],
              where: 'comic_id = ?',
              whereArgs: <Object?>[state.id],
              orderBy: 'page_index ASC',
            );
            var doneCount = 0;
            for (final row in existingRows) {
              final idx = _asInt(row['page_index']);
              if (_asInt(row['status']) == downloadStatusSuccess) {
                doneCount++;
              } else {
                pendingIndices.add(idx);
              }
            }
            await txn.rawUpdate(
              'UPDATE $_downloadsTable '
              'SET fetch_page = 1, page_count = ?, page_down = ?, '
              'updated_at = MAX(updated_at, ?) '
              'WHERE id = ? AND deleting = 0',
              <Object?>[pages.length, doneCount, now, state.id],
            );
          });
        });

        state.pendingPages.clear();
        state.pageMeta.clear();
        for (var i = 0; i < pages.length; i++) {
          state.pageMeta[i] = pages[i];
        }
        state.pendingPages.addAll(pendingIndices);
        state.fetchPage = true;
      });
    } on _CancelledException {
      // Cancelled; ignore cleanly.
    } catch (_) {
      if (!state.isCancelled) {
        state.hasFatalFailure = true;
      }
    } finally {
      state.pagesInFlight = false;
    }
  }

  Future<void> _runFetchCover(Database database, _ComicWorkState state) async {
    try {
      final coverUrl = state.cover.trim();
      if (coverUrl.isEmpty) {
        return;
      }

      final cached = await _withRetries(
        state,
        () => _fetchAndValidateCachedImage(
          host: state.host,
          url: coverUrl,
        ),
      );
      if (state.isCancelled || !_isStorageActive(database)) {
        return;
      }

      await _runComicIoLock(state.id, () async {
        if (state.isCancelled || !_isStorageActive(database)) {
          return;
        }
        final sourceFile = File(cached.localPath);
        final format = await _detectImageFormat(
          sourceFile,
          cached.localPath,
          coverUrl,
        );
        final comicDir = _comicDirectory(state.id);
        final copiedPath = await _copyToTargetFile(
          sourceFile: sourceFile,
          targetDir: comicDir,
          fileName: 'cover.$format',
          runId: state.runId,
        );

        if (state.isCancelled || !_isStorageActive(database)) {
          return;
        }

        final now = DateTime.now().millisecondsSinceEpoch;
        await _runDbWrite(database, (d) async {
          await d.rawUpdate(
            'UPDATE $_downloadsTable '
            'SET cover_download = 1, cover_path = ?, '
            'updated_at = MAX(updated_at, ?) '
            'WHERE id = ? AND deleting = 0',
            <Object?>[copiedPath, now, state.id],
          );
        });
        state.coverDownload = true;
      });
    } on _CancelledException {
      // Cancelled; ignore cleanly.
    } catch (_) {
      if (!state.isCancelled) {
        state.hasFatalFailure = true;
      }
    } finally {
      state.coverInFlight = false;
    }
  }

  Future<void> _runFetchPage(
    Database database,
    _ComicWorkState state,
    int pageIndex,
  ) async {
    try {
      final page = state.pageMeta[pageIndex];
      if (page == null) {
        throw StateError('Missing page metadata for ${state.id}#$pageIndex');
      }

      final cached = await _withRetries(
        state,
        () => _fetchAndValidateCachedImage(
          host: state.host,
          url: page.url,
        ),
      );
      if (state.isCancelled || !_isStorageActive(database)) {
        return;
      }

      await _runComicIoLock(state.id, () async {
        if (state.isCancelled || !_isStorageActive(database)) {
          return;
        }
        final sourceFile = File(cached.localPath);
        final format = await _detectImageFormat(
          sourceFile,
          cached.localPath,
          page.url,
        );
        final pagesDir = _comicPagesDirectory(state.id);
        final fileName = '${pageIndex.toString().padLeft(5, '0')}.$format';
        final copiedPath = await _copyToTargetFile(
          sourceFile: sourceFile,
          targetDir: pagesDir,
          fileName: fileName,
          runId: state.runId,
        );

        if (state.isCancelled || !_isStorageActive(database)) {
          return;
        }

        final now = DateTime.now().millisecondsSinceEpoch;
        await _runDbWrite(database, (d) async {
          await d.transaction((txn) async {
            final newlyCompleted = await txn.update(
              _downloadPagesTable,
              <String, Object?>{
                'width': cached.width,
                'height': cached.height,
                'format': format,
                'path': copiedPath,
                'status': downloadStatusSuccess,
              },
              where: 'comic_id = ? AND page_index = ? AND status != ?',
              whereArgs: <Object?>[state.id, pageIndex, downloadStatusSuccess],
            );
            if (newlyCompleted > 0) {
              await txn.rawUpdate(
                'UPDATE $_downloadsTable '
                'SET page_down = MIN(page_count, page_down + 1), '
                'updated_at = MAX(updated_at, ?) '
                'WHERE id = ? AND deleting = 0',
                <Object?>[now, state.id],
              );
            }
          });
        });
      });
    } on _CancelledException {
      // Cancelled; ignore cleanly.
    } catch (_) {
      if (!state.isCancelled) {
        state.hasFatalFailure = true;
        if (_isStorageActive(database)) {
          try {
            await _runComicIoLock(state.id, () async {
              if (state.isCancelled || !_isStorageActive(database)) {
                return;
              }
              await _runDbWrite(database, (d) async {
                await d.update(
                  _downloadPagesTable,
                  <String, Object?>{'status': downloadStatusFailed},
                  where: 'comic_id = ? AND page_index = ?',
                  whereArgs: <Object?>[state.id, pageIndex],
                );
              });
            });
          } catch (_) {}
        }
      }
    } finally {
      state.inFlightPages.remove(pageIndex);
    }
  }

  void _maybeFinalizeComic(Database database, _ComicWorkState state) {
    if (!identical(_activeComics[state.id], state)) {
      return;
    }
    if (state.isCancelled) {
      _removeActiveState(state.id, state);
      return;
    }
    if (state.finalizing) {
      return;
    }

    int? targetStatus;
    if (state.hasFatalFailure && state.inFlightCount == 0) {
      targetStatus = downloadStatusFailed;
    } else if (state.isCompletelyDone) {
      targetStatus = downloadStatusSuccess;
    }

    if (targetStatus == null) {
      return;
    }

    state.finalizing = true;
    _finalizingRunIds.add(state.runId);
    _syncBusyState();

    final finalStatus = targetStatus;
    unawaited(
      _finalizeComicAsync(
        database,
        state,
        finalStatus,
      ).catchError((Object _, StackTrace _) {}).whenComplete(() {
        _finalizingRunIds.remove(state.runId);
        _removeActiveState(state.id, state);
        _syncBusyState();
        _pump();
      }),
    );
  }

  Future<void> _finalizeComicAsync(
    Database database,
    _ComicWorkState state,
    int finalStatus,
  ) async {
    await _runComicIoLock(state.id, () async {
      if (state.isCancelled || !_isStorageActive(database)) {
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      await _runDbWrite(database, (d) async {
        if (finalStatus == downloadStatusSuccess) {
          final doneRows = await d.rawQuery(
            'SELECT COUNT(*) FROM $_downloadPagesTable '
            'WHERE comic_id = ? AND status = ?',
            <Object?>[state.id, downloadStatusSuccess],
          );
          final totalRows = await d.rawQuery(
            'SELECT COUNT(*) FROM $_downloadPagesTable WHERE comic_id = ?',
            <Object?>[state.id],
          );
          final doneCount = Sqflite.firstIntValue(doneRows) ?? 0;
          final totalCount = Sqflite.firstIntValue(totalRows) ?? 0;
          final resolvedStatus = doneCount == totalCount
              ? downloadStatusSuccess
              : downloadStatusFailed;
          await d.rawUpdate(
            'UPDATE $_downloadsTable '
            'SET status = ?, page_count = ?, page_down = ?, '
            'updated_at = MAX(updated_at, ?) '
            'WHERE id = ? AND deleting = 0',
            <Object?>[resolvedStatus, totalCount, doneCount, now, state.id],
          );
        } else {
          await d.rawUpdate(
            'UPDATE $_downloadsTable '
            'SET status = ?, updated_at = MAX(updated_at, ?) '
            'WHERE id = ? AND deleting = 0',
            <Object?>[downloadStatusFailed, now, state.id],
          );
        }
      });
    });
  }

  void _removeActiveState(int comicId, _ComicWorkState? expected) {
    final current = _activeComics[comicId];
    if (expected == null || identical(current, expected)) {
      _activeComics.remove(comicId);
      _scheduleOrder.remove(comicId);
    }
  }

  Future<CacheImageResult> _fetchAndValidateCachedImage({
    required String host,
    required String url,
  }) async {
    final res = await _dataSource.cacheImage(host: host, url: url);
    if (res.localPath.trim().isEmpty) {
      throw StateError('cacheImage returned an empty localPath for $url');
    }
    final sourceFile = File(res.localPath);
    if (!await sourceFile.exists()) {
      throw FileSystemException('Cached image file does not exist', res.localPath);
    }
    if (await sourceFile.length() <= 0) {
      throw FileSystemException('Cached image file is empty', res.localPath);
    }
    return res;
  }

  Future<T> _withRetries<T>(
    _ComicWorkState state,
    Future<T> Function() action,
  ) async {
    Object? lastError;
    StackTrace? lastStack;
    final attempts = _maxRetryAttempts < 1 ? 1 : _maxRetryAttempts;

    for (var attempt = 1; attempt <= attempts; attempt++) {
      if (state.isCancelled) {
        throw const _CancelledException();
      }
      try {
        return await _raceCancel(state, action);
      } on _CancelledException {
        rethrow;
      } catch (error, stackTrace) {
        lastError = error;
        lastStack = stackTrace;
        if (state.isCancelled) {
          throw const _CancelledException();
        }
        if (attempt < attempts) {
          final delay = Duration(
            microseconds: _retryBaseDelay.inMicroseconds * attempt,
          );
          await _delayOrCancel(delay, state);
        }
      }
    }

    Error.throwWithStackTrace(
      lastError ?? StateError('Download step failed.'),
      lastStack ?? StackTrace.current,
    );
  }

  Future<T> _raceCancel<T>(
    _ComicWorkState state,
    Future<T> Function() action,
  ) {
    if (state.isCancelled) {
      return Future<T>.error(const _CancelledException());
    }
    final completer = Completer<T>();

    unawaited(
      state.onCancel.then((_) {
        if (!completer.isCompleted) {
          completer.completeError(const _CancelledException());
        }
      }),
    );

    final Future<T> op;
    try {
      op = action();
    } catch (error, stackTrace) {
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
      return completer.future;
    }

    op.then(
      (value) {
        if (!completer.isCompleted) {
          completer.complete(value);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );

    return completer.future;
  }

  Future<void> _delayOrCancel(Duration duration, _ComicWorkState state) async {
    if (state.isCancelled || duration <= Duration.zero) {
      return;
    }
    final completer = Completer<void>();
    final timer = Timer(duration, () {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    unawaited(
      state.onCancel.then((_) {
        timer.cancel();
        if (!completer.isCompleted) {
          completer.complete();
        }
      }),
    );
    await completer.future;
    timer.cancel();
  }

  Directory _comicDirectory(int comicId) {
    final basePath = _boundDataDirPath ?? dataDir.path;
    return Directory(p.join(basePath, downloadsDirName, '$comicId'));
  }

  Directory _comicPagesDirectory(int comicId) {
    return Directory(p.join(_comicDirectory(comicId).path, 'pages'));
  }

  Future<void> _deleteComicFilesAndRowsUnlocked(
    Database database,
    int comicId,
  ) async {
    final dir = _comicDirectory(comicId);
    if (await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {
        // Best-effort recursive removal; retry once after a microtask yield.
        await Future<void>.delayed(Duration.zero);
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      }
    }

    if (_isStorageActive(database)) {
      await _runDbWrite(database, (d) async {
        await d.transaction((txn) async {
          await txn.delete(
            _downloadPagesTable,
            where: 'comic_id = ?',
            whereArgs: <Object?>[comicId],
          );
          await txn.delete(
            _downloadsTable,
            where: 'id = ?',
            whereArgs: <Object?>[comicId],
          );
        });
      });
    }
  }

  Future<void> _cleanPartFiles(Directory dir) async {
    if (!await dir.exists()) {
      return;
    }
    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File && p.basename(entity.path).contains('.part.')) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  Future<String> _copyToTargetFile({
    required File sourceFile,
    required Directory targetDir,
    required String fileName,
    required int runId,
  }) async {
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }
    final targetPath = p.join(targetDir.path, fileName);
    final partPath = '$targetPath.part.$runId';
    final partFile = File(partPath);
    final targetFile = File(targetPath);

    try {
      if (await partFile.exists()) {
        await partFile.delete();
      }
      await sourceFile.copy(partPath);
      if (!await partFile.exists() || await partFile.length() <= 0) {
        throw FileSystemException('Copied download file is empty', partPath);
      }
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await partFile.rename(targetPath);
      return targetPath;
    } catch (_) {
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<T> _runComicIoLock<T>(
    int comicId,
    Future<T> Function() action,
  ) {
    final previous = _localIoLocks[comicId] ?? Future<void>.value();
    final completer = Completer<T>();
    final next = previous.whenComplete(() async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    _localIoLocks[comicId] = next;
    unawaited(
      next.whenComplete(() {
        if (identical(_localIoLocks[comicId], next)) {
          _localIoLocks.remove(comicId);
        }
      }),
    );
    return completer.future;
  }

  Future<T> _runDbWrite<T>(
    Database database,
    Future<T> Function(Database database) action,
  ) {
    try {
      registerStorageWrite(database);
    } catch (error, stackTrace) {
      return Future<T>.error(error, stackTrace);
    }
    final completer = Completer<T>();
    _dbWriteLock = _dbWriteLock.whenComplete(() async {
      try {
        if (!database.isOpen) {
          throw StateError(
            'Storage database was closed before download write completed.',
          );
        }
        completer.complete(await action(database));
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        finishStorageWrite(database);
      }
    });
    return completer.future;
  }
}

ComicDownloadDto _mapDownloadDto(Map<String, Object?> row) {
  return ComicDownloadDto(
    host: _asString(row['host']),
    id: _asInt(row['id']),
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
  );
}

ComicDownloadInfoDto _mapDownloadInfoDto(Map<String, Object?> row) {
  return ComicDownloadInfoDto(
    host: _asString(row['host']),
    id: _asInt(row['id']),
    cover: _asString(row['cover']),
    title: _asString(row['title']),
    status: _asInt(row['status']),
    coverDownload: _asBool(row['cover_download']),
    pageCount: _asInt(row['page_count']),
    pageDown: _asInt(row['page_down']),
    deleting: _asBool(row['deleting']),
    labels: _decodeStringList(_asString(row['labels_json'])),
    tags: _decodeStringList(_asString(row['tags_json'])),
    description: _asString(row['description']),
  );
}

DownloadComicPageDto _mapDownloadPageDto(Map<String, Object?> row) {
  return DownloadComicPageDto(
    width: _asInt(row['width']),
    height: _asInt(row['height']),
    format: _asString(row['format']),
    path: _asString(row['path']),
    url: _asString(row['url']),
    caption: _asString(row['caption']),
  );
}

List<String> _decodeStringList(String rawJson) {
  if (rawJson.trim().isEmpty) {
    return const <String>[];
  }
  try {
    final decoded = jsonDecode(rawJson);
    if (decoded is List) {
      return decoded.map((e) => '$e').toList(growable: false);
    }
  } catch (_) {}
  return const <String>[];
}

int _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value) ?? 0;
  }
  return 0;
}

bool _asBool(Object? value) => _asInt(value) != 0;

String _asString(Object? value) => value is String ? value : '';

Future<bool> _isValidFile(String path) async {
  if (path.trim().isEmpty) {
    return false;
  }
  try {
    final stat = await FileStat.stat(path);
    return stat.type == FileSystemEntityType.file && stat.size > 0;
  } catch (_) {
    return false;
  }
}

Future<List<bool>> _validateFilesBounded(
  List<String> paths, {
  int maxConcurrency = _reconcileStatConcurrency,
}) async {
  final count = paths.length;
  if (count == 0) {
    return const <bool>[];
  }
  final results = List<bool>.filled(count, false);
  final workerCount = count < maxConcurrency ? count : maxConcurrency;
  var nextIndex = 0;

  Future<void> worker() async {
    while (true) {
      final idx = nextIndex++;
      if (idx >= count) {
        return;
      }
      results[idx] = await _isValidFile(paths[idx]);
    }
  }

  await Future.wait<void>(
    List<Future<void>>.generate(workerCount, (_) => worker()),
  );
  return results;
}

Future<String> _detectImageFormat(
  File sourceFile,
  String sourcePath,
  String url,
) async {
  try {
    final raf = await sourceFile.open(mode: FileMode.read);
    try {
      final header = await raf.read(16);
      final fromMagic = _formatFromMagicBytes(header);
      if (fromMagic != null) {
        return fromMagic;
      }
    } finally {
      await raf.close();
    }
  } catch (_) {}

  final fromPath = _normalizeExtension(p.extension(sourcePath));
  if (fromPath != null) {
    return fromPath;
  }

  final uri = Uri.tryParse(url);
  if (uri != null) {
    final fromUrl = _normalizeExtension(p.extension(uri.path));
    if (fromUrl != null) {
      return fromUrl;
    }
  }

  return 'jpg';
}

String? _formatFromMagicBytes(Uint8List bytes) {
  if (bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF) {
    return 'jpg';
  }
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47 &&
      bytes[4] == 0x0D &&
      bytes[5] == 0x0A &&
      bytes[6] == 0x1A &&
      bytes[7] == 0x0A) {
    return 'png';
  }
  if (bytes.length >= 4 &&
      bytes[0] == 0x47 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x38) {
    return 'gif';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'webp';
  }
  if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
    return 'bmp';
  }
  if (bytes.length >= 12 &&
      bytes[4] == 0x66 &&
      bytes[5] == 0x74 &&
      bytes[6] == 0x79 &&
      bytes[7] == 0x70 &&
      bytes[8] == 0x61 &&
      bytes[9] == 0x76 &&
      bytes[10] == 0x69 &&
      (bytes[11] == 0x66 || bytes[11] == 0x73)) {
    return 'avif';
  }
  return null;
}

String? _normalizeExtension(String rawExt) {
  var ext = rawExt.trim().toLowerCase();
  if (ext.startsWith('.')) {
    ext = ext.substring(1);
  }
  if (ext.isEmpty) {
    return null;
  }
  if (ext == 'jpeg') {
    return 'jpg';
  }
  if (RegExp(r'^[a-z0-9]{2,6}$').hasMatch(ext)) {
    return ext;
  }
  return null;
}
