import 'dart:async';

import 'package:sqflite/sqflite.dart' show Database, DatabaseExecutor;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/backend/offline.dart' show isOfflineDownloadImageUri;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/translation_visibility.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart'
    show sharedComicTagCache;

const String _viewLogTable = 'view_log';

/// Default page size used by [fetchHistory].
const int historyPageSize = 20;

/// Maximum number of comic IDs per SQLite `IN (...)` query in [hasViewLogs].
///
/// Kept safely below SQLite's historical 999 host-parameter limit across older
/// Android/iOS builds.
const int historyBatchQueryChunkSize = 500;

/// Selects rows that represent real browsing-history entries (series or comics
/// with saved metadata) while excluding chapter-progress-only and metadata-less
/// progress rows.
const String _historyEntryWhereClause =
    "viewed_at > 0 AND (title != '' OR cover != '')";

Future<void>? _historyWriteLock;
final StreamController<void> _historyChangedController =
    StreamController<void>.broadcast();

/// Broadcast stream that emits after any local mutation to `view_log` commits.
Stream<void> get historyChanges => _historyChangedController.stream;

/// Emits a [historyChanges] event after an external storage write (such as
/// Cloud Sync history import) commits rows directly into `view_log`.
void notifyHistoryChangedAfterExternalWrite() {
  _historyChangedController.add(null);
}

/// Saves or refreshes comic/series metadata in the local `view_log` table
/// without discarding any previously recorded reading progress (`last_page`).
///
/// When an existing row is updated, non-empty incoming `title` and `cover`
/// values replace previous values, while empty incoming values preserve
/// existing stored metadata. Offline snapshots only fill missing titles and
/// preserve existing favourite IDs. Private offline image URIs are never stored.
///
/// Reader mounts may supply [initialRank] to commit metadata and the initial
/// page atomically (one history-change event), before queued page turns. Other
/// callers omit it to preserve the current page.
Future<void> saveViewInfo(ComicSimple simple, {int? initialRank}) async {
  final offlineCover = isOfflineDownloadImageUri(simple.cover);
  final cover = offlineCover ? '' : simple.cover;
  final rank = initialRank == null ? null : _normalizeRank(initialRank);
  await _runHistoryWrite((database) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await database.transaction((txn) async {
      final rows = await txn.query(
        _viewLogTable,
        columns: const <String>['title', 'cover', 'favourite_id'],
        where: 'comic_id = ?',
        whereArgs: <Object?>[simple.id],
        limit: 1,
      );
      if (rows.isEmpty) {
        await txn.insert(_viewLogTable, <String, Object?>{
          'comic_id': simple.id,
          'title': simple.title,
          'cover': cover,
          'favourite_id': simple.favouriteId,
          'last_page': rank ?? 0,
          'viewed_at': nowMs,
        });
      } else {
        final existingTitle = rows.first['title'] as String? ?? '';
        final storedCover = rows.first['cover'] as String? ?? '';
        final existingCover = isOfflineDownloadImageUri(storedCover)
            ? ''
            : storedCover;
        await txn.update(
          _viewLogTable,
          <String, Object?>{
            'title': offlineCover && existingTitle.trim().isNotEmpty
                ? existingTitle
                : (simple.title.isNotEmpty ? simple.title : existingTitle),
            'cover': cover.isNotEmpty ? cover : existingCover,
            'favourite_id': offlineCover
                ? rows.first['favourite_id']
                : simple.favouriteId,
            'last_page': ?rank,
            'viewed_at': nowMs,
          },
          where: 'comic_id = ?',
          whereArgs: <Object?>[simple.id],
        );
      }
    });
  });
}

/// Updates reading progress (`last_page`) and last-viewed timestamp for a
/// standalone or downloaded comic without overwriting its saved metadata.
///
/// If no row exists yet for [id] (for example, when reading a downloaded comic
/// directly), a metadata-less progress row is inserted so [loadViewLog] and
/// [hasViewLog] reflect the reading progress without polluting [fetchHistory].
Future<void> updateViewLog(int id, int initRank) async {
  final rank = _normalizeRank(initRank);
  await _runHistoryWrite((database) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await database.transaction((txn) async {
      final updated = await txn.update(
        _viewLogTable,
        <String, Object?>{'last_page': rank, 'viewed_at': nowMs},
        where: 'comic_id = ?',
        whereArgs: <Object?>[id],
      );
      if (updated == 0) {
        await txn.insert(_viewLogTable, <String, Object?>{
          'comic_id': id,
          'title': '',
          'cover': '',
          'favourite_id': 0,
          'last_page': rank,
          'viewed_at': nowMs,
        });
      }
    });
  });
}

/// Saves reading progress (`last_page`) for a chapter belonging to a series.
///
/// Unlike [saveViewInfo], chapter progress rows store empty `title`/`cover` so
/// they never pollute [fetchHistory] (where the parent series is listed
/// instead). If [id] already exists as a standalone history entry, only its
/// `last_page` is updated so its metadata and history ordering are preserved.
Future<void> saveChapterProgress(int id, int initRank) async {
  final rank = _normalizeRank(initRank);
  await _runHistoryWrite((database) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await database.transaction((txn) async {
      final rows = await txn.query(
        _viewLogTable,
        columns: const <String>['title', 'cover'],
        where: 'comic_id = ?',
        whereArgs: <Object?>[id],
        limit: 1,
      );
      if (rows.isEmpty) {
        await txn.insert(_viewLogTable, <String, Object?>{
          'comic_id': id,
          'title': '',
          'cover': '',
          'favourite_id': 0,
          'last_page': rank,
          'viewed_at': nowMs,
        });
      } else {
        final existingTitle = rows.first['title'] as String? ?? '';
        final existingCover = rows.first['cover'] as String? ?? '';
        final isProgressOnly = existingTitle.isEmpty && existingCover.isEmpty;
        await txn.update(
          _viewLogTable,
          <String, Object?>{
            'last_page': rank,
            if (isProgressOnly) 'viewed_at': nowMs,
          },
          where: 'comic_id = ?',
          whereArgs: <Object?>[id],
        );
      }
    });
  });
}

/// Saves reading progress (`last_page`) for multiple chapters in a single
/// atomic history write transaction and emits one [historyChanges] event.
///
/// Preserves the exact per-ID semantics of [saveChapterProgress]: missing IDs
/// are inserted as metadata-less progress rows, existing progress-only rows
/// update both `last_page` and `viewed_at`, and existing rows with saved
/// `title` or `cover` metadata update only `last_page`.
Future<void> saveChapterProgressBatch(Iterable<int> ids, int initRank) async {
  if (!db.isOpen) {
    throw StateError(
      'Storage is not initialized. Call initStorage() before accessing db.',
    );
  }
  final uniqueIds = ids.toSet().toList(growable: false);
  if (uniqueIds.isEmpty) {
    return;
  }
  final rank = _normalizeRank(initRank);
  await _runHistoryWrite((database) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await database.transaction((txn) async {
      final existingIds = <int>{};
      final existingProgressOnlyIds = <int>[];
      final existingMetadataIds = <int>[];

      await _forEachQueryChunk(uniqueIds, (chunk, placeholders) async {
        final rows = await txn.rawQuery(
          'SELECT comic_id, title, cover FROM $_viewLogTable '
          'WHERE comic_id IN ($placeholders)',
          chunk,
        );
        for (final row in rows) {
          final rawId = row['comic_id'];
          if (rawId is! num) {
            continue;
          }
          final comicId = rawId.toInt();
          existingIds.add(comicId);
          final existingTitle = row['title'] as String? ?? '';
          final existingCover = row['cover'] as String? ?? '';
          if (existingTitle.isEmpty && existingCover.isEmpty) {
            existingProgressOnlyIds.add(comicId);
          } else {
            existingMetadataIds.add(comicId);
          }
        }
      });

      final missingIds = <int>[
        for (final id in uniqueIds)
          if (!existingIds.contains(id)) id,
      ];
      if (missingIds.isNotEmpty) {
        final batch = txn.batch();
        for (final id in missingIds) {
          batch.insert(_viewLogTable, <String, Object?>{
            'comic_id': id,
            'title': '',
            'cover': '',
            'favourite_id': 0,
            'last_page': rank,
            'viewed_at': nowMs,
          });
        }
        await batch.commit(noResult: true);
      }

      await _forEachQueryChunk(existingProgressOnlyIds, (
        chunk,
        placeholders,
      ) async {
        await txn.rawUpdate(
          'UPDATE $_viewLogTable SET last_page = ?, viewed_at = ? '
          'WHERE comic_id IN ($placeholders)',
          <Object?>[rank, nowMs, ...chunk],
        );
      });

      await _forEachQueryChunk(existingMetadataIds, (
        chunk,
        placeholders,
      ) async {
        await txn.rawUpdate(
          'UPDATE $_viewLogTable SET last_page = ? '
          'WHERE comic_id IN ($placeholders)',
          <Object?>[rank, ...chunk],
        );
      });
    });
  });
}

/// Loads the saved reading page index (`last_page`) for [id], returning `0`
/// when no record exists.
Future<int> loadViewLog(int id) async {
  final database = db;
  final rows = await database.query(
    _viewLogTable,
    columns: const <String>['last_page'],
    where: 'comic_id = ?',
    whereArgs: <Object?>[id],
    limit: 1,
  );
  if (rows.isEmpty) {
    return 0;
  }
  return _normalizeRank(_toInt(rows.first['last_page']));
}

const String _readerPositionPrefix = 'reader_position52:';
const String _readerPositionPrefixUpperBound = 'reader_position52;';

String _readerPositionKey(int id, String mode, String direction) {
  if (mode != 'webtoon' && mode != 'webToonFreeZoom') {
    throw ArgumentError.value(mode, 'mode', 'Not a continuous reader mode');
  }
  return '$_readerPositionPrefix$id:$mode:$direction';
}

/// Small optional page-local supplement; integer history APIs stay unchanged.
/// A mismatching public page index always wins over the supplemental position.
Future<String> loadReaderPosition(
  int id,
  int page,
  String mode,
  String direction,
) async {
  final rows = await db.rawQuery(
    'SELECT p.v FROM properties p JOIN $_viewLogTable h ON h.comic_id = ? '
    'WHERE p.k = ? AND h.last_page = ? LIMIT 1',
    <Object?>[id, _readerPositionKey(id, mode, direction), page],
  );
  return rows.isEmpty ? '' : (rows.first['v'] as String? ?? '');
}

/// Writes only on reader settle/dispose. Never recreates deleted history.
/// At most 128 compact local positions survive (no schema or startup work).
Future<void> saveReaderPosition(
  int id,
  int page,
  String mode,
  String direction,
  String value,
) async {
  final key = _readerPositionKey(id, mode, direction);
  if (page < 0 || value.length > 256) return;
  await _runHistoryWrite((database) async {
    var didWrite = false;
    var prunedKeys = const <String>[];
    await database.transaction((txn) async {
      final rows = await txn.query(
        _viewLogTable,
        columns: const <String>['last_page'],
        where: 'comic_id = ?',
        whereArgs: <Object?>[id],
        limit: 1,
      );
      if (rows.isEmpty) return;
      final old = await txn.query(
        'properties',
        columns: const <String>['v'],
        where: 'k = ?',
        whereArgs: <Object?>[key],
        limit: 1,
      );
      if (old.isNotEmpty && old.first['v'] == value) return;
      await txn.rawInsert(
        'INSERT OR REPLACE INTO properties (k, v) VALUES (?, ?)',
        <Object?>[key, value],
      );
      final prunedRows = await txn.rawQuery(
        'SELECT k FROM properties WHERE k GLOB ? '
        'ORDER BY rowid DESC LIMIT -1 OFFSET 128',
        <Object?>['$_readerPositionPrefix*'],
      );
      if (prunedRows.isNotEmpty) {
        final keysToPrune = <String>[
          for (final row in prunedRows)
            if (row['k'] is String) row['k'] as String,
        ];
        await _deletePropertyKeys(txn, keysToPrune);
        prunedKeys = keysToPrune;
      }
      didWrite = true;
    });
    if (didWrite) {
      syncCachedPropertiesAfterCommit(
        database,
        upserts: <String, String>{key: value},
        removedKeys: prunedKeys,
      );
    }
  }, notify: false);
}

/// Returns whether a view log record exists for [id].
Future<bool> hasViewLog(int id) async {
  final database = db;
  final rows = await database.query(
    _viewLogTable,
    columns: const <String>['comic_id'],
    where: 'comic_id = ?',
    whereArgs: <Object?>[id],
    limit: 1,
  );
  return rows.isNotEmpty;
}

/// Batch-checks whether view log records exist for [ids], returning a map
/// keyed by `id.toString()`.
///
/// Queries are chunked to stay below SQLite host-parameter limits.
Future<Map<String, bool>> hasViewLogs(List<int> ids) async {
  final database = db;
  if (ids.isEmpty) {
    return <String, bool>{};
  }

  final uniqueIds = ids.toSet().toList(growable: false);
  final viewedIds = <int>{};

  await _forEachQueryChunk(uniqueIds, (chunk, placeholders) async {
    final rows = await database.rawQuery(
      'SELECT comic_id FROM $_viewLogTable WHERE comic_id IN ($placeholders)',
      chunk,
    );
    for (final row in rows) {
      final rawId = row['comic_id'];
      if (rawId is num) {
        viewedIds.add(rawId.toInt());
      }
    }
  });

  return <String, bool>{
    for (final id in uniqueIds) id.toString(): viewedIds.contains(id),
  };
}

/// Deletes view log entries older than [time] milliseconds relative to now.
///
/// Non-positive [time] values are treated as a no-op after verifying storage
/// initialization.
Future<void> autoClearViewLog({required int time}) async {
  if (time <= 0) {
    if (!db.isOpen) {
      throw StateError(
        'Storage is not initialized. Call initStorage() before accessing db.',
      );
    }
    return;
  }
  await _runHistoryWrite((database) async {
    final cutoffMs = DateTime.now().millisecondsSinceEpoch - time;
    var deletedKeys = const <String>[];
    await database.transaction((txn) async {
      final keysByComicId = await _loadReaderPositionKeysByComicId(txn);
      if (keysByComicId.isNotEmpty) {
        final candidateIds = keysByComicId.keys.toList(growable: false);
        final expiredIds = <int>{};
        await _forEachQueryChunk(candidateIds, (chunk, placeholders) async {
          final expiredRows = await txn.rawQuery(
            'SELECT comic_id FROM $_viewLogTable '
            'WHERE viewed_at < ? AND comic_id IN ($placeholders)',
            <Object?>[cutoffMs, ...chunk],
          );
          for (final row in expiredRows) {
            final rawId = row['comic_id'];
            if (rawId is num) {
              expiredIds.add(rawId.toInt());
            }
          }
        });

        if (expiredIds.isNotEmpty) {
          final keysToDelete = <String>[
            for (final comicId in expiredIds) ...?keysByComicId[comicId],
          ];
          await _deletePropertyKeys(txn, keysToDelete);
          deletedKeys = keysToDelete;
        }
      }
      await txn.delete(
        _viewLogTable,
        where: 'viewed_at < ?',
        whereArgs: <Object?>[cutoffMs],
      );
    });
    if (deletedKeys.isNotEmpty) {
      syncCachedPropertiesAfterCommit(database, removedKeys: deletedKeys);
    }
  });
  await pruneCachedComicTranslationStatusesAgainstViewLog();
}

/// Fetches a 1-based page of browsing history ordered by `viewed_at DESC`
/// with deterministic `comic_id DESC` tie-breaking.
///
/// Excludes chapter-progress-only rows that have no comic/series metadata.
Future<FetchComicResult> fetchHistory(int page) async {
  final database = db;
  final currentPage = page < 1 ? 1 : page;
  final offset = (currentPage - 1) * historyPageSize;

  return database.transaction((txn) async {
    final countRows = await txn.rawQuery(
      'SELECT COUNT(*) AS cnt FROM $_viewLogTable '
      'WHERE $_historyEntryWhereClause',
    );
    final total = countRows.isEmpty ? 0 : _toInt(countRows.first['cnt']);
    final maxPage = total == 0
        ? 1
        : (total + historyPageSize - 1) ~/ historyPageSize;

    if (total == 0 || offset >= total) {
      return FetchComicResult(
        comics: const <ComicSimple>[],
        currentPage: currentPage,
        maxPage: maxPage,
      );
    }

    final rows = await txn.query(
      _viewLogTable,
      columns: const <String>['comic_id', 'title', 'cover', 'favourite_id'],
      where: _historyEntryWhereClause,
      orderBy: 'viewed_at DESC, comic_id DESC',
      limit: historyPageSize,
      offset: offset,
    );

    final comics = rows
        .map(
          (row) => ComicSimple(
            id: _toInt(row['comic_id']),
            cover: row['cover'] as String? ?? '',
            title: row['title'] as String? ?? '',
            favouriteId: _toInt(row['favourite_id']),
          ),
        )
        .toList(growable: false);

    return FetchComicResult(
      comics: comics,
      currentPage: currentPage,
      maxPage: maxPage,
    );
  });
}

/// Snapshot of a single `view_log` entry and its associated reader-position
/// properties, used for undoable single-row deletion.
class HistoryEntrySnapshot {
  final int comicId;
  final String title;
  final String cover;
  final int favouriteId;
  final int lastPage;
  final int viewedAt;
  final Map<String, String> readerPositions;

  const HistoryEntrySnapshot({
    required this.comicId,
    required this.title,
    required this.cover,
    required this.favouriteId,
    required this.lastPage,
    required this.viewedAt,
    this.readerPositions = const <String, String>{},
  });
}

/// Clears all view log entries (both browsing history and chapter progress).
Future<void> clearHistory() async {
  await _runHistoryWrite((database) async {
    await database.transaction((txn) async {
      await txn.delete(_viewLogTable);
      await txn.delete(
        'properties',
        where: 'k GLOB ?',
        whereArgs: <Object?>['$_readerPositionPrefix*'],
      );
    });
    syncCachedPropertiesAfterCommit(
      database,
      removedPrefix: _readerPositionPrefix,
    );
  });
  await clearCachedComicTranslationStatuses();
}

/// Deletes view log entries whose `viewed_at` falls within the specified range:
/// - `viewed_at >= newerThanMs` when [newerThanMs] is provided
/// - `viewed_at < olderThanMs` when [olderThanMs] is provided
/// - all entries when both [newerThanMs] and [olderThanMs] are `null`
///
/// Cleans up associated reader position properties and cached translation
/// statuses, returning the number of deleted `view_log` rows.
Future<int> clearHistoryInRange({int? newerThanMs, int? olderThanMs}) async {
  if (!db.isOpen) {
    throw StateError(
      'Storage is not initialized. Call initStorage() before accessing db.',
    );
  }
  if (newerThanMs == null && olderThanMs == null) {
    final deletedCount = await _runHistoryWrite((database) async {
      var deleted = 0;
      await database.transaction((txn) async {
        deleted = await txn.delete(_viewLogTable);
        await txn.delete(
          'properties',
          where: 'k GLOB ?',
          whereArgs: <Object?>['$_readerPositionPrefix*'],
        );
      });
      syncCachedPropertiesAfterCommit(
        database,
        removedPrefix: _readerPositionPrefix,
      );
      return deleted;
    });
    await clearCachedComicTranslationStatuses();
    return deletedCount;
  }
  if (newerThanMs != null &&
      olderThanMs != null &&
      newerThanMs >= olderThanMs) {
    return 0;
  }

  final clauses = <String>[];
  final args = <Object?>[];
  if (newerThanMs != null) {
    clauses.add('viewed_at >= ?');
    args.add(newerThanMs);
  }
  if (olderThanMs != null) {
    clauses.add('viewed_at < ?');
    args.add(olderThanMs);
  }
  final whereClause = clauses.join(' AND ');

  final deletedCount = await _runHistoryWrite((database) async {
    var deletedKeys = const <String>[];
    var deleted = 0;
    await database.transaction((txn) async {
      final keysByComicId = await _loadReaderPositionKeysByComicId(txn);
      if (keysByComicId.isNotEmpty) {
        final candidateIds = keysByComicId.keys.toList(growable: false);
        final matchedIds = <int>{};
        await _forEachQueryChunk(candidateIds, (chunk, placeholders) async {
          final matchedRows = await txn.rawQuery(
            'SELECT comic_id FROM $_viewLogTable '
            'WHERE $whereClause AND comic_id IN ($placeholders)',
            <Object?>[...args, ...chunk],
          );
          for (final row in matchedRows) {
            final rawId = row['comic_id'];
            if (rawId is num) {
              matchedIds.add(rawId.toInt());
            }
          }
        });

        if (matchedIds.isNotEmpty) {
          final keysToDelete = <String>[
            for (final comicId in matchedIds) ...?keysByComicId[comicId],
          ];
          await _deletePropertyKeys(txn, keysToDelete);
          deletedKeys = keysToDelete;
        }
      }
      deleted = await txn.delete(
        _viewLogTable,
        where: whereClause,
        whereArgs: args,
      );
    });
    if (deletedKeys.isNotEmpty) {
      syncCachedPropertiesAfterCommit(database, removedKeys: deletedKeys);
    }
    return deleted;
  });
  await pruneCachedComicTranslationStatusesAgainstViewLog();
  return deletedCount;
}

/// Loads a snapshot of the `view_log` row and associated reader-position
/// properties for [id], or `null` if no entry exists.
Future<HistoryEntrySnapshot?> loadHistoryEntrySnapshot(int id) async {
  final database = db;
  final rows = await database.query(
    _viewLogTable,
    columns: const <String>[
      'comic_id',
      'title',
      'cover',
      'favourite_id',
      'last_page',
      'viewed_at',
    ],
    where: 'comic_id = ?',
    whereArgs: <Object?>[id],
    limit: 1,
  );
  if (rows.isEmpty) {
    return null;
  }
  final row = rows.first;
  final posRows = await database.query(
    'properties',
    columns: const <String>['k', 'v'],
    where: 'k GLOB ?',
    whereArgs: <Object?>['$_readerPositionPrefix$id:*'],
  );
  final positions = <String, String>{};
  for (final posRow in posRows) {
    final k = posRow['k'];
    final v = posRow['v'];
    if (k is String && v is String) {
      positions[k] = v;
    }
  }
  return HistoryEntrySnapshot(
    comicId: _toInt(row['comic_id']),
    title: row['title'] as String? ?? '',
    cover: row['cover'] as String? ?? '',
    favouriteId: _toInt(row['favourite_id']),
    lastPage: _normalizeRank(_toInt(row['last_page'])),
    viewedAt: _toInt(row['viewed_at']),
    readerPositions: Map<String, String>.unmodifiable(positions),
  );
}

/// Restores a previously deleted [HistoryEntrySnapshot] unless a newer
/// `view_log` row for the same `comicId` already exists (for example, if the
/// user re-opened the comic before tapping undo).
///
/// Returns `true` if the snapshot was restored, or `false` if skipped.
Future<bool> restoreHistoryEntrySnapshot(HistoryEntrySnapshot snapshot) async {
  return _runHistoryWrite((database) async {
    var restored = false;
    await database.transaction((txn) async {
      final existing = await txn.query(
        _viewLogTable,
        columns: const <String>['comic_id'],
        where: 'comic_id = ?',
        whereArgs: <Object?>[snapshot.comicId],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        return;
      }
      await txn.insert(_viewLogTable, <String, Object?>{
        'comic_id': snapshot.comicId,
        'title': snapshot.title,
        'cover': snapshot.cover,
        'favourite_id': snapshot.favouriteId,
        'last_page': _normalizeRank(snapshot.lastPage),
        'viewed_at': snapshot.viewedAt,
      });
      if (snapshot.readerPositions.isNotEmpty) {
        for (final entry in snapshot.readerPositions.entries) {
          await txn.rawInsert(
            'INSERT OR REPLACE INTO properties (k, v) VALUES (?, ?)',
            <Object?>[entry.key, entry.value],
          );
        }
      }
      restored = true;
    });
    if (restored && snapshot.readerPositions.isNotEmpty) {
      syncCachedPropertiesAfterCommit(
        database,
        upserts: snapshot.readerPositions,
      );
    }
    return restored;
  });
}

/// Removes a single comic's view log entry by [id].
Future<void> clearHistoryById(int id) async {
  await _runHistoryWrite((database) async {
    await database.transaction((txn) async {
      await txn.delete(
        _viewLogTable,
        where: 'comic_id = ?',
        whereArgs: <Object?>[id],
      );
      await txn.delete(
        'properties',
        where: 'k GLOB ?',
        whereArgs: <Object?>['$_readerPositionPrefix$id:*'],
      );
    });
    syncCachedPropertiesAfterCommit(
      database,
      removedPrefix: '$_readerPositionPrefix$id:',
    );
  });
  await removeCachedComicTranslationStatus(id);
}

/// Removes multiple comics' view log entries and reader positions in a single
/// atomic history write transaction, emits one [historyChanges] event, and
/// cleans up translation-status and tag caches in batched passes.
Future<void> clearHistoryByIds(Iterable<int> ids) async {
  if (!db.isOpen) {
    throw StateError(
      'Storage is not initialized. Call initStorage() before accessing db.',
    );
  }
  final idSet = ids.toSet();
  if (idSet.isEmpty) {
    return;
  }
  final uniqueIds = idSet.toList(growable: false);
  await _runHistoryWrite((database) async {
    var deletedKeys = const <String>[];
    await database.transaction((txn) async {
      final keysByComicId = await _loadReaderPositionKeysByComicId(txn);
      if (keysByComicId.isNotEmpty) {
        final keysToDelete = <String>[
          for (final entry in keysByComicId.entries)
            if (idSet.contains(entry.key)) ...entry.value,
        ];
        if (keysToDelete.isNotEmpty) {
          await _deletePropertyKeys(txn, keysToDelete);
          deletedKeys = keysToDelete;
        }
      }

      await _forEachQueryChunk(uniqueIds, (chunk, placeholders) async {
        await txn.rawDelete(
          'DELETE FROM $_viewLogTable WHERE comic_id IN ($placeholders)',
          chunk,
        );
      });
    });
    if (deletedKeys.isNotEmpty) {
      syncCachedPropertiesAfterCommit(database, removedKeys: deletedKeys);
    }
  });
  await removeCachedComicTranslationStatuses(uniqueIds);
  try {
    await sharedComicTagCache.removeWorks(uniqueIds);
  } catch (_) {
    // Best-effort local cache cleanup; must not break batch delete.
  }
}

Future<void> _forEachQueryChunk<T>(
  List<T> items,
  Future<void> Function(List<T> chunk, String placeholders) action,
) async {
  for (
    var start = 0;
    start < items.length;
    start += historyBatchQueryChunkSize
  ) {
    final end = start + historyBatchQueryChunkSize < items.length
        ? start + historyBatchQueryChunkSize
        : items.length;
    final chunk = items.sublist(start, end);
    final placeholders = List<String>.filled(chunk.length, '?').join(', ');
    await action(chunk, placeholders);
  }
}

Future<void> _deletePropertyKeys(
  DatabaseExecutor executor,
  List<String> keys,
) async {
  await _forEachQueryChunk(keys, (chunk, placeholders) async {
    await executor.rawDelete(
      'DELETE FROM properties WHERE k IN ($placeholders)',
      chunk,
    );
  });
}

Future<Map<int, List<String>>> _loadReaderPositionKeysByComicId(
  DatabaseExecutor executor,
) async {
  final candidateRows = await executor.query(
    'properties',
    columns: const <String>['k'],
    where: 'k >= ? AND k < ?',
    whereArgs: const <Object?>[
      _readerPositionPrefix,
      _readerPositionPrefixUpperBound,
    ],
  );
  if (candidateRows.isEmpty) {
    return const <int, List<String>>{};
  }
  final keysByComicId = <int, List<String>>{};
  for (final row in candidateRows) {
    final key = row['k'];
    if (key is! String || !key.startsWith(_readerPositionPrefix)) {
      continue;
    }
    final separatorIndex = key.indexOf(':', _readerPositionPrefix.length);
    if (separatorIndex <= _readerPositionPrefix.length) {
      continue;
    }
    final rawSegment = key.substring(
      _readerPositionPrefix.length,
      separatorIndex,
    );
    final parsedId = int.tryParse(rawSegment);
    if (parsedId == null || parsedId.toString() != rawSegment) {
      continue;
    }
    keysByComicId.putIfAbsent(parsedId, () => <String>[]).add(key);
  }
  return keysByComicId;
}

int _normalizeRank(int rank) => rank < 0 ? 0 : rank;

int _toInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return 0;
}

Future<T> _runHistoryWrite<T>(
  Future<T> Function(Database database) action, {
  bool notify = true,
}) async {
  final database = registerStorageWrite(db);
  final previous = _historyWriteLock;
  final current = Completer<void>();
  final currentFuture = current.future;
  _historyWriteLock = currentFuture;

  try {
    if (previous != null) {
      await previous;
    }
    if (!database.isOpen) {
      throw StateError('Storage database was closed before write completed.');
    }
    final result = await action(database);
    if (identical(_historyWriteLock, currentFuture)) {
      _historyWriteLock = null;
    }
    if (!current.isCompleted) {
      current.complete();
    }
    if (notify) {
      _historyChangedController.add(null);
      notifyCloudSyncHistoryCommitted();
    }
    return result;
  } finally {
    finishStorageWrite(database);
    if (identical(_historyWriteLock, currentFuture)) {
      _historyWriteLock = null;
    }
    if (!current.isCompleted) {
      current.complete();
    }
  }
}

/// Immutable local page bookmark stored in `reader_bookmarks`, independent of
/// `view_log.last_page`.
class ReaderBookmark {
  final int comicId;
  final int pageIndex;
  final int createdAt;
  final String note;

  const ReaderBookmark({
    required this.comicId,
    required this.pageIndex,
    required this.createdAt,
    this.note = '',
  });
}

Future<void>? _bookmarkWriteLock;
final StreamController<int> _readerBookmarksChangedController =
    StreamController<int>.broadcast();

/// Broadcast stream emitting the affected `comicId` after any local mutation
/// to `reader_bookmarks` commits.
Stream<int> get readerBookmarkChanges =>
    _readerBookmarksChangedController.stream;

Future<T> _runBookmarkWrite<T>(
  int comicId,
  Future<T> Function(Database database) action,
) async {
  final database = registerStorageWrite(db);
  final previous = _bookmarkWriteLock;
  final current = Completer<void>();
  final currentFuture = current.future;
  _bookmarkWriteLock = currentFuture;

  try {
    if (previous != null) {
      await previous;
    }
    if (!database.isOpen) {
      throw StateError('Storage database was closed before write completed.');
    }
    final result = await action(database);
    if (identical(_bookmarkWriteLock, currentFuture)) {
      _bookmarkWriteLock = null;
    }
    if (!current.isCompleted) {
      current.complete();
    }
    _readerBookmarksChangedController.add(comicId);
    return result;
  } finally {
    finishStorageWrite(database);
    if (identical(_bookmarkWriteLock, currentFuture)) {
      _bookmarkWriteLock = null;
    }
    if (!current.isCompleted) {
      current.complete();
    }
  }
}

/// Loads all saved page bookmarks for [comicId] ordered by `page_index ASC`.
Future<List<ReaderBookmark>> loadReaderBookmarks(int comicId) async {
  final database = db;
  final rows = await database.query(
    readerBookmarksTable,
    columns: const <String>['comic_id', 'page_index', 'created_at', 'note'],
    where: 'comic_id = ?',
    whereArgs: <Object?>[comicId],
    orderBy: 'page_index ASC',
  );
  return rows
      .map(
        (row) => ReaderBookmark(
          comicId: _toInt(row['comic_id']),
          pageIndex: _normalizeRank(_toInt(row['page_index'])),
          createdAt: _toInt(row['created_at']),
          note: row['note'] as String? ?? '',
        ),
      )
      .toList(growable: false);
}

/// Returns whether `(comicId, pageIndex)` is currently bookmarked.
Future<bool> isPageBookmarked(int comicId, int pageIndex) async {
  final database = db;
  final normalizedPage = _normalizeRank(pageIndex);
  final rows = await database.query(
    readerBookmarksTable,
    columns: const <String>['page_index'],
    where: 'comic_id = ? AND page_index = ?',
    whereArgs: <Object?>[comicId, normalizedPage],
    limit: 1,
  );
  return rows.isNotEmpty;
}

/// Toggles the page bookmark at `(comicId, pageIndex)` without touching
/// `view_log.last_page`. Returns `true` if added, `false` if removed.
Future<bool> toggleReaderBookmark(
  int comicId,
  int pageIndex, {
  String note = '',
}) async {
  final normalizedPage = _normalizeRank(pageIndex);
  final trimmedNote = note.trim();
  return _runBookmarkWrite<bool>(comicId, (database) async {
    return database.transaction<bool>((txn) async {
      final deleted = await txn.delete(
        readerBookmarksTable,
        where: 'comic_id = ? AND page_index = ?',
        whereArgs: <Object?>[comicId, normalizedPage],
      );
      if (deleted > 0) {
        return false;
      }
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      await txn.insert(readerBookmarksTable, <String, Object?>{
        'comic_id': comicId,
        'page_index': normalizedPage,
        'created_at': nowMs,
        'note': trimmedNote,
      });
      return true;
    });
  });
}

/// Saves or updates the optional note for `(comicId, pageIndex)` without
/// touching `view_log.last_page`.
Future<void> saveReaderBookmarkNote(
  int comicId,
  int pageIndex,
  String note,
) async {
  final normalizedPage = _normalizeRank(pageIndex);
  final trimmedNote = note.trim();
  await _runBookmarkWrite<void>(comicId, (database) async {
    await database.transaction((txn) async {
      final updated = await txn.update(
        readerBookmarksTable,
        <String, Object?>{'note': trimmedNote},
        where: 'comic_id = ? AND page_index = ?',
        whereArgs: <Object?>[comicId, normalizedPage],
      );
      if (updated == 0) {
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        await txn.insert(readerBookmarksTable, <String, Object?>{
          'comic_id': comicId,
          'page_index': normalizedPage,
          'created_at': nowMs,
          'note': trimmedNote,
        });
      }
    });
  });
}

/// Deletes the bookmark at `(comicId, pageIndex)` without touching
/// `view_log.last_page`.
Future<void> deleteReaderBookmark(int comicId, int pageIndex) async {
  final normalizedPage = _normalizeRank(pageIndex);
  await _runBookmarkWrite<void>(comicId, (database) async {
    await database.delete(
      readerBookmarksTable,
      where: 'comic_id = ? AND page_index = ?',
      whereArgs: <Object?>[comicId, normalizedPage],
    );
  });
}
