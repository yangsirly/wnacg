import 'dart:async';
import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:another_xlider/another_xlider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:photo_view/photo_view.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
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
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/comic_list.dart';
import 'package:wnacg/screens/components/images.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_android_perf_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initAllConfigs({
    ReaderType readerType = ReaderType.webtoon,
    PagerViewMode pagerViewMode = PagerViewMode.titleAndCover,
    int pagerColumns = 3,
  }) async {
    await methods.saveProperty(k: 'readerType', v: readerType.toString());
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: ReaderControllerType.threeArea.toString(),
    );
    await methods.saveProperty(k: 'pager_view_mode', v: pagerViewMode.toString());
    await methods.saveProperty(k: 'pager_column_number', v: '$pagerColumns');
    await methods.saveProperty(
      k: 'pager_controller_mode',
      v: PagerControllerMode.stream.toString(),
    );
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
    await initPagerViewMode();
    await initPagerColumnCount();
    await initPagerControllerMode();
  }

  Future<void> unmountAndFlush(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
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
    cache.configureImageCacheForTest(
      httpClientFactory: () => throw const SocketException('Offline test'),
    );
    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  });

  tearDown(() async {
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
      await _deleteDirBestEffort(dir);
    }
    tempDirs.clear();
  });

  group('Android decoding memory bounds', () {
    test('targetGalleryDecodeSize preserves native quality up to 4K and caps extreme strips/scans', () {
      // Standard & high-res comic pages decode at 100% native resolution.
      final normal = targetGalleryDecodeSize(1600, 2400);
      expect(normal.width, isNull);
      expect(normal.height, isNull);

      final fourK = targetGalleryDecodeSize(4096, 4096);
      expect(fourK.width, isNull);
      expect(fourK.height, isNull);

      // Ultra-long webtoon strip (1200x18000) is capped proportionally <= 4096.
      final longStrip = targetGalleryDecodeSize(1200, 18000);
      expect(longStrip.height, lessThanOrEqualTo(maxGalleryDecodeDimension));
      expect(longStrip.width, isNotNull);
      expect(longStrip.height, isNotNull);
      expect(longStrip.width! * longStrip.height!, lessThanOrEqualTo(maxGalleryDecodePixels));
      final originalRatio = 1200 / 18000;
      final cappedRatio = longStrip.width! / longStrip.height!;
      expect((cappedRatio - originalRatio).abs(), lessThan(0.005));

      // Huge scan (8000x6000 = 48MP) is capped proportionally <= 4096 and <= 16MP.
      final hugeScan = targetGalleryDecodeSize(8000, 6000);
      expect(hugeScan.width, lessThanOrEqualTo(maxGalleryDecodeDimension));
      expect(hugeScan.height, lessThanOrEqualTo(maxGalleryDecodeDimension));
      expect(hugeScan.width! * hugeScan.height!, lessThanOrEqualTo(maxGalleryDecodePixels));
      expect((hugeScan.width! / hugeScan.height! - 8000 / 6000).abs(), lessThan(0.01));
    });

    testWidgets('ComicList cover thumbnails use ResizeImage while reader pages keep full FileImage', (tester) async {
      final root = await createTempRoot(tester, 'decode_resize_');
      const coverUrl = 'https://img4.wnimg2.cfd/data/perf/cover_1.png';
      const pageUrl = 'https://img4.wnimg2.cfd/data/perf/page_1.png';

      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initAllConfigs(pagerViewMode: PagerViewMode.cover);
        final png = _createTestPng(width: 8, height: 12, seed: 1);
        await _seedDiskCacheImage(url: coverUrl, pngBytes: png, width: 8, height: 12);
        await _seedDiskCacheImage(url: pageUrl, pngBytes: png, width: 8, height: 12);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComicList(
              data: const [
                ComicSimple(id: 1, cover: coverUrl, title: 'Cover 1', favouriteId: 0),
              ],
            ),
          ),
        ),
      );

      await _pumpUntil(
        tester,
        () => find.byType(Image).evaluate().isNotEmpty,
      );

      final coverImage = tester.widget<Image>(find.byType(Image).first);
      expect(coverImage.image, isA<ResizeImage>());

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ComicImage(
              url: pageUrl,
              width: 300,
              height: 450,
              upscale: true,
            ),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find.byType(Image).evaluate().isNotEmpty,
      );

      final readerImage = tester.widget<Image>(find.byType(Image).first);
      expect(readerImage.image, isA<FileImage>());

      await unmountAndFlush(tester);
    });
  });

  group('Duplicate loading prevention & error recovery', () {
    testWidgets(
      'ComicImage remount hits bounded memory cache on frame 0 without loading flash or disk meta rewrite',
      (tester) async {
      final root = await createTempRoot(tester, 'mem_cache_');
      const url = 'https://img4.wnimg2.cfd/data/perf/remount_1.png';
      late String metaPath;
      late String dataPath;

      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initAllConfigs();
        final png = _createTestPng(width: 4, height: 6, seed: 2);
        dataPath = await _seedDiskCacheImage(url: url, pngBytes: png, width: 4, height: 6);
        final key = _cacheKeyFor(url);
        metaPath = p.join(dataDir.path, cache.imageCacheDirName, '$key.meta.json');
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ComicImage(url: url, width: 200, height: 300, upscale: true),
          ),
        ),
      );
      await _pumpUntil(tester, () => find.byType(Image).evaluate().isNotEmpty);

      final metaContentBefore = await tester.runAsync(() => File(metaPath).readAsString());

      // Unmount and remount a brand new ComicImage for the same URL.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ComicImage(url: url, width: 200, height: 300, upscale: true),
          ),
        ),
      );

      // Frame 0: Image renders synchronously from initialData with zero loading icon flash!
      expect(find.byType(Image), findsOneWidget);
      expect(find.byIcon(Icons.downloading), findsNothing);

      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      final metaContentAfter = await tester.runAsync(() => File(metaPath).readAsString());
      expect(metaContentAfter, equals(metaContentBefore));

      // After cached metadata is removed (e.g. cache clean), stale memory entry
      // is invalidated and ComicImage falls back to methods.cacheImage.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
      await tester.runAsync(() async {
        if (await File(metaPath).exists()) {
          await File(metaPath).delete();
        }
        try {
          if (await File(dataPath).exists()) {
            await File(dataPath).delete();
          }
        } catch (_) {
          // On Windows, FileImage may retain a transient mmap handle briefly.
        }
      });
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ComicImage(url: url, width: 200, height: 300, upscale: true),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => find.byIcon(Icons.error_outline).evaluate().isNotEmpty,
        debugInfo: () =>
            'metaExists=${File(metaPath).existsSync()}, '
            'dataExists=${File(dataPath).existsSync()}, '
            'images=${find.byType(Image).evaluate().length}, '
            'loading=${find.byIcon(Icons.downloading).evaluate().length}',
      );
      expect(find.byIcon(Icons.error_outline), findsOneWidget);

      await unmountAndFlush(tester);
    }, timeout: const Timeout(Duration(seconds: 20)));

    test('ComicImageProvider evicts failed cache entry so subsequent retry succeeds once file exists', () async {
      final root = await Directory.systemTemp.createTemp('wnacg_provider_evict_');
      tempDirs.add(root);
      await initStorage(root: root.path);
      await initHost();

      const url = 'https://img4.wnimg2.cfd/data/perf/retry_page.png';
      final provider = ComicImageProvider(url: url);

      // First resolve fails offline because file is not cached yet.
      final errCompleter = Completer<Object>();
      final stream1 = provider.resolve(ImageConfiguration.empty);
      final listener1 = ImageStreamListener(
        (info, _) => info.dispose(),
        onError: (error, _) {
          if (!errCompleter.isCompleted) errCompleter.complete(error);
        },
      );
      stream1.addListener(listener1);
      final firstErr = await errCompleter.future;
      stream1.removeListener(listener1);
      expect(firstErr, isNotNull);

      // Now seed the disk cache and resolve again -> must NOT stay stuck on cached error!
      final png = _createTestPng(width: 6, height: 9, seed: 3);
      await _seedDiskCacheImage(url: url, pngBytes: png, width: 6, height: 9);

      final sizeCompleter = Completer<Size>();
      final stream2 = provider.resolve(ImageConfiguration.empty);
      final listener2 = ImageStreamListener(
        (info, _) {
          final size = Size(info.image.width.toDouble(), info.image.height.toDouble());
          info.dispose();
          if (!sizeCompleter.isCompleted) sizeCompleter.complete(size);
        },
        onError: (error, st) {
          if (!sizeCompleter.isCompleted) sizeCompleter.completeError(error, st);
        },
      );
      stream2.addListener(listener2);
      final decodedSize = await sizeCompleter.future;
      stream2.removeListener(listener2);
      expect(decodedSize, equals(const Size(6, 9)));
    });
  });

  group('List scrolling virtualization', () {
    for (final mode in PagerViewMode.values) {
      testWidgets('ComicList($mode) lazily builds only visible window for 80 comics', (tester) async {
        final root = await createTempRoot(tester, 'list_${mode.name}_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllConfigs(pagerViewMode: mode, pagerColumns: 3);
        });

        final comics = List<ComicSimple>.generate(
          80,
          (i) => ComicSimple(
            id: 1000 + i,
            cover: 'https://img4.wnimg2.cfd/data/perf/list_$i.png',
            title: 'Comic Title $i',
            favouriteId: 0,
          ),
        );

        var scrollNotified = 0;
        final controller = ScrollController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicList(
                data: comics,
                controller: controller,
                onScroll: () => scrollNotified++,
              ),
            ),
          ),
        );
        await tester.pump();

        // Previously titleAndCover used ListView(children: [Wrap(...)]) mounting ALL 80 items.
        // Now every mode must lazily build far fewer than 80 ComicImages.
        final mountedImages = find.byType(ComicImage).evaluate().length;
        expect(mountedImages, greaterThan(0));
        expect(mountedImages, lessThan(40));

        await tester.drag(find.byType(Scrollable).first, const Offset(0, -300));
        await tester.pump();
        expect(scrollNotified, greaterThan(0));

        await unmountAndFlush(tester);
      });
    }
  });

  group('Long strip, WebToon/FreeZoom, Gallery, and TwoPageGallery stability', () {
    testWidgets('WebToon & FreeZoom lazily mount long-strip pages and apply true aspect ratio', (tester) async {
      for (final type in [ReaderType.webtoon, ReaderType.webToonFreeZoom]) {
        final root = await createTempRoot(tester, 'wt_${type.name}_');
        final pages = List<ComicPage>.generate(
          40,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/perf/long_${type.name}_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllConfigs(readerType: type);
          // Seed first 6 pages as 10x30 long strips (1:3 aspect ratio).
          for (var i = 0; i < 6; i++) {
            final png = _createTestPng(width: 10, height: 30, seed: i + 1);
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: png,
              width: 10,
              height: 30,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 50001,
                cover: 'https://img4.wnimg2.cfd/data/perf/c.png',
                title: 'Long Strip Comic',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () => find.byType(ComicImage).evaluate().isNotEmpty &&
              tester.widget<ComicImage>(find.byType(ComicImage).first).height! >
                  tester.widget<ComicImage>(find.byType(ComicImage).first).width! * 2.5,
        );

        // Realistic placeholder height + lazy builder keeps simultaneous mounted pages bounded.
        final mountedCount = find.byType(ComicImage).evaluate().length;
        expect(mountedCount, lessThan(15));

        final firstPage = tester.widget<ComicImage>(find.byType(ComicImage).first);
        expect(firstPage.height, closeTo(firstPage.width! * 3.0, 0.5));
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      }
    });

    testWidgets('Gallery and TwoPageGallery enforce bounded PhotoView scale and handle out-of-range initRank & 1-page comic', (tester) async {
      for (final type in [ReaderType.gallery, ReaderType.twoPageGallery]) {
        final root = await createTempRoot(tester, 'gal_${type.name}_');
        final pages = List<ComicPage>.generate(
          5,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/perf/gal_${type.name}_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllConfigs(readerType: type);
          for (var i = 0; i < pages.length; i++) {
            final png = _createTestPng(width: 4, height: 6, seed: 10 + i);
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: png,
              width: 4,
              height: 6,
            );
          }
        });

        // Out-of-range initRank (99 on 5-page comic) must clamp safely without crashing.
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 50002,
                cover: 'https://img4.wnimg2.cfd/data/perf/c2.png',
                title: 'Gallery Scale Test',
                favouriteId: 0,
              ),
              initRank: 99,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () => find.byType(PhotoView).evaluate().isNotEmpty,
        );
        expect(tester.takeException(), isNull);

        final pv = tester.widget<PhotoView>(find.byType(PhotoView).first);
        expect(pv.minScale, equals(PhotoViewComputedScale.contained));
        expect(pv.initialScale, equals(PhotoViewComputedScale.contained));
        expect(pv.maxScale, isNotNull);

        // Single-page comic must not crash FlutterSlider (max <= min).
        await unmountAndFlush(tester);
        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 50003,
                cover: 'https://img4.wnimg2.cfd/data/perf/c3.png',
                title: 'Single Page Comic',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: [pages.first]),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byType(PhotoView).evaluate().isNotEmpty,
        );
        expect(find.byType(FlutterSlider), findsNothing);
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      }
    });

    testWidgets('TwoPageGallery turns spreads forward and backward cleanly across odd page count', (tester) async {
      final root = await createTempRoot(tester, 'twopage_turn_');
      final pages = List<ComicPage>.generate(
        5,
        (i) => ComicPage(
          caption: '${i + 1}.png',
          url: 'https://img4.wnimg2.cfd/data/perf/tp_$i.png',
        ),
      );
      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initAllConfigs(readerType: ReaderType.twoPageGallery);
        for (var i = 0; i < pages.length; i++) {
          final png = _createTestPng(width: 4, height: 6, seed: 30 + i);
          await _seedDiskCacheImage(
            url: pages[i].url,
            pngBytes: png,
            width: 4,
            height: 6,
          );
        }
      });

      await tester.pumpWidget(
        MaterialApp(
          home: ComicReaderScreen(
            comic: const ComicSimple(
              id: 50004,
              cover: 'https://img4.wnimg2.cfd/data/perf/c_tp.png',
              title: 'Two Page Spread Turn',
              favouriteId: 0,
            ),
            initRank: 0,
            loadResult: () async => ComicPagesResult(pages: pages),
          ),
        ),
      );

      await _pumpUntil(
        tester,
        () =>
            find.byType(FlutterSlider).evaluate().isNotEmpty &&
            find.byType(PhotoView).evaluate().isNotEmpty,
      );

      // Default direction is topToBottom: bottom third advances one spread (0 -> 2 -> 4).
      await tester.tapAt(const Offset(400, 470));
      await _pumpUntil(
        tester,
        () => tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values.first == 2.0,
      );
      await tester.tapAt(const Offset(400, 470));
      await _pumpUntil(
        tester,
        () => tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values.first == 4.0,
      );

      // Top third goes backward one spread (4 -> 2).
      await tester.tapAt(const Offset(400, 120));
      await _pumpUntil(
        tester,
        () => tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values.first == 2.0,
      );

      expect(tester.takeException(), isNull);
      await unmountAndFlush(tester);
    });
  });

  group('Post-dispose task & lifecycle safety', () {
    testWidgets('Unmounting ComicReaderScreen while pages are loading produces zero errors or pending timers', (tester) async {
      final root = await createTempRoot(tester, 'dispose_reader_');
      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initAllConfigs(readerType: ReaderType.webtoon);
      });

      final pendingLoad = Completer<ComicPagesResult>();
      await tester.pumpWidget(
        MaterialApp(
          home: ComicReaderScreen(
            comic: const ComicSimple(
              id: 60001,
              cover: 'https://img4.wnimg2.cfd/data/perf/c4.png',
              title: 'Dispose Test',
              favouriteId: 0,
            ),
            loadResult: () => pendingLoad.future,
          ),
        ),
      );
      await tester.pump();

      // Unmount before loadResult completes.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      pendingLoad.complete(const ComicPagesResult(pages: []));
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));

      expect(tester.takeException(), isNull);
    });

    testWidgets('ComicInfoScreen handles didPopNext followed by immediate unmount without setState-after-dispose', (tester) async {
      final root = await createTempRoot(tester, 'dispose_info_');
      site.setSiteHttpClient(
        MockClient(
          (_) async => http.Response.bytes(
            utf8.encode(
              '<html><body><div class="uwconn"><label>分类：同人誌</label></div></body></html>',
            ),
            200,
            headers: const {'content-type': 'text/html; charset=utf-8'},
          ),
        ),
      );
      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initAllConfigs();
      });

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          navigatorObservers: [routeObserver],
          home: const ComicInfoScreen(
            ComicSimple(
              id: 60002,
              cover: 'https://img4.wnimg2.cfd/data/perf/c5.png',
              title: 'Info Dispose Test',
              favouriteId: 0,
            ),
          ),
        ),
      );
      await tester.pump();

      // Push a route on top, then pop it to trigger didPopNext(), and immediately unmount.
      unawaited(
        navKey.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Top'))),
        ),
      );
      await tester.pump();
      navKey.currentState!.pop();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));

      expect(tester.takeException(), isNull);
    });
  });
}

String _cacheKeyFor(String url) {
  final uri = Uri.parse(url);
  final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
  return sha256.convert(utf8.encode(canonical)).toString();
}

Future<String> _seedDiskCacheImage({
  required String url,
  required Uint8List pngBytes,
  required int width,
  required int height,
}) async {
  final cacheKey = _cacheKeyFor(url);
  final cacheDir = Directory(
    p.normalize(p.join(dataDir.path, cache.imageCacheDirName)),
  );
  if (!await cacheDir.exists()) {
    await cacheDir.create(recursive: true);
  }
  final fileName = '$cacheKey.png';
  final dataFile = File(p.join(cacheDir.path, fileName));
  await dataFile.writeAsBytes(pngBytes, flush: true);

  final stat = await dataFile.stat();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final metaFile = File(p.join(cacheDir.path, '$cacheKey.meta.json'));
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
  return p.normalize(dataFile.path);
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  int maxAttempts = 120,
  String Function()? debugInfo,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump();
    if (ready()) return;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 30));
    if (ready()) return;
  }
  final extra = debugInfo == null ? '' : ' (${debugInfo()})';
  fail('Timed out waiting for expected widget state.$extra');
}

Future<void> _deleteDirBestEffort(Directory dir) async {
  if (!await dir.exists()) return;
  try {
    await dir.delete(recursive: true);
  } catch (_) {}
}

class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _BlockAllHttpClient();
}

class _BlockAllHttpClient implements HttpClient {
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
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      Future.error(const SocketException('Offline test'));
  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);
  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _createTestPng({
  required int width,
  required int height,
  required int seed,
}) {
  final raw = BytesBuilder(copy: false);
  for (var y = 0; y < height; y++) {
    raw.addByte(0);
    for (var x = 0; x < width; x++) {
      raw.addByte((seed * 37 + x * 11) & 0xFF);
      raw.addByte((seed * 17 + y * 13) & 0xFF);
      raw.addByte((seed * 29 + x + y) & 0xFF);
      raw.addByte(0xFF);
    }
  }
  final compressed = zlib.encode(raw.toBytes());
  final out = BytesBuilder(copy: false);
  out.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdr = BytesBuilder(copy: false)
    ..add(_uint32be(width))
    ..add(_uint32be(height))
    ..addByte(8)
    ..addByte(6)
    ..addByte(0)
    ..addByte(0)
    ..addByte(0);
  _writeChunk(out, 'IHDR', ihdr.toBytes());
  _writeChunk(out, 'IDAT', compressed);
  _writeChunk(out, 'IEND', const <int>[]);
  return out.toBytes();
}

void _writeChunk(BytesBuilder out, String type, List<int> data) {
  final typeBytes = ascii.encode(type);
  out.add(_uint32be(data.length));
  out.add(typeBytes);
  out.add(data);
  final crcInput = BytesBuilder(copy: false)
    ..add(typeBytes)
    ..add(data);
  out.add(_uint32be(_crc32(crcInput.toBytes())));
}

List<int> _uint32be(int v) => <int>[
      (v >> 24) & 0xFF,
      (v >> 16) & 0xFF,
      (v >> 8) & 0xFF,
      v & 0xFF,
    ];

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : (crc >>> 1);
    }
  }
  return crc ^ 0xFFFFFFFF;
}
