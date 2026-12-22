import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;

/// Current SQLite schema version for the pure-Dart storage layer.
const int storageSchemaVersion = 1;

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
Directory? _dataDir;
String? _activeDataDirPath;
bool _ffiInitialized = false;

Future<void>? _lifecycleLock;
Future<void>? _writeLock;
final Map<Database, _PendingDbWrites> _pendingDbWrites =
    Map<Database, _PendingDbWrites>.identity();
final Set<Database> _closingDatabases = Set<Database>.identity();

class _PendingDbWrites {
  int count = 0;
  Completer<void>? drained;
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
  return _runLifecycle(() async {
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

    _db = openedDb;
    _dataDir = targetDir;
    _activeDataDirPath = versionedPath;
  });
}

/// Reads a string property for [key], returning an empty string when absent.
Future<String> readProperty(String key) async {
  final database = db;
  final rows = await database.query(
    _propertiesTable,
    columns: const ['v'],
    where: 'k = ?',
    whereArgs: [key],
    limit: 1,
  );
  if (rows.isEmpty) {
    return '';
  }
  final value = rows.first['v'];
  return value is String ? value : '';
}

/// Persists [value] under [key] in the local `properties` table.
///
/// Concurrent calls are serialized to avoid SQLite write-lock contention.
Future<void> writeProperty(String key, String value) async {
  final database = registerStorageWrite(db);
  try {
    await _runWrite(() async {
      if (!database.isOpen) {
        throw StateError('Storage database was closed before write completed.');
      }
      await database.insert(
        _propertiesTable,
        <String, Object?>{'k': key, 'v': value},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  } finally {
    finishStorageWrite(database);
  }
}

/// Reads only the requested properties for the local backup allowlist.
Future<Map<String, String>> readBackupProperties(Set<String> keys) async {
  if (keys.isEmpty) {
    return <String, String>{};
  }
  final rows = await db.query(
    _propertiesTable,
    columns: const <String>['k', 'v'],
    where: 'k IN (${List<String>.filled(keys.length, '?').join(',')})',
    whereArgs: keys.toList(growable: false),
  );
  return <String, String>{
    for (final row in rows)
      if (row['k'] is String && row['v'] is String)
        row['k'] as String: row['v'] as String,
  };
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

/// Applies a validated backup atomically. Existing history wins when it is
/// newer; properties are deliberately scoped to the caller's explicit list.
Future<({int imported, int preserved, int replaced})> applyBackup({
  required List<StorageBackupHistoryEntry> history,
  required Map<String, String> properties,
  Map<String, String? Function(String?, String)> mergeProperties =
      const <String, String? Function(String?, String)>{},
}) async {
  final database = registerStorageWrite(db);
  try {
    return await _runWrite(() async {
      if (!database.isOpen) {
        throw StateError('Storage database was closed before restore completed.');
      }
      return database.transaction((txn) async {
      var imported = 0;
      var preserved = 0;
      var replaced = 0;
      for (final item in history) {
        final rows = await txn.query(
          _viewLogTable,
          columns: const <String>['viewed_at'],
          where: 'comic_id = ?',
          whereArgs: <Object?>[item.comicId],
          limit: 1,
        );
        if (rows.isEmpty) {
          await txn.insert(_viewLogTable, <String, Object?>{
            'comic_id': item.comicId,
            'title': item.title,
            'cover': '',
            'favourite_id': 0,
            'last_page': item.lastPage,
            'viewed_at': item.viewedAt,
          });
          imported++;
          continue;
        }
        final currentViewed = _backupInt(rows.first['viewed_at']);
        if (item.viewedAt > currentViewed) {
          await txn.update(
            _viewLogTable,
            <String, Object?>{
              if (item.title.isNotEmpty) 'title': item.title,
              'last_page': item.lastPage,
              'viewed_at': item.viewedAt,
            },
            where: 'comic_id = ?',
            whereArgs: <Object?>[item.comicId],
          );
          imported++;
        } else {
          preserved++;
        }
      }
      for (final entry in properties.entries) {
        var value = entry.value;
        final mergeProperty = mergeProperties[entry.key];
        if (mergeProperty != null) {
          final rows = await txn.query(
            _propertiesTable,
            columns: const <String>['v'],
            where: 'k = ?',
            whereArgs: <Object?>[entry.key],
            limit: 1,
          );
          final current = rows.isEmpty || rows.first['v'] is! String
              ? null
              : rows.first['v'] as String;
          final merged = mergeProperty(current, value);
          if (merged == null) continue;
          value = merged;
        }
        await txn.insert(
          _propertiesTable,
          <String, Object?>{'k': entry.key, 'v': value},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        replaced++;
      }
      return (
        imported: imported,
        preserved: preserved,
        replaced: replaced,
      );
    });
  });
  } finally {
    finishStorageWrite(database);
  }
}

int _backupInt(Object? value) => value is int && value >= 0 ? value : 0;

/// Closes the active database connection and resets in-memory storage state.
///
/// Safe to call multiple times or when storage is not initialized.
Future<void> closeStorage() {
  return _runLifecycle(_closeUnlocked);
}

Future<void> _closeUnlocked() async {
  final closingDb = _db;
  if (closingDb != null) {
    _closingDatabases.add(closingDb);
  }
  _db = null;
  _dataDir = null;
  _activeDataDirPath = null;

  if (closingDb != null) {
    final tracker = _pendingDbWrites[closingDb];
    if (tracker != null && tracker.count > 0) {
      final drained = tracker.drained ??= Completer<void>();
      await drained.future;
    }
  }

  final pendingWrite = _writeLock;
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
      ),
    );
  }

  return openDatabase(
    dbPath,
    version: storageSchemaVersion,
    onConfigure: _onConfigure,
    onCreate: _onCreate,
    onUpgrade: _onUpgrade,
  );
}

Future<void> _onConfigure(Database database) async {
  await database.execute('PRAGMA foreign_keys = ON');
  try {
    await database.rawQuery('PRAGMA busy_timeout = 5000');
  } catch (_) {
    // Ignore if busy_timeout is unavailable on the current platform.
  }
  try {
    await database.rawQuery('PRAGMA journal_mode = WAL');
  } catch (_) {
    // Fall back to default journal mode if WAL cannot be enabled.
  }
}

Future<void> _onCreate(Database database, int version) async {
  await _createSchemaV1(database);
}

Future<void> _onUpgrade(
  Database database,
  int oldVersion,
  int newVersion,
) async {
  if (oldVersion < 1) {
    await _createSchemaV1(database);
  }
  // Future milestones (e.g., M2 image cache index, M4 download extensions)
  // should increment [storageSchemaVersion] and append incremental migration
  // steps here without mutating legacy data outside [dataDir].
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

Future<T> _runLifecycle<T>(Future<T> Function() action) async {
  final previous = _lifecycleLock;
  final current = Completer<void>();
  final currentFuture = current.future;
  _lifecycleLock = currentFuture;

  try {
    if (previous != null) {
      await previous;
    }
    return await action();
  } finally {
    if (identical(_lifecycleLock, currentFuture)) {
      _lifecycleLock = null;
    }
    current.complete();
  }
}

Future<T> _runWrite<T>(Future<T> Function() action) async {
  final previous = _writeLock;
  final current = Completer<void>();
  final currentFuture = current.future;
  _writeLock = currentFuture;

  try {
    if (previous != null) {
      await previous;
    }
    return await action();
  } finally {
    if (identical(_writeLock, currentFuture)) {
      _writeLock = null;
    }
    current.complete();
  }
}
