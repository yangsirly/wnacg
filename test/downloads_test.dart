import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/downloads.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/host.dart' as host_config;

/// Minimal valid image headers followed by distinctive payload bytes so tests
/// verify both magic-byte format detection and exact byte integrity.
final List<int> _jpegSample = <int>[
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

final List<int> _pngSample = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
];

final List<int> _webpSample = <int>[
  0x52,
  0x49,
  0x46,
  0x46,
  0x24,
  0x00,
  0x00,
  0x00,
  0x57,
  0x45,
  0x42,
  0x50,
  0x56,
  0x50,
  0x38,
  0x20,
];

class _FakeImageAsset {
  const _FakeImageAsset({
    required this.bytes,
    required this.width,
    required this.height,
    this.cacheFileName,
  });

  final List<int> bytes;
  final int width;
  final int height;
  final String? cacheFileName;
}

class _FakeComicSpec {
  const _FakeComicSpec({
    required this.simple,
    required this.info,
    required this.pages,
  });

  final ComicSimple simple;
  final ComicInfoResult info;
  final List<ComicPage> pages;
}

class _FakeDownloadSource {
  _FakeDownloadSource(this.cacheDir);

  final Directory cacheDir;
  final Map<int, _FakeComicSpec> comics = <int, _FakeComicSpec>{};
  final Map<String, _FakeImageAsset> images = <String, _FakeImageAsset>{};

  final Map<int, int> infoCalls = <int, int>{};
  final Map<int, int> pagesCalls = <int, int>{};
  final Map<String, int> imageCalls = <String, int>{};

  /// Number of initial failures to inject per image URL before succeeding.
  final Map<String, int> remainingImageFailures = <String, int>{};

  /// URLs that always fail until removed from this set.
  final Set<String> alwaysFailUrls = <String>{};

  /// Optional per-URL hook invoked inside [cacheImage] before returning.
  Future<void> Function(String url, int attempt)? onImageRequest;

  int currentInFlightImages = 0;
  int peakInFlightImages = 0;
  int _fileSeq = 0;

  DownloadDataSource toDataSource() {
    return DownloadDataSource(
      fetchComicInfo: _fetchComicInfo,
      fetchComicPages: _fetchComicPages,
      cacheImage: _cacheImage,
    );
  }

  void registerComic(_FakeComicSpec spec) {
    comics[spec.simple.id] = spec;
  }

  void registerImage(String url, _FakeImageAsset asset) {
    images[url] = asset;
  }

  Future<ComicInfoResult> _fetchComicInfo({
    required String host,
    required int id,
  }) async {
    infoCalls[id] = (infoCalls[id] ?? 0) + 1;
    final spec = comics[id];
    if (spec == null) {
      throw StateError('Unknown fake comic info: $id');
    }
    return spec.info;
  }

  Future<ComicPagesResult> _fetchComicPages({
    required String host,
    required int id,
  }) async {
    pagesCalls[id] = (pagesCalls[id] ?? 0) + 1;
    final spec = comics[id];
    if (spec == null) {
      throw StateError('Unknown fake comic pages: $id');
    }
    return ComicPagesResult(pages: spec.pages);
  }

  Future<CacheImageResult> _cacheImage({
    required String host,
    required String url,
  }) async {
    final attempt = (imageCalls[url] ?? 0) + 1;
    imageCalls[url] = attempt;

    currentInFlightImages++;
    if (currentInFlightImages > peakInFlightImages) {
      peakInFlightImages = currentInFlightImages;
    }

    try {
      if (onImageRequest != null) {
        await onImageRequest!(url, attempt);
      }

      if (alwaysFailUrls.contains(url)) {
        throw const SocketException('Simulated persistent network failure');
      }

      final rem = remainingImageFailures[url] ?? 0;
      if (rem > 0) {
        remainingImageFailures[url] = rem - 1;
        throw const SocketException('Simulated transient network failure');
      }

      final asset = images[url];
      if (asset == null) {
        throw StateError('Unknown fake image URL: $url');
      }

      if (!await cacheDir.exists()) {
        await cacheDir.create(recursive: true);
      }
      final name = asset.cacheFileName ?? 'cache_blob_${_fileSeq++}';
      final file = File(p.join(cacheDir.path, name));
      await file.writeAsBytes(asset.bytes, flush: true);

      return CacheImageResult(
        localPath: file.path,
        width: asset.width,
        height: asset.height,
      );
    } finally {
      currentInFlightImages--;
    }
  }
}

void main() {
  final tempDirs = <Directory>[];

  Future<Directory> createTempDir(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_dl_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  tearDown(() async {
    await stopDownloads();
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

  group('M4 downloads', () {
    test('persists and clamps concurrency thread count within 1..5', () async {
      final root = await createTempDir('threads_');
      await initStorage(root: root.path);

      final initial = await getDownloadThread();
      expect(initial, defaultDownloadThreadCount);
      expect(initial, inInclusiveRange(1, 5));

      for (final count in const <int>[1, 2, 3, 4, 5]) {
        await setDownloadThread(count: count);
        expect(await getDownloadThread(), count);
      }

      await setDownloadThread(count: 0);
      expect(await getDownloadThread(), 1);

      await setDownloadThread(count: -10);
      expect(await getDownloadThread(), 1);

      await setDownloadThread(count: 99);
      expect(await getDownloadThread(), 5);

      await setDownloadThread(count: 4);
      await stopDownloads();
      await closeStorage();
      await initStorage(root: root.path);
      expect(await getDownloadThread(), 4);
    });

    test(
      'downloads full comic into isolated dataDir folder with labels, progress, '
      'and intact offline files after cache deletion',
      () async {
        final root = await createTempDir('happy_root_');
        final fakeCacheDir = await createTempDir('happy_cache_');
        await initStorage(root: root.path);

        final source = _FakeDownloadSource(fakeCacheDir);
        const comic = ComicSimple(
          id: 1001,
          cover: 'https://img.test/1001/cover',
          title: '测试漫画: <非法文件名*?>',
          favouriteId: 0,
        );
        final coverBytes = <int>[..._jpegSample, 0xA1, 0xB2];
        final page0Bytes = <int>[..._pngSample, 0x01, 0x02];
        final page1Bytes = <int>[..._webpSample, 0x03, 0x04];
        final page2Bytes = <int>[..._jpegSample, 0x05, 0x06];

        source.registerComic(
          const _FakeComicSpec(
            simple: comic,
            info: ComicInfoResult(
              comicInfo: ComicInfo(
                labels: <String>['同人誌', '漢化'],
                tags: <String>['纯爱', '全彩', '短篇'],
                description: '离线阅读完整描述',
              ),
              uploader: Uploader(name: 'tester'),
            ),
            pages: <ComicPage>[
              ComicPage(caption: '001.png', url: 'https://img.test/1001/p0'),
              ComicPage(caption: '002.webp', url: 'https://img.test/1001/p1'),
              ComicPage(caption: '003.jpg', url: 'https://img.test/1001/p2'),
            ],
          ),
        );
        // Intentionally use extensionless cache filenames to verify magic-byte
        // format detection.
        source.registerImage(
          comic.cover,
          _FakeImageAsset(
            bytes: coverBytes,
            width: 300,
            height: 400,
            cacheFileName: 'hash_cover',
          ),
        );
        source.registerImage(
          'https://img.test/1001/p0',
          _FakeImageAsset(
            bytes: page0Bytes,
            width: 1200,
            height: 1600,
            cacheFileName: 'hash_p0',
          ),
        );
        source.registerImage(
          'https://img.test/1001/p1',
          _FakeImageAsset(
            bytes: page1Bytes,
            width: 1280,
            height: 1800,
            cacheFileName: 'hash_p1',
          ),
        );
        source.registerImage(
          'https://img.test/1001/p2',
          _FakeImageAsset(
            bytes: page2Bytes,
            width: 1000,
            height: 1400,
            cacheFileName: 'hash_p2',
          ),
        );

        configureDownloadManager(
          dataSource: source.toDataSource(),
          maxRetryAttempts: 3,
          retryBaseDelay: Duration.zero,
        );

        await pushToDownloads(
          host: 'https://www.cloudwn.shop',
          comics: const <ComicSimple>[comic, comic],
        );
        expect(await hasDownload(id: comic.id), isTrue);

        await waitForDownloadsIdle();
        expect(downloadBusy.value, isFalse);

        final listRes = await downloads();
        expect(listRes.downloads, hasLength(1));
        final dto = listRes.downloads.single;
        expect(dto.id, comic.id);
        expect(dto.host, 'https://www.cloudwn.shop');
        expect(dto.title, comic.title);
        expect(dto.status, downloadStatusSuccess);
        expect(dto.coverDownload, isTrue);
        expect(dto.fetchedInfo, isTrue);
        expect(dto.fetchPage, isTrue);
        expect(dto.pageCount, 3);
        expect(dto.pageDown, 3);
        expect(dto.deleting, isFalse);

        final expectedDownloadsRoot = p.join(
          dataDir.path,
          downloadsDirName,
          '${comic.id}',
        );
        expect(p.isWithin(expectedDownloadsRoot, dto.coverPath), isTrue);

        final infoDto = await downloadInfo(id: comic.id);
        expect(infoDto.status, downloadStatusSuccess);
        expect(infoDto.coverDownload, isTrue);
        expect(infoDto.pageCount, 3);
        expect(infoDto.pageDown, 3);
        expect(infoDto.labels, equals(<String>['同人誌', '漢化']));
        expect(infoDto.tags, equals(<String>['纯爱', '全彩', '短篇']));
        expect(infoDto.description, '离线阅读完整描述');

        final pagesRes = await downloadPages(id: comic.id);
        expect(pagesRes.pages, hasLength(3));
        expect(pagesRes.pages[0].format, 'png');
        expect(pagesRes.pages[0].width, 1200);
        expect(pagesRes.pages[0].height, 1600);
        expect(pagesRes.pages[0].caption, '001.png');
        expect(pagesRes.pages[1].format, 'webp');
        expect(pagesRes.pages[1].width, 1280);
        expect(pagesRes.pages[1].height, 1800);
        expect(pagesRes.pages[2].format, 'jpg');
        expect(pagesRes.pages[2].width, 1000);
        expect(pagesRes.pages[2].height, 1400);

        for (final page in pagesRes.pages) {
          expect(p.isWithin(expectedDownloadsRoot, page.path), isTrue);
        }

        // Delete the entire fake cache directory to verify offline files were
        // copied independently and remain completely intact.
        await fakeCacheDir.delete(recursive: true);

        expect(await File(dto.coverPath).readAsBytes(), equals(coverBytes));
        expect(
          await File(pagesRes.pages[0].path).readAsBytes(),
          equals(page0Bytes),
        );
        expect(
          await File(pagesRes.pages[1].path).readAsBytes(),
          equals(page1Bytes),
        );
        expect(
          await File(pagesRes.pages[2].path).readAsBytes(),
          equals(page2Bytes),
        );

        // Re-pushing a completed comic must be a no-op (no duplicate fetch).
        await pushToDownloads(
          host: 'https://www.cloudwn.shop',
          comics: const <ComicSimple>[comic],
        );
        await waitForDownloadsIdle();
        expect(source.infoCalls[comic.id], 1);
        expect(source.pagesCalls[comic.id], 1);
        expect(source.imageCalls[comic.cover], 1);
      },
    );

    test(
      'notifies downloadBusy ValueNotifier on active work and stays idle when '
      'resumeDownloads finds no pending tasks',
      () async {
        final root = await createTempDir('busy_root_');
        final fakeCacheDir = await createTempDir('busy_cache_');
        await initStorage(root: root.path);

        final source = _FakeDownloadSource(fakeCacheDir);
        const comic = ComicSimple(
          id: 2001,
          cover: '',
          title: 'Busy Notification Comic',
          favouriteId: 0,
        );
        source.registerComic(
          const _FakeComicSpec(
            simple: comic,
            info: ComicInfoResult(
              comicInfo: ComicInfo(
                labels: <String>[],
                tags: <String>[],
                description: '',
              ),
              uploader: Uploader(name: 'u'),
            ),
            pages: <ComicPage>[
              ComicPage(caption: 'p0', url: 'https://img.test/2001/p0'),
            ],
          ),
        );
        source.registerImage(
          'https://img.test/2001/p0',
          _FakeImageAsset(bytes: _pngSample, width: 100, height: 100),
        );

        final startedGate = Completer<void>();
        final releaseGate = Completer<void>();
        source.onImageRequest = (url, attempt) async {
          if (!startedGate.isCompleted) {
            startedGate.complete();
          }
          await releaseGate.future;
        };

        configureDownloadManager(
          dataSource: source.toDataSource(),
          retryBaseDelay: Duration.zero,
        );

        // Resume with empty DB should keep downloadBusy false.
        await resumeDownloads();
        expect(downloadBusy.value, isFalse);

        final transitions = <bool>[];
        void listener() => transitions.add(downloadBusy.value);
        downloadBusy.addListener(listener);
        addTearDown(() => downloadBusy.removeListener(listener));

        await pushToDownloads(
          host: 'https://www.cloudwn.shop',
          comics: const <ComicSimple>[comic],
        );
        await startedGate.future;
        expect(downloadBusy.value, isTrue);

        releaseGate.complete();
        await waitForDownloadsIdle();

        expect(downloadBusy.value, isFalse);
        expect(transitions, equals(<bool>[true, false]));

        // Resume after completion should keep downloadBusy false.
        await resumeDownloads();
        expect(downloadBusy.value, isFalse);
        expect(transitions, equals(<bool>[true, false]));
      },
    );

    test('supports finite retries, marks status=2 on exhausted retries, and '
        'resumes remaining pages via resetDownload', () async {
      final root = await createTempDir('retry_root_');
      final fakeCacheDir = await createTempDir('retry_cache_');
      await initStorage(root: root.path);
      await setDownloadThread(count: 1);

      final source = _FakeDownloadSource(fakeCacheDir);
      const comic = ComicSimple(
        id: 3001,
        cover: 'https://img.test/3001/cover',
        title: 'Retry Comic',
        favouriteId: 0,
      );
      source.registerComic(
        const _FakeComicSpec(
          simple: comic,
          info: ComicInfoResult(
            comicInfo: ComicInfo(
              labels: <String>['单行本'],
              tags: <String>['测试'],
              description: 'retry test',
            ),
            uploader: Uploader(name: 'u'),
          ),
          pages: <ComicPage>[
            ComicPage(caption: 'p0', url: 'https://img.test/3001/p0'),
            ComicPage(caption: 'p1', url: 'https://img.test/3001/p1'),
            ComicPage(caption: 'p2', url: 'https://img.test/3001/p2'),
          ],
        ),
      );
      source.registerImage(
        comic.cover,
        _FakeImageAsset(bytes: _jpegSample, width: 300, height: 400),
      );
      source.registerImage(
        'https://img.test/3001/p0',
        _FakeImageAsset(bytes: _pngSample, width: 800, height: 1200),
      );
      source.registerImage(
        'https://img.test/3001/p1',
        _FakeImageAsset(bytes: _webpSample, width: 800, height: 1200),
      );
      source.registerImage(
        'https://img.test/3001/p2',
        _FakeImageAsset(bytes: _jpegSample, width: 800, height: 1200),
      );

      // Page 0 fails twice transiently (recovers on 3rd attempt).
      source.remainingImageFailures['https://img.test/3001/p0'] = 2;
      // Page 1 fails persistently on first run.
      source.alwaysFailUrls.add('https://img.test/3001/p1');

      configureDownloadManager(
        dataSource: source.toDataSource(),
        maxRetryAttempts: 3,
        retryBaseDelay: Duration.zero,
      );

      await pushToDownloads(
        host: 'https://www.cloudwn.shop',
        comics: const <ComicSimple>[comic],
      );
      await waitForDownloadsIdle();

      // Verify finite retries: p0 succeeded on attempt 3, p1 stopped after 3.
      expect(source.imageCalls['https://img.test/3001/p0'], 3);
      expect(source.imageCalls['https://img.test/3001/p1'], 3);
      expect(downloadBusy.value, isFalse);

      final failedDto = (await downloads()).downloads.single;
      expect(failedDto.status, downloadStatusFailed);
      expect(failedDto.coverDownload, isTrue);
      expect(failedDto.pageCount, 3);
      expect(failedDto.pageDown, 1);

      final partialPages = (await downloadPages(id: comic.id)).pages;
      expect(partialPages[0].path, isNotEmpty);
      expect(await File(partialPages[0].path).exists(), isTrue);
      expect(partialPages[1].path, isEmpty);
      expect(partialPages[2].path, isEmpty);

      // Fix page 1 and reset failed downloads.
      source.alwaysFailUrls.remove('https://img.test/3001/p1');
      await resetDownload();
      await waitForDownloadsIdle();

      final doneDto = (await downloads()).downloads.single;
      expect(doneDto.status, downloadStatusSuccess);
      expect(doneDto.pageDown, 3);
      expect(doneDto.pageCount, 3);

      // Already-downloaded metadata, cover, and page 0 were NOT re-fetched.
      expect(source.infoCalls[comic.id], 1);
      expect(source.pagesCalls[comic.id], 1);
      expect(source.imageCalls[comic.cover], 1);
      expect(source.imageCalls['https://img.test/3001/p0'], 3);
      expect(source.imageCalls['https://img.test/3001/p1'], 4);
      expect(source.imageCalls['https://img.test/3001/p2'], 1);

      final finalPages = (await downloadPages(id: comic.id)).pages;
      for (final page in finalPages) {
        expect(await File(page.path).exists(), isTrue);
      }
    });

    test(
      'persists per-page progress across restart and repairs missing offline '
      'files on resumeDownloads',
      () async {
        final root = await createTempDir('resume_root_');
        final fakeCacheDir = await createTempDir('resume_cache_');
        await initStorage(root: root.path);
        await setDownloadThread(count: 1);

        final source = _FakeDownloadSource(fakeCacheDir);
        const comic = ComicSimple(
          id: 4001,
          cover: 'https://img.test/4001/cover',
          title: 'Resume Comic',
          favouriteId: 0,
        );
        source.registerComic(
          const _FakeComicSpec(
            simple: comic,
            info: ComicInfoResult(
              comicInfo: ComicInfo(
                labels: <String>['連載'],
                tags: <String>['冒险'],
                description: 'resume across restart',
              ),
              uploader: Uploader(name: 'u'),
            ),
            pages: <ComicPage>[
              ComicPage(caption: 'p0', url: 'https://img.test/4001/p0'),
              ComicPage(caption: 'p1', url: 'https://img.test/4001/p1'),
              ComicPage(caption: 'p2', url: 'https://img.test/4001/p2'),
              ComicPage(caption: 'p3', url: 'https://img.test/4001/p3'),
            ],
          ),
        );
        source.registerImage(
          comic.cover,
          _FakeImageAsset(bytes: _jpegSample, width: 300, height: 400),
        );
        for (var i = 0; i < 4; i++) {
          source.registerImage(
            'https://img.test/4001/p$i',
            _FakeImageAsset(
              bytes: <int>[..._pngSample, i],
              width: 900,
              height: 1300,
            ),
          );
        }

        final page2Started = Completer<void>();
        final page2Block = Completer<void>();
        source.onImageRequest = (url, attempt) async {
          if (url == 'https://img.test/4001/p2') {
            if (!page2Started.isCompleted) {
              page2Started.complete();
            }
            await page2Block.future;
          }
        };

        configureDownloadManager(
          dataSource: source.toDataSource(),
          retryBaseDelay: Duration.zero,
        );

        await pushToDownloads(
          host: 'https://www.cloudwn.shop',
          comics: const <ComicSimple>[comic],
        );
        await page2Started.future;

        // Verify pages 0 and 1 are already persisted while page 2 is blocked.
        final midDto = (await downloads()).downloads.single;
        expect(midDto.status, downloadStatusPending);
        expect(midDto.coverDownload, isTrue);
        expect(midDto.pageDown, 2);

        final midPages = (await downloadPages(id: comic.id)).pages;
        final page1Path = midPages[1].path;
        expect(await File(midPages[0].path).exists(), isTrue);
        expect(await File(page1Path).exists(), isTrue);

        // Simulate abrupt app stop + restart, and also delete page 1's local
        // file to verify disk reconciliation repairs missing files.
        await stopDownloads();
        if (!page2Block.isCompleted) {
          page2Block.completeError(
            const SocketException('Simulated shutdown abort'),
          );
        }
        await closeStorage();
        await File(page1Path).delete();

        // Reopen storage and clear the page 2 blocker.
        await initStorage(root: root.path);
        source.onImageRequest = null;

        await resumeDownloads();
        await waitForDownloadsIdle();

        final finalDto = (await downloads()).downloads.single;
        expect(finalDto.status, downloadStatusSuccess);
        expect(finalDto.pageCount, 4);
        expect(finalDto.pageDown, 4);

        // Metadata, cover, and intact page 0 were skipped on resume; missing
        // page 1 and unfinished pages 2 & 3 were fetched.
        expect(source.infoCalls[comic.id], 1);
        expect(source.pagesCalls[comic.id], 1);
        expect(source.imageCalls[comic.cover], 1);
        expect(source.imageCalls['https://img.test/4001/p0'], 1);
        expect(source.imageCalls['https://img.test/4001/p1'], 2);
        expect(source.imageCalls['https://img.test/4001/p3'], 1);

        final finalPages = (await downloadPages(id: comic.id)).pages;
        for (var i = 0; i < 4; i++) {
          final file = File(finalPages[i].path);
          expect(await file.exists(), isTrue);
          expect(await file.readAsBytes(), equals(<int>[..._pngSample, i]));
        }
      },
    );

    test(
      'cancels active download immediately during retry backoff and cleans '
      'files and database rows without affecting sibling downloads',
      () async {
        final root = await createTempDir('cancel_root_');
        final fakeCacheDir = await createTempDir('cancel_cache_');
        await initStorage(root: root.path);
        await setDownloadThread(count: 2);

        final source = _FakeDownloadSource(fakeCacheDir);
        const comicA = ComicSimple(
          id: 5001,
          cover: 'https://img.test/5001/cover',
          title: 'Cancel Me',
          favouriteId: 0,
        );
        const comicB = ComicSimple(
          id: 5002,
          cover: 'https://img.test/5002/cover',
          title: 'Keep Me',
          favouriteId: 0,
        );

        source.registerComic(
          const _FakeComicSpec(
            simple: comicA,
            info: ComicInfoResult(
              comicInfo: ComicInfo(
                labels: <String>[],
                tags: <String>[],
                description: 'A',
              ),
              uploader: Uploader(name: 'u'),
            ),
            pages: <ComicPage>[
              ComicPage(caption: 'a0', url: 'https://img.test/5001/p0'),
              ComicPage(caption: 'a1', url: 'https://img.test/5001/p1'),
            ],
          ),
        );
        source.registerComic(
          const _FakeComicSpec(
            simple: comicB,
            info: ComicInfoResult(
              comicInfo: ComicInfo(
                labels: <String>[],
                tags: <String>[],
                description: 'B',
              ),
              uploader: Uploader(name: 'u'),
            ),
            pages: <ComicPage>[
              ComicPage(caption: 'b0', url: 'https://img.test/5002/p0'),
            ],
          ),
        );

        source.registerImage(
          comicA.cover,
          _FakeImageAsset(bytes: _jpegSample, width: 300, height: 400),
        );
        source.registerImage(
          'https://img.test/5001/p0',
          _FakeImageAsset(bytes: _pngSample, width: 600, height: 800),
        );
        source.registerImage(
          'https://img.test/5001/p1',
          _FakeImageAsset(bytes: _pngSample, width: 600, height: 800),
        );
        source.registerImage(
          comicB.cover,
          _FakeImageAsset(bytes: _jpegSample, width: 300, height: 400),
        );
        source.registerImage(
          'https://img.test/5002/p0',
          _FakeImageAsset(bytes: _webpSample, width: 600, height: 800),
        );

        // Force comic A's page 0 into a 30-second retry backoff delay so we can
        // verify deleteDownloadById cancels backoff immediately.
        source.alwaysFailUrls.add('https://img.test/5001/p0');
        final aFirstFailureTriggered = Completer<void>();
        source.onImageRequest = (url, attempt) async {
          if (url == 'https://img.test/5001/p0' &&
              !aFirstFailureTriggered.isCompleted) {
            aFirstFailureTriggered.complete();
          }
        };

        configureDownloadManager(
          dataSource: source.toDataSource(),
          maxRetryAttempts: 3,
          retryBaseDelay: const Duration(seconds: 30),
        );

        await pushToDownloads(
          host: 'https://www.cloudwn.shop',
          comics: const <ComicSimple>[comicA, comicB],
        );
        await aFirstFailureTriggered.future;
        // Let the failure enter backoff sleep.
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final sw = Stopwatch()..start();
        await deleteDownloadById(id: comicA.id);
        sw.stop();

        // Must cancel immediately, nowhere near the 30-second backoff delay.
        expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
        expect(await hasDownload(id: comicA.id), isFalse);
        expect(
          await Directory(
            p.join(dataDir.path, downloadsDirName, '${comicA.id}'),
          ).exists(),
          isFalse,
        );
        expect((await downloadPages(id: comicA.id)).pages, isEmpty);

        // Sibling comic B still completes cleanly.
        await waitForDownloadsIdle();
        expect(downloadBusy.value, isFalse);

        final remaining = (await downloads()).downloads;
        expect(remaining, hasLength(1));
        expect(remaining.single.id, comicB.id);
        expect(remaining.single.status, downloadStatusSuccess);

        // Deleting a completed download removes files and DB rows; deleting a
        // non-existent ID is a safe no-op.
        await deleteDownloadById(id: comicB.id);
        await deleteDownloadById(id: 999999);
        expect(await hasDownload(id: comicB.id), isFalse);
        expect((await downloads()).downloads, isEmpty);
        expect(
          await Directory(
            p.join(dataDir.path, downloadsDirName, '${comicB.id}'),
          ).exists(),
          isFalse,
        );
      },
    );

    test('enforces configured concurrency (1..5) across multiple comics and '
        'responds to dynamic concurrency increase', () async {
      final root = await createTempDir('conc_root_');
      final fakeCacheDir = await createTempDir('conc_cache_');
      await initStorage(root: root.path);

      Future<int> runBatchWithConcurrency(int threads, int baseId) async {
        await setDownloadThread(count: threads);
        final source = _FakeDownloadSource(fakeCacheDir);
        final comics = <ComicSimple>[];
        for (var c = 0; c < 3; c++) {
          final id = baseId + c;
          final simple = ComicSimple(
            id: id,
            cover: '',
            title: 'Conc $id',
            favouriteId: 0,
          );
          comics.add(simple);
          final pages = <ComicPage>[
            for (var pIdx = 0; pIdx < 4; pIdx++)
              ComicPage(caption: 'p$pIdx', url: 'https://img.test/$id/p$pIdx'),
          ];
          source.registerComic(
            _FakeComicSpec(
              simple: simple,
              info: const ComicInfoResult(
                comicInfo: ComicInfo(
                  labels: <String>[],
                  tags: <String>[],
                  description: '',
                ),
                uploader: Uploader(name: 'u'),
              ),
              pages: pages,
            ),
          );
          for (final page in pages) {
            source.registerImage(
              page.url,
              _FakeImageAsset(bytes: _jpegSample, width: 400, height: 600),
            );
          }
        }

        source.onImageRequest = (url, attempt) async {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        };

        configureDownloadManager(
          dataSource: source.toDataSource(),
          retryBaseDelay: Duration.zero,
        );

        await pushToDownloads(host: 'https://www.cloudwn.shop', comics: comics);
        await waitForDownloadsIdle();

        for (final comic in comics) {
          final info = await downloadInfo(id: comic.id);
          expect(info.status, downloadStatusSuccess);
          expect(info.pageDown, 4);
        }
        return source.peakInFlightImages;
      }

      final peak1 = await runBatchWithConcurrency(1, 6100);
      expect(peak1, 1);

      final peak3 = await runBatchWithConcurrency(3, 6200);
      expect(peak3, greaterThan(1));
      expect(peak3, lessThanOrEqualTo(3));

      final peak5 = await runBatchWithConcurrency(5, 6300);
      expect(peak5, greaterThan(3));
      expect(peak5, lessThanOrEqualTo(5));

      // Dynamic concurrency increase: start at 1 with first page held on a
      // gate, raise to 3 mid-flight, and verify 2 more requests enter
      // concurrently while the first is still held.
      await setDownloadThread(count: 1);
      final dynSource = _FakeDownloadSource(fakeCacheDir);
      const dynComic = ComicSimple(
        id: 6400,
        cover: '',
        title: 'Dynamic Concurrency',
        favouriteId: 0,
      );
      dynSource.registerComic(
        const _FakeComicSpec(
          simple: dynComic,
          info: ComicInfoResult(
            comicInfo: ComicInfo(
              labels: <String>[],
              tags: <String>[],
              description: '',
            ),
            uploader: Uploader(name: 'u'),
          ),
          pages: <ComicPage>[
            ComicPage(caption: 'p0', url: 'https://img.test/6400/p0'),
            ComicPage(caption: 'p1', url: 'https://img.test/6400/p1'),
            ComicPage(caption: 'p2', url: 'https://img.test/6400/p2'),
          ],
        ),
      );
      for (var i = 0; i < 3; i++) {
        dynSource.registerImage(
          'https://img.test/6400/p$i',
          _FakeImageAsset(bytes: _pngSample, width: 200, height: 300),
        );
      }

      final firstEntered = Completer<void>();
      final threeConcurrent = Completer<void>();
      final releaseAll = Completer<void>();
      dynSource.onImageRequest = (url, attempt) async {
        if (!firstEntered.isCompleted) {
          firstEntered.complete();
        }
        if (dynSource.currentInFlightImages >= 3 &&
            !threeConcurrent.isCompleted) {
          threeConcurrent.complete();
        }
        await releaseAll.future;
      };

      configureDownloadManager(
        dataSource: dynSource.toDataSource(),
        retryBaseDelay: Duration.zero,
      );

      await pushToDownloads(
        host: 'https://www.cloudwn.shop',
        comics: const <ComicSimple>[dynComic],
      );
      await firstEntered.future;
      expect(dynSource.currentInFlightImages, 1);

      await setDownloadThread(count: 3);
      await threeConcurrent.future.timeout(const Duration(seconds: 5));
      expect(dynSource.currentInFlightImages, 3);

      releaseAll.complete();
      await waitForDownloadsIdle();
      expect(
        (await downloadInfo(id: dynComic.id)).status,
        downloadStatusSuccess,
      );
    });

    test(
      'batches page inserts, flushes chunked page completions accurately, and discards buffered completions on delete',
      () async {
        final root = await createTempDir('wnacg_dl_batch_');
        final fakeCacheDir = await createTempDir('wnacg_dl_batch_cache_');
        await initStorage(root: root.path);
        await setDownloadThread(count: 4);

        final source = _FakeDownloadSource(fakeCacheDir);
        const totalPages = 35;
        const comic = ComicSimple(
          id: 6500,
          cover: '',
          title: 'Chunked Batch Comic',
          favouriteId: 0,
        );
        source.registerComic(
          _FakeComicSpec(
            simple: comic,
            info: const ComicInfoResult(
              comicInfo: ComicInfo(
                labels: <String>[],
                tags: <String>[],
                description: '35 pages chunked flush test',
              ),
              uploader: Uploader(name: 'u'),
            ),
            pages: <ComicPage>[
              for (var i = 0; i < totalPages; i++)
                ComicPage(caption: 'p$i', url: 'https://img.test/6500/p$i'),
            ],
          ),
        );
        for (var i = 0; i < totalPages; i++) {
          source.registerImage(
            'https://img.test/6500/p$i',
            _FakeImageAsset(
              bytes: <int>[..._pngSample, i % 256],
              width: 800,
              height: 1200,
            ),
          );
        }

        configureDownloadManager(
          dataSource: source.toDataSource(),
          retryBaseDelay: Duration.zero,
        );

        await pushToDownloads(
          host: 'https://www.cloudwn.shop',
          comics: const <ComicSimple>[comic],
        );
        await waitForDownloadsIdle();

        final doneDto = (await downloadInfo(id: comic.id));
        expect(doneDto.status, downloadStatusSuccess);
        expect(doneDto.pageCount, totalPages);
        expect(doneDto.pageDown, totalPages);
        final persistedRows = await db.query(
          'download_pages',
          where: 'comic_id = ? AND status = ?',
          whereArgs: <Object?>[comic.id, downloadStatusSuccess],
        );
        expect(persistedRows.length, totalPages);

        // Verify failure flushes already-completed buffered pages before marking failed.
        await setDownloadThread(count: 1);
        const failComic = ComicSimple(
          id: 6501,
          cover: '',
          title: 'Flush On Failure',
          favouriteId: 0,
        );
        source.registerComic(
          const _FakeComicSpec(
            simple: failComic,
            info: ComicInfoResult(
              comicInfo: ComicInfo(
                labels: <String>[],
                tags: <String>[],
                description: 'desc',
              ),
              uploader: Uploader(name: 'u'),
            ),
            pages: <ComicPage>[
              ComicPage(caption: 'p0', url: 'https://img.test/6501/p0'),
              ComicPage(caption: 'p1', url: 'https://img.test/6501/p1'),
              ComicPage(caption: 'p2', url: 'https://img.test/6501/p2'),
            ],
          ),
        );
        source.registerImage(
          'https://img.test/6501/p0',
          _FakeImageAsset(bytes: _pngSample, width: 100, height: 100),
        );
        source.registerImage(
          'https://img.test/6501/p1',
          _FakeImageAsset(bytes: _pngSample, width: 100, height: 100),
        );
        source.alwaysFailUrls.add('https://img.test/6501/p2');

        configureDownloadManager(
          dataSource: source.toDataSource(),
          maxRetryAttempts: 1,
          retryBaseDelay: Duration.zero,
        );
        await pushToDownloads(
          host: 'https://www.cloudwn.shop',
          comics: const <ComicSimple>[failComic],
        );
        await waitForDownloadsIdle();

        final failedDto = await downloadInfo(id: failComic.id);
        expect(failedDto.status, downloadStatusFailed);
        expect(failedDto.pageDown, 2);
        final failedPersisted = await db.query(
          'download_pages',
          where: 'comic_id = ? AND status = ?',
          whereArgs: <Object?>[failComic.id, downloadStatusSuccess],
        );
        expect(failedPersisted.length, 2);

        // Verify deleteDownloadById discards buffered completions without writing.
        const delComic = ComicSimple(
          id: 6502,
          cover: '',
          title: 'Discard On Delete',
          favouriteId: 0,
        );
        source.registerComic(
          const _FakeComicSpec(
            simple: delComic,
            info: ComicInfoResult(
              comicInfo: ComicInfo(
                labels: <String>[],
                tags: <String>[],
                description: '',
              ),
              uploader: Uploader(name: 'u'),
            ),
            pages: <ComicPage>[
              ComicPage(caption: 'p0', url: 'https://img.test/6502/p0'),
              ComicPage(caption: 'p1', url: 'https://img.test/6502/p1'),
              ComicPage(caption: 'p2', url: 'https://img.test/6502/p2'),
            ],
          ),
        );
        for (var i = 0; i < 3; i++) {
          source.registerImage(
            'https://img.test/6502/p$i',
            _FakeImageAsset(bytes: _pngSample, width: 100, height: 100),
          );
        }
        final delPage1Started = Completer<void>();
        final delPage1Release = Completer<void>();
        source.onImageRequest = (url, attempt) async {
          if (url == 'https://img.test/6502/p1') {
            if (!delPage1Started.isCompleted) {
              delPage1Started.complete();
            }
            await delPage1Release.future;
          }
        };
        configureDownloadManager(
          dataSource: source.toDataSource(),
          maxRetryAttempts: 1,
          retryBaseDelay: Duration.zero,
        );
        await pushToDownloads(
          host: 'https://www.cloudwn.shop',
          comics: const <ComicSimple>[delComic],
        );
        await delPage1Started.future;
        await deleteDownloadById(id: delComic.id);
        if (!delPage1Release.isCompleted) {
          delPage1Release.complete();
        }
        await waitForDownloadsIdle();

        expect(await hasDownload(id: delComic.id), isFalse);
        final delPageRows = await db.query(
          'download_pages',
          where: 'comic_id = ?',
          whereArgs: <Object?>[delComic.id],
        );
        expect(delPageRows, isEmpty);
      },
    );

    test(
      'refreshes active mirror on retry, persists sanitized failure diagnostics, and clears errors on recovery',
      () async {
        final rootDir = await createTempDir('mirror_refresh_');
        final fakeCacheDir = await createTempDir('mirror_refresh_cache_');
        await initStorage(root: rootDir.path);
        final seenHosts = <String>[];
        var shouldFailInfo = true;
        final source = _FakeDownloadSource(fakeCacheDir);
        const comic = ComicSimple(
          id: 7101,
          cover: '',
          title: 'Mirror Refresh Comic',
          favouriteId: 0,
        );
        source.registerComic(
          const _FakeComicSpec(
            simple: comic,
            info: ComicInfoResult(
              comicInfo: ComicInfo(
                labels: <String>[],
                tags: <String>[],
                description: 'desc',
              ),
              uploader: Uploader(name: 'u'),
            ),
            pages: <ComicPage>[
              ComicPage(caption: 'p0', url: 'https://img.test/7101/p0'),
            ],
          ),
        );
        source.registerImage(
          'https://img.test/7101/p0',
          _FakeImageAsset(bytes: _jpegSample, width: 200, height: 300),
        );

        final baseDataSource = source.toDataSource();
        configureDownloadManager(
          dataSource: DownloadDataSource(
            fetchComicInfo: ({required String host, required int id}) async {
              seenHosts.add(host);
              if (shouldFailInfo) {
                throw const SocketException(
                  'Failed host lookup: stale.mirror.invalid '
                  'Cookie: session=SUPER_SECRET_TOKEN Authorization: Bearer XYZ',
                );
              }
              return baseDataSource.fetchComicInfo(host: host, id: id);
            },
            fetchComicPages: baseDataSource.fetchComicPages,
            cacheImage: baseDataSource.cacheImage,
          ),
          retryBaseDelay: Duration.zero,
        );

        host_config.host = 'https://stale.mirror.invalid';
        await pushToDownloads(
          host: 'https://stale.mirror.invalid',
          comics: const <ComicSimple>[comic],
        );
        await waitForDownloadsIdle();

        final failedInfo = await downloadInfo(id: comic.id);
        expect(failedInfo.status, downloadStatusFailed);
        expect(failedInfo.lastErrorCode, 'DNS_ERROR');
        expect(failedInfo.lastErrorHost, 'https://stale.mirror.invalid');
        expect(failedInfo.lastErrorMessage, isNotEmpty);
        expect(
          failedInfo.lastErrorMessage,
          isNot(contains('SUPER_SECRET_TOKEN')),
        );
        expect(failedInfo.lastErrorMessage, isNot(contains('Bearer')));
        expect(seenHosts.last, 'https://stale.mirror.invalid');

        // Switch active mirror and retry via resetDownload().
        shouldFailInfo = false;
        host_config.host = 'https://fresh.mirror.invalid';
        await resetDownload();
        await waitForDownloadsIdle();

        final recovered = await downloadInfo(id: comic.id);
        expect(recovered.status, downloadStatusSuccess);
        expect(recovered.host, 'https://fresh.mirror.invalid');
        expect(recovered.lastErrorCode, isEmpty);
        expect(recovered.lastErrorMessage, isEmpty);
        expect(recovered.lastErrorHost, isEmpty);
        expect(seenHosts.last, 'https://fresh.mirror.invalid');
      },
    );

    test(
      'Wi-Fi-only guard defers dispatch on mobile data, supports one-time mobile override, and auto-resumes on Wi-Fi reconnect',
      () async {
        final rootDir = await createTempDir('wifi_guard_');
        final fakeCacheDir = await createTempDir('wifi_guard_cache_');
        await initStorage(root: rootDir.path);
        final source = _FakeDownloadSource(fakeCacheDir);
        const comic1 = ComicSimple(
          id: 7201,
          cover: '',
          title: 'Wifi Guard Comic 1',
          favouriteId: 0,
        );
        const comic2 = ComicSimple(
          id: 7202,
          cover: '',
          title: 'Wifi Guard Comic 2',
          favouriteId: 0,
        );
        for (final comic in const <ComicSimple>[comic1, comic2]) {
          source.registerComic(
            _FakeComicSpec(
              simple: comic,
              info: const ComicInfoResult(
                comicInfo: ComicInfo(
                  labels: <String>[],
                  tags: <String>[],
                  description: '',
                ),
                uploader: Uploader(name: 'u'),
              ),
              pages: <ComicPage>[
                ComicPage(
                  caption: 'p0',
                  url: 'https://img.test/${comic.id}/p0',
                ),
              ],
            ),
          );
          source.registerImage(
            'https://img.test/${comic.id}/p0',
            _FakeImageAsset(bytes: _jpegSample, width: 200, height: 300),
          );
        }

        var imageRequests = 0;
        source.onImageRequest = (url, attempt) async {
          imageRequests++;
        };
        configureDownloadManager(
          dataSource: source.toDataSource(),
          retryBaseDelay: Duration.zero,
        );

        try {
          await feedNetwork.setDownloadOnlyWifi(true);
          feedNetwork.debugSetKind(FeedNetworkKind.mobile);

          await pushToDownloads(
            host: 'https://www.cloudwn.shop',
            comics: const <ComicSimple>[comic1],
          );
          await Future<void>.delayed(const Duration(milliseconds: 40));

          expect(downloadWaitingForWifi.value, isTrue);
          expect(downloadBusy.value, isFalse);
          expect(imageRequests, 0);

          // One-time mobile override drains comic1 and clears override after idle.
          allowMobileDownloadsOnce();
          await waitForDownloadsIdle();
          expect(
            (await downloadInfo(id: comic1.id)).status,
            downloadStatusSuccess,
          );
          expect(downloadWaitingForWifi.value, isFalse);
          expect(imageRequests, 1);

          // Subsequent download on mobile waits for Wi-Fi again.
          await pushToDownloads(
            host: 'https://www.cloudwn.shop',
            comics: const <ComicSimple>[comic2],
          );
          await Future<void>.delayed(const Duration(milliseconds: 40));
          expect(downloadWaitingForWifi.value, isTrue);
          expect(downloadBusy.value, isFalse);
          expect(imageRequests, 1);

          // Reconnecting to Wi-Fi auto-resumes comic2.
          feedNetwork.debugSetKind(FeedNetworkKind.wifi);
          await waitForDownloadsIdle();
          expect(
            (await downloadInfo(id: comic2.id)).status,
            downloadStatusSuccess,
          );
          expect(downloadWaitingForWifi.value, isFalse);
          expect(imageRequests, 2);
        } finally {
          feedNetwork.debugSetKind(null);
        }
      },
    );
  });
}
