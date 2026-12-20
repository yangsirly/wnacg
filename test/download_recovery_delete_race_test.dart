import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/downloads.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';

const String _host = 'https://m01.example.test';
const String _page0 = '$_host/page-0.png';
const String _page1 = '$_host/page-1.png';
const Duration _deadline = Duration(seconds: 8);

class _PausedDeleteDirectory extends Fake implements Directory {
  _PausedDeleteDirectory(this.real, this.beforeDelete);

  final Directory real;
  final Future<void> Function() beforeDelete;

  @override
  String get path => real.path;

  @override
  Future<bool> exists() => real.exists();

  @override
  Future<Directory> create({bool recursive = false}) =>
      real.create(recursive: recursive);

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) =>
      real.list(recursive: recursive, followLinks: followLinks);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    await beforeDelete();
    return real.delete(recursive: recursive);
  }
}

Future<void> _verifyStaleCleanupPreservesReaddedDownload({
  required String prefix,
  required List<int> ids,
  required Future<void> Function() triggerCleanup,
  int? seededUpdatedAt,
}) async {
  final root = await Directory.systemTemp.createTemp(prefix);
  final allowFirstDelete = Completer<void>();
  final allowPages = Completer<void>();
  addTearDown(() async {
    if (!allowFirstDelete.isCompleted) allowFirstDelete.complete();
    if (!allowPages.isCompleted) allowPages.complete();
    await stopDownloads().timeout(_deadline);
    resetDownloadManagerConfig();
    await closeStorage();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  await initStorage(root: root.path);
  await setDownloadThread(count: 1);
  final downloadRoot = p.join(dataDir.path, downloadsDirName);
  final durableDirs = <int, Directory>{
    for (final id in ids) id: Directory(p.join(downloadRoot, '$id')),
  };
  for (final id in ids) {
    final tombstoneFile = File(p.join(durableDirs[id]!.path, 'old.bin'));
    await tombstoneFile.parent.create(recursive: true);
    await tombstoneFile.writeAsBytes(<int>[id & 255], flush: true);
    await db.insert('downloads', <String, Object?>{
      'id': id,
      'deleting': 1,
      if (seededUpdatedAt != null) 'updated_at': seededUpdatedAt,
    });
    await db.insert('download_pages', <String, Object?>{
      'comic_id': id,
      'page_index': 0,
      'path': tombstoneFile.path,
      'status': downloadStatusSuccess,
    });
  }

  final bytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
    '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  final mockCache = File(p.join(root.path, 'fake-source.png'));
  await mockCache.writeAsBytes(bytes, flush: true);
  final firstPageStarted = Completer<void>();
  final requests = <String>[];
  final checkpoints = <String>[];
  int? readdedId;

  Future<T> phase<T>(Future<T> work, String name) => work.timeout(
        _deadline,
        onTimeout: () => fail('M01 phase: $name; observed: $checkpoints'),
      );

  configureDownloadManager(
    maxRetryAttempts: 1,
    dataSource: DownloadDataSource(
      fetchComicInfo: ({required host, required id}) async {
        checkpoints.add('fetchComicInfo');
        expect(host, _host);
        expect(id, readdedId);
        return const ComicInfoResult(
          comicInfo: ComicInfo(labels: <String>[], tags: <String>[], description: ''),
          uploader: Uploader(name: 'Synthetic uploader'),
        );
      },
      fetchComicPages: ({required host, required id}) async {
        checkpoints.add('fetchComicPages');
        expect(host, _host);
        expect(id, readdedId);
        return const ComicPagesResult(
          pages: <ComicPage>[
            ComicPage(caption: 'first', url: _page0),
            ComicPage(caption: 'second', url: _page1),
          ],
        );
      },
      cacheImage: ({required host, required url}) async {
        expect(host, _host);
        requests.add(url);
        checkpoints.add('cacheImage:${requests.length}');
        if (url == _page0) {
          if (!firstPageStarted.isCompleted) {
            firstPageStarted.complete();
          }
          await allowPages.future;
        } else {
          expect(url, _page1);
        }
        return CacheImageResult(localPath: mockCache.path, width: 1, height: 1);
      },
    ),
  );
  final firstDelete = Completer<int>();
  final outerZone = Zone.current;

  Future<List<Map<String, Object?>>> rows(int id) =>
      db.query('downloads', where: 'id = ?', whereArgs: <Object?>[id]);
  Future<List<Map<String, Object?>>> pages(int id) => db.query(
        'download_pages',
        where: 'comic_id = ?',
        whereArgs: <Object?>[id],
        orderBy: 'page_index',
      );

  await IOOverrides.runZoned(
    () async {
      final cleanup = triggerCleanup();
      try {
        // Active Directory.delete proves _cleanupStaleDeletingRows already
        // captured its deleting = 1 snapshot before re-add runs.
        final oldId = await phase(
          firstDelete.future,
          'first tombstone delete reached',
        );
        final freshId = ids.singleWhere((id) => id != oldId);
        readdedId = freshId;
        await phase(
          pushToDownloads(
            host: _host,
            comics: <ComicSimple>[
              ComicSimple(
                id: freshId,
                cover: '',
                title: 'Re-added synthetic comic',
                favouriteId: 0,
              ),
            ],
          ),
          're-add queues recreated download',
        );
        checkpoints.add('re-add returned');

        await phase(firstPageStarted.future, 'first queued page starts');
        final before = (await rows(freshId)).single;
        expect(before['deleting'], 0);
        expect(before['status'], downloadStatusPending);
        expect(before['page_down'], 0);
        if (seededUpdatedAt != null) {
          expect(
            before['updated_at'] as int,
            greaterThan(seededUpdatedAt),
            reason: 'Re-add must advance updated_at past tombstone timestamp',
          );
        }
        final beforePages = await pages(freshId);
        expect(
          beforePages.map((page) => page['status']),
          <int>[downloadStatusPending, downloadStatusPending],
        );

        final oldFile = File(p.join(durableDirs[freshId]!.path, 'old.bin'));
        expect(await oldFile.exists(), isFalse);
        final freshFile = File(
          p.join(durableDirs[freshId]!.path, 'fresh-fixture.bin'),
        );
        await freshFile.parent.create(recursive: true);
        await freshFile.writeAsBytes(bytes, flush: true);
        expect(downloadBusy.value, isTrue);

        allowFirstDelete.complete();
        await phase(cleanup, 'stale cleanup completes after gate opens');

        expect(await rows(oldId), isEmpty);
        expect(await pages(oldId), isEmpty);
        expect(await durableDirs[oldId]!.exists(), isFalse);
        expect(
          await rows(freshId),
          <Map<String, Object?>>[before],
          reason: 'Stale cleanup must not remove a recreated download row',
        );
        expect(await pages(freshId), beforePages);
        expect(await freshFile.readAsBytes(), bytes);
        expect(downloadBusy.value, isTrue);

        allowPages.complete();
        await phase(waitForDownloadsIdle(), 're-added download completes');

        final finished = (await rows(freshId)).single;
        expect(finished['status'], downloadStatusSuccess);
        expect(finished['page_down'], 2);
        if (seededUpdatedAt != null) {
          expect(
            finished['updated_at'] as int,
            greaterThan(seededUpdatedAt),
            reason: 'Completed download must not roll updated_at back across worker updates',
          );
        }
        final finishedPages = await pages(freshId);
        expect(
          finishedPages.map((page) => page['status']),
          <int>[downloadStatusSuccess, downloadStatusSuccess],
        );
        for (final page in finishedPages) {
          expect(await File(page['path'] as String).readAsBytes(), bytes);
        }
        expect(requests, <String>[_page0, _page1]);
        expect(downloadBusy.value, isFalse);
      } finally {
        if (!allowFirstDelete.isCompleted) allowFirstDelete.complete();
        if (!allowPages.isCompleted) allowPages.complete();
        await cleanup.timeout(_deadline);
      }
    },
    createDirectory: (String path) {
      final real = outerZone.run(() => Directory(path));
      final id = int.tryParse(p.basename(path));
      if (id == null || durableDirs[id]?.path != path) {
        return real;
      }
      return _PausedDeleteDirectory(real, () async {
        if (firstDelete.isCompleted) {
          return;
        }
        checkpoints.add('first delete reached');
        firstDelete.complete(id);
        await allowFirstDelete.future;
      });
    },
  );
}

void main() {
  test(
    'resumeDownloads preserves a re-added download while cleaning stale tombstones',
    () async {
      await _verifyStaleCleanupPreservesReaddedDownload(
        prefix: 'wnacg_m01_resume_',
        ids: const <int>[61001, 61002],
        triggerCleanup: resumeDownloads,
      );
    },
    timeout: const Timeout(Duration(seconds: 35)),
  );

  test(
    'resetDownload preserves a re-added download while cleaning stale tombstones',
    () async {
      await _verifyStaleCleanupPreservesReaddedDownload(
        prefix: 'wnacg_m01_reset_',
        ids: const <int>[62001, 62002],
        triggerCleanup: resetDownload,
      );
    },
    timeout: const Timeout(Duration(seconds: 35)),
  );

  test(
    'preserves re-add even when tombstone updated_at matches or exceeds wall clock',
    () async {
      final futureMs = DateTime.now().millisecondsSinceEpoch + 60000;
      await _verifyStaleCleanupPreservesReaddedDownload(
        prefix: 'wnacg_m01_same_ts_',
        ids: const <int>[63001, 63002],
        triggerCleanup: resumeDownloads,
        seededUpdatedAt: futureMs,
      );
    },
    timeout: const Timeout(Duration(seconds: 35)),
  );

  test(
    'keeps updated_at monotonic under clock rollback without inflating unrelated timestamps',
    () async {
      final root = await Directory.systemTemp.createTemp('wnacg_m01_clock_');
      addTearDown(() async {
        await stopDownloads().timeout(_deadline);
        resetDownloadManagerConfig();
        await closeStorage();
        if (await root.exists()) {
          await root.delete(recursive: true);
        }
      });

      await initStorage(root: root.path);
      await setDownloadThread(count: 2);

      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
        '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      final mockCache = File(p.join(root.path, 'fake-source.png'));
      await mockCache.writeAsBytes(bytes, flush: true);

      const coverUrl = '$_host/cover.png';
      configureDownloadManager(
        maxRetryAttempts: 1,
        retryBaseDelay: Duration.zero,
        dataSource: DownloadDataSource(
          fetchComicInfo: ({required host, required id}) async =>
              const ComicInfoResult(
            comicInfo: ComicInfo(
              labels: <String>['L'],
              tags: <String>['T'],
              description: 'desc',
            ),
            uploader: Uploader(name: 'u'),
          ),
          fetchComicPages: ({required host, required id}) async =>
              const ComicPagesResult(
            pages: <ComicPage>[
              ComicPage(caption: 'p0', url: _page0),
              ComicPage(caption: 'p1', url: _page1),
            ],
          ),
          cacheImage: ({required host, required url}) async =>
              CacheImageResult(localPath: mockCache.path, width: 1, height: 1),
        ),
      );

      final futureMs = DateTime.now().millisecondsSinceEpoch + 120000;
      await db.insert('downloads', <String, Object?>{
        'id': 64001,
        'host': _host,
        'cover': coverUrl,
        'title': 'Clock Rollback Comic',
        'status': downloadStatusFailed,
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
        'created_at': 1000,
        'updated_at': futureMs,
      });

      // Exercises resetDownload, _runFetchInfo, _runFetchPages, _runFetchCover,
      // _runFetchPage, and _finalizeComicAsync while wall clock is behind updated_at.
      await resetDownload().timeout(_deadline);
      await waitForDownloadsIdle().timeout(_deadline);

      final row1 = (await db.query(
        'downloads',
        where: 'id = ?',
        whereArgs: const <Object?>[64001],
      ))
          .single;
      expect(row1['status'], downloadStatusSuccess);
      expect(row1['cover_download'], 1);
      expect(row1['fetched_info'], 1);
      expect(row1['fetch_page'], 1);
      expect(row1['page_down'], 2);
      expect(
        row1['updated_at'],
        futureMs,
        reason: 'Ordinary updates must neither roll back nor inflate updated_at',
      );

      // Unrelated new comic must keep real wall-clock timestamps.
      await pushToDownloads(
        host: _host,
        comics: const <ComicSimple>[
          ComicSimple(
            id: 64002,
            cover: '',
            title: 'Unrelated Normal Comic',
            favouriteId: 0,
          ),
        ],
      );
      await waitForDownloadsIdle().timeout(_deadline);

      final row2 = (await db.query(
        'downloads',
        where: 'id = ?',
        whereArgs: const <Object?>[64002],
      ))
          .single;
      expect(row2['status'], downloadStatusSuccess);
      expect(row2['created_at'] as int, lessThan(futureMs - 30000));
      expect(row2['updated_at'] as int, lessThan(futureMs - 30000));

      // Interrupted deleteDownloadById under clock rollback advances updated_at
      // by +1 and leaves a valid tombstone cleaned up by the next resumeDownloads.
      final dir3 = Directory(
        p.join(dataDir.path, downloadsDirName, '64003'),
      );
      await dir3.create(recursive: true);
      await File(p.join(dir3.path, 'marker.bin')).writeAsBytes(bytes, flush: true);
      await db.insert('downloads', <String, Object?>{
        'id': 64003,
        'host': _host,
        'cover': '',
        'title': 'Interrupted Delete Comic',
        'status': downloadStatusSuccess,
        'cover_download': 0,
        'fetched_info': 1,
        'fetch_page': 1,
        'page_count': 0,
        'page_down': 0,
        'deleting': 0,
        'cover_path': '',
        'labels_json': '[]',
        'tags_json': '[]',
        'description': '',
        'created_at': 2000,
        'updated_at': futureMs,
      });

      final outerZone = Zone.current;
      await IOOverrides.runZoned(
        () async {
          await expectLater(
            deleteDownloadById(id: 64003),
            throwsA(isA<FileSystemException>()),
          );
        },
        createDirectory: (String path) {
          final real = outerZone.run(() => Directory(path));
          if (path != dir3.path) return real;
          return _PausedDeleteDirectory(real, () async {
            throw const FileSystemException('Simulated interrupted delete');
          });
        },
      );

      final tombstone3 = (await db.query(
        'downloads',
        where: 'id = ?',
        whereArgs: const <Object?>[64003],
      ))
          .single;
      expect(tombstone3['deleting'], 1);
      expect(tombstone3['updated_at'], futureMs + 1);

      await resumeDownloads().timeout(_deadline);
      expect(
        await db.query(
          'downloads',
          where: 'id = ?',
          whereArgs: const <Object?>[64003],
        ),
        isEmpty,
      );
      expect(await dir3.exists(), isFalse);
    },
    timeout: const Timeout(Duration(seconds: 35)),
  );
}
