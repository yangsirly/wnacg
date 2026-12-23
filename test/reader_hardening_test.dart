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
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/appearance.dart';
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
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/images.dart'
    show clearResolvedImageMemoryCache;

const Key _kPageIndicatorKey = ValueKey<String>('reader_bottom_page_indicator');
const Key _kNextChapterKey = ValueKey<String>('reader_bottom_next_chapter');

final class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline reader_hardening_test forbids HTTP.');
  }
}

Future<void> _initReaderConfigs({
  ReaderType readerType = ReaderType.gallery,
  ReaderDirection direction = ReaderDirection.leftToRight,
  ReaderControllerType controllerType = ReaderControllerType.threeArea,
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
  await loadAppearance();
  await saveReduceAnimations(false);
  await initContentConvert();
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 8),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 25));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    if (condition()) return;
  }
  fail('Timed out waiting for condition in reader_hardening_test.');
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

Future<void> _seedDiskCacheImage({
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
}

Uint8List _createTinyPng() {
  final output = BytesBuilder(copy: false);
  output.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  _writeChunk(output, 'IHDR', const <int>[
    0, 0, 0, 1,
    0, 0, 0, 1,
    8, 2, 0, 0, 0,
  ]);
  _writeChunk(output, 'IDAT', zlib.encode(const <int>[0, 40, 120, 200]));
  _writeChunk(output, 'IEND', const <int>[]);
  return output.takeBytes();
}

void _writeChunk(BytesBuilder output, String type, List<int> data) {
  final typeBytes = ascii.encode(type);
  _writeU32(output, data.length);
  output.add(typeBytes);
  output.add(data);
  var crc = 0xFFFFFFFF;
  for (final byte in <int>[...typeBytes, ...data]) {
    crc ^= byte & 0xFF;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : crc >>> 1;
    }
  }
  _writeU32(output, (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF);
}

void _writeU32(BytesBuilder output, int value) {
  output.add(<int>[
    (value >>> 24) & 0xFF,
    (value >>> 16) & 0xFF,
    (value >>> 8) & 0xFF,
    value & 0xFF,
  ]);
}

Future<void> _deleteDirBestEffort(Directory dir) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    try {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      return;
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
  }
}

String _pageIndicatorText(WidgetTester tester) {
  return tester.widget<Text>(find.byKey(_kPageIndicatorKey)).data ?? '';
}

Future<void> _pumpHostAndOpenReader(
  WidgetTester tester, {
  required Widget Function() readerBuilder,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
      navigatorObservers: <NavigatorObserver>[routeObserver],
      home: Builder(
        builder: (context) {
          return Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => readerBuilder()),
                  );
                },
                child: const Text('DETAIL_HOME'),
              ),
            ),
          );
        },
      ),
    ),
  );
  await tester.pump();
  await tester.tap(find.text('DETAIL_HOME'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _tapAndDispatch(WidgetTester tester, Offset position) async {
  await tester.tapAt(position);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_harden_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> unmountAndFlush(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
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
    try {
      await saveReduceAnimations(false);
    } catch (_) {}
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

  group('Three-area tap zones', () {
    testWidgets(
      'tapping buildError retry in threeArea retries the image without turning pages or toggling fullscreen',
      (tester) async {
        final root = await createTempRoot(tester, 'three_area_retry_');
        final png = _createTinyPng();
        const pages = <ComicPage>[
          ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/harden/retry_0.png',
          ),
          ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/harden/retry_1.png',
          ),
          ComicPage(
            caption: '3.png',
            url: 'https://img4.wnimg2.cfd/data/harden/retry_2.png',
          ),
        ];

        var httpAttempts = 0;
        cache.configureImageCacheForTest(
          httpClientFactory: () {
            httpAttempts++;
            throw const SocketException('Simulated image failure');
          },
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await _initReaderConfigs(
            readerType: ReaderType.gallery,
            direction: ReaderDirection.leftToRight,
            controllerType: ReaderControllerType.threeArea,
            sliderPosition: ReaderSliderPosition.bottom,
          );
          await _seedDiskCacheImage(
            url: pages[1].url,
            pngBytes: png,
            width: 1,
            height: 1,
          );
          await _seedDiskCacheImage(
            url: pages[2].url,
            pngBytes: png,
            width: 1,
            height: 1,
          );
        });

        final previousOnError = FlutterError.onError;
        FlutterError.onError = (FlutterErrorDetails details) {
          if (details.library == 'image resource service' &&
              details.exceptionAsString().contains('Simulated image failure')) {
            return;
          }
          previousOnError?.call(details);
        };
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
              navigatorObservers: <NavigatorObserver>[routeObserver],
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 99101,
                  cover: '',
                  title: '三区域重试测试',
                  favouriteId: 0,
                ),
                initRank: 0,
                loadResult: () async => const ComicPagesResult(pages: pages),
              ),
            ),
          );

          await _pumpUntil(
            tester,
            () =>
                find.byIcon(Icons.error_outline).evaluate().isNotEmpty &&
                find.text('重试').evaluate().isNotEmpty &&
                find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty,
          );

          final attemptsBeforeTap = httpAttempts;
          expect(attemptsBeforeTap, greaterThan(0));
          expect(_pageIndicatorText(tester), '1/3');

          // Tap the failed-page retry button in the center of the screen (where
          // threeArea would otherwise toggle fullscreen).
          await tester.tap(find.text('重试'));
          await tester.pump();
          await _pumpUntil(
            tester,
            () => httpAttempts > attemptsBeforeTap,
          );
          await tester.pump(const Duration(milliseconds: 350));

          // Retry was invoked, page did not turn, and fullscreen did not toggle.
          expect(httpAttempts, greaterThan(attemptsBeforeTap));
          expect(find.byKey(_kPageIndicatorKey), findsOneWidget);
          expect(_pageIndicatorText(tester), '1/3');
          expect(tester.takeException(), isNull);

          await unmountAndFlush(tester);
          cache.resetImageCacheForTest();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
        } finally {
          FlutterError.onError = previousOnError;
        }
      },
    );

    for (final direction in const <ReaderDirection>[
      ReaderDirection.topToBottom,
      ReaderDirection.leftToRight,
      ReaderDirection.rightToLeft,
    ]) {
      testWidgets(
        'non-error taps in threeArea dispatch UP, fullscreen toggle, and DOWN for $direction',
        (tester) async {
          final root = await createTempRoot(
            tester,
            'three_area_${direction.name}_',
          );
          final pages = List<ComicPage>.generate(
            3,
            (i) => ComicPage(
              caption: '${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/harden/${direction.name}_$i.png',
            ),
          );

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await _initReaderConfigs(
              readerType: ReaderType.gallery,
              direction: direction,
              controllerType: ReaderControllerType.threeArea,
              sliderPosition: ReaderSliderPosition.bottom,
            );
            final png = _createTinyPng();
            for (final page in pages) {
              await _seedDiskCacheImage(
                url: page.url,
                pngBytes: png,
                width: 1,
                height: 1,
              );
            }
          });

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
              navigatorObservers: <NavigatorObserver>[routeObserver],
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 99102,
                  cover: '',
                  title: '三区域方向测试',
                  favouriteId: 0,
                ),
                initRank: 1,
                loadResult: () async => ComicPagesResult(pages: pages),
              ),
            ),
          );

          await _pumpUntil(
            tester,
            () =>
                find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );
          expect(_pageIndicatorText(tester), '2/3');

          final readerRect = tester.getRect(find.byType(ComicReaderScreen));
          final centerPoint = readerRect.center;
          final Offset upPoint;
          final Offset downPoint;
          switch (direction) {
            case ReaderDirection.topToBottom:
              // Stay clear of AppBar (top ~56px) and bottom bar (bottom ~45px).
              upPoint = Offset(readerRect.center.dx, readerRect.top + 120);
              downPoint = Offset(readerRect.center.dx, readerRect.bottom - 120);
              break;
            case ReaderDirection.leftToRight:
              upPoint = Offset(
                readerRect.left + readerRect.width / 6,
                readerRect.center.dy,
              );
              downPoint = Offset(
                readerRect.left + readerRect.width * 5 / 6,
                readerRect.center.dy,
              );
              break;
            case ReaderDirection.rightToLeft:
              downPoint = Offset(
                readerRect.left + readerRect.width / 6,
                readerRect.center.dy,
              );
              upPoint = Offset(
                readerRect.left + readerRect.width * 5 / 6,
                readerRect.center.dy,
              );
              break;
          }

          // DOWN advances from page 2 to page 3.
          await _tapAndDispatch(tester, downPoint);
          expect(_pageIndicatorText(tester), '3/3');

          // UP returns from page 3 to page 2.
          await _tapAndDispatch(tester, upPoint);
          expect(_pageIndicatorText(tester), '2/3');

          // Middle third toggles fullscreen ON.
          await _tapAndDispatch(tester, centerPoint);
          expect(find.byKey(_kPageIndicatorKey), findsNothing);
          expect(find.text('2 / 3'), findsOneWidget);

          // Middle third toggles fullscreen OFF.
          await _tapAndDispatch(tester, centerPoint);
          expect(find.byKey(_kPageIndicatorKey), findsOneWidget);
          expect(_pageIndicatorText(tester), '2/3');
          expect(tester.takeException(), isNull);

          await unmountAndFlush(tester);
        },
      );
    }
  });

  group('Three-area completion exit', () {
    testWidgets(
      'standalone comic in threeArea exposes 结束阅读, invokes onCompletion, and hides bottom next-chapter button',
      (tester) async {
        final root = await createTempRoot(tester, 'three_area_complete_');
        final pages = List<ComicPage>.generate(
          2,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/harden/complete_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await _initReaderConfigs(
            readerType: ReaderType.gallery,
            direction: ReaderDirection.leftToRight,
            controllerType: ReaderControllerType.threeArea,
            sliderPosition: ReaderSliderPosition.bottom,
          );
          final png = _createTinyPng();
          for (final page in pages) {
            await _seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 1,
              height: 1,
            );
          }
        });

        var completionCalls = 0;
        await _pumpHostAndOpenReader(
          tester,
          readerBuilder: () => ComicReaderScreen(
            comic: const ComicSimple(
              id: 99103,
              cover: '',
              title: '三区域单本完结测试',
              favouriteId: 0,
            ),
            initRank: 1,
            completionWorkId: 99103,
            onCompletion: () => completionCalls++,
            loadResult: () async => ComicPagesResult(pages: pages),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty &&
              find.text('结束阅读').evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );

        expect(find.byKey(_kNextChapterKey), findsNothing);
        expect(find.byIcon(Icons.skip_next_outlined), findsNothing);
        expect(find.text('结束阅读'), findsOneWidget);

        await tester.tap(find.text('结束阅读'));
        await _pumpUntil(
          tester,
          () =>
              find.text('DETAIL_HOME').evaluate().isNotEmpty &&
              find.byType(ComicReaderScreen).evaluate().isEmpty,
        );

        expect(completionCalls, 1);
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );
  });

  group('Fullscreen right-slider overlay separation', () {
    for (final readerType in const <ReaderType>[
      ReaderType.gallery,
      ReaderType.twoPageGallery,
    ]) {
      testWidgets(
        '$readerType separates fullscreen exit button and final-page pill when controller + right slider + fullscreen',
        (tester) async {
          final root = await createTempRoot(
            tester,
            'overlay_${readerType.name}_',
          );
          final pages = List<ComicPage>.generate(
            4,
            (i) => ComicPage(
              caption: '${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/harden/ov_${readerType.name}_$i.png',
            ),
          );

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await _initReaderConfigs(
              readerType: readerType,
              direction: ReaderDirection.leftToRight,
              controllerType: ReaderControllerType.controller,
              sliderPosition: ReaderSliderPosition.right,
            );
            final png = _createTinyPng();
            for (final page in pages) {
              await _seedDiskCacheImage(
                url: page.url,
                pngBytes: png,
                width: 1,
                height: 1,
              );
            }
          });

          final lastRank = readerType == ReaderType.twoPageGallery ? 2 : 3;
          await _pumpHostAndOpenReader(
            tester,
            readerBuilder: () => ComicReaderScreen(
              comic: const ComicSimple(
                id: 99104,
                cover: '',
                title: '全屏右侧按钮防重叠测试',
                favouriteId: 0,
              ),
              initRank: lastRank,
              fullScreenOnInit: true,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          );

          await _pumpUntil(
            tester,
            () =>
                find.byIcon(Icons.fullscreen_exit).evaluate().isNotEmpty &&
                find.text('结束阅读').evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          final exitPill = find
              .ancestor(
                of: find.byIcon(Icons.fullscreen_exit),
                matching: find.byType(Container),
              )
              .first;
          final nextEpPill = find
              .ancestor(
                of: find.text('结束阅读'),
                matching: find.byType(Container),
              )
              .first;

          final exitRect = tester.getRect(exitPill);
          final nextEpRect = tester.getRect(nextEpPill);

          expect(exitRect.overlaps(nextEpRect), isFalse);
          expect(nextEpRect.bottom, lessThan(exitRect.top));

          // Tapping fullscreen exit responds to its own target.
          await tester.tap(find.byIcon(Icons.fullscreen_exit));
          await _pumpUntil(
            tester,
            () => find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty,
          );

          // Re-enter fullscreen and tap 结束阅读 to confirm it responds cleanly.
          await tester.tap(find.byIcon(Icons.fullscreen));
          await _pumpUntil(
            tester,
            () => find.byIcon(Icons.fullscreen_exit).evaluate().isNotEmpty,
          );
          await tester.tap(find.text('结束阅读'));
          await _pumpUntil(
            tester,
            () =>
                find.text('DETAIL_HOME').evaluate().isNotEmpty &&
                find.byType(ComicReaderScreen).evaluate().isEmpty,
          );
          expect(tester.takeException(), isNull);

          await unmountAndFlush(tester);
        },
      );
    }
  });

  group('Empty chapters and error AppBar title', () {
    testWidgets(
      'empty ComicPagesResult shows comic title, plain-language empty copy, no 1 / 0, and working reload',
      (tester) async {
        final root = await createTempRoot(tester, 'empty_pages_');
        final pages = List<ComicPage>.generate(
          2,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/harden/empty_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await _initReaderConfigs(
            readerType: ReaderType.gallery,
            controllerType: ReaderControllerType.controller,
            sliderPosition: ReaderSliderPosition.bottom,
          );
          final png = _createTinyPng();
          for (final page in pages) {
            await _seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 1,
              height: 1,
            );
          }
        });

        var loadCalls = 0;
        const comic = ComicSimple(
          id: 99105,
          cover: '',
          title: '空章节兜底测试',
          favouriteId: 0,
        );

        await _pumpHostAndOpenReader(
          tester,
          readerBuilder: () => ComicReaderScreen(
            comic: comic,
            initRank: 0,
            fullScreenOnInit: true,
            loadResult: () async {
              loadCalls++;
              if (loadCalls == 1) {
                return const ComicPagesResult(pages: <ComicPage>[]);
              }
              return ComicPagesResult(pages: pages);
            },
          ),
        );

        await _pumpUntil(
          tester,
          () => find.text('暂无可阅读的图片').evaluate().isNotEmpty,
        );

        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text(comic.title),
          ),
          findsOneWidget,
        );
        expect(find.byType(BackButton), findsOneWidget);
        expect(find.text('1 / 0'), findsNothing);
        expect(find.text('重新加载'), findsOneWidget);

        // Tapping reload re-fetches _resultFuture and enters the reader.
        await tester.tap(find.text('重新加载'));
        await _pumpUntil(
          tester,
          () =>
              loadCalls == 2 &&
              find.text('暂无可阅读的图片').evaluate().isEmpty &&
              find.text('1 / 2').evaluate().isNotEmpty,
        );
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'failed page-list fetch renders comic title in error AppBar alongside ContentError',
      (tester) async {
        final root = await createTempRoot(tester, 'error_appbar_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await _initReaderConfigs();
        });

        const comic = ComicSimple(
          id: 99106,
          cover: '',
          title: '页面列表加载失败测试',
          favouriteId: 0,
        );

        await _pumpHostAndOpenReader(
          tester,
          readerBuilder: () => ComicReaderScreen(
            comic: comic,
            initRank: 0,
            loadResult: () async => throw StateError('simulated load error'),
          ),
        );

        await _pumpUntil(
          tester,
          () => find.byType(ContentError).evaluate().isNotEmpty,
        );

        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text(comic.title),
          ),
          findsOneWidget,
        );
        expect(find.byType(ContentError), findsOneWidget);
        expect(find.byType(BackButton), findsOneWidget);
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );
  });
}
