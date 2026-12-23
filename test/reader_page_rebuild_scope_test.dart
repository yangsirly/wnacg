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

const Key _kBottomPageIndicatorKey = ValueKey<String>(
  'reader_bottom_page_indicator',
);

class _RebuildCounter {
  _RebuildCounter(Iterable<Element> initialElements)
    : _seenElements = Set<Element>.of(initialElements);

  final Set<Element> _seenElements;
  int totalExisting = 0;
  int comicReader = 0;
  int appBar = 0;
  int readerPressZoom = 0;
  int zoomablePositionedList = 0;
  int existingComicImage = 0;

  void record(Element element, bool _) {
    final isExisting = !_seenElements.add(element);
    if (!isExisting) return;
    totalExisting++;
    final widget = element.widget;
    final typeName = widget.runtimeType.toString();
    if (typeName == '_ComicReader') {
      comicReader++;
    } else if (widget is AppBar) {
      appBar++;
    } else if (widget is ReaderPressZoom) {
      readerPressZoom++;
    } else if (widget is zoomable.ZoomablePositionedList) {
      zoomablePositionedList++;
    } else if (widget is ComicImage) {
      existingComicImage++;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_rebuild_scope_$suffix'),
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
    bool showFullScreenPageNumber = true,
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
    await setFullScreenShowPageNumber(showFullScreenPageNumber);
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
        url: 'https://img4.wnimg2.cfd/data/sc/rebuild_${readerType.name}_$i.png',
      ),
    );
    await tester.runAsync(() async {
      await initStorage(root: root.path);
      await initReaderConfigs(
        readerType: readerType,
        direction: direction,
      );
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

  group('Scoped ValueNotifier rebuild regression', () {
    for (final readerType in <ReaderType>[
      ReaderType.webtoon,
      ReaderType.webToonFreeZoom,
    ]) {
      testWidgets(
        '$readerType: crossing 10 pages triggers 0 _ComicReader, AppBar, ReaderPressZoom, ZoomablePositionedList, and existing ComicImage rebuilds',
        (tester) async {
          const pageCount = 15;
          final root = await createTempRoot(tester, '${readerType.name}_');
          final pages = await seedPages(
            tester: tester,
            root: root,
            readerType: readerType,
            direction: ReaderDirection.topToBottom,
            pageCount: pageCount,
          );

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
              navigatorObservers: [routeObserver],
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 92001,
                  cover: 'https://img4.wnimg2.cfd/data/sc/cover.png',
                  title: 'Webtoon Rebuild Scope Test',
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
                find.byType(zoomable.ZoomablePositionedList).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          final listWidget = tester.widget<zoomable.ZoomablePositionedList>(
            find.byType(zoomable.ZoomablePositionedList),
          );
          final scrollController = listWidget.itemScrollController!;
          final scrollOffsetController = listWidget.scrollOffsetController!;

          // Warm up page sizes so scrolling measures page-index transition
          // rebuilds rather than first-time image decode size discovery.
          for (var i = 1; i <= 11; i++) {
            scrollController.jumpTo(index: i);
            await tester.pump();
            await _pumpUntil(
              tester,
              () =>
                  _bottomPageIndicatorText(tester) == '${i + 1}/$pageCount' &&
                  _noLoadingIconsInReader(tester),
            );
          }
          scrollController.jumpTo(index: 0);
          await tester.pump();
          await _pumpUntil(
            tester,
            () =>
                _bottomPageIndicatorText(tester) == '1/$pageCount' &&
                _noLoadingIconsInReader(tester),
          );
          // Nudge past 0px so AppBar scrolledUnder is already settled.
          scrollOffsetController.jumpTo(scrollOffsetController.pixels! + 20);
          await tester.pump();

          final counter = _RebuildCounter(tester.allElements);
          final previousCallback = debugOnRebuildDirtyWidget;
          debugOnRebuildDirtyWidget = counter.record;
          try {
            var currentPage = 0;
            while (currentPage < 10) {
              final nextPage = currentPage + 1;
              while (_bottomPageIndicatorText(tester) !=
                  '${nextPage + 1}/$pageCount') {
                final currentPixels = scrollOffsetController.pixels!;
                scrollOffsetController.jumpTo(currentPixels + 400);
                await tester.pump();
              }
              expect(_sliderValue(tester), equals(nextPage));
              currentPage = nextPage;
            }
          } finally {
            debugOnRebuildDirtyWidget = previousCallback;
          }

          expect(counter.comicReader, equals(0));
          expect(counter.appBar, equals(0));
          expect(counter.readerPressZoom, equals(0));
          expect(counter.zoomablePositionedList, equals(0));
          expect(counter.existingComicImage, equals(0));
          expect(tester.takeException(), isNull);

          await unmountAndFlush(tester);
        },
      );
    }

    testWidgets(
      'ReaderType.gallery: 10 page turns trigger 0 _ComicReader, AppBar, and ReaderPressZoom rebuilds and show last-page next button',
      (tester) async {
        const pageCount = 11;
        final root = await createTempRoot(tester, 'gallery_');
        final pages = await seedPages(
          tester: tester,
          root: root,
          readerType: ReaderType.gallery,
          direction: ReaderDirection.leftToRight,
          pageCount: pageCount,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            navigatorObservers: [routeObserver],
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 92002,
                cover: 'https://img4.wnimg2.cfd/data/sc/cover.png',
                title: 'Gallery Rebuild Scope Test',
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
              _noLoadingIconsInReader(tester),
        );

        expect(_bottomPageIndicatorText(tester), equals('1/$pageCount'));
        expect(find.text('结束阅读'), findsNothing);

        final gallery = tester.widget<PhotoViewGallery>(
          find.byType(PhotoViewGallery),
        );
        final pageController = gallery.pageController!;

        final counter = _RebuildCounter(tester.allElements);
        final previousCallback = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = counter.record;
        try {
          for (var target = 1; target <= 10; target++) {
            pageController.jumpToPage(target);
            await tester.pump();
            await _pumpUntil(
              tester,
              () =>
                  _bottomPageIndicatorText(tester) ==
                  '${target + 1}/$pageCount',
            );
            expect(_sliderValue(tester), equals(target));
          }
        } finally {
          debugOnRebuildDirtyWidget = previousCallback;
        }

        // Last page (index 10 of 11) shows the end-of-chapter action immediately.
        expect(find.text('结束阅读'), findsOneWidget);
        expect(counter.comicReader, equals(0));
        expect(counter.appBar, equals(0));
        expect(counter.readerPressZoom, equals(0));
        expect(counter.existingComicImage, equals(0));
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'ReaderType.twoPageGallery: 6 spread turns and same-spread slider snapback trigger 0 _ComicReader, AppBar, and ReaderPressZoom rebuilds and show last-spread button',
      (tester) async {
        const pageCount = 14; // 7 spreads (indices 0..6)
        final root = await createTempRoot(tester, 'two_page_');
        final pages = await seedPages(
          tester: tester,
          root: root,
          readerType: ReaderType.twoPageGallery,
          direction: ReaderDirection.leftToRight,
          pageCount: pageCount,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            navigatorObservers: [routeObserver],
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 92003,
                cover: 'https://img4.wnimg2.cfd/data/sc/cover.png',
                title: 'TwoPageGallery Rebuild Scope Test',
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
              _noLoadingIconsInReader(tester),
        );

        expect(_bottomPageIndicatorText(tester), equals('1/$pageCount'));
        expect(find.text('结束阅读'), findsNothing);

        final gallery = tester.widget<PhotoViewGallery>(
          find.byType(PhotoViewGallery),
        );
        final pageController = gallery.pageController!;

        final counter = _RebuildCounter(tester.allElements);
        final previousCallback = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = counter.record;
        try {
          // Test same-spread snapback: releasing slider on odd index 1 of
          // spread 0 snaps back to canonical index 0 without root rebuild.
          final slider = tester.widget<FlutterSlider>(
            find.byType(FlutterSlider),
          );
          slider.onDragging?.call(0, 1.0, 0.0);
          await tester.pump();
          expect(_sliderValue(tester), equals(1));
          slider.onDragCompleted?.call(0, 1.0, 0.0);
          await tester.pump();
          expect(_sliderValue(tester), equals(0));

          for (var spread = 1; spread <= 6; spread++) {
            pageController.jumpToPage(spread);
            await tester.pump();
            final canonicalPage = spread * 2;
            await _pumpUntil(
              tester,
              () =>
                  _bottomPageIndicatorText(tester) ==
                  '${canonicalPage + 1}/$pageCount',
            );
            expect(_sliderValue(tester), equals(canonicalPage));
          }
        } finally {
          debugOnRebuildDirtyWidget = previousCallback;
        }

        // Final spread (pages 12-13) shows the end-of-chapter button immediately.
        expect(find.text('结束阅读'), findsOneWidget);
        expect(counter.comicReader, equals(0));
        expect(counter.appBar, equals(0));
        expect(counter.readerPressZoom, equals(0));
        expect(counter.existingComicImage, equals(0));
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'Full-screen floating page indicator updates on page transitions with 0 _ComicReader rebuilds',
      (tester) async {
        const pageCount = 6;
        final root = await createTempRoot(tester, 'fullscreen_floating_');
        final pages = await seedPages(
          tester: tester,
          root: root,
          readerType: ReaderType.gallery,
          direction: ReaderDirection.leftToRight,
          pageCount: pageCount,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            navigatorObservers: [routeObserver],
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 92004,
                cover: 'https://img4.wnimg2.cfd/data/sc/cover.png',
                title: 'Fullscreen Floating Indicator Test',
                favouriteId: 0,
              ),
              initRank: 0,
              fullScreenOnInit: true,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.text('1 / $pageCount').evaluate().isNotEmpty &&
              find.byType(PhotoViewGallery).evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );

        final gallery = tester.widget<PhotoViewGallery>(
          find.byType(PhotoViewGallery),
        );
        final pageController = gallery.pageController!;

        final counter = _RebuildCounter(tester.allElements);
        final previousCallback = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = counter.record;
        try {
          for (var target = 1; target < pageCount; target++) {
            pageController.jumpToPage(target);
            await tester.pump();
            await _pumpUntil(
              tester,
              () => find.text('${target + 1} / $pageCount').evaluate().isNotEmpty,
            );
          }
        } finally {
          debugOnRebuildDirtyWidget = previousCallback;
        }

        expect(counter.comicReader, equals(0));
        expect(counter.readerPressZoom, equals(0));
        expect(counter.existingComicImage, equals(0));
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );
  });
}

int _sliderValue(WidgetTester tester) {
  final slider = tester.widget<FlutterSlider>(find.byType(FlutterSlider));
  return (slider.values.first as num).toInt();
}

String _bottomPageIndicatorText(WidgetTester tester) {
  final text = tester.widget<Text>(find.byKey(_kBottomPageIndicatorKey));
  return text.data ?? '';
}

bool _noLoadingIconsInReader(WidgetTester tester) {
  return find.byType(CircularProgressIndicator).evaluate().isEmpty;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxPumps = 80,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    await tester.pump();
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) return;
  }
  expect(
    condition(),
    isTrue,
    reason: 'Timed out waiting for condition in reader_page_rebuild_scope_test.',
  );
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
