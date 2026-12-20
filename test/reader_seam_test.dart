import 'dart:async';
import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:math' as math;
import 'dart:typed_data' show ByteData, BytesBuilder, Endian, Uint32List, Uint8List;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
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
import 'package:wnacg/screens/components/ai_reader.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:zoomable_positioned_list/zoomable_positioned_list.dart'
    as zoomable;

const Size _androidPhysicalSize = Size(1080, 2376);
const double _androidDpr = 3.0;
const Size _androidLogicalSize = Size(360, 792);

const MethodChannel _secureStorageChannel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);

const GlobalObjectKey _boundaryKey = GlobalObjectKey('reader_seam_boundary');

class _PageSpec {
  final String name;
  final String url;
  final int width;
  final int height;
  final Color color;

  const _PageSpec({
    required this.name,
    required this.url,
    required this.width,
    required this.height,
    required this.color,
  });
}

class _RawImageEntry {
  final Element element;
  final RawImage widget;
  final Rect boxRect;
  final Rect paintedRect;
  final Color? sampledColor;

  const _RawImageEntry({
    required this.element,
    required this.widget,
    required this.boxRect,
    required this.paintedRect,
    required this.sampledColor,
  });
}

class _ColumnPixelScan {
  final int x;
  final int? prevLastRow;
  final int? nextFirstRow;
  final int gapRows;
  final int blackRowsBetween;
  final int nonMatchingRowsBetween;

  const _ColumnPixelScan({
    required this.x,
    required this.prevLastRow,
    required this.nextFirstRow,
    required this.gapRows,
    required this.blackRowsBetween,
    required this.nonMatchingRowsBetween,
  });
}

class _HorizontalBlackMargins {
  final int sampleY;
  final int leftBlackPx;
  final int rightBlackPx;

  const _HorizontalBlackMargins({
    required this.sampleY,
    required this.leftBlackPx,
    required this.rightBlackPx,
  });
}

class _SeamMeasurement {
  final String label;
  final Rect prevBoxRect;
  final Rect prevPaintedRect;
  final Rect nextBoxRect;
  final Rect nextPaintedRect;
  final double boxGapDp;
  final double paintedGapDp;
  final double paintedGapPx;
  final List<_ColumnPixelScan> columnScans;
  final _HorizontalBlackMargins? prevMargins;
  final _HorizontalBlackMargins? nextMargins;

  const _SeamMeasurement({
    required this.label,
    required this.prevBoxRect,
    required this.prevPaintedRect,
    required this.nextBoxRect,
    required this.nextPaintedRect,
    required this.boxGapDp,
    required this.paintedGapDp,
    required this.paintedGapPx,
    required this.columnScans,
    required this.prevMargins,
    required this.nextMargins,
  });

  int get maxBlackRowsBetween => columnScans.fold<int>(
        0,
        (best, s) => math.max(best, s.blackRowsBetween),
      );

  int get maxGapRowsBetween => columnScans.fold<int>(
        0,
        (best, s) => math.max(best, s.gapRows),
      );

  int get centerBlackRowsBetween {
    if (columnScans.isEmpty) return -1;
    return columnScans[columnScans.length ~/ 2].blackRowsBetween;
  }

  int get centerGapRowsBetween {
    if (columnScans.isEmpty) return -1;
    return columnScans[columnScans.length ~/ 2].gapRows;
  }

  String toSummaryLine() {
    final colDesc = columnScans
        .map(
          (c) =>
              'x=${c.x}[prevEnd=${c.prevLastRow},nextStart=${c.nextFirstRow},gap=${c.gapRows}px,black=${c.blackRowsBetween}px,other=${c.nonMatchingRowsBetween}px]',
        )
        .join(' ');
    final mPrev = prevMargins == null
        ? 'n/a'
        : 'L=${prevMargins!.leftBlackPx}px/R=${prevMargins!.rightBlackPx}px@y=${prevMargins!.sampleY}';
    final mNext = nextMargins == null
        ? 'n/a'
        : 'L=${nextMargins!.leftBlackPx}px/R=${nextMargins!.rightBlackPx}px@y=${nextMargins!.sampleY}';
    return 'SEAM_RESULT | $label | '
        'prevPainted=[${prevPaintedRect.left.toStringAsFixed(2)},${prevPaintedRect.top.toStringAsFixed(2)}..${prevPaintedRect.right.toStringAsFixed(2)},${prevPaintedRect.bottom.toStringAsFixed(2)}] | '
        'nextPainted=[${nextPaintedRect.left.toStringAsFixed(2)},${nextPaintedRect.top.toStringAsFixed(2)}..${nextPaintedRect.right.toStringAsFixed(2)},${nextPaintedRect.bottom.toStringAsFixed(2)}] | '
        'boxGapDp=${boxGapDp.toStringAsFixed(3)} | '
        'paintedGapDp=${paintedGapDp.toStringAsFixed(3)} (${paintedGapPx.toStringAsFixed(2)}px@3) | '
        'pixels={$colDesc} | '
        'sideBlack={prev:$mPrev, next:$mNext}';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  void configureAndroidViewport(WidgetTester tester) {
    tester.view.physicalSize = _androidPhysicalSize;
    tester.view.devicePixelRatio = _androidDpr;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_seam_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp storage directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initAllConfigsFromStorage() async {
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
    await initContentConvert();
  }

  Future<void> configureReaderPrefs({
    required ReaderType readerType,
    ReaderDirection direction = ReaderDirection.topToBottom,
    ReaderControllerType controllerType = ReaderControllerType.controller,
    ReaderSliderPosition sliderPosition = ReaderSliderPosition.bottom,
    double sideInsetPortrait = 0.0,
    ReaderSideInsetMode sideInsetMode = ReaderSideInsetMode.percent,
    double minScale = 1.0,
    double maxScale = 2.0,
    double doubleTapScale = 2.0,
    bool disableAnim = true,
  }) async {
    await setReaderDirection(direction);
    await setReaderTypeForDirection(direction, readerType);
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: controllerType.toString(),
    );
    await methods.saveProperty(
      k: 'reader_slider_position',
      v: sliderPosition.toString(),
    );
    await methods.saveProperty(
      k: 'twoPageDirection',
      v: TwoPageDirection.leftToRight.toString(),
    );
    await initAllConfigsFromStorage();
    await setReaderSideInsetMode(sideInsetMode);
    await setReaderSideInsetPortrait(sideInsetPortrait);
    await setReaderSideInsetLandscape(0.0);
    await setReaderZoomMinScale(minScale);
    await setReaderZoomMaxScale(maxScale);
    await setReaderZoomDoubleTapScale(doubleTapScale);
    await setNoReaderAnime(disableAnim);
    await setFullScreenShowPageNumber(true);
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
    HttpOverrides.global = _RejectAllHttpOverrides();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, (_) async => null);
    site.setSiteHttpClient(
      MockClient((_) async => throw const SocketException('Offline seam test')),
    );
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline seam test image HTTP blocked'),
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, null);
    HttpOverrides.global = previousHttpOverrides;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
    for (final dir in tempDirs) {
      await _deleteDirBestEffort(dir);
    }
    tempDirs.clear();
  });

  List<_PageSpec> uniform720x1024Specs(String tag) {
    const colors = <Color>[
      Color(0xFFE53935), // Page 0: Red
      Color(0xFF43A047), // Page 1: Green
      Color(0xFF1E88E5), // Page 2: Blue
      Color(0xFFFFB300), // Page 3: Amber
    ];
    return List<_PageSpec>.generate(
      colors.length,
      (i) => _PageSpec(
        name: 'p$i',
        url: 'https://img4.wnimg2.cfd/seam/$tag/u720x1024_$i.png',
        width: 720,
        height: 1024,
        color: colors[i],
      ),
    );
  }

  List<_PageSpec> mixedAspectSpecs(String tag) {
    return <_PageSpec>[
      _PageSpec(
        name: 'p0_portrait_720x1024',
        url: 'https://img4.wnimg2.cfd/seam/$tag/m0_720x1024.png',
        width: 720,
        height: 1024,
        color: const Color(0xFFE53935), // Red -> 360 x 512.0 dp
      ),
      _PageSpec(
        name: 'p1_landscape_1000x600',
        url: 'https://img4.wnimg2.cfd/seam/$tag/m1_1000x600.png',
        width: 1000,
        height: 600,
        color: const Color(0xFF43A047), // Green -> 360 x 216.0 dp
      ),
      _PageSpec(
        name: 'p2_square_800x800',
        url: 'https://img4.wnimg2.cfd/seam/$tag/m2_800x800.png',
        width: 800,
        height: 800,
        color: const Color(0xFF1E88E5), // Blue -> 360 x 360.0 dp
      ),
      _PageSpec(
        name: 'p3_odd_721x1023',
        url: 'https://img4.wnimg2.cfd/seam/$tag/m3_721x1023.png',
        width: 721,
        height: 1023,
        color: const Color(0xFFFFB300), // Amber -> 360 x 510.79056865 dp (1532.37px@3)
      ),
      _PageSpec(
        name: 'p4_tall_540x1620',
        url: 'https://img4.wnimg2.cfd/seam/$tag/m4_540x1620.png',
        width: 540,
        height: 1620,
        color: const Color(0xFFD81B60), // Magenta -> 360 x 1080.0 dp (> 792 viewport)
      ),
    ];
  }

  Future<void> seedCachedSpecs(List<_PageSpec> specs) async {
    for (final spec in specs) {
      await _seedDiskCacheImage(
        url: spec.url,
        pngBytes: _createSolidPng(
          width: spec.width,
          height: spec.height,
          fill: spec.color,
        ),
        width: spec.width,
        height: spec.height,
      );
    }
  }

  Future<void> pumpReader(
    WidgetTester tester, {
    required List<ComicPage> pages,
    int comicId = 910001,
    String title = 'Seam Test Comic',
    String cover = '',
    bool fullScreenOnInit = false,
  }) async {
    await tester.pumpWidget(
      RepaintBoundary(
        key: _boundaryKey,
        child: MaterialApp(
          theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: ComicReaderScreen(
            comic: ComicSimple(
              id: comicId,
              cover: cover,
              title: title,
              favouriteId: 0,
            ),
            initRank: 0,
            fullScreenOnInit: fullScreenOnInit,
            loadResult: () async => ComicPagesResult(pages: pages),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  // =========================================================================
  // Group 1: Preferences & actual default mode
  // =========================================================================
  group('1. Preferences & actual default mode', () {
    testWidgets(
      'fresh storage defaults to webtoon + topToBottom with zero side inset and renders seamless 720x1024 seam',
      (WidgetTester tester) async {
        configureAndroidViewport(tester);
        final root = await createTempRoot(tester, 'defaults_');
        final specs = uniform720x1024Specs('defaults');

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllConfigsFromStorage();
          await seedCachedSpecs(specs);
        });

        expect(currentReaderType, equals(ReaderType.webtoon));
        expect(currentReaderDirection, equals(ReaderDirection.topToBottom));
        expect(
          readerTypeForDirection(ReaderDirection.topToBottom),
          equals(ReaderType.webtoon),
        );
        expect(
          readerTypeForDirection(ReaderDirection.leftToRight),
          equals(ReaderType.gallery),
        );
        expect(
          readerTypeForDirection(ReaderDirection.rightToLeft),
          equals(ReaderType.gallery),
        );
        expect(
          currentReaderControllerType,
          equals(ReaderControllerType.touchOnce),
        );
        expect(
          currentReaderSliderPosition,
          equals(ReaderSliderPosition.bottom),
        );
        expect(readerSideInsetMode, equals(ReaderSideInsetMode.percent));
        expect(readerSideInsetPortrait, equals(0.0));
        expect(readerSideInsetLandscape, equals(0.0));
        expect(readerZoomMinScale, equals(1.0));
        expect(readerZoomMaxScale, equals(2.0));
        expect(readerZoomDoubleTapScale, equals(2.0));
        expect(currentWebToonScrollMode, equals(WebToonScrollMode.image));
        expect(dragRegionLock, isTrue);
        expect(currentGestureSpeed, equals(1.0));
        expect(noReaderAnime, isFalse);

        debugPrint(
          'DEFAULT_PREFS | readerType=$currentReaderType | '
          'readerDirection=$currentReaderDirection | '
          'controllerType=$currentReaderControllerType | '
          'sliderPosition=$currentReaderSliderPosition | '
          'sideInsetMode=$readerSideInsetMode portrait=$readerSideInsetPortrait landscape=$readerSideInsetLandscape | '
          'zoomScale=[$readerZoomMinScale..$readerZoomMaxScale, dbl=$readerZoomDoubleTapScale] | '
          'webtoonScrollMode=$currentWebToonScrollMode | '
          'dragRegionLock=$dragRegionLock | gestureSpeed=$currentGestureSpeed | '
          'noReaderAnime=$noReaderAnime',
        );

        await pumpReader(
          tester,
          pages: specs
              .map((s) => ComicPage(caption: s.name, url: s.url))
              .toList(growable: false),
          comicId: 910101,
          title: 'Default Mode Seam',
        );

        await _waitForDecodedPages(tester, <Color>[specs[0].color, specs[1].color]);
        expect(find.byType(zoomable.ZoomablePositionedList), findsOneWidget);
        expect(find.byType(PhotoViewGallery), findsNothing);
        final listWidget = tester.widget<zoomable.ZoomablePositionedList>(
          find.byType(zoomable.ZoomablePositionedList),
        );
        expect(listWidget.enableZoom, isFalse);

        await _scrollWebToonSeamToViewportCenter(
          tester,
          prevColor: specs[0].color,
          nextColor: specs[1].color,
          expectedPrevHeightDp: 512.0,
          expectedNextHeightDp: 512.0,
        );

        final m = await _measureSeam(
          tester,
          label: 'default_webtoon_720x1024_seam_0_1',
          prevColor: specs[0].color,
          nextColor: specs[1].color,
        );
        debugPrint(m.toSummaryLine());

        expect(m.paintedGapDp.abs(), lessThanOrEqualTo(0.5));
        expect(m.maxBlackRowsBetween, equals(0));
        expect(m.maxGapRowsBetween, equals(0));

        await unmountAndFlush(tester);
      },
    );
  });

  // =========================================================================
  // Group 2: MotionTest exact sequence priority verification
  // =========================================================================
  group('2. MotionTest priority sequence (gallery+topToBottom -> webToonFreeZoom)', () {
    testWidgets(
      'reproduces MotionTest sequence: gallery+topToBottom shows huge black border, then webToonFreeZoom stays seamless at 1x, 2x zoomed, and post-unzoom 1x',
      (WidgetTester tester) async {
        configureAndroidViewport(tester);
        final root = await createTempRoot(tester, 'motion_seq_');
        final specs = uniform720x1024Specs('motion_seq');
        final pages = specs
            .map((s) => ComicPage(caption: s.name, url: s.url))
            .toList(growable: false);

        // Phase A: MotionTest Scenario 3-5 -> gallery + topToBottom + threeArea
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await seedCachedSpecs(specs);
          await configureReaderPrefs(
            readerType: ReaderType.gallery,
            direction: ReaderDirection.topToBottom,
            controllerType: ReaderControllerType.threeArea,
            disableAnim: false,
          );
        });

        await pumpReader(
          tester,
          pages: pages,
          comicId: 990100,
          title: 'Motion Phase A Gallery',
          fullScreenOnInit: false,
        );
        await _waitForDecodedPages(tester, <Color>[specs[0].color]);

        await _scrollGallerySeamToViewportCenter(
          tester,
          seamIndex: 0,
          prevColor: specs[0].color,
          nextColor: specs[1].color,
        );
        final galleryNonFs = await _measureSeam(
          tester,
          label: 'motion_phaseA_gallery_topToBottom_toolbar_720x1024_0_1',
          prevColor: specs[0].color,
          nextColor: specs[1].color,
        );
        debugPrint(galleryNonFs.toSummaryLine());

        // Gallery + topToBottom puts each 720x1024 (360x512dp) image centered
        // in a full PageView slot (792 - 45 = 747dp), leaving 235dp (705px@3) black gap!
        expect(galleryNonFs.paintedGapDp, closeTo(235.0, 2.0));
        expect(galleryNonFs.centerBlackRowsBetween, inInclusiveRange(700, 710));

        await unmountAndFlush(tester);

        // Phase A2: gallery + topToBottom in fullscreen (792dp viewport -> 280dp = 840px@3 black gap!)
        await pumpReader(
          tester,
          pages: pages,
          comicId: 990100,
          title: 'Motion Phase A Gallery Fullscreen',
          fullScreenOnInit: true,
        );
        await _waitForDecodedPages(tester, <Color>[specs[0].color]);
        await _scrollGallerySeamToViewportCenter(
          tester,
          seamIndex: 0,
          prevColor: specs[0].color,
          nextColor: specs[1].color,
        );
        final galleryFs = await _measureSeam(
          tester,
          label: 'motion_phaseA_gallery_topToBottom_fullscreen_720x1024_0_1',
          prevColor: specs[0].color,
          nextColor: specs[1].color,
        );
        debugPrint(galleryFs.toSummaryLine());
        expect(galleryFs.paintedGapDp, closeTo(280.0, 2.0));
        expect(galleryFs.centerBlackRowsBetween, inInclusiveRange(835, 845));

        await unmountAndFlush(tester);

        // Phase B: MotionTest Scenario 6 -> webToonFreeZoom + topToBottom + controller
        await tester.runAsync(() async {
          await setReaderDirection(ReaderDirection.topToBottom);
          await setReaderTypeForDirection(
            ReaderDirection.topToBottom,
            ReaderType.webToonFreeZoom,
          );
          await methods.saveProperty(
            k: 'reader_controller_type',
            v: ReaderControllerType.controller.toString(),
          );
          await initReaderDirection();
          await initReaderType();
          await initReaderControllerType();
        });
        expect(currentReaderType, equals(ReaderType.webToonFreeZoom));
        expect(currentReaderDirection, equals(ReaderDirection.topToBottom));

        await pumpReader(
          tester,
          pages: pages,
          comicId: 990100,
          title: 'Motion Phase B WebToonFreeZoom',
          fullScreenOnInit: false,
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(zoomable.ZoomablePositionedList), findsOneWidget);
        expect(find.byType(PhotoViewGallery), findsNothing);
        await _waitForDecodedPages(tester, <Color>[specs[0].color, specs[1].color]);

        // B1: 1.0x vertical scroll seam 0-1
        await _scrollWebToonSeamToViewportCenter(
          tester,
          prevColor: specs[0].color,
          nextColor: specs[1].color,
          expectedPrevHeightDp: 512.0,
          expectedNextHeightDp: 512.0,
        );
        final freeZoom1x = await _measureSeam(
          tester,
          label: 'motion_phaseB_webToonFreeZoom_1x_720x1024_0_1',
          prevColor: specs[0].color,
          nextColor: specs[1].color,
        );
        debugPrint(freeZoom1x.toSummaryLine());
        expect(freeZoom1x.paintedGapDp.abs(), lessThanOrEqualTo(0.5));
        expect(freeZoom1x.maxBlackRowsBetween, equals(0));

        // B2: Double-tap zoom to 2.0x (matching MotionTest Scenario 6) & check seam
        final center = Offset(
          _androidLogicalSize.width * 0.5,
          _androidLogicalSize.height * 0.5,
        );
        await _doubleTapAt(tester, center);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        await _centerSeamByDrag(
          tester,
          prevColor: specs[0].color,
          nextColor: specs[1].color,
        );
        final freeZoom2x = await _measureSeam(
          tester,
          label: 'motion_phaseB_webToonFreeZoom_2x_zoomed_720x1024_0_1',
          prevColor: specs[0].color,
          nextColor: specs[1].color,
        );
        debugPrint(freeZoom2x.toSummaryLine());
        expect(freeZoom2x.prevPaintedRect.width, greaterThan(600.0));
        expect(freeZoom2x.paintedGapDp.abs(), lessThanOrEqualTo(0.5));
        expect(freeZoom2x.maxBlackRowsBetween, equals(0));

        // B3: Double-tap unzoom back to 1.0x & check seam
        await _doubleTapAt(tester, center);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        await _scrollWebToonSeamToViewportCenter(
          tester,
          prevColor: specs[0].color,
          nextColor: specs[1].color,
          expectedPrevHeightDp: 512.0,
          expectedNextHeightDp: 512.0,
        );
        final freeZoomRestored = await _measureSeam(
          tester,
          label: 'motion_phaseB_webToonFreeZoom_postUnzoom1x_720x1024_0_1',
          prevColor: specs[0].color,
          nextColor: specs[1].color,
        );
        debugPrint(freeZoomRestored.toSummaryLine());
        expect(freeZoomRestored.prevPaintedRect.width, closeTo(360.0, 1.0));
        expect(freeZoomRestored.paintedGapDp.abs(), lessThanOrEqualTo(0.5));
        expect(freeZoomRestored.maxBlackRowsBetween, equals(0));

        await unmountAndFlush(tester);
      },
    );
  });

  // =========================================================================
  // Group 3: Three-mode comparison (720x1024 & mixed aspect ratios)
  // =========================================================================
  group('3. Three-mode controlled seam comparison (uniform 720x1024 & mixed aspect)', () {
    for (final mode in const <ReaderType>[
      ReaderType.gallery,
      ReaderType.webtoon,
      ReaderType.webToonFreeZoom,
    ]) {
      testWidgets(
        '${mode.name}: uniform 720x1024 fullscreen seam 0-1 & 1-2',
        (WidgetTester tester) async {
          configureAndroidViewport(tester);
          final root = await createTempRoot(tester, 'u_${mode.name}_');
          final specs = uniform720x1024Specs('u_${mode.name}');
          final pages = specs
              .map((s) => ComicPage(caption: s.name, url: s.url))
              .toList(growable: false);

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await seedCachedSpecs(specs);
            await configureReaderPrefs(
              readerType: mode,
              direction: ReaderDirection.topToBottom,
              controllerType: ReaderControllerType.controller,
            );
          });

          await pumpReader(
            tester,
            pages: pages,
            comicId: 920001 + mode.index,
            title: 'Uniform ${mode.name}',
            fullScreenOnInit: true,
          );
          await _waitForDecodedPages(tester, <Color>[specs[0].color]);

          for (var seam = 0; seam < 2; seam++) {
            final prev = specs[seam];
            final next = specs[seam + 1];
            if (mode == ReaderType.gallery) {
              await _scrollGallerySeamToViewportCenter(
                tester,
                seamIndex: seam,
                prevColor: prev.color,
                nextColor: next.color,
              );
            } else {
              await _scrollWebToonSeamToViewportCenter(
                tester,
                prevColor: prev.color,
                nextColor: next.color,
                expectedPrevHeightDp: 512.0,
                expectedNextHeightDp: 512.0,
              );
            }
            final m = await _measureSeam(
              tester,
              label: 'mode_${mode.name}_uniform720x1024_fs_seam_${seam}_${seam + 1}',
              prevColor: prev.color,
              nextColor: next.color,
            );
            debugPrint(m.toSummaryLine());

            if (mode == ReaderType.gallery) {
              expect(m.paintedGapDp, closeTo(280.0, 2.0));
              expect(m.centerBlackRowsBetween, inInclusiveRange(835, 845));
            } else {
              expect(m.paintedGapDp.abs(), lessThanOrEqualTo(0.5));
              expect(m.maxBlackRowsBetween, equals(0));
            }
          }

          await unmountAndFlush(tester);
        },
      );

      testWidgets(
        '${mode.name}: mixed aspect ratios (portrait/landscape/square/odd-fractional/tall-strip) seams 0-1..3-4',
        (WidgetTester tester) async {
          configureAndroidViewport(tester);
          final root = await createTempRoot(tester, 'm_${mode.name}_');
          final specs = mixedAspectSpecs('m_${mode.name}');
          final pages = specs
              .map((s) => ComicPage(caption: s.name, url: s.url))
              .toList(growable: false);

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await seedCachedSpecs(specs);
            await configureReaderPrefs(
              readerType: mode,
              direction: ReaderDirection.topToBottom,
              controllerType: ReaderControllerType.controller,
            );
          });

          await pumpReader(
            tester,
            pages: pages,
            comicId: 930001 + mode.index,
            title: 'Mixed ${mode.name}',
            fullScreenOnInit: true,
          );
          await _waitForDecodedPages(tester, <Color>[specs[0].color]);

          for (var seam = 0; seam < specs.length - 1; seam++) {
            final prev = specs[seam];
            final next = specs[seam + 1];
            final expectedPrevH = 360.0 * prev.height / prev.width;
            final expectedNextH = 360.0 * next.height / next.width;
            if (mode == ReaderType.gallery) {
              await _scrollGallerySeamToViewportCenter(
                tester,
                seamIndex: seam,
                prevColor: prev.color,
                nextColor: next.color,
              );
            } else {
              await _scrollWebToonSeamToViewportCenter(
                tester,
                prevColor: prev.color,
                nextColor: next.color,
                expectedPrevHeightDp: expectedPrevH,
                expectedNextHeightDp: expectedNextH,
              );
            }
            final m = await _measureSeam(
              tester,
              label:
                  'mode_${mode.name}_mixed_fs_seam_${seam}_${seam + 1}_(${prev.width}x${prev.height}->${next.width}x${next.height})',
              prevColor: prev.color,
              nextColor: next.color,
            );
            debugPrint(m.toSummaryLine());

            if (mode == ReaderType.gallery) {
              // For gallery, every non-tall page gets vertically letterboxed inside 792dp.
              final prevVisH = math.min(
                _androidLogicalSize.height,
                _androidLogicalSize.width * prev.height / prev.width,
              );
              final nextVisH = math.min(
                _androidLogicalSize.height,
                _androidLogicalSize.width * next.height / next.width,
              );
              final expectedGap = ((_androidLogicalSize.height - prevVisH) +
                      (_androidLogicalSize.height - nextVisH)) /
                  2.0;
              expect(m.paintedGapDp, closeTo(expectedGap, 2.5));
            } else {
              expect(m.paintedGapDp.abs(), lessThanOrEqualTo(0.5));
              expect(m.maxBlackRowsBetween, equals(0));
            }
          }

          await unmountAndFlush(tester);
        },
      );
    }
  });

  // =========================================================================
  // Group 4: Offline downloads (wnacg-download://) & AI active scenarios
  // =========================================================================
  group('4. Offline download & AI feasible scenarios', () {
    for (final mode in const <ReaderType>[
      ReaderType.gallery,
      ReaderType.webtoon,
      ReaderType.webToonFreeZoom,
    ]) {
      testWidgets(
        '${mode.name}: offline wnacg-download:// pages (incl. DB width=0/height=0 fallback) seam verification',
        (WidgetTester tester) async {
          configureAndroidViewport(tester);
          final root = await createTempRoot(tester, 'off_${mode.name}_');
          const comicId = 940001;
          final specs = <_PageSpec>[
            const _PageSpec(
              name: 'off0_720x1024_db_dims',
              url: 'https://img4.wnimg2.cfd/off/0.png',
              width: 720,
              height: 1024,
              color: Color(0xFFE53935),
            ),
            const _PageSpec(
              name: 'off1_1000x600_db_zero_fallback',
              url: 'https://img4.wnimg2.cfd/off/1.png',
              width: 1000,
              height: 600,
              color: Color(0xFF43A047),
            ),
            const _PageSpec(
              name: 'off2_721x1023_db_zero_fallback',
              url: 'https://img4.wnimg2.cfd/off/2.png',
              width: 721,
              height: 1023,
              color: Color(0xFF1E88E5),
            ),
          ];

          late ComicPagesResult offlinePages;
          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await configureReaderPrefs(
              readerType: mode,
              direction: ReaderDirection.topToBottom,
              controllerType: ReaderControllerType.controller,
            );

            final coverFile = File(p.join(dataDir.path, 'downloads/$comicId/cover.png'));
            await coverFile.parent.create(recursive: true);
            await coverFile.writeAsBytes(
              _createSolidPng(width: 300, height: 400, fill: const Color(0xFF607D8B)),
              flush: true,
            );

            await db.insert('downloads', <String, Object?>{
              'id': comicId,
              'host': host,
              'cover': 'https://img4.wnimg2.cfd/off/cover.png',
              'title': 'Offline Download Seam Comic',
              'status': downloads_backend.downloadStatusSuccess,
              'cover_download': 1,
              'fetched_info': 1,
              'fetch_page': 1,
              'page_count': specs.length,
              'page_down': specs.length,
              'deleting': 0,
              'cover_path': coverFile.path,
              'labels_json': '[]',
              'tags_json': '["离线"]',
              'description': 'Offline seam check',
              'created_at': 1000,
              'updated_at': 1000,
            });

            for (var i = 0; i < specs.length; i++) {
              final spec = specs[i];
              final pageFile = File(
                p.join(dataDir.path, 'downloads/$comicId/pages/0000$i.png'),
              );
              await pageFile.parent.create(recursive: true);
              await pageFile.writeAsBytes(
                _createSolidPng(
                  width: spec.width,
                  height: spec.height,
                  fill: spec.color,
                ),
                flush: true,
              );
              await db.insert('download_pages', <String, Object?>{
                'comic_id': comicId,
                'page_index': i,
                'width': i == 0 ? spec.width : 0, // force header decode on pages 1 & 2
                'height': i == 0 ? spec.height : 0,
                'format': 'png',
                'path': pageFile.path,
                'url': spec.url,
                'caption': spec.name,
                'status': downloads_backend.downloadStatusSuccess,
              });
            }

            await methods.cleanAllCache();
            offlinePages = await methods.offlineDownloadPages(comicId);
          });

          await pumpReader(
            tester,
            pages: offlinePages.pages,
            comicId: comicId,
            cover: methods.offlineDownloadCoverUri(comicId),
            title: 'Offline ${mode.name}',
            fullScreenOnInit: true,
          );

          await _waitForDecodedPages(tester, <Color>[specs[0].color]);
          expect(find.byType(AiReaderScope), findsNothing);
          expect(find.byType(AiReaderButton), findsNothing);

          for (var seam = 0; seam < 2; seam++) {
            final prev = specs[seam];
            final next = specs[seam + 1];
            if (mode == ReaderType.gallery) {
              await _scrollGallerySeamToViewportCenter(
                tester,
                seamIndex: seam,
                prevColor: prev.color,
                nextColor: next.color,
              );
            } else {
              await _scrollWebToonSeamToViewportCenter(
                tester,
                prevColor: prev.color,
                nextColor: next.color,
                expectedPrevHeightDp: 360.0 * prev.height / prev.width,
                expectedNextHeightDp: 360.0 * next.height / next.width,
              );
            }
            final m = await _measureSeam(
              tester,
              label:
                  'offline_${mode.name}_seam_${seam}_${seam + 1}_(${prev.width}x${prev.height}->${next.width}x${next.height})',
              prevColor: prev.color,
              nextColor: next.color,
            );
            debugPrint(m.toSummaryLine());

            if (mode == ReaderType.gallery) {
              expect(m.paintedGapDp, greaterThan(100.0));
              expect(m.centerBlackRowsBetween, greaterThan(300));
            } else {
              expect(m.paintedGapDp.abs(), lessThanOrEqualTo(0.5));
              expect(m.maxBlackRowsBetween, equals(0));
            }
          }

          await unmountAndFlush(tester);
        },
      );
    }

    for (final mode in const <ReaderType>[
      ReaderType.gallery,
      ReaderType.webtoon,
      ReaderType.webToonFreeZoom,
    ]) {
      testWidgets(
        '${mode.name}: AI Colorization (incl. aspect-ratio change) + AI Translation active seam verification',
        (WidgetTester tester) async {
          configureAndroidViewport(tester);
          final root = await createTempRoot(tester, 'ai_${mode.name}_');
          const comicId = 950001;

          // Original pages (gray monochrome placeholders)
          final origSpecs = <_PageSpec>[
            _PageSpec(
              name: 'ai_orig_0',
              url: 'https://img4.wnimg2.cfd/data/seam_ai/${mode.name}_0.png',
              width: 720,
              height: 1024,
              color: const Color(0xFF424242),
            ),
            _PageSpec(
              name: 'ai_orig_1',
              url: 'https://img4.wnimg2.cfd/data/seam_ai/${mode.name}_1.png',
              width: 720,
              height: 1024,
              color: const Color(0xFF616161),
            ),
          ];

          // AI colorized pages:
          // Page 0 keeps 720x1024 (Red), Page 1 changes aspect ratio to 900x600 (Green)
          // to verify ComicImage._attachAiSizeStream updates onTrueSize properly!
          final colorSpecs = <_PageSpec>[
            _PageSpec(
              name: 'ai_color_0',
              url: 'https://color.wnimg2.cfd/c/seam_ai/${mode.name}_0.png',
              width: 720,
              height: 1024,
              color: const Color(0xFFE53935),
            ),
            _PageSpec(
              name: 'ai_color_1',
              url: 'https://color.wnimg2.cfd/c/seam_ai/${mode.name}_1.png',
              width: 900,
              height: 600,
              color: const Color(0xFF43A047),
            ),
          ];

          final p0Key = 'data/seam_ai/${mode.name}_0.png';
          final p1Key = 'data/seam_ai/${mode.name}_1.png';

          // Translation box placed in the middle of each page (far from top/bottom seam edges).
          const midBox = <String, dynamic>{
            'x': 0.20,
            'y': 0.35,
            'w': 0.60,
            'h': 0.25,
            'zs': '无缝拼接',
            'zh': '無縫拼接',
            'v': false,
            'c': '#111111',
          };

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await configureReaderPrefs(
              readerType: mode,
              direction: ReaderDirection.topToBottom,
              controllerType: ReaderControllerType.controller,
            );
            await seedCachedSpecs(origSpecs);
            await seedCachedSpecs(colorSpecs);
          });

          final aiStub = _AiStubHttpOverrides(
            allowedHost: Uri.parse(host).host.toLowerCase(),
            aid: comicId,
            colorPages: <String, dynamic>{
              p0Key: <String, dynamic>{'url': colorSpecs[0].url},
              p1Key: <String, dynamic>{'url': colorSpecs[1].url},
            },
            translationPages: <String, dynamic>{
              p0Key: const <Map<String, dynamic>>[midBox],
              p1Key: const <Map<String, dynamic>>[midBox],
            },
          );
          HttpOverrides.global = aiStub;

          await pumpReader(
            tester,
            pages: origSpecs
                .map((s) => ComicPage(caption: s.name, url: s.url))
                .toList(growable: false),
            comicId: comicId,
            cover: origSpecs[0].url,
            title: 'AI ${mode.name}',
            fullScreenOnInit: false,
          );
          await _waitForDecodedPages(tester, <Color>[origSpecs[0].color]);

          // Open AI panel and enable BOTH AI Color and AI Translation
          await tester.tap(find.byType(AiReaderButton));
          await tester.pumpAndSettle();

          final colorSwitch = find.byKey(const ValueKey<String>('ai_switch_color'));
          await tester.ensureVisible(colorSwitch);
          await tester.tap(colorSwitch);
          await tester.pump();

          final trSwitch =
              find.byKey(const ValueKey<String>('ai_switch_translation'));
          await tester.ensureVisible(trSwitch);
          await tester.tap(trSwitch);
          await tester.pump();

          // Dismiss AI bottom sheet
          Navigator.of(tester.element(colorSwitch)).pop();
          await tester.pumpAndSettle();

          // Wait until AI colorized+translated page 0 (Red) is decoded & painted
          await _waitForDecodedPages(tester, <Color>[colorSpecs[0].color]);

          if (mode == ReaderType.gallery) {
            await _scrollGallerySeamToViewportCenter(
              tester,
              seamIndex: 0,
              prevColor: colorSpecs[0].color,
              nextColor: colorSpecs[1].color,
            );
          } else {
            await _scrollWebToonSeamToViewportCenter(
              tester,
              prevColor: colorSpecs[0].color,
              nextColor: colorSpecs[1].color,
              expectedPrevHeightDp: 360.0 * colorSpecs[0].height / colorSpecs[0].width,
              expectedNextHeightDp: 360.0 * colorSpecs[1].height / colorSpecs[1].width,
            );
          }

          final m = await _measureSeam(
            tester,
            label:
                'ai_color+tr_${mode.name}_seam_0_1_(720x1024->900x600)',
            prevColor: colorSpecs[0].color,
            nextColor: colorSpecs[1].color,
          );
          debugPrint(m.toSummaryLine());

          expect(aiStub.requestedActs, contains('mcolor_result'));
          expect(aiStub.requestedActs, contains('mtr_result'));
          if (mode == ReaderType.gallery) {
            // Toolbar visible (45dp bottom bar -> 747dp gallery height):
            // Page 0 height=512dp, Page 1 height=240dp -> gap = ((747-512)+(747-240))/2 = 371dp!
            expect(m.paintedGapDp, closeTo(371.0, 3.0));
            expect(m.centerBlackRowsBetween, greaterThan(1100));
          } else {
            expect(m.prevPaintedRect.height, closeTo(512.0, 1.0));
            expect(m.nextPaintedRect.height, closeTo(240.0, 1.0));
            expect(m.paintedGapDp.abs(), lessThanOrEqualTo(0.5));
            expect(m.maxBlackRowsBetween, equals(0));
          }

          await unmountAndFlush(tester);
        },
      );
    }
  });

  // =========================================================================
  // Group 5: WebToon / FreeZoom side-inset & edge-case diagnostics
  // =========================================================================
  group('5. WebToon & FreeZoom edge-case diagnostics', () {
    testWidgets(
      'readerSideInsetPortrait=10% adds horizontal black margins only and keeps vertical seam at 0px',
      (WidgetTester tester) async {
        configureAndroidViewport(tester);
        final root = await createTempRoot(tester, 'inset_');
        final specs = uniform720x1024Specs('inset');

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await seedCachedSpecs(specs);
          await configureReaderPrefs(
            readerType: ReaderType.webToonFreeZoom,
            direction: ReaderDirection.topToBottom,
            controllerType: ReaderControllerType.controller,
            sideInsetPortrait: 10.0,
          );
        });

        await pumpReader(
          tester,
          pages: specs
              .map((s) => ComicPage(caption: s.name, url: s.url))
              .toList(growable: false),
          comicId: 960001,
          title: 'Side Inset Check',
          fullScreenOnInit: true,
        );
        await _waitForDecodedPages(tester, <Color>[specs[0].color, specs[1].color]);

        // 10% each side of 360dp => contentWidth = 288dp => height = 288 * 1024 / 720 = 409.6dp
        await _scrollWebToonSeamToViewportCenter(
          tester,
          prevColor: specs[0].color,
          nextColor: specs[1].color,
          expectedPrevHeightDp: 409.6,
          expectedNextHeightDp: 409.6,
        );
        final m = await _measureSeam(
          tester,
          label: 'diag_webToonFreeZoom_sideInset10pct_720x1024_0_1',
          prevColor: specs[0].color,
          nextColor: specs[1].color,
          sampleColumnsX: const <int>[540],
        );
        debugPrint(m.toSummaryLine());

        expect(m.prevPaintedRect.left, closeTo(36.0, 0.5));
        expect(m.prevPaintedRect.width, closeTo(288.0, 0.5));
        expect(m.paintedGapDp.abs(), lessThanOrEqualTo(0.5));
        expect(m.maxBlackRowsBetween, equals(0));
        expect(m.prevMargins!.leftBlackPx, inInclusiveRange(106, 110));
        expect(m.prevMargins!.rightBlackPx, inInclusiveRange(106, 110));

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'webToonFreeZoom zoomed out (minScale=0.5 via pinch/scale) check & ComicImage pre-trueSize behavior note',
      (WidgetTester tester) async {
        configureAndroidViewport(tester);
        final root = await createTempRoot(tester, 'zoom_out_');
        final specs = mixedAspectSpecs('zoom_out');

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await seedCachedSpecs(specs);
          await configureReaderPrefs(
            readerType: ReaderType.webToonFreeZoom,
            direction: ReaderDirection.topToBottom,
            controllerType: ReaderControllerType.controller,
            minScale: 0.5,
            maxScale: 2.0,
          );
        });

        await pumpReader(
          tester,
          pages: specs
              .map((s) => ComicPage(caption: s.name, url: s.url))
              .toList(growable: false),
          comicId: 960002,
          title: 'ZoomOut Check',
          fullScreenOnInit: true,
        );
        await _waitForDecodedPages(tester, <Color>[specs[0].color, specs[1].color]);

        await _scrollWebToonSeamToViewportCenter(
          tester,
          prevColor: specs[0].color,
          nextColor: specs[1].color,
          expectedPrevHeightDp: 512.0,
          expectedNextHeightDp: 216.0,
        );

        // Two-finger pinch zoom-out from 1.0x towards ~0.6x
        final g1 = await tester.startGesture(const Offset(180, 260));
        final g2 = await tester.startGesture(const Offset(180, 540));
        await tester.pump(const Duration(milliseconds: 20));
        for (var step = 0; step < 6; step++) {
          await g1.moveBy(const Offset(0, 10));
          await g2.moveBy(const Offset(0, -10));
          await tester.pump(const Duration(milliseconds: 20));
        }
        await g1.up();
        await g2.up();
        await tester.pumpAndSettle();

        final m = await _measureSeam(
          tester,
          label: 'diag_webToonFreeZoom_pinchZoomOut_mixed_0_1',
          prevColor: specs[0].color,
          nextColor: specs[1].color,
          sampleColumnsX: const <int>[540],
        );
        debugPrint(m.toSummaryLine());

        expect(m.paintedGapDp.abs(), lessThanOrEqualTo(0.5));
        expect(m.maxBlackRowsBetween, equals(0));

        await unmountAndFlush(tester);
      },
    );
  });
}

// ===========================================================================
// Measurement, scrolling & pixel sampling helpers
// ===========================================================================

Future<List<_RawImageEntry>> _inspectRawImages(WidgetTester tester) async {
  final elements = find.byType(RawImage).evaluate().toList(growable: false);
  final out = <_RawImageEntry>[];
  for (final element in elements) {
    final widget = element.widget as RawImage;
    final img = widget.image;
    final ro = element.renderObject;
    if (img == null || ro is! RenderBox || !ro.hasSize || ro.size.isEmpty) {
      continue;
    }
    final boxSize = ro.size;
    final transform = ro.getTransformTo(null);
    final boxRect = MatrixUtils.transformRect(transform, Offset.zero & boxSize);

    final inputSize = Size(img.width.toDouble(), img.height.toDouble());
    final fit = widget.fit ?? BoxFit.contain;
    final fitted = applyBoxFit(fit, inputSize, boxSize);
    final alignment = widget.alignment.resolve(TextDirection.ltr);
    final localPainted = alignment
        .inscribe(fitted.destination, Offset.zero & boxSize)
        .intersect(Offset.zero & boxSize);
    final paintedRect = MatrixUtils.transformRect(transform, localPainted);

    final sampled = await _sampleImageCornerColor(tester, img);
    out.add(
      _RawImageEntry(
        element: element,
        widget: widget,
        boxRect: boxRect,
        paintedRect: paintedRect,
        sampledColor: sampled,
      ),
    );
  }
  out.sort((a, b) => a.paintedRect.top.compareTo(b.paintedRect.top));
  return out;
}

Future<Color?> _sampleImageCornerColor(
  WidgetTester tester,
  ui.Image image,
) async {
  final bd = await tester.runAsync(
    () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  if (bd == null || bd.lengthInBytes < 4) return null;
  // Sample pixel (2, 2) near top-left (away from any AI center translation box).
  final sx = math.min(2, image.width - 1);
  final sy = math.min(2, image.height - 1);
  final off = (sy * image.width + sx) * 4;
  return Color.fromARGB(
    bd.getUint8(off + 3),
    bd.getUint8(off),
    bd.getUint8(off + 1),
    bd.getUint8(off + 2),
  );
}

bool _colorClose(Color? a, Color b, {int tolerance = 14}) {
  if (a == null) return false;
  return ((a.r * 255).round() - (b.r * 255).round()).abs() <= tolerance &&
      ((a.g * 255).round() - (b.g * 255).round()).abs() <= tolerance &&
      ((a.b * 255).round() - (b.b * 255).round()).abs() <= tolerance;
}

bool _rgbClose(int r, int g, int b, Color target, {int tolerance = 14}) {
  final tr = (target.r * 255).round();
  final tg = (target.g * 255).round();
  final tb = (target.b * 255).round();
  return (r - tr).abs() <= tolerance &&
      (g - tg).abs() <= tolerance &&
      (b - tb).abs() <= tolerance;
}

bool _isBlackRgb(int r, int g, int b) => r < 16 && g < 16 && b < 16;

Future<void> _waitForDecodedPages(
  WidgetTester tester,
  List<Color> expectedColors, {
  int maxAttempts = 200,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump(const Duration(milliseconds: 20));
    final entries = await _inspectRawImages(tester);
    final allFound = expectedColors.every(
      (c) => entries.any((e) => _colorClose(e.sampledColor, c)),
    );
    if (allFound) {
      await tester.pump(const Duration(milliseconds: 50));
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  final entries = await _inspectRawImages(tester);
  fail(
    'Timed out waiting for decoded pages $expectedColors; '
    'seen=${entries.map((e) => '${e.sampledColor}@${e.paintedRect}').toList()}',
  );
}

Future<void> _scrollGallerySeamToViewportCenter(
  WidgetTester tester, {
  required int seamIndex,
  required Color prevColor,
  required Color nextColor,
}) async {
  final galleryScrollables = find.descendant(
    of: find.byType(PhotoViewGallery),
    matching: find.byType(Scrollable),
  );
  expect(galleryScrollables, findsWidgets);
  final state = tester.state<ScrollableState>(galleryScrollables.first);
  final viewportDimension = state.position.viewportDimension;
  final targetPixels = (seamIndex + 0.5) * viewportDimension;
  state.position.jumpTo(targetPixels);
  await tester.pump();
  await _waitForDecodedPages(tester, <Color>[prevColor, nextColor]);
  // Re-ensure exact midpoint after decoding settles.
  state.position.jumpTo(targetPixels);
  await tester.pump(const Duration(milliseconds: 50));
}

ScrollPosition? _findActiveVerticalListPosition(WidgetTester tester) {
  final scrollables = find
      .descendant(
        of: find.byType(zoomable.ZoomablePositionedList),
        matching: find.byType(Scrollable),
      )
      .evaluate();
  ScrollPosition? best;
  for (final el in scrollables) {
    final st = (el as StatefulElement).state;
    if (st is ScrollableState) {
      final pos = st.position;
      if (pos.axis == Axis.vertical && pos.hasPixels && pos.hasContentDimensions) {
        if (best == null || pos.maxScrollExtent > best.maxScrollExtent) {
          best = pos;
        }
      }
    }
  }
  return best;
}

Future<void> _scrollWebToonSeamToViewportCenter(
  WidgetTester tester, {
  required Color prevColor,
  required Color nextColor,
  required double expectedPrevHeightDp,
  required double expectedNextHeightDp,
}) async {
  const targetSeamY = 396.0; // Exact vertical center of 792dp viewport

  // Wait briefly for currently visible pages to finish decoding before scrolling
  // so we never scroll past an undecoded target page!
  Future<void> settleVisibleDecodes() async {
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      final downloading = find.byIcon(Icons.downloading).evaluate().isNotEmpty;
      final rawImgs = find.byType(RawImage).evaluate().toList(growable: false);
      final anyUndecoded = rawImgs.any((el) => (el.widget as RawImage).image == null);
      if (!downloading && !anyUndecoded && rawImgs.isNotEmpty) {
        await tester.pump(const Duration(milliseconds: 25));
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
  }

  // Step 1: Ensure both prevColor and nextColor are mounted, decoded, and sized.
  await settleVisibleDecodes();
  for (var attempt = 0; attempt < 30; attempt++) {
    await tester.pump(const Duration(milliseconds: 25));
    final entries = await _inspectRawImages(tester);
    final prev = _findByColor(entries, prevColor);
    final next = _findByColor(entries, nextColor);
    if (prev != null && next != null) {
      if ((prev.paintedRect.height - expectedPrevHeightDp).abs() <= 2.5 &&
          (next.paintedRect.height - expectedNextHeightDp).abs() <= 2.5) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      continue;
    }
    if (prev != null && next == null) {
      // Prev is visible; scroll just enough to bring its bottom into viewport
      // so next page mounts, then wait for next to decode.
      final pos = _findActiveVerticalListPosition(tester);
      if (pos != null && prev.paintedRect.bottom > targetSeamY) {
        final delta = math.min(
          prev.paintedRect.bottom - targetSeamY,
          pos.maxScrollExtent - pos.pixels,
        );
        if (delta > 1.0) {
          pos.jumpTo(pos.pixels + delta);
        }
      }
      await settleVisibleDecodes();
      continue;
    }
    // Neither prev nor next is visible yet (e.g., seam 2-3 or 3-4): step down.
    final pos = _findActiveVerticalListPosition(tester);
    if (pos != null && pos.pixels < pos.maxScrollExtent) {
      final step = math.min(240.0, pos.maxScrollExtent - pos.pixels);
      if (step > 1.0) {
        pos.jumpTo(pos.pixels + step);
      }
    }
    await settleVisibleDecodes();
  }

  // Step 2: Center the seam at targetSeamY = 396.0 dp (up to 6 refinement passes).
  for (var iter = 0; iter < 6; iter++) {
    await tester.pump(const Duration(milliseconds: 25));
    final entries = await _inspectRawImages(tester);
    final prev = _findByColor(entries, prevColor);
    final next = _findByColor(entries, nextColor);
    if (prev == null || next == null) {
      await settleVisibleDecodes();
      continue;
    }
    final seamY = prev.paintedRect.bottom;
    final delta = seamY - targetSeamY;
    if (delta.abs() <= 2.0) {
      break;
    }
    final pos = _findActiveVerticalListPosition(tester);
    if (pos == null) break;
    final nextOffset =
        (pos.pixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    pos.jumpTo(nextOffset);
    await tester.pump(const Duration(milliseconds: 25));
  }

  await _waitForDecodedPages(tester, <Color>[prevColor, nextColor]);
}

Future<void> _centerSeamByDrag(
  WidgetTester tester, {
  required Color prevColor,
  required Color nextColor,
}) async {
  const targetSeamY = 396.0;
  for (var iter = 0; iter < 8; iter++) {
    await tester.pump(const Duration(milliseconds: 20));
    final entries = await _inspectRawImages(tester);
    final prev = _findByColor(entries, prevColor);
    final next = _findByColor(entries, nextColor);
    if (prev == null && next == null) {
      await _slowDragVertical(tester, -180.0);
      continue;
    }
    final seamY = prev?.paintedRect.bottom ?? next!.paintedRect.top;
    final delta = seamY - targetSeamY;
    if (delta.abs() <= 24.0 && prev != null && next != null) {
      break;
    }
    final dragDy = (-delta).clamp(-220.0, 220.0);
    await _slowDragVertical(tester, dragDy);
  }
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _slowDragVertical(WidgetTester tester, double dy) async {
  const start = Offset(180, 400);
  final g = await tester.startGesture(start);
  const steps = 10;
  for (var i = 0; i < steps; i++) {
    await g.moveBy(Offset(0, dy / steps));
    await tester.pump(const Duration(milliseconds: 20));
  }
  await tester.pump(const Duration(milliseconds: 40));
  await g.up();
  await tester.pumpAndSettle();
}

Future<void> _doubleTapAt(WidgetTester tester, Offset position) async {
  await tester.tapAt(position);
  await tester.pump(const Duration(milliseconds: 60));
  await tester.tapAt(position);
  await tester.pump();
}

_RawImageEntry? _findByColor(List<_RawImageEntry> entries, Color color) {
  for (final e in entries) {
    if (_colorClose(e.sampledColor, color)) {
      return e;
    }
  }
  return null;
}

Future<_SeamMeasurement> _measureSeam(
  WidgetTester tester, {
  required String label,
  required Color prevColor,
  required Color nextColor,
  List<int> sampleColumnsX = const <int>[180, 540, 900],
}) async {
  await tester.pump();
  final entries = await _inspectRawImages(tester);
  final prev = _findByColor(entries, prevColor);
  final next = _findByColor(entries, nextColor);
  if (prev == null || next == null) {
    fail(
      '[$label] Could not locate both adjacent RawImages for seam: '
      'prevFound=${prev != null}, nextFound=${next != null}, '
      'seen=${entries.map((e) => '${e.sampledColor}@${e.paintedRect}').toList()}',
    );
  }

  final boxGapDp = next.boxRect.top - prev.boxRect.bottom;
  final paintedGapDp = next.paintedRect.top - prev.paintedRect.bottom;
  final paintedGapPx = paintedGapDp * _androidDpr;

  // Capture real RepaintBoundary pixels at full Android @3 physical resolution (1080x2376).
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_boundaryKey),
  );
  final captured = await tester.runAsync(
    () async {
      final image = await boundary.toImage(pixelRatio: _androidDpr);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        return (width: image.width, height: image.height, data: data!);
      } finally {
        image.dispose();
      }
    },
  );
  if (captured == null) {
    fail('[$label] RepaintBoundary.toImage returned null.');
  }

  final imgW = captured.width;
  final imgH = captured.height;
  final bytes = captured.data;
  expect(imgW, equals(1080));
  expect(imgH, equals(2376));

  // Scan band from safely inside prev page to safely inside next page
  // (avoiding top appbar < 180px and bottom bar > 2220px).
  final scanStartY = math.max(
    180,
    math.min(imgH - 2, ((prev.paintedRect.bottom - 40.0) * _androidDpr).floor()),
  );
  final scanEndY = math.min(
    imgH - 160,
    math.max(scanStartY + 2, ((next.paintedRect.top + 40.0) * _androidDpr).ceil()),
  );

  final scans = <_ColumnPixelScan>[];
  for (final rawX in sampleColumnsX) {
    final x = rawX.clamp(0, imgW - 1);
    int? prevLastRow;
    int? nextFirstRow;
    for (var y = scanStartY; y <= scanEndY; y++) {
      final off = (y * imgW + x) * 4;
      final r = bytes.getUint8(off);
      final g = bytes.getUint8(off + 1);
      final b = bytes.getUint8(off + 2);
      if (_rgbClose(r, g, b, prevColor)) {
        prevLastRow = y;
      } else if (nextFirstRow == null &&
          prevLastRow != null &&
          _rgbClose(r, g, b, nextColor)) {
        nextFirstRow = y;
      }
    }
    var blackRows = 0;
    var nonMatchRows = 0;
    var gapRows = -1;
    if (prevLastRow != null && nextFirstRow != null) {
      gapRows = math.max(0, nextFirstRow - prevLastRow - 1);
      for (var y = prevLastRow + 1; y < nextFirstRow; y++) {
        final off = (y * imgW + x) * 4;
        final r = bytes.getUint8(off);
        final g = bytes.getUint8(off + 1);
        final b = bytes.getUint8(off + 2);
        if (_isBlackRgb(r, g, b)) {
          blackRows++;
        } else {
          nonMatchRows++;
        }
      }
    }
    scans.add(
      _ColumnPixelScan(
        x: x,
        prevLastRow: prevLastRow,
        nextFirstRow: nextFirstRow,
        gapRows: gapRows,
        blackRowsBetween: blackRows,
        nonMatchingRowsBetween: nonMatchRows,
      ),
    );
  }

  _HorizontalBlackMargins? scanHorizontalMargins(int? anchorY, int deltaY) {
    if (anchorY == null) return null;
    final y = (anchorY + deltaY).clamp(180, imgH - 180);
    var leftBlack = 0;
    for (var x = 0; x < imgW; x++) {
      final off = (y * imgW + x) * 4;
      if (_isBlackRgb(
        bytes.getUint8(off),
        bytes.getUint8(off + 1),
        bytes.getUint8(off + 2),
      )) {
        leftBlack++;
      } else {
        break;
      }
    }
    var rightBlack = 0;
    for (var x = imgW - 1; x >= 0; x--) {
      final off = (y * imgW + x) * 4;
      if (_isBlackRgb(
        bytes.getUint8(off),
        bytes.getUint8(off + 1),
        bytes.getUint8(off + 2),
      )) {
        rightBlack++;
      } else {
        break;
      }
    }
    return _HorizontalBlackMargins(
      sampleY: y,
      leftBlackPx: leftBlack,
      rightBlackPx: rightBlack,
    );
  }

  final centerScan = scans[scans.length ~/ 2];
  final prevMargins = scanHorizontalMargins(centerScan.prevLastRow, -20);
  final nextMargins = scanHorizontalMargins(centerScan.nextFirstRow, 20);

  return _SeamMeasurement(
    label: label,
    prevBoxRect: prev.boxRect,
    prevPaintedRect: prev.paintedRect,
    nextBoxRect: next.boxRect,
    nextPaintedRect: next.paintedRect,
    boxGapDp: boxGapDp,
    paintedGapDp: paintedGapDp,
    paintedGapPx: paintedGapPx,
    columnScans: scans,
    prevMargins: prevMargins,
    nextMargins: nextMargins,
  );
}

// ===========================================================================
// Offline PNG & disk cache seed helpers
// ===========================================================================

Uint8List _createSolidPng({
  required int width,
  required int height,
  required Color fill,
}) {
  final r = (fill.r * 255).round() & 0xFF;
  final g = (fill.g * 255).round() & 0xFF;
  final b = (fill.b * 255).round() & 0xFF;
  final rowStride = 1 + width * 3;
  final raw = Uint8List(height * rowStride);
  for (var y = 0; y < height; y++) {
    final rowBase = y * rowStride;
    raw[rowBase] = 0;
    var pos = rowBase + 1;
    for (var x = 0; x < width; x++) {
      raw[pos++] = r;
      raw[pos++] = g;
      raw[pos++] = b;
    }
  }
  final compressed = ZLibCodec(level: 1).encode(raw);
  final out = BytesBuilder(copy: false);
  out.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdr = Uint8List(13);
  final bd = ByteData.sublistView(ihdr);
  bd.setUint32(0, width, Endian.big);
  bd.setUint32(4, height, Endian.big);
  ihdr[8] = 8;
  ihdr[9] = 2; // 8-bit RGB
  _writePngChunk(out, 'IHDR', ihdr);
  _writePngChunk(out, 'IDAT', compressed);
  _writePngChunk(out, 'IEND', const <int>[]);
  return out.takeBytes();
}

Future<String> _seedDiskCacheImage({
  required String url,
  required Uint8List pngBytes,
  required int width,
  required int height,
}) async {
  final uri = Uri.parse(url);
  final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
  final cacheKey = sha256.convert(utf8.encode(canonical)).toString();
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

void _writePngChunk(BytesBuilder out, String type, List<int> data) {
  final header = Uint8List(8);
  ByteData.sublistView(header).setUint32(0, data.length, Endian.big);
  final typeBytes = ascii.encode(type);
  header.setRange(4, 8, typeBytes);
  out.add(header);
  out.add(data);
  final crc = _crc32(typeBytes, data);
  final crcBytes = Uint8List(4);
  ByteData.sublistView(crcBytes).setUint32(0, crc, Endian.big);
  out.add(crcBytes);
}

final Uint32List _crcTable = _buildCrcTable();

Uint32List _buildCrcTable() {
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[n] = c;
  }
  return table;
}

int _crc32(List<int> typeBytes, List<int> data) {
  var c = 0xFFFFFFFF;
  for (var i = 0; i < typeBytes.length; i++) {
    c = _crcTable[(c ^ typeBytes[i]) & 0xFF] ^ (c >>> 8);
  }
  for (var i = 0; i < data.length; i++) {
    c = _crcTable[(c ^ data[i]) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

Future<void> _deleteDirBestEffort(Directory dir) async {
  try {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  } catch (_) {}
}

// ===========================================================================
// Offline HTTP overrides (strictly blocks real network; stubs AI metadata only)
// ===========================================================================

class _RejectAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _RejectAllHttpClient();
}

class _RejectAllHttpClient implements HttpClient {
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
      Future<HttpClientRequest>.error(
        SocketException('Offline seam test blocked $method $url'),
      );

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Offline seam test blocked HTTP');
}

class _AiStubHttpOverrides extends HttpOverrides {
  _AiStubHttpOverrides({
    required this.allowedHost,
    required this.aid,
    required this.colorPages,
    required this.translationPages,
  });

  final String allowedHost;
  final int aid;
  final Map<String, dynamic> colorPages;
  final Map<String, dynamic> translationPages;
  final List<String> requestedActs = <String>[];

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _AiStubHttpClient(this);

  Uint8List handleRequest(String method, Uri url) {
    if (method.toUpperCase() != 'GET' ||
        url.scheme.toLowerCase() != 'https' ||
        url.host.toLowerCase() != allowedHost ||
        url.path != '/index.php' ||
        url.queryParameters['ctl'] != 'photos' ||
        url.queryParameters['aid'] != '$aid') {
      throw SocketException('Offline AI stub rejected $method $url');
    }
    final act = url.queryParameters['act'] ?? '';
    requestedActs.add(act);
    final Map<String, dynamic> payload;
    switch (act) {
      case 'mcolor_status':
        payload = const <String, dynamic>{
          'ok': 1,
          'state': 'done',
          'pages': 2,
          'done_pages': 2,
          'colored_pages': 2,
          'style': 'default',
        };
        break;
      case 'mcolor_result':
        payload = <String, dynamic>{'ok': 1, 'pages': colorPages};
        break;
      case 'mtr_status':
        payload = const <String, dynamic>{
          'ok': 1,
          'state': 'done',
          'pages': 2,
          'done_pages': 2,
        };
        break;
      case 'mtr_result':
        payload = <String, dynamic>{'ok': 1, 'pages': translationPages};
        break;
      default:
        throw SocketException('Offline AI stub rejected act=$act');
    }
    return Uint8List.fromList(utf8.encode(jsonEncode(payload)));
  }
}

class _AiStubHttpClient implements HttpClient {
  _AiStubHttpClient(this._stub);
  final _AiStubHttpOverrides _stub;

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
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final bodyBytes = _stub.handleRequest(method, url);
    return _AiStubHttpClientRequest(method, url, bodyBytes);
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Offline AI stub');
}

class _AiStubHttpClientRequest implements HttpClientRequest {
  _AiStubHttpClientRequest(this.method, this.uri, this._responseBytes);

  @override
  final String method;
  @override
  final Uri uri;
  final Uint8List _responseBytes;

  @override
  bool followRedirects = false;
  @override
  int maxRedirects = 0;
  @override
  int contentLength = -1;
  @override
  bool persistentConnection = false;
  @override
  final HttpHeaders headers = _InMemoryHttpHeaders();

  @override
  Future<dynamic> addStream(Stream<List<int>> stream) async {
    await stream.drain<void>();
  }

  @override
  void add(List<int> data) {}

  @override
  Future<HttpClientResponse> close() async =>
      _AiStubHttpClientResponse(_responseBytes);

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Offline AI stub request');
}

class _AiStubHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _AiStubHttpClientResponse(this._bytes)
      : headers = _InMemoryHttpHeaders()
          ..set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');

  final Uint8List _bytes;

  @override
  int get statusCode => HttpStatus.ok;
  @override
  String get reasonPhrase => 'OK';
  @override
  int get contentLength => _bytes.length;
  @override
  bool get isRedirect => false;
  @override
  bool get persistentConnection => false;
  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];
  @override
  final HttpHeaders headers;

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
    return Stream<List<int>>.value(_bytes).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Offline AI stub response');
}

class _InMemoryHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _values = <String, List<String>>{};

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  String? value(String name) {
    final list = _values[name.toLowerCase()];
    return (list == null || list.isEmpty) ? null : list.first;
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _values.putIfAbsent(name.toLowerCase(), () => <String>[]).add('$value');
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    _values.forEach(action);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
