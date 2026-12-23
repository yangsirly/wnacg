import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:another_xlider/another_xlider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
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

const Key _kPrevChapterButtonKey = ValueKey<String>(
  'reader_bottom_prev_chapter',
);
const Key _kNextChapterButtonKey = ValueKey<String>(
  'reader_bottom_next_chapter',
);
const Key _kPageIndicatorKey = ValueKey<String>('reader_bottom_page_indicator');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_next_action_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initReaderConfigs({
    ReaderType readerType = ReaderType.webtoon,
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
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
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

  group('Reader bottom next-chapter action', () {
    testWidgets(
      'Single volume hides bottom next button & removes its placeholder, never exits by mistake, and preserves Back + end-of-reading 结束阅读',
      (tester) async {
        final root = await createTempRoot(tester, 'single_volume_');
        const comic = ComicSimple(
          id: 91001,
          cover: 'https://img4.wnimg2.cfd/data/na/single_cover.png',
          title: '单本漫画测试',
          favouriteId: 0,
        );
        final pages = List<ComicPage>.generate(
          3,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/na/single_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webtoon,
            controllerType: ReaderControllerType.controller,
            sliderPosition: ReaderSliderPosition.bottom,
          );
          for (var i = 0; i < pages.length; i++) {
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: _createTestPng(width: 8, height: 10, seed: i + 1),
              width: 8,
              height: 10,
            );
          }
        });

        await _pumpHostAndOpenReader(
          tester,
          readerBuilder: () => ComicReaderScreen(
            comic: comic,
            initRank: 0,
            loadResult: () async => ComicPagesResult(pages: pages),
          ),
        );

        await _waitForReaderReady(tester);

        // Bottom next-chapter icon must be completely hidden.
        expect(find.byKey(_kNextChapterButtonKey), findsNothing);
        expect(find.byIcon(Icons.skip_next_outlined), findsNothing);
        expect(find.byTooltip('下一章'), findsNothing);

        // Its placeholder/spacer must be removed so page indicator sits flush
        // against the bar's 6px right padding instead of leaving a ~52px gap.
        final indicatorRect = tester.getRect(find.byKey(_kPageIndicatorKey));
        final barRect = _bottomBarRect(tester);
        expect(barRect.right - indicatorRect.right, lessThanOrEqualTo(10.0));

        // Tapping near the bottom-right corner of the bottom bar never exits.
        await tester.tapAt(Offset(barRect.right - 12, barRect.center.dy));
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byType(ComicReaderScreen), findsOneWidget);
        expect(find.text('DETAIL_HOME'), findsNothing);

        // AppBar Back button still exits cleanly.
        await tester.tap(find.byType(BackButton));
        await _waitForPopToDetailHome(tester);

        // Reopen at the last page in Gallery mode and confirm end-of-reading
        // '结束阅读' is preserved and exits cleanly when tapped.
        await tester.runAsync(() async {
          await initReaderConfigs(
            readerType: ReaderType.gallery,
            direction: ReaderDirection.leftToRight,
            controllerType: ReaderControllerType.controller,
            sliderPosition: ReaderSliderPosition.bottom,
          );
        });
        await _pumpHostAndOpenReader(
          tester,
          readerBuilder: () => ComicReaderScreen(
            comic: comic,
            chapters: const <ComicSimple>[comic],
            chapterIndex: 0,
            initRank: pages.length - 1,
            loadResult: () async => ComicPagesResult(pages: pages),
          ),
        );
        await _waitForReaderReady(tester);

        expect(find.byKey(_kNextChapterButtonKey), findsNothing);
        expect(find.byIcon(Icons.skip_next_outlined), findsNothing);
        expect(find.text('结束阅读'), findsOneWidget);

        await tester.tap(find.text('结束阅读'));
        await _waitForPopToDetailHome(tester);
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'Last chapter of a series hides bottom next button & removes placeholder, never exits by mistake, and preserves 结束阅读 & Back',
      (tester) async {
        final root = await createTempRoot(tester, 'last_chapter_');
        const series = ComicSimple(
          id: 92000,
          cover: 'https://img4.wnimg2.cfd/data/na/series_cover.png',
          title: '合集测试',
          favouriteId: 0,
        );
        const ch1 = ComicSimple(
          id: 92001,
          cover: 'https://img4.wnimg2.cfd/data/na/ch1_cover.png',
          title: '第 1 话',
          favouriteId: 0,
        );
        const ch2 = ComicSimple(
          id: 92002,
          cover: 'https://img4.wnimg2.cfd/data/na/ch2_cover.png',
          title: '第 2 话（末章）',
          favouriteId: 0,
        );
        final pages = List<ComicPage>.generate(
          2,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/na/last_ch_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(
            readerType: ReaderType.webtoon,
            controllerType: ReaderControllerType.controller,
            sliderPosition: ReaderSliderPosition.bottom,
          );
          for (var i = 0; i < pages.length; i++) {
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: _createTestPng(width: 8, height: 10, seed: 20 + i),
              width: 8,
              height: 10,
            );
          }
        });

        await _pumpHostAndOpenReader(
          tester,
          readerBuilder: () => ComicReaderScreen(
            comic: ch2,
            series: series,
            chapters: const <ComicSimple>[ch1, ch2],
            chapterIndex: 1,
            initRank: 0,
            loadResult: () async => ComicPagesResult(pages: pages),
          ),
        );

        await _waitForReaderReady(tester);

        expect(find.text('第 2 话（末章）'), findsOneWidget);
        expect(find.byKey(_kNextChapterButtonKey), findsNothing);
        expect(find.byIcon(Icons.skip_next_outlined), findsNothing);
        expect(find.byTooltip('下一章'), findsNothing);

        // Verify right placeholder is removed.
        final indicatorRect = tester.getRect(find.byKey(_kPageIndicatorKey));
        final barRect = _bottomBarRect(tester);
        expect(barRect.right - indicatorRect.right, lessThanOrEqualTo(10.0));

        // Tapping right edge of bottom bar does not exit.
        await tester.tapAt(Offset(barRect.right - 10, barRect.center.dy));
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.byType(ComicReaderScreen), findsOneWidget);

        // End-of-chapter '结束阅读' button in WebToon footer is preserved & exits.
        // Scroll down past the pages to reveal the WebToon footer button.
        for (var i = 0; i < 16 && find.text('结束阅读').evaluate().isEmpty; i++) {
          await tester.drag(
            find.byType(ComicReaderScreen),
            const Offset(0, -400),
          );
          await tester.pump(const Duration(milliseconds: 50));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(find.text('结束阅读'), findsOneWidget);
        // Drag a bit more if needed so '结束阅读' sits clearly above the bottom bar.
        for (var i = 0; i < 4; i++) {
          final btnRect = tester.getRect(find.text('结束阅读'));
          if (btnRect.center.dy < barRect.top - 10) {
            break;
          }
          await tester.drag(
            find.byType(ComicReaderScreen),
            const Offset(0, -250),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.tap(find.text('结束阅读'));
        await _waitForPopToDetailHome(tester);
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'Chapter with next chapter shows clearly labeled 下一章 button, clicking switches to next chapter via pushReplacement, then hides on last chapter',
      (tester) async {
        final root = await createTempRoot(tester, 'has_next_chapter_');
        const series = ComicSimple(
          id: 93000,
          cover: 'https://img4.wnimg2.cfd/data/na/s3_cover.png',
          title: '多章连载',
          favouriteId: 0,
        );
        const ch1 = ComicSimple(
          id: 93001,
          cover: 'https://img4.wnimg2.cfd/data/na/s3_ch1_cover.png',
          title: '连载第 1 话',
          favouriteId: 0,
        );
        const ch2 = ComicSimple(
          id: 93002,
          cover: 'https://img4.wnimg2.cfd/data/na/s3_ch2_cover.png',
          title: '连载第 2 话',
          favouriteId: 0,
        );
        const ch1Pages = <ComicPage>[
          ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/na/s3_ch1_0.png',
          ),
          ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/na/s3_ch1_1.png',
          ),
          ComicPage(
            caption: '3.png',
            url: 'https://img4.wnimg2.cfd/data/na/s3_ch1_2.png',
          ),
        ];
        const ch2Pages = <ComicPage>[
          ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/na/s3_ch2_0.png',
          ),
          ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/na/s3_ch2_1.png',
          ),
        ];

        final requestedPaths = <String>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            requestedPaths.add(request.url.path);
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
          await initReaderConfigs(
            readerType: ReaderType.webtoon,
            controllerType: ReaderControllerType.controller,
            sliderPosition: ReaderSliderPosition.bottom,
          );
          for (var i = 0; i < ch1Pages.length; i++) {
            await _seedDiskCacheImage(
              url: ch1Pages[i].url,
              pngBytes: _createTestPng(width: 8, height: 10, seed: 40 + i),
              width: 8,
              height: 10,
            );
          }
          for (var i = 0; i < ch2Pages.length; i++) {
            await _seedDiskCacheImage(
              url: ch2Pages[i].url,
              pngBytes: _createTestPng(width: 8, height: 10, seed: 60 + i),
              width: 8,
              height: 10,
            );
          }
        });

        final semanticsHandle = tester.ensureSemantics();
        try {
          await _pumpHostAndOpenReader(
            tester,
            readerBuilder: () => ComicReaderScreen(
              comic: ch1,
              series: series,
              chapters: const <ComicSimple>[ch1, ch2],
              chapterIndex: 0,
              initRank: 0,
              loadResult: () async => const ComicPagesResult(pages: ch1Pages),
            ),
          );

          await _waitForReaderReady(tester);

          // Clearly labeled next-chapter button is visible in the bottom bar.
          final nextBtn = find.byKey(_kNextChapterButtonKey);
          expect(nextBtn, findsOneWidget);
          expect(
            find.descendant(
              of: nextBtn,
              matching: find.byIcon(Icons.skip_next_outlined),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(of: nextBtn, matching: find.text('下一章')),
            findsOneWidget,
          );
          expect(find.byTooltip('下一章'), findsOneWidget);
          final nextSemantics = tester.getSemantics(nextBtn);
          final semanticsData = nextSemantics.getSemanticsData();
          expect(semanticsData.label, equals('下一章'));
          expect(semanticsData.flagsCollection.isButton, isTrue);
          expect(semanticsData.hasAction(SemanticsAction.tap), isTrue);

          // Measure slider width while next-chapter button is shown.
          final sliderWidthWithNext = tester
              .getSize(find.byType(FlutterSlider))
              .width;

          // Tapping fullscreen hides the bottom bar including next-chapter button.
          await tester.tap(find.byIcon(Icons.fullscreen));
          await _pumpUntil(
            tester,
            () => find.byKey(_kNextChapterButtonKey).evaluate().isEmpty,
          );
          await tester.tap(find.byIcon(Icons.fullscreen_exit));
          await _pumpUntil(
            tester,
            () => find.byKey(_kNextChapterButtonKey).evaluate().isNotEmpty,
          );

          // Tap bottom next-chapter button -> navigates to ch2 without exiting.
          await tester.tap(nextBtn);
          await _pumpUntil(
            tester,
            () =>
                find.text(ch2.title).evaluate().isNotEmpty &&
                find.text(ch1.title).evaluate().isEmpty &&
                find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty &&
                _noLoadingIconsInReader(tester),
          );

          expect(requestedPaths, contains('/photos-item-aid-${ch2.id}.html'));
          expect(find.text(ch1.title), findsNothing);
          expect(find.text(ch2.title), findsOneWidget);
          expect(find.text('DETAIL_HOME'), findsNothing);
          expect(_pageIndicatorText(tester), equals('1/2'));

          // On ch2 (the last chapter), bottom next-chapter button is hidden while
          // previous-chapter button is shown, keeping a clean slider width.
          expect(find.byKey(_kNextChapterButtonKey), findsNothing);
          expect(find.byIcon(Icons.skip_next_outlined), findsNothing);
          expect(find.byTooltip('下一章'), findsNothing);
          expect(find.byKey(_kPrevChapterButtonKey), findsOneWidget);
          expect(find.byTooltip('上一章'), findsOneWidget);

          final sliderWidthOnLastChapter = tester
              .getSize(find.byType(FlutterSlider))
              .width;
          expect(
            (sliderWidthOnLastChapter - sliderWidthWithNext).abs(),
            lessThanOrEqualTo(8.0),
          );

          // AppBar Back pops directly to DETAIL_HOME (pushReplacement worked).
          await tester.tap(find.byType(BackButton));
          await _waitForPopToDetailHome(tester);
          expect(tester.takeException(), isNull);
        } finally {
          semanticsHandle.dispose();
        }

        await unmountAndFlush(tester);
      },
    );

    for (final useMaterial3 in <bool>[false, true]) {
      testWidgets(
        'Narrow screen (320px + 1.6x text scale + 120 pages, M3=$useMaterial3) renders next-chapter button cleanly without overflow and expands slider on last chapter',
        (tester) async {
          final root = await createTempRoot(
            tester,
            'narrow_m3_${useMaterial3}_',
          );
          tester.view.physicalSize = const Size(320, 568);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          const ch1 = ComicSimple(
            id: 94001,
            cover: 'https://img4.wnimg2.cfd/data/na/n_ch1_c.png',
            title: '狭屏第 1 话',
            favouriteId: 0,
          );
          const ch2 = ComicSimple(
            id: 94002,
            cover: 'https://img4.wnimg2.cfd/data/na/n_ch2_c.png',
            title: '狭屏第 2 话',
            favouriteId: 0,
          );
          final ch1Pages = List<ComicPage>.generate(
            120,
            (i) => ComicPage(
              caption: '${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/na/narrow1_$i.png',
            ),
          );
          final ch2Pages = List<ComicPage>.generate(
            120,
            (i) => ComicPage(
              caption: '${i + 1}.png',
              url: 'https://img4.wnimg2.cfd/data/na/narrow2_$i.png',
            ),
          );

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
            await initReaderConfigs(
              readerType: ReaderType.webToonFreeZoom,
              controllerType: ReaderControllerType.controller,
              sliderPosition: ReaderSliderPosition.bottom,
            );
            for (var i = 0; i < 4; i++) {
              await _seedDiskCacheImage(
                url: ch1Pages[i].url,
                pngBytes: _createTestPng(width: 8, height: 12, seed: 80 + i),
                width: 8,
                height: 12,
              );
              await _seedDiskCacheImage(
                url: ch2Pages[i].url,
                pngBytes: _createTestPng(width: 8, height: 12, seed: 90 + i),
                width: 8,
                height: 12,
              );
            }
          });

          await _pumpHostAndOpenReader(
            tester,
            theme: ThemeData.dark(
              useMaterial3: useMaterial3,
            ).copyWith(platform: TargetPlatform.android),
            textScale: 1.6,
            readerBuilder: () => ComicReaderScreen(
              comic: ch1,
              chapters: const <ComicSimple>[ch1, ch2],
              chapterIndex: 0,
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: ch1Pages),
            ),
          );

          await _pumpUntil(
            tester,
            () =>
                find.byType(FlutterSlider).evaluate().isNotEmpty &&
                find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty &&
                find.byKey(_kNextChapterButtonKey).evaluate().isNotEmpty,
          );

          expect(tester.takeException(), isNull);
          expect(_pageIndicatorText(tester), equals('1/120'));

          final nextSize = tester.getSize(find.byKey(_kNextChapterButtonKey));
          expect(nextSize.width, greaterThanOrEqualTo(48.0));
          expect(nextSize.width, lessThanOrEqualTo(56.0));
          expect(nextSize.height, lessThanOrEqualTo(45.0));

          final sliderWidthWithNext = tester
              .getSize(find.byType(FlutterSlider))
              .width;
          expect(sliderWidthWithNext, greaterThanOrEqualTo(110.0));

          // Tap next chapter on narrow screen -> switches to ch2 cleanly.
          await tester.tap(find.byKey(_kNextChapterButtonKey));
          await _pumpUntil(
            tester,
            () =>
                find.text(ch2.title).evaluate().isNotEmpty &&
                find.text(ch1.title).evaluate().isEmpty &&
                find.byType(FlutterSlider).evaluate().isNotEmpty &&
                find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty,
          );

          expect(tester.takeException(), isNull);
          expect(find.byKey(_kNextChapterButtonKey), findsNothing);
          expect(find.byIcon(Icons.skip_next_outlined), findsNothing);
          expect(find.byKey(_kPrevChapterButtonKey), findsOneWidget);

          final sliderWidthLastChapter = tester
              .getSize(find.byType(FlutterSlider))
              .width;
          expect(sliderWidthLastChapter, greaterThanOrEqualTo(110.0));
          expect(
            (sliderWidthLastChapter - sliderWidthWithNext).abs(),
            lessThanOrEqualTo(8.0),
          );

          await unmountAndFlush(tester);
        },
      );
    }
  });
}

Future<void> _pumpHostAndOpenReader(
  WidgetTester tester, {
  required Widget Function() readerBuilder,
  ThemeData? theme,
  double textScale = 1.0,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme:
          theme ?? ThemeData.dark().copyWith(platform: TargetPlatform.android),
      navigatorObservers: <NavigatorObserver>[routeObserver],
      builder: (context, child) {
        if (textScale == 1.0) return child!;
        return MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        );
      },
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

Future<void> _waitForReaderReady(WidgetTester tester) async {
  await _pumpUntil(
    tester,
    () =>
        find.byType(FlutterSlider).evaluate().isNotEmpty &&
        find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty &&
        _noLoadingIconsInReader(tester),
  );
}

Future<void> _waitForPopToDetailHome(WidgetTester tester) async {
  await _pumpUntil(
    tester,
    () =>
        find.text('DETAIL_HOME').evaluate().isNotEmpty &&
        find.byType(ComicReaderScreen).evaluate().isEmpty,
  );
  expect(find.text('DETAIL_HOME'), findsOneWidget);
  expect(find.byType(ComicReaderScreen), findsNothing);
}

Rect _bottomBarRect(WidgetTester tester) {
  final rowFinder = find.ancestor(
    of: find.byKey(_kPageIndicatorKey),
    matching: find.byType(Row),
  );
  final containerFinder = find.ancestor(
    of: rowFinder.first,
    matching: find.byType(Container),
  );
  return tester.getRect(containerFinder.first);
}

String _pageIndicatorText(WidgetTester tester) {
  final text = tester.widget<Text>(find.byKey(_kPageIndicatorKey));
  return text.data ?? '';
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
  fail('Timed out waiting for condition in reader_next_chapter_action_test.');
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
