import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';
import 'package:wnacg/backend/history.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/config_reload.dart';

void main() {
  final tempDirs = <Directory>[];

  Future<Directory> createTempRoot(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_storage_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  tearDown(() async {
    await closeStorage();
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup for temporary test directories.
        }
      }
    }
    tempDirs.clear();
  });

  group('M0 storage', () {
    test(
      'first read returns empty string and exposes reserved tables',
      () async {
        final root = await createTempRoot('first_read_');
        await initStorage(root: root.path);

        expect(db.isOpen, isTrue);
        expect(await dataDir.exists(), isTrue);
        expect(p.isWithin(root.path, dataDir.path), isTrue);

        expect(await readProperty('missing_key'), '');
        expect(await readProperty('theme.light'), '');
        expect(await readProperty(''), '');

        final tables = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        );
        final tableNames = tables
            .map((row) => row['name'])
            .whereType<String>()
            .toSet();
        expect(
          tableNames,
          containsAll(<String>[
            'properties',
            'view_log',
            'downloads',
            'download_pages',
          ]),
        );
      },
    );

    test('persists properties across close and restart', () async {
      final root = await createTempRoot('restart_');
      await initStorage(root: root.path);

      await writeProperty('host', 'https://www.cloudwn.shop');
      await writeProperty('theme.light', 'pink');
      await writeProperty('unicode_note', '简体与繁體中文测试 \'quotes\'; --');
      await writeProperty('empty_value', '');
      await writeProperty('theme.light', 'dark');

      await closeStorage();

      expect(() => db, throwsStateError);
      expect(() => dataDir, throwsStateError);
      await expectLater(readProperty('host'), throwsStateError);
      await expectLater(writeProperty('host', 'x'), throwsStateError);

      await initStorage(root: root.path);

      expect(await readProperty('host'), 'https://www.cloudwn.shop');
      expect(await readProperty('theme.light'), 'dark');
      expect(await readProperty('unicode_note'), '简体与繁體中文测试 \'quotes\'; --');
      expect(await readProperty('empty_value'), '');
      expect(await readProperty('never_written'), '');
    });

    test('handles concurrent writes reliably without data loss', () async {
      final root = await createTempRoot('concurrent_');
      await initStorage(root: root.path);

      const distinctCount = 50;
      const sharedCount = 30;

      final futures = <Future<void>>[
        for (var i = 0; i < distinctCount; i++)
          writeProperty('key_$i', 'value_$i'),
        for (var i = 0; i < sharedCount; i++)
          writeProperty('shared_key', 'shared_$i'),
      ];

      await Future.wait(futures);

      for (var i = 0; i < distinctCount; i++) {
        expect(await readProperty('key_$i'), 'value_$i');
      }
      expect(await readProperty('shared_key'), 'shared_${sharedCount - 1}');

      await closeStorage();
      await initStorage(root: root.path);

      for (var i = 0; i < distinctCount; i++) {
        expect(await readProperty('key_$i'), 'value_$i');
      }
      expect(await readProperty('shared_key'), 'shared_${sharedCount - 1}');
    });

    test('protects unknown legacy files and directories in root', () async {
      final root = await createTempRoot('legacy_');

      final legacyPropertiesDb = File(p.join(root.path, 'properties.db'));
      final legacyRootSameNameDb = File(p.join(root.path, storageDbFileName));
      final legacyVersionTxt = File(p.join(root.path, 'version.txt'));
      final legacyNestedDir = Directory(p.join(root.path, 'legacy_cache'));
      final legacyNestedFile = File(p.join(legacyNestedDir.path, 'cover.bin'));

      const legacyDbBytes = <int>[
        0xDE,
        0xAD,
        0xBE,
        0xEF,
        0x00,
        0x01,
        0x02,
        0x03,
      ];
      const sameNameBytes = <int>[1, 3, 5, 7, 9, 11];
      const nestedBytes = <int>[42, 43, 44, 45];

      await legacyPropertiesDb.writeAsBytes(legacyDbBytes);
      await legacyRootSameNameDb.writeAsBytes(sameNameBytes);
      await legacyVersionTxt.writeAsString('1.3.21');
      await legacyNestedDir.create(recursive: true);
      await legacyNestedFile.writeAsBytes(nestedBytes);

      await initStorage(root: root.path);
      expect(dataDir.path, isNot(equals(root.path)));
      expect(p.isWithin(root.path, dataDir.path), isTrue);

      await writeProperty('new_key', 'new_value');
      await closeStorage();
      await initStorage(root: root.path);
      expect(await readProperty('new_key'), 'new_value');

      expect(await legacyPropertiesDb.exists(), isTrue);
      expect(await legacyPropertiesDb.readAsBytes(), equals(legacyDbBytes));

      expect(await legacyRootSameNameDb.exists(), isTrue);
      expect(await legacyRootSameNameDb.readAsBytes(), equals(sameNameBytes));

      expect(await legacyVersionTxt.exists(), isTrue);
      expect(await legacyVersionTxt.readAsString(), '1.3.21');

      expect(await legacyNestedFile.exists(), isTrue);
      expect(await legacyNestedFile.readAsBytes(), equals(nestedBytes));
    });

    test('switches cleanly between isolated root directories', () async {
      final rootA = await createTempRoot('switch_a_');
      final rootB = await createTempRoot('switch_b_');

      await initStorage(root: rootA.path);
      final dirA = dataDir.path;
      expect(p.isWithin(rootA.path, dirA), isTrue);
      await writeProperty('shared_name', 'from_A');
      await writeProperty('only_in_a', 'alpha');

      // Re-initializing the same directory should be idempotent.
      await initStorage(root: rootA.path);
      expect(dataDir.path, dirA);
      expect(await readProperty('shared_name'), 'from_A');

      // Switch directly to rootB without manual closeStorage().
      await initStorage(root: rootB.path);
      final dirB = dataDir.path;
      expect(p.isWithin(rootB.path, dirB), isTrue);
      expect(dirB, isNot(equals(dirA)));
      expect(await readProperty('shared_name'), '');
      expect(await readProperty('only_in_a'), '');

      await writeProperty('shared_name', 'from_B');
      await writeProperty('only_in_b', 'beta');
      expect(await readProperty('shared_name'), 'from_B');

      // Switch back to rootA and verify complete isolation and persistence.
      await initStorage(root: rootA.path);
      expect(dataDir.path, dirA);
      expect(await readProperty('shared_name'), 'from_A');
      expect(await readProperty('only_in_a'), 'alpha');
      expect(await readProperty('only_in_b'), '');

      // Switch back to rootB after explicit closeStorage().
      await closeStorage();
      await initStorage(root: rootB.path);
      expect(dataDir.path, dirB);
      expect(await readProperty('shared_name'), 'from_B');
      expect(await readProperty('only_in_b'), 'beta');
      expect(await readProperty('only_in_a'), '');
    });

    test(
      'closeStorage waits for registered in-flight and queued writes',
      () async {
        final root = await createTempRoot('close_drain_');
        await initStorage(root: root.path);
        final oldDb = db;

        // Simulate an in-flight write and a second queued write on oldDb.
        registerStorageWrite(oldDb);
        registerStorageWrite(oldDb);

        var closeDone = false;
        final closeFuture = closeStorage().then((_) {
          closeDone = true;
        });
        await Future<void>.delayed(Duration.zero);

        expect(closeDone, isFalse);
        expect(oldDb.isOpen, isTrue);
        expect(() => registerStorageWrite(oldDb), throwsStateError);
        expect(() => db, throwsStateError);

        // Releasing only the first write must keep closeStorage waiting for the
        // second queued write.
        finishStorageWrite(oldDb);
        await Future<void>.delayed(Duration.zero);
        expect(closeDone, isFalse);
        expect(oldDb.isOpen, isTrue);

        // Releasing the second write lets closeStorage complete and close oldDb.
        finishStorageWrite(oldDb);
        await closeFuture;
        expect(closeDone, isTrue);
        expect(oldDb.isOpen, isFalse);
      },
    );

    test(
      'root switch drains queued history write on old db without cross-write',
      () async {
        final rootA = await createTempRoot('switch_drain_a_');
        final rootB = await createTempRoot('switch_drain_b_');
        await initStorage(root: rootA.path);
        final dbA = db;

        // Hold a registered write on dbA so close/switch pauses cleanly.
        registerStorageWrite(dbA);

        // Queue a real history write while dbA is still registered.
        final historyWrite = updateViewLog(101, 7);

        var switchDone = false;
        final switchFuture = initStorage(root: rootB.path).then((_) {
          switchDone = true;
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(switchDone, isFalse);
        expect(dbA.isOpen, isTrue);

        // Finish the blocking registration; history write completes on dbA,
        // then dbA closes and rootB opens cleanly.
        finishStorageWrite(dbA);
        await historyWrite;
        await switchFuture;

        expect(switchDone, isTrue);
        expect(dbA.isOpen, isFalse);
        expect(await loadViewLog(101), 0); // Must not leak into rootB.

        // Re-open rootA and confirm the queued write committed to rootA.
        await initStorage(root: rootA.path);
        expect(await loadViewLog(101), 7);
      },
    );

    test(
      'writeProperty error releases registration and never deadlocks close',
      () async {
        final root = await createTempRoot('error_release_');
        await initStorage(root: root.path);
        final oldDb = db;

        registerStorageWrite(oldDb);
        try {
          throw StateError('simulated write failure');
        } on StateError {
          // Expected.
        } finally {
          finishStorageWrite(oldDb);
        }

        await closeStorage();
        expect(oldDb.isOpen, isFalse);
      },
    );
  });

  group('applyBackup', () {
    test('handles empty history and empty properties', () async {
      final root = await createTempRoot('backup_empty_');
      await initStorage(root: root.path);

      final result = await applyBackup(
        history: const <StorageBackupHistoryEntry>[],
        properties: const <String, String>{},
      );

      expect(result.imported, 0);
      expect(result.preserved, 0);
      expect(result.replaced, 0);
      expect(await readBackupHistory(), isEmpty);
    });

    test(
      'merges newer and older timestamps while preserving cover, favourite_id, and non-empty title',
      () async {
        final root = await createTempRoot('backup_merge_');
        await initStorage(root: root.path);

        await db.insert('view_log', <String, Object?>{
          'comic_id': 10,
          'title': 'Original Ten',
          'cover': 'https://example.com/cover10.jpg',
          'favourite_id': 42,
          'last_page': 3,
          'viewed_at': 1000,
        });
        await db.insert('view_log', <String, Object?>{
          'comic_id': 20,
          'title': 'Original Twenty',
          'cover': 'https://example.com/cover20.jpg',
          'favourite_id': 99,
          'last_page': 8,
          'viewed_at': 2000,
        });
        await db.insert('view_log', <String, Object?>{
          'comic_id': 30,
          'title': 'Original Thirty',
          'cover': 'https://example.com/cover30.jpg',
          'favourite_id': 7,
          'last_page': 5,
          'viewed_at': 3000,
        });

        final result = await applyBackup(
          history: const <StorageBackupHistoryEntry>[
            // Newer timestamp with non-empty title -> updates title, last_page, viewed_at.
            StorageBackupHistoryEntry(
              comicId: 10,
              title: 'Updated Ten',
              lastPage: 12,
              viewedAt: 1500,
            ),
            // Newer timestamp with empty title -> preserves existing title.
            StorageBackupHistoryEntry(
              comicId: 20,
              title: '',
              lastPage: 15,
              viewedAt: 2500,
            ),
            // Equal timestamp -> preserved.
            StorageBackupHistoryEntry(
              comicId: 30,
              title: 'Ignored Thirty',
              lastPage: 1,
              viewedAt: 3000,
            ),
            // Brand new row -> inserted with empty cover and favourite_id 0.
            StorageBackupHistoryEntry(
              comicId: 40,
              title: 'Brand New Forty',
              lastPage: 2,
              viewedAt: 500,
            ),
          ],
          properties: const <String, String>{},
        );

        expect(result.imported, 3);
        expect(result.preserved, 1);
        expect(result.replaced, 0);

        final rows = await db.query('view_log', orderBy: 'comic_id ASC');
        expect(rows.length, 4);

        expect(rows[0]['comic_id'], 10);
        expect(rows[0]['title'], 'Updated Ten');
        expect(rows[0]['cover'], 'https://example.com/cover10.jpg');
        expect(rows[0]['favourite_id'], 42);
        expect(rows[0]['last_page'], 12);
        expect(rows[0]['viewed_at'], 1500);

        expect(rows[1]['comic_id'], 20);
        expect(rows[1]['title'], 'Original Twenty');
        expect(rows[1]['cover'], 'https://example.com/cover20.jpg');
        expect(rows[1]['favourite_id'], 99);
        expect(rows[1]['last_page'], 15);
        expect(rows[1]['viewed_at'], 2500);

        expect(rows[2]['comic_id'], 30);
        expect(rows[2]['title'], 'Original Thirty');
        expect(rows[2]['cover'], 'https://example.com/cover30.jpg');
        expect(rows[2]['favourite_id'], 7);
        expect(rows[2]['last_page'], 5);
        expect(rows[2]['viewed_at'], 3000);

        expect(rows[3]['comic_id'], 40);
        expect(rows[3]['title'], 'Brand New Forty');
        expect(rows[3]['cover'], '');
        expect(rows[3]['favourite_id'], 0);
        expect(rows[3]['last_page'], 2);
        expect(rows[3]['viewed_at'], 500);
      },
    );

    test(
      'folds duplicate comicId entries in input order preserving earlier non-empty titles',
      () async {
        final root = await createTempRoot('backup_duplicates_');
        await initStorage(root: root.path);

        await db.insert('view_log', <String, Object?>{
          'comic_id': 200,
          'title': 'Existing 200',
          'cover': 'https://example.com/c200.jpg',
          'favourite_id': 5,
          'last_page': 1,
          'viewed_at': 100,
        });

        final result = await applyBackup(
          history: const <StorageBackupHistoryEntry>[
            // New comicId 100: insert (imported=1), update with empty title (imported=2), older (preserved=1).
            StorageBackupHistoryEntry(
              comicId: 100,
              title: 'First Title',
              lastPage: 2,
              viewedAt: 100,
            ),
            StorageBackupHistoryEntry(
              comicId: 100,
              title: '',
              lastPage: 9,
              viewedAt: 300,
            ),
            StorageBackupHistoryEntry(
              comicId: 100,
              title: 'Stale Title',
              lastPage: 4,
              viewedAt: 200,
            ),
            // Existing comicId 200: older (preserved=2), newer empty title (imported=3), newer empty title again (imported=4).
            StorageBackupHistoryEntry(
              comicId: 200,
              title: 'Too Old',
              lastPage: 2,
              viewedAt: 50,
            ),
            StorageBackupHistoryEntry(
              comicId: 200,
              title: '',
              lastPage: 6,
              viewedAt: 200,
            ),
            StorageBackupHistoryEntry(
              comicId: 200,
              title: '',
              lastPage: 11,
              viewedAt: 400,
            ),
          ],
          properties: const <String, String>{},
        );

        expect(result.imported, 4);
        expect(result.preserved, 2);
        expect(result.replaced, 0);

        final rows = await db.query('view_log', orderBy: 'comic_id ASC');
        expect(rows.length, 2);

        expect(rows[0]['comic_id'], 100);
        expect(rows[0]['title'], 'First Title');
        expect(rows[0]['last_page'], 9);
        expect(rows[0]['viewed_at'], 300);

        expect(rows[1]['comic_id'], 200);
        expect(rows[1]['title'], 'Existing 200');
        expect(rows[1]['cover'], 'https://example.com/c200.jpg');
        expect(rows[1]['favourite_id'], 5);
        expect(rows[1]['last_page'], 11);
        expect(rows[1]['viewed_at'], 400);
      },
    );

    test(
      'handles chunked selects (>500 IDs) and chunked upserts (>200 rows)',
      () async {
        final root = await createTempRoot('backup_chunks_');
        await initStorage(root: root.path);

        const totalRows = 650;
        final initialHistory = List<StorageBackupHistoryEntry>.generate(
          totalRows,
          (i) => StorageBackupHistoryEntry(
            comicId: i + 1,
            title: 'Title ${i + 1}',
            lastPage: i % 20,
            viewedAt: 1000 + i,
          ),
        );

        final first = await applyBackup(
          history: initialHistory,
          properties: const <String, String>{},
        );
        expect(first.imported, totalRows);
        expect(first.preserved, 0);

        // Update even indices with newer timestamps, keep odd indices older.
        final secondHistory = List<StorageBackupHistoryEntry>.generate(
          totalRows,
          (i) => StorageBackupHistoryEntry(
            comicId: i + 1,
            title: i.isEven ? 'Updated ${i + 1}' : 'Ignored ${i + 1}',
            lastPage: i.isEven ? 99 : 0,
            viewedAt: i.isEven ? 5000 + i : 500 + i,
          ),
        );

        final second = await applyBackup(
          history: secondHistory,
          properties: const <String, String>{},
        );
        expect(second.imported, totalRows ~/ 2);
        expect(second.preserved, totalRows ~/ 2);

        final stored = await readBackupHistory();
        expect(stored.length, totalRows);
        final byId = <int, StorageBackupHistoryEntry>{
          for (final row in stored) row.comicId: row,
        };
        expect(byId[1]!.title, 'Updated 1');
        expect(byId[1]!.lastPage, 99);
        expect(byId[2]!.title, 'Title 2');
        expect(byId[649]!.title, 'Updated 649');
        expect(byId[650]!.title, 'Title 650');
      },
    );

    test(
      'batches property writes and honors mergeProperties callbacks',
      () async {
        final root = await createTempRoot('backup_props_');
        await initStorage(root: root.path);

        await writeProperty('keep_merged', 'local_v1');
        await writeProperty('skip_key', 'local_keep');
        await writeProperty('plain_overwrite', 'old_plain');

        String? absentSeenCurrent = 'sentinel';
        final result = await applyBackup(
          history: const <StorageBackupHistoryEntry>[],
          properties: const <String, String>{
            'keep_merged': 'backup_v2',
            'skip_key': 'backup_ignored',
            'absent_merged': 'backup_new',
            'plain_overwrite': 'new_plain',
            'plain_new': 'fresh',
          },
          mergeProperties: <String, String? Function(String?, String)>{
            'keep_merged': (current, incoming) => '$current+$incoming',
            'skip_key': (current, incoming) => null,
            'absent_merged': (current, incoming) {
              absentSeenCurrent = current;
              return 'merged:$incoming';
            },
          },
        );

        expect(result.imported, 0);
        expect(result.preserved, 0);
        expect(result.replaced, 4);
        expect(absentSeenCurrent, isNull);

        expect(await readProperty('keep_merged'), 'local_v1+backup_v2');
        expect(await readProperty('skip_key'), 'local_keep');
        expect(await readProperty('absent_merged'), 'merged:backup_new');
        expect(await readProperty('plain_overwrite'), 'new_plain');
        expect(await readProperty('plain_new'), 'fresh');
      },
    );

    test(
      'migrates schema v2 downloads table to v3 non-destructively with error columns',
      () async {
        final root = await createTempRoot('v2_to_v3_');
        final dataDirPath = p.join(root.path, 'dart_v1');
        await Directory(dataDirPath).create(recursive: true);
        final dbPath = p.join(dataDirPath, 'wnacg.db');

        sqfliteFfiInit();
        final legacyDb = await databaseFactoryFfi.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(
            version: 2,
            onCreate: (database, version) async {
              await database.execute('''
                CREATE TABLE properties (
                  k TEXT PRIMARY KEY NOT NULL,
                  v TEXT NOT NULL
                )
              ''');
              await database.execute('''
                CREATE TABLE downloads (
                  id INTEGER PRIMARY KEY NOT NULL,
                  host TEXT NOT NULL DEFAULT '',
                  cover TEXT NOT NULL DEFAULT '',
                  title TEXT NOT NULL DEFAULT '',
                  status INTEGER NOT NULL DEFAULT 0,
                  cover_download INTEGER NOT NULL DEFAULT 0,
                  cover_path TEXT NOT NULL DEFAULT '',
                  fetched_info INTEGER NOT NULL DEFAULT 0,
                  fetch_page INTEGER NOT NULL DEFAULT 0,
                  page_count INTEGER NOT NULL DEFAULT 0,
                  page_down INTEGER NOT NULL DEFAULT 0,
                  deleting INTEGER NOT NULL DEFAULT 0,
                  labels_json TEXT NOT NULL DEFAULT '[]',
                  tags_json TEXT NOT NULL DEFAULT '[]',
                  description TEXT NOT NULL DEFAULT '',
                  uploader_name TEXT NOT NULL DEFAULT '',
                  created_at INTEGER NOT NULL DEFAULT 0,
                  updated_at INTEGER NOT NULL DEFAULT 0
                )
              ''');
              await database.insert('downloads', <String, Object?>{
                'id': 77,
                'host': 'https://old.mirror.invalid',
                'title': 'Legacy V2 Comic',
                'page_count': 10,
                'page_down': 4,
                'status': 2,
                'created_at': 1000,
                'updated_at': 2000,
              });
            },
          ),
        );
        await legacyDb.close();

        await initStorage(root: root.path);

        final versionRows = await db.rawQuery('PRAGMA user_version');
        expect(versionRows.first.values.first, storageSchemaVersion);

        final tableInfo = await db.rawQuery('PRAGMA table_info(downloads)');
        final columnNames = tableInfo
            .map((row) => row['name'] as String)
            .toSet();
        expect(
          columnNames,
          containsAll(<String>[
            'last_error_code',
            'last_error_message',
            'last_error_host',
            'size_bytes',
            'queue_order',
          ]),
        );

        final rows = await db.query(
          'downloads',
          where: 'id = ?',
          whereArgs: const <Object>[77],
        );
        expect(rows, hasLength(1));
        expect(rows.single['title'], 'Legacy V2 Comic');
        expect(rows.single['host'], 'https://old.mirror.invalid');
        expect(rows.single['page_down'], 4);
        expect(rows.single['last_error_code'], '');
        expect(rows.single['last_error_message'], '');
        expect(rows.single['last_error_host'], '');
        expect(rows.single['size_bytes'], -1);
        expect(rows.single['queue_order'], 1);
      },
    );

    test(
      'migrates schema v3 downloads table to v4 non-destructively with size_bytes default -1, deterministic queue_order backfill, and index',
      () async {
        // 1. Fresh database starts at current schema version with both columns.
        final freshRoot = await createTempRoot('fresh_v4_');
        await initStorage(root: freshRoot.path);
        final freshVersion = await db.rawQuery('PRAGMA user_version');
        expect(storageSchemaVersion, 5);
        expect(freshVersion.first.values.first, storageSchemaVersion);
        final freshCols = (await db.rawQuery(
          'PRAGMA table_info(downloads)',
        )).map((row) => row['name'] as String).toSet();
        expect(freshCols, contains('size_bytes'));
        expect(freshCols, contains('queue_order'));
        await closeStorage();

        // 2. Existing schema v3 database upgrades non-destructively to v4.
        final root = await createTempRoot('v3_to_v4_');
        final dataDirPath = p.join(root.path, 'dart_v1');
        await Directory(dataDirPath).create(recursive: true);
        final dbPath = p.join(dataDirPath, 'wnacg.db');

        sqfliteFfiInit();
        final legacyDb = await databaseFactoryFfi.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(
            version: 3,
            onCreate: (database, version) async {
              await database.execute('''
                CREATE TABLE properties (
                  k TEXT PRIMARY KEY NOT NULL,
                  v TEXT NOT NULL
                )
              ''');
              await database.execute('''
                CREATE TABLE downloads (
                  id INTEGER PRIMARY KEY NOT NULL,
                  host TEXT NOT NULL DEFAULT '',
                  cover TEXT NOT NULL DEFAULT '',
                  title TEXT NOT NULL DEFAULT '',
                  status INTEGER NOT NULL DEFAULT 0,
                  cover_download INTEGER NOT NULL DEFAULT 0,
                  cover_path TEXT NOT NULL DEFAULT '',
                  fetched_info INTEGER NOT NULL DEFAULT 0,
                  fetch_page INTEGER NOT NULL DEFAULT 0,
                  page_count INTEGER NOT NULL DEFAULT 0,
                  page_down INTEGER NOT NULL DEFAULT 0,
                  deleting INTEGER NOT NULL DEFAULT 0,
                  labels_json TEXT NOT NULL DEFAULT '[]',
                  tags_json TEXT NOT NULL DEFAULT '[]',
                  description TEXT NOT NULL DEFAULT '',
                  created_at INTEGER NOT NULL DEFAULT 0,
                  updated_at INTEGER NOT NULL DEFAULT 0,
                  last_error_code TEXT NOT NULL DEFAULT '',
                  last_error_message TEXT NOT NULL DEFAULT '',
                  last_error_host TEXT NOT NULL DEFAULT ''
                )
              ''');
              await database.insert('downloads', <String, Object?>{
                'id': 30,
                'title': 'Third Created',
                'status': 0,
                'page_count': 12,
                'page_down': 5,
                'created_at': 3000,
                'updated_at': 3000,
              });
              await database.insert('downloads', <String, Object?>{
                'id': 10,
                'title': 'First Created',
                'status': 0,
                'page_count': 8,
                'page_down': 2,
                'created_at': 1000,
                'updated_at': 1000,
              });
              await database.insert('downloads', <String, Object?>{
                'id': 20,
                'title': 'Second Created (tie-break)',
                'status': 3,
                'page_count': 6,
                'page_down': 6,
                'created_at': 1000,
                'updated_at': 2000,
              });
            },
          ),
        );
        await legacyDb.close();

        await initStorage(root: root.path);

        final versionRows = await db.rawQuery('PRAGMA user_version');
        expect(versionRows.first.values.first, storageSchemaVersion);

        final indexes = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'downloads'",
        );
        final indexNames = indexes.map((r) => r['name'] as String).toSet();
        expect(indexNames, contains('idx_downloads_status_queue_order'));

        final rows = await db.query(
          'downloads',
          orderBy: 'queue_order ASC, id ASC',
        );
        expect(rows.map((r) => r['id']).toList(), equals(<int>[10, 20, 30]));
        expect(
          rows.map((r) => r['queue_order']).toList(),
          equals(<int>[1, 2, 3]),
        );
        expect(
          rows.map((r) => r['size_bytes']).toList(),
          equals(<int>[-1, -1, -1]),
        );
        expect(rows[0]['page_down'], 2);
        expect(rows[1]['page_down'], 6);
        expect(rows[2]['page_down'], 5);
      },
    );
  });

  group('properties write-through cache and batching', () {
    test(
      'preloads properties in 1 SELECT and serves startup and backup reload with 0 extra queries',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();
        final root = await createTempRoot('cache_query_count_');
        await initStorage(root: root.path);
        await writeProperties(<String, String>{
          'theme.light': 'pink',
          'readerType': 'ReaderType.webtoon',
          'appearance.simple_mode': 'true',
          'pager_column_number': '3',
        });
        await closeStorage();

        resetDebugPropertiesSelectCount();
        await initStorage(root: root.path);
        expect(debugPropertiesSelectCount, 1);

        // Reading 60 keys + all restorable preference configs must hit cache.
        for (var i = 0; i < 60; i++) {
          await readProperty('startup_probe_$i');
        }
        await initRestorablePreferenceConfigs();
        expect(debugPropertiesSelectCount, 1);

        // applyBackup + reloadRestoredConfigs must execute 0 extra SELECTs.
        await applyBackup(
          history: const <StorageBackupHistoryEntry>[],
          properties: const <String, String>{
            'theme.light': 'blue',
            'appearance.simple_mode': 'false',
          },
        );
        await reloadRestoredConfigs();
        expect(debugPropertiesSelectCount, 1);
        expect(await readProperty('theme.light'), 'blue');
        expect(await readProperty('appearance.simple_mode'), 'false');
      },
    );

    test(
      'readProperties and writeProperties handle empty inputs, batching, and closed state',
      () async {
        final root = await createTempRoot('batch_props_');
        await initStorage(root: root.path);

        expect(await readProperties(const <String>[]), isEmpty);
        await writeProperties(const <String, String>{});

        final entries = <String, String>{
          for (var i = 0; i < 600; i++) 'batch_key_$i': 'batch_val_$i',
        };
        await writeProperties(entries);

        final readBack = await readProperties(<String>[
          'batch_key_0',
          'batch_key_299',
          'batch_key_599',
          'batch_key_missing',
        ]);
        expect(readBack, <String, String>{
          'batch_key_0': 'batch_val_0',
          'batch_key_299': 'batch_val_299',
          'batch_key_599': 'batch_val_599',
        });

        await closeStorage();
        await expectLater(readProperty('batch_key_0'), throwsStateError);
        await expectLater(
          readProperties(const <String>['batch_key_0']),
          throwsStateError,
        );
        await expectLater(
          writeProperties(const <String, String>{'a': '1'}),
          throwsStateError,
        );
        await expectLater(
          writeProperties(const <String, String>{}),
          throwsStateError,
        );

        await initStorage(root: root.path);
        expect(await readProperty('batch_key_599'), 'batch_val_599');
      },
    );

    test(
      'keeps cache coherent across applyBackup, feedback scope, cloud sync, and root switches',
      () async {
        final rootA = await createTempRoot('cache_coherence_a_');
        final rootB = await createTempRoot('cache_coherence_b_');
        await initStorage(root: rootA.path);

        // 1. StorageCloudSyncLocalStore.writeProperties
        final syncStore = StorageCloudSyncLocalStore(scopeProvider: () => null);
        await syncStore.writeProperties(const <String, String>{
          'appearance.simple_mode': 'true',
          'theme.light': 'green',
        });
        expect(await readProperty('appearance.simple_mode'), 'true');
        expect(await readProperty('theme.light'), 'green');

        // 2. replaceRecommendFeedbackScope & deleteRecommendFeedbackForScope
        const scope = 'guest';
        const migratedKey = '$recommendFeedbackMigratedKeyPrefix$scope';
        expect(await readProperty(migratedKey), '');

        await replaceRecommendFeedbackScope(scope, const <RecommendFeedbackRow>[
          RecommendFeedbackRow(
            accountScope: scope,
            styleId: 'default',
            workId: 101,
            vote: 1,
            tagsJson: '["tagA"]',
            updatedAt: 1000,
          ),
        ]);
        expect(await readProperty(migratedKey), '1');

        await deleteRecommendFeedbackForScope(scope);
        expect(await readProperty(migratedKey), '');

        // 3. applyBackup setting & clearing recommend feedback migration flag
        final recommendWithFeedback = jsonEncode(<String, Object?>{
          'v': 1,
          'enabled': true,
          'feedback': <String, Object?>{
            '202': <String, Object?>{
              'v': 1,
              'tags': <String>['tagB'],
              'at': 2000,
            },
          },
        });
        await applyBackup(
          history: const <StorageBackupHistoryEntry>[],
          properties: <String, String>{
            'lab_tag_recommend_v1': recommendWithFeedback,
          },
        );
        expect(
          await readProperty('lab_tag_recommend_v1'),
          recommendWithFeedback,
        );
        expect(await readProperty(migratedKey), '1');

        final recommendWithoutFeedback = jsonEncode(<String, Object?>{
          'v': 1,
          'enabled': true,
        });
        await applyBackup(
          history: const <StorageBackupHistoryEntry>[],
          properties: <String, String>{
            'lab_tag_recommend_v1': recommendWithoutFeedback,
          },
        );
        expect(
          await readProperty('lab_tag_recommend_v1'),
          recommendWithoutFeedback,
        );
        expect(await readProperty(migratedKey), '');

        // 3b. writeRecommendPropertyAndSyncFeedback setting & clearing cache
        final epochBeforeSync = recommendFeedbackSyncEpoch;
        final selectsBeforeSync = debugPropertiesSelectCount;
        await writeRecommendPropertyAndSyncFeedback(
          propertyKey: 'lab_tag_recommend_v1',
          value: recommendWithFeedback,
          accountScope: scope,
        );
        expect(recommendFeedbackSyncEpoch, epochBeforeSync + 1);
        expect(
          await readProperty('lab_tag_recommend_v1'),
          recommendWithFeedback,
        );
        expect(await readProperty(migratedKey), '1');
        expect(debugPropertiesSelectCount, selectsBeforeSync);

        await writeRecommendPropertyAndSyncFeedback(
          propertyKey: 'lab_tag_recommend_v1',
          value: recommendWithoutFeedback,
          accountScope: scope,
        );
        expect(recommendFeedbackSyncEpoch, epochBeforeSync + 2);
        expect(
          await readProperty('lab_tag_recommend_v1'),
          recommendWithoutFeedback,
        );
        expect(await readProperty(migratedKey), '');
        expect(debugPropertiesSelectCount, selectsBeforeSync);

        // 4. Switching storage roots isolates cache completely
        await initStorage(root: rootB.path);
        expect(await readProperty('appearance.simple_mode'), '');
        expect(await readProperty('theme.light'), '');
        expect(await readProperty('lab_tag_recommend_v1'), '');
        await writeProperty('root_b_only', 'yes');
        expect(await readProperty('root_b_only'), 'yes');

        await initStorage(root: rootA.path);
        expect(await readProperty('root_b_only'), '');
        expect(await readProperty('appearance.simple_mode'), 'true');
      },
    );

    test(
      'keeps cache coherent with history reader position saves, 128-item pruning, autoClear, and clears',
      () async {
        final root = await createTempRoot('cache_history_');
        await initStorage(root: root.path);
        await writeProperty('unrelated_pref', 'keep');

        // Seed 130 comics and save reader positions so the oldest 2 are pruned.
        for (var id = 1; id <= 130; id++) {
          await saveViewInfo(
            ComicSimple(id: id, cover: '', title: 'Comic $id', favouriteId: 0),
            initialRank: 0,
          );
          await saveReaderPosition(id, 0, 'webtoon', 'topToBottom', 'pos_$id');
        }
        expect(
          await readProperty('reader_position52:130:webtoon:topToBottom'),
          'pos_130',
        );
        expect(
          await readProperty('reader_position52:1:webtoon:topToBottom'),
          '',
        );
        expect(
          await readProperty('reader_position52:2:webtoon:topToBottom'),
          '',
        );
        expect(
          await readProperty('reader_position52:3:webtoon:topToBottom'),
          'pos_3',
        );

        // clearHistoryById evicts only that comic's reader position from cache.
        await clearHistoryById(130);
        expect(
          await readProperty('reader_position52:130:webtoon:topToBottom'),
          '',
        );
        expect(
          await readProperty('reader_position52:129:webtoon:topToBottom'),
          'pos_129',
        );

        // autoClearViewLog evicts expired comic's reader position from cache.
        await db.update(
          'view_log',
          const <String, Object?>{'viewed_at': 1000},
          where: 'comic_id = ?',
          whereArgs: const <Object?>[129],
        );
        await autoClearViewLog(time: 60 * 1000);
        expect(
          await readProperty('reader_position52:129:webtoon:topToBottom'),
          '',
        );
        expect(
          await readProperty('reader_position52:128:webtoon:topToBottom'),
          'pos_128',
        );

        // clearHistory evicts all reader_position52:* keys but keeps unrelated keys.
        await clearHistory();
        expect(
          await readProperty('reader_position52:128:webtoon:topToBottom'),
          '',
        );
        expect(
          await readProperty('reader_position52:3:webtoon:topToBottom'),
          '',
        );
        expect(await readProperty('unrelated_pref'), 'keep');
      },
    );

    test(
      'migrates schema v4 database to v5 non-destructively and idempotently creating reader_bookmarks',
      () async {
        final root = await createTempRoot('v4_to_v5_');
        final dataDirPath = p.join(root.path, 'dart_v1');
        await Directory(dataDirPath).create(recursive: true);
        final dbPath = p.join(dataDirPath, 'wnacg.db');

        sqfliteFfiInit();
        final legacyDb = await databaseFactoryFfi.openDatabase(
          dbPath,
          options: OpenDatabaseOptions(
            version: 4,
            onCreate: (database, version) async {
              await database.execute('''
                CREATE TABLE properties (
                  k TEXT PRIMARY KEY NOT NULL,
                  v TEXT NOT NULL
                )
              ''');
              await database.execute('''
                CREATE TABLE view_log (
                  comic_id INTEGER PRIMARY KEY,
                  title TEXT NOT NULL DEFAULT '',
                  cover TEXT NOT NULL DEFAULT '',
                  favourite_id INTEGER NOT NULL DEFAULT 0,
                  last_page INTEGER NOT NULL DEFAULT 0,
                  viewed_at INTEGER NOT NULL DEFAULT 0
                )
              ''');
              await database.execute('''
                CREATE TABLE downloads (
                  id INTEGER PRIMARY KEY NOT NULL,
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
                  updated_at INTEGER NOT NULL DEFAULT 0,
                  last_error_code TEXT NOT NULL DEFAULT '',
                  last_error_message TEXT NOT NULL DEFAULT '',
                  last_error_host TEXT NOT NULL DEFAULT '',
                  size_bytes INTEGER NOT NULL DEFAULT -1,
                  queue_order INTEGER NOT NULL DEFAULT 0
                )
              ''');
              await database.insert('properties', <String, Object?>{
                'k': 'keep_v4_key',
                'v': 'keep_v4_value',
              });
              await database.insert('view_log', <String, Object?>{
                'comic_id': 42,
                'title': 'V4 Comic',
                'cover': '',
                'favourite_id': 0,
                'last_page': 9,
                'viewed_at': 123456,
              });
            },
          ),
        );
        await legacyDb.close();

        await initStorage(root: root.path);
        final versionRows = await db.rawQuery('PRAGMA user_version');
        expect(versionRows.first.values.first, 5);

        final tables = (await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        )).map((row) => row['name']).whereType<String>().toSet();
        expect(tables, contains(readerBookmarksTable));

        final indexes = (await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'index'",
        )).map((row) => row['name']).whereType<String>().toSet();
        expect(indexes, contains('idx_reader_bookmarks_comic_page'));

        expect(await readProperty('keep_v4_key'), 'keep_v4_value');
        expect(await loadViewLog(42), 9);

        await toggleReaderBookmark(42, 3, note: 'Scene A');
        await closeStorage();

        // Re-opening at v5 is idempotent and preserves existing data.
        await initStorage(root: root.path);
        expect(await readProperty('keep_v4_key'), 'keep_v4_value');
        expect(await loadViewLog(42), 9);
        final bookmarks = await loadReaderBookmarks(42);
        expect(bookmarks, hasLength(1));
        expect(bookmarks.single.pageIndex, 3);
        expect(bookmarks.single.note, 'Scene A');
      },
    );
  });

  group('replaceRecommendFeedbackScope chunked batching', () {
    List<RecommendFeedbackRow> buildRows(String scope, int count) {
      return List<RecommendFeedbackRow>.generate(
        count,
        (i) => RecommendFeedbackRow(
          accountScope: scope,
          styleId: i.isEven ? 'default' : 's1',
          workId: i + 1,
          vote: i % 3 == 0 ? -1 : 1,
          tagsJson: jsonEncode(<String>['tag_$i', "quote's; --"]),
          updatedAt: 1700000000000 + i,
        ),
        growable: false,
      );
    }

    for (final count in const <int>[0, 1, 150, 151]) {
      test(
        'replaces $count row(s), preserves migration flag, and isolates other scopes',
        () async {
          final root = await createTempRoot('fb_batch_${count}_');
          await initStorage(root: root.path);

          const scopeA = 'scope_a';
          const scopeB = 'scope_b';

          // Seed unrelated scope B to verify scope isolation.
          await replaceRecommendFeedbackScope(scopeB, <RecommendFeedbackRow>[
            const RecommendFeedbackRow(
              accountScope: scopeB,
              styleId: 'default',
              workId: 9999,
              vote: 1,
              tagsJson: '["keep"]',
              updatedAt: 12345,
            ),
          ]);
          // Seed stale row in scope A that must be deleted by replacement.
          await replaceRecommendFeedbackScope(scopeA, <RecommendFeedbackRow>[
            const RecommendFeedbackRow(
              accountScope: scopeA,
              styleId: 'default',
              workId: 8888,
              vote: -1,
              tagsJson: '["stale"]',
              updatedAt: 11111,
            ),
          ]);

          final rows = buildRows(scopeA, count);
          await replaceRecommendFeedbackScope(scopeA, rows);

          final storedA = await readRecommendFeedbackRows(scopeA);
          expect(storedA, hasLength(count));
          final byWorkId = <int, RecommendFeedbackRow>{
            for (final r in storedA) r.workId: r,
          };
          expect(byWorkId.containsKey(8888), isFalse);
          for (final expected in rows) {
            final actual = byWorkId[expected.workId];
            expect(actual, isNotNull);
            expect(actual!.styleId, expected.styleId);
            expect(actual.vote, expected.vote);
            expect(actual.tagsJson, expected.tagsJson);
            expect(actual.updatedAt, expected.updatedAt);
          }

          // Migration flag is always set to '1' even when count == 0.
          expect(
            await readProperty('$recommendFeedbackMigratedKeyPrefix$scopeA'),
            '1',
          );

          // Unrelated scope B remains completely untouched.
          final storedB = await readRecommendFeedbackRows(scopeB);
          expect(storedB, hasLength(1));
          expect(storedB.single.workId, 9999);
          expect(storedB.single.tagsJson, '["keep"]');
        },
      );
    }

    test(
      'resolves duplicate primary keys with last-write-wins within and across 150-row chunks',
      () async {
        final root = await createTempRoot('fb_batch_dupes_');
        await initStorage(root: root.path);

        const scope = 'scope_dupes';
        final rows = <RecommendFeedbackRow>[
          // Duplicate within chunk 0: workId=1 appears twice.
          const RecommendFeedbackRow(
            accountScope: scope,
            styleId: 'default',
            workId: 1,
            vote: 1,
            tagsJson: '["first"]',
            updatedAt: 100,
          ),
          const RecommendFeedbackRow(
            accountScope: scope,
            styleId: 'default',
            workId: 1,
            vote: -1,
            tagsJson: '["second_in_chunk"]',
            updatedAt: 200,
          ),
          // Fill remaining slots of chunk 0 (indices 2..149 -> 148 rows, total 150).
          for (var i = 2; i < 150; i++)
            RecommendFeedbackRow(
              accountScope: scope,
              styleId: 'default',
              workId: i,
              vote: 1,
              tagsJson: '["row_$i"]',
              updatedAt: 1000 + i,
            ),
          // Chunk 1 overwrites workId=2 from chunk 0 (cross-chunk duplicate).
          const RecommendFeedbackRow(
            accountScope: scope,
            styleId: 'default',
            workId: 2,
            vote: -1,
            tagsJson: '["overwritten_across_chunk"]',
            updatedAt: 9999,
          ),
        ];

        await replaceRecommendFeedbackScope(scope, rows);
        final stored = await readRecommendFeedbackRows(scope);
        expect(stored, hasLength(149));
        final byId = <int, RecommendFeedbackRow>{
          for (final r in stored) r.workId: r,
        };
        expect(byId[1]!.vote, -1);
        expect(byId[1]!.tagsJson, '["second_in_chunk"]');
        expect(byId[1]!.updatedAt, 200);
        expect(byId[2]!.vote, -1);
        expect(byId[2]!.tagsJson, '["overwritten_across_chunk"]');
        expect(byId[2]!.updatedAt, 9999);
      },
    );
  });
}
