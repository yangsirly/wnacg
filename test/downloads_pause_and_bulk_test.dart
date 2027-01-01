import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/downloads.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';

final List<int> _jpegBytes = <int>[
  0xFF,
  0xD8,
  0xFF,
  0xE0,
  0x00,
  0x10,
  0x4A,
  0x46,
  0x49,
  0x46,
  0x00,
  0x01,
  0x11,
  0x22,
  0x33,
];

class _FakeComic {
  _FakeComic({required this.id, required this.title, required this.pageCount});

  final int id;
  final String title;
  final int pageCount;

  String get coverUrl => 'https://img.test/comic_$id/cover.jpg';
  String pageUrl(int index) => 'https://img.test/comic_$id/page_$index.jpg';

  ComicSimple toSimple() =>
      ComicSimple(id: id, cover: coverUrl, title: title, favouriteId: 0);

  ComicInfoResult toInfo() => ComicInfoResult(
    comicInfo: ComicInfo(
      labels: const <String>['TagA'],
      tags: const <String>['TagB'],
      description: 'Desc $id',
    ),
    uploader: const Uploader(name: 'TestUploader'),
  );

  ComicPagesResult toPages() => ComicPagesResult(
    pages: List<ComicPage>.generate(
      pageCount,
      (i) => ComicPage(caption: 'P$i', url: pageUrl(i)),
    ),
  );
}

class _FakeSource {
  _FakeSource(this.cacheDir);

  final Directory cacheDir;
  final Map<int, _FakeComic> comics = <int, _FakeComic>{};
  final Map<String, int> imageCalls = <String, int>{};
  final Set<String> failUrls = <String>{};
  Future<void> Function(String url)? onImageRequest;
  int _seq = 0;

  DownloadDataSource toDataSource() {
    return DownloadDataSource(
      fetchComicInfo: ({required String host, required int id}) async {
        return comics[id]!.toInfo();
      },
      fetchComicPages: ({required String host, required int id}) async {
        return comics[id]!.toPages();
      },
      cacheImage: ({required String host, required String url}) async {
        imageCalls[url] = (imageCalls[url] ?? 0) + 1;
        if (onImageRequest != null) {
          await onImageRequest!(url);
        }
        if (failUrls.contains(url)) {
          throw StateError('Simulated failure for $url');
        }
        final file = File(p.join(cacheDir.path, 'img_${_seq++}.jpg'));
        await file.writeAsBytes(_jpegBytes, flush: true);
        return CacheImageResult(localPath: file.path, width: 800, height: 1200);
      },
    );
  }
}

void main() {
  late Directory tempDir;
  late Directory cacheDir;
  late _FakeSource source;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('wnacg_dl_pause_');
    cacheDir = Directory(p.join(tempDir.path, 'fake_cache'))..createSync();
    await initStorage(root: tempDir.path);
    source = _FakeSource(cacheDir);
    configureDownloadManager(
      dataSource: source.toDataSource(),
      maxRetryAttempts: 1,
      retryBaseDelay: Duration.zero,
    );
    await setDownloadThread(count: 1);
  });

  tearDown(() async {
    await stopDownloads();
    resetDownloadManagerConfig();
    await closeStorage();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  test(
    'pausing stops new page requests, persists paused state across restart, preserves completed pages, cleans part files, and resume downloads only remaining pages',
    () async {
      final comic = _FakeComic(
        id: 101,
        title: 'Pause Resume Comic',
        pageCount: 3,
      );
      source.comics[comic.id] = comic;

      final page1Started = Completer<void>();
      final page1Gate = Completer<void>();

      source.onImageRequest = (String url) async {
        if (url == comic.pageUrl(1)) {
          if (!page1Started.isCompleted) {
            page1Started.complete();
          }
          await page1Gate.future;
        }
      };

      await pushToDownloads(
        host: 'https://example.test',
        comics: <ComicSimple>[comic.toSimple()],
      );

      // Wait until cover + page 0 finish and page 1 is in flight.
      await page1Started.future;

      // Drop a stale partial temp file to verify cleanup on pause/resume.
      final comicDir = Directory(p.join(dataDir.path, downloadsDirName, '101'));
      final pagesDir = Directory(p.join(comicDir.path, 'pages'));
      final strayPartFile = File(p.join(pagesDir.path, '00001.jpg.part.999'));
      await strayPartFile.writeAsBytes(const <int>[1, 2, 3], flush: true);

      // Pause while page 1 is blocked in flight.
      await methods.pauseDownloadById(comic.id);
      await waitForDownloadsIdle();

      // Release the old blocked network request after pause.
      page1Gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Verify paused status persisted and page 2 was never requested.
      final pausedRes = await downloads();
      expect(pausedRes.downloads.length, 1);
      final pausedDto = pausedRes.downloads.single;
      expect(pausedDto.status, downloadStatusPaused);
      expect(pausedDto.coverDownload, isTrue);
      expect(pausedDto.pageDown, 1);
      expect(source.imageCalls[comic.pageUrl(2)] ?? 0, 0);

      // Completed cover and page 0 stay on disk; stray .part file is cleaned.
      expect(File(pausedDto.coverPath).existsSync(), isTrue);
      final pagesAfterPause = await downloadPages(id: comic.id);
      expect(File(pagesAfterPause.pages[0].path).existsSync(), isTrue);
      expect(strayPartFile.existsSync(), isFalse);

      // Simulate app restart: stopDownloads + resumeDownloads must NOT auto-start paused comic.
      await stopDownloads();
      await resumeDownloads();
      await waitForDownloadsIdle();

      final afterRestart = await downloads();
      expect(afterRestart.downloads.single.status, downloadStatusPaused);
      expect(source.imageCalls[comic.pageUrl(2)] ?? 0, 0);

      // Add another stray .part file before resuming to verify resume cleans it too.
      final resumePartFile = File(p.join(pagesDir.path, '00002.jpg.part.888'));
      await resumePartFile.writeAsBytes(const <int>[4, 5, 6], flush: true);

      // Record call counts for cover and page 0 before resuming.
      final coverCallsBeforeResume = source.imageCalls[comic.coverUrl] ?? 0;
      final page0CallsBeforeResume = source.imageCalls[comic.pageUrl(0)] ?? 0;

      source.onImageRequest = null;
      await methods.resumeDownloadById(comic.id);
      await waitForDownloadsIdle();

      final completedRes = await downloads();
      final completedDto = completedRes.downloads.single;
      expect(completedDto.status, downloadStatusSuccess);
      expect(completedDto.pageDown, 3);
      expect(completedDto.pageCount, 3);
      expect(resumePartFile.existsSync(), isFalse);

      // Cover and page 0 were NOT re-downloaded.
      expect(source.imageCalls[comic.coverUrl], coverCallsBeforeResume);
      expect(source.imageCalls[comic.pageUrl(0)], page0CallsBeforeResume);
      expect(source.imageCalls[comic.pageUrl(2)], 1);
    },
  );

  test(
    'pauseAllDownloads and resumePausedDownloads affect only pending/paused items and leave completed and failed items unchanged',
    () async {
      final completedComic = _FakeComic(
        id: 201,
        title: 'Completed',
        pageCount: 1,
      );
      final failedComic = _FakeComic(id: 202, title: 'Failed', pageCount: 1);
      final activeA = _FakeComic(id: 203, title: 'Active A', pageCount: 2);
      final activeB = _FakeComic(id: 204, title: 'Active B', pageCount: 2);
      source.comics[201] = completedComic;
      source.comics[202] = failedComic;
      source.comics[203] = activeA;
      source.comics[204] = activeB;

      source.failUrls.add(failedComic.pageUrl(0));

      // Complete 201 and fail 202 first.
      await pushToDownloads(
        host: 'https://example.test',
        comics: <ComicSimple>[
          completedComic.toSimple(),
          failedComic.toSimple(),
        ],
      );
      await waitForDownloadsIdle();

      // Now enqueue 203 and 204, blocking on 203's first page.
      final activeStarted = Completer<void>();
      final activeGate = Completer<void>();
      source.onImageRequest = (String url) async {
        if (url == activeA.pageUrl(0)) {
          if (!activeStarted.isCompleted) activeStarted.complete();
          await activeGate.future;
        }
      };

      await pushToDownloads(
        host: 'https://example.test',
        comics: <ComicSimple>[activeA.toSimple(), activeB.toSimple()],
      );
      await activeStarted.future;

      // Global pause-all.
      await methods.pauseAllDownloads();
      await waitForDownloadsIdle();
      activeGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      var byId = <int, ComicDownloadDto>{
        for (final d in (await downloads()).downloads) d.id: d,
      };
      expect(byId[201]!.status, downloadStatusSuccess);
      expect(byId[202]!.status, downloadStatusFailed);
      expect(byId[203]!.status, downloadStatusPaused);
      expect(byId[204]!.status, downloadStatusPaused);

      // Global resume-all: resumes 203 & 204, leaves 201 completed and 202 failed.
      source.onImageRequest = null;
      await methods.resumePausedDownloads();
      await waitForDownloadsIdle();

      byId = <int, ComicDownloadDto>{
        for (final d in (await downloads()).downloads) d.id: d,
      };
      expect(byId[201]!.status, downloadStatusSuccess);
      expect(byId[202]!.status, downloadStatusFailed);
      expect(byId[203]!.status, downloadStatusSuccess);
      expect(byId[204]!.status, downloadStatusSuccess);
    },
  );

  test(
    'deleteDownloadsByIds cancels active work and removes files and rows for all target comics',
    () async {
      final c1 = _FakeComic(id: 301, title: 'Delete One', pageCount: 1);
      final c2 = _FakeComic(id: 302, title: 'Delete Two', pageCount: 2);
      final c3 = _FakeComic(id: 303, title: 'Keep Three', pageCount: 1);
      source.comics[301] = c1;
      source.comics[302] = c2;
      source.comics[303] = c3;

      // Complete 301 and 303.
      await pushToDownloads(
        host: 'https://example.test',
        comics: <ComicSimple>[c1.toSimple(), c3.toSimple()],
      );
      await waitForDownloadsIdle();

      // Start 302 and hold it in flight.
      final c2Started = Completer<void>();
      final c2Gate = Completer<void>();
      source.onImageRequest = (String url) async {
        if (url == c2.pageUrl(0)) {
          if (!c2Started.isCompleted) c2Started.complete();
          await c2Gate.future;
        }
      };
      await pushToDownloads(
        host: 'https://example.test',
        comics: <ComicSimple>[c2.toSimple()],
      );
      await c2Started.future;

      // Bulk delete 301 (completed) and 302 (in-flight).
      await methods.deleteDownloadsByIds(<int>[301, 302, 301]);
      c2Gate.complete();
      await waitForDownloadsIdle();

      final remaining = (await downloads()).downloads;
      expect(remaining.map((e) => e.id).toList(), equals(<int>[303]));

      expect(
        Directory(p.join(dataDir.path, downloadsDirName, '301')).existsSync(),
        isFalse,
      );
      expect(
        Directory(p.join(dataDir.path, downloadsDirName, '302')).existsSync(),
        isFalse,
      );
      expect(
        Directory(p.join(dataDir.path, downloadsDirName, '303')).existsSync(),
        isTrue,
      );
    },
  );

  test(
    'bulk pushToDownloads, pause, resume, retry, and delete commit in O(ceil(N/500)) _runDbWrite transactions',
    () async {
      const count = 25;
      final comicList = <ComicSimple>[];
      for (var i = 0; i < count; i++) {
        final id = 1000 + i;
        final c = _FakeComic(id: id, title: 'Bulk $id', pageCount: 2);
        source.comics[id] = c;
        comicList.add(c.toSimple());
      }

      // Block network so background workers don't add unrelated _runDbWrite calls
      // while we measure bulk API commits.
      final holdGate = Completer<void>();
      source.onImageRequest = (_) => holdGate.future;
      configureDownloadManager(
        dataSource: DownloadDataSource(
          fetchComicInfo: ({required String host, required int id}) async {
            await holdGate.future;
            return source.comics[id]!.toInfo();
          },
          fetchComicPages: ({required String host, required int id}) async {
            await holdGate.future;
            return source.comics[id]!.toPages();
          },
          cacheImage: source.toDataSource().cacheImage,
        ),
        maxRetryAttempts: 1,
        retryBaseDelay: Duration.zero,
      );

      // 1. Bulk pushToDownloads for 25 comics -> 1 _runDbWrite commit.
      resetDebugDbWriteCountForTest();
      await pushToDownloads(host: 'https://example.test', comics: comicList);
      expect(debugDbWriteCountForTest, 1);

      // 2. Bulk pauseDownloadsByIds for 20 comics -> 1 _runDbWrite commit.
      final first20Ids = List<int>.generate(20, (i) => 1000 + i);
      resetDebugDbWriteCountForTest();
      await methods.pauseDownloadsByIds(first20Ids);
      expect(debugDbWriteCountForTest, 1);

      // 3. Global pauseAllDownloads for remaining 5 comics -> 1 _runDbWrite commit.
      resetDebugDbWriteCountForTest();
      await methods.pauseAllDownloads();
      expect(debugDbWriteCountForTest, 1);

      var byId = <int, ComicDownloadDto>{
        for (final d in (await downloads()).downloads) d.id: d,
      };
      expect(
        byId.values.every((d) => d.status == downloadStatusPaused),
        isTrue,
      );

      // 4. Bulk resumeDownloadsByIds for 15 comics -> 1 _runDbWrite commit.
      final first15Ids = List<int>.generate(15, (i) => 1000 + i);
      resetDebugDbWriteCountForTest();
      await methods.resumeDownloadsByIds(first15Ids);
      expect(debugDbWriteCountForTest, 1);

      // 5. Global resumePausedDownloads for remaining 10 comics -> 1 _runDbWrite commit.
      resetDebugDbWriteCountForTest();
      await methods.resumePausedDownloads();
      expect(debugDbWriteCountForTest, 1);

      // Pause all again before seeding failed state for retry verification.
      await methods.pauseAllDownloads();

      // Seed 20 comics as failed with failed page rows to verify bulk retry.
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final id in first20Ids) {
          batch.update(
            'downloads',
            <String, Object?>{
              'status': downloadStatusFailed,
              'last_error_code': 'TIMEOUT',
              'last_error_message': 'timeout',
            },
            where: 'id = ?',
            whereArgs: <Object?>[id],
          );
          batch.insert('download_pages', <String, Object?>{
            'comic_id': id,
            'page_index': 0,
            'status': downloadStatusFailed,
          });
        }
        await batch.commit(noResult: true);
      });

      // 6. Bulk retry via pushToDownloads for 20 failed comics -> 1 _runDbWrite commit.
      resetDebugDbWriteCountForTest();
      await pushToDownloads(
        host: 'https://mirror2.test',
        comics: comicList.take(20).toList(),
      );
      expect(debugDbWriteCountForTest, 1);

      final failedPageRows = await db.query(
        'download_pages',
        where: 'status = ?',
        whereArgs: const <Object?>[downloadStatusFailed],
      );
      expect(failedPageRows, isEmpty);

      // 7. Bulk deleteDownloadsByIds for all 25 comics -> 2 _runDbWrite commits
      // (1 to mark deleting=1, 1 to delete download_pages & downloads).
      final allIds = List<int>.generate(count, (i) => 1000 + i);
      resetDebugDbWriteCountForTest();
      await methods.deleteDownloadsByIds(allIds);
      expect(debugDbWriteCountForTest, 2);

      holdGate.complete();
      await waitForDownloadsIdle();
      expect((await downloads()).downloads, isEmpty);
    },
  );

  test(
    'benchmark: bulk pause, resume, retry, and delete on 100 comics',
    () async {
      const count = 100;
      final comicList = List<ComicSimple>.generate(
        count,
        (i) => ComicSimple(
          id: 2000 + i,
          cover: '',
          title: 'Bench Comic $i',
          favouriteId: 0,
        ),
      );
      final allIds = comicList.map((c) => c.id).toList(growable: false);

      final holdGate = Completer<void>();
      configureDownloadManager(
        dataSource: DownloadDataSource(
          fetchComicInfo: ({required String host, required int id}) async {
            await holdGate.future;
            return const ComicInfoResult(
              comicInfo: ComicInfo(labels: [], tags: [], description: ''),
              uploader: Uploader(name: ''),
            );
          },
          fetchComicPages: ({required String host, required int id}) async {
            await holdGate.future;
            return const ComicPagesResult(pages: []);
          },
          cacheImage: source.toDataSource().cacheImage,
        ),
        maxRetryAttempts: 1,
        retryBaseDelay: Duration.zero,
      );

      final sw = Stopwatch()..start();
      resetDebugDbWriteCountForTest();
      await pushToDownloads(host: 'https://bench.test', comics: comicList);
      final pushMs = sw.elapsedMilliseconds;
      final pushWrites = debugDbWriteCountForTest;

      sw
        ..reset()
        ..start();
      resetDebugDbWriteCountForTest();
      await methods.pauseDownloadsByIds(allIds);
      final pauseMs = sw.elapsedMilliseconds;
      final pauseWrites = debugDbWriteCountForTest;

      sw
        ..reset()
        ..start();
      resetDebugDbWriteCountForTest();
      await methods.resumeDownloadsByIds(allIds);
      final resumeMs = sw.elapsedMilliseconds;
      final resumeWrites = debugDbWriteCountForTest;

      sw
        ..reset()
        ..start();
      resetDebugDbWriteCountForTest();
      await methods.deleteDownloadsByIds(allIds);
      final deleteMs = sw.elapsedMilliseconds;
      final deleteWrites = debugDbWriteCountForTest;

      // ignore: avoid_print
      print(
        'Bulk 100-comic benchmark: '
        'push=${pushMs}ms ($pushWrites writes), '
        'pause=${pauseMs}ms ($pauseWrites writes), '
        'resume=${resumeMs}ms ($resumeWrites writes), '
        'delete=${deleteMs}ms ($deleteWrites writes)',
      );

      expect(pushWrites, 1);
      expect(pauseWrites, 1);
      expect(resumeWrites, 1);
      expect(deleteWrites, 2);

      holdGate.complete();
      await waitForDownloadsIdle();
    },
  );

  test(
    'deleteDownloadsByIds preserves tagged and page-count-only comics across multiple origins in batched queries and tag-cache transactions',
    () async {
      const originA = 'https://mirror-a.test';
      const originB = 'https://mirror-b.test';
      host_config.host = originA;

      final now = DateTime.now().millisecondsSinceEpoch;
      // Pre-seed favoriteCount on 3001 to confirm bulk delete preserves it.
      await sharedComicTagCache.putMetadataBatch(
        originA,
        const <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          3001: (tags: <String>['OldTag'], pageCount: null, favoriteCount: 99),
        },
        nowMs: now,
      );

      final ids = <int>[];
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (var i = 0; i < 24; i++) {
          final id = 3001 + i;
          ids.add(id);
          final isTagged = i.isEven;
          // Spread across originA, originB, and empty host (fallback to originA).
          final rowHost = i % 3 == 0
              ? '$originA/'
              : (i % 3 == 1 ? '$originB/sub' : '');
          batch.insert('downloads', <String, Object?>{
            'id': id,
            'host': rowHost,
            'cover': '',
            'title': 'Bulk Meta $id',
            'tags_json': isTagged
                ? jsonEncode(<String>['Tag_$id', 'Common'])
                : '[]',
            'fetched_info': isTagged ? 1 : 0,
            'fetch_page': 0,
            'cover_download': 0,
            'cover_path': '',
            'page_count': 20 + i,
            'page_down': 0,
            'status': downloadStatusSuccess,
            'deleting': 0,
            'queue_order': i + 1,
            'created_at': now,
            'updated_at': now,
          });
        }
        await batch.commit(noResult: true);
      });

      resetDebugDownloadsSelectCountForTest();
      final upsertsBefore = debugRecommendTagCacheUpsertCount;

      await methods.deleteDownloadsByIds(ids);

      // Single chunked downloads SELECT (not 24 per-comic SELECTs).
      expect(debugDownloadsSelectCountForTest, 1);
      // At most 2 origins * (1 putMetadataBatch + 1 backfillPageCountBatch) = 4.
      expect(debugRecommendTagCacheUpsertCount - upsertsBefore, 4);
      expect((await downloads()).downloads, isEmpty);

      final verifier = ComicTagCache(
        maxEntries: maxUnifiedComicTagCacheEntries,
      );
      final hitsA = await verifier.lookupEntryBatchAsync(originA, const <int>[
        3001,
        3003,
        3004,
        3006,
      ], nowMs: now + 1000);
      // 3001 (originA, tagged) preserves tags, pageCount, and pre-existing favoriteCount=99.
      expect(hitsA[3001]?.tags, equals(const <String>['Tag_3001', 'Common']));
      expect(hitsA[3001]?.pageCount, 20);
      expect(hitsA[3001]?.favoriteCount, 99);
      expect(hitsA[3001]?.tagsFetched, isTrue);

      // 3003 (empty host -> fallback originA, tagged).
      expect(hitsA[3003]?.tags, equals(const <String>['Tag_3003', 'Common']));
      expect(hitsA[3003]?.pageCount, 22);
      expect(hitsA[3003]?.tagsFetched, isTrue);

      // 3004 (originA, page-count-only).
      expect(hitsA[3004]?.tags, isEmpty);
      expect(hitsA[3004]?.pageCount, 23);
      expect(hitsA[3004]?.tagsFetched, isFalse);

      // 3006 (empty host -> fallback originA, page-count-only).
      expect(hitsA[3006]?.tags, isEmpty);
      expect(hitsA[3006]?.pageCount, 25);
      expect(hitsA[3006]?.tagsFetched, isFalse);

      final hitsB = await verifier.lookupEntryBatchAsync(originB, const <int>[
        3002,
        3005,
      ], nowMs: now + 1000);
      // 3002 (originB, page-count-only).
      expect(hitsB[3002]?.tags, isEmpty);
      expect(hitsB[3002]?.pageCount, 21);
      expect(hitsB[3002]?.tagsFetched, isFalse);

      // 3005 (originB, tagged).
      expect(hitsB[3005]?.tags, equals(const <String>['Tag_3005', 'Common']));
      expect(hitsB[3005]?.pageCount, 24);
      expect(hitsB[3005]?.tagsFetched, isTrue);
    },
  );

  test(
    'resumeDownloadsByIds and resumePausedDownloads enqueue in queue_order with cover and page reconciliation and batched SELECTs',
    () async {
      final comics = <int, _FakeComic>{
        for (final id in const <int>[501, 502, 503, 504, 505, 506])
          id: _FakeComic(id: id, title: 'Queue $id', pageCount: 2),
      };
      source.comics.addAll(comics);

      // Pause 503 after cover + page 0 finish so we can delete those files on disk
      // and verify reconciliation during bulk resume.
      final p503Page1Started = Completer<void>();
      final p503Page1Gate = Completer<void>();
      source.onImageRequest = (String url) async {
        if (url == comics[503]!.pageUrl(1)) {
          if (!p503Page1Started.isCompleted) {
            p503Page1Started.complete();
          }
          await p503Page1Gate.future;
        }
      };

      // Enqueue in custom queue_order: 503, 501, 505, 502, 504, 506.
      await pushToDownloads(
        host: 'https://example.test',
        comics: <ComicSimple>[
          comics[503]!.toSimple(),
          comics[501]!.toSimple(),
          comics[505]!.toSimple(),
          comics[502]!.toSimple(),
          comics[504]!.toSimple(),
          comics[506]!.toSimple(),
        ],
      );
      await p503Page1Started.future;
      await methods.pauseDownloadById(503);
      await methods.pauseAllDownloads();
      await waitForDownloadsIdle();
      p503Page1Gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Delete comic 503's cover and page 0 files from disk to verify
      // cover/page reconciliation still runs in batched hydration.
      final dto503 = (await downloads()).downloads.firstWhere(
        (d) => d.id == 503,
      );
      expect(dto503.coverDownload, isTrue);
      expect(dto503.pageDown, 1);
      final coverFile503 = File(dto503.coverPath);
      expect(coverFile503.existsSync(), isTrue);
      coverFile503.deleteSync();
      final page0Path503 = (await downloadPages(id: 503)).pages[0].path;
      expect(File(page0Path503).existsSync(), isTrue);
      File(page0Path503).deleteSync();

      final coverCallsBefore503 = source.imageCalls[comics[503]!.coverUrl] ?? 0;
      final page0CallsBefore503 =
          source.imageCalls[comics[503]!.pageUrl(0)] ?? 0;

      // Track first image URL requested per comic during resume (thread=1).
      final firstRequestedComicOrder = <int>[];
      source.onImageRequest = (String url) async {
        for (final id in comics.keys) {
          if (url.contains('/comic_$id/')) {
            if (!firstRequestedComicOrder.contains(id)) {
              firstRequestedComicOrder.add(id);
            }
            break;
          }
        }
      };

      // 1. Resume subset [505, 501, 503] in scrambled input order -> must run in
      // queue_order [503, 501, 505] with 1 batched downloads SELECT.
      resetDebugDownloadsSelectCountForTest();
      await methods.resumeDownloadsByIds(const <int>[505, 501, 503]);
      expect(debugDownloadsSelectCountForTest, 1);
      await waitForDownloadsIdle();

      expect(firstRequestedComicOrder, equals(const <int>[503, 501, 505]));
      // Verify 503's deleted cover and page 0 were reconciled and re-downloaded.
      expect(source.imageCalls[comics[503]!.coverUrl], coverCallsBefore503 + 1);
      expect(
        source.imageCalls[comics[503]!.pageUrl(0)],
        page0CallsBefore503 + 1,
      );

      // 2. Resume remaining paused [502, 504, 506] via resumePausedDownloads ->
      // must run in queue_order [502, 504, 506] with 1 batched downloads SELECT.
      firstRequestedComicOrder.clear();
      resetDebugDownloadsSelectCountForTest();
      await methods.resumePausedDownloads();
      expect(debugDownloadsSelectCountForTest, 1);
      await waitForDownloadsIdle();

      expect(firstRequestedComicOrder, equals(const <int>[502, 504, 506]));
      final allDone = (await downloads()).downloads;
      expect(allDone.every((d) => d.status == downloadStatusSuccess), isTrue);
    },
  );

  test(
    'multi-chunk SQL IN boundary (>500 IDs) slices cleanly across push, pause, resume, early-stop, and delete',
    () async {
      const count = 501;
      final comicList = List<ComicSimple>.generate(
        count,
        (i) => ComicSimple(
          id: 4000 + i,
          cover: '',
          title: 'Chunked Comic $i',
          favouriteId: 0,
        ),
      );
      final allIds = comicList.map((c) => c.id).toList(growable: false);

      final holdGate = Completer<void>();
      configureDownloadManager(
        dataSource: DownloadDataSource(
          fetchComicInfo: ({required String host, required int id}) async {
            await holdGate.future;
            return const ComicInfoResult(
              comicInfo: ComicInfo(labels: [], tags: [], description: ''),
              uploader: Uploader(name: ''),
            );
          },
          fetchComicPages: ({required String host, required int id}) async {
            await holdGate.future;
            return const ComicPagesResult(pages: []);
          },
          cacheImage: source.toDataSource().cacheImage,
        ),
        maxRetryAttempts: 1,
        retryBaseDelay: Duration.zero,
      );

      // 1. pushToDownloads inserts all 501 comics across 2 chunks (500 + 1).
      await pushToDownloads(host: 'https://chunk.test', comics: comicList);
      expect((await downloads()).downloads.length, count);

      // 2. pauseDownloadsByIds pauses all 501 comics across 2 chunks.
      await methods.pauseDownloadsByIds(allIds);
      final afterPause = (await downloads()).downloads;
      expect(afterPause.length, count);
      expect(afterPause.every((d) => d.status == downloadStatusPaused), isTrue);

      // 3. resumeDownloadsByIds resumes all 501 comics across 2 chunks,
      // performing 2 batched downloads SELECTs (500 + 1) in hydration.
      resetDebugDownloadsSelectCountForTest();
      await methods.resumeDownloadsByIds(allIds);
      expect(debugDownloadsSelectCountForTest, 2);
      final afterResume = (await downloads()).downloads;
      expect(
        afterResume.every((d) => d.status == downloadStatusPending),
        isTrue,
      );

      // 4. Early stop while multi-chunk resume is in flight does not throw and
      // halts work cleanly.
      await methods.pauseDownloadsByIds(allIds);
      final resumeFuture = methods.resumeDownloadsByIds(allIds);
      await stopDownloads();
      await resumeFuture;

      // 5. deleteDownloadsByIds deletes all 501 comics across 2 chunks
      // (including 2 batched SELECTs for tag-cache preservation).
      resetDebugDownloadsSelectCountForTest();
      await methods.deleteDownloadsByIds(allIds);
      expect(debugDownloadsSelectCountForTest, 2);
      expect((await downloads()).downloads, isEmpty);

      holdGate.complete();
      await waitForDownloadsIdle();
    },
  );
}
