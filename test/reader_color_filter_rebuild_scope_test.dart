import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show ColorFilterLayer, ContainerLayer, Layer;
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
import 'package:wnacg/configs/reader_color_filter.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_dim_overlay.dart';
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

import '../tool/synthetic_png.dart';

const ValueKey<String> _kBottomPageIndicatorKey = ValueKey<String>(
  'reader_bottom_page_indicator',
);

class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test: network access disabled');
  }
}

String _cacheKeyFor(String url) {
  final uri = Uri.parse(url);
  final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
  return sha256.convert(utf8.encode(canonical)).toString();
}

Uint8List _createTestPng({int width = 100, int height = 150, int seed = 1}) =>
    encodeRgbaPng(
      width: width,
      height: height,
      pixelAt: (x, y) => (
        (seed * 37 + x * 13) & 0xFF,
        (seed * 53 + y * 17) & 0xFF,
        (seed * 71 + x + y) & 0xFF,
        0xFF,
      ),
    );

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

Future<void> _deleteDirBestEffort(Directory dir) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      return;
    } on FileSystemException {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  int maxPumps = 80,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    if (predicate()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(predicate(), isTrue);
}

bool _noLoadingIconsInReader(WidgetTester tester) =>
    find.byIcon(Icons.downloading).evaluate().isEmpty;

int _countColorFilterLayers(Layer? root) {
  if (root == null) return 0;
  var count = root is ColorFilterLayer ? 1 : 0;
  if (root is ContainerLayer) {
    var child = root.firstChild;
    while (child != null) {
      count += _countColorFilterLayers(child);
      child = child.nextSibling;
    }
  }
  return count;
}

Future<Uint8List> _renderFilteredPixels(
  ui.Image source,
  List<ColorFilter> filters,
) async {
  var current = source;
  final intermediates = <ui.Image>[];
  try {
    for (final filter in filters) {
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      final paint = ui.Paint()..colorFilter = filter;
      canvas.drawImage(current, ui.Offset.zero, paint);
      final picture = recorder.endRecording();
      final next = await picture.toImage(source.width, source.height);
      picture.dispose();
      intermediates.add(next);
      current = next;
    }
    final byteData = await current.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    return byteData!.buffer.asUint8List();
  } finally {
    for (final image in intermediates) {
      image.dispose();
    }
  }
}

class _ColorFilterRebuildCounter {
  int comicReader = 0;
  int appBar = 0;
  int readerPressZoom = 0;
  int zoomablePositionedList = 0;
  int galleryPageImage = 0;
  int comicImage = 0;
  int rawImage = 0;
  int colorFilteredAnimatedBuilders = 0;

  void record(Element element, bool builtOnce) {
    final widget = element.widget;
    final typeName = widget.runtimeType.toString();
    if (typeName == '_ComicReader') {
      comicReader += 1;
    } else if (widget is AppBar) {
      appBar += 1;
    } else if (widget is ReaderPressZoom) {
      readerPressZoom += 1;
    } else if (widget is zoomable.ZoomablePositionedList) {
      zoomablePositionedList += 1;
    } else if (typeName == '_ReaderGalleryPageImage') {
      galleryPageImage += 1;
    } else if (widget is ComicImage) {
      comicImage += 1;
    } else if (widget is RawImage) {
      rawImage += 1;
    } else if (widget is AnimatedBuilder &&
        identical(widget.listenable, readerColorFilterListenable)) {
      colorFilteredAnimatedBuilders += 1;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_filter_scope_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initReaderConfigs({
    required ReaderType readerType,
    ReaderDirection direction = ReaderDirection.leftToRight,
  }) async {
    await methods.saveProperty(k: 'readerType', v: readerType.toString());
    await methods.saveProperty(k: 'readerDirection', v: direction.toString());
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: ReaderControllerType.controller.toString(),
    );
    await methods.saveProperty(
      k: 'reader_slider_position',
      v: ReaderSliderPosition.bottom.toString(),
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
    await initReaderDimOverlay();
    await setReaderDimOverlayEnabled(false);
    await initReaderColorFilter();
    await resetReaderColorFilters();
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

  Future<List<ComicPage>> seedPages({
    required WidgetTester tester,
    required Directory root,
    required ReaderType readerType,
    required ReaderDirection direction,
    required int pageCount,
    int imageWidth = 100,
    int imageHeight = 150,
  }) async {
    final pages = List<ComicPage>.generate(
      pageCount,
      (i) => ComicPage(
        caption: '${i + 1}.png',
        url: 'https://img4.wnimg2.cfd/data/sc/filter_${readerType.name}_$i.png',
      ),
    );
    await tester.runAsync(() async {
      await initStorage(root: root.path);
      await initReaderConfigs(readerType: readerType, direction: direction);
      final png = _createTestPng(width: imageWidth, height: imageHeight);
      for (var i = 0; i < pages.length; i++) {
        await _seedDiskCacheImage(
          url: pages[i].url,
          pngBytes: png,
          width: imageWidth,
          height: imageHeight,
        );
      }
    });
    return pages;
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
    resetComicImageProviderResolveCount();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  });

  tearDown(() async {
    debugOnRebuildDirtyWidget = null;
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

  group('Reader color filter rebuild scope and gallery stream keying', () {
    for (final readerType in <ReaderType>[
      ReaderType.gallery,
      ReaderType.twoPageGallery,
      ReaderType.webtoon,
    ]) {
      testWidgets(
        '$readerType: 20 warm-strength slider ticks trigger 0 root/page/RawImage rebuilds and 0 stream re-resolutions',
        (tester) async {
          final root = await createTempRoot(tester, '${readerType.name}_');
          final pages = await seedPages(
            tester: tester,
            root: root,
            readerType: readerType,
            direction: readerType == ReaderType.webtoon
                ? ReaderDirection.topToBottom
                : ReaderDirection.leftToRight,
            pageCount: 6,
          );

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(
                platform: TargetPlatform.android,
              ),
              navigatorObservers: [routeObserver],
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 93001,
                  cover: 'https://img4.wnimg2.cfd/data/sc/cover.png',
                  title: 'Color Filter Rebuild Scope Test',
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
                find.byKey(_kBottomPageIndicatorKey).evaluate().isNotEmpty &&
                find.byType(RawImage).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          // Normal color mode must omit ColorFiltered completely (0 save-layer overhead).
          expect(find.byType(ColorFiltered), findsNothing);

          // Enable warm eye-care filter before dragging the warm-strength slider.
          await tester.runAsync(() => setReaderFilterWarm(true));
          await tester.pump();
          expect(find.byType(ColorFiltered), findsWidgets);

          // Reset resolve counter after initial page decode settles.
          resetComicImageProviderResolveCount();

          final counter = _ColorFilterRebuildCounter();
          final previousCallback = debugOnRebuildDirtyWidget;
          debugOnRebuildDirtyWidget = counter.record;
          try {
            for (var tick = 1; tick <= 20; tick++) {
              previewReaderFilterWarmStrength(tick / 20.0);
              await tester.pump();
            }
          } finally {
            debugOnRebuildDirtyWidget = previousCallback;
          }

          expect(counter.comicReader, equals(0));
          expect(counter.appBar, equals(0));
          expect(counter.readerPressZoom, equals(0));
          expect(counter.zoomablePositionedList, equals(0));
          expect(counter.galleryPageImage, equals(0));
          expect(counter.comicImage, equals(0));
          expect(counter.rawImage, equals(0));
          expect(
            counter.colorFilteredAnimatedBuilders,
            greaterThanOrEqualTo(20),
          );
          expect(debugComicImageProviderResolveCount, equals(0));

          // Active warm filter wraps decoded page images in ColorFiltered.
          expect(find.byType(ColorFiltered), findsWidgets);

          // Resetting to normal color mode removes ColorFiltered again.
          await tester.runAsync(() => resetReaderColorFilters());
          await tester.pump();
          expect(find.byType(ColorFiltered), findsNothing);
          expect(tester.takeException(), isNull);

          await unmountAndFlush(tester);
        },
      );
    }

    testWidgets(
      'ReaderType.gallery: page turn attaches new provider stream and does not re-resolve on parent rebuild',
      (tester) async {
        final root = await createTempRoot(tester, 'gallery_turn_');
        final pages = await seedPages(
          tester: tester,
          root: root,
          readerType: ReaderType.gallery,
          direction: ReaderDirection.leftToRight,
          pageCount: 4,
          imageWidth: 120,
          imageHeight: 180,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            navigatorObservers: [routeObserver],
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 93002,
                cover: 'https://img4.wnimg2.cfd/data/sc/cover.png',
                title: 'Gallery Stream Keying Test',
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
              find.byKey(_kBottomPageIndicatorKey).evaluate().isNotEmpty &&
              find.byType(PhotoViewGallery).evaluate().isNotEmpty &&
              find.byType(RawImage).evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );

        // Initial decode resolved at least one ComicImageProvider stream.
        expect(debugComicImageProviderResolveCount, greaterThan(0));

        // Turning to a new page resolves the newly mounted page stream.
        resetComicImageProviderResolveCount();
        final gallery = tester.widget<PhotoViewGallery>(
          find.byType(PhotoViewGallery),
        );
        gallery.pageController!.jumpToPage(2);
        await tester.pump();
        await _pumpUntil(
          tester,
          () => find.byType(RawImage).evaluate().isNotEmpty,
        );
        expect(debugComicImageProviderResolveCount, greaterThan(0));

        // Subsequent warm-strength ticks on the new page trigger 0 resolutions.
        resetComicImageProviderResolveCount();
        for (var tick = 1; tick <= 5; tick++) {
          previewReaderFilterWarmStrength(tick / 5.0);
          await tester.pump();
        }
        expect(debugComicImageProviderResolveCount, equals(0));
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    for (final readerType in <ReaderType>[
      ReaderType.gallery,
      ReaderType.webtoon,
    ]) {
      testWidgets(
        '$readerType: custom RGBA ticks and blend mode switches rebuild only colorFilteredAnimatedBuilders',
        (tester) async {
          final root = await createTempRoot(
            tester,
            'custom_rgba_${readerType.name}_',
          );
          final pages = await seedPages(
            tester: tester,
            root: root,
            readerType: readerType,
            direction: readerType == ReaderType.webtoon
                ? ReaderDirection.topToBottom
                : ReaderDirection.leftToRight,
            pageCount: 4,
          );

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(
                platform: TargetPlatform.android,
              ),
              navigatorObservers: [routeObserver],
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 93003,
                  cover: 'https://img4.wnimg2.cfd/data/sc/cover.png',
                  title: 'Custom RGBA Rebuild Scope Test',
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
                find.byKey(_kBottomPageIndicatorKey).evaluate().isNotEmpty &&
                find.byType(RawImage).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          expect(find.byType(ColorFiltered), findsNothing);

          await tester.runAsync(() => setReaderFilterCustomEnabled(true));
          await tester.pump();
          expect(find.byType(ColorFiltered), findsWidgets);

          resetComicImageProviderResolveCount();

          final counter = _ColorFilterRebuildCounter();
          final previousCallback = debugOnRebuildDirtyWidget;
          debugOnRebuildDirtyWidget = counter.record;
          try {
            for (var tick = 1; tick <= 20; tick++) {
              previewReaderFilterCustomRgba(
                r: (tick * 12).clamp(0, 255),
                g: (255 - tick * 6).clamp(0, 255),
                b: (tick * 9).clamp(0, 255),
                a: (20 + tick * 5).clamp(1, 255),
              );
              await tester.pump();
            }
            for (final mode in ReaderCustomColorBlendMode.values) {
              await tester.runAsync(() => setReaderFilterCustomBlendMode(mode));
              await tester.pump();
            }
          } finally {
            debugOnRebuildDirtyWidget = previousCallback;
          }

          expect(counter.comicReader, equals(0));
          expect(counter.appBar, equals(0));
          expect(counter.readerPressZoom, equals(0));
          expect(counter.zoomablePositionedList, equals(0));
          expect(counter.galleryPageImage, equals(0));
          expect(counter.comicImage, equals(0));
          expect(counter.rawImage, equals(0));
          expect(
            counter.colorFilteredAnimatedBuilders,
            greaterThanOrEqualTo(20),
          );
          expect(debugComicImageProviderResolveCount, equals(0));

          // Alpha == 0 removes ColorFiltered save layer immediately.
          previewReaderFilterCustomRgba(a: 0);
          await tester.pump();
          expect(find.byType(ColorFiltered), findsNothing);

          // Restoring alpha re-applies ColorFiltered; reset removes it.
          previewReaderFilterCustomRgba(a: 64);
          await tester.pump();
          expect(find.byType(ColorFiltered), findsWidgets);

          await tester.runAsync(() => resetReaderColorFilters());
          await tester.pump();
          expect(find.byType(ColorFiltered), findsNothing);
          expect(tester.takeException(), isNull);

          await unmountAndFlush(tester);
        },
      );
    }

    for (final readerType in <ReaderType>[
      ReaderType.gallery,
      ReaderType.twoPageGallery,
      ReaderType.webtoon,
    ]) {
      testWidgets(
        '$readerType: combining preset and affine custom filter renders 1 ColorFilterLayer per visible page, while non-affine renders 2',
        (tester) async {
          final root = await createTempRoot(
            tester,
            'layer_count_${readerType.name}_',
          );
          final pages = await seedPages(
            tester: tester,
            root: root,
            readerType: readerType,
            direction: readerType == ReaderType.webtoon
                ? ReaderDirection.topToBottom
                : ReaderDirection.leftToRight,
            pageCount: 6,
          );

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(
                platform: TargetPlatform.android,
              ),
              navigatorObservers: [routeObserver],
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 93010,
                  cover: 'https://img4.wnimg2.cfd/data/sc/cover.png',
                  title: 'ColorFilterLayer Count Test',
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
                find.byKey(_kBottomPageIndicatorKey).evaluate().isNotEmpty &&
                find.byType(RawImage).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          final visiblePages = find.byType(RawImage).evaluate().length;
          expect(visiblePages, greaterThanOrEqualTo(1));
          expect(
            _countColorFilterLayers(
              tester.binding.renderViews.single.debugLayer,
            ),
            0,
          );

          // Enable both preset (grayscale + warm) and custom RGBA filter.
          await tester.runAsync(() async {
            await setReaderFilterGrayscale(true);
            await setReaderFilterWarm(true);
            await commitReaderFilterWarmStrength(0.6);
            await setReaderFilterCustomEnabled(true);
            await commitReaderFilterCustomRgba(r: 220, g: 160, b: 100, a: 96);
          });
          await tester.pump();

          for (final mode in const <ReaderCustomColorBlendMode>[
            ReaderCustomColorBlendMode.srcOver,
            ReaderCustomColorBlendMode.multiply,
            ReaderCustomColorBlendMode.screen,
          ]) {
            await tester.runAsync(() => setReaderFilterCustomBlendMode(mode));
            await tester.pump();
            expect(
              _countColorFilterLayers(
                tester.binding.renderViews.single.debugLayer,
              ),
              equals(visiblePages),
              reason:
                  '$readerType + ${mode.name} should compose into 1 ColorFilterLayer per visible page',
            );
          }

          for (final mode in const <ReaderCustomColorBlendMode>[
            ReaderCustomColorBlendMode.overlay,
            ReaderCustomColorBlendMode.colorDodge,
            ReaderCustomColorBlendMode.colorBurn,
          ]) {
            await tester.runAsync(() => setReaderFilterCustomBlendMode(mode));
            await tester.pump();
            expect(
              _countColorFilterLayers(
                tester.binding.renderViews.single.debugLayer,
              ),
              equals(visiblePages * 2),
              reason:
                  '$readerType + ${mode.name} should fall back to 2 ColorFilterLayers per visible page',
            );
          }

          await tester.runAsync(() => resetReaderColorFilters());
          await tester.pump();
          expect(
            _countColorFilterLayers(
              tester.binding.renderViews.single.debugLayer,
            ),
            0,
          );
          expect(tester.takeException(), isNull);
          await unmountAndFlush(tester);
        },
      );
    }

    test(
      'single-pass affine matrix output matches two-pass output within 1 LSB across all 12 preset x affine combinations',
      () async {
        // Build an 8x8 opaque RGBA image spanning dark, mid, bright, and saturated colors.
        const width = 8;
        const height = 8;
        final rgba = Uint8List(width * height * 4);
        for (var y = 0; y < height; y++) {
          for (var x = 0; x < width; x++) {
            final offset = (y * width + x) * 4;
            rgba[offset + 0] = (x * 36).clamp(0, 255);
            rgba[offset + 1] = (y * 36).clamp(0, 255);
            rgba[offset + 2] = ((x + y) * 18).clamp(0, 255);
            rgba[offset + 3] = 255;
          }
        }
        final buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
        final descriptor = ui.ImageDescriptor.raw(
          buffer,
          width: width,
          height: height,
          pixelFormat: ui.PixelFormat.rgba8888,
        );
        final codec = await descriptor.instantiateCodec();
        final frame = await codec.getNextFrame();
        final sourceImage = frame.image;
        codec.dispose();
        descriptor.dispose();
        buffer.dispose();

        final presets =
            <
              ({
                String name,
                bool grayscale,
                bool invert,
                bool warm,
                double warmStrength,
              })
            >[
              (
                name: 'grayscale',
                grayscale: true,
                invert: false,
                warm: false,
                warmStrength: 0.0,
              ),
              (
                name: 'invert',
                grayscale: false,
                invert: true,
                warm: false,
                warmStrength: 0.0,
              ),
              (
                name: 'warm',
                grayscale: false,
                invert: false,
                warm: true,
                warmStrength: 0.65,
              ),
              (
                name: 'grayscale+invert+warm',
                grayscale: true,
                invert: true,
                warm: true,
                warmStrength: 0.50,
              ),
            ];
        const affineModes = <ReaderCustomColorBlendMode>[
          ReaderCustomColorBlendMode.srcOver,
          ReaderCustomColorBlendMode.multiply,
          ReaderCustomColorBlendMode.screen,
        ];

        try {
          for (final preset in presets) {
            for (final mode in affineModes) {
              final singlePassFilters = resolveReaderPageColorFilters(
                grayscale: preset.grayscale,
                invert: preset.invert,
                warm: preset.warm,
                warmStrength: preset.warmStrength,
                customEnabled: true,
                r: 235,
                g: 180,
                b: 115,
                a: 110,
                blendMode: mode,
              );
              expect(
                singlePassFilters,
                hasLength(1),
                reason: '${preset.name} + ${mode.name} must compose to 1 pass',
              );

              final presetFilter = resolveReaderPageColorFilter(
                grayscale: preset.grayscale,
                invert: preset.invert,
                warm: preset.warm,
                warmStrength: preset.warmStrength,
              )!;
              final customFilter = resolveReaderPageCustomColorFilter(
                enabled: true,
                r: 235,
                g: 180,
                b: 115,
                a: 110,
                blendMode: mode,
              )!;

              final singlePixels = await _renderFilteredPixels(
                sourceImage,
                singlePassFilters,
              );
              final twoPassPixels = await _renderFilteredPixels(
                sourceImage,
                <ColorFilter>[presetFilter, customFilter],
              );

              var maxDiff = 0;
              for (var i = 0; i < singlePixels.length; i++) {
                final diff = (singlePixels[i] - twoPassPixels[i]).abs();
                if (diff > maxDiff) maxDiff = diff;
              }
              expect(
                maxDiff,
                lessThanOrEqualTo(1),
                reason:
                    '${preset.name} + ${mode.name} exceeded 1 LSB tolerance (maxDiff=$maxDiff)',
              );
            }
          }
        } finally {
          sourceImage.dispose();
        }
      },
    );

    testWidgets(
      '_SettingPanel: 20 RGBA slider ticks and other display/layout slider ticks trigger 0 _SettingPanel rebuilds',
      (tester) async {
        final root = await createTempRoot(tester, 'setting_panel_scope_');
        final pages = await seedPages(
          tester: tester,
          root: root,
          readerType: ReaderType.gallery,
          direction: ReaderDirection.leftToRight,
          pageCount: 4,
        );

        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          await tester.runAsync(() async {
            await setReaderFilterCustomEnabled(true);
            await setReaderFilterWarm(true);
            await setReaderDimOverlayEnabled(true);
            await setReaderCustomBrightnessEnabled(true);
          });

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(
                platform: TargetPlatform.android,
              ),
              navigatorObservers: [routeObserver],
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 93011,
                  cover: 'https://img4.wnimg2.cfd/data/sc/cover.png',
                  title: 'SettingPanel Slider Scope Test',
                  favouriteId: 0,
                ),
                initRank: 0,
                fullScreenOnInit: false,
                loadResult: () async => ComicPagesResult(pages: pages),
              ),
            ),
          );

          await _pumpUntil(
            tester,
            () =>
                find.byTooltip('更多').evaluate().isNotEmpty &&
                find.byType(RawImage).evaluate().isNotEmpty,
          );
          await tester.pumpAndSettle();

          // Open settings sheet.
          await tester.tap(find.byTooltip('更多'));
          await tester.pumpAndSettle();

          // Switch to Display tab.
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_setting_tab_display')),
          );
          await tester.pumpAndSettle();

          final settingsScrollable = find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .last;

          Future<void> scrollTo(Finder target, {double delta = 180}) async {
            await tester.scrollUntilVisible(
              target,
              delta,
              scrollable: settingsScrollable,
              maxScrolls: 25,
            );
            await tester.pumpAndSettle();
          }

          final rSliderFinder = find.byKey(
            const ValueKey<String>('reader_custom_color_filter_r'),
          );
          await scrollTo(rSliderFinder);

          var settingPanelRebuilds = 0;
          final previousCallback = debugOnRebuildDirtyWidget;
          debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
            if (element.widget.runtimeType.toString() == '_SettingPanel') {
              settingPanelRebuilds += 1;
            }
          };

          try {
            final rSlider = tester.widget<Slider>(rSliderFinder);
            final gSlider = tester.widget<Slider>(
              find.byKey(
                const ValueKey<String>('reader_custom_color_filter_g'),
              ),
            );
            final bSlider = tester.widget<Slider>(
              find.byKey(
                const ValueKey<String>('reader_custom_color_filter_b'),
              ),
            );
            final aSlider = tester.widget<Slider>(
              find.byKey(
                const ValueKey<String>('reader_custom_color_filter_a'),
              ),
            );

            for (var tick = 1; tick <= 20; tick++) {
              rSlider.onChanged?.call((tick * 12).clamp(0, 255).toDouble());
              gSlider.onChanged?.call(
                (255 - tick * 5).clamp(0, 255).toDouble(),
              );
              bSlider.onChanged?.call((tick * 9).clamp(0, 255).toDouble());
              aSlider.onChanged?.call((10 + tick * 6).clamp(1, 255).toDouble());
              await tester.pump();
            }

            expect(settingPanelRebuilds, equals(0));
            expect(
              tester
                  .widget<Text>(
                    find.byKey(
                      const ValueKey<String>(
                        'reader_custom_color_filter_summary',
                      ),
                    ),
                  )
                  .data,
              equals('RGBA(240, 155, 180, 130)'),
            );

            // Dragging alpha to 0 and warm strength to 0 updates reader_color_filter_none chip
            // without rebuilding _SettingPanel.
            aSlider.onChanged?.call(0.0);
            previewReaderFilterWarmStrength(0.0);
            await tester.pump();
            expect(settingPanelRebuilds, equals(0));

            await scrollTo(
              find.byKey(const ValueKey<String>('reader_color_filter_none')),
              delta: -180,
            );
            expect(
              tester
                  .widget<FilterChip>(
                    find.byKey(
                      const ValueKey<String>('reader_color_filter_none'),
                    ),
                  )
                  .selected,
              isTrue,
            );
            expect(settingPanelRebuilds, equals(0));

            // Warm strength slider tick also causes 0 _SettingPanel rebuilds.
            await scrollTo(
              find.byKey(
                const ValueKey<String>('reader_setting_warm_strength_slider'),
              ),
            );
            final warmSlider = tester.widget<Slider>(
              find.descendant(
                of: find.byKey(
                  const ValueKey<String>('reader_setting_warm_strength_slider'),
                ),
                matching: find.byType(Slider),
              ),
            );
            warmSlider.onChanged?.call(0.5);
            await tester.pump();
            await scrollTo(
              find.byKey(const ValueKey<String>('reader_color_filter_none')),
              delta: -180,
            );
            expect(
              tester
                  .widget<FilterChip>(
                    find.byKey(
                      const ValueKey<String>('reader_color_filter_none'),
                    ),
                  )
                  .selected,
              isFalse,
            );
            expect(settingPanelRebuilds, equals(0));
          } finally {
            debugOnRebuildDirtyWidget = previousCallback;
          }

          expect(tester.takeException(), isNull);
          await unmountAndFlush(tester);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });
}
