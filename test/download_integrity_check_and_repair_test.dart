import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/downloads.dart';
import 'package:wnacg/backend/export.dart';
import 'package:wnacg/backend/offline.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';

const String _host = 'https://integrity.example.test';
const Duration _deadline = Duration(seconds: 15);

// Standard 1x1 baseline RGB JPEG (valid JPEG magic bytes + decodable by PDF/image).
final List<int> _validJpeg1x1 = base64Decode(
  '/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAP////////////////////////////////////////'
  '//////////////////////////////////////////////2wBDAf//////////////////////'
  '////////////////////////////////////////////////////////////////wAARCAABAA'
  'EDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAP/xAAUEAEAAAAAAAAAAAAAAAAAAAAA'
  '/8QAFAEBAAAAAAAAAAAAAAAAAAAAAP/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQ'
  'A/AJgA/9k=',
);

// Valid 1x1 PNG.
final List<int> _validPng1x1 = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
  '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];

  Future<Directory> createTempDir(String prefix) async {
    final dir = await Directory.systemTemp.createTemp(prefix);
    tempDirs.add(dir);
    return dir;
  }

  Future<void> seedCompletedComic({
    required int comicId,
    required int totalPages,
    bool withCover = false,
  }) async {
    final comicDirPath = p.join(dataDir.path, downloadsDirName, '$comicId');
    final pagesDir = Directory(p.join(comicDirPath, 'pages'));
    await pagesDir.create(recursive: true);

    var coverPath = '';
    if (withCover) {
      coverPath = p.join(comicDirPath, 'cover.jpg');
      await File(coverPath).writeAsBytes(_validJpeg1x1, flush: true);
    }

    await db.insert('downloads', <String, Object?>{
      'id': comicId,
      'host': _host,
      'cover': withCover ? '$_host/$comicId/cover.jpg' : '',
      'title': 'Integrity Test Comic $comicId',
      'status': downloadStatusSuccess,
      'cover_download': withCover ? 1 : 0,
      'fetched_info': 1,
      'fetch_page': 1,
      'page_count': totalPages,
      'page_down': totalPages,
      'deleting': 0,
      'cover_path': coverPath,
      'labels_json': '[]',
      'tags_json': '[]',
      'description': '',
      'created_at': 1000,
      'updated_at': 1000,
    });

    await db.transaction((txn) async {
      for (var i = 0; i < totalPages; i++) {
        final filePath = p.join(
          pagesDir.path,
          '${i.toString().padLeft(5, '0')}.jpg',
        );
        await File(filePath).writeAsBytes(_validJpeg1x1, flush: true);
        await txn.insert('download_pages', <String, Object?>{
          'comic_id': comicId,
          'page_index': i,
          'width': 1,
          'height': 1,
          'format': 'jpg',
          'path': filePath,
          'url': '$_host/$comicId/p$i.jpg',
          'caption': 'p$i',
          'status': downloadStatusSuccess,
        });
      }
    });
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
    'checkDownloadIntegrity detects deleted, zero-byte, and corrupt-header pages without mutating SQLite or files',
    () async {
      final root = await createTempDir('wnacg_integrity_check_');
      await initStorage(root: root.path);

      const comicId = 81001;
      const totalPages = 8;
      await seedCompletedComic(
        comicId: comicId,
        totalPages: totalPages,
        withCover: true,
      );

      final pagesDir = p.join(
        dataDir.path,
        downloadsDirName,
        '$comicId',
        'pages',
      );
      // 2 deleted pages (indices 1 and 4), 1 corrupt non-image file (index 6).
      await File(p.join(pagesDir, '00001.jpg')).delete();
      await File(p.join(pagesDir, '00004.jpg')).delete();
      await File(
        p.join(pagesDir, '00006.jpg'),
      ).writeAsBytes(utf8.encode('<html>not an image</html>'), flush: true);

      final report = await checkDownloadIntegrity(id: comicId);
      expect(report.comicId, comicId);
      expect(report.totalPages, totalPages);
      expect(report.intactPages, totalPages - 3);
      expect(report.damagedPageCount, 3);
      expect(report.missingOrCorruptPageIndices, <int>[1, 4, 6]);
      expect(report.coverExpected, isTrue);
      expect(report.coverIntact, isTrue);
      expect(report.coverDamaged, isFalse);
      expect(report.isHealthy, isFalse);

      // Verify SQLite state was NOT modified by the read-only check.
      final info = await downloadInfo(id: comicId);
      expect(info.status, downloadStatusSuccess);
      expect(info.pageCount, totalPages);
      expect(info.pageDown, totalPages);
      final pageRows = await db.query(
        'download_pages',
        where: 'comic_id = ?',
        whereArgs: <Object?>[comicId],
      );
      expect(pageRows.length, totalPages);
      for (final pageRow in pageRows) {
        expect(pageRow['status'], downloadStatusSuccess);
      }

      // Also verify zero-byte file is detected.
      await File(p.join(pagesDir, '00006.jpg')).writeAsBytes(const <int>[]);
      final reportWithZeroByte = await checkDownloadIntegrity(id: comicId);
      expect(reportWithZeroByte.missingOrCorruptPageIndices, <int>[1, 4, 6]);
    },
  );

  test(
    'repairDownloadIntegrity redownloads only damaged pages, preserves intact files, and unblocks offline read and ZIP/CBZ/PDF export',
    () async {
      final root = await createTempDir('wnacg_integrity_repair_');
      final exportDir = await createTempDir('wnacg_integrity_export_');
      await initStorage(root: root.path);
      await setDownloadThread(count: 2);

      const comicId = 81002;
      const totalPages = 6;
      await seedCompletedComic(
        comicId: comicId,
        totalPages: totalPages,
        withCover: true,
      );

      final pagesDir = p.join(
        dataDir.path,
        downloadsDirName,
        '$comicId',
        'pages',
      );
      // Record intact file bytes and timestamps (set to a distinct older timestamp).
      final intactIndices = <int>[0, 2, 5];
      final oldTime = DateTime.utc(2024, 1, 15, 12, 0, 0);
      for (final idx in intactIndices) {
        final file = File(
          p.join(pagesDir, '${idx.toString().padLeft(5, '0')}.jpg'),
        );
        await file.setLastModified(oldTime);
      }

      // Delete 2 pages (indices 1, 3) and corrupt 1 page (index 4).
      await File(p.join(pagesDir, '00001.jpg')).delete();
      await File(p.join(pagesDir, '00003.jpg')).delete();
      await File(
        p.join(pagesDir, '00004.jpg'),
      ).writeAsBytes(utf8.encode('CORRUPT_DATA_NOT_JPEG'), flush: true);

      final mockCache = File(p.join(root.path, 'repaired_page.jpg'));
      await mockCache.writeAsBytes(_validJpeg1x1, flush: true);
      final requestedUrls = <String>[];
      final requestedHosts = <String>[];

      configureDownloadManager(
        maxRetryAttempts: 1,
        retryBaseDelay: Duration.zero,
        dataSource: DownloadDataSource(
          fetchComicInfo: ({required host, required id}) async =>
              throw StateError('Info already fetched'),
          fetchComicPages: ({required host, required id}) async =>
              throw StateError('Pages already fetched'),
          cacheImage: ({required host, required url}) async {
            requestedHosts.add(host);
            requestedUrls.add(url);
            return CacheImageResult(
              localPath: mockCache.path,
              width: 1,
              height: 1,
            );
          },
        ),
      );

      const repairMirror = 'https://mirror2.example.test';
      final preRepairReport = await repairDownloadIntegrity(
        id: comicId,
        host: repairMirror,
      );
      expect(preRepairReport.missingOrCorruptPageIndices, <int>[1, 3, 4]);
      expect(preRepairReport.intactPages, totalPages - 3);

      await waitForDownloadsIdle().timeout(_deadline);

      // Only the 3 damaged pages should have been requested, using the active mirror.
      expect(requestedUrls.toSet(), <String>{
        '$_host/$comicId/p1.jpg',
        '$_host/$comicId/p3.jpg',
        '$_host/$comicId/p4.jpg',
      });
      expect(requestedUrls.length, 3);
      expect(requestedHosts.toSet(), <String>{repairMirror});

      // Intact files must remain completely untouched.
      for (final idx in intactIndices) {
        final file = File(
          p.join(pagesDir, '${idx.toString().padLeft(5, '0')}.jpg'),
        );
        expect((await file.lastModified()).toUtc(), oldTime);
        expect(await file.readAsBytes(), _validJpeg1x1);
      }

      // Comic should now be healthy and completed.
      final infoAfter = await downloadInfo(id: comicId);
      expect(infoAfter.status, downloadStatusSuccess);
      expect(infoAfter.pageCount, totalPages);
      expect(infoAfter.pageDown, totalPages);

      final postReport = await checkDownloadIntegrity(id: comicId);
      expect(postReport.isHealthy, isTrue);
      expect(postReport.intactPages, totalPages);
      expect(postReport.missingOrCorruptPageIndices, isEmpty);

      // Offline reading succeeds for all pages.
      final offlinePages = await loadOfflineDownloadPages(comicId);
      expect(offlinePages.pages.length, totalPages);
      for (final page in offlinePages.pages) {
        final resolved = await resolveOfflineDownloadImage(
          page.url,
          ignoreFormat: true,
        );
        expect(await File(resolved.localPath).exists(), isTrue);
      }

      // ZIP (1), CBZ (2), and PDF (3) export all succeed after repair.
      await exportToDir(
        folder: exportDir.path,
        comicIds: <int>[comicId],
        exportType: 1,
      );
      await exportToDir(
        folder: exportDir.path,
        comicIds: <int>[comicId],
        exportType: 2,
      );
      await exportToDir(
        folder: exportDir.path,
        comicIds: <int>[comicId],
        exportType: 3,
      );
      final exportedFiles = await exportDir
          .list()
          .where((e) => e is File)
          .map((e) => p.basename(e.path))
          .toList();
      expect(exportedFiles.any((name) => name.endsWith('.jpegs.zip')), isTrue);
      expect(exportedFiles.any((name) => name.endsWith('.cbz')), isTrue);
      expect(exportedFiles.any((name) => name.endsWith('.pdf')), isTrue);
    },
  );

  test(
    'healthy completed comic check and repair are no-ops with zero network requests',
    () async {
      final root = await createTempDir('wnacg_integrity_healthy_');
      await initStorage(root: root.path);

      const comicId = 81003;
      const totalPages = 4;
      await seedCompletedComic(
        comicId: comicId,
        totalPages: totalPages,
        withCover: false,
      );

      var networkCalls = 0;
      configureDownloadManager(
        maxRetryAttempts: 1,
        retryBaseDelay: Duration.zero,
        dataSource: DownloadDataSource(
          fetchComicInfo: ({required host, required id}) async {
            networkCalls++;
            throw StateError('Should not fetch info');
          },
          fetchComicPages: ({required host, required id}) async {
            networkCalls++;
            throw StateError('Should not fetch pages');
          },
          cacheImage: ({required host, required url}) async {
            networkCalls++;
            throw StateError('Should not download image');
          },
        ),
      );

      final checkReport = await checkDownloadIntegrity(id: comicId);
      expect(checkReport.isHealthy, isTrue);
      expect(checkReport.intactPages, totalPages);
      expect(checkReport.damagedPageCount, 0);
      expect(checkReport.coverExpected, isFalse);
      expect(checkReport.coverIntact, isTrue);
      expect(networkCalls, 0);

      final repairReport = await repairDownloadIntegrity(
        id: comicId,
        host: _host,
      );
      expect(repairReport.isHealthy, isTrue);
      await waitForDownloadsIdle().timeout(_deadline);
      expect(networkCalls, 0);

      final info = await downloadInfo(id: comicId);
      expect(info.status, downloadStatusSuccess);
      expect(info.pageDown, totalPages);
    },
  );

  test(
    'cover missing/corrupt is detected and selectively repaired without redownloading intact pages',
    () async {
      final root = await createTempDir('wnacg_integrity_cover_');
      await initStorage(root: root.path);

      const comicId = 81004;
      await seedCompletedComic(
        comicId: comicId,
        totalPages: 3,
        withCover: true,
      );

      final coverFile = File(
        p.join(dataDir.path, downloadsDirName, '$comicId', 'cover.jpg'),
      );
      await coverFile.delete();

      final report = await checkDownloadIntegrity(id: comicId);
      expect(report.isHealthy, isFalse);
      expect(report.coverExpected, isTrue);
      expect(report.coverIntact, isFalse);
      expect(report.coverDamaged, isTrue);
      expect(report.missingOrCorruptPageIndices, isEmpty);
      expect(report.intactPages, 3);

      final mockCover = File(p.join(root.path, 'mock_cover.png'));
      await mockCover.writeAsBytes(_validPng1x1, flush: true);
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
              localPath: mockCover.path,
              width: 1,
              height: 1,
            );
          },
        ),
      );

      await repairDownloadIntegrity(id: comicId, host: _host);
      await waitForDownloadsIdle().timeout(_deadline);

      expect(requestedUrls, <String>['$_host/$comicId/cover.jpg']);
      final postReport = await checkDownloadIntegrity(id: comicId);
      expect(postReport.isHealthy, isTrue);
      expect(postReport.coverIntact, isTrue);
    },
  );

  test(
    'path outside download storage is flagged as damaged and pushToDownloads still skips completed comics',
    () async {
      final root = await createTempDir('wnacg_integrity_bounds_');
      await initStorage(root: root.path);

      const comicId = 81005;
      await seedCompletedComic(comicId: comicId, totalPages: 3);

      // Create a valid image outside downloads/ and point page 1 to it.
      final outsideFile = File(p.join(root.path, 'outside.jpg'));
      await outsideFile.writeAsBytes(_validJpeg1x1, flush: true);
      await db.update(
        'download_pages',
        <String, Object?>{'path': outsideFile.path},
        where: 'comic_id = ? AND page_index = ?',
        whereArgs: <Object?>[comicId, 1],
      );

      final report = await checkDownloadIntegrity(id: comicId);
      expect(report.isHealthy, isFalse);
      expect(report.missingOrCorruptPageIndices, <int>[1]);

      // pushToDownloads must continue skipping completed comics.
      var networkCalls = 0;
      configureDownloadManager(
        maxRetryAttempts: 1,
        retryBaseDelay: Duration.zero,
        dataSource: DownloadDataSource(
          fetchComicInfo: ({required host, required id}) async {
            networkCalls++;
            throw StateError('Should not fetch info');
          },
          fetchComicPages: ({required host, required id}) async {
            networkCalls++;
            throw StateError('Should not fetch pages');
          },
          cacheImage: ({required host, required url}) async {
            networkCalls++;
            throw StateError('Should not download');
          },
        ),
      );

      await pushToDownloads(
        host: _host,
        comics: const <ComicSimple>[
          ComicSimple(
            id: comicId,
            cover: '',
            title: 'Already Completed',
            favouriteId: 0,
          ),
        ],
      );
      await waitForDownloadsIdle().timeout(_deadline);
      expect(networkCalls, 0);
      final info = await downloadInfo(id: comicId);
      expect(info.status, downloadStatusSuccess);
    },
  );
}
