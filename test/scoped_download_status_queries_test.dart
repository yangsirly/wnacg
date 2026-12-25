import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/methods.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];

  Directory createTempDirSync(String prefix) {
    final dir = Directory.systemTemp.createTempSync('wnacg_scoped_dl_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  Future<void> insertDownloadRow(
    int id, {
    required int status,
    int deleting = 0,
  }) {
    return db.insert('downloads', <String, Object?>{
      'id': id,
      'host': 'https://www.wnacg.buzz',
      'cover': 'https://img.example.test/$id.jpg',
      'title': 'Comic $id',
      'status': status,
      'cover_download': 1,
      'fetched_info': 1,
      'fetch_page': 1,
      'page_count': 12,
      'page_down': status == downloads.downloadStatusSuccess ? 12 : 3,
      'deleting': deleting,
      'cover_path': 'cover_$id.jpg',
      'created_at': 100000 + id,
      'updated_at': 100000 + id,
    });
  }

  setUp(() async {
    downloads.resetDownloadManagerConfig();
    final root = createTempDirSync('case_');
    await initStorage(root: root.path);
  });

  tearDown(() async {
    await downloads.stopDownloads();
    downloads.resetDownloadManagerConfig();
    await closeStorage();
    for (final dir in tempDirs) {
      if (dir.existsSync()) {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  test(
    'downloadStatusesByIds returns empty map immediately for empty input without querying SQLite',
    () async {
      await closeStorage();
      final result = await methods.downloadStatusesByIds(const <int>[]);
      expect(result, isEmpty);
      // Re-open storage so tearDown completes cleanly.
      final root = createTempDirSync('reopen_');
      await initStorage(root: root.path);
    },
  );

  test(
    'downloadStatusesByIds filters by requested IDs, excludes deleting rows, and deduplicates inputs',
    () async {
      await insertDownloadRow(10, status: downloads.downloadStatusSuccess);
      await insertDownloadRow(11, status: downloads.downloadStatusPending);
      await insertDownloadRow(12, status: downloads.downloadStatusPaused);
      await insertDownloadRow(13, status: downloads.downloadStatusFailed);
      await insertDownloadRow(
        14,
        status: downloads.downloadStatusSuccess,
        deleting: 1,
      );
      await insertDownloadRow(99, status: downloads.downloadStatusSuccess);

      final result = await methods.downloadStatusesByIds(const <int>[
        10,
        11,
        12,
        13,
        14,
        15,
        10,
        12,
      ]);

      expect(
        result,
        equals(<int, int>{
          10: downloads.downloadStatusSuccess,
          11: downloads.downloadStatusPending,
          12: downloads.downloadStatusPaused,
          13: downloads.downloadStatusFailed,
        }),
      );
      expect(result.containsKey(14), isFalse);
      expect(result.containsKey(15), isFalse);
      expect(result.containsKey(99), isFalse);
    },
  );

  test(
    'downloadStatusesByIds handles >500 IDs across multiple SQLite IN chunks',
    () async {
      const total = 1205;
      final batch = db.batch();
      for (var i = 1; i <= total; i++) {
        final status = i % 4; // 0=pending, 1=success, 2=failed, 3=paused
        final deleting = i % 50 == 0 ? 1 : 0;
        batch.insert('downloads', <String, Object?>{
          'id': i,
          'host': 'https://www.wnacg.buzz',
          'cover': '',
          'title': 'Chunk Comic $i',
          'status': status,
          'cover_download': 1,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 10,
          'page_down': 10,
          'deleting': deleting,
          'cover_path': '',
          'created_at': 1000 + i,
          'updated_at': 1000 + i,
        });
      }
      await batch.commit(noResult: true);

      final requested = List<int>.generate(total, (i) => i + 1);
      final statuses = await methods.downloadStatusesByIds(requested);

      final expectedDeletingCount = total ~/ 50;
      expect(statuses.length, total - expectedDeletingCount);
      expect(statuses[1], 1);
      expect(statuses[50], isNull);
      expect(statuses[501], 501 % 4);
      expect(statuses[1001], 1001 % 4);
      expect(statuses[1205], 1205 % 4);
    },
  );

  test(
    'benchmark: scoped downloadStatusesByIds and completedDownloadIds(ids:) outperform full downloads() scan on 2500 rows',
    () async {
      const totalRows = 2500;
      final batch = db.batch();
      for (var i = 1; i <= totalRows; i++) {
        batch.insert('downloads', <String, Object?>{
          'id': i,
          'host': 'https://www.wnacg.buzz',
          'cover': 'https://img.example.test/cover/$i.webp',
          'title': 'Large Library Comic Title #$i',
          'status': i % 4,
          'cover_download': 1,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 24,
          'page_down': i % 4 == downloads.downloadStatusSuccess ? 24 : 5,
          'deleting': 0,
          'cover_path': 'downloads/$i/cover.webp',
          'labels_json': '["tagA","tagB"]',
          'tags_json': '["漢化","同人誌"]',
          'description': 'Synthetic description for row $i',
          'created_at': 1000000 + i,
          'updated_at': 1000000 + i,
        });
      }
      await batch.commit(noResult: true);

      final sampleIds = List<int>.generate(20, (i) => 1200 + i);

      // Warm up once
      await methods.downloads();
      await methods.downloadStatusesByIds(sampleIds);
      await methods.completedDownloadIds(ids: sampleIds);

      const iterations = 10;

      final fullWatch = Stopwatch()..start();
      var fullCount = 0;
      for (var i = 0; i < iterations; i++) {
        final res = await methods.downloads();
        fullCount = res.downloads.length;
      }
      fullWatch.stop();

      final scopedStatusWatch = Stopwatch()..start();
      Map<int, int> scopedStatuses = const <int, int>{};
      for (var i = 0; i < iterations; i++) {
        scopedStatuses = await methods.downloadStatusesByIds(sampleIds);
      }
      scopedStatusWatch.stop();

      final scopedCompletedWatch = Stopwatch()..start();
      Set<int> scopedCompleted = const <int>{};
      for (var i = 0; i < iterations; i++) {
        scopedCompleted = await methods.completedDownloadIds(ids: sampleIds);
      }
      scopedCompletedWatch.stop();

      expect(fullCount, totalRows);
      expect(scopedStatuses.length, sampleIds.length);
      expect(
        scopedCompleted,
        equals(
          sampleIds
              .where((id) => id % 4 == downloads.downloadStatusSuccess)
              .toSet(),
        ),
      );
      expect(
        scopedStatusWatch.elapsedMicroseconds,
        lessThan(fullWatch.elapsedMicroseconds),
      );
      expect(
        scopedCompletedWatch.elapsedMicroseconds,
        lessThan(fullWatch.elapsedMicroseconds),
      );
    },
  );
}
