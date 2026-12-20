import 'dart:async';
import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_scroll_by_screen_percentage.dart';
import 'package:wnacg/configs/reader_side_inset.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/content_loading.dart';
import 'package:wnacg/screens/components/images.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_ux_reader_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initAllReaderConfigs({
    ReaderDirection direction = ReaderDirection.topToBottom,
    ReaderType? readerType,
    TwoPageDirection twoPageDirection = TwoPageDirection.leftToRight,
  }) async {
    await initHost();
    await initReaderControllerType();
    await initReaderDirection();
    await initReaderSliderPosition();
    await initReaderType();
    await initWebToonScrollMode();
    await initReaderScrollByScreenPercentage();
    await initReaderZoomScale();
    await initReaderSideInset();
    await initReaderWheel();
    await initDragRegionLock();
    await initGestureSpeed();
    await initFullScreenPageNumber();
    await initTwoPageDirection();
    await initReaderTwoPageDirection();
    await initVolumeController();
    await initNoReaderAnime();
    await setNoReaderAnime(true);
    await initContentConvert();

    await setReaderDirection(direction);
    if (readerType != null) {
      await setReaderTypeForDirection(direction, readerType);
    }
    await methods.saveProperty(
      k: 'twoPageDirection',
      v: twoPageDirection.toString(),
    );
    await initTwoPageDirection();
  }

  Future<void> unmountAndFlush(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _BlockAllHttpOverrides();
    site.setSiteHttpClient(
      MockClient((_) async => throw const SocketException('Offline test')),
    );
    cache.resetImageCacheForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  });

  tearDown(() async {
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
    for (final dir in tempDirs) {
      try {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      } catch (_) {}
    }
    tempDirs.clear();
  });

  group('Reader page loading placeholder & UX', () {
    testWidgets(
      'body list initialization shows target page number or minimal placeholder without big spinner',
      (tester) async {
        final root = await createTempRoot(tester, 'list_init_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllReaderConfigs();
        });

        const comic = ComicSimple(
          id: 91001,
          cover: 'https://img4.wnimg2.cfd/data/ux/cover.png',
          title: 'Init Loading Test',
          favouriteId: 0,
        );

        // 1. initRank = 0 -> 第 1 页
        final completer0 = Completer<ComicPagesResult>();
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: comic,
              initRank: 0,
              loadResult: () => completer0.future,
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(ContentLoading), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byIcon(Icons.downloading), findsNothing);
        expect(find.byType(ReaderPageLoading), findsOneWidget);
        expect(find.text('第 1 页'), findsOneWidget);

        // 2. initRank = 4 -> 第 5 页
        final completer4 = Completer<ComicPagesResult>();
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              key: const ValueKey<String>('rank_4'),
              comic: comic,
              initRank: 4,
              loadResult: () => completer4.future,
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(ContentLoading), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('第 5 页'), findsOneWidget);

        // 3. initRank = -1 (unknown) -> minimal placeholder, never fake page number
        final completerUnknown = Completer<ComicPagesResult>();
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              key: const ValueKey<String>('rank_unknown'),
              comic: comic,
              initRank: -1,
              loadResult: () => completerUnknown.future,
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(ContentLoading), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('加载中'), findsOneWidget);
        expect(find.textContaining('第 '), findsNothing);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'single-page, continuous, and free-zoom modes show 1-based page number during load and support retry',
      (tester) async {
        final root = await createTempRoot(tester, 'modes_');
        final pngBytes = _createTestPng(width: 24, height: 36, r: 40, g: 120, b: 200);
        final pageGate = Completer<void>();
        var failFirstAttempt = true;
        final requested = <String>[];

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          cache.configureImageCacheForTest(
            httpClientFactory: () => _ControlledHttpClient(
              onRequest: (Uri uri) async {
                final url = uri.toString();
                requested.add(url);
                await pageGate.future;
                if (failFirstAttempt && url.endsWith('/p0.png')) {
                  failFirstAttempt = false;
                  return _FakeResponse(statusCode: 500, body: Uint8List(0));
                }
                return _FakeResponse(statusCode: 200, body: pngBytes);
              },
            ),
          );
        });

        const comic = ComicSimple(
          id: 91002,
          cover: 'https://img4.wnimg2.cfd/data/ux/cover2.png',
          title: 'Modes Loading Test',
          favouriteId: 0,
        );
        const pages = <ComicPage>[
          ComicPage(caption: '1.png', url: 'https://img4.wnimg2.cfd/data/ux/p0.png'),
          ComicPage(caption: '2.png', url: 'https://img4.wnimg2.cfd/data/ux/p1.png'),
          ComicPage(caption: '3.png', url: 'https://img4.wnimg2.cfd/data/ux/p2.png'),
        ];

        // Single-page gallery starting at page 2 (initRank = 1) shows 第 2 页 while loading.
        await tester.runAsync(() async {
          await initAllReaderConfigs(
            direction: ReaderDirection.leftToRight,
            readerType: ReaderType.gallery,
          );
        });
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: comic,
              initRank: 1,
              loadResult: () async => const ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.byIcon(Icons.downloading), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('第 2 页'), findsOneWidget);

        // Switch to page 1 (p0.png fails first attempt) -> release gate -> error + retry -> succeeds!
        await unmountAndFlush(tester);
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              key: const ValueKey<String>('gallery_retry'),
              comic: comic,
              initRank: 0,
              loadResult: () async => const ComicPagesResult(pages: pages),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('第 1 页'), findsOneWidget);

        final previousOnError = FlutterError.onError;
        final imageErrors = <FlutterErrorDetails>[];
        FlutterError.onError = (FlutterErrorDetails details) {
          if (details.library == 'image resource service') {
            imageErrors.add(details);
            return;
          }
          previousOnError?.call(details);
        };
        try {
          pageGate.complete();
          await _pumpUntil(
            tester,
            () => find.byIcon(Icons.error_outline).evaluate().isNotEmpty,
          );
          expect(imageErrors, isNotEmpty);
          expect(find.text('重试'), findsOneWidget);

          await tester.tap(find.text('重试'));
          await tester.pump();
          await _pumpUntil(
            tester,
            () =>
                find.byIcon(Icons.error_outline).evaluate().isEmpty &&
                find.byType(ReaderPageLoading).evaluate().isEmpty &&
                find.byType(RawImage).evaluate().isNotEmpty,
          );
          expect(find.byIcon(Icons.downloading), findsNothing);
        } finally {
          FlutterError.onError = previousOnError;
          if (!pageGate.isCompleted) {
            pageGate.complete();
          }
          await unmountAndFlush(tester);
        }

        // Continuous (webtoon) & Continuous Free Zoom (webToonFreeZoom) while blocked.
        final continuousGate = Completer<void>();
        await tester.runAsync(() async {
          cache.configureImageCacheForTest(
            httpClientFactory: () => _ControlledHttpClient(
              onRequest: (Uri uri) async {
                await continuousGate.future;
                return _FakeResponse(statusCode: 200, body: pngBytes);
              },
            ),
          );
        });

        try {
          for (final mode in <ReaderType>[
            ReaderType.webtoon,
            ReaderType.webToonFreeZoom,
          ]) {
            final uniquePages = <ComicPage>[
              ComicPage(
                caption: '1.png',
                url: 'https://img4.wnimg2.cfd/data/ux/${mode.name}_0.png',
              ),
              ComicPage(
                caption: '2.png',
                url: 'https://img4.wnimg2.cfd/data/ux/${mode.name}_1.png',
              ),
            ];
            await tester.runAsync(() async {
              await initAllReaderConfigs(
                direction: ReaderDirection.topToBottom,
                readerType: mode,
              );
            });
            await tester.pumpWidget(
              MaterialApp(
                home: ComicReaderScreen(
                  key: ValueKey<String>('mode_${mode.name}'),
                  comic: comic,
                  initRank: 0,
                  loadResult: () async => ComicPagesResult(pages: uniquePages),
                ),
              ),
            );
            await tester.pump();
            await tester.pump();

            expect(find.byIcon(Icons.downloading), findsNothing);
            expect(find.byType(CircularProgressIndicator), findsNothing);
            expect(find.text('第 1 页'), findsOneWidget);

            await unmountAndFlush(tester);
          }
        } finally {
          if (!continuousGate.isCompleted) {
            continuousGate.complete();
          }
        }
      },
    );

    testWidgets(
      'two-page gallery shows exact 1-based page numbers for LTR, RTL, and odd last page',
      (tester) async {
        final root = await createTempRoot(tester, 'two_page_');
        final pngBytes = _createTestPng(width: 24, height: 36, r: 80, g: 160, b: 90);
        final gate = Completer<void>();

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          cache.configureImageCacheForTest(
            httpClientFactory: () => _ControlledHttpClient(
              onRequest: (Uri uri) async {
                await gate.future;
                return _FakeResponse(statusCode: 200, body: pngBytes);
              },
            ),
          );
        });

        const comic = ComicSimple(
          id: 91003,
          cover: 'https://img4.wnimg2.cfd/data/ux/cover3.png',
          title: 'Two Page Test',
          favouriteId: 0,
        );
        const pages = <ComicPage>[
          ComicPage(caption: '1.png', url: 'https://img4.wnimg2.cfd/data/ux/tp0.png'),
          ComicPage(caption: '2.png', url: 'https://img4.wnimg2.cfd/data/ux/tp1.png'),
          ComicPage(caption: '3.png', url: 'https://img4.wnimg2.cfd/data/ux/tp2.png'),
        ];

        try {
          // 1. LTR spread 0 -> left is 第 1 页, right is 第 2 页.
          await tester.runAsync(() async {
            await initAllReaderConfigs(
              direction: ReaderDirection.leftToRight,
              readerType: ReaderType.twoPageGallery,
              twoPageDirection: TwoPageDirection.leftToRight,
            );
          });
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                key: const ValueKey<String>('tp_ltr'),
                comic: comic,
                initRank: 0,
                loadResult: () async => const ComicPagesResult(pages: pages),
              ),
            ),
          );
          await tester.pump();
          await tester.pump();

          expect(find.byIcon(Icons.downloading), findsNothing);
          expect(find.text('第 1 页'), findsOneWidget);
          expect(find.text('第 2 页'), findsOneWidget);
          expect(
            tester.getCenter(find.text('第 1 页')).dx,
            lessThan(tester.getCenter(find.text('第 2 页')).dx),
          );

          await unmountAndFlush(tester);

          // 2. RTL spread 0 -> left is 第 2 页, right is 第 1 页.
          await tester.runAsync(() async {
            await initAllReaderConfigs(
              direction: ReaderDirection.rightToLeft,
              readerType: ReaderType.twoPageGallery,
              twoPageDirection: TwoPageDirection.rightToLeft,
            );
          });
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                key: const ValueKey<String>('tp_rtl'),
                comic: comic,
                initRank: 0,
                loadResult: () async => const ComicPagesResult(pages: pages),
              ),
            ),
          );
          await tester.pump();
          await tester.pump();

          expect(find.text('第 1 页'), findsOneWidget);
          expect(find.text('第 2 页'), findsOneWidget);
          expect(
            tester.getCenter(find.text('第 2 页')).dx,
            lessThan(tester.getCenter(find.text('第 1 页')).dx),
          );

          await unmountAndFlush(tester);

          // 3. Odd last page (spread 1, index 2) -> only 第 3 页, no 第 4 页.
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                key: const ValueKey<String>('tp_odd_last'),
                comic: comic,
                initRank: 2,
                loadResult: () async => const ComicPagesResult(pages: pages),
              ),
            ),
          );
          await tester.pump();
          await tester.pump();

          expect(find.text('第 3 页'), findsOneWidget);
          expect(find.text('第 4 页'), findsNothing);
        } finally {
          if (!gate.isCompleted) {
            gate.complete();
          }
          await unmountAndFlush(tester);
        }
      },
    );

    testWidgets(
      'sync cache hit has zero placeholder flicker and non-reader cover still uses buildLoading',
      (tester) async {
        final root = await createTempRoot(tester, 'cache_hit_');
        final pngBytes = _createTestPng(width: 24, height: 36, r: 190, g: 80, b: 40);
        const readerUrl = 'https://img4.wnimg2.cfd/data/ux/sync_hit.png';
        const coverUrl = 'https://img4.wnimg2.cfd/data/ux/cover_loading.png';
        final coverGate = Completer<void>();

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllReaderConfigs();
          await _seedDiskCacheImage(
            url: readerUrl,
            pngBytes: pngBytes,
            width: 24,
            height: 36,
          );
          cache.configureImageCacheForTest(
            httpClientFactory: () => _ControlledHttpClient(
              onRequest: (Uri uri) async {
                await coverGate.future;
                return _FakeResponse(statusCode: 200, body: pngBytes);
              },
            ),
          );
        });

        // First mount warms both _resolvedImageMemoryCache and Flutter's decoded ImageCache.
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ComicImage(
                url: readerUrl,
                width: 200,
                height: 300,
                upscale: true,
                readerPageNumber: 2,
              ),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () =>
              find.byType(ReaderPageLoading).evaluate().isEmpty &&
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
        );

        // Remount fresh ComicImage with readerPageNumber -> Frame 0 synchronous hit: ZERO placeholder!
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ComicImage(
                key: ValueKey<String>('remount_sync'),
                url: readerUrl,
                width: 200,
                height: 300,
                upscale: true,
                readerPageNumber: 2,
              ),
            ),
          ),
        );
        expect(find.byType(ReaderPageLoading), findsNothing);
        expect(find.byIcon(Icons.downloading), findsNothing);
        expect(find.byType(RawImage), findsOneWidget);

        // Non-reader ComicImage (cover) still renders buildLoading (Icons.downloading).
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ComicImage(
                url: coverUrl,
                width: 120,
                height: 160,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byIcon(Icons.downloading), findsOneWidget);
        expect(find.byType(ReaderPageLoading), findsNothing);

        coverGate.complete();
        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'Android hides desktop wheel settings while desktop shows them, and mode names are intuitive Chinese without changing keys',
      (tester) async {
        final root = await createTempRoot(tester, 'settings_');
        final pngBytes = _createTestPng(width: 24, height: 36, r: 90, g: 90, b: 180);
        const pageUrl = 'https://img4.wnimg2.cfd/data/ux/settings_p0.png';

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllReaderConfigs(
            direction: ReaderDirection.topToBottom,
            readerType: ReaderType.webtoon,
          );
          await _seedDiskCacheImage(
            url: pageUrl,
            pngBytes: pngBytes,
            width: 24,
            height: 36,
          );
        });

        const comic = ComicSimple(
          id: 91004,
          cover: 'https://img4.wnimg2.cfd/data/ux/cover4.png',
          title: 'Settings Test',
          favouriteId: 0,
        );
        const pages = <ComicPage>[
          ComicPage(caption: '1.png', url: pageUrl),
        ];

        // 1. Android: desktop wheel settings are hidden; Chinese mode names shown.
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              key: const ValueKey<String>('android_panel'),
              comic: comic,
              loadResult: () async => const ComicPagesResult(pages: pages),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byIcon(Icons.more_horiz).evaluate().isNotEmpty,
        );
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(find.text('连续滚动'), findsOneWidget);
        expect(find.text('滚轮翻页方式'), findsNothing);
        expect(find.text('滚轮翻一页所需次数'), findsNothing);
        expect(find.text('滚轮每次滚动距离'), findsNothing);
        expect(find.text('取消滚轮翻页动画'), findsNothing);

        // Open mode picker and verify all 4 intuitive Chinese names.
        await tester.tap(find.text('阅读模式'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('连续滚动'), findsWidgets);
        expect(find.text('逐页翻页'), findsOneWidget);
        expect(find.text('连续滚动（自由缩放）'), findsOneWidget);
        expect(find.text('双页翻页'), findsOneWidget);

        // Pick 连续滚动（自由缩放） and verify underlying preference key is unchanged.
        await tester.tap(find.text('连续滚动（自由缩放）'));
        await _pumpUntil(
          tester,
          () => currentReaderType == ReaderType.webToonFreeZoom,
        );
        final savedRaw = await tester.runAsync(
          () => methods.loadProperty(
            k: readerTypePropertyKey(ReaderDirection.topToBottom),
          ),
        );
        expect(
          readerTypePropertyKey(ReaderDirection.topToBottom),
          equals('readerType.topToBottom'),
        );
        expect(savedRaw, equals(ReaderType.webToonFreeZoom.toString()));

        await unmountAndFlush(tester);

        // 2. Desktop (Windows): wheel settings remain visible.
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.windows),
            home: ComicReaderScreen(
              key: const ValueKey<String>('windows_panel'),
              comic: comic,
              loadResult: () async => const ComicPagesResult(pages: pages),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byIcon(Icons.more_horiz).evaluate().isNotEmpty,
        );
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        final listFinder = find.byType(Scrollable).last;
        await tester.scrollUntilVisible(
          find.text('滚轮翻页方式'),
          200,
          scrollable: listFinder,
        );
        expect(find.text('滚轮翻页方式'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('取消滚轮翻页动画'),
          200,
          scrollable: listFinder,
        );
        expect(find.text('取消滚轮翻页动画'), findsOneWidget);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'offline downloaded comic loads without network calls and never shows downloading icon',
      (tester) async {
        final root = await createTempRoot(tester, 'offline_');
        final pngBytes = _createTestPng(width: 24, height: 36, r: 50, g: 180, b: 140);
        const comicId = 91005;

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllReaderConfigs(
            direction: ReaderDirection.topToBottom,
            readerType: ReaderType.webtoon,
          );
          final downloadDir = Directory(
            p.join(dataDir.path, downloads_backend.downloadsDirName, '$comicId'),
          );
          downloadDir.createSync(recursive: true);
          final coverPath = p.join(downloadDir.path, 'cover.png');
          final page0Path = p.join(downloadDir.path, '0.png');
          final page1Path = p.join(downloadDir.path, '1.png');
          await File(coverPath).writeAsBytes(pngBytes, flush: true);
          await File(page0Path).writeAsBytes(pngBytes, flush: true);
          await File(page1Path).writeAsBytes(pngBytes, flush: true);
          final now = DateTime.now().millisecondsSinceEpoch;
          await db.insert('downloads', <String, Object?>{
            'id': comicId,
            'host': 'https://www.wnacg.com',
            'title': 'Offline UX Comic',
            'cover': 'https://img4.wnimg2.cfd/data/offline/cover.png',
            'cover_path': coverPath,
            'cover_download': 1,
            'fetched_info': 1,
            'fetch_page': 1,
            'labels_json': '[]',
            'tags_json': '[]',
            'description': '',
            'page_count': 2,
            'page_down': 2,
            'status': downloads_backend.downloadStatusSuccess,
            'deleting': 0,
            'created_at': now,
            'updated_at': now,
          });
          for (var i = 0; i < 2; i++) {
            await db.insert('download_pages', <String, Object?>{
              'comic_id': comicId,
              'page_index': i,
              'caption': '${i + 1}.png',
              'url': 'https://img4.wnimg2.cfd/data/offline/$i.png',
              'path': i == 0 ? page0Path : page1Path,
              'format': 'png',
              'width': 24,
              'height': 36,
              'status': downloads_backend.downloadStatusSuccess,
            });
          }
        });

        final offlineComic = ComicSimple(
          id: comicId,
          cover: methods.offlineDownloadCoverUri(comicId),
          title: 'Offline UX Comic',
          favouriteId: 0,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: offlineComic,
              initRank: 0,
              loadResult: () => methods.offlineDownloadPages(comicId),
            ),
          ),
        );
        await tester.pump();
        expect(find.byIcon(Icons.downloading), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('第 1 页'), findsOneWidget);

        await _pumpUntil(
          tester,
          () =>
              find.byType(ReaderPageLoading).evaluate().isEmpty &&
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage).first).image != null,
        );
        expect(find.byIcon(Icons.downloading), findsNothing);
        expect(find.byIcon(Icons.error_outline), findsNothing);

        await unmountAndFlush(tester);
      },
    );
  });
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  int maxAttempts = 120,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  fail('Timed out waiting for condition.');
}

Future<void> _seedDiskCacheImage({
  required String url,
  required Uint8List pngBytes,
  required int width,
  required int height,
}) async {
  final uri = Uri.parse(url);
  final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
  final hash = sha256.convert(utf8.encode(canonical)).toString();
  final cacheDir = Directory(p.normalize(p.join(dataDir.path, cache.imageCacheDirName)));
  if (!cacheDir.existsSync()) {
    cacheDir.createSync(recursive: true);
  }
  final fileName = '$hash.png';
  final dataFile = File(p.join(cacheDir.path, fileName));
  final metaFile = File(p.join(cacheDir.path, '$hash.meta.json'));
  await dataFile.writeAsBytes(pngBytes, flush: true);
  final stat = await dataFile.stat();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  await metaFile.writeAsString(
    jsonEncode(<String, Object>{
      'file': fileName,
      'width': width,
      'height': height,
      'size': pngBytes.length,
      'updatedAt': nowMs,
      'accessedAt': nowMs,
      'fileMtime': stat.modified.millisecondsSinceEpoch,
    }),
    flush: true,
  );
}

class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Network blocked in offline test');
  }
}

class _FakeResponse {
  final int statusCode;
  final Uint8List body;

  const _FakeResponse({required this.statusCode, required this.body});
}

class _ControlledHttpClient implements HttpClient {
  final Future<_FakeResponse> Function(Uri uri) onRequest;

  _ControlledHttpClient({required this.onRequest});

  @override
  bool autoUncompress = true;

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  int? maxConnectionsPerHost;

  @override
  String? userAgent;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    return _ControlledHttpRequest(url: url, onRequest: onRequest);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ControlledHttpRequest implements HttpClientRequest {
  final Uri url;
  final Future<_FakeResponse> Function(Uri uri) onRequest;
  final _FakeHeaders _headers = _FakeHeaders();

  _ControlledHttpRequest({required this.url, required this.onRequest});

  @override
  HttpHeaders get headers => _headers;

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  bool persistentConnection = true;

  @override
  Future<HttpClientResponse> close() async {
    final res = await onRequest(url);
    return _ControlledHttpResponse(res.statusCode, res.body);
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ControlledHttpResponse extends Stream<List<int>>
    implements HttpClientResponse {
  @override
  final int statusCode;
  final Uint8List _body;
  final _FakeHeaders _headers = _FakeHeaders();

  _ControlledHttpResponse(this.statusCode, this._body);

  @override
  int get contentLength => _body.length;

  @override
  HttpHeaders get headers => _headers;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.fromIterable(<List<int>>[_body]).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHeaders implements HttpHeaders {
  final Map<String, List<String>> _map = <String, List<String>>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _map[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _map.putIfAbsent(name.toLowerCase(), () => <String>[]).add(value.toString());
  }

  @override
  String? value(String name) => _map[name.toLowerCase()]?.first;

  @override
  List<String>? operator [](String name) => _map[name.toLowerCase()];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _createTestPng({
  required int width,
  required int height,
  required int r,
  required int g,
  required int b,
}) {
  final raw = BytesBuilder(copy: false);
  for (var y = 0; y < height; y++) {
    raw.addByte(0);
    for (var x = 0; x < width; x++) {
      raw.addByte(r);
      raw.addByte(g);
      raw.addByte(b);
      raw.addByte(255);
    }
  }
  final compressed = Uint8List.fromList(zlib.encode(raw.takeBytes()));
  final ihdr = BytesBuilder(copy: false)
    ..add(_be32(width))
    ..add(_be32(height))
    ..addByte(8)
    ..addByte(6)
    ..addByte(0)
    ..addByte(0)
    ..addByte(0);
  final out = BytesBuilder(copy: false)
    ..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10])
    ..add(_pngChunk('IHDR', ihdr.takeBytes()))
    ..add(_pngChunk('IDAT', compressed))
    ..add(_pngChunk('IEND', Uint8List(0)));
  return out.takeBytes();
}

Uint8List _pngChunk(String type, Uint8List data) {
  final typeBytes = ascii.encode(type);
  final crcInput = BytesBuilder(copy: false)
    ..add(typeBytes)
    ..add(data);
  final crc = _crc32(crcInput.takeBytes());
  final chunk = BytesBuilder(copy: false)
    ..add(_be32(data.length))
    ..add(typeBytes)
    ..add(data)
    ..add(_be32(crc));
  return chunk.takeBytes();
}

Uint8List _be32(int value) => Uint8List.fromList(<int>[
      (value >> 24) & 0xFF,
      (value >> 16) & 0xFF,
      (value >> 8) & 0xFF,
      value & 0xFF,
    ]);

int _crc32(Uint8List data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xEDB88320;
      } else {
        crc = crc >>> 1;
      }
    }
  }
  return crc ^ 0xFFFFFFFF;
}
