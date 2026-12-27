import 'dart:async';
import 'dart:convert' show ascii, base64Decode;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' show Database;
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/backend/cache.dart';
import 'package:wnacg/backend/downloads.dart';
import 'package:wnacg/backend/offline.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/components/download_info_card.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/download_info_screen.dart';
import 'package:wnacg/screens/exports_screen.dart';

import '../tool/synthetic_png.dart';

const String _testSiteHost = 'https://www.cloudwn.shop';

// Standard 1x1 baseline RGB JPEG (SOF0 + EOI).
final Uint8List _sampleJpegBytes = Uint8List.fromList(
  base64Decode(
    '/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAP////////////////////////////////////////'
    '//////////////////////////////////////////////2wBDAf//////////////////////'
    '////////////////////////////////////////////////////////////////wAARCAABAA'
    'EDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAP/xAAUEAEAAAAAAAAAAAAAAAAAAAAA'
    '/8QAFAEBAAAAAAAAAAAAAAAAAAAAAP/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQ'
    'A/AJgA/9k=',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  late _FakeNetwork network;
  var offlineNetworkAttempts = 0;

  Future<Directory> createTempDir(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_offline_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  void switchToStrictOfflineNetwork() {
    offlineNetworkAttempts = 0;
    configureImageCacheForTest(
      httpClientFactory: () {
        offlineNetworkAttempts++;
        throw const SocketException('Simulated offline mode: network disabled');
      },
    );
  }

  Future<File> writeStorageFile(String relativePath, List<int> bytes) async {
    final file = File(p.join(dataDir.path, relativePath));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<void> seedDownload({
    required int id,
    String title = 'Offline Test Comic',
    String cover = 'https://img4.wnimg2.cfd/data/cover.png',
    int status = downloadStatusSuccess,
    int coverDownload = 1,
    int fetchedInfo = 1,
    int fetchPage = 1,
    int? pageCount,
    int? pageDown,
    int deleting = 0,
    String coverPath = '',
    List<_SeedPage> pages = const <_SeedPage>[],
  }) async {
    await db.insert('downloads', <String, Object?>{
      'id': id,
      'host': _testSiteHost,
      'cover': cover,
      'title': title,
      'status': status,
      'cover_download': coverDownload,
      'fetched_info': fetchedInfo,
      'fetch_page': fetchPage,
      'page_count': pageCount ?? pages.length,
      'page_down': pageDown ?? pages.length,
      'deleting': deleting,
      'cover_path': coverPath,
      'labels_json': '[]',
      'tags_json': '["测试标签"]',
      'description': 'Offline description',
      'created_at': 1000,
      'updated_at': 1000,
    });

    for (final page in pages) {
      await db.insert('download_pages', <String, Object?>{
        'comic_id': id,
        'page_index': page.pageIndex,
        'width': page.width,
        'height': page.height,
        'format': page.format,
        'path': page.path,
        'url': page.url,
        'caption': page.caption,
        'status': page.status,
      });
    }
  }

  setUpAll(() {
    HttpOverrides.global = _RejectAllNetworkOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  setUp(() {
    host_config.host = _testSiteHost;
    network = _FakeNetwork();
    offlineNetworkAttempts = 0;
    resetImageCacheForTest();
    resetDownloadManagerConfig();
    configureImageCacheForTest(
      httpClientFactory: network.createClient,
      connectionTimeout: const Duration(seconds: 5),
      requestTimeout: const Duration(seconds: 5),
    );
  });

  tearDown(() async {
    PaintingBinding.instance.imageCache.clear();
    await stopDownloads();
    resetDownloadManagerConfig();
    resetImageCacheForTest();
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

  group('Offline download image resolution after cache clear', () {
    test(
      'reads real downloaded cover and pages (PNG, JPEG, animated GIF) via '
      'wnacg-download:// after cleanAllCache while strictly offline',
      () async {
        final root = await createTempDir('e2e_');
        await initStorage(root: root.path);

        final coverPng = _createTestPng(width: 24, height: 36, seed: 1);
        final page0Png = _createTestPng(width: 40, height: 60, seed: 2);
        final page1Jpeg = _sampleJpegBytes;
        final page2Gif = _createAnimatedGif4x3TwoFrames();

        const comicId = 1001;
        const coverUrl = 'https://img4.wnimg2.cfd/data/1001/cover.png';
        const page0Url = 'https://img4.wnimg2.cfd/data/1001/001.png';
        const page1Url = 'https://img4.wnimg2.cfd/data/1001/002.jpg';
        const page2Url = 'https://img4.wnimg2.cfd/data/1001/003.gif';

        network.onRequest = (req) async {
          switch (req.uri.toString()) {
            case coverUrl:
              return _FakeResponseSpec.ok(coverPng, contentType: 'image/png');
            case page0Url:
              return _FakeResponseSpec.ok(page0Png, contentType: 'image/png');
            case page1Url:
              return _FakeResponseSpec.ok(page1Jpeg, contentType: 'image/jpeg');
            case page2Url:
              return _FakeResponseSpec.ok(page2Gif, contentType: 'image/gif');
            default:
              return _FakeResponseSpec.status(HttpStatus.notFound);
          }
        };

        configureDownloadManager(
          dataSource: DownloadDataSource(
            fetchComicInfo: ({required String host, required int id}) async {
              return const ComicInfoResult(
                comicInfo: ComicInfo(
                  labels: <String>['同人誌'],
                  tags: <String>['离线'],
                  description: 'Offline reading E2E test',
                ),
                uploader: Uploader(name: 'tester'),
              );
            },
            fetchComicPages: ({required String host, required int id}) async {
              return const ComicPagesResult(
                pages: <ComicPage>[
                  ComicPage(caption: 'page-0', url: page0Url),
                  ComicPage(caption: 'page-1', url: page1Url),
                  ComicPage(caption: 'page-2-gif', url: page2Url),
                ],
              );
            },
            cacheImage: ({required String host, required String url}) {
              return cacheImage(host: host, url: url);
            },
          ),
          maxRetryAttempts: 1,
          retryBaseDelay: Duration.zero,
        );

        await methods.pushToDownloads(const <ComicSimple>[
          ComicSimple(
            id: comicId,
            cover: coverUrl,
            title: 'Offline E2E Comic',
            favouriteId: 0,
          ),
        ]);
        await waitForDownloadsIdle();

        // Confirm cache directory was populated during download, then clear it.
        final cacheDir = Directory(p.join(dataDir.path, imageCacheDirName));
        expect(await cacheDir.exists(), isTrue);
        expect(await cacheDir.list().toList(), isNotEmpty);

        await methods.cleanAllCache();
        expect(await cacheDir.list().toList(), isEmpty);

        // Cut off network completely: any remote fallback must fail and count.
        switchToStrictOfflineNetwork();

        // Remote URL must now fail offline.
        await expectLater(
          methods.cacheImage(page0Url),
          throwsA(isA<ImageCacheException>()),
        );
        expect(offlineNetworkAttempts, 1);

        // Reset counter and verify offline wnacg-download:// never hits network.
        offlineNetworkAttempts = 0;

        final canonicalDownloadsDir = p.normalize(
          await Directory(p.join(dataDir.path, downloadsDirName))
              .resolveSymbolicLinks(),
        );

        // 1. Cover resolution via wnacg-download://cover/<id>.
        final coverRes = await methods.cacheImage(
          methods.offlineDownloadCoverUri(comicId),
        );
        expect(p.isWithin(canonicalDownloadsDir, coverRes.localPath), isTrue);
        expect(coverRes.width, 24);
        expect(coverRes.height, 36);
        expect(await File(coverRes.localPath).readAsBytes(), equals(coverPng));

        // 2. Page list resolution from SQLite tables using actual page_index.
        final offlinePages = await methods.offlineDownloadPages(comicId);
        expect(offlinePages.pages, hasLength(3));
        expect(
          offlinePages.pages.map((page) => page.url).toList(),
          equals(<String>[
            'wnacg-download://page/$comicId/0',
            'wnacg-download://page/$comicId/1',
            'wnacg-download://page/$comicId/2',
          ]),
        );
        expect(
          offlinePages.pages.map((page) => page.caption).toList(),
          equals(<String>['page-0', 'page-1', 'page-2-gif']),
        );

        // 3. Page 0 (PNG) preserves dimensions and bytes.
        final p0Res = await methods.cacheImage(offlinePages.pages[0].url);
        expect(p.isWithin(canonicalDownloadsDir, p0Res.localPath), isTrue);
        expect(p0Res.width, 40);
        expect(p0Res.height, 60);
        expect(await File(p0Res.localPath).readAsBytes(), equals(page0Png));

        // 4. Page 1 (JPEG) preserves dimensions and bytes.
        final p1Res = await methods.cacheImage(offlinePages.pages[1].url);
        expect(p.isWithin(canonicalDownloadsDir, p1Res.localPath), isTrue);
        expect(p1Res.width, 1);
        expect(p1Res.height, 1);
        expect(await File(p1Res.localPath).readAsBytes(), equals(page1Jpeg));

        // 5. Page 2 (2-frame animated GIF) preserves dimensions, bytes & frames.
        final p2Res = await methods.cacheImage(offlinePages.pages[2].url);
        expect(p.isWithin(canonicalDownloadsDir, p2Res.localPath), isTrue);
        expect(p2Res.width, 4);
        expect(p2Res.height, 3);
        final gifDiskBytes = await File(p2Res.localPath).readAsBytes();
        expect(gifDiskBytes, equals(page2Gif));

        final gifCodec = await ui.instantiateImageCodec(gifDiskBytes);
        try {
          expect(gifCodec.frameCount, 2);
          final firstFrame = await gifCodec.getNextFrame();
          expect(firstFrame.image.width, 4);
          expect(firstFrame.image.height, 3);
          firstFrame.image.dispose();
        } finally {
          gifCodec.dispose();
        }

        // 6. ComicImageProvider (used by Gallery & TwoPageGallery readers)
        // loads real downloaded bytes offline with zero network calls.
        final provider = ComicImageProvider(url: offlinePages.pages[0].url);
        final stream = provider.resolve(ImageConfiguration.empty);
        final sizeCompleter = Completer<({int width, int height})>();
        final listener = ImageStreamListener(
          (ImageInfo info, bool _) {
            if (!sizeCompleter.isCompleted) {
              sizeCompleter.complete((
                width: info.image.width,
                height: info.image.height,
              ));
            }
          },
          onError: (Object error, StackTrace? stackTrace) {
            if (!sizeCompleter.isCompleted) {
              sizeCompleter.completeError(error, stackTrace);
            }
          },
        );
        stream.addListener(listener);
        try {
          final dims = await sizeCompleter.future;
          expect(dims.width, 40);
          expect(dims.height, 60);
        } finally {
          stream.removeListener(listener);
        }

        expect(offlineNetworkAttempts, 0);
      },
    );

    test(
      'uses actual SQLite page_index order, supports relative downloads paths, '
      'and decodes dimensions when DB width/height are zero',
      () async {
        final root = await createTempDir('page_index_');
        await initStorage(root: root.path);
        switchToStrictOfflineNetwork();

        final pngA = _createTestPng(width: 18, height: 27, seed: 11);
        final pngB = _createTestPng(width: 22, height: 14, seed: 12);
        final pngC = _createTestPng(width: 30, height: 20, seed: 13);

        final f2 = await writeStorageFile('downloads/2002/pages/p2.png', pngA);
        await writeStorageFile('downloads/2002/pages/p5.png', pngB);
        final f10 =
            await writeStorageFile('downloads/2002/pages/p10.png', pngC);

        await seedDownload(
          id: 2002,
          coverDownload: 0,
          pages: <_SeedPage>[
            _SeedPage(
              pageIndex: 10,
              path: f10.path,
              width: 30,
              height: 20,
              caption: 'ten',
            ),
            _SeedPage(
              pageIndex: 2,
              path: f2.path,
              width: 0,
              height: 0,
              caption: 'two',
            ),
            const _SeedPage(
              pageIndex: 5,
              path: 'downloads/2002/pages/p5.png',
              width: 0,
              height: 0,
              caption: 'five',
            ),
          ],
        );

        final pagesResult = await methods.offlineDownloadPages(2002);
        expect(
          pagesResult.pages.map((page) => page.url).toList(),
          equals(<String>[
            'wnacg-download://page/2002/2',
            'wnacg-download://page/2002/5',
            'wnacg-download://page/2002/10',
          ]),
        );
        expect(
          pagesResult.pages.map((page) => page.caption).toList(),
          equals(<String>['two', 'five', 'ten']),
        );

        final res2 = await methods.cacheImage(pagesResult.pages[0].url);
        expect(res2.width, 18);
        expect(res2.height, 27);
        expect(await File(res2.localPath).readAsBytes(), equals(pngA));

        final res5 = await methods.cacheImage(pagesResult.pages[1].url);
        expect(res5.width, 22);
        expect(res5.height, 14);
        expect(await File(res5.localPath).readAsBytes(), equals(pngB));

        final res10 = await methods.cacheImage(pagesResult.pages[2].url);
        expect(res10.width, 30);
        expect(res10.height, 20);
        expect(await File(res10.localPath).readAsBytes(), equals(pngC));

        // Non-existent page_index must fail explicitly.
        await expectLater(
          methods.cacheImage(buildOfflineDownloadPageUri(2002, 0)),
          throwsA(isA<OfflineDownloadImageException>()),
        );
        expect(offlineNetworkAttempts, 0);
      },
    );

    test(
      'wraps SocketException from httpClientFactory into sanitized '
      'ImageCacheException while preserving stack trace',
      () async {
        final root = await createTempDir('factory_socket_');
        await initStorage(root: root.path);

        var factoryCalls = 0;
        configureImageCacheForTest(
          httpClientFactory: () {
            factoryCalls++;
            return _throwSensitiveOfflineSocketException();
          },
        );

        Object? caughtError;
        StackTrace? caughtStackTrace;
        try {
          await methods.cacheImage(
            'https://img4.wnimg2.cfd/data/9001/001.png'
            '?t=1700000001&sign=URL_SIG_SECRET&token=URL_TOK_SECRET#URL_FRAG',
          );
        } catch (error, stackTrace) {
          caughtError = error;
          caughtStackTrace = stackTrace;
        }

        expect(factoryCalls, 1);
        expect(caughtError, isA<ImageCacheException>());
        final cacheError = caughtError as ImageCacheException;
        expect(
          cacheError.uri?.toString(),
          equals('https://img4.wnimg2.cfd/data/9001/001.png'),
        );
        expect(cacheError.uri?.hasQuery, isFalse);
        expect(cacheError.uri?.hasFragment, isFalse);

        final serialized = <String>[
          cacheError.toString(),
          cacheError.message,
          if (cacheError.uri != null) cacheError.uri.toString(),
          if (cacheError.cause != null) cacheError.cause.toString(),
        ];
        const forbidden = <String>[
          'alice',
          'FACTORY_PASS',
          'FACTORY_SIG',
          'FACTORY_TOK',
          'URL_SIG_SECRET',
          'URL_TOK_SECRET',
          'URL_FRAG',
          'sign=',
          'token=',
        ];
        for (final text in serialized) {
          for (final secret in forbidden) {
            expect(
              text,
              isNot(contains(secret)),
              reason: 'ImageCacheException leaked "$secret" in "$text"',
            );
          }
        }

        expect(caughtStackTrace, isNotNull);
        expect(
          caughtStackTrace.toString(),
          contains('_throwSensitiveOfflineSocketException'),
        );
      },
    );
  });

  group('Incomplete downloads and uncompleted assets rejection', () {
    test(
      'rejects incomplete downloads, uncompleted pages/covers, and deleting '
      'entries explicitly without network fallback',
      () async {
        final root = await createTempDir('incomplete_');
        await initStorage(root: root.path);
        switchToStrictOfflineNetwork();

        final png = _createTestPng(width: 16, height: 16, seed: 21);
        final doneFile =
            await writeStorageFile('downloads/3001/pages/00000.png', png);
        final pendingFile =
            await writeStorageFile('downloads/3001/pages/00001.png', png);
        final coverFile =
            await writeStorageFile('downloads/3001/cover.png', png);

        // 1. Pending download with page 0 completed and page 1 still pending.
        await seedDownload(
          id: 3001,
          status: downloadStatusPending,
          coverDownload: 0,
          coverPath: coverFile.path,
          pageCount: 2,
          pageDown: 1,
          pages: <_SeedPage>[
            _SeedPage(
              pageIndex: 0,
              path: doneFile.path,
              width: 16,
              height: 16,
              status: downloadStatusSuccess,
            ),
            _SeedPage(
              pageIndex: 1,
              path: pendingFile.path,
              width: 16,
              height: 16,
              status: downloadStatusPending,
            ),
          ],
        );

        await expectLater(
          methods.offlineDownloadPages(3001),
          throwsA(isA<OfflineDownloadImageException>()),
        );
        // Uncompleted cover must fail even though a file exists on disk.
        await expectLater(
          methods.cacheImage(methods.offlineDownloadCoverUri(3001)),
          throwsA(isA<OfflineDownloadImageException>()),
        );
        // Uncompleted page must fail even though a file exists on disk.
        await expectLater(
          methods.cacheImage(buildOfflineDownloadPageUri(3001, 1)),
          throwsA(isA<OfflineDownloadImageException>()),
        );
        // Completed page row in DB is allowed directly.
        final completedPage = await methods.cacheImage(
          buildOfflineDownloadPageUri(3001, 0),
        );
        expect(completedPage.width, 16);
        expect(completedPage.height, 16);

        // 2. Failed download & failed page.
        final failedFile =
            await writeStorageFile('downloads/3002/pages/00000.png', png);
        await seedDownload(
          id: 3002,
          status: downloadStatusFailed,
          coverDownload: 0,
          pageCount: 1,
          pageDown: 0,
          pages: <_SeedPage>[
            _SeedPage(
              pageIndex: 0,
              path: failedFile.path,
              status: downloadStatusFailed,
            ),
          ],
        );
        await expectLater(
          methods.offlineDownloadPages(3002),
          throwsA(isA<OfflineDownloadImageException>()),
        );
        await expectLater(
          methods.cacheImage(buildOfflineDownloadPageUri(3002, 0)),
          throwsA(isA<OfflineDownloadImageException>()),
        );

        // 3. Deleting comic must reject both cover, page, and page list.
        final deletingCover =
            await writeStorageFile('downloads/3003/cover.png', png);
        final deletingPage =
            await writeStorageFile('downloads/3003/pages/00000.png', png);
        await seedDownload(
          id: 3003,
          status: downloadStatusSuccess,
          coverDownload: 1,
          coverPath: deletingCover.path,
          deleting: 1,
          pages: <_SeedPage>[
            _SeedPage(
              pageIndex: 0,
              path: deletingPage.path,
              width: 16,
              height: 16,
              status: downloadStatusSuccess,
            ),
          ],
        );
        await expectLater(
          methods.offlineDownloadPages(3003),
          throwsA(isA<OfflineDownloadImageException>()),
        );
        await expectLater(
          methods.cacheImage(methods.offlineDownloadCoverUri(3003)),
          throwsA(isA<OfflineDownloadImageException>()),
        );
        await expectLater(
          methods.cacheImage(buildOfflineDownloadPageUri(3003, 0)),
          throwsA(isA<OfflineDownloadImageException>()),
        );

        // 4. Inconsistent DB: status=1 and page_down=2, but only 1 page row.
        final inconsistentPage =
            await writeStorageFile('downloads/3004/pages/00000.png', png);
        await seedDownload(
          id: 3004,
          status: downloadStatusSuccess,
          pageCount: 2,
          pageDown: 2,
          pages: <_SeedPage>[
            _SeedPage(
              pageIndex: 0,
              path: inconsistentPage.path,
              width: 16,
              height: 16,
            ),
          ],
        );
        await expectLater(
          methods.offlineDownloadPages(3004),
          throwsA(isA<OfflineDownloadImageException>()),
        );

        expect(offlineNetworkAttempts, 0);
      },
    );
  });

  group('Security and path containment enforcement', () {
    test(
      'rejects malformed URIs, arbitrary external paths, path traversal, '
      'non-downloads files, symlinks, and missing or empty files',
      () async {
        final root = await createTempDir('security_root_');
        final externalDir = await createTempDir('security_external_');
        await initStorage(root: root.path);
        switchToStrictOfflineNetwork();

        final png = _createTestPng(width: 12, height: 12, seed: 31);
        final externalFile = File(p.join(externalDir.path, 'secret.png'));
        await externalFile.writeAsBytes(png, flush: true);

        final siblingOutsideDownloads =
            await writeStorageFile('image_cache/cached.png', png);
        final prefixEvilFile =
            await writeStorageFile('downloads_evil/4001/00000.png', png);
        final validPageFile =
            await writeStorageFile('downloads/4001/pages/00000.png', png);
        final emptyFile =
            await writeStorageFile('downloads/4001/pages/empty.png', <int>[]);
        final pagesDir = Directory(p.join(dataDir.path, 'downloads/4001/pages'));

        // Malformed / adversarial wnacg-download:// URIs.
        const rejectedOfflineUris = <String>[
          'wnacg-download:///etc/passwd',
          'wnacg-download://file/C:/Windows/win.ini',
          'wnacg-download://downloads/4001/pages/00000.png',
          'wnacg-download://page/4001/../../etc/passwd',
          'wnacg-download://page/4001/0?path=/etc/passwd',
          'wnacg-download://page/4001/0#frag',
          'wnacg-download://user@page/4001/0',
          'wnacg-download://page:443/4001/0',
          'wnacg-download://page/4001/%30',
          'wnacg-download://page/4001/-1',
          'wnacg-download://page/-1/0',
          'wnacg-download://page/04001/0',
          'wnacg-download://page/4001/0/',
          'wnacg-download://cover/4001/extra',
          'wnacg-download://cover/',
          'wnacg-download://unknown/4001',
          'wnacg-download:cover/4001',
          ' wnacg-download://cover/4001',
        ];
        for (final badUri in rejectedOfflineUris) {
          await expectLater(
            methods.cacheImage(badUri),
            throwsA(isA<OfflineDownloadImageException>()),
            reason: 'Expected "$badUri" to be rejected locally',
          );
        }

        // Arbitrary file:// URI must also be rejected with zero network calls.
        await expectLater(
          methods.cacheImage('file:///etc/passwd'),
          throwsA(isA<ImageCacheException>()),
        );

        // Adversarial paths written into DB rows.
        final symlinkPath =
            p.join(dataDir.path, 'downloads', '4001', 'pages', 'link.png');
        var symlinkCreated = false;
        try {
          await Link(symlinkPath).create(externalFile.path);
          symlinkCreated = true;
        } on FileSystemException {
          // Windows without Developer Mode / admin rights may disallow symlinks.
          symlinkCreated = false;
        }

        await seedDownload(
          id: 4001,
          coverDownload: 1,
          coverPath: externalFile.path,
          pages: <_SeedPage>[
            // 0: valid file inside downloads (baseline sanity check)
            _SeedPage(
              pageIndex: 0,
              path: validPageFile.path,
              width: 12,
              height: 12,
            ),
            // 1: external absolute file outside dataDir
            _SeedPage(
              pageIndex: 1,
              path: externalFile.path,
              width: 12,
              height: 12,
            ),
            // 2: internal SQLite database file inside dataDir
            _SeedPage(
              pageIndex: 2,
              path: p.join(dataDir.path, storageDbFileName),
              width: 12,
              height: 12,
            ),
            // 3: image_cache file inside dataDir but outside downloads/
            _SeedPage(
              pageIndex: 3,
              path: siblingOutsideDownloads.path,
              width: 12,
              height: 12,
            ),
            // 4: downloads_evil prefix-collision directory
            _SeedPage(
              pageIndex: 4,
              path: prefixEvilFile.path,
              width: 12,
              height: 12,
            ),
            // 5: relative traversal escaping downloads/
            const _SeedPage(
              pageIndex: 5,
              path: 'downloads/4001/../../image_cache/cached.png',
              width: 12,
              height: 12,
            ),
            // 6: traversal segment normalizing back into downloads/
            const _SeedPage(
              pageIndex: 6,
              path: 'downloads/4001/pages/../pages/00000.png',
              width: 12,
              height: 12,
            ),
            // 7: missing file inside downloads/
            _SeedPage(
              pageIndex: 7,
              path: p.join(dataDir.path, 'downloads', '4001', 'missing.png'),
              width: 12,
              height: 12,
            ),
            // 8: empty 0-byte file inside downloads/
            _SeedPage(
              pageIndex: 8,
              path: emptyFile.path,
              width: 12,
              height: 12,
            ),
            // 9: directory path instead of file
            _SeedPage(
              pageIndex: 9,
              path: pagesDir.path,
              width: 12,
              height: 12,
            ),
            if (symlinkCreated)
              _SeedPage(
                pageIndex: 10,
                path: symlinkPath,
                width: 12,
                height: 12,
              ),
          ],
        );

        // Baseline valid page succeeds.
        final okPage = await methods.cacheImage(
          buildOfflineDownloadPageUri(4001, 0),
        );
        expect(okPage.width, 12);
        expect(okPage.height, 12);

        // External cover path is rejected.
        await expectLater(
          methods.cacheImage(methods.offlineDownloadCoverUri(4001)),
          throwsA(isA<OfflineDownloadImageException>()),
        );

        // Every adversarial page path is rejected.
        final maxBadIndex = symlinkCreated ? 10 : 9;
        for (var idx = 1; idx <= maxBadIndex; idx++) {
          await expectLater(
            methods.cacheImage(buildOfflineDownloadPageUri(4001, idx)),
            throwsA(isA<OfflineDownloadImageException>()),
            reason: 'Expected adversarial DB path at page_index=$idx to fail',
          );
        }

        expect(offlineNetworkAttempts, 0);
      },
    );
  });

  group('UI widgets use offline wnacg-download:// cover and page paths', () {
    Future<void> pumpUntil(
      WidgetTester tester,
      bool Function() predicate, {
      int maxAttempts = 60,
      Duration stepDelay = const Duration(milliseconds: 25),
    }) async {
      for (var i = 0; i < maxAttempts; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(stepDelay);
        });
        await tester.pump();
        if (predicate()) {
          return;
        }
      }
    }

    Future<void> pumpUntilImageLoaded(WidgetTester tester) {
      return pumpUntil(
        tester,
        () => find.byType(Image).evaluate().isNotEmpty,
      );
    }

    Future<void> unmountAndDrainAsync(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    }

    testWidgets(
      'DownloadInfoCard, ExportsScreen, DownloadInfoScreen, and ComicImage '
      'load real files from downloads/ after cache clear while offline',
      (WidgetTester tester) async {
        const comicId = 5001;
        late ComicDownloadDto dto;
        late String canonicalCoverPath;
        late String canonicalPagePath;

        await tester.runAsync(() async {
          final root = await createTempDir('widgets_');
          await initStorage(root: root.path);

          final coverPng = _createTestPng(width: 28, height: 42, seed: 41);
          final pagePng = _createTestPng(width: 50, height: 75, seed: 42);
          final coverFile =
              await writeStorageFile('downloads/$comicId/cover.png', coverPng);
          final pageFile = await writeStorageFile(
            'downloads/$comicId/pages/00000.png',
            pagePng,
          );

          await seedDownload(
            id: comicId,
            title: 'Offline Widget Comic',
            cover: 'https://img4.wnimg2.cfd/data/5001/remote_cover.png',
            coverDownload: 1,
            coverPath: coverFile.path,
            pages: <_SeedPage>[
              _SeedPage(
                pageIndex: 0,
                path: pageFile.path,
                width: 50,
                height: 75,
                url: 'https://img4.wnimg2.cfd/data/5001/remote_p0.png',
                caption: 'page-0',
              ),
            ],
          );

          await methods.cleanAllCache();
          switchToStrictOfflineNetwork();

          dto = (await methods.downloads()).downloads.single;
          canonicalCoverPath = p.normalize(await coverFile.resolveSymbolicLinks());
          canonicalPagePath = p.normalize(await pageFile.resolveSymbolicLinks());
        });

        // 1. DownloadInfoCard (used by DownloadsScreen and ExportsScreen).
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: DownloadInfoCard(dto)),
          ),
        );
        await pumpUntilImageLoaded(tester);

        final cardComicImage =
            tester.widget<ComicImage>(find.byType(ComicImage));
        expect(
          cardComicImage.url,
          equals(methods.offlineDownloadCoverUri(comicId)),
        );
        expect(cardComicImage.url, isNot(equals(dto.cover)));

        expect(find.byType(Image), findsOneWidget);
        final cardImage = tester.widget<Image>(find.byType(Image));
        expect(cardImage.image, isA<ResizeImage>());
        final cardProvider = (cardImage.image as ResizeImage).imageProvider;
        expect(cardProvider, isA<FileImage>());
        expect(
          p.normalize((cardProvider as FileImage).file.path),
          equals(canonicalCoverPath),
        );

        // 2. ExportsScreen uses DownloadInfoCard with wnacg-download:// cover.
        await tester.pumpWidget(
          const MaterialApp(home: ExportsScreen()),
        );
        await pumpUntilImageLoaded(tester);

        final exportComicImage =
            tester.widget<ComicImage>(find.byType(ComicImage));
        expect(
          exportComicImage.url,
          equals(methods.offlineDownloadCoverUri(comicId)),
        );
        expect(find.byType(Image), findsOneWidget);
        final exportImage = tester.widget<Image>(find.byType(Image));
        expect(exportImage.image, isA<ResizeImage>());
        final exportProvider = (exportImage.image as ResizeImage).imageProvider;
        expect(exportProvider, isA<FileImage>());
        expect(
          p.normalize((exportProvider as FileImage).file.path),
          equals(canonicalCoverPath),
        );

        // Seed reading progress before mounting DownloadInfoScreen so the test
        // also waits for loadViewLog to settle without leaving any pending Timer.
        await tester.runAsync(() async {
          await methods.updateViewLog(comicId, 1);
        });

        // 3. DownloadInfoScreen renders cover via wnacg-download:// cover URI.
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: DownloadInfoScreen(dto),
          ),
        );
        await tester.pump();
        await pumpUntil(
          tester,
          () =>
              find.byType(Image).evaluate().isNotEmpty &&
              find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty &&
              find.byKey(const Key('CONTINUE_READ_BUTTON')).evaluate().isNotEmpty,
        );

        final detailCover = tester.widget<HorizontalStretchComicImage>(
          find.byType(HorizontalStretchComicImage),
        );
        expect(
          detailCover.url,
          equals(methods.offlineDownloadCoverUri(comicId)),
        );
        expect(find.byKey(const Key('READ_BUTTON')), findsOneWidget);
        expect(find.byKey(const Key('CONTINUE_READ_BUTTON')), findsOneWidget);
        expect(find.byType(Image), findsOneWidget);
        final detailImage = tester.widget<Image>(find.byType(Image));
        expect(detailImage.image, isA<ResizeImage>());
        final detailProvider = (detailImage.image as ResizeImage).imageProvider;
        expect(detailProvider, isA<FileImage>());
        expect(
          p.normalize((detailProvider as FileImage).file.path),
          equals(canonicalCoverPath),
        );

        // 4. ComicImage (used by WebToon & WebToonFreeZoom readers) reports
        // real width/height via onTrueSize and loads the local downloaded page.
        Size? reportedSize;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicImage(
                url: buildOfflineDownloadPageUri(comicId, 0),
                width: 100,
                height: 150,
                onTrueSize: (Size size) {
                  reportedSize = size;
                },
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.byType(Image).evaluate().isNotEmpty && reportedSize != null,
        );

        expect(reportedSize, equals(const Size(50, 75)));
        expect(find.byType(Image), findsOneWidget);
        final readerPageImage = tester.widget<Image>(find.byType(Image));
        expect(readerPageImage.image, isA<FileImage>());
        expect(
          p.normalize((readerPageImage.image as FileImage).file.path),
          equals(canonicalPagePath),
        );

        // Unmount widget tree before tearDown closes SQLite and deletes files.
        await unmountAndDrainAsync(tester);

        expect(tester.takeException(), isNull);
        expect(offlineNetworkAttempts, 0);
      },
    );

    testWidgets(
      'DownloadInfoScreen refreshes view position on didPopNext and handles '
      'immediate dispose without pending timers or setState errors',
      (WidgetTester tester) async {
        const comicId = 5002;
        late ComicDownloadDto dto;

        await tester.runAsync(() async {
          final root = await createTempDir('download_info_lifecycle_');
          await initStorage(root: root.path);

          final coverPng = _createTestPng(width: 24, height: 36, seed: 51);
          final coverFile =
              await writeStorageFile('downloads/$comicId/cover.png', coverPng);
          await seedDownload(
            id: comicId,
            title: 'Lifecycle Test Comic',
            coverDownload: 1,
            coverPath: coverFile.path,
          );
          switchToStrictOfflineNetwork();
          dto = (await methods.downloads()).downloads.single;
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: DownloadInfoScreen(dto),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.byType(Image).evaluate().isNotEmpty &&
              find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );
        expect(find.byKey(const Key('CONTINUE_READ_BUTTON')), findsNothing);

        // Push and pop a route to trigger RouteAware.didPopNext().
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        unawaited(
          navigator.push<void>(
            PageRouteBuilder<void>(
              transitionDuration: Duration.zero,
              reverseTransitionDuration: Duration.zero,
              pageBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pump();

        await tester.runAsync(() async {
          await methods.updateViewLog(comicId, 3);
        });

        navigator.pop();
        await tester.pump();
        await pumpUntil(
          tester,
          () =>
              find.byKey(const Key('CONTINUE_READ_BUTTON')).evaluate().isNotEmpty,
        );
        expect(find.byKey(const Key('CONTINUE_READ_BUTTON')), findsOneWidget);

        // Re-mount and dispose immediately while initState async work is running.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: DownloadInfoScreen(dto),
          ),
        );
        await unmountAndDrainAsync(tester);

        expect(tester.takeException(), isNull);
        expect(offlineNetworkAttempts, 0);
      },
    );
  });

  group('Official AI color CDN transport policy', () {
    test(
      'accepts novel public HTTPS CDNs, preserves signed URLs, and checks redirects',
      () async {
        final root = await createTempDir('ai_color_cdn_');
        await initStorage(root: root.path);

        const signedUrl =
            'https://images.new-cdn.example/color/001.webp?sig=KEEP%2FTHIS&expires=999';
        const redirectUrl =
            'https://edge.other-cdn.example/final.webp?sig=KEEP%2FTHIS&expires=999';
        final requests = <_RecordedRequest>[];
        void expectNoAccountHeaders(_RecordedRequest request) {
          expect(
            request.headers.keys.toSet(),
            equals(<String>{
              HttpHeaders.acceptHeader,
              HttpHeaders.refererHeader,
              HttpHeaders.userAgentHeader,
            }),
            reason: 'Unexpected account-bearing header on ${request.uri}',
          );
          expect(request.headers[HttpHeaders.authorizationHeader], isNull);
          expect(request.headers[HttpHeaders.cookieHeader], isNull);
        }

        network.onRequest = (request) async {
          requests.add(request);
          if (request.uri.toString() == signedUrl) {
            return const _FakeResponseSpec(
              statusCode: HttpStatus.found,
              headers: <String, List<String>>{
                HttpHeaders.locationHeader: <String>[redirectUrl],
              },
            );
          }
          if (request.uri.toString() == redirectUrl) {
            return _FakeResponseSpec.ok(
              _sampleJpegBytes,
              contentType: 'image/jpeg',
            );
          }
          throw StateError('Unexpected AI color request: ${request.uri}');
        };

        final check = validateAiColorImageUrl(
          signedUrl,
          siteHost: _testSiteHost,
        );
        expect(check.allowed, isTrue);
        expect(check.normalizedUrl, signedUrl);
        expect(
          (await cacheImage(
            host: _testSiteHost,
            url: signedUrl,
            allowAiColorSource: true,
          )).localPath,
          isNotEmpty,
        );
        expect(
          requests.map((_RecordedRequest request) => request.uri.toString()),
          <String>[signedUrl, redirectUrl],
        );
        for (final request in requests) {
          expectNoAccountHeaders(request);
        }
        expect(
          requests.map((_RecordedRequest request) => request.uri.query),
          <String>[
            'sig=KEEP%2FTHIS&expires=999',
            'sig=KEEP%2FTHIS&expires=999',
          ],
        );

        const protocolRelativeInput =
            '//images.new-cdn.example/color/003.webp?sig=KEEP%2FRELATIVE';
        const protocolRelativeUrl =
            'https://images.new-cdn.example/color/003.webp?sig=KEEP%2FRELATIVE';
        final protocolRelativeRequests = <_RecordedRequest>[];
        network.onRequest = (request) async {
          protocolRelativeRequests.add(request);
          return _FakeResponseSpec.ok(
            _sampleJpegBytes,
            contentType: 'image/jpeg',
          );
        };
        final protocolRelativeCheck = validateAiColorImageUrl(
          protocolRelativeInput,
          siteHost: _testSiteHost,
        );
        expect(protocolRelativeCheck.allowed, isTrue);
        expect(protocolRelativeCheck.normalizedUrl, protocolRelativeUrl);
        await cacheImage(
          host: _testSiteHost,
          url: protocolRelativeInput,
          allowAiColorSource: true,
        );
        expect(protocolRelativeRequests, hasLength(1));
        expect(
          protocolRelativeRequests.single.uri.toString(),
          protocolRelativeUrl,
        );
        expectNoAccountHeaders(protocolRelativeRequests.single);

        final unsafeRedirect =
            'https://images.new-cdn.example/color/002.webp?sig=KEEP';
        network.onRequest = (request) async => const _FakeResponseSpec(
              statusCode: HttpStatus.found,
              headers: <String, List<String>>{
                HttpHeaders.locationHeader: <String>[
                  'https://127.0.0.1/private.webp',
                ],
              },
            );
        await expectLater(
          cacheImage(
            host: _testSiteHost,
            url: unsafeRedirect,
            allowAiColorSource: true,
          ),
          throwsA(isA<ImageCacheException>()),
        );

        await expectLater(
          cacheImage(host: _testSiteHost, url: signedUrl),
          throwsA(isA<ImageCacheException>()),
        );
        expect(
          validateAiColorImageUrl(
            'http://brand-new-cdn.example/color.jpg',
            siteHost: _testSiteHost,
          ).blockReason,
          AiColorImageBlockReason.invalidOrNonHttpsUrl,
        );
      },
    );
  });

  group('Offline resolver query, root cache, and header probe optimizations', () {
    test(
      'resolves offline page in 1 SQLite query and preserves exact error precedence',
      () async {
        final root = await createTempDir('single_query_');
        await initStorage(root: root.path);
        final comicDir = Directory(
          p.join(dataDir.path, downloadsDirName, '7001'),
        );
        await comicDir.create(recursive: true);
        final pageFile = File(p.join(comicDir.path, '0.png'));
        await pageFile.writeAsBytes(
          encodeSeededRgbPng(width: 120, height: 180),
          flush: true,
        );

        await db.insert('downloads', <String, Object?>{
          'id': 7001,
          'title': 'Single Query Comic',
          'cover': 'https://img.example/7001.png',
          'cover_path': '',
          'cover_download': 0,
          'status': downloadStatusSuccess,
          'fetch_page': 1,
          'page_count': 2,
          'page_down': 1,
          'deleting': 0,
          'created_at': 1,
        });
        await db.insert('download_pages', <String, Object?>{
          'comic_id': 7001,
          'page_index': 0,
          'caption': 'p0',
          'url': 'https://img.example/p0.png',
          'width': 120,
          'height': 180,
          'path': pageFile.path,
          'status': downloadStatusSuccess,
        });
        await db.insert('download_pages', <String, Object?>{
          'comic_id': 7001,
          'page_index': 1,
          'caption': 'p1',
          'url': 'https://img.example/p1.png',
          'width': 0,
          'height': 0,
          'path': pageFile.path,
          'status': 0,
        });
        await db.insert('downloads', <String, Object?>{
          'id': 7002,
          'title': 'Deleting Comic',
          'cover': 'https://img.example/7002.png',
          'cover_path': '',
          'cover_download': 0,
          'status': downloadStatusSuccess,
          'fetch_page': 1,
          'page_count': 1,
          'page_down': 0,
          'deleting': 1,
          'created_at': 1,
        });

        final countingDb = _CountingDatabase(db);

        // 1. Valid page: exactly 1 SQLite query.
        final valid = await resolveOfflineDownloadImage(
          buildOfflineDownloadPageUri(7001, 0),
          databaseOverride: countingDb,
        );
        expect(countingDb.queryCount, 1);
        expect(valid.width, 120);
        expect(valid.height, 180);

        // 2. Missing comic: 1 query, exact message.
        countingDb.reset();
        await expectLater(
          resolveOfflineDownloadImage(
            buildOfflineDownloadPageUri(9999, 0),
            databaseOverride: countingDb,
          ),
          throwsA(
            isA<OfflineDownloadImageException>().having(
              (e) => e.message,
              'message',
              'Download comic 9999 was not found.',
            ),
          ),
        );
        expect(countingDb.queryCount, 1);

        // 3. Deleting comic (even with no page row): 1 query, deleting takes precedence.
        countingDb.reset();
        await expectLater(
          resolveOfflineDownloadImage(
            buildOfflineDownloadPageUri(7002, 0),
            databaseOverride: countingDb,
          ),
          throwsA(
            isA<OfflineDownloadImageException>().having(
              (e) => e.message,
              'message',
              'Download comic 7002 is being deleted.',
            ),
          ),
        );
        expect(countingDb.queryCount, 1);

        // 4. Missing page: 1 query, exact message.
        countingDb.reset();
        await expectLater(
          resolveOfflineDownloadImage(
            buildOfflineDownloadPageUri(7001, 5),
            databaseOverride: countingDb,
          ),
          throwsA(
            isA<OfflineDownloadImageException>().having(
              (e) => e.message,
              'message',
              'Download page 7001#5 was not found.',
            ),
          ),
        );
        expect(countingDb.queryCount, 1);

        // 5. Incomplete page status: 1 query, exact message.
        countingDb.reset();
        await expectLater(
          resolveOfflineDownloadImage(
            buildOfflineDownloadPageUri(7001, 1),
            databaseOverride: countingDb,
          ),
          throwsA(
            isA<OfflineDownloadImageException>().having(
              (e) => e.message,
              'message',
              'Download page 7001#1 is not completed (status=0).',
            ),
          ),
        );
        expect(countingDb.queryCount, 1);
      },
    );

    test(
      'caches validated downloads root across images and invalidates on closeStorage / storage switch',
      () async {
        final rootA = await createTempDir('root_cache_a_');
        final rootB = await createTempDir('root_cache_b_');
        final png = encodeSeededRgbPng(width: 30, height: 40);

        Future<void> seedComic(int comicId) async {
          final comicDir = Directory(
            p.join(dataDir.path, downloadsDirName, '$comicId'),
          );
          await comicDir.create(recursive: true);
          final file = File(p.join(comicDir.path, 'cover.png'));
          await file.writeAsBytes(png, flush: true);
          await db.insert('downloads', <String, Object?>{
            'id': comicId,
            'title': 'Root Cache Comic $comicId',
            'cover': 'https://img.example/$comicId.png',
            'cover_path': file.path,
            'cover_download': 1,
            'status': downloadStatusSuccess,
            'fetch_page': 1,
            'page_count': 1,
            'page_down': 1,
            'deleting': 0,
            'created_at': 1,
          });
        }

        await initStorage(root: rootA.path);
        await seedComic(7101);
        resetOfflineResolverDebugStats();

        // Resolving multiple times against rootA validates the root only once.
        for (var i = 0; i < 6; i++) {
          final res = await methods.cacheImage(
            methods.offlineDownloadCoverUri(7101),
            decodeDimensions: false,
          );
          expect(File(res.localPath).existsSync(), isTrue);
        }
        expect(debugOfflineRootValidationCount, 1);

        // closeStorage invalidates the cached root immediately.
        await closeStorage();
        await initStorage(root: rootA.path);
        await methods.cacheImage(
          methods.offlineDownloadCoverUri(7101),
          decodeDimensions: false,
        );
        expect(debugOfflineRootValidationCount, 2);

        // Switching to rootB via initStorage also invalidates the cached root.
        await initStorage(root: rootB.path);
        await seedComic(7102);
        final resB = await methods.cacheImage(
          methods.offlineDownloadCoverUri(7102),
          decodeDimensions: false,
        );
        expect(debugOfflineRootValidationCount, 3);
        expect(
          p.isWithin(
            p.normalize(await Directory(rootB.path).resolveSymbolicLinks()),
            resB.localPath,
          ),
          isTrue,
        );
      },
    );

    test(
      'probes PNG, JPEG, GIF, and WebP dimensions from bounded headers with 0 full-file decodes',
      () async {
        final root = await createTempDir('header_probe_');
        await initStorage(root: root.path);

        final cases = <({int id, String ext, Uint8List bytes, int w, int h})>[
          (
            id: 7201,
            ext: 'png',
            bytes: encodeSeededRgbPng(width: 64, height: 96),
            w: 64,
            h: 96,
          ),
          (id: 7202, ext: 'jpg', bytes: _sampleJpegBytes, w: 1, h: 1),
          (
            id: 7203,
            ext: 'gif',
            bytes: _createAnimatedGif4x3TwoFrames(),
            w: 4,
            h: 3,
          ),
          (
            id: 7204,
            ext: 'webp',
            bytes: _createSyntheticWebpVp8Header(width: 320, height: 240),
            w: 320,
            h: 240,
          ),
          (
            id: 7205,
            ext: 'webp',
            bytes: _createSyntheticWebpVp8LHeader(width: 512, height: 384),
            w: 512,
            h: 384,
          ),
          (
            id: 7206,
            ext: 'webp',
            bytes: _createSyntheticWebpVp8XHeader(width: 1024, height: 768),
            w: 1024,
            h: 768,
          ),
        ];

        for (final c in cases) {
          final comicDir = Directory(
            p.join(dataDir.path, downloadsDirName, '${c.id}'),
          );
          await comicDir.create(recursive: true);
          final file = File(p.join(comicDir.path, 'cover.${c.ext}'));
          await file.writeAsBytes(c.bytes, flush: true);
          await db.insert('downloads', <String, Object?>{
            'id': c.id,
            'title': 'Header Probe ${c.ext}',
            'cover': 'https://img.example/${c.id}.${c.ext}',
            'cover_path': file.path,
            'cover_download': 1,
            'status': downloadStatusSuccess,
            'fetch_page': 1,
            'page_count': 1,
            'page_down': 1,
            'deleting': 0,
            'created_at': 1,
          });
        }

        resetOfflineResolverDebugStats();
        for (final c in cases) {
          final res = await methods.cacheImage(
            methods.offlineDownloadCoverUri(c.id),
          );
          expect(res.width, c.w, reason: 'width mismatch for ${c.ext}/${c.id}');
          expect(
            res.height,
            c.h,
            reason: 'height mismatch for ${c.ext}/${c.id}',
          );
        }
        expect(debugOfflineHeaderProbeHitCount, cases.length);
        expect(debugOfflineFullDecodeCount, 0);

        // Corrupt bytes must still fall back to full decode and throw when ignoreFormat is false.
        final corruptDir = Directory(
          p.join(dataDir.path, downloadsDirName, '7299'),
        );
        await corruptDir.create(recursive: true);
        final corruptFile = File(p.join(corruptDir.path, 'cover.bin'));
        await corruptFile.writeAsBytes(
          ascii.encode('not-an-image'),
          flush: true,
        );
        await db.insert('downloads', <String, Object?>{
          'id': 7299,
          'title': 'Corrupt Cover',
          'cover': 'https://img.example/7299.bin',
          'cover_path': corruptFile.path,
          'cover_download': 1,
          'status': downloadStatusSuccess,
          'fetch_page': 1,
          'page_count': 1,
          'page_down': 1,
          'deleting': 0,
          'created_at': 1,
        });
        await expectLater(
          methods.cacheImage(methods.offlineDownloadCoverUri(7299)),
          throwsA(isA<OfflineDownloadImageException>()),
        );
        expect(debugOfflineFullDecodeCount, 1);
      },
    );

    testWidgets(
      'fixed-size offline cover ComicImage renders with 0 full-file reads in offline.dart',
      (tester) async {
        final root = await tester.runAsync(
          () => createTempDir('cover_widget_'),
        );
        await tester.runAsync(() async {
          await initStorage(root: root!.path);
          final comicDir = Directory(
            p.join(dataDir.path, downloadsDirName, '7301'),
          );
          await comicDir.create(recursive: true);
          final file = File(p.join(comicDir.path, 'cover.png'));
          await file.writeAsBytes(
            encodeSeededRgbPng(width: 90, height: 120),
            flush: true,
          );
          await db.insert('downloads', <String, Object?>{
            'id': 7301,
            'title': 'Fixed Cover Widget',
            'cover': 'https://img.example/7301.png',
            'cover_path': file.path,
            'cover_download': 1,
            'status': downloadStatusSuccess,
            'fetch_page': 1,
            'page_count': 1,
            'page_down': 1,
            'deleting': 0,
            'created_at': 1,
          });
        });

        clearResolvedImageMemoryCache();
        resetOfflineResolverDebugStats();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicImage(
                url: methods.offlineDownloadCoverUri(7301),
                width: 90,
                height: 120,
              ),
            ),
          ),
        );

        for (var i = 0; i < 40; i++) {
          if (find.byType(RawImage).evaluate().isNotEmpty) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }

        expect(find.byType(RawImage), findsOneWidget);
        expect(debugOfflineFullDecodeCount, 0);
        expect(debugOfflineHeaderProbeHitCount, 0);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}

HttpClient _throwSensitiveOfflineSocketException() {
  throw const SocketException(
    'Offline factory failed for '
    'https://alice:FACTORY_PASS@img4.wnimg2.cfd/data/1.png'
    '?sign=FACTORY_SIG&token=FACTORY_TOK',
  );
}

class _SeedPage {
  final int pageIndex;
  final String path;
  final int width;
  final int height;
  final String format = 'png';
  final String url;
  final String caption;
  final int status;

  const _SeedPage({
    required this.pageIndex,
    required this.path,
    this.width = 0,
    this.height = 0,
    this.url = 'https://img4.wnimg2.cfd/data/page.png',
    this.caption = '',
    this.status = downloadStatusSuccess,
  });
}

class _RejectAllNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw StateError('Unexpected real network HttpClient creation in test.');
  }
}

class _RecordedRequest {
  final Uri uri;
  final Map<String, List<String>> headers;

  const _RecordedRequest({required this.uri, required this.headers});
}

class _FakeResponseSpec {
  final int statusCode;
  final Map<String, List<String>> headers;
  final Uint8List? body;

  const _FakeResponseSpec({
    required this.statusCode,
    this.headers = const <String, List<String>>{},
    this.body,
  });

  factory _FakeResponseSpec.ok(Uint8List bytes, {required String contentType}) {
    return _FakeResponseSpec(
      statusCode: HttpStatus.ok,
      headers: <String, List<String>>{
        HttpHeaders.contentTypeHeader: <String>[contentType],
      },
      body: bytes,
    );
  }

  factory _FakeResponseSpec.status(int statusCode) {
    return _FakeResponseSpec(statusCode: statusCode, body: Uint8List(0));
  }
}

class _FakeNetwork {
  Future<_FakeResponseSpec> Function(_RecordedRequest request)? onRequest;

  HttpClient createClient() => _FakeHttpClient(this);

  Future<HttpClientResponse> _dispatch(_RecordedRequest request) async {
    final handler = onRequest;
    if (handler == null) {
      throw StateError('No fake HTTP handler registered for ${request.uri}.');
    }
    final spec = await handler(request);
    return _FakeHttpClientResponse.fromSpec(spec);
  }
}

class _FakeHttpClient implements HttpClient {
  final _FakeNetwork _network;

  _FakeHttpClient(this._network);

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    return _FakeHttpClientRequest(network: _network, uri: url);
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => getUrl(url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  final _FakeNetwork _network;

  _FakeHttpClientRequest({
    required _FakeNetwork network,
    required this.uri,
  }) : _network = network;

  @override
  final Uri uri;

  @override
  final _FakeHttpHeaders headers = _FakeHttpHeaders();

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  Future<HttpClientResponse> close() {
    return _network._dispatch(
      _RecordedRequest(uri: uri, headers: headers.snapshot()),
    );
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final Stream<List<int>> _stream;

  _FakeHttpClientResponse._({
    required this.statusCode,
    required this.headers,
    required this.contentLength,
    required Stream<List<int>> stream,
  }) : _stream = stream;

  factory _FakeHttpClientResponse.fromSpec(_FakeResponseSpec spec) {
    final headers = _FakeHttpHeaders.fromMap(spec.headers);
    final bytes = spec.body ?? Uint8List(0);
    return _FakeHttpClientResponse._(
      statusCode: spec.statusCode,
      headers: headers,
      contentLength: bytes.length,
      stream: bytes.isEmpty
          ? const Stream<List<int>>.empty()
          : Stream<List<int>>.fromIterable(<List<int>>[bytes]),
    );
  }

  @override
  final int statusCode;

  @override
  final HttpHeaders headers;

  @override
  final int contentLength;

  @override
  String get reasonPhrase => '';

  @override
  bool get isRedirect => statusCode >= 300 && statusCode < 400;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _values = <String, List<String>>{};

  _FakeHttpHeaders();

  factory _FakeHttpHeaders.fromMap(Map<String, List<String>> source) {
    final headers = _FakeHttpHeaders();
    source.forEach((key, values) {
      headers._values[key.toLowerCase()] = List<String>.from(values);
    });
    return headers;
  }

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  String? value(String name) {
    final list = _values[name.toLowerCase()];
    if (list == null || list.isEmpty) {
      return null;
    }
    return list.first;
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    final key = name.toLowerCase();
    final list = _values.putIfAbsent(key, () => <String>[]);
    list.add(value.toString());
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  void removeAll(String name) {
    _values.remove(name.toLowerCase());
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    _values.forEach(action);
  }

  Map<String, List<String>> snapshot() {
    return <String, List<String>>{
      for (final entry in _values.entries) entry.key: List<String>.from(entry.value),
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Builds a valid RGB PNG image of exact dimensions [width] x [height].
Uint8List _createTestPng({
  required int width,
  required int height,
  int seed = 0,
}) => encodeSeededRgbPng(width: width, height: height, seed: seed);

/// Builds a valid 4x3 2-frame animated GIF89a (red frame + blue frame) using
/// fixed 3-bit LZW codes (minCodeSize=2 with periodic Clear codes).
Uint8List _createAnimatedGif4x3TwoFrames() {
  final out = BytesBuilder(copy: false);
  // Header: GIF89a
  out.add(ascii.encode('GIF89a'));
  // Logical Screen Descriptor: 4x3, 2-color GCT (0x80), bg=0, aspect=0
  out.add(const <int>[0x04, 0x00, 0x03, 0x00, 0x80, 0x00, 0x00]);
  // Global Color Table: color 0 = red, color 1 = blue
  out.add(const <int>[0xFF, 0x00, 0x00, 0x00, 0x00, 0xFF]);
  // NETSCAPE2.0 looping extension (infinite loops)
  out.add(const <int>[0x21, 0xFF, 0x0B]);
  out.add(ascii.encode('NETSCAPE2.0'));
  out.add(const <int>[0x03, 0x01, 0x00, 0x00, 0x00]);

  void addSolidFrame(int colorIndex) {
    // Graphic Control Extension: disposal=1, delay=10 (100ms)
    out.add(const <int>[0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00]);
    // Image Descriptor: left=0, top=0, width=4, height=3, packed=0
    out.add(const <int>[0x2C, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x03, 0x00, 0x00]);
    // LZW Minimum Code Size = 2 (Clear=4, EOI=5)
    out.addByte(0x02);
    final codes = <int>[
      for (var pair = 0; pair < 6; pair++) ...<int>[4, colorIndex, colorIndex],
      5,
    ];
    final packed = _packGif3BitCodes(codes);
    out.addByte(packed.length);
    out.add(packed);
    out.addByte(0x00); // Block terminator
  }

  addSolidFrame(0);
  addSolidFrame(1);
  out.addByte(0x3B); // GIF Trailer
  return out.takeBytes();
}

Uint8List _packGif3BitCodes(List<int> codes) {
  final out = <int>[];
  var bitBuffer = 0;
  var bitCount = 0;
  for (final code in codes) {
    bitBuffer |= (code & 0x7) << bitCount;
    bitCount += 3;
    while (bitCount >= 8) {
      out.add(bitBuffer & 0xFF);
      bitBuffer >>>= 8;
      bitCount -= 8;
    }
  }
  if (bitCount > 0) {
    out.add(bitBuffer & 0xFF);
  }
  return Uint8List.fromList(out);
}

class _CountingDatabase implements Database {
  final Database _inner;
  int queryCount = 0;

  _CountingDatabase(this._inner);

  void reset() {
    queryCount = 0;
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) {
    queryCount += 1;
    return _inner.query(
      table,
      distinct: distinct,
      columns: columns,
      where: where,
      whereArgs: whereArgs,
      groupBy: groupBy,
      having: having,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    );
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) {
    queryCount += 1;
    return _inner.rawQuery(sql, arguments);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _createSyntheticWebpVp8Header({
  required int width,
  required int height,
}) {
  final bytes = Uint8List(30);
  bytes.setRange(0, 4, ascii.encode('RIFF'));
  bytes.setRange(8, 12, ascii.encode('WEBP'));
  bytes.setRange(12, 16, ascii.encode('VP8 '));
  bytes[23] = 0x9D;
  bytes[24] = 0x01;
  bytes[25] = 0x2A;
  bytes[26] = width & 0xFF;
  bytes[27] = (width >> 8) & 0x3F;
  bytes[28] = height & 0xFF;
  bytes[29] = (height >> 8) & 0x3F;
  return bytes;
}

Uint8List _createSyntheticWebpVp8LHeader({
  required int width,
  required int height,
}) {
  final bytes = Uint8List(25);
  bytes.setRange(0, 4, ascii.encode('RIFF'));
  bytes.setRange(8, 12, ascii.encode('WEBP'));
  bytes.setRange(12, 16, ascii.encode('VP8L'));
  bytes[20] = 0x2F;
  final bits = ((width - 1) & 0x3FFF) | (((height - 1) & 0x3FFF) << 14);
  bytes[21] = bits & 0xFF;
  bytes[22] = (bits >> 8) & 0xFF;
  bytes[23] = (bits >> 16) & 0xFF;
  bytes[24] = (bits >> 24) & 0xFF;
  return bytes;
}

Uint8List _createSyntheticWebpVp8XHeader({
  required int width,
  required int height,
}) {
  final bytes = Uint8List(30);
  bytes.setRange(0, 4, ascii.encode('RIFF'));
  bytes.setRange(8, 12, ascii.encode('WEBP'));
  bytes.setRange(12, 16, ascii.encode('VP8X'));
  final w = width - 1;
  final h = height - 1;
  bytes[24] = w & 0xFF;
  bytes[25] = (w >> 8) & 0xFF;
  bytes[26] = (w >> 16) & 0xFF;
  bytes[27] = h & 0xFF;
  bytes[28] = (h >> 8) & 0xFF;
  bytes[29] = (h >> 16) & 0xFF;
  return bytes;
}
