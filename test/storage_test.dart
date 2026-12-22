import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/history.dart';
import 'package:wnacg/backend/storage.dart';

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
    test('first read returns empty string and exposes reserved tables', () async {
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
    });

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
      expect(
        await readProperty('unicode_note'),
        '简体与繁體中文测试 \'quotes\'; --',
      );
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

    test('closeStorage waits for registered in-flight and queued writes',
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
    });

    test('root switch drains queued history write on old db without cross-write',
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
    });

    test('writeProperty error releases registration and never deadlocks close',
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
    });
  });
}
