import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';
import 'dart:typed_data' show Uint8List;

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
import 'package:wnacg/configs/reader_color_filter.dart';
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
  });
}
