import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/downloads.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';

const String _host = 'https://perf.example.test';
const Duration _deadline = Duration(seconds: 15);

final List<int> _png1x1 = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
  '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

void main() {
  final tempDirs = <Directory>[];

  Future<Directory> createTempDir(String prefix) async {
    final dir = await Directory.systemTemp.createTemp(prefix);
    tempDirs.add(dir);
    return dir;
  }

  tearDown(() async {
    await stopDownloads().timeout(_deadline);
    resetDownloadManagerConfig();
    await closeStorage();
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  test(
    'D03 restore validates completed pages with bounded async stat and repairs missing/empty files',
    () async {
      final root = await createTempDir('wnacg_d03_');
      await initStorage(root: root.path);
      await setDownloadThread(count: 3);

      const comicId = 71001;
      const totalPages = 120;
      const seededDone = 100;
      const missingIndices = <int>{10, 40, 80};
      const emptyIndices = <int>{20, 60};

      final comicDirPath = p.join(dataDir.path, downloadsDirName, '$comicId');
      final pagesDir = Directory(p.join(comicDirPath, 'pages'));
      await pagesDir.create(recursive: true);

      await db.insert('downloads', <String, Object?>{
        'id': comicId,
        'host': _host,
        'cover': '',
        'title': 'Long Restore Comic',
        'status': downloadStatusPending,
        'cover_download': 0,
        'fetched_info': 1,
        'fetch_page': 1,
        'page_count': totalPages,
        'page_down': seededDone,
        'deleting': 0,
        'cover_path': '',
        'labels_json': '[]',
        'tags_json': '[]',
        'description': '',
        'created_at': 1000,
        'updated_at': 1000,
      });

      await db.transaction((txn) async {
        for (var i = 0; i < totalPages; i++) {
          final isDone = i < seededDone;
          final filePath = p.join(
            pagesDir.path,
            '${i.toString().padLeft(5, '0')}.png',
          );
          if (isDone) {
            if (emptyIndices.contains(i)) {
              await File(filePath).writeAsBytes(const <int>[], flush: true);
            } else if (!missingIndices.contains(i)) {
              await File(filePath).writeAsBytes(_png1x1, flush: true);
            }
          }
          await txn.insert('download_pages', <String, Object?>{
            'comic_id': comicId,
            'page_index': i,
            'width': isDone ? 1 : 0,
            'height': isDone ? 1 : 0,
            'format': isDone ? 'png' : '',
            'path': isDone ? filePath : '',
            'url': '$_host/$comicId/p$i.png',
            'caption': 'p$i',
            'status': isDone ? downloadStatusSuccess : downloadStatusPending,
          });
        }
      });

      final mockCache = File(p.join(root.path, 'mock_page.png'));
      await mockCache.writeAsBytes(_png1x1, flush: true);
      final requestedUrls = <String>[];

      configureDownloadManager(
        maxRetryAttempts: 1,
        retryBaseDelay: Duration.zero,
        dataSource: DownloadDataSource(
          fetchComicInfo: ({required host, required id}) async =>
              throw StateError('Info already fetched'),
          fetchComicPages: ({required host, required id}) async =>
              throw StateError('Pages already fetched'),
          cacheImage: ({required host, required url}) async {
            requestedUrls.add(url);
            return CacheImageResult(
              localPath: mockCache.path,
              width: 1,
              height: 1,
            );
          },
        ),
      );

      final outerZone = Zone.current;
      var statSyncCalls = 0;
      var statCalls = 0;
      var inFlightStats = 0;
      var peakInFlightStats = 0;

      await IOOverrides.runZoned(
        () async {
          await resumeDownloads().timeout(_deadline);
          await waitForDownloadsIdle().timeout(_deadline);
        },
        statSync: (String path) {
          if (p.isWithin(comicDirPath, path)) {
            statSyncCalls++;
          }
          return outerZone.run(() => FileStat.statSync(path));
        },
        stat: (String path) async {
          if (!p.isWithin(comicDirPath, path)) {
            return outerZone.run(() => FileStat.stat(path));
          }
          statCalls++;
          inFlightStats++;
          if (inFlightStats > peakInFlightStats) {
            peakInFlightStats = inFlightStats;
          }
          try {
            await Future<void>.delayed(Duration.zero);
            return await outerZone.run(() => FileStat.stat(path));
          } finally {
            inFlightStats--;
          }
        },
      );

      expect(
        statSyncCalls,
        0,
        reason: 'Restore must not run sync stat on pages',
      );
      expect(statCalls, greaterThanOrEqualTo(seededDone));
      expect(peakInFlightStats, greaterThan(1));
      expect(peakInFlightStats, lessThanOrEqualTo(16));

      final expectedRepairs = <String>{
        for (final i in missingIndices) '$_host/$comicId/p$i.png',
        for (final i in emptyIndices) '$_host/$comicId/p$i.png',
        for (var i = seededDone; i < totalPages; i++) '$_host/$comicId/p$i.png',
      };
      expect(requestedUrls.toSet(), expectedRepairs);
      expect(requestedUrls.length, expectedRepairs.length);

      final info = await downloadInfo(id: comicId);
      expect(info.status, downloadStatusSuccess);
      expect(info.pageCount, totalPages);
      expect(info.pageDown, totalPages);
    },
    timeout: const Timeout(Duration(seconds: 35)),
  );

  test(
    'D05 incremental page_down stays accurate across failures and resetDownload retries',
    () async {
      final root = await createTempDir('wnacg_d05_');
      await initStorage(root: root.path);
      await setDownloadThread(count: 1);

      const comicId = 72001;
      const totalPages = 60;
      final pages = List<ComicPage>.generate(
        totalPages,
        (i) => ComicPage(caption: 'p$i', url: '$_host/$comicId/p$i.png'),
      );
      final mockCache = File(p.join(root.path, 'mock_page.png'));
      await mockCache.writeAsBytes(_png1x1, flush: true);

      final failingUrls = <String>{'$_host/$comicId/p58.png'};
      final requestedUrls = <String>[];

      configureDownloadManager(
        maxRetryAttempts: 1,
        retryBaseDelay: Duration.zero,
        dataSource: DownloadDataSource(
          fetchComicInfo: ({required host, required id}) async =>
              const ComicInfoResult(
                comicInfo: ComicInfo(
                  labels: <String>[],
                  tags: <String>[],
                  description: '',
                ),
                uploader: Uploader(name: 'u'),
              ),
          fetchComicPages: ({required host, required id}) async =>
              ComicPagesResult(pages: pages),
          cacheImage: ({required host, required url}) async {
            requestedUrls.add(url);
            if (failingUrls.contains(url)) {
              throw const SocketException('Injected page failure');
            }
            return CacheImageResult(
              localPath: mockCache.path,
              width: 1,
              height: 1,
            );
          },
        ),
      );

      await pushToDownloads(
        host: _host,
        comics: const <ComicSimple>[
          ComicSimple(
            id: comicId,
            cover: '',
            title: 'Incremental Count Comic',
            favouriteId: 0,
          ),
        ],
      );
      await waitForDownloadsIdle().timeout(_deadline);

      // With concurrency=1, p0..p57 succeed in FIFO order before p58 fails,
      // halting dispatch before p59 while keeping incremental page_down exact.
      final afterFailure = await downloadInfo(id: comicId);
      expect(afterFailure.status, downloadStatusFailed);
      expect(afterFailure.pageCount, totalPages);
      expect(afterFailure.pageDown, totalPages - 2);
      expect(
        requestedUrls,
        List<String>.generate(59, (i) => '$_host/$comicId/p$i.png'),
      );

      // Clear injected failure and retry: only remaining p58 & p59 download.
      failingUrls.clear();
      requestedUrls.clear();

      await resetDownload().timeout(_deadline);
      await waitForDownloadsIdle().timeout(_deadline);

      expect(requestedUrls, <String>[
        '$_host/$comicId/p58.png',
        '$_host/$comicId/p59.png',
      ]);

      final afterRetry = await downloadInfo(id: comicId);
      expect(afterRetry.status, downloadStatusSuccess);
      expect(afterRetry.pageCount, totalPages);
      expect(afterRetry.pageDown, totalPages);
    },
    timeout: const Timeout(Duration(seconds: 35)),
  );

  test(
    'D06 activeDownloads queries only active and tracked entries while downloads preserves full list',
    () async {
      final root = await createTempDir('wnacg_d06_');
      await initStorage(root: root.path);

      const completedCount = 200;
      const pendingId = 89001;
      const deletingId = 89002;
      final largeDescription = 'D' * 2048;

      await db.transaction((txn) async {
        for (var i = 0; i < completedCount; i++) {
          await txn.insert('downloads', <String, Object?>{
            'id': 80001 + i,
            'host': _host,
            'cover': '',
            'title': 'Completed #$i',
            'status': downloadStatusSuccess,
            'cover_download': 1,
            'fetched_info': 1,
            'fetch_page': 1,
            'page_count': 10,
            'page_down': 10,
            'deleting': 0,
            'cover_path': '',
            'labels_json': '["L1"]',
            'tags_json': '["T1","T2"]',
            'description': largeDescription,
            'created_at': 1000 + i,
            'updated_at': 1000 + i,
          });
        }
        await txn.insert('downloads', <String, Object?>{
          'id': pendingId,
          'host': _host,
          'cover': '',
          'title': 'Active Pending',
          'status': downloadStatusPending,
          'cover_download': 0,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 10,
          'page_down': 4,
          'deleting': 0,
          'cover_path': '',
          'created_at': 5000,
          'updated_at': 5000,
        });
        await txn.insert('downloads', <String, Object?>{
          'id': deletingId,
          'host': _host,
          'cover': '',
          'title': 'Active Deleting',
          'status': downloadStatusSuccess,
          'cover_download': 0,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 10,
          'page_down': 10,
          'deleting': 1,
          'cover_path': '',
          'created_at': 6000,
          'updated_at': 6000,
        });
      });

      final initialActive = await activeDownloads();
      expect(initialActive.downloads.map((d) => d.id).toList(), <int>[
        deletingId,
        pendingId,
      ]);

      // Simulate pending comic finishing while another entry remains active.
      await db.update(
        'downloads',
        <String, Object?>{'status': downloadStatusSuccess, 'page_down': 10},
        where: 'id = ?',
        whereArgs: <Object?>[pendingId],
      );

      final trackedActive = await activeDownloads(
        includeIds: const <int>[pendingId],
      );
      expect(trackedActive.downloads.map((d) => d.id).toList(), <int>[
        deletingId,
        pendingId,
      ]);
      final updatedPending = trackedActive.downloads.singleWhere(
        (d) => d.id == pendingId,
      );
      expect(updatedPending.status, downloadStatusSuccess);
      expect(updatedPending.pageDown, 10);

      final remainingActive = await activeDownloads();
      expect(remainingActive.downloads.map((d) => d.id).toList(), <int>[
        deletingId,
      ]);

      final all = await downloads();
      expect(all.downloads.length, completedCount + 2);
      expect(all.downloads.first.id, deletingId);
      expect(all.downloads.last.id, 80001);
    },
  );

  test(
    'D07 storage enables PRAGMA synchronous = NORMAL when WAL journal mode is active',
    () async {
      final root = await createTempDir('wnacg_d07_wal_');
      await initStorage(root: root.path);

      final journalRows = await db.rawQuery('PRAGMA journal_mode');
      final journalMode = journalRows.first.values.first
          ?.toString()
          .trim()
          .toLowerCase();
      expect(journalMode, 'wal');

      final syncRows = await db.rawQuery('PRAGMA synchronous');
      final syncMode = syncRows.first.values.first;
      // SQLite synchronous = 1 corresponds to NORMAL.
      expect(syncMode, 1);
    },
  );
}
