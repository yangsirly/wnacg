import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/history.dart' as history;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/basic/translation_visibility.dart';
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
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/comic_detail_overview.dart';
import 'package:wnacg/screens/components/comic_detail_selectable_title.dart';
import 'package:wnacg/screens/components/comic_pager.dart' show comicPagerLoadMoreKey;
import 'package:wnacg/screens/components/detail_preview.dart';
import 'package:wnacg/screens/download_info_screen.dart';

const String _testHost = 'https://mirror.example.test';

final List<int> _tinyPngBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final rawHttpRequests = <String>[];
  final siteRequests = <Uri>[];
  HttpOverrides? previousHttpOverrides;
  late Zone testZone;

  Future<T> runRealAsync<T>(
    WidgetTester tester,
    Future<T> Function() action,
  ) async {
    var done = false;
    T? result;
    Object? error;
    StackTrace? stackTrace;
    testZone.run(() {
      Future<T>.sync(action).then(
        (v) {
          result = v;
          done = true;
        },
        onError: (Object e, StackTrace st) {
          error = e;
          stackTrace = st;
          done = true;
        },
      );
    });
    final sw = Stopwatch()..start();
    while (!done) {
      if (sw.elapsed > const Duration(seconds: 15)) {
        throw TimeoutException('runRealAsync timed out');
      }
      await tester.pump();
      if (done) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      if (done) break;
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace ?? StackTrace.current);
    }
    return result as T;
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate,
  ) async {
    final sw = Stopwatch()..start();
    while (!predicate()) {
      if (sw.elapsed > const Duration(seconds: 10)) {
        throw TimeoutException('pumpUntil timed out');
      }
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Finder detailScrollable() => find
      .descendant(
        of: find.descendant(
          of: find.byType(ComicInfoScreen),
          matching: find.byType(CustomScrollView),
        ),
        matching: find.byType(Scrollable),
      )
      .first;

  Future<void> scrollDetailHeaderIntoClearView(
    WidgetTester tester,
    Finder header, {
    double delta = 120,
  }) async {
    final scrollable = detailScrollable();
    await tester.scrollUntilVisible(header, delta, scrollable: scrollable);
    await tester.pump();
    final viewport = tester.getRect(scrollable);
    final rect = tester.getRect(header);
    if (rect.bottom > viewport.bottom - 120) {
      final position = tester.state<ScrollableState>(scrollable).position;
      position.jumpTo(
        (position.pixels + 180).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      await tester.pump();
    }
  }

  Future<void> unmountAndFlush(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 6; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  Future<void> initConfigs() async {
    await methods.saveProperty(k: 'host', v: _testHost);
    await methods.saveProperty(k: 'readerType', v: ReaderType.webtoon.toString());
    await initHost();
    await initPagerControllerMode();
    await initPagerViewMode();
    await initPagerColumnCount();
    await initShowViewedMark();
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
  }

  setUp(() {
    testZone = Zone.current;
    rawHttpRequests.clear();
    siteRequests.clear();
    resetComicTranslationStatusMemoryCache();
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectAllHttpOverrides((m, u) {
      rawHttpRequests.add('$m $u');
    });
    site.setSiteHttpClient(
      MockClient((request) async {
        siteRequests.add(request.url);
        throw const SocketException('Offline test');
      }),
    );
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () => throw const SocketException('Offline image'),
    );
    resetContentConvertForTest();
  });

  tearDown(() async {
    downloads_backend.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    resetComicTranslationStatusMemoryCache();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  testWidgets(
    'passive detail is read-only; preview, cover and uploader open exact native routes',
    (tester) async {
      await runRealAsync(tester, () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_frontend_detail_');
        tempDirs.add(dir);
        await initStorage(root: dir.path);
        await methods.saveProperty(k: 'pager_view_mode', v: '${PagerViewMode.titleAndCover}');
        await initConfigs();
      });
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const aid = 71100;
      const detailPath = '/photos-index-aid-$aid.html';
      const readerPath = '/photos-item-aid-$aid.html';
      const uploaderPath = '/albums-user-uid-42.html';
      const uploaderNext = '/albums-user-uid-42-cursor-818181.html';
      const firstUploaderTitle = '上传者作品夹具';
      const secondUploaderTitle = '上传者作品第二页夹具';
      const order = [4, 1, 5, 2, 3, 6];
      site.setSiteHttpClient(MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.origin, _testHost);
        if (request.url.path == uploaderPath || request.url.path == uploaderNext) {
          expect(
            request.headers.keys.map((key) => key.toLowerCase()),
            isNot(contains('cookie')),
          );
        }
        siteRequests.add(request.url);
        return switch (request.url.path) {
          detailPath => _utf8Html(_frontendPreviewDetailHtml(aid, order)),
          readerPath => _utf8Html(_pagesHtml(aid, order.length)),
          uploaderPath => _utf8Html(_frontendUploaderListHtml(
            id: 71110, title: firstUploaderTitle, page: 1, nextPath: uploaderNext,
          )),
          uploaderNext => _utf8Html(_frontendUploaderListHtml(
            id: 71111, title: secondUploaderTitle, page: 2,
          )),
          _ => throw StateError('Unexpected fixture path: ${request.url.path}'),
        };
      }));
      await tester.pumpWidget(MaterialApp(
        navigatorObservers: [routeObserver],
        home: const ComicInfoScreen(ComicSimple(
          id: aid,
          cover: 'https://img5.wnimg2.cfd/data/$aid/cover.webp',
          title: '前端阅读入口夹具',
          favouriteId: 0,
        )),
      ));
      await pumpUntil(
        tester,
        () => find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
      );
      final overview = find.byType(ComicDetailOverview);
      final title = find.byType(ComicDetailSelectableTitle);
      final pageMeta = find.descendant(
        of: overview,
        matching: find.textContaining(RegExp(r'6\s*[Pp页頁]')),
      );
      final tag = find.text('预览位置测试');
      final grid = find.byKey(detailPreviewGridKey);
      expect(pageMeta, findsOneWidget);
      expect(find.textContaining(RegExp(r'6\s*[Pp页頁]')), findsOneWidget);
      expect(
        tester.getRect(pageMeta).top,
        greaterThanOrEqualTo(tester.getRect(title).bottom),
      );
      expect(tag, findsOneWidget);
      expect(grid, findsOneWidget);
      expect(
        tester.getRect(tag).top,
        greaterThanOrEqualTo(tester.getRect(overview).bottom - 1),
      );
      expect(
        tester.getRect(tag).bottom,
        lessThanOrEqualTo(tester.getRect(grid).top),
      );
      await tester.scrollUntilVisible(
        grid,
        110,
        scrollable: detailScrollable(),
      );
      final tiles = order.map((page) => find.byKey(
        ValueKey<String>('DETAIL_PREVIEW_TILE_${aid * 10 + page}'),
      )).toList();
      final rects = tiles.map(tester.getRect).toList();
      for (final rowStart in [0, 3]) {
        for (var index = rowStart + 1; index < rowStart + 3; index++) {
          expect(rects[index].top, closeTo(rects[rowStart].top, 1));
          expect(rects[index].left, greaterThan(rects[index - 1].right));
        }
      }
      expect(rects[3].top, greaterThanOrEqualTo(rects[0].bottom));
      expect(find.descendant(of: grid, matching: find.byType(Scrollable)), findsNothing);
      expect(find.byKey(const Key('COMIC_INFO_PREVIEW_BUTTON')), findsNothing);
      expect(await runRealAsync(tester, () => history.hasViewLog(aid)), isFalse);
      expect(siteRequests.map((uri) => uri.path), [detailPath]);

      // First tile represents real page four. Tap away from the thumbnail retry icon.
      await tester.ensureVisible(tiles.first);
      await tester.tapAt(tester.getTopLeft(tiles.first) + const Offset(14, 14));
      final reader = find.byType(ComicReaderScreen);
      await pumpUntil(tester, () => reader.evaluate().isNotEmpty);
      expect(tester.widget<ComicReaderScreen>(reader).initRank, 3);
      expect(siteRequests.map((uri) => uri.path), [detailPath, readerPath]);
      Navigator.of(tester.element(reader)).pop();
      await pumpUntil(tester, () => reader.evaluate().isEmpty);
      await tester.pumpAndSettle();

      await runRealAsync(tester, () => methods.updateViewLog(aid, 2));
      final cover = find.byKey(comicInfoCoverTapKey).hitTestable();
      // Scroll back to the cover if viewing preview rows moved it out of view.
      await tester.scrollUntilVisible(
        cover,
        -110,
        scrollable: detailScrollable(),
      );
      await tester.pumpAndSettle();
      expect(cover, findsOneWidget);
      final requestsBeforeCover = siteRequests.length;
      await tester.tapAt(tester.getTopLeft(cover) + const Offset(14, 14));
      await pumpUntil(tester, () => reader.evaluate().isNotEmpty);
      expect(tester.widget<ComicReaderScreen>(reader).initRank, 0);
      final coverRequests = siteRequests.skip(requestsBeforeCover).map((uri) => uri.path);
      expect(coverRequests.length, lessThanOrEqualTo(1));
      expect(coverRequests.every((path) => path == readerPath), isTrue);
      Navigator.of(tester.element(reader)).pop();
      await pumpUntil(tester, () => reader.evaluate().isEmpty);
      await tester.pumpAndSettle();

      final uploader = find.byKey(comicInfoUploaderLinkKey).hitTestable();
      await tester.scrollUntilVisible(
        uploader,
        100,
        scrollable: detailScrollable(),
      );
      await tester.pumpAndSettle();
      expect(uploader, findsOneWidget);
      await tester.tap(uploader);
      final browser = find.byType(BrowserScreen);
      await pumpUntil(tester, () => browser.evaluate().isNotEmpty);
      final uploaderScreen = tester.widget<BrowserScreen>(browser);
      expect(uploaderScreen.uploader?.listPath, uploaderPath);
      expect(uploaderScreen.uploaderOrigin, _testHost);
      // Title-and-cover layout appends a newline for its two-line card.
      final firstTitle = find.descendant(of: browser, matching: find.text('$firstUploaderTitle\n'));
      final secondTitle = find.descendant(of: browser, matching: find.text('$secondUploaderTitle\n'));
      await pumpUntil(tester, () => firstTitle.evaluate().isNotEmpty);
      expect(firstTitle, findsOneWidget);
      expect(siteRequests.map((uri) => uri.path).last, uploaderPath);

      final loadMore = find.byKey(comicPagerLoadMoreKey).hitTestable();
      await pumpUntil(tester, () => loadMore.evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 500));
      expect(secondTitle, findsNothing);
      final uploaderRequests = siteRequests.map((uri) => uri.path).where(
        (path) => path == uploaderPath || path == uploaderNext,
      );
      expect(uploaderRequests, [uploaderPath]);
      await tester.tap(loadMore);
      await pumpUntil(tester, () => secondTitle.evaluate().isNotEmpty);
      expect(secondTitle, findsOneWidget);
      expect(find.byKey(comicPagerLoadMoreKey), findsNothing);
      expect(uploaderRequests, [uploaderPath, uploaderNext]);
      expect(siteRequests.where((uri) => uri.path == detailPath), hasLength(1));
      expect(rawHttpRequests, isEmpty);
      expect(tester.takeException(), isNull);
      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'ComicInfoScreen standalone: first-time "开始阅读" -> resume "继续第N页" + "从头阅读" with stable keys',
    (tester) async {
      final root = await runRealAsync(
        tester,
        () async {
          final dir = await Directory.systemTemp.createTemp('wnacg_ux_st_');
          tempDirs.add(dir);
          await initStorage(root: dir.path);
          await initConfigs();
          return dir;
        },
      );
      expect(root.existsSync(), isTrue);

      const aid = 71001;
      site.setSiteHttpClient(
        MockClient((request) async {
          siteRequests.add(request.url);
          if (request.url.path == '/photos-index-aid-$aid.html') {
            return _utf8Html(_detailHtml(labels: const ['分類：同人誌／漢化']));
          }
          if (request.url.path == '/photos-item-aid-$aid.html') {
            return _utf8Html(_pagesHtml(aid, 5));
          }
          throw SocketException('Unexpected: ${request.url}');
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const ComicInfoScreen(
            ComicSimple(
              id: aid,
              cover: 'https://t4.wnimg2.cfd/data/t/71/01/cover.webp',
              title: '[Author] Standalone',
              favouriteId: 0,
            ),
          ),
        ),
      );
      await pumpUntil(
        tester,
        () => find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
      );

      // First-time visit: single primary CTA "开始阅读", no CONTINUE_READ_BUTTON.
      expect(find.text('开始阅读'), findsOneWidget);
      expect(find.byKey(comicInfoDirectoryButtonKey), findsNothing);
      expect(find.byKey(const Key('CONTINUE_READ_BUTTON')), findsNothing);
      expect(find.text('从头阅读'), findsNothing);

      // Open reader, simulate reading to page index 3 (第 4 页), then pop back.
      await tester.tap(find.byKey(const Key('READ_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
      );
      expect(
        tester.widget<ComicReaderScreen>(find.byType(ComicReaderScreen)).initRank,
        0,
      );
      await runRealAsync(tester, () => methods.updateViewLog(aid, 3));
      Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
      await pumpUntil(
        tester,
        () =>
            find.byType(ComicReaderScreen).evaluate().isEmpty &&
            find.text('继续第 4 页').evaluate().isNotEmpty,
      );

      // Now primary CTA is "继续第 4 页" (CONTINUE_READ_BUTTON) + secondary "从头阅读" (READ_BUTTON).
      expect(find.byKey(const Key('CONTINUE_READ_BUTTON')), findsOneWidget);
      expect(find.text('从头阅读'), findsOneWidget);
      expect(find.byKey(const Key('READ_BUTTON')), findsOneWidget);
      // Returning from reader issued zero extra detail GETs.
      expect(
        siteRequests.where((u) => u.path == '/photos-index-aid-$aid.html').length,
        1,
      );

      // Tapping primary CTA resumes at initRank 3 and keeps translationAvailable=false.
      await tester.tap(find.text('继续第 4 页'));
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
      );
      final resumed = tester.widget<ComicReaderScreen>(
        find.byType(ComicReaderScreen),
      );
      expect(resumed.initRank, 3);
      expect(resumed.translationAvailable, isFalse);

      // Pop back and tap secondary "从头阅读" -> opens at initRank 0.
      Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isEmpty,
      );
      await tester.tap(find.byKey(const Key('READ_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
      );
      expect(
        tester.widget<ComicReaderScreen>(find.byType(ComicReaderScreen)).initRank,
        0,
      );

      await unmountAndFlush(tester);
      expect(rawHttpRequests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ComicInfoScreen series: resumes latest chapter & page, marks chapter list, supports "从头阅读", fits 320px narrow screen',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await runRealAsync(tester, () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_ux_ser_');
        tempDirs.add(dir);
        await initStorage(root: dir.path);
        await initConfigs();
      });

      const seriesId = 72000;
      const ch1Id = 72001;
      const ch2Id = 72002;
      const ch3Id = 72003;

      site.setSiteHttpClient(
        MockClient((request) async {
          siteRequests.add(request.url);
          if (request.url.path == '/photos-index-aid-$seriesId.html') {
            return _utf8Html(_seriesDetailHtml(
              seriesId: seriesId,
              labels: const ['分類：同人誌／漢化／合集'],
              chapters: const [
                (id: ch1Id, title: '第 1 话'),
                (id: ch2Id, title: '第 2 话'),
                (id: ch3Id, title: '第 3 话 [生肉]'),
              ],
            ));
          }
          if (request.url.path == '/photos-index-aid-$ch1Id.html') {
            return _utf8Html(_detailHtml(labels: const ['頁數：4P']));
          }
          if (request.url.path == '/photos-item-aid-$ch1Id.html') {
            return _utf8Html(_pagesHtml(ch1Id, 4));
          }
          if (request.url.path == '/photos-item-aid-$ch2Id.html') {
            return _utf8Html(_pagesHtml(ch2Id, 6));
          }
          if (request.url.path == '/photos-item-aid-$ch3Id.html') {
            return _utf8Html(_pagesHtml(ch3Id, 4));
          }
          throw SocketException('Unexpected: ${request.url}');
        }),
      );

      // Seed progress: chapter 1 read earlier (page 2), chapter 2 read most recently (page 4 -> 第 5 页).
      await runRealAsync(tester, () async {
        await methods.saveChapterProgress(ch1Id, 2);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await methods.saveChapterProgress(ch2Id, 4);
      });

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(1.5),
            disableAnimations: true,
          ),
          child: MaterialApp(
            navigatorObservers: [routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: seriesId,
                cover: 'https://t4.wnimg2.cfd/data/t/72/00/cover.webp',
                title: '连载合集测试',
                favouriteId: 0,
              ),
            ),
          ),
        ),
      );

      await pumpUntil(
        tester,
        () => find.text('继续第 2 章 · 第 5 页').evaluate().isNotEmpty,
      );

      // Primary CTA resumes Chapter 2 page 5; secondary "从头阅读" exists; zero overflow at 320px/1.5x.
      expect(find.byKey(const Key('CONTINUE_READ_BUTTON')), findsOneWidget);
      expect(find.byKey(const Key('READ_BUTTON')), findsOneWidget);
      expect(find.text('从头阅读'), findsOneWidget);
      // The floating compact directory stays beside the other left action and
      // jumps to the existing chapter section on a narrow, enlarged layout.
      final directory = find.byKey(comicInfoDirectoryButtonKey);
      expect(directory, findsOneWidget);
      expect(directory.hitTestable(), findsOneWidget);
      expect(find.byTooltip('目录'), findsOneWidget);
      expect(
        find.descendant(
          of: directory,
          matching: find.byIcon(Icons.format_list_bulleted),
        ),
        findsOneWidget,
      );
      final favorite = find.byKey(const Key('FAVOURITE_BUTTON'));
      final continueButton = find.byKey(const Key('CONTINUE_READ_BUTTON'));
      expect(
        tester.getRect(directory).bottom,
        closeTo(tester.getRect(continueButton).bottom, 1),
      );
      expect(
        tester.getRect(directory).left,
        greaterThan(tester.getRect(favorite).right),
      );
      expect(
        tester.getRect(directory).right,
        lessThan(tester.getRect(continueButton).left),
      );
      expect(tester.getRect(directory).bottom, lessThan(630));
      final chapterHeader = find.text('章节 (3)');
      await tester.tap(directory);
      await tester.pumpAndSettle();
      final viewport = tester.getRect(detailScrollable());
      expect(
        tester.getRect(chapterHeader).top,
        lessThan(viewport.top + viewport.height * 0.35),
      );
      expect(chapterHeader.hitTestable(), findsOneWidget);
      expect(find.text('第 1 话'), findsOneWidget);
      expect(find.text('第 2 话'), findsOneWidget);
      await tester.tap(chapterHeader);
      await tester.pumpAndSettle();
      await scrollDetailHeaderIntoClearView(tester, chapterHeader);
      expect(chapterHeader, findsOneWidget);
      expect(find.text('上次读到：第 2 章 · 第 5 页'), findsOneWidget);
      expect(find.byType(ListTile), findsNothing);
      expect(find.text('上次 · 第5页'), findsNothing);
      expect(find.text('已读 · 第3页'), findsNothing);

      // Explicitly expand via header before verifying lazy chapter progress badges.
      await tester.tap(chapterHeader);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('上次 · 第5页'),
        120,
        scrollable: detailScrollable(),
      );
      await tester.pump();
      expect(find.text('上次 · 第5页'), findsOneWidget);
      expect(find.text('已读 · 第3页'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Tap primary CTA -> opens Chapter 2 (index 1) at initRank 4, inherits series 漢化.
      await tester.tap(find.text('继续第 2 章 · 第 5 页'));
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
      );
      final resumed = tester.widget<ComicReaderScreen>(
        find.byType(ComicReaderScreen),
      );
      expect(resumed.comic.id, ch2Id);
      expect(resumed.chapterIndex, 1);
      expect(resumed.initRank, 4);
      expect(resumed.translationAvailable, isFalse);

      // Update Chapter 3 progress, pop back -> CTA updates to Chapter 3 without extra detail GET.
      await runRealAsync(tester, () => methods.saveChapterProgress(ch3Id, 0));
      Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
      await pumpUntil(
        tester,
        () =>
            find.byType(ComicReaderScreen).evaluate().isEmpty &&
            find.text('继续第 3 章').evaluate().isNotEmpty,
      );
      expect(
        siteRequests.where((u) => u.path == '/photos-index-aid-$seriesId.html').length,
        1,
      );

      // Tap secondary "从头阅读" -> opens Chapter 1 (index 0) at initRank 0.
      await tester.tap(find.byKey(const Key('READ_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
      );
      final restarted = tester.widget<ComicReaderScreen>(
        find.byType(ComicReaderScreen),
      );
      expect(restarted.comic.id, ch1Id);
      expect(restarted.chapterIndex, 0);
      expect(restarted.initRank, 0);

      // Chapter 2's saved progress in view_log was NOT lost.
      expect(await runRealAsync(tester, () => methods.loadViewLog(ch2Id)), 4);

      await unmountAndFlush(tester);
      expect(rawHttpRequests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ComicInfoScreen directory reveals an offscreen long-content chapter header',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await runRealAsync(tester, () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_ux_ser_dir_');
        tempDirs.add(dir);
        await initStorage(root: dir.path);
        await initConfigs();
      });

      const seriesId = 72600;
      final chapters = List<({int id, String title})>.generate(
        12,
        (index) => (
          id: seriesId + index + 1,
          title: '第 ${index + 1} 话',
        ),
      );
      final firstChapterId = chapters.first.id;
      final longDescription = List<String>.filled(
        240,
        '目录前置内容：用于验证长简介下的目录定位。',
      ).join(' ');
      final seriesPath = '/photos-index-aid-$seriesId.html';
      final firstChapterPath = '/photos-index-aid-$firstChapterId.html';

      site.setSiteHttpClient(
        MockClient((request) async {
          siteRequests.add(request.url);
          if (request.url.path == seriesPath) {
            return _utf8Html(
              _seriesDetailHtml(
                seriesId: seriesId,
                labels: const ['分類：合集'],
                chapters: chapters,
                description: '簡介：$longDescription',
              ),
            );
          }
          if (request.url.path == firstChapterPath) {
            return _utf8Html(_detailHtml(labels: const ['頁數：1P']));
          }
          throw SocketException('Unexpected: ${request.url}');
        }),
      );

      for (final disableAnimations in <bool>[false, true]) {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: const Size(320, 640),
              disableAnimations: disableAnimations,
            ),
            child: MaterialApp(
              navigatorObservers: [routeObserver],
              home: const ComicInfoScreen(
                ComicSimple(
                  id: seriesId,
                  cover: 'https://t4.wnimg2.cfd/data/t/72/60/cover.webp',
                  title: '长简介目录定位测试',
                  favouriteId: 0,
                ),
              ),
            ),
          ),
        );

        final directory = find.byKey(comicInfoDirectoryButtonKey);
        final description = find.textContaining('目录前置内容');
        await pumpUntil(
          tester,
          () =>
              directory.evaluate().isNotEmpty &&
              description.evaluate().isNotEmpty,
        );
        final scrollable = detailScrollable();
        final initialViewport = tester.getRect(scrollable);
        final chapterHeader = find.text('章节 (12)');
        final chapterHeaderIncludingOffstage = find.text(
          '章节 (12)',
          skipOffstage: false,
        );
        expect(description, findsOneWidget);
        // SliverToBoxAdapter is mounted by Viewport but excluded from default
        // onstage finders while it lies beyond the visible viewport.
        expect(chapterHeaderIncludingOffstage, findsOneWidget);
        expect(chapterHeader, findsNothing);
        expect(chapterHeader.hitTestable(), findsNothing);
        expect(
          tester.getRect(description).bottom,
          greaterThan(initialViewport.bottom),
        );

        await tester.tap(directory);
        await tester.pumpAndSettle();
        final visibleViewport = tester.getRect(scrollable);
        final headerRect = tester.getRect(chapterHeader);
        expect(chapterHeader.hitTestable(), findsOneWidget);
        expect(
          headerRect.top,
          greaterThanOrEqualTo(visibleViewport.top - 1),
        );
        expect(
          headerRect.top,
          lessThan(visibleViewport.top + visibleViewport.height * 0.35),
        );
        expect(find.text('第 1 话').hitTestable(), findsOneWidget);
        expect(find.text('第 12 话').hitTestable(), findsNothing);
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      }
    },
  );

  testWidgets(
    'ComicInfoScreen series: tags above first-chapter preview, header metadata, collapsed toggle, and thumbnail entry',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await runRealAsync(tester, () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_ux_ser_prev_');
        tempDirs.add(dir);
        await initStorage(root: dir.path);
        await initConfigs();
      });

      const seriesId = 72500;
      const ch1Id = 72501;
      const ch2Id = 72502;
      const ch3Id = 72503;
      const ch1Order = <int>[4, 1, 5, 2, 3, 6];
      const seriesPath = '/photos-index-aid-$seriesId.html';
      const ch1DetailPath = '/photos-index-aid-$ch1Id.html';
      const ch1PagesPath = '/photos-item-aid-$ch1Id.html';

      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.origin, _testHost);
          siteRequests.add(request.url);
          return switch (request.url.path) {
            seriesPath => _utf8Html(
              _seriesDetailHtml(
                seriesId: seriesId,
                labels: const <String>['分類：同人誌／漢化／合集', '章節：3 話'],
                tags: const <String>['连载标签测试'],
                chapters: const <({int id, String title})>[
                  (id: ch1Id, title: '第 1 话'),
                  (id: ch2Id, title: '第 2 话'),
                  (id: ch3Id, title: '第 3 话 [生肉]'),
                ],
              ),
            ),
            ch1DetailPath => _utf8Html(
              _frontendPreviewDetailHtml(ch1Id, ch1Order),
            ),
            ch1PagesPath => _utf8Html(_pagesHtml(ch1Id, ch1Order.length)),
            _ => throw StateError('Unexpected path: ${request.url.path}'),
          };
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: const ComicInfoScreen(
            ComicSimple(
              id: seriesId,
              cover: 'https://img5.wnimg2.cfd/data/$seriesId/cover.webp',
              title: '连载首章预览测试',
              favouriteId: 0,
            ),
          ),
        ),
      );

      final firstTile = find.byKey(
        ValueKey<String>('DETAIL_PREVIEW_TILE_${ch1Id * 10 + 4}'),
      );
      await pumpUntil(
        tester,
        () =>
            find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty &&
            find.byKey(detailPreviewGridKey).evaluate().isNotEmpty &&
            firstTile.evaluate().isNotEmpty,
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));

      // Passive mount issues exactly one series detail + one first-child preview
      // metadata fetch, never touches other chapters or writes history.
      expect(
        siteRequests.map((uri) => uri.path),
        <String>[seriesPath, ch1DetailPath],
      );
      expect(
        await runRealAsync(tester, () => history.hasViewLog(seriesId)),
        isFalse,
      );
      expect(
        await runRealAsync(tester, () => history.hasViewLog(ch1Id)),
        isFalse,
      );

      // Header metadata sits under title inside overview without duplication.
      final overview = find.byType(ComicDetailOverview);
      final title = find.byType(ComicDetailSelectableTitle);
      final categoryMeta = find.descendant(
        of: overview,
        matching: find.textContaining('同人誌'),
      );
      final chapterMeta = find.descendant(
        of: overview,
        matching: find.textContaining(RegExp(r'3\s*[話话章]')),
      );
      expect(categoryMeta, findsOneWidget);
      expect(chapterMeta, findsOneWidget);
      expect(find.textContaining('同人誌'), findsOneWidget);
      expect(
        tester.getRect(categoryMeta).top,
        greaterThanOrEqualTo(tester.getRect(title).bottom),
      );
      expect(
        tester.getRect(chapterMeta).top,
        greaterThanOrEqualTo(tester.getRect(title).bottom),
      );

      // Ordinary tags render directly above the first-chapter preview grid.
      final tag = find.text('连载标签测试');
      final grid = find.byKey(detailPreviewGridKey);
      expect(tag, findsOneWidget);
      expect(grid, findsOneWidget);
      expect(
        tester.getRect(tag).top,
        greaterThanOrEqualTo(tester.getRect(overview).bottom - 1),
      );
      expect(
        tester.getRect(tag).bottom,
        lessThanOrEqualTo(tester.getRect(grid).top),
      );

      // Chapters default to collapsed and toggle cleanly without extra requests.
      final chapterHeader = find.text('章节 (3)');
      await scrollDetailHeaderIntoClearView(tester, chapterHeader);
      expect(chapterHeader, findsOneWidget);
      expect(find.byType(ListTile), findsNothing);
      expect(find.text('第 1 话'), findsNothing);

      await tester.tap(chapterHeader);
      await tester.pumpAndSettle();
      // +45 places the bottom action bar outside the scroll viewport, so
      // expanded rows can mount just below the fold; reveal them with a
      // bounded scroll before asserting onstage chapter rows.
      await tester.scrollUntilVisible(
        find.text('第 1 话'),
        120,
        scrollable: detailScrollable(),
      );
      await tester.pump();
      expect(find.text('第 1 话'), findsOneWidget);
      expect(find.text('第 2 话'), findsOneWidget);

      await tester.scrollUntilVisible(
        chapterHeader,
        -120,
        scrollable: detailScrollable(),
      );
      await tester.pump();
      await tester.tap(chapterHeader);
      await tester.pumpAndSettle();
      expect(find.byType(ListTile), findsNothing);
      expect(find.text('第 1 话'), findsNothing);

      // Tapping first-chapter thumbnail opens chapter 1 at exact mapped page 4
      // (index 3) with full series sequence and preloaded pages (single page GET).
      final position = tester.state<ScrollableState>(detailScrollable()).position;
      position.jumpTo(0);
      await tester.pump();
      await tester.ensureVisible(firstTile);
      await tester.tapAt(tester.getTopLeft(firstTile) + const Offset(14, 14));
      final readerFinder = find.byType(ComicReaderScreen);
      await pumpUntil(tester, () => readerFinder.evaluate().isNotEmpty);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));

      final reader = tester.widget<ComicReaderScreen>(readerFinder);
      expect(reader.comic.id, ch1Id);
      expect(reader.initRank, 3);
      expect(reader.chapterIndex, 0);
      expect(
        reader.chapters.map((c) => c.id).toList(),
        <int>[ch1Id, ch2Id, ch3Id],
      );
      expect(reader.series?.id, seriesId);
      expect(reader.seriesInfo, isNotNull);
      expect(reader.translationAvailable, isFalse);
      expect(
        siteRequests.map((uri) => uri.path),
        <String>[seriesPath, ch1DetailPath, ch1PagesPath],
      );

      Navigator.of(tester.element(readerFinder)).pop();
      await pumpUntil(tester, () => readerFinder.evaluate().isEmpty);
      await unmountAndFlush(tester);
      expect(rawHttpRequests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'DownloadInfoScreen offline: "开始阅读" -> "继续第N页" + "从头阅读" with zero network and clamped page label',
    (tester) async {
      const aid = 73001;
      await runRealAsync(tester, () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_ux_dl_');
        tempDirs.add(dir);
        await initStorage(root: dir.path);
        await initConfigs();

        final page0 = File(p.join(dataDir.path, 'downloads', '$aid', 'p0.png'));
        final page1 = File(p.join(dataDir.path, 'downloads', '$aid', 'p1.png'));
        final page2 = File(p.join(dataDir.path, 'downloads', '$aid', 'p2.png'));
        await page0.parent.create(recursive: true);
        await page0.writeAsBytes(_tinyPngBytes, flush: true);
        await page1.writeAsBytes(_tinyPngBytes, flush: true);
        await page2.writeAsBytes(_tinyPngBytes, flush: true);

        final now = DateTime.now().millisecondsSinceEpoch;
        await db.insert('downloads', <String, Object?>{
          'id': aid,
          'host': _testHost,
          'cover': 'https://t4.wnimg2.cfd/data/t/73/01/cover.webp',
          'title': '[Author] Offline Comic',
          'status': downloads_backend.downloadStatusSuccess,
          'cover_download': 1,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 3,
          'page_down': 3,
          'deleting': 0,
          'cover_path': page0.path,
          'labels_json': jsonEncode(const ['分類：單行本／漢化']),
          'tags_json': jsonEncode(const ['纯爱']),
          'description': '',
          'created_at': now,
          'updated_at': now,
        });
        for (var i = 0; i < 3; i++) {
          final filePath = [page0.path, page1.path, page2.path][i];
          await db.insert('download_pages', <String, Object?>{
            'comic_id': aid,
            'page_index': i,
            'width': 1,
            'height': 1,
            'format': 'png',
            'path': filePath,
            'url': 'https://img5.wnimg2.cfd/data/73/01/0$i.png',
            'caption': '0$i.png',
            'status': downloads_backend.downloadStatusSuccess,
          });
        }
      });

      final dl = (await runRealAsync(tester, methods.downloads)).downloads.single;

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: DownloadInfoScreen(dl),
        ),
      );
      await pumpUntil(
        tester,
        () => find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
      );

      // No progress: single "开始阅读", no CONTINUE_READ_BUTTON.
      expect(find.text('开始阅读'), findsOneWidget);
      expect(find.byKey(const Key('CONTINUE_READ_BUTTON')), findsNothing);

      // Open reader, update progress to page index 2 (第 3 页), pop back -> refreshes CTA.
      await tester.tap(find.byKey(const Key('READ_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
      );
      await runRealAsync(tester, () => methods.updateViewLog(aid, 2));
      Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
      await pumpUntil(
        tester,
        () =>
            find.byType(ComicReaderScreen).evaluate().isEmpty &&
            find.text('继续第 3 页').evaluate().isNotEmpty,
      );

      expect(find.byKey(const Key('CONTINUE_READ_BUTTON')), findsOneWidget);
      expect(find.byKey(const Key('READ_BUTTON')), findsOneWidget);
      expect(find.text('从头阅读'), findsOneWidget);

      // Tap primary CTA -> opens at initRank 2, keeps translationAvailable=false.
      await tester.tap(find.text('继续第 3 页'));
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
      );
      final resumed = tester.widget<ComicReaderScreen>(
        find.byType(ComicReaderScreen),
      );
      expect(resumed.initRank, 2);
      expect(resumed.translationAvailable, isFalse);

      // Pop back and tap secondary "从头阅读" -> opens at initRank 0.
      Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isEmpty,
      );
      await tester.tap(find.byKey(const Key('READ_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
      );
      expect(
        tester.widget<ComicReaderScreen>(find.byType(ComicReaderScreen)).initRank,
        0,
      );

      await unmountAndFlush(tester);
      expect(siteRequests, isEmpty);
      expect(rawHttpRequests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}

String _detailHtml({required List<String> labels}) {
  final labelHtml = labels.map((l) => '<label>$l</label>').join();
  return '''
<!doctype html>
<html><body>
  <div class="asTB">
    <div class="asTBcell uwconn">$labelHtml<div class="addtags"></div></div>
    <div class="asTBcell uwuinfo"><p>Uploader</p></div>
  </div>
</body></html>
''';
}

String _seriesDetailHtml({
  required int seriesId,
  required List<String> labels,
  List<String> tags = const <String>[],
  required List<({int id, String title})> chapters,
  String description = '簡介：测试合集',
}) {
  final labelHtml = labels.map((l) => '<label>$l</label>').join();
  final tagHtml = tags.isEmpty
      ? ''
      : '<div class="addtags">${tags.map((t) => '<a class="tagshow" href="/albums-index-tag-${Uri.encodeComponent(t)}.html">$t</a>').join()}</div>';
  final links = chapters
      .map(
        (c) =>
            '<a class="sr_item" href="/photos-index-aid-${c.id}.html">${c.title}</a>',
      )
      .join();
  return '''
<!doctype html>
<html><body>
  <div class="asTB">
    <div class="asTBcell uwconn">$labelHtml$tagHtml<p>$description</p></div>
    <div class="asTBcell uwuinfo"><p>Uploader</p></div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="$seriesId" data-page="1" data-total="${chapters.length}" data-per="12" data-pageurl="/photos-index-aid-$seriesId-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">$links</div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator"><span class="thispage">1</span></div>
  </div>
</body></html>
''';
}

String _pagesHtml(int aid, int count) {
  final urls = List<String>.generate(
    count,
    (i) => 'https://img5.wnimg2.cfd/data/$aid/0${i + 1}.webp',
  );
  final payload = jsonEncode(<String, Object>{
    'aid': aid,
    'page_caption': List<String>.generate(count, (i) => '0${i + 1}.webp'),
    'page_url': urls,
  });
  return '<!doctype html><html><body><script>mReader.initData($payload);</script></body></html>';
}

String _frontendPreviewDetailHtml(int aid, List<int> pages) => '''
<!doctype html><html><body>
<div class="uwconn">
  <label>頁數：6P</label>
  <a class="tagshow" href="/albums-index-tag-fixture.html">预览位置测试</a>
  <p>简介：预览网格下方描述</p>
</div>
<div class="uwuinfo"><a href="/albums-user-uid-42.html">合成上传者</a></div>
<div class="uwthumb"><img src="https://img5.wnimg2.cfd/data/$aid/cover.webp" /></div>
<div class="gallary_wrap"><ul class="cc">
${pages.map((page) => '''
  <li class="gallary_item">
    <div class="pic_box"><a href="/photos-view-id-${aid * 10 + page}.html">
      <img src="https://img5.wnimg2.cfd/data/$aid/0$page.webp" />
    </a></div>
  </li>
''').join()}
</ul></div>
</body></html>
''';

String _frontendUploaderListHtml({
  required int id,
  required String title,
  required int page,
  String? nextPath,
}) => '''
<!doctype html><html><body>
<div class="gallary_wrap"><ul class="cc"><li class="gallary_item">
  <div class="pic_box"><a href="/photos-index-aid-$id.html" title="$title">
    <img src="/cover/$id.webp" /></a></div>
  <div class="info"><div class="title"><a href="/photos-index-aid-$id.html">$title</a></div></div>
</li></ul></div>
<div class="paginator">
  <span class="thispage">$page</span>
  ${nextPath == null ? '' : '<span class="next"><a href="$nextPath">下一页</a></span>'}
</div>
</body></html>
''';

http.Response _utf8Html(String html) => http.Response.bytes(
      utf8.encode(html),
      200,
      headers: const {'content-type': 'text/html; charset=utf-8'},
    );

class _RejectAllHttpOverrides extends HttpOverrides {
  final void Function(String method, Uri uri) onRequest;
  _RejectAllHttpOverrides(this.onRequest);

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _RejectingHttpClient(onRequest);
}

class _RejectingHttpClient implements HttpClient {
  final void Function(String method, Uri uri) onRequest;
  _RejectingHttpClient(this.onRequest);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    onRequest(method, url);
    return Future<HttpClientRequest>.error(
      SocketException('Offline test: $method $url'),
    );
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
