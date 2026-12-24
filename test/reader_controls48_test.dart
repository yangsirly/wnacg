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
import 'package:wnacg/screens/components/images.dart'
    show clearResolvedImageMemoryCache;

const Key _kPageIndicatorKey = ValueKey<String>('reader_bottom_page_indicator');
const Key _kNextChapterKey = ValueKey<String>('reader_bottom_next_chapter');
const String _kScrollPctKey = 'readerScrollByScreenPercentage';
const String _kGestureSpeedKey = 'gestureSpeed';

final class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline reader_controls48_test forbids HTTP.');
  }
}

Future<void> _initReaderConfigs({
  ReaderType readerType = ReaderType.webtoon,
  ReaderDirection direction = ReaderDirection.topToBottom,
  ReaderControllerType controllerType = ReaderControllerType.controller,
  ReaderSliderPosition sliderPosition = ReaderSliderPosition.bottom,
  bool disableReaderAnime = true,
  bool reduceAnimations = false,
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
  await setNoReaderAnime(disableReaderAnime);
  await loadAppearance();
  await saveReduceAnimations(reduceAnimations);
  await initContentConvert();
}

Future<void> _installPropertyWriteLog() async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS test_prop_writes (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      k TEXT NOT NULL,
      v TEXT NOT NULL
    )
  ''');
  await db.execute('DELETE FROM test_prop_writes');
  await db.execute('''
    CREATE TRIGGER IF NOT EXISTS trg_test_prop_insert
    AFTER INSERT ON properties
    BEGIN
      INSERT INTO test_prop_writes (k, v) VALUES (NEW.k, NEW.v);
    END
  ''');
  await db.execute('''
    CREATE TRIGGER IF NOT EXISTS trg_test_prop_update
    AFTER UPDATE ON properties
    BEGIN
      INSERT INTO test_prop_writes (k, v) VALUES (NEW.k, NEW.v);
    END
  ''');
}

Future<List<String>> _readRecordedWrites(String key) async {
  final rows = await db.query(
    'test_prop_writes',
    columns: const <String>['v'],
    where: 'k = ?',
    whereArgs: <Object?>[key],
    orderBy: 'id ASC',
  );
  return rows.map((row) => row['v'] as String).toList(growable: false);
}

Future<List<String>> _waitForWriteCount(
  WidgetTester tester,
  String key,
  int expectedCount,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  var current = const <String>[];
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump();
    current =
        await tester.runAsync(() => _readRecordedWrites(key)) ??
        const <String>[];
    if (current.length >= expectedCount) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();
      return await tester.runAsync(() => _readRecordedWrites(key)) ??
          const <String>[];
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
  }
  await tester.pump();
  return await tester.runAsync(() => _readRecordedWrites(key)) ?? current;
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
  fail('Timed out waiting for condition in reader_controls48_test.');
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
    0,
    0,
    0,
    1,
    0,
    0,
    0,
    1,
    8,
    2,
    0,
    0,
    0,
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

double? _galleryPage(WidgetTester tester) {
  final finder = find.descendant(
    of: find.byType(ComicReaderScreen),
    matching: find.byType(PageView),
  );
  if (finder.evaluate().isEmpty) return null;
  final controller = tester.widget<PageView>(finder.first).controller;
  if (controller == null || !controller.hasClients) return null;
  return controller.page;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_ctrl48_$suffix'),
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
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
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

  group('Side-slider chrome (page count, fullscreen, conditional next chapter)', () {
    for (final pos in const <ReaderSliderPosition>[
      ReaderSliderPosition.left,
      ReaderSliderPosition.right,
    ]) {
      testWidgets(
        '$pos without next chapter shows vertical slider, page count & fullscreen, hides next-chapter, and toggles fullscreen cleanly',
        (tester) async {
          final root = await createTempRoot(tester, 'side_single_${pos.name}_');
          final pages = List<ComicPage>.generate(
            4,
            (i) => ComicPage(
              caption: '${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/c48/${pos.name}_$i.png',
            ),
          );
          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await _initReaderConfigs(
              readerType: ReaderType.webtoon,
              sliderPosition: pos,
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
              theme: ThemeData.dark().copyWith(
                platform: TargetPlatform.android,
              ),
              navigatorObservers: <NavigatorObserver>[routeObserver],
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 98401,
                  cover: '',
                  title: '侧边进度条单本测试',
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
                find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          final slider = tester.widget<FlutterSlider>(
            find.byType(FlutterSlider),
          );
          expect(slider.axis, Axis.vertical);
          expect(_pageIndicatorText(tester), '1/4');
          expect(find.byIcon(Icons.fullscreen), findsOneWidget);
          expect(find.byTooltip('全屏'), findsOneWidget);
          expect(find.byIcon(Icons.fullscreen_exit), findsNothing);
          expect(find.byKey(_kNextChapterKey), findsNothing);
          expect(find.byIcon(Icons.skip_next_outlined), findsNothing);
          expect(find.byTooltip('下一章'), findsNothing);

          // Enter fullscreen -> hides bottom chrome & side slider, shows exit button.
          await tester.tap(find.byIcon(Icons.fullscreen));
          await _pumpUntil(
            tester,
            () =>
                find.byKey(_kPageIndicatorKey).evaluate().isEmpty &&
                find.byType(FlutterSlider).evaluate().isEmpty &&
                find.byIcon(Icons.fullscreen_exit).evaluate().isNotEmpty,
          );
          expect(find.byIcon(Icons.fullscreen), findsNothing);

          // Exit fullscreen -> restores bottom chrome & vertical slider, still no next chapter.
          await tester.tap(find.byIcon(Icons.fullscreen_exit));
          await _pumpUntil(
            tester,
            () =>
                find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty &&
                find.byType(FlutterSlider).evaluate().isNotEmpty,
          );
          expect(_pageIndicatorText(tester), '1/4');
          expect(find.byKey(_kNextChapterKey), findsNothing);
          expect(tester.takeException(), isNull);

          await unmountAndFlush(tester);
        },
      );
    }

    testWidgets(
      'right side-slider shows next-chapter when a next chapter exists, switches to next chapter, and hides it on the last chapter',
      (tester) async {
        final root = await createTempRoot(tester, 'side_next_');
        const ch1 = ComicSimple(
          id: 98411,
          cover: '',
          title: '侧边连载第 1 话',
          favouriteId: 0,
        );
        const ch2 = ComicSimple(
          id: 98412,
          cover: '',
          title: '侧边连载第 2 话',
          favouriteId: 0,
        );
        const ch1Pages = <ComicPage>[
          ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/c48/n1_0.png',
          ),
          ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/c48/n1_1.png',
          ),
          ComicPage(
            caption: '3.png',
            url: 'https://img4.wnimg2.cfd/data/c48/n1_2.png',
          ),
        ];
        const ch2Pages = <ComicPage>[
          ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/c48/n2_0.png',
          ),
          ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/c48/n2_1.png',
          ),
        ];

        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path == '/photos-item-aid-${ch2.id}.html') {
              final urlsJson = jsonEncode(
                ch2Pages.map((e) => e.url).toList(growable: false),
              );
              return http.Response.bytes(
                utf8.encode('mReader.initData({"page_url":$urlsJson});'),
                200,
                headers: const <String, String>{
                  'content-type': 'text/html; charset=utf-8',
                },
              );
            }
            return http.Response('not found', 404);
          }),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await _initReaderConfigs(
            readerType: ReaderType.webtoon,
            sliderPosition: ReaderSliderPosition.right,
          );
          final png = _createTinyPng();
          for (final page in <ComicPage>[...ch1Pages, ...ch2Pages]) {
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
              comic: ch1,
              chapters: const <ComicSimple>[ch1, ch2],
              chapterIndex: 0,
              initRank: 0,
              loadResult: () async => const ComicPagesResult(pages: ch1Pages),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.byType(FlutterSlider).evaluate().isNotEmpty &&
              find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty &&
              find.byKey(_kNextChapterKey).evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );

        expect(
          tester.widget<FlutterSlider>(find.byType(FlutterSlider)).axis,
          Axis.vertical,
        );
        expect(_pageIndicatorText(tester), '1/3');
        expect(find.byIcon(Icons.fullscreen), findsOneWidget);
        expect(find.byKey(_kNextChapterKey), findsOneWidget);

        await tester.tap(find.byKey(_kNextChapterKey));
        await _pumpUntil(
          tester,
          () =>
              find.text(ch2.title).evaluate().isNotEmpty &&
              find.text(ch1.title).evaluate().isEmpty &&
              find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );

        expect(
          tester.widget<FlutterSlider>(find.byType(FlutterSlider)).axis,
          Axis.vertical,
        );
        expect(_pageIndicatorText(tester), '1/2');
        expect(find.byIcon(Icons.fullscreen), findsOneWidget);
        expect(find.byKey(_kNextChapterKey), findsNothing);
        expect(find.byIcon(Icons.skip_next_outlined), findsNothing);
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );
  });

  group('Reader settings sliders commit once per drag', () {
    Future<Finder> scrollToSlider(
      WidgetTester tester,
      String title, {
      double delta = 140,
    }) async {
      final sheetScrollable = find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text(title),
        delta,
        scrollable: sheetScrollable,
      );
      final slider = find.descendant(
        of: find.ancestor(
          of: find.text(title),
          matching: find.byType(ListTile),
        ),
        matching: find.byType(Slider),
      );
      await tester.ensureVisible(slider);
      await tester.pump();
      return slider;
    }

    testWidgets(
      'scroll-by-screen slider previews live with zero mid-drag DB writes and commits once on release; gesture-speed flushes once on mid-drag sheet close',
      (tester) async {
        final root = await createTempRoot(tester, 'slider_commit_');
        const page = ComicPage(
          caption: '1.png',
          url: 'https://img4.wnimg2.cfd/data/c48/s_p0.png',
        );
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await methods.saveProperty(
            k: 'webtoonScrollMode',
            v: WebToonScrollMode.screen.toString(),
          );
          await _initReaderConfigs(readerType: ReaderType.webToonFreeZoom);
          await _seedDiskCacheImage(
            url: page.url,
            pngBytes: _createTinyPng(),
            width: 1,
            height: 1,
          );
          await _installPropertyWriteLog();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 98421,
                cover: '',
                title: '设置滑块单次写入测试',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async =>
                  const ComicPagesResult(pages: <ComicPage>[page]),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () => find.byTooltip('更多').evaluate().isNotEmpty,
        );
        await tester.tap(find.byTooltip('更多'));
        await _pumpUntil(
          tester,
          () => find.byType(ListView).evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 1));

        // 1. Multi-step drag on 按距离翻页长度: 0 DB writes mid-drag, 1 write on release.
        final scrollSlider = await scrollToSlider(tester, '按距离翻页长度');
        final sRect = tester.getRect(scrollSlider);
        final usable = sRect.width - 48;
        final drag = await tester.startGesture(
          Offset(sRect.left + 24, sRect.center.dy),
        );
        await tester.pump();
        final seenValues = <double>{};
        for (var step = 1; step <= 5; step++) {
          await drag.moveTo(
            Offset(sRect.left + 24 + usable * (step / 10), sRect.center.dy),
          );
          await tester.pump();
          seenValues.add(tester.widget<Slider>(scrollSlider).value);
        }
        expect(seenValues.length, greaterThanOrEqualTo(3));
        expect(currentReaderScrollByScreenPercentage, 80);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        expect(
          await tester.runAsync(() => _readRecordedWrites(_kScrollPctKey)),
          isEmpty,
        );

        await drag.up();
        await tester.pump();
        final committedPct = currentReaderScrollByScreenPercentage;
        expect(committedPct, isNot(80));
        final pctWrites = await _waitForWriteCount(tester, _kScrollPctKey, 1);
        expect(pctWrites, equals(<String>['$committedPct']));

        // 2. Multi-step drag on 手势速度倍率 closed mid-drag flushes once on dispose.
        final speedSlider = await scrollToSlider(tester, '手势速度倍率');
        final gRect = tester.getRect(speedSlider);
        final gDrag = await tester.startGesture(
          Offset(gRect.center.dx, gRect.center.dy),
        );
        await tester.pump();
        await gDrag.moveTo(Offset(gRect.right - 24, gRect.center.dy));
        await tester.pump();
        final draftSpeed = tester.widget<Slider>(speedSlider).value;
        expect(draftSpeed, greaterThan(1.5));
        expect(currentGestureSpeed, closeTo(1.0, 1e-6));
        expect(
          await tester.runAsync(() => _readRecordedWrites(_kGestureSpeedKey)),
          isEmpty,
        );

        Navigator.of(tester.element(speedSlider)).pop();
        await _pumpUntil(
          tester,
          () => find.byType(ListView).evaluate().isEmpty,
        );
        await gDrag.cancel();
        await tester.pump();

        final speedWrites = await _waitForWriteCount(
          tester,
          _kGestureSpeedKey,
          1,
        );
        expect(speedWrites, hasLength(1));
        expect(
          await tester.runAsync(() => _readRecordedWrites(_kScrollPctKey)),
          equals(<String>['$committedPct']),
        );

        // Reload from storage confirms both persisted values survive.
        await tester.runAsync(() async {
          await initReaderScrollByScreenPercentage();
          await initGestureSpeed();
        });
        expect(currentReaderScrollByScreenPercentage, committedPct);
        expect(currentGestureSpeed, closeTo(draftSpeed, 0.11));
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );
  });

  group('Global reduce motion behavior', () {
    testWidgets(
      'noAnimation honors MediaQuery.disableAnimations and global appearance.reduceAnimations even when noReaderAnime is false',
      (tester) async {
        final root = await createTempRoot(tester, 'reduce_motion_flag_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await _initReaderConfigs(
            disableReaderAnime: false,
            reduceAnimations: false,
          );
        });

        late BuildContext capturedContext;
        Widget buildHost({required bool systemDisableAnimations}) {
          return MaterialApp(
            home: Builder(
              builder: (context) {
                return MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(disableAnimations: systemDisableAnimations),
                  child: Builder(
                    builder: (innerContext) {
                      capturedContext = innerContext;
                      return const SizedBox.shrink();
                    },
                  ),
                );
              },
            ),
          );
        }

        await tester.pumpWidget(buildHost(systemDisableAnimations: false));
        expect(appearance.reduceAnimations, isFalse);
        expect(noAnimation(capturedContext), isFalse);

        // System-level reduce motion via MediaQuery.disableAnimations.
        await tester.pumpWidget(buildHost(systemDisableAnimations: true));
        expect(noAnimation(capturedContext), isTrue);

        // App-level global reduce motion via appearance.reduceAnimations.
        await tester.pumpWidget(buildHost(systemDisableAnimations: false));
        await tester.runAsync(() => saveReduceAnimations(true));
        expect(appearance.reduceAnimations, isTrue);
        expect(noAnimation(), isTrue);
        expect(noAnimation(capturedContext), isTrue);
      },
    );

    testWidgets(
      'Gallery page turn animates when reduceAnimations is false and jumps immediately when global reduceAnimations is enabled (noReaderAnime=false)',
      (tester) async {
        final root = await createTempRoot(tester, 'reduce_motion_gallery_');
        final pages = List<ComicPage>.generate(
          4,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/c48/rm_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await _initReaderConfigs(
            readerType: ReaderType.gallery,
            direction: ReaderDirection.topToBottom,
            controllerType: ReaderControllerType.threeArea,
            sliderPosition: ReaderSliderPosition.bottom,
            disableReaderAnime: false,
            reduceAnimations: false,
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
                id: 98431,
                cover: '',
                title: '全局减少动画测试',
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
              _galleryPage(tester) == 0.0 &&
              find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty &&
              _noLoadingIconsInReader(tester),
        );

        try {
          // Finish initial layout/route animations before choosing a point in
          // the actual next-page third (not a fixed screen coordinate).
          await tester.pumpAndSettle();
          final pageViewFinder = find.descendant(
            of: find.byType(ComicReaderScreen),
            matching: find.byType(PageView),
          );
          final controller = tester
              .widget<PageView>(pageViewFinder)
              .controller!;
          expect(controller.position.hasContentDimensions, isTrue);
          expect(controller.page, 0.0);
          expect(noReaderAnime, isFalse);
          expect(appearance.reduceAnimations, isFalse);
          expect(noAnimation(tester.element(pageViewFinder)), isFalse);
          final viewport = tester.getRect(pageViewFinder);
          final nextPagePoint = Offset(
            viewport.center.dx,
            viewport.top + viewport.height * 5 / 6,
          );

          Future<void> tapUntilTurnStarts(double initialPage) async {
            await tester.tapAt(nextPagePoint);
            await tester.pump();
            // Gesture recognition can defer a tap. Wait only for dispatch,
            // stopping at the FIRST scrolling frame or changed page; never
            // settle away the animation whose intermediate offset we test.
            for (var frame = 0; frame < 40; frame++) {
              if (controller.position.isScrollingNotifier.value ||
                  controller.page != initialPage) {
                return;
              }
              await tester.pump(const Duration(milliseconds: 10));
            }
            fail('Next-page tap did not start a turn within 400ms.');
          }

          await tapUntilTurnStarts(0.0);
          expect(controller.position.isScrollingNotifier.value, isTrue);
          expect(controller.page, lessThan(0.5));
          await tester.pump(const Duration(milliseconds: 100));
          final midPage = _galleryPage(tester)!;
          expect(midPage, greaterThan(0.0));
          expect(midPage, lessThan(1.0));
          await tester.pump(const Duration(milliseconds: 400));
          expect(controller.page, closeTo(1.0, 0.01));
          expect(controller.position.isScrollingNotifier.value, isFalse);
          expect(_pageIndicatorText(tester), '2/4');

          // Only global reduce motion changes: the same real control must
          // jump on dispatch, without an intermediate scrolling frame.
          await tester.runAsync(() => saveReduceAnimations(true));
          expect(noReaderAnime, isFalse);
          expect(appearance.reduceAnimations, isTrue);
          expect(noAnimation(tester.element(pageViewFinder)), isTrue);
          await tapUntilTurnStarts(1.0);
          expect(controller.page, closeTo(2.0, 0.01));
          expect(controller.position.isScrollingNotifier.value, isFalse);
          expect(_pageIndicatorText(tester), '3/4');
          await tester.pump(const Duration(milliseconds: 100));
          expect(controller.page, closeTo(2.0, 0.01));
          expect(controller.position.isScrollingNotifier.value, isFalse);
          expect(tester.takeException(), isNull);
        } finally {
          // Assertion failures must also dispose tickers and release the
          // reader before the shared storage teardown runs.
          await unmountAndFlush(tester);
        }
      },
    );
  });
}
