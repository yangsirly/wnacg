import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:another_xlider/another_xlider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:photo_view/photo_view_gallery.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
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
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/components/reader_press_zoom.dart';
import 'package:zoomable_positioned_list/zoomable_positioned_list.dart'
    as zoomable;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_slider_compat_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initReaderConfigs({
    required ReaderType readerType,
    ReaderDirection direction = ReaderDirection.topToBottom,
    ReaderControllerType controllerType = ReaderControllerType.controller,
    ReaderSliderPosition sliderPosition = ReaderSliderPosition.bottom,
  }) async {
    await methods.saveProperty(k: 'readerType', v: readerType.toString());
    await methods.saveProperty(k: 'readerDirection', v: direction.toString());
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: controllerType.toString(),
    );
    await methods.saveProperty(
      k: 'reader_slider_position',
      v: sliderPosition.toString(),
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
    await setFullScreenShowPageNumber(true);
    await initTwoPageDirection();
    await initReaderTwoPageDirection();
    await initVolumeController();
    await initNoReaderAnime();
    await setNoReaderAnime(true);
    await initContentConvert();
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
      await _deleteDirBestEffort(dir);
    }
    tempDirs.clear();
  });

  group('Bottom slider consistency across all 4 reader modes', () {
    for (final readerType in ReaderType.values) {
      testWidgets(
        '$readerType: displays bottom slider & page counter, real drag jumps & saves progress, fullscreen hides bar',
        (tester) async {
          final root = await createTempRoot(tester, 'all_${readerType.name}_');
          const comicId = 81001;
          final pages = List<ComicPage>.generate(
            8,
            (i) => ComicPage(
              caption: '${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/sc/${readerType.name}_$i.png',
            ),
          );

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await initReaderConfigs(
              readerType: readerType,
              direction: readerType == ReaderType.gallery ||
                      readerType == ReaderType.twoPageGallery
                  ? ReaderDirection.leftToRight
                  : ReaderDirection.topToBottom,
              controllerType: ReaderControllerType.controller,
              sliderPosition: ReaderSliderPosition.bottom,
            );
            for (var i = 0; i < pages.length; i++) {
              final png = _createTestPng(width: 8, height: 12, seed: i + 1);
              await _seedDiskCacheImage(
                url: pages[i].url,
                pngBytes: png,
                width: 8,
                height: 12,
              );
            }
          });

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
              navigatorObservers: [routeObserver],
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: comicId,
                  cover: 'https://img4.wnimg2.cfd/data/sc/cover.png',
                  title: '进度条一致性测试',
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
                find
                    .byKey(const ValueKey<String>('reader_bottom_page_indicator'))
                    .evaluate()
                    .isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          expect(find.byType(FlutterSlider), findsOneWidget);
          expect(_sliderValue(tester), equals(0));
          expect(_bottomPageIndicatorText(tester), equals('1/8'));

          // Real horizontal drag on the slider thumb toward ~70% along track.
          await _dragHorizontalSliderToFraction(tester, 0.72);
          await _pumpUntil(
            tester,
            () => _sliderValue(tester) >= 4,
          );

          final jumpedIndex = _sliderValue(tester);
          expect(jumpedIndex, greaterThanOrEqualTo(4));
          expect(_bottomPageIndicatorText(tester), equals('${jumpedIndex + 1}/8'));
          await _waitForViewLog(tester, comicId, expectedRank: jumpedIndex);

          if (readerType == ReaderType.webtoon ||
              readerType == ReaderType.webToonFreeZoom) {
            expect(
              _mountedWebToonUrls(tester),
              contains(pages[jumpedIndex].url),
            );
          } else {
            expect(find.byType(PhotoViewGallery), findsOneWidget);
          }

          // Toggle fullscreen via bottom bar button -> bottom bar hides cleanly
          // (no persistent bar added).
          await tester.tap(find.byIcon(Icons.fullscreen));
          await _pumpUntil(
            tester,
            () => find.byType(FlutterSlider).evaluate().isEmpty,
          );
          expect(
            find.byKey(const ValueKey<String>('reader_bottom_page_indicator')),
            findsNothing,
          );
          expect(tester.takeException(), isNull);

          await unmountAndFlush(tester);
        },
      );
    }
  });

  group('webToonFreeZoom bottom slider drag, mode/chapter switch, single page, zoomed & narrow screen', () {
    testWidgets(
      'webToonFreeZoom: real drag forward & backward updates position/DB, and switching modes preserves bottom slider & page',
      (tester) async {
        final root = await createTempRoot(tester, 'fz_drag_switch_');
        const comicId = 81002;
        final pages = List<ComicPage>.generate(
          10,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/sc/fz_ds_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webToonFreeZoom,
            direction: ReaderDirection.topToBottom,
            controllerType: ReaderControllerType.controller,
            sliderPosition: ReaderSliderPosition.bottom,
          );
          for (var i = 0; i < pages.length; i++) {
            final png = _createTestPng(width: 8, height: 14, seed: 20 + i);
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: png,
              width: 8,
              height: 14,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: comicId,
                cover: 'https://img4.wnimg2.cfd/data/sc/c2.png',
                title: '自由缩放拖拽与切换',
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
              _noLoadingIconsInReader(tester),
        );

        expect(_bottomPageIndicatorText(tester), equals('1/10'));

        // Drag forward to near end (~80%).
        await _dragHorizontalSliderToFraction(tester, 0.80);
        await _pumpUntil(tester, () => _sliderValue(tester) >= 6);
        final forwardIndex = _sliderValue(tester);
        expect(forwardIndex, greaterThanOrEqualTo(6));
        expect(_bottomPageIndicatorText(tester), equals('${forwardIndex + 1}/10'));
        await _waitForViewLog(tester, comicId, expectedRank: forwardIndex);
        expect(_mountedWebToonUrls(tester), contains(pages[forwardIndex].url));

        // Drag backward toward page ~2 (index 1..3).
        await _dragHorizontalSliderToFraction(tester, 0.22);
        await _pumpUntil(tester, () => _sliderValue(tester) <= 3);
        final backIndex = _sliderValue(tester);
        expect(backIndex, lessThan(forwardIndex));
        expect(_bottomPageIndicatorText(tester), equals('${backIndex + 1}/10'));
        await _waitForViewLog(tester, comicId, expectedRank: backIndex);

        // Switch mode webToonFreeZoom -> webtoon -> webToonFreeZoom via More panel.
        await _switchReaderModeInPanel(tester, '连续滚动', ReaderType.webtoon);
        expect(find.byType(FlutterSlider), findsOneWidget);
        expect(_sliderValue(tester), equals(backIndex));
        expect(_bottomPageIndicatorText(tester), equals('${backIndex + 1}/10'));

        await _switchReaderModeInPanel(
          tester,
          '连续滚动（自由缩放）',
          ReaderType.webToonFreeZoom,
        );
        expect(find.byType(FlutterSlider), findsOneWidget);
        expect(_sliderValue(tester), equals(backIndex));
        expect(_bottomPageIndicatorText(tester), equals('${backIndex + 1}/10'));
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'Single-page comic and multi-page -> single-page chapter switch handle slider cleanly without crash',
      (tester) async {
        final root = await createTempRoot(tester, 'single_and_replace_');
        final multiPages = List<ComicPage>.generate(
          5,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/sc/ch1_$i.png',
          ),
        );
        const singlePage = <ComicPage>[
          ComicPage(
            caption: 'only.png',
            url: 'https://img4.wnimg2.cfd/data/sc/ch2_0.png',
          ),
        ];

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webToonFreeZoom,
            sliderPosition: ReaderSliderPosition.bottom,
          );
          for (var i = 0; i < multiPages.length; i++) {
            final png = _createTestPng(width: 8, height: 12, seed: 40 + i);
            await _seedDiskCacheImage(
              url: multiPages[i].url,
              pngBytes: png,
              width: 8,
              height: 12,
            );
          }
          final png = _createTestPng(width: 8, height: 12, seed: 99);
          await _seedDiskCacheImage(
            url: singlePage.first.url,
            pngBytes: png,
            width: 8,
            height: 12,
          );
        });

        // 1. Direct single-page comic in webToonFreeZoom.
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 81003,
                cover: 'https://img4.wnimg2.cfd/data/sc/c3.png',
                title: '单页自由缩放测试',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => const ComicPagesResult(pages: singlePage),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.byType(zoomable.ZoomablePositionedList).evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );

        expect(find.byType(FlutterSlider), findsNothing);
        expect(_bottomPageIndicatorText(tester), equals('1/1'));
        expect(tester.takeException(), isNull);

        // 2. Replace comic from multi-page (5 pages, jumped to page 3) -> single-page (1 page).
        await unmountAndFlush(tester);
        final pageNotifier = ValueNotifier<ComicPagesResult>(
          ComicPagesResult(pages: multiPages),
        );
        final comicIdNotifier = ValueNotifier<int>(81004);
        addTearDown(pageNotifier.dispose);
        addTearDown(comicIdNotifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ValueListenableBuilder<int>(
              valueListenable: comicIdNotifier,
              builder: (context, id, _) {
                return ComicReaderScreen(
                  key: ValueKey<int>(id),
                  comic: ComicSimple(
                    id: id,
                    cover: 'https://img4.wnimg2.cfd/data/sc/c4.png',
                    title: '章节替换测试 $id',
                    favouriteId: 0,
                  ),
                  initRank: 0,
                  loadResult: () async => pageNotifier.value,
                );
              },
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.byType(FlutterSlider).evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );
        await _dragHorizontalSliderToFraction(tester, 0.65);
        await _pumpUntil(tester, () => _sliderValue(tester) >= 2);
        expect(_bottomPageIndicatorText(tester), equals('${_sliderValue(tester) + 1}/5'));

        // Switch to single-page comic.
        pageNotifier.value = const ComicPagesResult(pages: singlePage);
        comicIdNotifier.value = 81005;
        await _pumpUntil(
          tester,
          () =>
              find.text('章节替换测试 81005').evaluate().isNotEmpty &&
              find.byType(zoomable.ZoomablePositionedList).evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );
        expect(find.byType(FlutterSlider), findsNothing);
        expect(_bottomPageIndicatorText(tester), equals('1/1'));
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'webToonFreeZoom zoomed state: dragging bottom slider while zoomed jumps reliably, updates indicator/DB, and allows unzooming',
      (tester) async {
        final root = await createTempRoot(tester, 'fz_zoomed_drag_');
        const comicId = 81006;
        final pages = List<ComicPage>.generate(
          8,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/sc/fz_zoom_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webToonFreeZoom,
            direction: ReaderDirection.topToBottom,
            controllerType: ReaderControllerType.controller,
            sliderPosition: ReaderSliderPosition.bottom,
          );
          for (var i = 0; i < pages.length; i++) {
            final png = _createTestPng(width: 10, height: 18, seed: 60 + i);
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: png,
              width: 10,
              height: 18,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: comicId,
                cover: 'https://img4.wnimg2.cfd/data/sc/c6.png',
                title: '放大后进度条跳页测试',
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
              find.byType(zoomable.ZoomablePositionedList).evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );

        // Double-tap viewer to enter ZoomablePositionedList zoomed state (~2x).
        const tapPos = Offset(300, 300);
        await tester.tapAt(tapPos);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(tapPos);
        await tester.pumpAndSettle();

        final zoomedScaleBefore = _zoomableListScale(tester);
        expect(zoomedScaleBefore, greaterThan(1.5));

        // Drag bottom slider while zoomed -> must jump cleanly without exception.
        await _dragHorizontalSliderToFraction(tester, 0.72);
        await _pumpUntil(tester, () => _sliderValue(tester) >= 4);

        final jumpedIndex = _sliderValue(tester);
        expect(jumpedIndex, greaterThanOrEqualTo(4));
        expect(_bottomPageIndicatorText(tester), equals('${jumpedIndex + 1}/8'));
        await _waitForViewLog(tester, comicId, expectedRank: jumpedIndex);
        expect(_mountedWebToonUrls(tester), contains(pages[jumpedIndex].url));
        // ZoomablePositionedList._jumpTo preserves current zoom scale.
        expect(_zoomableListScale(tester), closeTo(zoomedScaleBefore, 0.01));
        expect(tester.takeException(), isNull);

        // User can double-tap to restore 1.0x cleanly after jumping while zoomed.
        await tester.tapAt(tapPos);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tapAt(tapPos);
        await tester.pumpAndSettle();
        expect(_zoomableListScale(tester), closeTo(1.0, 0.01));
        expect(tester.takeException(), isNull);

        // Subsequent drag back to page 1 works normally.
        await _dragHorizontalSliderToFraction(tester, 0.05);
        await _pumpUntil(tester, () => _sliderValue(tester) <= 1);
        expect(
          _bottomPageIndicatorText(tester),
          equals('${_sliderValue(tester) + 1}/8'),
        );
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'Narrow screen (320px width + 1.6x text scale + 120 pages) displays current/total cleanly without overflow and does not obstruct press-zoom',
      (tester) async {
        final root = await createTempRoot(tester, 'narrow_screen_');
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final pages = List<ComicPage>.generate(
          120,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/sc/narrow_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webToonFreeZoom,
            direction: ReaderDirection.topToBottom,
            controllerType: ReaderControllerType.controller,
            sliderPosition: ReaderSliderPosition.bottom,
          );
          for (var i = 0; i < 6; i++) {
            final png = _createTestPng(width: 8, height: 12, seed: 80 + i);
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: png,
              width: 8,
              height: 12,
            );
          }
          // Seed pages around the jumped region too so rendering has local bytes.
          for (var i = 90; i < 120; i++) {
            final png = _createTestPng(width: 8, height: 12, seed: 100 + (i % 30));
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: png,
              width: 8,
              height: 12,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            builder: (context, child) {
              return MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.6),
                ),
                child: child!,
              );
            },
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 81007,
                cover: 'https://img4.wnimg2.cfd/data/sc/c7.png',
                title: '狭屏进度条测试',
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
              find
                  .byKey(const ValueKey<String>('reader_bottom_page_indicator'))
                  .evaluate()
                  .isNotEmpty,
        );

        expect(tester.takeException(), isNull);
        expect(_bottomPageIndicatorText(tester), equals('1/120'));
        final sliderBox = tester.renderObject<RenderBox>(
          find.byType(FlutterSlider),
        );
        expect(sliderBox.size.width, greaterThanOrEqualTo(110));

        // Drag slider to near end (~90% -> >= 100/120) and verify 3-digit counter fits without overflow
        // and dragging bottom slider never triggers press-zoom.
        await _dragHorizontalSliderToFraction(tester, 0.90);
        await _pumpUntil(tester, () => _sliderValue(tester) >= 95);
        final jumped = _sliderValue(tester);
        expect(_bottomPageIndicatorText(tester), equals('${jumped + 1}/120'));
        expect(_pressZoomTransform(tester).isIdentity(), isTrue);
        expect(tester.takeException(), isNull);

        // Verify Android press-zoom in reading viewport is NOT obstructed by bottom bar.
        final viewportBox =
            tester.renderObject<RenderBox>(find.byType(ReaderPressZoom));
        final holdGlobal = viewportBox.localToGlobal(
          Offset(viewportBox.size.width * 0.5, viewportBox.size.height * 0.45),
        );
        final holdGesture = await tester.startGesture(holdGlobal);
        await tester.pump(const Duration(milliseconds: 320));
        await tester.pump(const Duration(milliseconds: 220));
        expect(
          _pressZoomTransform(tester).getMaxScaleOnAxis(),
          closeTo(2.0, 0.02),
        );
        await holdGesture.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));
        expect(_pressZoomTransform(tester).isIdentity(), isTrue);
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'webToonFreeZoom horizontal direction (leftToRight) supports bottom slider real drag & page counter',
      (tester) async {
        final root = await createTempRoot(tester, 'fz_horiz_');
        const comicId = 81008;
        final pages = List<ComicPage>.generate(
          6,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/sc/fz_h_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webToonFreeZoom,
            direction: ReaderDirection.leftToRight,
            controllerType: ReaderControllerType.controller,
            sliderPosition: ReaderSliderPosition.bottom,
          );
          for (var i = 0; i < pages.length; i++) {
            final png = _createTestPng(width: 12, height: 16, seed: 110 + i);
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: png,
              width: 12,
              height: 16,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: comicId,
                cover: 'https://img4.wnimg2.cfd/data/sc/c8.png',
                title: '横向自由缩放进度条测试',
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
              _noLoadingIconsInReader(tester),
        );
        expect(_bottomPageIndicatorText(tester), equals('1/6'));

        await _dragHorizontalSliderToFraction(tester, 0.75);
        await _pumpUntil(tester, () => _sliderValue(tester) >= 3);
        final jumped = _sliderValue(tester);
        expect(_bottomPageIndicatorText(tester), equals('${jumped + 1}/6'));
        await _waitForViewLog(tester, comicId, expectedRank: jumped);
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );
  });
}

int _sliderValue(WidgetTester tester) {
  final slider = tester.widget<FlutterSlider>(find.byType(FlutterSlider));
  return slider.values.first.round();
}

String _bottomPageIndicatorText(WidgetTester tester) {
  final text = tester.widget<Text>(
    find.byKey(const ValueKey<String>('reader_bottom_page_indicator')),
  );
  return text.data ?? '';
}

Set<String> _mountedWebToonUrls(WidgetTester tester) {
  return tester
      .widgetList<ComicImage>(find.byType(ComicImage))
      .map((img) => img.url)
      .toSet();
}

double _zoomableListScale(WidgetTester tester) {
  final transformFinder = find.descendant(
    of: find.byType(zoomable.ZoomablePositionedList),
    matching: find.byType(Transform),
  );
  final transform = tester.widget<Transform>(transformFinder.first);
  return transform.transform.getMaxScaleOnAxis();
}

Matrix4 _pressZoomTransform(WidgetTester tester) {
  final transform = tester.widget<Transform>(
    find.byKey(kReaderPressZoomTransformKey),
  );
  return transform.transform;
}

Future<void> _dragHorizontalSliderToFraction(
  WidgetTester tester,
  double fraction,
) async {
  final sliderFinder = find.byType(FlutterSlider);
  final sliderRect = tester.getRect(sliderFinder);
  final handlerFinder = find.descendant(
    of: sliderFinder,
    matching: find.byKey(const Key('rightHandler')),
  );
  final start = tester.getCenter(handlerFinder);
  final targetX =
      sliderRect.left + sliderRect.width * fraction.clamp(0.02, 0.98);
  final gesture = await tester.startGesture(start);
  await tester.pump();
  const steps = 8;
  final dx = (targetX - start.dx) / steps;
  for (var i = 0; i < steps; i++) {
    await gesture.moveBy(Offset(dx, 0));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
}

Future<void> _switchReaderModeInPanel(
  WidgetTester tester,
  String optionLabel,
  ReaderType expectedType,
) async {
  await tester.tap(find.byIcon(Icons.more_horiz));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(find.text('阅读模式'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.tap(
    find.descendant(
      of: find.byType(SimpleDialog),
      matching: find.text(optionLabel),
    ),
  );
  await _pumpUntil(tester, () => currentReaderType == expectedType);
  await tester.pump(const Duration(milliseconds: 300));
  Navigator.of(tester.element(find.text('阅读模式'))).pop();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await _pumpUntil(
    tester,
    () =>
        find.byType(FlutterSlider).evaluate().isNotEmpty &&
        _noLoadingIconsInReader(tester),
  );
}

bool _noLoadingIconsInReader(WidgetTester tester) {
  return find
      .descendant(
        of: find.byType(ComicReaderScreen),
        matching: find.byIcon(Icons.refresh),
      )
      .evaluate()
      .isEmpty;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 25));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    if (predicate()) {
      return;
    }
  }
  fail('Timed out waiting for condition in reader_slider_compat_test.');
}

Future<void> _waitForViewLog(
  WidgetTester tester,
  int comicId, {
  required int expectedRank,
}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    final saved = await tester.runAsync(() => methods.loadViewLog(comicId));
    if (saved == expectedRank) {
      return;
    }
    await tester.pump(const Duration(milliseconds: 30));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  final actual = await tester.runAsync(() => methods.loadViewLog(comicId));
  expect(actual, equals(expectedRank));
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

Uint8List _createTestPng({
  required int width,
  required int height,
  int seed = 1,
}) {
  final raw = BytesBuilder(copy: false);
  for (var y = 0; y < height; y++) {
    raw.addByte(0);
    for (var x = 0; x < width; x++) {
      raw.addByte((seed * 37 + x * 13) & 0xFF);
      raw.addByte((seed * 53 + y * 17) & 0xFF);
      raw.addByte((seed * 71 + x + y) & 0xFF);
      raw.addByte(0xFF);
    }
  }
  final ihdr = BytesBuilder(copy: false)
    ..add(_be32(width))
    ..add(_be32(height))
    ..addByte(8)
    ..addByte(6)
    ..addByte(0)
    ..addByte(0)
    ..addByte(0);
  final compressed = Uint8List.fromList(zlib.encode(raw.toBytes()));
  final out = BytesBuilder(copy: false)
    ..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10])
    ..add(_pngChunk('IHDR', ihdr.toBytes()))
    ..add(_pngChunk('IDAT', compressed))
    ..add(_pngChunk('IEND', Uint8List(0)));
  return out.toBytes();
}

Uint8List _pngChunk(String type, Uint8List data) {
  final typeBytes = ascii.encode(type);
  final body = BytesBuilder(copy: false)
    ..add(typeBytes)
    ..add(data);
  final bodyBytes = body.toBytes();
  final out = BytesBuilder(copy: false)
    ..add(_be32(data.length))
    ..add(bodyBytes)
    ..add(_be32(_crc32(bodyBytes)));
  return out.toBytes();
}

Uint8List _be32(int v) => Uint8List.fromList(<int>[
      (v >> 24) & 0xFF,
      (v >> 16) & 0xFF,
      (v >> 8) & 0xFF,
      v & 0xFF,
    ]);

int _crc32(Uint8List bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xEDB88320;
      } else {
        crc = crc >>> 1;
      }
    }
  }
  return (~crc) & 0xFFFFFFFF;
}

class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test: HTTP disabled');
  }
}

Future<void> _deleteDirBestEffort(Directory dir) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      return;
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}
