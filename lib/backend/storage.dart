import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;
import 'package:wnacg/basic/serial_async_queue.dart';

import 'download_storage.dart' show resetDownloadStorageRuntimeState;
import 'offline.dart' show clearOfflineDownloadsRootCache;

/// Current SQLite schema version for the pure-Dart storage layer.
const int storageSchemaVersion = 5;

/// Isolated versioned directory name created inside the root storage directory
/// so unknown legacy files from earlier app versions are never modified,
/// overwritten, migrated, or deleted.
const String storageVersionDirName = 'dart_v1';

/// SQLite database filename stored inside [dataDir].
const String storageDbFileName = 'wnacg.db';

const String _propertiesTable = 'properties';
const String _viewLogTable = 'view_log';
const String _downloadsTable = 'downloads';
const String _downloadPagesTable = 'download_pages';
const String readerBookmarksTable = 'reader_bookmarks';
const String recommendTagCacheTable = 'recommend_tag_cache';
const String recommendFeedbackTable = 'recommend_feedback';
const String recommendFolderSnapshotsTable = 'recommend_folder_snapshots';
const String recommendFeedbackMigratedKeyPrefix = 'lab_tag_recommend_v2_fb_';
const int _recommendFeedbackInsertChunkSize = 150;
const String _backupRecommendPropertyKey = 'lab_tag_recommend_v1';
const String _backupRecommendPropertyKeyPrefix =
    '${_backupRecommendPropertyKey}_';
const String _guestAccountScope = 'guest';

int _recommendFeedbackSyncEpoch = 0;

/// Monotonic counter incremented whenever external storage operations (such as
/// Cloud Sync writes or local backup restores) synchronize `recommend_feedback`
/// in SQLite, allowing in-memory caches to observe updates immediately.
int get recommendFeedbackSyncEpoch => _recommendFeedbackSyncEpoch;

const Object _suppressCloudSyncStorageNotifyZoneKey = Object();

/// Callback invoked after local SQLite writes commit outside Cloud Sync
/// inbound write suppression.
typedef CloudSyncStorageCommitObserver =
    void Function({
      Iterable<String> propertyKeys,
      bool recommendFeedbackChanged,
      bool historyChanged,
    });

CloudSyncStorageCommitObserver? _cloudSyncStorageCommitObserver;

/// Registers (or clears) the global observer notified when local SQLite
/// commits affect syncable properties, recommendation feedback, or view
/// history.
void setCloudSyncStorageCommitObserver(
  CloudSyncStorageCommitObserver? observer,
) {
  _cloudSyncStorageCommitObserver = observer;
}

/// Returns `true` when the current async zone is executing an inbound Cloud
/// Sync write whose commits must not re-dirty sync buckets.
bool get isCloudSyncWriteNotificationSuppressed =>
    Zone.current[_suppressCloudSyncStorageNotifyZoneKey] == true;

/// Runs [action] inside a zone where local storage commit notifications for
/// Cloud Sync are suppressed, preventing inbound sync updates from triggering
/// redundant upload loops.
Future<T> runWithSuppressedCloudSyncWriteNotifications<T>(
  Future<T> Function() action,
) {
  return runZoned<Future<T>>(
    action,
    zoneValues: <Object, Object>{_suppressCloudSyncStorageNotifyZoneKey: true},
  );
}

void _notifyCloudSyncPropertiesCommitted(Iterable<String> keys) {
  if (isCloudSyncWriteNotificationSuppressed) {
    return;
  }
  final observer = _cloudSyncStorageCommitObserver;
  if (observer == null) {
    return;
  }
  try {
    observer(propertyKeys: keys);
  } catch (_) {
    // Storage commits must never fail due to background sync observers.
  }
}

void _notifyCloudSyncRecommendFeedbackCommitted() {
  if (isCloudSyncWriteNotificationSuppressed) {
    return;
  }
  final observer = _cloudSyncStorageCommitObserver;
  if (observer == null) {
    return;
  }
  try {
    observer(recommendFeedbackChanged: true);
  } catch (_) {
    // Storage commits must never fail due to background sync observers.
  }
}

/// Notifies the Cloud Sync storage commit observer that local `view_log`
/// history rows were mutated outside inbound Cloud Sync suppression.
void notifyCloudSyncHistoryCommitted() {
  if (isCloudSyncWriteNotificationSuppressed) {
    return;
  }
  final observer = _cloudSyncStorageCommitObserver;
  if (observer == null) {
    return;
  }
  try {
    observer(historyChanged: true);
  } catch (_) {
    // History commits must never fail due to background sync observers.
  }
}

String? _recommendAccountScopeForPropertyKey(String key) {
  if (key == _backupRecommendPropertyKey) {
    return _guestAccountScope;
  }
  if (key.startsWith(_backupRecommendPropertyKeyPrefix)) {
    final scope = key.substring(_backupRecommendPropertyKeyPrefix.length);
    if (scope.isNotEmpty) {
      return scope;
    }
  }
  return null;
}

/// One row in `recommend_tag_cache`. Never stores titles, covers, URLs, or
/// credentials.
class RecommendTagCacheRow {
  final String origin;
  final int workId;
  final String tagsJson;
  final int? pageCount;
  final int? favoriteCount;
  final int fetchedAt;
  final int lastAccessAt;
  final int byteSize;

  const RecommendTagCacheRow({
    required this.origin,
    required this.workId,
    required this.tagsJson,
    this.pageCount,
    this.favoriteCount,
    required this.fetchedAt,
    required this.lastAccessAt,
    required this.byteSize,
  });
}

/// One row in `recommend_feedback` for single-row SQLite upserts/deletes.
class RecommendFeedbackRow {
  final String accountScope;
  final String styleId;
  final int workId;
  final int vote;
  final String tagsJson;
  final int updatedAt;

  const RecommendFeedbackRow({
    required this.accountScope,
    required this.styleId,
    required this.workId,
    required this.vote,
    required this.tagsJson,
    required this.updatedAt,
  });
}

/// A non-sensitive reading-history row exchanged with the manual local backup
/// engine. Cover URLs and favourite/account fields are intentionally absent.
class StorageBackupHistoryEntry {
  final int comicId;
  final String title;
  final int lastPage;
  final int viewedAt;

  const StorageBackupHistoryEntry({
    required this.comicId,
    required this.title,
    required this.lastPage,
    required this.viewedAt,
  });
}

Database? _db;
Database? _propertiesCacheDb;
Map<String, String>? _propertiesCache;
Directory? _dataDir;
String? _activeDataDirPath;
bool _ffiInitialized = false;
int _debugPropertiesSelectCount = 0;
int _debugRecommendTagCacheQueryCount = 0;

/// Number of SQLite `SELECT` queries executed against `properties` by storage
/// property readers/preloads since the last [resetDebugPropertiesSelectCount].
@visibleForTesting
int get debugPropertiesSelectCount => _debugPropertiesSelectCount;

/// Resets [debugPropertiesSelectCount] for query-count regression tests.
@visibleForTesting
void resetDebugPropertiesSelectCount() {
  _debugPropertiesSelectCount = 0;
}

/// Number of SQLite `SELECT` query chunks executed against
/// `recommend_tag_cache` by [readRecommendTagCacheRowsByOriginAndWorkIds] and
/// [readRecommendTagCacheRowsByWorkIds] since the last
/// [resetDebugRecommendTagCacheQueryCount].
@visibleForTesting
int get debugRecommendTagCacheQueryCount => _debugRecommendTagCacheQueryCount;

/// Resets [debugRecommendTagCacheQueryCount] for query-count regression tests.
@visibleForTesting
void resetDebugRecommendTagCacheQueryCount() {
  _debugRecommendTagCacheQueryCount = 0;
}

/// Optional test hook invoked after [readRecommendTagCacheRowsByWorkIds]
/// fetches SQLite rows and before returning them to the caller.
@visibleForTesting
Future<void> Function(List<int> workIds)? debugOnAfterRecommendTagCacheRead;

Map<String, String>? _activePropertiesCacheFor(Database database) {
  if (identical(_propertiesCacheDb, database)) {
    return _propertiesCache;
  }
  return null;
}

void _cachePut(Database database, String key, String value) {
  final cache = _activePropertiesCacheFor(database);
  if (cache != null) {
    cache[key] = value;
  }
}

void _cachePutAll(Database database, Map<String, String> entries) {
  final cache = _activePropertiesCacheFor(database);
  if (cache != null && entries.isNotEmpty) {
    cache.addAll(entries);
  }
}

void _cacheRemove(Database database, String key) {
  final cache = _activePropertiesCacheFor(database);
  if (cache != null) {
    cache.remove(key);
  }
}

/// Synchronizes the in-memory `properties` cache after an external SQLite
/// transaction against [database] commits direct mutations to `properties`.
///
/// Callers must invoke this strictly after the transaction commits.
void syncCachedPropertiesAfterCommit(
  Database database, {
  Map<String, String> upserts = const <String, String>{},
  Iterable<String> removedKeys = const <String>[],
  String? removedPrefix,
}) {
  final cache = _activePropertiesCacheFor(database);
  if (cache == null) {
    return;
  }
  if (upserts.isNotEmpty) {
    cache.addAll(upserts);
  }
  for (final key in removedKeys) {
    cache.remove(key);
  }
  if (removedPrefix != null && removedPrefix.isNotEmpty) {
    cache.removeWhere((key, _) => key.startsWith(removedPrefix));
  }
}

Future<Map<String, String>> _loadAllProperties(Database database) async {
  _debugPropertiesSelectCount += 1;
  final rows = await database.query(
    _propertiesTable,
    columns: const <String>['k', 'v'],
  );
  final cache = <String, String>{};
  for (final row in rows) {
    final key = row['k'];
    final value = row['v'];
    if (key is String && value is String) {
      cache[key] = value;
    }
  }
  return cache;
}

final SerialAsyncQueue _lifecycleQueue = SerialAsyncQueue();
final SerialAsyncQueue _writeQueue = SerialAsyncQueue();
final Map<Database, _PendingDbWrites> _pendingDbWrites =
    Map<Database, _PendingDbWrites>.identity();
final Set<Database> _closingDatabases = Set<Database>.identity();
final Map<Database, _RecommendTagCachePruneTracker>
_recommendTagCachePruneTrackers =
    Map<Database, _RecommendTagCachePruneTracker>.identity();

class _PendingDbWrites {
  int count = 0;
  Completer<void>? drained;
}

class _RecommendTagCachePruneTracker {
  int pendingWrites = 0;
  int pendingBytes = 0;
  int lastMaxEntries = 0;
  int lastMaxBytes = 0;
  int pruneRunCount = 0;
  int upsertRunCount = 0;
}

/// Number of accumulated `recommend_tag_cache` row writes before running a
/// full-table `COUNT(*)` / `SUM(byte_size)` prune check on passive writes.
const int recommendTagCachePruneWriteThreshold = 32;

/// Accumulated `recommend_tag_cache` byte delta before running a full-table
/// prune check on passive writes.
const int recommendTagCachePruneByteDeltaThreshold = 64 * 1024;

/// Number of times `_pruneRecommendTagCacheInTxn` has executed on the active
/// database connection (exposed for unit tests verifying prune throttling).
int get debugRecommendTagCachePruneCount {
  final database = _db;
  if (database == null) {
    return 0;
  }
  return _recommendTagCachePruneTrackers[database]?.pruneRunCount ?? 0;
}

/// Number of times `upsertRecommendTagCacheRows` has executed a transaction on
/// the active database connection (exposed for unit tests verifying batching).
int get debugRecommendTagCacheUpsertCount {
  final database = _db;
  if (database == null) {
    return 0;
  }
  return _recommendTagCachePruneTrackers[database]?.upsertRunCount ?? 0;
}

/// Synchronously registers an accepted write against [database] before it
/// enters its queue, preventing [closeStorage] or root switching from closing
/// [database] while the write is queued or executing.
///
/// Throws a [StateError] if [database] is closed or already closing. Every
/// successful call must be paired with [finishStorageWrite] in a `finally`
/// block.
Database registerStorageWrite(Database database) {
  if (!database.isOpen || _closingDatabases.contains(database)) {
    throw StateError(
      'Storage database is closed or closing before write was accepted.',
    );
  }
  final tracker = _pendingDbWrites.putIfAbsent(database, _PendingDbWrites.new);
  tracker.count += 1;
  return database;
}

/// Releases a write previously registered via [registerStorageWrite].
void finishStorageWrite(Database database) {
  final tracker = _pendingDbWrites[database];
  if (tracker == null) {
    return;
  }
  tracker.count -= 1;
  if (tracker.count <= 0) {
    final drained = tracker.drained;
    _pendingDbWrites.remove(database);
    if (drained != null && !drained.isCompleted) {
      drained.complete();
    }
  }
}

Future<T> _runSerializedWrite<T>(
  Future<T> Function(Database database) action, {
  String closedMessage = 'Storage database was closed before write completed.',
}) async {
  final database = registerStorageWrite(db);
  try {
    return await _writeQueue.run(() async {
      if (!database.isOpen) {
        throw StateError(closedMessage);
      }
      return action(database);
    });
  } finally {
    finishStorageWrite(database);
  }
}

/// True when local SQLite storage is initialized and open.
bool get isStorageReady => _db != null && _db!.isOpen;

/// True when a serialized SQLite write is currently queued or in flight.
@visibleForTesting
bool get hasPendingStorageWriteForTest => _writeQueue.pending != null;

/// Active SQLite database handle.
///
/// Throws a [StateError] if [initStorage] has not completed or if storage has
/// been closed via [closeStorage].
Database get db {
  final database = _db;
  if (database == null || !database.isOpen) {
    throw StateError(
      'Storage is not initialized. Call initStorage() before accessing db.',
    );
  }
  return database;
}

/// Isolated versioned data directory managed by the pure-Dart backend.
///
/// Throws a [StateError] if [initStorage] has not completed or if storage has
/// been closed via [closeStorage].
Directory get dataDir {
  final dir = _dataDir;
  if (dir == null || _db == null || !_db!.isOpen) {
    throw StateError(
      'Storage is not initialized. Call initStorage() before accessing dataDir.',
    );
  }
  return dir;
}

/// Initializes local storage inside an isolated versioned subdirectory under
/// [root] (or the platform application support directory when [root] is omitted
/// or blank).
///
/// Existing unknown files in the parent root directory are never migrated,
/// overwritten, or deleted. Calling [initStorage] with a different [root]
/// cleanly closes the previous database before opening the new directory.
Future<void> initStorage({String? root}) {
  return _lifecycleQueue.run(() async {
    final basePath = await _resolveBasePath(root);
    final versionedPath = p.normalize(p.join(basePath, storageVersionDirName));

    final currentDb = _db;
    if (currentDb != null &&
        currentDb.isOpen &&
        _activeDataDirPath == versionedPath) {
      return;
    }

    await _closeUnlocked();

    final targetDir = Directory(versionedPath);
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }

    final dbPath = p.join(targetDir.path, storageDbFileName);
    final openedDb = await _openDatabaseFile(dbPath);
    final Map<String, String> preloadedProperties;
    try {
      preloadedProperties = await _loadAllProperties(openedDb);
    } catch (_) {
      await openedDb.close();
      rethrow;
    }

    _db = openedDb;
    _propertiesCacheDb = openedDb;
    _propertiesCache = preloadedProperties;
    _dataDir = targetDir;
    _activeDataDirPath = versionedPath;
  });
}

/// Reads a string property for [key], returning an empty string when absent.
Future<String> readProperty(String key) async {
  final database = db;
  final cache = _activePropertiesCacheFor(database);
  if (cache != null) {
    return cache[key] ?? '';
  }
  _debugPropertiesSelectCount += 1;
  final rows = await database.query(
    _propertiesTable,
    columns: const <String>['v'],
    where: 'k = ?',
    whereArgs: <Object?>[key],
    limit: 1,
  );
  if (rows.isEmpty) {
    return '';
  }
  final value = rows.first['v'];
  return value is String ? value : '';
}

/// Reads multiple properties for [keys] in a single cache lookup or chunked
/// SQLite `WHERE k IN (...)` queries, omitting absent keys.
Future<Map<String, String>> readProperties(Iterable<String> keys) async {
  final database = db;
  final uniqueKeys = keys.toSet().toList(growable: false);
  if (uniqueKeys.isEmpty) {
    return <String, String>{};
  }
  final cache = _activePropertiesCacheFor(database);
  if (cache != null) {
    return <String, String>{
      for (final key in uniqueKeys)
        if (cache.containsKey(key)) key: cache[key]!,
    };
  }
  final result = <String, String>{};
  for (
    var offset = 0;
    offset < uniqueKeys.length;
    offset += _backupSelectChunkSize
  ) {
    final end = offset + _backupSelectChunkSize < uniqueKeys.length
        ? offset + _backupSelectChunkSize
        : uniqueKeys.length;
    final chunk = uniqueKeys.sublist(offset, end);
    final placeholders = List<String>.filled(chunk.length, '?').join(',');
    _debugPropertiesSelectCount += 1;
    final rows = await database.query(
      _propertiesTable,
      columns: const <String>['k', 'v'],
      where: 'k IN ($placeholders)',
      whereArgs: chunk,
    );
    for (final row in rows) {
      final key = row['k'];
      final value = row['v'];
      if (key is String && value is String) {
        result[key] = value;
      }
    }
  }
  return result;
}

/// Persists [value] under [key] in the local `properties` table.
///
/// Concurrent calls are serialized to avoid SQLite write-lock contention.
Future<void> writeProperty(String key, String value) async {
  await _runSerializedWrite<void>((database) async {
    await database.insert(_propertiesTable, <String, Object?>{
      'k': key,
      'v': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    _cachePut(database, key, value);
  });
  _notifyCloudSyncPropertiesCommitted(<String>[key]);
}

/// Persists all [entries] in the local `properties` table within a single
/// serialized SQLite transaction and updates the in-memory cache after commit.
Future<void> writeProperties(Map<String, String> entries) async {
  final database = db;
  if (entries.isEmpty) {
    if (!database.isOpen) {
      throw StateError(
        'Storage is not initialized. Call initStorage() before accessing db.',
      );
    }
    return;
  }
  final snapshot = Map<String, String>.of(entries);
  await _runSerializedWrite<void>((database) async {
    await database.transaction((txn) async {
      final batch = txn.batch();
      for (final entry in snapshot.entries) {
        batch.insert(_propertiesTable, <String, Object?>{
          'k': entry.key,
          'v': entry.value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
    _cachePutAll(database, snapshot);
  });
  _notifyCloudSyncPropertiesCommitted(snapshot.keys);
}

/// Persists [value] under [propertyKey] in `properties` and synchronizes
/// `recommend_feedback` for [accountScope] inside one serialized SQLite
/// transaction.
Future<void> writeRecommendPropertyAndSyncFeedback({
  required String propertyKey,
  required String value,
  required String accountScope,
}) async {
  await _runSerializedWrite<void>((database) async {
    bool? feedbackMigrated;
    await database.transaction((txn) async {
      await txn.insert(_propertiesTable, <String, Object?>{
        'k': propertyKey,
        'v': value,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      feedbackMigrated = await _syncBackupRecommendFeedbackToSqlite(
        txn,
        value,
        accountScope: accountScope,
      );
    });
    _cachePut(database, propertyKey, value);
    if (feedbackMigrated != null) {
      final flagKey = '$recommendFeedbackMigratedKeyPrefix$accountScope';
      if (feedbackMigrated!) {
        _cachePut(database, flagKey, '1');
      } else {
        _cacheRemove(database, flagKey);
      }
    }
    _recommendFeedbackSyncEpoch++;
  });
  _notifyCloudSyncPropertiesCommitted(<String>[propertyKey]);
}

/// Reads only the requested properties for the local backup allowlist.
Future<Map<String, String>> readBackupProperties(Set<String> keys) async {
  if (keys.isEmpty) {
    return <String, String>{};
  }
  final database = db;
  final result = await readProperties(keys);
  for (final key in keys) {
    final accountScope = _recommendAccountScopeForPropertyKey(key);
    if (accountScope == null) {
      continue;
    }
    final existing = result[key];
    final merged = await _mergeSqliteFeedbackIntoBackupJson(
      database,
      existing,
      accountScope: accountScope,
    );
    if (merged != null) {
      result[key] = merged;
    }
  }
  return result;
}

/// Reads the local reading history without cover URLs or account metadata.
Future<List<StorageBackupHistoryEntry>> readBackupHistory() async {
  final rows = await db.query(
    _viewLogTable,
    columns: const <String>['comic_id', 'title', 'last_page', 'viewed_at'],
    where: 'comic_id > 0',
    orderBy: 'viewed_at ASC, comic_id ASC',
  );
  return <StorageBackupHistoryEntry>[
    for (final row in rows)
      StorageBackupHistoryEntry(
        comicId: _backupInt(row['comic_id']),
        title: row['title'] is String ? row['title'] as String : '',
        lastPage: _backupInt(row['last_page']),
        viewedAt: _backupInt(row['viewed_at']),
      ),
  ];
}

const int _backupSelectChunkSize = 500;
const int _backupUpsertChunkSize = 200;

/// Applies a validated backup atomically. Existing history wins when it is
/// newer; properties are deliberately scoped to the caller's explicit list.
Future<
  ({int imported, int preserved, int replaced, List<String> skippedProperties})
>
applyBackup({
  required List<StorageBackupHistoryEntry> history,
  required Map<String, String> properties,
  Map<String, String? Function(String?, String)> mergeProperties =
      const <String, String? Function(String?, String)>{},
  String recommendPropertyKey = _backupRecommendPropertyKey,
  String recommendAccountScope = _guestAccountScope,
}) {
  return _runSerializedWrite<
    ({
      int imported,
      int preserved,
      int replaced,
      List<String> skippedProperties,
    })
  >((database) async {
    var committedProperties = const <MapEntry<String, String>>[];
    bool? feedbackMigrated;
    var syncedRecommendFeedback = false;
    final result = await database.transaction((txn) async {
      var imported = 0;
      var preserved = 0;
      var replaced = 0;

      final winningRows = <int, StorageBackupHistoryEntry>{};
      if (history.isNotEmpty) {
        final distinctIds = <int>{
          for (final item in history) item.comicId,
        }.toList(growable: false);
        final existingViewed = <int, int>{};
        for (
          var offset = 0;
          offset < distinctIds.length;
          offset += _backupSelectChunkSize
        ) {
          final end = offset + _backupSelectChunkSize < distinctIds.length
              ? offset + _backupSelectChunkSize
              : distinctIds.length;
          final chunk = distinctIds.sublist(offset, end);
          final placeholders = List<String>.filled(chunk.length, '?').join(',');
          final rows = await txn.query(
            _viewLogTable,
            columns: const <String>['comic_id', 'viewed_at'],
            where: 'comic_id IN ($placeholders)',
            whereArgs: chunk,
          );
          for (final row in rows) {
            final comicId = row['comic_id'];
            if (comicId is int) {
              existingViewed[comicId] = _backupInt(row['viewed_at']);
            }
          }
        }

        for (final item in history) {
          final currentViewed = existingViewed[item.comicId];
          if (currentViewed == null) {
            winningRows[item.comicId] = item;
            existingViewed[item.comicId] = _backupInt(item.viewedAt);
            imported++;
          } else if (item.viewedAt > currentViewed) {
            final previous = winningRows[item.comicId];
            final resolvedTitle = item.title.isNotEmpty
                ? item.title
                : (previous?.title ?? '');
            winningRows[item.comicId] = StorageBackupHistoryEntry(
              comicId: item.comicId,
              title: resolvedTitle,
              lastPage: item.lastPage,
              viewedAt: item.viewedAt,
            );
            existingViewed[item.comicId] = _backupInt(item.viewedAt);
            imported++;
          } else {
            preserved++;
          }
        }
      }

      final propertiesToWrite = <MapEntry<String, String>>[];
      final skippedProperties = <String>[];
      String? recommendBackupPayload;
      if (properties.isNotEmpty) {
        final mergeKeys = <String>[
          for (final key in properties.keys)
            if (mergeProperties.containsKey(key)) key,
        ];
        final existingProperties = <String, String>{};
        for (
          var offset = 0;
          offset < mergeKeys.length;
          offset += _backupSelectChunkSize
        ) {
          final end = offset + _backupSelectChunkSize < mergeKeys.length
              ? offset + _backupSelectChunkSize
              : mergeKeys.length;
          final chunk = mergeKeys.sublist(offset, end);
          final placeholders = List<String>.filled(chunk.length, '?').join(',');
          final rows = await txn.query(
            _propertiesTable,
            columns: const <String>['k', 'v'],
            where: 'k IN ($placeholders)',
            whereArgs: chunk,
          );
          for (final row in rows) {
            final key = row['k'];
            final value = row['v'];
            if (key is String && value is String) {
              existingProperties[key] = value;
            }
          }
        }

        if (mergeProperties.containsKey(recommendPropertyKey)) {
          final existingRecommend = existingProperties[recommendPropertyKey];
          final overlaid = await _mergeSqliteFeedbackIntoBackupJson(
            txn,
            existingRecommend,
            accountScope: recommendAccountScope,
          );
          if (overlaid != null) {
            existingProperties[recommendPropertyKey] = overlaid;
          }
        }

        for (final entry in properties.entries) {
          var value = entry.value;
          final mergeProperty = mergeProperties[entry.key];
          if (mergeProperty != null) {
            final merged = mergeProperty(existingProperties[entry.key], value);
            if (merged == null) {
              skippedProperties.add(entry.key);
              continue;
            }
            value = merged;
          }
          propertiesToWrite.add(MapEntry<String, String>(entry.key, value));
          if (entry.key == recommendPropertyKey) {
            recommendBackupPayload = value;
          }
          replaced++;
        }
      }

      if (winningRows.isNotEmpty || propertiesToWrite.isNotEmpty) {
        final batch = txn.batch();
        if (winningRows.isNotEmpty) {
          final rowsToUpsert = winningRows.values.toList(growable: false);
          for (
            var offset = 0;
            offset < rowsToUpsert.length;
            offset += _backupUpsertChunkSize
          ) {
            final end = offset + _backupUpsertChunkSize < rowsToUpsert.length
                ? offset + _backupUpsertChunkSize
                : rowsToUpsert.length;
            final chunk = rowsToUpsert.sublist(offset, end);
            final valuePlaceholders = List<String>.filled(
              chunk.length,
              "(?, ?, '', 0, ?, ?)",
            ).join(', ');
            final args = <Object?>[];
            for (final row in chunk) {
              args
                ..add(row.comicId)
                ..add(row.title)
                ..add(row.lastPage)
                ..add(row.viewedAt);
            }
            batch.execute(
              'INSERT INTO $_viewLogTable '
              '(comic_id, title, cover, favourite_id, last_page, viewed_at) '
              'VALUES $valuePlaceholders '
              'ON CONFLICT(comic_id) DO UPDATE SET '
              "title = CASE WHEN excluded.title != '' THEN excluded.title ELSE $_viewLogTable.title END, "
              'last_page = excluded.last_page, '
              'viewed_at = excluded.viewed_at '
              'WHERE excluded.viewed_at > MAX($_viewLogTable.viewed_at, 0)',
              args,
            );
          }
        }

        for (final entry in propertiesToWrite) {
          batch.insert(_propertiesTable, <String, Object?>{
            'k': entry.key,
            'v': entry.value,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }

        await batch.commit(noResult: true);
      }

      if (recommendBackupPayload != null) {
        feedbackMigrated = await _syncBackupRecommendFeedbackToSqlite(
          txn,
          recommendBackupPayload,
          accountScope: recommendAccountScope,
          preserveExistingIfNoFeedback: mergeProperties.containsKey(
            recommendPropertyKey,
          ),
        );
        if (feedbackMigrated != null) {
          syncedRecommendFeedback = true;
        }
      }

      committedProperties = propertiesToWrite;
      return (
        imported: imported,
        preserved: preserved,
        replaced: replaced,
        skippedProperties: List<String>.unmodifiable(skippedProperties),
      );
    });
    for (final entry in committedProperties) {
      _cachePut(database, entry.key, entry.value);
    }
    if (feedbackMigrated != null) {
      final flagKey =
          '$recommendFeedbackMigratedKeyPrefix$recommendAccountScope';
      if (feedbackMigrated!) {
        _cachePut(database, flagKey, '1');
      } else {
        _cacheRemove(database, flagKey);
      }
    }
    if (syncedRecommendFeedback) {
      _recommendFeedbackSyncEpoch++;
    }
    return result;
  }, closedMessage: 'Storage database was closed before restore completed.');
}

int _backupInt(Object? value) => value is int && value >= 0 ? value : 0;

/// Closes the active database connection and resets in-memory storage state.
///
/// Safe to call multiple times or when storage is not initialized.
Future<void> closeStorage() {
  return _lifecycleQueue.run(_closeUnlocked);
}

Future<void> _closeUnlocked() async {
  final closingDb = _db;
  if (closingDb != null) {
    _closingDatabases.add(closingDb);
  }
  _db = null;
  _propertiesCacheDb = null;
  _propertiesCache = null;
  _dataDir = null;
  _activeDataDirPath = null;
  debugOnAfterRecommendTagCacheRead = null;
  clearOfflineDownloadsRootCache();
  resetDownloadStorageRuntimeState();

  if (closingDb != null) {
    final tracker = _pendingDbWrites[closingDb];
    if (tracker != null && tracker.count > 0) {
      final drained = tracker.drained ??= Completer<void>();
      await drained.future;
    }
  }

  final pendingWrite = _writeQueue.pending;
  if (pendingWrite != null) {
    await pendingWrite;
  }

  if (closingDb != null) {
    try {
      if (closingDb.isOpen) {
        await closingDb.close();
      }
    } finally {
      _closingDatabases.remove(closingDb);
      _pendingDbWrites.remove(closingDb);
      _recommendTagCachePruneTrackers.remove(closingDb);
    }
  }
}

Future<String> _resolveBasePath(String? root) async {
  final trimmed = root?.trim();
  if (trimmed != null && trimmed.isNotEmpty) {
    return p.normalize(Directory(trimmed).absolute.path);
  }
  final supportDir = await getApplicationSupportDirectory();
  return p.normalize(supportDir.absolute.path);
}

bool _useFfiDatabaseFactory() {
  if (Platform.isWindows || Platform.isLinux) {
    return true;
  }
  // Native sqflite MethodChannel plugins are unavailable under `flutter test`
  // on macOS hosts; fall back to FFI in unit test runs only.
  if (Platform.isMacOS && Platform.environment.containsKey('FLUTTER_TEST')) {
    return true;
  }
  return false;
}

const int _recommendTagCacheQueryChunkSize = 500;
const int _recommendTagCachePruneChunkSize = 256;

Future<Database> _openDatabaseFile(String dbPath) async {
  if (_useFfiDatabaseFactory()) {
    if (!_ffiInitialized) {
      sqfliteFfiInit();
      _ffiInitialized = true;
    }
    return databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: storageSchemaVersion,
        onConfigure: _onConfigure,
        onCreate: _onCreate,
        onUpgrade: _onUpgrade,
        onOpen: _onOpen,
      ),
    );
  }

  return openDatabase(
    dbPath,
    version: storageSchemaVersion,
    onConfigure: _onConfigure,
    onCreate: _onCreate,
    onUpgrade: _onUpgrade,
    onOpen: _onOpen,
  );
}

Future<void> _onConfigure(Database database) async {
  await database.execute('PRAGMA foreign_keys = ON');
  try {
    await database.rawQuery('PRAGMA busy_timeout = 5000');
  } catch (_) {
    // Ignore if busy_timeout is unavailable on the current platform.
  }
  var walEnabled = false;
  try {
    final rows = await database.rawQuery('PRAGMA journal_mode = WAL');
    if (rows.isNotEmpty) {
      final mode = rows.first.values.first?.toString().trim().toLowerCase();
      walEnabled = mode == 'wal';
    }
  } catch (_) {
    // Fall back to default journal mode if WAL cannot be enabled.
  }
  if (walEnabled) {
    try {
      await database.execute('PRAGMA synchronous = NORMAL');
    } catch (_) {
      // Keep default FULL sync if synchronous pragma cannot be applied.
    }
  }
}

Future<void> _onOpen(Database database) async {
  await _ensureRecommendTagCacheIndexes(database);
}

Future<void> _ensureRecommendTagCacheIndexes(Database database) async {
  final tables = await database.rawQuery(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1",
    <Object?>[recommendTagCacheTable],
  );
  if (tables.isEmpty) {
    return;
  }
  await database.execute('''
    CREATE INDEX IF NOT EXISTS idx_recommend_tag_cache_work_id
    ON $recommendTagCacheTable (work_id)
  ''');
  await database.execute('''
    CREATE INDEX IF NOT EXISTS idx_recommend_tag_cache_fetched_at
    ON $recommendTagCacheTable (fetched_at)
  ''');
}

Future<void> _onCreate(Database database, int version) async {
  await _createSchemaV1(database);
  if (version >= 2) {
    await _createSchemaV2(database);
  }
  if (version >= 3) {
    await _createSchemaV3(database);
  }
  if (version >= 4) {
    await _createSchemaV4(database);
  }
  if (version >= 5) {
    await _createSchemaV5(database);
  }
}

Future<void> _onUpgrade(
  Database database,
  int oldVersion,
  int newVersion,
) async {
  if (oldVersion < 1) {
    await _createSchemaV1(database);
  }
  if (oldVersion < 2) {
    await _createSchemaV2(database);
  }
  if (oldVersion < 3) {
    await _createSchemaV3(database);
  }
  if (oldVersion < 4) {
    await _createSchemaV4(database);
  }
  if (oldVersion < 5) {
    await _createSchemaV5(database);
  }
  // Future milestones should increment [storageSchemaVersion] and append
  // incremental migration steps here without mutating legacy data outside
  // [dataDir].
}

Future<void> _createSchemaV1(Database database) async {
  await database.execute('''
    CREATE TABLE IF NOT EXISTS $_propertiesTable (
      k TEXT PRIMARY KEY,
      v TEXT NOT NULL
    )
  ''');

  // Reserved for M2 reading history and viewed-mark tracking.
  await database.execute('''
    CREATE TABLE IF NOT EXISTS $_viewLogTable (
      comic_id INTEGER PRIMARY KEY,
      title TEXT NOT NULL DEFAULT '',
      cover TEXT NOT NULL DEFAULT '',
      favourite_id INTEGER NOT NULL DEFAULT 0,
      last_page INTEGER NOT NULL DEFAULT 0,
      viewed_at INTEGER NOT NULL DEFAULT 0
    )
  ''');
  await database.execute('''
    CREATE INDEX IF NOT EXISTS idx_view_log_viewed_at
    ON $_viewLogTable (viewed_at DESC)
  ''');

  // Reserved for M4 comic download tasks.
  await database.execute('''
    CREATE TABLE IF NOT EXISTS $_downloadsTable (
      id INTEGER PRIMARY KEY,
      host TEXT NOT NULL DEFAULT '',
      cover TEXT NOT NULL DEFAULT '',
      title TEXT NOT NULL DEFAULT '',
      status INTEGER NOT NULL DEFAULT 0,
      cover_download INTEGER NOT NULL DEFAULT 0,
      fetched_info INTEGER NOT NULL DEFAULT 0,
      fetch_page INTEGER NOT NULL DEFAULT 0,
      page_count INTEGER NOT NULL DEFAULT 0,
      page_down INTEGER NOT NULL DEFAULT 0,
      deleting INTEGER NOT NULL DEFAULT 0,
      cover_path TEXT NOT NULL DEFAULT '',
      labels_json TEXT NOT NULL DEFAULT '[]',
      tags_json TEXT NOT NULL DEFAULT '[]',
      description TEXT NOT NULL DEFAULT '',
      created_at INTEGER NOT NULL DEFAULT 0,
      updated_at INTEGER NOT NULL DEFAULT 0
    )
  ''');
  await database.execute('''
    CREATE INDEX IF NOT EXISTS idx_downloads_status_created
    ON $_downloadsTable (status, created_at DESC)
  ''');

  // Reserved for M4 per-page download state.
  await database.execute('''
    CREATE TABLE IF NOT EXISTS $_downloadPagesTable (
      comic_id INTEGER NOT NULL,
      page_index INTEGER NOT NULL,
      width INTEGER NOT NULL DEFAULT 0,
      height INTEGER NOT NULL DEFAULT 0,
      format TEXT NOT NULL DEFAULT '',
      path TEXT NOT NULL DEFAULT '',
      url TEXT NOT NULL DEFAULT '',
      caption TEXT NOT NULL DEFAULT '',
      status INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (comic_id, page_index),
      FOREIGN KEY (comic_id) REFERENCES $_downloadsTable(id) ON DELETE CASCADE
    )
  ''');
}

/// Non-destructive, idempotent schema v2 migration adding indexed tables for
/// origin-scoped recommendation tag caching, per-style/account feedback, and
/// lightweight folder snapshots.
Future<void> _createSchemaV2(Database database) async {
  await database.execute('''
    CREATE TABLE IF NOT EXISTS $recommendTagCacheTable (
      origin TEXT NOT NULL,
      work_id INTEGER NOT NULL,
      tags_json TEXT NOT NULL,
      page_count INTEGER,
      favorite_count INTEGER,
      fetched_at INTEGER NOT NULL,
      last_access_at INTEGER NOT NULL,
      byte_size INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (origin, work_id)
    )
  ''');
  await database.execute('''
    CREATE INDEX IF NOT EXISTS idx_recommend_tag_cache_lru
    ON $recommendTagCacheTable (last_access_at ASC, fetched_at ASC)
  ''');
  await database.execute('''
    CREATE INDEX IF NOT EXISTS idx_recommend_tag_cache_origin_fetched
    ON $recommendTagCacheTable (origin, fetched_at DESC)
  ''');
  await _ensureRecommendTagCacheIndexes(database);

  await database.execute('''
    CREATE TABLE IF NOT EXISTS $recommendFeedbackTable (
      account_scope TEXT NOT NULL,
      style_id TEXT NOT NULL,
      work_id INTEGER NOT NULL,
      vote INTEGER NOT NULL,
      tags_json TEXT NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (account_scope, style_id, work_id)
    )
  ''');
  await database.execute('''
    CREATE INDEX IF NOT EXISTS idx_recommend_feedback_scope_style
    ON $recommendFeedbackTable (account_scope, style_id, updated_at DESC)
  ''');

  await database.execute('''
    CREATE TABLE IF NOT EXISTS $recommendFolderSnapshotsTable (
      account_scope TEXT NOT NULL,
      style_id TEXT NOT NULL,
      folder_id INTEGER NOT NULL,
      folder_name TEXT NOT NULL,
      tagged_work_ids_json TEXT NOT NULL,
      missing_tag_count INTEGER NOT NULL DEFAULT 0,
      fetched_pages INTEGER NOT NULL DEFAULT 0,
      max_page INTEGER NOT NULL DEFAULT 0,
      captured_at INTEGER NOT NULL DEFAULT 0,
      whole_folder INTEGER NOT NULL DEFAULT 0,
      max_books INTEGER,
      fetched_tags_json TEXT NOT NULL DEFAULT '{}',
      PRIMARY KEY (account_scope, style_id)
    )
  ''');
  await database.execute('''
    CREATE INDEX IF NOT EXISTS idx_recommend_folder_snapshots_scope
    ON $recommendFolderSnapshotsTable (account_scope)
  ''');
}

RecommendTagCacheRow? _parseRecommendTagCacheRow(Map<String, Object?> row) {
  final origin = row['origin'];
  final workId = row['work_id'];
  final tagsJson = row['tags_json'];
  final fetchedAt = row['fetched_at'];
  final lastAccessAt = row['last_access_at'];
  if (origin is! String ||
      workId is! int ||
      tagsJson is! String ||
      fetchedAt is! int ||
      lastAccessAt is! int) {
    return null;
  }
  return RecommendTagCacheRow(
    origin: origin,
    workId: workId,
    tagsJson: tagsJson,
    pageCount: row['page_count'] is int ? row['page_count'] as int : null,
    favoriteCount: row['favorite_count'] is int
        ? row['favorite_count'] as int
        : null,
    fetchedAt: fetchedAt,
    lastAccessAt: lastAccessAt,
    byteSize: row['byte_size'] is int ? row['byte_size'] as int : 0,
  );
}

/// Returns true if `recommend_tag_cache` contains at least one row.
Future<bool> hasAnyRecommendTagCacheRows() async {
  final rows = await db.rawQuery(
    'SELECT 1 FROM $recommendTagCacheTable LIMIT 1',
  );
  return rows.isNotEmpty;
}

/// Reads targeted rows from `recommend_tag_cache` for [origin] and [workIds],
/// chunked below SQLite's bind parameter limit.
Future<List<RecommendTagCacheRow>> readRecommendTagCacheRowsByOriginAndWorkIds(
  String origin,
  Iterable<int> workIds,
) async {
  if (origin.isEmpty) {
    return const <RecommendTagCacheRow>[];
  }
  final uniqueIds = <int>[
    for (final id in workIds.toSet())
      if (id > 0) id,
  ];
  if (uniqueIds.isEmpty) {
    return const <RecommendTagCacheRow>[];
  }
  final database = db;
  final result = <RecommendTagCacheRow>[];
  for (
    var offset = 0;
    offset < uniqueIds.length;
    offset += _recommendTagCacheQueryChunkSize
  ) {
    final end = offset + _recommendTagCacheQueryChunkSize;
    final chunk = uniqueIds.sublist(
      offset,
      end < uniqueIds.length ? end : uniqueIds.length,
    );
    final placeholders = List<String>.filled(chunk.length, '?').join(', ');
    _debugRecommendTagCacheQueryCount += 1;
    final rows = await database.query(
      recommendTagCacheTable,
      where: 'origin = ? AND work_id IN ($placeholders)',
      whereArgs: <Object?>[origin, ...chunk],
    );
    for (final row in rows) {
      final parsed = _parseRecommendTagCacheRow(row);
      if (parsed != null) {
        result.add(parsed);
      }
    }
  }
  return result;
}

/// Reads targeted rows from `recommend_tag_cache` across all origins for
/// [workIds] via `idx_recommend_tag_cache_work_id`, chunked below SQLite's
/// bind parameter limit.
Future<List<RecommendTagCacheRow>> readRecommendTagCacheRowsByWorkIds(
  Iterable<int> workIds,
) async {
  final uniqueIds = <int>[
    for (final id in workIds.toSet())
      if (id > 0) id,
  ];
  if (uniqueIds.isEmpty) {
    return const <RecommendTagCacheRow>[];
  }
  final database = db;
  final result = <RecommendTagCacheRow>[];
  for (
    var offset = 0;
    offset < uniqueIds.length;
    offset += _recommendTagCacheQueryChunkSize
  ) {
    final end = offset + _recommendTagCacheQueryChunkSize;
    final chunk = uniqueIds.sublist(
      offset,
      end < uniqueIds.length ? end : uniqueIds.length,
    );
    final placeholders = List<String>.filled(chunk.length, '?').join(', ');
    _debugRecommendTagCacheQueryCount += 1;
    final rows = await database.query(
      recommendTagCacheTable,
      where: 'work_id IN ($placeholders)',
      whereArgs: chunk,
    );
    for (final row in rows) {
      final parsed = _parseRecommendTagCacheRow(row);
      if (parsed != null) {
        result.add(parsed);
      }
    }
  }
  final onAfterRead = debugOnAfterRecommendTagCacheRead;
  if (onAfterRead != null) {
    await onAfterRead(uniqueIds);
  }
  return result;
}

/// Updates `last_access_at` for targeted `(origin, work_id)` rows in a single
/// serialized transaction batch without regressing newer timestamps.
Future<void> touchRecommendTagCacheRows(
  List<({String origin, int workId})> keys, {
  required int lastAccessAt,
}) async {
  if (keys.isEmpty || lastAccessAt <= 0) {
    return;
  }
  await _runSerializedWrite<void>((database) async {
    await database.transaction((txn) async {
      final batch = txn.batch();
      for (final key in keys) {
        if (key.origin.isEmpty || key.workId <= 0) {
          continue;
        }
        batch.rawUpdate(
          'UPDATE $recommendTagCacheTable '
          'SET last_access_at = ? '
          'WHERE origin = ? AND work_id = ? AND last_access_at < ?',
          <Object?>[lastAccessAt, key.origin, key.workId, lastAccessAt],
        );
      }
      await batch.commit(noResult: true);
    });
  });
}

/// Non-destructive, idempotent schema v3 migration adding failure diagnostic
/// columns (`last_error_code`, `last_error_message`, `last_error_host`) to the
/// `downloads` table.
Future<void> _createSchemaV3(Database database) async {
  final info = await database.rawQuery('PRAGMA table_info($_downloadsTable)');
  final existingColumns = <String>{
    for (final row in info)
      if (row['name'] is String) row['name']! as String,
  };
  const additions = <String, String>{
    'last_error_code': "TEXT NOT NULL DEFAULT ''",
    'last_error_message': "TEXT NOT NULL DEFAULT ''",
    'last_error_host': "TEXT NOT NULL DEFAULT ''",
  };
  for (final entry in additions.entries) {
    if (!existingColumns.contains(entry.key)) {
      await database.execute(
        'ALTER TABLE $_downloadsTable ADD COLUMN ${entry.key} ${entry.value}',
      );
    }
  }
}

/// Non-destructive, idempotent schema v4 migration adding the persisted
/// `size_bytes` column (`-1` = uncached, `>= 0` = cached byte total),
/// `queue_order`, and an index on `(status, queue_order ASC, id ASC)` to the
/// `downloads` table, deterministically backfilling existing rows in
/// `created_at ASC, id ASC` order.
Future<void> _createSchemaV4(Database database) async {
  final info = await database.rawQuery('PRAGMA table_info($_downloadsTable)');
  final existingColumns = <String>{
    for (final row in info)
      if (row['name'] is String) row['name']! as String,
  };
  if (!existingColumns.contains('size_bytes')) {
    await database.execute(
      'ALTER TABLE $_downloadsTable '
      'ADD COLUMN size_bytes INTEGER NOT NULL DEFAULT -1',
    );
  }
  if (!existingColumns.contains('queue_order')) {
    await database.execute(
      'ALTER TABLE $_downloadsTable '
      'ADD COLUMN queue_order INTEGER NOT NULL DEFAULT 0',
    );
  }

  final maxRows = await database.rawQuery(
    'SELECT COALESCE(MAX(queue_order), 0) AS max_order FROM $_downloadsTable',
  );
  final rawMax = maxRows.isNotEmpty ? maxRows.first['max_order'] : 0;
  var nextOrder = rawMax is int ? rawMax : (rawMax is num ? rawMax.toInt() : 0);

  final rowsToBackfill = await database.query(
    _downloadsTable,
    columns: const <String>['id'],
    where: 'queue_order <= 0',
    orderBy: 'created_at ASC, id ASC',
  );
  if (rowsToBackfill.isNotEmpty) {
    final batch = database.batch();
    for (final row in rowsToBackfill) {
      final rawId = row['id'];
      if (rawId is num) {
        nextOrder++;
        batch.update(
          _downloadsTable,
          <String, Object?>{'queue_order': nextOrder},
          where: 'id = ?',
          whereArgs: <Object?>[rawId.toInt()],
        );
      }
    }
    await batch.commit(noResult: true);
  }

  await database.execute('''
    CREATE INDEX IF NOT EXISTS idx_downloads_status_queue_order
    ON $_downloadsTable (status, queue_order ASC, id ASC)
  ''');
}

/// Non-destructive, idempotent schema v5 migration adding the `reader_bookmarks`
/// table keyed by `(comic_id, page_index)` independent of `view_log.last_page`.
Future<void> _createSchemaV5(Database database) async {
  await database.execute('''
    CREATE TABLE IF NOT EXISTS $readerBookmarksTable (
      comic_id INTEGER NOT NULL,
      page_index INTEGER NOT NULL,
      created_at INTEGER NOT NULL DEFAULT 0,
      note TEXT NOT NULL DEFAULT '',
      PRIMARY KEY (comic_id, page_index)
    )
  ''');
  await database.execute('''
    CREATE INDEX IF NOT EXISTS idx_reader_bookmarks_comic_page
    ON $readerBookmarksTable (comic_id, page_index ASC)
  ''');
}

/// Reads all rows from `recommend_tag_cache` ordered from oldest to newest LRU.
Future<List<RecommendTagCacheRow>> readAllRecommendTagCacheRows() async {
  final rows = await db.query(
    recommendTagCacheTable,
    orderBy: 'last_access_at ASC, fetched_at ASC',
  );
  final result = <RecommendTagCacheRow>[];
  for (final row in rows) {
    final parsed = _parseRecommendTagCacheRow(row);
    if (parsed != null) {
      result.add(parsed);
    }
  }
  return result;
}

/// Upserts [rows] into `recommend_tag_cache` and applies deterministic LRU
/// pruning so total row count stays <= [maxEntries] and total byte size stays
/// <= [maxBytes].
///
/// Full-table `COUNT(*)` / `SUM(byte_size)` prune checks are throttled on
/// small passive writes until [forcePrune] is set or accumulated writes/bytes
/// reach the prune threshold.
Future<void> upsertRecommendTagCacheRows(
  List<RecommendTagCacheRow> rows, {
  required int maxEntries,
  required int maxBytes,
  bool forcePrune = false,
}) async {
  if (rows.isEmpty) {
    return;
  }
  await _runSerializedWrite<void>((database) async {
    final tracker = _recommendTagCachePruneTrackers.putIfAbsent(
      database,
      _RecommendTagCachePruneTracker.new,
    );
    var batchBytes = 0;
    for (final row in rows) {
      if (row.byteSize > 0) {
        batchBytes += row.byteSize;
      }
    }
    final effectiveWriteThreshold =
        maxEntries > 0 && maxEntries < recommendTagCachePruneWriteThreshold
        ? maxEntries
        : recommendTagCachePruneWriteThreshold;
    final effectiveByteThreshold =
        maxBytes > 0 && maxBytes < recommendTagCachePruneByteDeltaThreshold
        ? maxBytes
        : recommendTagCachePruneByteDeltaThreshold;
    final tighterCap =
        (tracker.lastMaxEntries > 0 && maxEntries < tracker.lastMaxEntries) ||
        (tracker.lastMaxBytes > 0 && maxBytes < tracker.lastMaxBytes);
    final shouldPrune =
        forcePrune ||
        maxEntries <= 0 ||
        maxBytes <= 0 ||
        tighterCap ||
        (tracker.pendingWrites + rows.length) >= effectiveWriteThreshold ||
        (tracker.pendingBytes + batchBytes) >= effectiveByteThreshold;

    await database.transaction((txn) async {
      final batch = txn.batch();
      for (final row in rows) {
        final isTagged = row.tagsJson.trim() != 'null';
        if (isTagged) {
          batch.rawDelete(
            'DELETE FROM $recommendTagCacheTable '
            "WHERE work_id = ? AND origin != ? AND (tags_json = 'null' OR fetched_at <= ?)",
            <Object?>[row.workId, row.origin, row.fetchedAt],
          );
        } else {
          batch.rawDelete(
            'DELETE FROM $recommendTagCacheTable '
            "WHERE work_id = ? AND origin != ? AND tags_json = 'null' AND fetched_at <= ?",
            <Object?>[row.workId, row.origin, row.fetchedAt],
          );
        }
        batch.insert(recommendTagCacheTable, <String, Object?>{
          'origin': row.origin,
          'work_id': row.workId,
          'tags_json': row.tagsJson,
          'page_count': row.pageCount,
          'favorite_count': row.favoriteCount,
          'fetched_at': row.fetchedAt,
          'last_access_at': row.lastAccessAt,
          'byte_size': row.byteSize,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
      if (shouldPrune) {
        await _pruneRecommendTagCacheInTxn(
          txn,
          maxEntries: maxEntries,
          maxBytes: maxBytes,
        );
      }
    });
    tracker.upsertRunCount += 1;
    if (shouldPrune) {
      tracker.pendingWrites = 0;
      tracker.pendingBytes = 0;
      tracker.lastMaxEntries = maxEntries;
      tracker.lastMaxBytes = maxBytes;
      tracker.pruneRunCount += 1;
    } else {
      tracker.pendingWrites += rows.length;
      tracker.pendingBytes += batchBytes;
    }
  });
}

Future<void> _deduplicateRecommendTagCacheInTxn(Transaction txn) async {
  final dupWorkIdRows = await txn.rawQuery(
    'SELECT work_id FROM $recommendTagCacheTable '
    'GROUP BY work_id HAVING COUNT(*) > 1',
  );
  if (dupWorkIdRows.isEmpty) {
    return;
  }
  final dupWorkIds = <int>[
    for (final row in dupWorkIdRows)
      if (row['work_id'] is int) row['work_id']! as int,
  ];
  if (dupWorkIds.isEmpty) {
    return;
  }

  final victimRowIds = <int>[];
  for (
    var offset = 0;
    offset < dupWorkIds.length;
    offset += _recommendTagCacheQueryChunkSize
  ) {
    final end = offset + _recommendTagCacheQueryChunkSize;
    final chunk = dupWorkIds.sublist(
      offset,
      end < dupWorkIds.length ? end : dupWorkIds.length,
    );
    final placeholders = List<String>.filled(chunk.length, '?').join(', ');
    final rows = await txn.rawQuery(
      'SELECT rowid, work_id, tags_json, fetched_at, last_access_at '
      'FROM $recommendTagCacheTable '
      'WHERE work_id IN ($placeholders)',
      chunk,
    );
    final bestByWorkId =
        <int, ({int rowId, bool tagged, int fetchedAt, int lastAccessAt})>{};
    for (final row in rows) {
      final rowId = row['rowid'] as int?;
      final workId = row['work_id'] as int?;
      final tagsJson = row['tags_json'] as String?;
      final fetchedAt = (row['fetched_at'] as int?) ?? 0;
      final lastAccessAt = (row['last_access_at'] as int?) ?? 0;
      if (rowId == null || workId == null || tagsJson == null) {
        continue;
      }
      final candidate = (
        rowId: rowId,
        tagged: tagsJson.trim() != 'null',
        fetchedAt: fetchedAt,
        lastAccessAt: lastAccessAt,
      );
      final current = bestByWorkId[workId];
      if (current == null) {
        bestByWorkId[workId] = candidate;
      } else {
        final candidateWins =
            (candidate.tagged != current.tagged && candidate.tagged) ||
            (candidate.tagged == current.tagged &&
                (candidate.fetchedAt > current.fetchedAt ||
                    (candidate.fetchedAt == current.fetchedAt &&
                        (candidate.lastAccessAt > current.lastAccessAt ||
                            (candidate.lastAccessAt == current.lastAccessAt &&
                                candidate.rowId > current.rowId)))));
        if (candidateWins) {
          victimRowIds.add(current.rowId);
          bestByWorkId[workId] = candidate;
        } else {
          victimRowIds.add(candidate.rowId);
        }
      }
    }
  }

  for (
    var offset = 0;
    offset < victimRowIds.length;
    offset += _recommendTagCacheQueryChunkSize
  ) {
    final end = offset + _recommendTagCacheQueryChunkSize;
    final chunk = victimRowIds.sublist(
      offset,
      end < victimRowIds.length ? end : victimRowIds.length,
    );
    final placeholders = List<String>.filled(chunk.length, '?').join(', ');
    await txn.rawDelete(
      'DELETE FROM $recommendTagCacheTable WHERE rowid IN ($placeholders)',
      chunk,
    );
  }
}

Future<void> _pruneRecommendTagCacheInTxn(
  Transaction txn, {
  required int maxEntries,
  required int maxBytes,
}) async {
  if (maxEntries <= 0 || maxBytes <= 0) {
    await txn.delete(recommendTagCacheTable);
    return;
  }

  // Collapse any pre-existing duplicate (origin, work_id) mirror copies before
  // evaluating normal and pinned view_log storage caps.
  await _deduplicateRecommendTagCacheInTxn(txn);

  Future<({int count, int bytes})?> readSummary({
    String whereClause = '',
  }) async {
    final summary = await txn.rawQuery(
      'SELECT COUNT(*) AS cnt, COALESCE(SUM(byte_size), 0) AS total_bytes '
      'FROM $recommendTagCacheTable '
      '$whereClause',
    );
    if (summary.isEmpty) {
      return null;
    }
    return (
      count: (summary.first['cnt'] as int?) ?? 0,
      bytes: (summary.first['total_bytes'] as int?) ?? 0,
    );
  }

  Future<void> evictToLimits({
    required int entryLimit,
    required int byteLimit,
    required String whereClause,
  }) async {
    final current = await readSummary(whereClause: whereClause);
    if (current == null) {
      return;
    }
    var totalCount = current.count;
    var totalBytes = current.bytes;
    if (totalCount <= entryLimit && totalBytes <= byteLimit) {
      return;
    }

    if (totalCount > entryLimit) {
      final excessCount = totalCount - entryLimit;
      await txn.rawDelete(
        'DELETE FROM $recommendTagCacheTable '
        'WHERE rowid IN ('
        '  SELECT rowid FROM $recommendTagCacheTable '
        '  $whereClause '
        '  ORDER BY last_access_at ASC, fetched_at ASC '
        '  LIMIT ?'
        ')',
        <Object?>[excessCount],
      );
      final refreshed = await readSummary(whereClause: whereClause);
      if (refreshed == null) {
        return;
      }
      totalCount = refreshed.count;
      totalBytes = refreshed.bytes;
      if (totalBytes <= byteLimit) {
        return;
      }
    }

    while (totalBytes > byteLimit && totalCount > 0) {
      final candidates = await txn.rawQuery(
        'SELECT rowid, byte_size FROM $recommendTagCacheTable '
        '$whereClause '
        'ORDER BY last_access_at ASC, fetched_at ASC '
        'LIMIT ?',
        <Object?>[_recommendTagCachePruneChunkSize],
      );
      if (candidates.isEmpty) {
        break;
      }
      final victimRowIds = <int>[];
      for (final row in candidates) {
        if (totalBytes <= byteLimit) {
          break;
        }
        final rowId = row['rowid'] as int?;
        final byteSize = (row['byte_size'] as int?) ?? 0;
        if (rowId == null) {
          continue;
        }
        victimRowIds.add(rowId);
        totalCount--;
        totalBytes -= byteSize;
      }
      if (victimRowIds.isEmpty) {
        break;
      }
      final placeholders = List<String>.filled(
        victimRowIds.length,
        '?',
      ).join(', ');
      await txn.rawDelete(
        'DELETE FROM $recommendTagCacheTable WHERE rowid IN ($placeholders)',
        victimRowIds,
      );
    }
  }

  // First evict unpinned rows (works not in view_log) to satisfy normal caps.
  await evictToLimits(
    entryLimit: maxEntries,
    byteLimit: maxBytes,
    whereClause:
        'WHERE NOT EXISTS ('
        '  SELECT 1 FROM $_viewLogTable '
        '  WHERE $_viewLogTable.comic_id = $recommendTagCacheTable.work_id'
        ')',
  );

  // Only enforce a hard safety cap on pinned view_log rows if pinned entries
  // alone exceed 4x the normal storage budget.
  final hardMaxEntries = maxEntries * 4;
  final hardMaxBytes = maxBytes * 4;
  await evictToLimits(
    entryLimit: hardMaxEntries,
    byteLimit: hardMaxBytes,
    whereClause: '',
  );
}

/// Removes expired rows from `recommend_tag_cache` using separate cutoffs for
/// non-empty (or page-count-bearing) and empty tag lists.
///
/// Non-empty / page-count-bearing rows whose `work_id` is pinned in `view_log`
/// are exempt from TTL deletion so long-term online reading history keeps its
/// tags and page counts.
Future<int> deleteExpiredRecommendTagCacheRows({
  required int nonEmptyCutoffMs,
  required int emptyCutoffMs,
}) {
  final maxCutoffMs = emptyCutoffMs > nonEmptyCutoffMs
      ? emptyCutoffMs
      : nonEmptyCutoffMs;
  return _runSerializedWrite<int>((database) {
    return database.delete(
      recommendTagCacheTable,
      where:
          "fetched_at <= ? AND ("
          "(tags_json IN ('[]', 'null') AND (page_count IS NULL OR page_count <= 0) AND fetched_at <= ?) OR "
          "((tags_json NOT IN ('[]', 'null') OR (page_count IS NOT NULL AND page_count > 0)) AND fetched_at <= ? "
          "AND NOT EXISTS (SELECT 1 FROM $_viewLogTable WHERE $_viewLogTable.comic_id = $recommendTagCacheTable.work_id)))",
      whereArgs: <Object?>[maxCutoffMs, emptyCutoffMs, nonEmptyCutoffMs],
    );
  });
}

/// Deletes all rows from `recommend_tag_cache`.
Future<void> clearRecommendTagCache() {
  return _runSerializedWrite<void>((database) async {
    await database.delete(recommendTagCacheTable);
    final tracker = _recommendTagCachePruneTrackers[database];
    if (tracker != null) {
      tracker.pendingWrites = 0;
      tracker.pendingBytes = 0;
      tracker.lastMaxEntries = 0;
      tracker.lastMaxBytes = 0;
    }
  });
}

/// Deletes cached tag rows for [workId] across all origins from
/// `recommend_tag_cache`.
Future<void> deleteRecommendTagCacheByWorkId(int workId) async {
  if (workId <= 0) {
    return;
  }
  await _runSerializedWrite<void>((database) async {
    await database.delete(
      recommendTagCacheTable,
      where: 'work_id = ?',
      whereArgs: <Object?>[workId],
    );
  });
}

/// Deletes cached tag rows for all positive [workIds] across all origins from
/// `recommend_tag_cache` in a single serialized, chunked SQLite transaction.
Future<void> deleteRecommendTagCacheByWorkIds(Iterable<int> workIds) async {
  final uniqueIds = <int>{
    for (final workId in workIds)
      if (workId > 0) workId,
  }.toList(growable: false);
  if (uniqueIds.isEmpty) {
    return;
  }
  await _runSerializedWrite<void>((database) async {
    await database.transaction((txn) async {
      for (
        var offset = 0;
        offset < uniqueIds.length;
        offset += _recommendTagCacheQueryChunkSize
      ) {
        final end = offset + _recommendTagCacheQueryChunkSize < uniqueIds.length
            ? offset + _recommendTagCacheQueryChunkSize
            : uniqueIds.length;
        final chunk = uniqueIds.sublist(offset, end);
        final placeholders = List<String>.filled(chunk.length, '?').join(', ');
        await txn.delete(
          recommendTagCacheTable,
          where: 'work_id IN ($placeholders)',
          whereArgs: chunk,
        );
      }
    });
  });
}

/// Reads all feedback rows for [accountScope].
Future<List<RecommendFeedbackRow>> readRecommendFeedbackRows(
  String accountScope,
) async {
  final rows = await db.query(
    recommendFeedbackTable,
    where: 'account_scope = ?',
    whereArgs: <Object?>[accountScope],
    orderBy: 'style_id ASC, work_id ASC',
  );
  return <RecommendFeedbackRow>[
    for (final row in rows)
      if (row['account_scope'] is String &&
          row['style_id'] is String &&
          row['work_id'] is int &&
          row['vote'] is int &&
          row['tags_json'] is String &&
          row['updated_at'] is int)
        RecommendFeedbackRow(
          accountScope: row['account_scope'] as String,
          styleId: row['style_id'] as String,
          workId: row['work_id'] as int,
          vote: row['vote'] as int,
          tagsJson: row['tags_json'] as String,
          updatedAt: row['updated_at'] as int,
        ),
  ];
}

/// Single-row upsert into `recommend_feedback`.
Future<void> upsertRecommendFeedbackRow(RecommendFeedbackRow row) async {
  await _runSerializedWrite<void>((database) async {
    await database.insert(recommendFeedbackTable, <String, Object?>{
      'account_scope': row.accountScope,
      'style_id': row.styleId,
      'work_id': row.workId,
      'vote': row.vote,
      'tags_json': row.tagsJson,
      'updated_at': row.updatedAt,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  });
  _notifyCloudSyncRecommendFeedbackCommitted();
}

/// Single-row delete from `recommend_feedback`.
Future<void> deleteRecommendFeedbackRow({
  required String accountScope,
  required String styleId,
  required int workId,
}) async {
  await _runSerializedWrite<void>((database) async {
    await database.delete(
      recommendFeedbackTable,
      where: 'account_scope = ? AND style_id = ? AND work_id = ?',
      whereArgs: <Object?>[accountScope, styleId, workId],
    );
  });
  _notifyCloudSyncRecommendFeedbackCommitted();
}

/// Queues scope deletion, chunked multi-row `INSERT OR REPLACE` statements
/// (capped at 150 rows = 900 bind variables per statement), and migration-flag
/// writes onto a single [txn.batch()] committed with `noResult: true`.
Future<void> _replaceRecommendFeedbackScopeInTransaction(
  Transaction txn, {
  required String accountScope,
  required List<RecommendFeedbackRow> rows,
  required bool markMigratedWhenEmpty,
}) async {
  final batch = txn.batch();
  final flagKey = '$recommendFeedbackMigratedKeyPrefix$accountScope';
  batch.delete(
    recommendFeedbackTable,
    where: 'account_scope = ?',
    whereArgs: <Object?>[accountScope],
  );
  if (!markMigratedWhenEmpty) {
    batch.delete(
      _propertiesTable,
      where: 'k = ?',
      whereArgs: <Object?>[flagKey],
    );
  }
  for (
    var offset = 0;
    offset < rows.length;
    offset += _recommendFeedbackInsertChunkSize
  ) {
    final end = offset + _recommendFeedbackInsertChunkSize < rows.length
        ? offset + _recommendFeedbackInsertChunkSize
        : rows.length;
    final chunk = rows.sublist(offset, end);
    final placeholders = List<String>.filled(
      chunk.length,
      '(?, ?, ?, ?, ?, ?)',
    ).join(', ');
    final args = <Object?>[];
    for (final row in chunk) {
      args
        ..add(accountScope)
        ..add(row.styleId)
        ..add(row.workId)
        ..add(row.vote)
        ..add(row.tagsJson)
        ..add(row.updatedAt);
    }
    batch.execute(
      'INSERT OR REPLACE INTO $recommendFeedbackTable '
      '(account_scope, style_id, work_id, vote, tags_json, updated_at) '
      'VALUES $placeholders',
      args,
    );
  }
  if (markMigratedWhenEmpty || rows.isNotEmpty) {
    batch.insert(_propertiesTable, <String, Object?>{
      'k': flagKey,
      'v': '1',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }
  await batch.commit(noResult: true);
}

/// Atomically replaces all `recommend_feedback` rows for [accountScope] and
/// marks the scope as SQLite-feedback-migrated.
Future<void> replaceRecommendFeedbackScope(
  String accountScope,
  List<RecommendFeedbackRow> rows,
) async {
  await _runSerializedWrite<void>((database) async {
    await database.transaction((txn) async {
      await _replaceRecommendFeedbackScopeInTransaction(
        txn,
        accountScope: accountScope,
        rows: rows,
        markMigratedWhenEmpty: true,
      );
    });
    _cachePut(
      database,
      '$recommendFeedbackMigratedKeyPrefix$accountScope',
      '1',
    );
  });
  _notifyCloudSyncRecommendFeedbackCommitted();
}

/// Deletes all `recommend_feedback` rows for one style within [accountScope].
Future<void> deleteRecommendFeedbackForStyle({
  required String accountScope,
  required String styleId,
}) async {
  await _runSerializedWrite<void>((database) async {
    await database.delete(
      recommendFeedbackTable,
      where: 'account_scope = ? AND style_id = ?',
      whereArgs: <Object?>[accountScope, styleId],
    );
  });
  _notifyCloudSyncRecommendFeedbackCommitted();
}

/// Deletes all `recommend_feedback` rows and migration flag for [accountScope].
Future<void> deleteRecommendFeedbackForScope(String accountScope) async {
  await _runSerializedWrite<void>((database) async {
    await database.transaction((txn) async {
      await txn.delete(
        recommendFeedbackTable,
        where: 'account_scope = ?',
        whereArgs: <Object?>[accountScope],
      );
      await txn.delete(
        _propertiesTable,
        where: 'k = ?',
        whereArgs: <Object?>[
          '$recommendFeedbackMigratedKeyPrefix$accountScope',
        ],
      );
    });
    _cacheRemove(database, '$recommendFeedbackMigratedKeyPrefix$accountScope');
  });
  _notifyCloudSyncRecommendFeedbackCommitted();
}

/// Deletes one style's folder snapshot row from `recommend_folder_snapshots`.
Future<void> deleteRecommendFolderSnapshotForStyle({
  required String accountScope,
  required String styleId,
}) {
  return _runSerializedWrite<void>((database) async {
    await database.delete(
      recommendFolderSnapshotsTable,
      where: 'account_scope = ? AND style_id = ?',
      whereArgs: <Object?>[accountScope, styleId],
    );
  });
}

/// Deletes all folder snapshot rows for [accountScope].
Future<void> deleteRecommendFolderSnapshotsForScope(String accountScope) {
  return _runSerializedWrite<void>((database) async {
    await database.delete(
      recommendFolderSnapshotsTable,
      where: 'account_scope = ?',
      whereArgs: <Object?>[accountScope],
    );
  });
}

int _recommendTombstoneClearedAt(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return 0;
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) {
      final at = decoded['clearedAt'];
      if (at is int && at > 0) {
        return at;
      }
    }
  } catch (_) {}
  return 0;
}

Future<String?> _mergeSqliteFeedbackIntoBackupJson(
  DatabaseExecutor database,
  String? rawJson, {
  required String accountScope,
}) async {
  final flagRows = await database.query(
    _propertiesTable,
    columns: const <String>['v'],
    where: 'k = ?',
    whereArgs: <Object?>['$recommendFeedbackMigratedKeyPrefix$accountScope'],
    limit: 1,
  );
  final migrated = flagRows.isNotEmpty && flagRows.first['v'] == '1';
  if (!migrated) {
    return null;
  }
  final isEmptyRaw = rawJson == null || rawJson.trim().isEmpty;
  final Object? decoded;
  try {
    decoded = isEmptyRaw ? <String, dynamic>{} : jsonDecode(rawJson);
  } catch (_) {
    return null;
  }
  if (decoded is! Map<String, dynamic>) {
    return null;
  }
  final fbRows = await database.query(
    recommendFeedbackTable,
    where: 'account_scope = ?',
    whereArgs: <Object?>[accountScope],
    orderBy: 'style_id ASC, work_id ASC',
  );
  final byStyle = <String, Map<String, Object?>>{};
  for (final row in fbRows) {
    final styleId = row['style_id'] as String?;
    final workId = row['work_id'] as int?;
    final vote = row['vote'] as int?;
    final tagsJson = row['tags_json'] as String?;
    final updatedAt = row['updated_at'] as int?;
    if (styleId == null ||
        workId == null ||
        workId <= 0 ||
        (vote != 1 && vote != -1) ||
        tagsJson == null ||
        updatedAt == null) {
      continue;
    }
    final Object? decodedTags;
    try {
      decodedTags = jsonDecode(tagsJson);
    } catch (_) {
      continue;
    }
    if (decodedTags is! List) {
      continue;
    }
    final bucket = byStyle.putIfAbsent(styleId, () => <String, Object?>{});
    bucket['$workId'] = <String, Object?>{
      'v': vote,
      'tags': decodedTags,
      if (updatedAt > 0) 'at': updatedAt,
    };
  }
  if (isEmptyRaw) {
    if (byStyle.isEmpty) return null;
    // Do not infer opt-in, ownership across accounts, or override explicit clears.
    final markerRows = await database.query(
      _propertiesTable,
      columns: const <String>['v'],
      where: 'k = ?',
      whereArgs: <Object?>['recommend_tombstones_v1_$accountScope'],
      limit: 1,
    );
    if (markerRows.any(
      (row) => _recommendTombstoneClearedAt(row['v'] as String?) > 0,
    )) {
      return null;
    }
    return jsonEncode({
      'v': 2,
      'enabled': false,
      'activeStyleId': 'default',
      'styles': [
        for (final id in {'default', ...byStyle.keys})
          {
            'id': id,
            'name': id == 'default' ? '综合' : id,
            'feedback': ?byStyle[id],
          },
      ],
    });
  }
  final version = decoded['v'];
  if (version == 1) {
    final copy = Map<String, Object?>.of(decoded);
    final fb = byStyle['default'];
    if (fb == null || fb.isEmpty) {
      copy.remove('feedback');
    } else {
      copy['feedback'] = fb;
    }
    return jsonEncode(copy);
  }
  if (version == 2 && decoded['styles'] is List) {
    final copy = Map<String, Object?>.of(decoded);
    final styles = <Object?>[];
    for (final item in decoded['styles'] as List) {
      if (item is! Map) {
        styles.add(item);
        continue;
      }
      final styleCopy = Map<String, Object?>.of(item.cast<String, Object?>());
      final id = styleCopy['id'];
      if (id is String) {
        final fb = byStyle[id];
        if (fb == null || fb.isEmpty) {
          styleCopy.remove('feedback');
        } else {
          styleCopy['feedback'] = fb;
        }
      }
      styles.add(styleCopy);
    }
    copy['styles'] = styles;
    return jsonEncode(copy);
  }
  return null;
}

Future<bool?> _syncBackupRecommendFeedbackToSqlite(
  Transaction txn,
  String rawJson, {
  required String accountScope,
  bool preserveExistingIfNoFeedback = false,
}) async {
  if (rawJson.trim().isEmpty) {
    if (preserveExistingIfNoFeedback) {
      return null;
    }
    await _replaceRecommendFeedbackScopeInTransaction(
      txn,
      accountScope: accountScope,
      rows: const <RecommendFeedbackRow>[],
      markMigratedWhenEmpty: false,
    );
    return false;
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(rawJson);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) {
    return null;
  }
  final version = decoded['v'];
  final styleFeedbacks = <String, Map<Object?, Object?>>{};
  if (version == 1) {
    final feedback = decoded['feedback'];
    if (feedback != null && feedback is! Map) {
      return null;
    }
    if (feedback is Map) {
      styleFeedbacks['default'] = feedback;
    }
  } else if (version == 2) {
    final styles = decoded['styles'];
    if (styles is! List) {
      return null;
    }
    for (final item in styles) {
      if (item is Map && item['id'] is String && item['feedback'] is Map) {
        styleFeedbacks[item['id'] as String] = item['feedback'] as Map;
      }
    }
  } else {
    return null;
  }

  final rowsToInsert = <RecommendFeedbackRow>[];
  for (final styleEntry in styleFeedbacks.entries) {
    for (final fbEntry in styleEntry.value.entries) {
      final workId = fbEntry.key is String
          ? int.tryParse(fbEntry.key as String)
          : null;
      final payload = fbEntry.value;
      if (workId == null || workId <= 0 || payload is! Map) {
        continue;
      }
      final voteRaw = payload['v'];
      final vote = voteRaw == 1 || voteRaw == 'like'
          ? 1
          : (voteRaw == -1 || voteRaw == 'dislike' ? -1 : 0);
      final tags = payload['tags'];
      final at = payload['at'];
      if (vote == 0 || tags is! List) {
        continue;
      }
      final normalizedTags = tags.whereType<String>().toList(growable: false);
      if (vote != -1 && normalizedTags.isEmpty) {
        continue;
      }
      rowsToInsert.add(
        RecommendFeedbackRow(
          accountScope: accountScope,
          styleId: styleEntry.key,
          workId: workId,
          vote: vote,
          tagsJson: jsonEncode(normalizedTags),
          updatedAt: at is int && at >= 0 ? at : 0,
        ),
      );
    }
  }

  if (rowsToInsert.isEmpty && preserveExistingIfNoFeedback) {
    return null;
  }

  await _replaceRecommendFeedbackScopeInTransaction(
    txn,
    accountScope: accountScope,
    rows: rowsToInsert,
    markMigratedWhenEmpty: false,
  );
  return rowsToInsert.isNotEmpty;
}
