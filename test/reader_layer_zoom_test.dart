import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:another_xlider/another_xlider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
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
import 'package:wnacg/screens/components/ai_overlay.dart';
import 'package:wnacg/screens/components/ai_reader.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/components/reader_press_zoom.dart';

import '../tool/synthetic_png.dart';

const MethodChannel _secureStorageChannel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_layer_zoom_$suffix'),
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
      k: 'twoPageDirection',
      v: TwoPageDirection.leftToRight.toString(),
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureStorageChannel, (_) async => null);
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

  group('Gap 1: AI colorized base + translated text dual-layer press-zoom', () {
    for (final readerType in const <ReaderType>[
      ReaderType.webtoon,
      ReaderType.webToonFreeZoom,
      ReaderType.gallery,
    ]) {
      testWidgets(
        '$readerType: ComicReaderScreen dual-layer (synthetic color base + translation) composites only when needed, stays drift-free & zero re-decode across hold/drag/release',
        (tester) async {
          tester.view.physicalSize = const Size(420, 820);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          final root = await createTempRoot(
            tester,
            'dual_layer_${readerType.name}_',
          );
          const comicId = 88101;
          final page1Url =
              'https://img4.wnimg2.cfd/data/lz/${readerType.name}_01.png';
          final page2Url =
              'https://img4.wnimg2.cfd/data/lz/${readerType.name}_02.png';
          final color1Url =
              'https://color.wnimg2.cfd/c/lz/${readerType.name}_01.png';
          final page1Key = 'data/lz/${readerType.name}_01.png';

          const origGray = Color(0xFF2A2A2A);
          const colorBlue = Color(0xFF1894E0);
          const markerYellow = Color(0xFFF8D418);
          const boxDef = <String, dynamic>{
            'x': 0.12,
            'y': 0.30,
            'w': 0.76,
            'h': 0.28,
            'zs': '双层合成不漂移',
            'zh': '雙層合成不漂移',
            'v': false,
            'c': '#111111',
          };

          final pages = <ComicPage>[
            ComicPage(caption: '1.png', url: page1Url),
            ComicPage(caption: '2.png', url: page2Url),
          ];

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await initReaderConfigs(
              readerType: readerType,
              direction: readerType == ReaderType.gallery
                  ? ReaderDirection.leftToRight
                  : ReaderDirection.topToBottom,
              controllerType: ReaderControllerType.controller,
              sliderPosition: ReaderSliderPosition.bottom,
            );
            await _seedDiskCacheImage(
              url: page1Url,
              pngBytes: _createSolidPng(
                width: 160,
                height: 240,
                fill: origGray,
              ),
              width: 160,
              height: 240,
            );
            await _seedDiskCacheImage(
              url: page2Url,
              pngBytes: _createSolidPng(
                width: 160,
                height: 240,
                fill: const Color(0xFF3A3A3A),
              ),
              width: 160,
              height: 240,
            );
            await _seedDiskCacheImage(
              url: color1Url,
              pngBytes: _createColorBaseWithMarkerPng(
                width: 160,
                height: 240,
                baseColor: colorBlue,
                markerColor: markerYellow,
                markerRect: const Rect.fromLTWH(4, 4, 20, 20),
              ),
              width: 160,
              height: 240,
            );
          });

          // Stub ONLY same-origin AI status/result endpoints for this test book.
          final aiStub = _AiStubHttpOverrides(
            allowedHost: Uri.parse(host).host.toLowerCase(),
            aid: comicId,
            colorPages: <String, dynamic>{
              page1Key: <String, dynamic>{'url': color1Url},
            },
            translationPages: <String, dynamic>{
              page1Key: const <Map<String, dynamic>>[boxDef],
            },
          );
          HttpOverrides.global = aiStub;

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(
                platform: TargetPlatform.android,
              ),
              navigatorObservers: [routeObserver],
              home: ComicReaderScreen(
                comic: ComicSimple(
                  id: comicId,
                  cover: page1Url,
                  title: 'AI双层叠加长按验证',
                  favouriteId: 0,
                ),
                initRank: 0,
                loadResult: () async => ComicPagesResult(pages: pages),
              ),
            ),
          );

          try {
            await _pumpUntil(
              tester,
              () =>
                  find.byType(ReaderPressZoom).evaluate().isNotEmpty &&
                  find.byType(AiReaderButton).evaluate().isNotEmpty &&
                  _findPageRawImage(tester, page1Url)?.image != null,
            );

            // Stage 1: AI is OFF by default -> zero AI API requests, original gray image.
            expect(aiStub.requestedActs, isEmpty);
            final originalImage = _findPageRawImage(tester, page1Url)!.image!;
            final originalPixels = await _readRgba(tester, originalImage);
            expect(_pixelColor(originalPixels, 160, 12, 12), equals(origGray));
            expect(_pixelColor(originalPixels, 160, 80, 100), equals(origGray));
            expect(
              _findPageImageWidget(tester, page1Url)!.image,
              isNot(isA<AiPageImageProvider>()),
            );

            // Stage 2: Open real AiReaderButton sheet -> enable AI Color ONLY.
            await tester.tap(find.byType(AiReaderButton));
            await tester.pumpAndSettle();

            final colorSwitch = find.byKey(
              const ValueKey<String>('ai_switch_color'),
            );
            await tester.ensureVisible(colorSwitch);
            await tester.tap(colorSwitch);
            await _pumpUntil(tester, () {
              final img = _findPageRawImage(tester, page1Url)?.image;
              return img != null && !identical(img, originalImage);
            });

            expect(aiStub.requestedActs, contains('mcolor_status'));
            expect(aiStub.requestedActs, contains('mcolor_result'));
            expect(aiStub.requestedActs, isNot(contains('mtr_result')));

            final colorOnlyImage = _findPageRawImage(tester, page1Url)!.image!;
            final colorOnlyPixels = await _readRgba(tester, colorOnlyImage);
            // Marker and background match synthetic colorized base; no text composited yet.
            expect(
              _pixelColor(colorOnlyPixels, 160, 12, 12),
              equals(markerYellow),
            );
            expect(
              _pixelColor(colorOnlyPixels, 160, 140, 220),
              equals(colorBlue),
            );
            expect(
              _countDifferingPixelsInRect(
                colorOnlyPixels,
                width: 160,
                rect: const Rect.fromLTWH(24, 76, 112, 56),
                reference: colorBlue,
              ),
              equals(0),
            );

            // Stage 3: Enable AI Translation simultaneously (color + translation BOTH ON).
            final trSwitch = find.byKey(
              const ValueKey<String>('ai_switch_translation'),
            );
            await tester.ensureVisible(trSwitch);
            await tester.tap(trSwitch);
            await _pumpUntil(tester, () {
              final img = _findPageRawImage(tester, page1Url)?.image;
              return img != null &&
                  !identical(img, originalImage) &&
                  !identical(img, colorOnlyImage);
            });

            // Close AI panel sheet.
            Navigator.of(tester.element(find.byType(ReaderPressZoom))).pop();
            await tester.pumpAndSettle();

            expect(aiStub.requestedActs, contains('mtr_status'));
            expect(aiStub.requestedActs, contains('mtr_result'));

            // Page 1 must now use AiPageImageProvider with BOTH color base & translation boxes.
            final dualImageWidget = _findPageImageWidget(tester, page1Url)!;
            expect(dualImageWidget.image, isA<AiPageImageProvider>());
            expect(dualImageWidget.image.toString(), contains('color: true'));
            expect(dualImageWidget.image.toString(), contains('boxes: 1'));

            // Page 2 has neither color nor translation -> stays on non-AI path (no unnecessary compositing).
            final readerCtx = tester.element(find.byType(ReaderPressZoom));
            final aiState = AiReaderScope.of(readerCtx)!;
            expect(aiState.colorEnabled, isTrue);
            expect(aiState.translationEnabled, isTrue);
            expect(shouldUseAiPageImageProvider(aiState, page1Url), isTrue);
            expect(shouldUseAiPageImageProvider(aiState, page2Url), isFalse);

            // Inspect actual composited pixels:
            // - Synthetic colorized base (marker + outer background) preserved underneath.
            // - Translated text glyphs rendered inside the box region.
            // - Zero separate floating Text overlay widget (text is baked into single image).
            final compositedImage = _findPageRawImage(tester, page1Url)!.image!;
            final compositedProvider = dualImageWidget.image;
            final compositedPixels = await _readRgba(tester, compositedImage);
            expect(
              _pixelColor(compositedPixels, 160, 12, 12),
              equals(markerYellow),
            );
            expect(
              _pixelColor(compositedPixels, 160, 140, 220),
              equals(colorBlue),
            );
            final textInkPixels = _countDifferingPixelsInRect(
              compositedPixels,
              width: 160,
              rect: const Rect.fromLTWH(20, 72, 120, 68),
              reference: colorBlue,
            );
            expect(
              textInkPixels,
              greaterThan(25),
              reason:
                  'Translated text must be visibly composited onto the colorized base inside the box.',
            );
            expect(find.text('双层合成不漂移'), findsNothing);
            expect(find.text('雙層合成不漂移'), findsNothing);

            final requestsBeforeZoom = aiStub.requestedActs.length;

            // Record pre-zoom geometry of two points on the single composited page:
            // marker (colorized base) & translation box center.
            final viewportBox = tester.renderObject<RenderBox>(
              find.byType(ReaderPressZoom),
            );
            final rawImageElement = _findPageRawImageElement(tester, page1Url)!;
            final rawImageBox = rawImageElement.renderObject! as RenderBox;
            final imgSize = rawImageBox.size;
            final markerLocalOnImg = Offset(
              imgSize.width * 0.075,
              imgSize.height * 0.05,
            );
            final boxCenterLocalOnImg = Offset(
              imgSize.width * 0.50,
              imgSize.height * 0.44,
            );

            final initialMarkerGlobal = rawImageBox.localToGlobal(
              markerLocalOnImg,
            );
            final initialBoxGlobal = rawImageBox.localToGlobal(
              boxCenterLocalOnImg,
            );
            final initialVector = initialBoxGlobal - initialMarkerGlobal;
            final initialMarkerInVp = viewportBox.globalToLocal(
              initialMarkerGlobal,
            );
            final initialBoxInVp = viewportBox.globalToLocal(initialBoxGlobal);

            // Stage 4: Real reader long-press -> hold -> drag -> edge clamp -> release.
            final pressLocal = Offset(
              viewportBox.size.width * 0.45,
              viewportBox.size.height * 0.50,
            );
            final gesture = await tester.startGesture(
              viewportBox.localToGlobal(pressLocal),
            );

            // Before 300ms hold threshold: scale stays 1.0, zero re-decode.
            await tester.pump(const Duration(milliseconds: 240));
            expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
            expect(
              identical(
                _findPageRawImage(tester, page1Url)!.image,
                compositedImage,
              ),
              isTrue,
            );

            // Cross 300ms threshold + finish zoom-in animation -> 2x zoomed.
            await tester.pump(const Duration(milliseconds: 80));
            await tester.pump(const Duration(milliseconds: 220));
            final zoomedMatrix = _pressZoomMatrix(tester);
            expect(zoomedMatrix.getMaxScaleOnAxis(), closeTo(2.0, 0.01));

            // Ergonomic upward avoidance & zero-blank translation.
            final mappedFocal = MatrixUtils.transformPoint(
              zoomedMatrix,
              pressLocal,
            );
            expect(
              pressLocal.dy - mappedFocal.dy,
              inInclusiveRange(
                kReaderPressZoomMinVerticalAvoidance,
                kReaderPressZoomMaxVerticalAvoidance,
              ),
            );
            expect(
              zoomedMatrix.getTranslation().x,
              inInclusiveRange(-viewportBox.size.width, 0.0),
            );
            expect(
              zoomedMatrix.getTranslation().y,
              inInclusiveRange(-viewportBox.size.height, 0.0),
            );

            // Zero re-decode, zero provider change, zero extra AI network calls, zero drift!
            expect(
              identical(
                _findPageRawImage(tester, page1Url)!.image,
                compositedImage,
              ),
              isTrue,
            );
            expect(
              identical(
                _findPageImageWidget(tester, page1Url)!.image,
                compositedProvider,
              ),
              isTrue,
            );
            expect(aiStub.requestedActs.length, equals(requestsBeforeZoom));
            _expectZeroDriftTransform(
              rawImageBox: rawImageBox,
              viewportBox: viewportBox,
              zoomMatrix: zoomedMatrix,
              markerLocalOnImg: markerLocalOnImg,
              boxCenterLocalOnImg: boxCenterLocalOnImg,
              initialMarkerInVp: initialMarkerInVp,
              initialBoxInVp: initialBoxInVp,
              initialVector: initialVector,
              expectedScale: 2.0,
            );

            // Drag smoothly while holding across multiple steps.
            final beforeDragTx = zoomedMatrix.getTranslation().x;
            final beforeDragTy = zoomedMatrix.getTranslation().y;
            await gesture.moveBy(const Offset(-40, 30));
            await tester.pump();
            await gesture.moveBy(const Offset(65, -45));
            await tester.pump();
            final draggedMatrix = _pressZoomMatrix(tester);
            expect(draggedMatrix.getMaxScaleOnAxis(), closeTo(2.0, 0.01));
            expect(
              draggedMatrix.getTranslation().x,
              closeTo(beforeDragTx + 25, 0.5),
            );
            expect(
              draggedMatrix.getTranslation().y,
              closeTo(beforeDragTy - 15, 0.5),
            );
            expect(
              identical(
                _findPageRawImage(tester, page1Url)!.image,
                compositedImage,
              ),
              isTrue,
            );
            expect(
              identical(
                _findPageImageWidget(tester, page1Url)!.image,
                compositedProvider,
              ),
              isTrue,
            );
            _expectZeroDriftTransform(
              rawImageBox: rawImageBox,
              viewportBox: viewportBox,
              zoomMatrix: draggedMatrix,
              markerLocalOnImg: markerLocalOnImg,
              boxCenterLocalOnImg: boxCenterLocalOnImg,
              initialMarkerInVp: initialMarkerInVp,
              initialBoxInVp: initialBoxInVp,
              initialVector: initialVector,
              expectedScale: 2.0,
            );

            // Release -> verify mid-restore frame & settled identity both stay drift-free & zero re-decode.
            await gesture.up();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 60));
            final midRestoreMatrix = _pressZoomMatrix(tester);
            final midScale = midRestoreMatrix.getMaxScaleOnAxis();
            expect(midScale, greaterThan(1.0));
            expect(midScale, lessThan(2.0));
            expect(
              identical(
                _findPageRawImage(tester, page1Url)!.image,
                compositedImage,
              ),
              isTrue,
            );
            _expectZeroDriftTransform(
              rawImageBox: rawImageBox,
              viewportBox: viewportBox,
              zoomMatrix: midRestoreMatrix,
              markerLocalOnImg: markerLocalOnImg,
              boxCenterLocalOnImg: boxCenterLocalOnImg,
              initialMarkerInVp: initialMarkerInVp,
              initialBoxInVp: initialBoxInVp,
              initialVector: initialVector,
              expectedScale: midScale,
            );

            await tester.pump(const Duration(milliseconds: 260));
            expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
            expect(
              identical(
                _findPageRawImage(tester, page1Url)!.image,
                compositedImage,
              ),
              isTrue,
            );
            expect(
              rawImageBox.localToGlobal(markerLocalOnImg).dx,
              closeTo(initialMarkerGlobal.dx, 0.5),
            );
            expect(
              rawImageBox.localToGlobal(markerLocalOnImg).dy,
              closeTo(initialMarkerGlobal.dy, 0.5),
            );
            expect(
              rawImageBox.localToGlobal(boxCenterLocalOnImg).dx,
              closeTo(initialBoxGlobal.dx, 0.5),
            );
            expect(
              rawImageBox.localToGlobal(boxCenterLocalOnImg).dy,
              closeTo(initialBoxGlobal.dy, 0.5),
            );

            // Second press-zoom cycle near bottom reading edge (above bottom bar inset):
            // exercises horizontal/edge avoidance with still zero re-decode.
            final pzWidget = tester.widget<ReaderPressZoom>(
              find.byType(ReaderPressZoom),
            );
            final bottomLocal = Offset(
              viewportBox.size.width * 0.50,
              viewportBox.size.height - pzWidget.visibleInsets.bottom - 18,
            );
            final g2 = await tester.startGesture(
              viewportBox.localToGlobal(bottomLocal),
            );
            await tester.pump(const Duration(milliseconds: 320));
            await tester.pump(const Duration(milliseconds: 220));
            final m2 = _pressZoomMatrix(tester);
            expect(m2.getMaxScaleOnAxis(), closeTo(2.0, 0.01));
            expect(
              identical(
                _findPageRawImage(tester, page1Url)!.image,
                compositedImage,
              ),
              isTrue,
            );
            await g2.up();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 260));
            expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
            expect(
              identical(
                _findPageRawImage(tester, page1Url)!.image,
                compositedImage,
              ),
              isTrue,
            );
            expect(aiStub.requestedActs.length, equals(requestsBeforeZoom));
            expect(tester.takeException(), isNull);
          } finally {
            await unmountAndFlush(tester);
          }
        },
      );
    }

    testWidgets(
      'AiPageImageProvider composites strictly on demand: 0 times for color-only/empty-boxes, once for color+translation, 0 extra during ReaderPressZoom hold/drag/release, and re-composites only when rendering params change',
      (tester) async {
        tester.view.physicalSize = const Size(420, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final root = await createTempRoot(tester, 'composite_count_');
        const origUrl = 'https://img4.wnimg2.cfd/data/lzc/01.png';
        const colorUrl = 'https://color.wnimg2.cfd/c/lzc/01.png';
        const origColor = Color(0xFF303030);
        const baseColor = Color(0xFF20AA60);
        const boxes = <Map<String, dynamic>>[
          <String, dynamic>{
            'x': 0.15,
            'y': 0.25,
            'w': 0.70,
            'h': 0.25,
            'zs': '按需合成计数校验',
            'zh': '按需合成計數校驗',
            'v': false,
            'c': '#000000',
          },
        ];

        late String origPath;
        late String colorPath;
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initHost();
          origPath = await _seedDiskCacheImage(
            url: origUrl,
            pngBytes: _createSolidPng(width: 120, height: 180, fill: origColor),
            width: 120,
            height: 180,
          );
          colorPath = await _seedDiskCacheImage(
            url: colorUrl,
            pngBytes: _createSolidPng(width: 120, height: 180, fill: baseColor),
            width: 120,
            height: 180,
          );
        });

        final cachedUrls = <String>[];
        Future<CacheImageResult> spyCacheImage(String url) async {
          cachedUrls.add(url);
          if (url == colorUrl) {
            return CacheImageResult(
              localPath: colorPath,
              width: 120,
              height: 180,
            );
          }
          if (url == origUrl) {
            return CacheImageResult(
              localPath: origPath,
              width: 120,
              height: 180,
            );
          }
          throw StateError('Unexpected cacheImage url: $url');
        }

        var compositeCount = 0;
        Color? lastSourcePixel;
        Future<ui.Image> spyRenderTranslation(
          ui.Image source,
          List<Map<String, dynamic>> inputBoxes, {
          required bool simplified,
          required double scale,
        }) async {
          compositeCount++;
          final rgba = await source.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          lastSourcePixel = _pixelColor(
            rgba!.buffer.asUint8List(),
            source.width,
            10,
            10,
          );
          return renderAiTranslation(
            source,
            inputBoxes,
            simplified: simplified,
            scale: scale,
          );
        }

        final stateNotifier = ValueNotifier<AiReaderState>(
          const AiReaderState(
            aid: 88201,
            colorEnabled: true,
            translationEnabled: false,
            colorPages: <String, String>{'data/lzc/01.png': colorUrl},
            translationPages: <String, List<Map<String, dynamic>>>{
              'data/lzc/01.png': boxes,
            },
          ),
        );
        addTearDown(stateNotifier.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: Scaffold(
              body: ReaderPressZoom(
                child: Center(
                  child: ValueListenableBuilder<AiReaderState>(
                    valueListenable: stateNotifier,
                    builder: (context, aiState, _) {
                      return Image(
                        image: AiPageImageProvider(
                          url: origUrl,
                          state: aiState,
                          cacheImageFn: spyCacheImage,
                          renderTranslationFn: spyRenderTranslation,
                        ),
                        width: 320,
                        height: 480,
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );

        try {
          // 1. Color-only mode: decodes colorUrl, 0 compositing calls!
          await _pumpUntil(
            tester,
            () =>
                find.byType(RawImage).evaluate().isNotEmpty &&
                tester.widget<RawImage>(find.byType(RawImage)).image != null,
          );
          expect(cachedUrls, equals(<String>[colorUrl]));
          expect(compositeCount, equals(0));
          final colorOnlyImg = tester
              .widget<RawImage>(find.byType(RawImage))
              .image!;

          // 2. Both enabled but empty boxes -> still 0 compositing calls!
          stateNotifier.value = const AiReaderState(
            aid: 88201,
            colorEnabled: true,
            translationEnabled: true,
            colorPages: <String, String>{'data/lzc/01.png': colorUrl},
            translationPages: <String, List<Map<String, dynamic>>>{
              'data/lzc/01.png': <Map<String, dynamic>>[],
            },
          );
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
          expect(compositeCount, equals(0));

          // 3. Both enabled with non-empty boxes -> compositing runs ONCE on the colorized base!
          stateNotifier.value = const AiReaderState(
            aid: 88201,
            colorEnabled: true,
            translationEnabled: true,
            colorPages: <String, String>{'data/lzc/01.png': colorUrl},
            translationPages: <String, List<Map<String, dynamic>>>{
              'data/lzc/01.png': boxes,
            },
          );
          await _pumpUntil(tester, () {
            final img = tester.widget<RawImage>(find.byType(RawImage)).image;
            return img != null && !identical(img, colorOnlyImg);
          });
          expect(compositeCount, equals(1));
          expect(lastSourcePixel, equals(baseColor));
          final compositedImg = tester
              .widget<RawImage>(find.byType(RawImage))
              .image!;
          final cacheCallsAfterComposite = cachedUrls.length;

          // 4. Full ReaderPressZoom hold -> drag -> release -> second edge press-zoom:
          //    ZERO additional compositing calls and ZERO cache/decode calls!
          final vpBox = tester.renderObject<RenderBox>(
            find.byType(ReaderPressZoom),
          );
          final g1 = await tester.startGesture(
            vpBox.localToGlobal(
              Offset(vpBox.size.width * 0.5, vpBox.size.height * 0.5),
            ),
          );
          await tester.pump(const Duration(milliseconds: 320));
          await tester.pump(const Duration(milliseconds: 220));
          expect(
            _pressZoomMatrix(tester).getMaxScaleOnAxis(),
            closeTo(2.0, 0.01),
          );
          await g1.moveBy(const Offset(-50, 35));
          await tester.pump();
          await g1.moveBy(const Offset(30, -25));
          await tester.pump();
          await g1.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 260));
          expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

          expect(compositeCount, equals(1));
          expect(cachedUrls.length, equals(cacheCallsAfterComposite));
          expect(
            identical(
              tester.widget<RawImage>(find.byType(RawImage)).image,
              compositedImg,
            ),
            isTrue,
          );

          // 5. Changing fontScale requires a new composite -> compositeCount increments to 2.
          stateNotifier.value = stateNotifier.value.copyWith(fontScale: 1.4);
          await _pumpUntil(tester, () {
            final img = tester.widget<RawImage>(find.byType(RawImage)).image;
            return img != null && !identical(img, compositedImg);
          });
          expect(compositeCount, equals(2));

          // 6. Switching back to fontScale 1.0 hits Flutter imageCache -> 0 new compositing calls,
          //    and returns a clone of the exact same cached composited ui.Image!
          stateNotifier.value = stateNotifier.value.copyWith(fontScale: 1.0);
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
          expect(compositeCount, equals(2));
          final restoredImg = tester
              .widget<RawImage>(find.byType(RawImage))
              .image;
          expect(restoredImg, isNotNull);
          expect(restoredImg!.isCloneOf(compositedImg), isTrue);
          expect(tester.takeException(), isNull);
        } finally {
          await unmountAndFlush(tester);
        }
      },
    );
  });

  group(
    'Gap 2: Non-fullscreen left/right side slider avoidance & non-accidental page jump',
    () {
      for (final sliderPos in const <ReaderSliderPosition>[
        ReaderSliderPosition.left,
        ReaderSliderPosition.right,
      ]) {
        for (final readerType in const <ReaderType>[
          ReaderType.webtoon,
          ReaderType.gallery,
        ]) {
          testWidgets(
            '${sliderPos.name} slider + ${readerType.name}: non-fullscreen visibleInsets avoids side slider on edge press-zoom, fullscreen clears inset, and slider jumps pages without triggering press-zoom',
            (tester) async {
              tester.view.physicalSize = const Size(420, 820);
              tester.view.devicePixelRatio = 1.0;
              addTearDown(() {
                tester.view.resetPhysicalSize();
                tester.view.resetDevicePixelRatio();
              });

              final isLeft = sliderPos == ReaderSliderPosition.left;
              final root = await createTempRoot(
                tester,
                'side_${sliderPos.name}_${readerType.name}_',
              );
              final comicId = (isLeft ? 89100 : 89200) + readerType.index;
              final pages = List<ComicPage>.generate(
                8,
                (i) => ComicPage(
                  caption: '${i + 1}.png',
                  url:
                      'https://img4.wnimg2.cfd/data/lzs/${sliderPos.name}_${readerType.name}_$i.png',
                ),
              );

              await tester.runAsync(() async {
                await initStorage(root: root.path);
                await initReaderConfigs(
                  readerType: readerType,
                  direction: readerType == ReaderType.gallery
                      ? ReaderDirection.leftToRight
                      : ReaderDirection.topToBottom,
                  controllerType: ReaderControllerType.controller,
                  sliderPosition: sliderPos,
                );
                for (var i = 0; i < pages.length; i++) {
                  await _seedDiskCacheImage(
                    url: pages[i].url,
                    pngBytes: _createSolidPng(
                      width: 24,
                      height: 36,
                      fill: Color.fromARGB(255, 40 + i * 20, 60 + i * 15, 100),
                    ),
                    width: 24,
                    height: 36,
                  );
                }
              });

              await tester.pumpWidget(
                MaterialApp(
                  theme: ThemeData.dark().copyWith(
                    platform: TargetPlatform.android,
                  ),
                  navigatorObservers: [routeObserver],
                  home: ComicReaderScreen(
                    comic: ComicSimple(
                      id: comicId,
                      cover: pages.first.url,
                      title: '侧滑块避让与跳页验证',
                      favouriteId: 0,
                    ),
                    initRank: 0,
                    loadResult: () async => ComicPagesResult(pages: pages),
                  ),
                ),
              );

              try {
                await _pumpUntil(
                  tester,
                  () =>
                      find.byType(ReaderPressZoom).evaluate().isNotEmpty &&
                      find.byType(FlutterSlider).evaluate().isNotEmpty &&
                      _noLoadingIconsInReader(tester),
                );

                // 1. Verify non-fullscreen visibleInsets & vertical slider placement.
                final pzWidget = tester.widget<ReaderPressZoom>(
                  find.byType(ReaderPressZoom),
                );
                final vpBox = tester.renderObject<RenderBox>(
                  find.byType(ReaderPressZoom),
                );
                final vpSize = vpBox.size;

                expect(
                  pzWidget.visibleInsets.top,
                  greaterThanOrEqualTo(kToolbarHeight),
                );
                expect(
                  pzWidget.visibleInsets.bottom,
                  equals(readerType == ReaderType.gallery ? 0.0 : 56.0),
                );
                if (isLeft) {
                  expect(pzWidget.visibleInsets.left, equals(48.0));
                  expect(pzWidget.visibleInsets.right, equals(0.0));
                } else {
                  expect(pzWidget.visibleInsets.right, equals(48.0));
                  expect(pzWidget.visibleInsets.left, equals(0.0));
                }

                final sliderFinder = find.byType(FlutterSlider);
                expect(sliderFinder, findsOneWidget);
                final sliderWidget = tester.widget<FlutterSlider>(sliderFinder);
                expect(sliderWidget.axis, equals(Axis.vertical));
                final sliderRect = tester.getRect(sliderFinder);
                if (isLeft) {
                  expect(sliderRect.left, lessThan(48.0));
                  expect(sliderRect.right, lessThanOrEqualTo(49.0));
                } else {
                  expect(sliderRect.right, greaterThan(vpSize.width - 48.0));
                  expect(
                    sliderRect.left,
                    greaterThanOrEqualTo(vpSize.width - 49.0),
                  );
                }

                final expectedSafeEdge =
                    48.0 + kReaderPressZoomEdgeMargin; // 64.0

                // 2. Press right adjacent to the side slider (54dp from side edge, inside [48, 64)):
                //    target must nudge INWARD past the 48dp slider + 16dp edge margin with zero blank!
                final adjacentLocal = Offset(
                  isLeft ? 54.0 : vpSize.width - 54.0,
                  vpSize.height * 0.50,
                );
                final gAdj = await tester.startGesture(
                  vpBox.localToGlobal(adjacentLocal),
                );
                await tester.pump(const Duration(milliseconds: 320));
                await tester.pump(const Duration(milliseconds: 220));
                final adjMatrix = _pressZoomMatrix(tester);
                expect(adjMatrix.getMaxScaleOnAxis(), closeTo(2.0, 0.01));
                final adjMapped = MatrixUtils.transformPoint(
                  adjMatrix,
                  adjacentLocal,
                );
                if (isLeft) {
                  expect(
                    adjMapped.dx,
                    greaterThanOrEqualTo(expectedSafeEdge - 0.5),
                  );
                  expect(adjMapped.dx, greaterThan(adjacentLocal.dx + 8.0));
                } else {
                  expect(
                    adjMapped.dx,
                    lessThanOrEqualTo(vpSize.width - expectedSafeEdge + 0.5),
                  );
                  expect(adjMapped.dx, lessThan(adjacentLocal.dx - 8.0));
                }
                expect(
                  adjacentLocal.dy - adjMapped.dy,
                  inInclusiveRange(
                    kReaderPressZoomMinVerticalAvoidance,
                    kReaderPressZoomMaxVerticalAvoidance,
                  ),
                );
                expect(
                  adjMatrix.getTranslation().x,
                  inInclusiveRange(-vpSize.width, 0.0),
                );
                expect(
                  adjMatrix.getTranslation().y,
                  inInclusiveRange(-vpSize.height, 0.0),
                );
                await gAdj.up();
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 260));
                expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

                // 3. Press near the side bezel ABOVE the centered 300dp slider (x = 28dp from edge,
                //    y = 160dp): target must pull out past the 35dp side-slider lane, zero blank!
                final bezelLocal = Offset(
                  isLeft ? 28.0 : vpSize.width - 28.0,
                  160.0,
                );
                final gBezel = await tester.startGesture(
                  vpBox.localToGlobal(bezelLocal),
                );
                await tester.pump(const Duration(milliseconds: 320));
                await tester.pump(const Duration(milliseconds: 220));
                final bezelMatrix = _pressZoomMatrix(tester);
                expect(bezelMatrix.getMaxScaleOnAxis(), closeTo(2.0, 0.01));
                final bezelMapped = MatrixUtils.transformPoint(
                  bezelMatrix,
                  bezelLocal,
                );
                // With 48dp side slider, expectedSafeEdge is 64dp, while zero-blank
                // clamping at 2x scale caps x=28dp at 28*2 = 56dp (still clearing the 48dp slider).
                final expectedBezelSafeEdge = expectedSafeEdge < 56.0
                    ? expectedSafeEdge
                    : 56.0;
                if (isLeft) {
                  expect(bezelMapped.dx, closeTo(expectedBezelSafeEdge, 0.5));
                  expect(bezelMapped.dx, greaterThan(48.0));
                } else {
                  expect(
                    bezelMapped.dx,
                    closeTo(vpSize.width - expectedBezelSafeEdge, 0.5),
                  );
                  expect(bezelMapped.dx, lessThan(vpSize.width - 48.0));
                }
                expect(
                  bezelMatrix.getTranslation().x,
                  inInclusiveRange(-vpSize.width, 0.0),
                );
                expect(
                  bezelMatrix.getTranslation().y,
                  inInclusiveRange(-vpSize.height, 0.0),
                );
                await gBezel.up();
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 260));
                expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

                // 3b. Press near top-side corner (just below AppBar + inside the 35dp side lane):
                //     must simultaneously flip BELOW fingertip (avoiding AppBar) AND nudge INWARD
                //     past the 35dp side slider + 16dp edge margin with zero blank!
                final topSideLocal = Offset(
                  isLeft ? 28.0 : vpSize.width - 28.0,
                  pzWidget.visibleInsets.top + 24.0,
                );
                final gTopSide = await tester.startGesture(
                  vpBox.localToGlobal(topSideLocal),
                );
                await tester.pump(const Duration(milliseconds: 320));
                await tester.pump(const Duration(milliseconds: 220));
                final topSideMatrix = _pressZoomMatrix(tester);
                expect(topSideMatrix.getMaxScaleOnAxis(), closeTo(2.0, 0.01));
                final topSideMapped = MatrixUtils.transformPoint(
                  topSideMatrix,
                  topSideLocal,
                );
                expect(topSideMapped.dy, greaterThan(topSideLocal.dy + 50.0));
                if (isLeft) {
                  expect(topSideMapped.dx, closeTo(expectedBezelSafeEdge, 0.5));
                } else {
                  expect(
                    topSideMapped.dx,
                    closeTo(vpSize.width - expectedBezelSafeEdge, 0.5),
                  );
                }
                expect(
                  topSideMatrix.getTranslation().x,
                  inInclusiveRange(-vpSize.width, 0.0),
                );
                expect(
                  topSideMatrix.getTranslation().y,
                  inInclusiveRange(-vpSize.height, 0.0),
                );
                await gTopSide.up();
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 260));
                expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

                // 4. Press near bottom-side corner (clear of the ~50dp bottom-corner fullscreen
                //    toggle button, while still inside the bottom geometric strip where horizontal
                //    avoidance activates): shifts strictly INWARD away from the side slider!
                final cornerLocal = Offset(
                  isLeft ? 60.0 : vpSize.width - 60.0,
                  readerType == ReaderType.gallery
                      ? vpSize.height - 20.0
                      : vpSize.height - pzWidget.visibleInsets.bottom - 2.0,
                );
                final gCorner = await tester.startGesture(
                  vpBox.localToGlobal(cornerLocal),
                );
                await tester.pump(const Duration(milliseconds: 320));
                await tester.pump(const Duration(milliseconds: 220));
                final cornerMatrix = _pressZoomMatrix(tester);
                expect(cornerMatrix.getMaxScaleOnAxis(), closeTo(2.0, 0.01));
                final cornerMapped = MatrixUtils.transformPoint(
                  cornerMatrix,
                  cornerLocal,
                );
                if (isLeft) {
                  expect(cornerMapped.dx, greaterThan(cornerLocal.dx + 25.0));
                  expect(cornerMapped.dx, greaterThan(expectedSafeEdge));
                } else {
                  expect(cornerMapped.dx, lessThan(cornerLocal.dx - 25.0));
                  expect(
                    cornerMapped.dx,
                    lessThan(vpSize.width - expectedSafeEdge),
                  );
                }
                expect(cornerMapped.dy, lessThan(cornerLocal.dy));
                expect(
                  cornerMatrix.getTranslation().x,
                  inInclusiveRange(-vpSize.width, 0.0),
                );
                expect(
                  cornerMatrix.getTranslation().y,
                  inInclusiveRange(-vpSize.height, 0.0),
                );
                await gCorner.up();
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 260));
                expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

                // 5. Hold directly on the side slider handler for >400ms (exceeding 300ms hold
                //    threshold): must NOT accidentally trigger press-zoom AND must keep page 0!
                expect(_sliderValue(tester), equals(0));
                final handlerFinder = find.descendant(
                  of: sliderFinder,
                  matching: find.byKey(const Key('rightHandler')),
                );
                final handlerHoldGesture = await tester.startGesture(
                  tester.getCenter(handlerFinder),
                );
                await tester.pump(const Duration(milliseconds: 420));
                await tester.pump(const Duration(milliseconds: 200));
                expect(
                  _pressZoomMatrix(tester).isIdentity(),
                  isTrue,
                  reason:
                      'Holding on the ${sliderPos.name} side slider handler must not trigger press-zoom.',
                );
                await handlerHoldGesture.up();
                await tester.pump(const Duration(milliseconds: 100));
                expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
                expect(_sliderValue(tester), equals(0));

                // 6. Drag the vertical side slider slowly (total >350ms) to jump forward,
                //    then drag back: verifies real page jump, DB progress save, and zero press-zoom!
                await _dragVerticalSliderToFraction(
                  tester,
                  fraction: 0.78,
                  stepDelay: const Duration(milliseconds: 50),
                  onStep: () {
                    expect(
                      _pressZoomMatrix(tester).isIdentity(),
                      isTrue,
                      reason:
                          'Dragging the ${sliderPos.name} side slider must not trigger press-zoom.',
                    );
                  },
                );
                await _pumpUntil(tester, () => _sliderValue(tester) >= 4);
                final forwardPage = _sliderValue(tester);
                expect(forwardPage, greaterThanOrEqualTo(4));
                expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
                await _waitForViewLog(
                  tester,
                  comicId,
                  expectedRank: forwardPage,
                );
                if (readerType == ReaderType.webtoon) {
                  expect(
                    _mountedWebToonUrls(tester),
                    contains(pages[forwardPage].url),
                  );
                } else {
                  expect(find.byType(PhotoViewGallery), findsOneWidget);
                }

                // Drag back up toward page ~2.
                await _dragVerticalSliderToFraction(
                  tester,
                  fraction: 0.22,
                  stepDelay: const Duration(milliseconds: 50),
                  onStep: () {
                    expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
                  },
                );
                await _pumpUntil(
                  tester,
                  () => _sliderValue(tester) < forwardPage,
                );
                final backPage = _sliderValue(tester);
                expect(backPage, lessThan(forwardPage));
                expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
                await _waitForViewLog(tester, comicId, expectedRank: backPage);

                // Also verify holding on the 35x300 side slider container padding & track (>400ms)
                // never leaks through to trigger press-zoom.
                final containerPaddingPoint = Offset(
                  isLeft ? 3.0 : vpSize.width - 3.0,
                  sliderRect.top - 4.0,
                );
                final containerHoldGesture = await tester.startGesture(
                  containerPaddingPoint,
                );
                await tester.pump(const Duration(milliseconds: 420));
                await tester.pump(const Duration(milliseconds: 200));
                expect(
                  _pressZoomMatrix(tester).isIdentity(),
                  isTrue,
                  reason:
                      'Holding on the ${sliderPos.name} side slider container padding must not trigger press-zoom.',
                );
                await containerHoldGesture.up();
                await tester.pump(const Duration(milliseconds: 100));
                expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

                final trackHoldGesture = await tester.startGesture(
                  sliderRect.center,
                );
                await tester.pump(const Duration(milliseconds: 420));
                await tester.pump(const Duration(milliseconds: 200));
                expect(
                  _pressZoomMatrix(tester).isIdentity(),
                  isTrue,
                  reason:
                      'Holding on the ${sliderPos.name} side slider track must not trigger press-zoom.',
                );
                await trackHoldGesture.up();
                await tester.pump(const Duration(milliseconds: 100));
                expect(_pressZoomMatrix(tester).isIdentity(), isTrue);

                // 7. Toggle fullscreen via bottom-bar fullscreen button:
                //    side slider hides and side inset returns to 0.
                await tester.tap(find.byIcon(Icons.fullscreen));
                await _pumpUntil(
                  tester,
                  () => find.byType(FlutterSlider).evaluate().isEmpty,
                );
                final fullscreenPz = tester.widget<ReaderPressZoom>(
                  find.byType(ReaderPressZoom),
                );
                expect(fullscreenPz.visibleInsets.left, equals(0.0));
                expect(fullscreenPz.visibleInsets.right, equals(0.0));

                // Exit fullscreen -> side slider & 48dp inset return cleanly.
                await tester.tap(find.byIcon(Icons.fullscreen_exit));
                await _pumpUntil(
                  tester,
                  () => find.byType(FlutterSlider).evaluate().isNotEmpty,
                );
                final restoredPz = tester.widget<ReaderPressZoom>(
                  find.byType(ReaderPressZoom),
                );
                expect(
                  isLeft
                      ? restoredPz.visibleInsets.left
                      : restoredPz.visibleInsets.right,
                  equals(48.0),
                );
                expect(tester.takeException(), isNull);
              } finally {
                await unmountAndFlush(tester);
              }
            },
          );
        }
      }

      for (final sliderPos in const <ReaderSliderPosition>[
        ReaderSliderPosition.left,
        ReaderSliderPosition.right,
      ]) {
        testWidgets(
          '${sliderPos.name} slider + threeArea controller: side slider jumps pages without triggering press-zoom or toggling fullscreen',
          (tester) async {
            tester.view.physicalSize = const Size(420, 820);
            tester.view.devicePixelRatio = 1.0;
            addTearDown(() {
              tester.view.resetPhysicalSize();
              tester.view.resetDevicePixelRatio();
            });

            final isLeft = sliderPos == ReaderSliderPosition.left;
            final root = await createTempRoot(
              tester,
              'side_three_${sliderPos.name}_',
            );
            final comicId = isLeft ? 89301 : 89302;
            final pages = List<ComicPage>.generate(
              6,
              (i) => ComicPage(
                caption: '${i + 1}.png',
                url:
                    'https://img4.wnimg2.cfd/data/lzs/three_${sliderPos.name}_$i.png',
              ),
            );

            await tester.runAsync(() async {
              await initStorage(root: root.path);
              await initReaderConfigs(
                readerType: ReaderType.webtoon,
                direction: ReaderDirection.topToBottom,
                controllerType: ReaderControllerType.threeArea,
                sliderPosition: sliderPos,
              );
              for (var i = 0; i < pages.length; i++) {
                await _seedDiskCacheImage(
                  url: pages[i].url,
                  pngBytes: _createSolidPng(
                    width: 24,
                    height: 36,
                    fill: Color.fromARGB(255, 50 + i * 25, 80, 120),
                  ),
                  width: 24,
                  height: 36,
                );
              }
            });

            await tester.pumpWidget(
              MaterialApp(
                theme: ThemeData.dark().copyWith(
                  platform: TargetPlatform.android,
                ),
                home: ComicReaderScreen(
                  comic: ComicSimple(
                    id: comicId,
                    cover: pages.first.url,
                    title: '三区控制侧滑块验证',
                    favouriteId: 0,
                  ),
                  initRank: 0,
                  loadResult: () async => ComicPagesResult(pages: pages),
                ),
              ),
            );

            try {
              await _pumpUntil(
                tester,
                () =>
                    find.byType(ReaderPressZoom).evaluate().isNotEmpty &&
                    find.byType(FlutterSlider).evaluate().isNotEmpty &&
                    _noLoadingIconsInReader(tester),
              );

              final pzWidget = tester.widget<ReaderPressZoom>(
                find.byType(ReaderPressZoom),
              );
              expect(
                isLeft
                    ? pzWidget.visibleInsets.left
                    : pzWidget.visibleInsets.right,
                equals(48.0),
              );
              expect(find.byType(AppBar), findsOneWidget);

              // Drag side slider slowly (>350ms): jumps page, keeps non-fullscreen AppBar,
              // and never triggers press-zoom.
              await _dragVerticalSliderToFraction(
                tester,
                fraction: 0.80,
                stepDelay: const Duration(milliseconds: 50),
                onStep: () {
                  expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
                },
              );
              await _pumpUntil(tester, () => _sliderValue(tester) >= 3);
              final jumped = _sliderValue(tester);
              expect(jumped, greaterThanOrEqualTo(3));
              expect(_pressZoomMatrix(tester).isIdentity(), isTrue);
              expect(find.byType(AppBar), findsOneWidget);
              await _waitForViewLog(tester, comicId, expectedRank: jumped);
              expect(tester.takeException(), isNull);
            } finally {
              await unmountAndFlush(tester);
            }
          },
        );
      }
    },
  );
}

void _expectZeroDriftTransform({
  required RenderBox rawImageBox,
  required RenderBox viewportBox,
  required Matrix4 zoomMatrix,
  required Offset markerLocalOnImg,
  required Offset boxCenterLocalOnImg,
  required Offset initialMarkerInVp,
  required Offset initialBoxInVp,
  required Offset initialVector,
  required double expectedScale,
}) {
  final actualMarkerGlobal = rawImageBox.localToGlobal(markerLocalOnImg);
  final actualBoxGlobal = rawImageBox.localToGlobal(boxCenterLocalOnImg);
  final expectedMarkerGlobal = viewportBox.localToGlobal(
    MatrixUtils.transformPoint(zoomMatrix, initialMarkerInVp),
  );
  final expectedBoxGlobal = viewportBox.localToGlobal(
    MatrixUtils.transformPoint(zoomMatrix, initialBoxInVp),
  );

  expect(actualMarkerGlobal.dx, closeTo(expectedMarkerGlobal.dx, 0.5));
  expect(actualMarkerGlobal.dy, closeTo(expectedMarkerGlobal.dy, 0.5));
  expect(actualBoxGlobal.dx, closeTo(expectedBoxGlobal.dx, 0.5));
  expect(actualBoxGlobal.dy, closeTo(expectedBoxGlobal.dy, 0.5));

  final actualVector = actualBoxGlobal - actualMarkerGlobal;
  expect(actualVector.dx, closeTo(initialVector.dx * expectedScale, 0.5));
  expect(actualVector.dy, closeTo(initialVector.dy * expectedScale, 0.5));
}

Image? _findPageImageWidget(WidgetTester tester, String pageUrl) {
  final comicImages = find.byType(ComicImage).evaluate();
  for (final element in comicImages) {
    final widget = element.widget as ComicImage;
    if (widget.url == pageUrl) {
      final imageFinder = find.descendant(
        of: find.byElementPredicate((e) => identical(e, element)),
        matching: find.byType(Image),
      );
      if (imageFinder.evaluate().isNotEmpty) {
        return tester.widget<Image>(imageFinder.first);
      }
    }
  }
  for (final element in find.byType(Image).evaluate()) {
    final imageWidget = element.widget as Image;
    final provider = imageWidget.image;
    if (provider is ComicImageProvider && provider.url == pageUrl) {
      return imageWidget;
    }
    if (provider is AiPageImageProvider && provider.url == pageUrl) {
      return imageWidget;
    }
  }
  return null;
}

Element? _findPageRawImageElement(WidgetTester tester, String pageUrl) {
  final comicImages = find.byType(ComicImage).evaluate();
  for (final element in comicImages) {
    final widget = element.widget as ComicImage;
    if (widget.url == pageUrl) {
      final rawFinder = find.descendant(
        of: find.byElementPredicate((e) => identical(e, element)),
        matching: find.byType(RawImage),
      );
      if (rawFinder.evaluate().isNotEmpty) {
        return rawFinder.evaluate().first;
      }
    }
  }
  for (final element in find.byType(Image).evaluate()) {
    final imageWidget = element.widget as Image;
    final provider = imageWidget.image;
    final matches =
        (provider is ComicImageProvider && provider.url == pageUrl) ||
        (provider is AiPageImageProvider && provider.url == pageUrl);
    if (matches) {
      final rawFinder = find.descendant(
        of: find.byElementPredicate((e) => identical(e, element)),
        matching: find.byType(RawImage),
      );
      if (rawFinder.evaluate().isNotEmpty) {
        return rawFinder.evaluate().first;
      }
    }
  }
  return null;
}

RawImage? _findPageRawImage(WidgetTester tester, String pageUrl) {
  final element = _findPageRawImageElement(tester, pageUrl);
  if (element == null) return null;
  return element.widget as RawImage;
}

Future<Uint8List> _readRgba(WidgetTester tester, ui.Image image) async {
  final data = await tester.runAsync(
    () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
  );
  if (data == null) {
    fail('Failed to read RGBA bytes from ui.Image.');
  }
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

Color _pixelColor(Uint8List rgba, int width, int x, int y) {
  final offset = (y * width + x) * 4;
  return Color.fromARGB(
    rgba[offset + 3],
    rgba[offset],
    rgba[offset + 1],
    rgba[offset + 2],
  );
}

int _countDifferingPixelsInRect(
  Uint8List rgba, {
  required int width,
  required Rect rect,
  required Color reference,
  int channelDeltaThreshold = 40,
}) {
  final refR = (reference.r * 255.0).round();
  final refG = (reference.g * 255.0).round();
  final refB = (reference.b * 255.0).round();
  var count = 0;
  for (var y = rect.top.floor(); y < rect.bottom.ceil(); y++) {
    for (var x = rect.left.floor(); x < rect.right.ceil(); x++) {
      final offset = (y * width + x) * 4;
      final dr = (rgba[offset] - refR).abs();
      final dg = (rgba[offset + 1] - refG).abs();
      final db = (rgba[offset + 2] - refB).abs();
      if (dr + dg + db >= channelDeltaThreshold) {
        count++;
      }
    }
  }
  return count;
}

Matrix4 _pressZoomMatrix(WidgetTester tester) {
  final finder = find.byKey(kReaderPressZoomTransformKey);
  expect(finder, findsOneWidget);
  return tester.widget<Transform>(finder).transform;
}

int _sliderValue(WidgetTester tester) {
  final slider = tester.widget<FlutterSlider>(find.byType(FlutterSlider));
  return slider.values.first.round();
}

Set<String> _mountedWebToonUrls(WidgetTester tester) {
  return tester
      .widgetList<ComicImage>(find.byType(ComicImage))
      .map((img) => img.url)
      .toSet();
}

Future<void> _dragVerticalSliderToFraction(
  WidgetTester tester, {
  required double fraction,
  Duration stepDelay = const Duration(milliseconds: 24),
  VoidCallback? onStep,
}) async {
  final sliderFinder = find.byType(FlutterSlider);
  final sliderRect = tester.getRect(sliderFinder);
  final handlerFinder = find.descendant(
    of: sliderFinder,
    matching: find.byKey(const Key('rightHandler')),
  );
  final start = tester.getCenter(handlerFinder);
  final targetY =
      sliderRect.top + sliderRect.height * fraction.clamp(0.04, 0.96);
  final gesture = await tester.startGesture(start);
  await tester.pump();
  const steps = 8;
  final dy = (targetY - start.dy) / steps;
  for (var i = 0; i < steps; i++) {
    await gesture.moveBy(Offset(0, dy));
    await tester.pump(stepDelay);
    onStep?.call();
  }
  await gesture.up();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
}

bool _noLoadingIconsInReader(WidgetTester tester) {
  return find
      .descendant(
        of: find.byType(ComicReaderScreen),
        matching: find.byIcon(Icons.downloading),
      )
      .evaluate()
      .isEmpty;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  int maxAttempts = 160,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump();
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 30));
    if (ready()) return;
  }
  fail('Timed out waiting for expected reader widget state.');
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

Uint8List _createSolidPng({
  required int width,
  required int height,
  required Color fill,
}) {
  return _encodeRgbaPng(width: width, height: height, pixelAt: (_, _) => fill);
}

Uint8List _createColorBaseWithMarkerPng({
  required int width,
  required int height,
  required Color baseColor,
  required Color markerColor,
  required Rect markerRect,
}) {
  return _encodeRgbaPng(
    width: width,
    height: height,
    pixelAt: (x, y) => markerRect.contains(Offset(x.toDouble(), y.toDouble()))
        ? markerColor
        : baseColor,
  );
}

Uint8List _encodeRgbaPng({
  required int width,
  required int height,
  required Color Function(int x, int y) pixelAt,
}) => encodeRgbaPng(
  width: width,
  height: height,
  pixelAt: (x, y) {
    final c = pixelAt(x, y);
    return (
      (c.r * 255.0).round() & 0xFF,
      (c.g * 255.0).round() & 0xFF,
      (c.b * 255.0).round() & 0xFF,
      (c.a * 255.0).round() & 0xFF,
    );
  },
);

Future<void> _deleteDirBestEffort(Directory dir) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    if (!await dir.exists()) return;
    try {
      await dir.delete(recursive: true);
      return;
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}

class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _BlockAllHttpClient();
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
      Future<HttpClientRequest>.error(
        SocketException('Offline test blocked $method $url'),
      );

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Offline test');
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
    Map<String, dynamic> payload;
    switch (act) {
      case 'mcolor_status':
        payload = const <String, dynamic>{
          'ok': 1,
          'state': 'done',
          'pages': 2,
          'done_pages': 1,
          'colored_pages': 1,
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
          'done_pages': 1,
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
    if (list == null || list.isEmpty) return null;
    return list.first;
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _values
        .putIfAbsent(name.toLowerCase(), () => <String>[])
        .add(value.toString());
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

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
