import 'dart:async';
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
import 'package:wnacg/lab/shelf/shelf_screen.dart'
    show shelfClearHistoryButtonKey, shelfMoreMenuButtonKey;
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_histories_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/ai_reader.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/main_tab_header.dart';
import 'package:wnacg/screens/components/quick_resume.dart';
import 'package:wnacg/screens/home_screen.dart';

const String _testHost = 'https://mirror.example.test';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final rawHttpRequests = <String>[];
  final siteRequests = <Uri>[];
  var cacheNetworkAttempts = 0;
  HttpOverrides? previousHttpOverrides;
  late Zone testZone;

  Future<T> runRealAsyncWithPump<T>(
    WidgetTester tester,
    Future<T> Function() action, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    var done = false;
    T? result;
    Object? error;
    StackTrace? stackTrace;

    testZone.run(() {
      Future<T>.sync(action).then(
        (value) {
          result = value;
          done = true;
        },
        onError: (Object e, StackTrace st) {
          error = e;
          stackTrace = st;
          done = true;
        },
      );
    });

    final stopwatch = Stopwatch()..start();
    while (!done) {
      if (stopwatch.elapsed >= timeout) {
        throw TimeoutException(
          'runRealAsyncWithPump timed out after ${stopwatch.elapsedMilliseconds}ms.',
          timeout,
        );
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

  Future<void> drainAsyncAndPump(
    WidgetTester tester, {
    int cycles = 5,
  }) async {
    for (var i = 0; i < cycles; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await runRealAsyncWithPump<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_quick_resume_$suffix'),
    );
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initAppConfigs({
    ReaderType readerType = ReaderType.webtoon,
    PagerControllerMode pagerControllerMode = PagerControllerMode.stream,
  }) async {
    await methods.saveProperty(k: 'host', v: _testHost);
    await methods.saveProperty(k: 'readerType', v: readerType.toString());
    await methods.saveProperty(
      k: 'pager_controller_mode',
      v: pagerControllerMode.toString(),
    );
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
    await drainAsyncAndPump(tester, cycles: 6);
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  setUp(() {
    testZone = Zone.current;
    rawHttpRequests.clear();
    siteRequests.clear();
    cacheNetworkAttempts = 0;

    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectAllHttpOverrides((method, uri) {
      rawHttpRequests.add('$method $uri');
    });

    site.setSiteHttpClient(
      MockClient((request) async {
        siteRequests.add(request.url);
        throw const SocketException('Offline test: site HTTP disabled');
      }),
    );

    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () {
        cacheNetworkAttempts++;
        throw const SocketException('Offline test: image HTTP disabled');
      },
    );

    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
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

    for (final dir in tempDirs) {
      await _deleteDirBestEffort(dir);
    }
    tempDirs.clear();
  });

  group('Home quick resume visibility, privacy, and adaptive layout', () {
    testWidgets(
      'hides when empty, shows privacy-safe button on Home when history exists, hides in search/cleared states, and never renders on Updates/BrowserScreen',
      (tester) async {
        final root = await createTempRoot(tester, 'visibility_');
        const secretTitle = '绝密隐私书名_首页不可展示';

        site.setSiteHttpClient(
          MockClient((request) async {
            siteRequests.add(request.url);
            if (request.url.path == '/' || request.url.path.isEmpty) {
              return _utf8Html(_minimalHomeHtml);
            }
            return _utf8Html(_singleAlbumListHtml);
          }),
        );

        await runRealAsyncWithPump<void>(tester, () async {
          await initStorage(root: root.path);
          await initAppConfigs();
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const HomeScreen(),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.text('首页').evaluate().isNotEmpty &&
              find.text('最新更新').evaluate().isNotEmpty,
        );

        // No history -> quick resume button does not appear.
        expect(find.byKey(quickResumeButtonKey), findsNothing);
        // Only the standard home request fired; no comic detail/page calls.
        expect(
          siteRequests.where((u) => u.path.contains('photos-')),
          isEmpty,
        );

        // Add a history entry -> button appears promptly without showing title/cover.
        await runRealAsyncWithPump<void>(tester, () async {
          await methods.saveViewInfo(
            const ComicSimple(
              id: 50001,
              cover: 'https://img4.example.test/secret_cover.png',
              title: secretTitle,
              favouriteId: 0,
            ),
          );
          await methods.updateViewLog(50001, 3);
        });
        await _pumpUntil(
          tester,
          () => find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
        );

        expect(find.byKey(quickResumeButtonKey), findsOneWidget);
        expect(find.textContaining('绝密隐私书名'), findsNothing);
        // Unified Home AppBar actions: category, search, settings (no legacy scanner/three-bars menus).
        expect(find.byKey(homeCategoryActionKey), findsOneWidget);
        expect(find.byKey(mainTabSearchActionKey), findsOneWidget);
        expect(find.byKey(mainTabSettingsActionKey), findsOneWidget);
        expect(find.byIcon(Icons.document_scanner), findsNothing);
        expect(find.byIcon(Icons.menu), findsNothing);

        // Opening SearchScreen pushes over Home; navigating back restores quick resume.
        await tester.tap(find.byKey(mainTabSearchActionKey));
        await tester.pumpAndSettle();
        expect(find.byKey(quickResumeButtonKey), findsNothing);

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byKey(quickResumeButtonKey), findsOneWidget);

        // Clear history via ComicHistoriesScreen -> quick resume disappears on return.
        final navigator = Navigator.of(tester.element(find.byType(HomeScreen)));
        unawaited(
          navigator.push(
            MaterialPageRoute<void>(
              builder: (_) => const ComicHistoriesScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await _pumpUntil(
          tester,
          () => find.byType(ComicHistoriesScreen).evaluate().isNotEmpty &&
              find.byKey(shelfMoreMenuButtonKey).evaluate().isNotEmpty,
        );

        expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);
        await tester.tap(find.byKey(shelfMoreMenuButtonKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await _pumpUntil(
          tester,
          () => find
              .byKey(shelfClearHistoryButtonKey)
              .hitTestable()
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.byKey(shelfClearHistoryButtonKey).hitTestable());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await _pumpUntil(
          tester,
          () => find.text('确定').hitTestable().evaluate().isNotEmpty,
        );
        await tester.tap(find.text('确定').hitTestable());
        await tester.pump(const Duration(milliseconds: 300));
        await _pumpUntil(tester, () => find.text('确定').evaluate().isEmpty);
        await drainAsyncAndPump(tester, cycles: 3);

        await tester.pageBack();
        await tester.pump(const Duration(milliseconds: 400));
        await _pumpUntil(
          tester,
          () => find.byType(ComicHistoriesScreen).evaluate().isEmpty &&
              find.byKey(quickResumeButtonKey).evaluate().isEmpty,
        );
        expect(find.byKey(quickResumeButtonKey), findsNothing);

        // Updates / BrowserScreen never displays quick resume (default or tag) even when history exists.
        await runRealAsyncWithPump<void>(tester, () async {
          await methods.saveViewInfo(
            const ComicSimple(
              id: 50002,
              cover: 'https://img4.example.test/c2.png',
              title: '列表测试本',
              favouriteId: 0,
            ),
          );
        });
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const BrowserScreen(inMainTab: true),
          ),
        );
        await drainAsyncAndPump(tester, cycles: 4);
        expect(find.byKey(quickResumeButtonKey), findsNothing);

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const BrowserScreen(tag: '纯爱'),
          ),
        );
        await drainAsyncAndPump(tester, cycles: 4);
        expect(find.byKey(quickResumeButtonKey), findsNothing);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'adapts Home AppBar title cleanly on 320dp narrow screen + 2.0x text scale, 360dp, and 412dp without overflow or squeezing actions',
      (tester) async {
        // 1) Extreme narrow (320dp) + large accessibility font (2.0x) on the
        // unified HomeScreen AppBar configuration (title + 续读 + 3 actions).
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(2.0),
            ),
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  appBar: buildMainTabAppBar(
                    context: context,
                    compactTitleSpacing: true,
                    title: QuickResumeTitleBar(
                      title: '首页',
                      showQuickResume: true,
                      onQuickResume: () {},
                    ),
                    extraPrimaryActions: [
                      IconButton(
                        key: homeCategoryActionKey,
                        tooltip: '分类浏览',
                        onPressed: () {},
                        icon: const Icon(Icons.category_outlined),
                      ),
                    ],
                    onSearch: () {},
                  ),
                  body: const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.byKey(quickResumeButtonKey), findsOneWidget);
        // Switches to compact icon-only mode on 320dp + 2.0x text scale.
        expect(find.text('续读'), findsNothing);
        expect(find.byIcon(Icons.auto_stories_rounded), findsOneWidget);
        final actionRects = <Rect>[
          for (final key in const <Key>[
            homeCategoryActionKey,
            mainTabSearchActionKey,
            mainTabSettingsActionKey,
          ])
            tester.getRect(find.byKey(key)),
        ];
        for (final rect in actionRects) {
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(320));
        }
        expect(actionRects[0].left, lessThan(actionRects[1].left));
        expect(actionRects[1].left, lessThan(actionRects[2].left));

        // 2) Full HomeScreen at 360dp + 1.3x scale (compact icon) and 412dp ("续读" pill).
        final root = await createTempRoot(tester, 'narrow_home_');
        site.setSiteHttpClient(
          MockClient((request) async {
            siteRequests.add(request.url);
            return _utf8Html(_minimalHomeHtml);
          }),
        );
        await runRealAsyncWithPump<void>(tester, () async {
          await initStorage(root: root.path);
          await initAppConfigs();
          await methods.saveViewInfo(
            const ComicSimple(
              id: 50010,
              cover: 'https://img4.example.test/c10.png',
              title: '窄屏大字测试本',
              favouriteId: 0,
            ),
          );
        });

        tester.view.physicalSize = const Size(360, 740);
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 740),
              textScaler: TextScaler.linear(1.3),
            ),
            child: MaterialApp(
              navigatorObservers: [routeObserver],
              home: const HomeScreen(),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
        );
        expect(tester.takeException(), isNull);
        expect(find.byKey(quickResumeButtonKey), findsOneWidget);
        expect(find.text('续读'), findsNothing);

        tester.view.physicalSize = const Size(412, 892);
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(412, 892),
              textScaler: TextScaler.linear(1.0),
            ),
            child: MaterialApp(
              navigatorObservers: [routeObserver],
              home: const HomeScreen(),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.text('续读').evaluate().isNotEmpty,
        );
        expect(tester.takeException(), isNull);
        expect(find.text('首页'), findsOneWidget);
        expect(find.text('续读'), findsOneWidget);

        await unmountAndFlush(tester);
      },
    );
  });

  group('Real one-tap resume: offline-first, progress update, series, and retry', () {
    testWidgets(
      'prefers completed offline download with zero network, opens saved page, keeps AI off, and updates after exit',
      (tester) async {
        final root = await createTempRoot(tester, 'offline_tap_');
        const comicId = 51001;
        const comicTitle = '离线下载单行本';

        await runRealAsyncWithPump<void>(tester, () async {
          await initStorage(root: root.path);
          await initAppConfigs(readerType: ReaderType.webtoon);
          await _seedCompletedOfflineDownload(
            comicId: comicId,
            title: comicTitle,
            pageCount: 4,
          );
          await methods.saveViewInfo(
            const ComicSimple(
              id: comicId,
              cover: 'https://img4.example.test/offline_51001.png',
              title: comicTitle,
              favouriteId: 0,
            ),
          );
          await methods.updateViewLog(comicId, 2);
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const HomeScreen(),
          ),
        );

        await _pumpUntil(
          tester,
          () => find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
        );

        // Clear any initial HomeScreen request attempt so we assert ZERO network
        // during the quick-resume tap and offline reader render itself.
        siteRequests.clear();
        rawHttpRequests.clear();
        cacheNetworkAttempts = 0;

        await tester.tap(find.byKey(quickResumeButtonKey));
        await _pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        await drainAsyncAndPump(tester, cycles: 3);

        // Opened offline directly at saved page index 2 without any network call.
        expect(siteRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);
        expect(find.byType(AiReaderScope), findsNothing);
        expect(currentReaderType, ReaderType.webtoon);
        expect(
          tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values,
          equals(<double>[2.0]),
        );

        // Update progress to page 3 (simulating reading further), exit back to
        // home, then tap quick resume again to verify timely refresh.
        await runRealAsyncWithPump<void>(tester, () async {
          await methods.updateViewLog(comicId, 3);
        });
        await tester.pageBack();
        await _pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isEmpty &&
              find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
        );

        siteRequests.clear();
        rawHttpRequests.clear();
        cacheNetworkAttempts = 0;

        await tester.tap(find.byKey(quickResumeButtonKey));
        await _pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        await drainAsyncAndPump(tester, cycles: 3);

        expect(siteRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);
        expect(
          tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values,
          equals(<double>[3.0]),
        );

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'resumes downloaded-only offline comic from progress-only row with zero network, retains titled history, and hides after clearHistory',
      (tester) async {
        final root = await createTempRoot(tester, 'offline_only_');
        const comicId = 51099;

        await runRealAsyncWithPump<void>(tester, () async {
          await initStorage(root: root.path);
          await initAppConfigs(readerType: ReaderType.webtoon);
          await _seedCompletedOfflineDownload(
            comicId: comicId,
            title: '仅下载阅读本',
            pageCount: 3,
          );
          // DownloadInfoScreen calls updateViewLog without saveViewInfo.
          await methods.updateViewLog(comicId, 1);
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const HomeScreen(),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
        );

        siteRequests.clear();
        rawHttpRequests.clear();
        cacheNetworkAttempts = 0;

        await tester.tap(find.byKey(quickResumeButtonKey));
        await _pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        await drainAsyncAndPump(tester, cycles: 3);

        expect(siteRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);
        expect(
          tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values,
          equals(<double>[1.0]),
        );

        // Exiting retains one titled history row; clearing removes it and quick resume.
        await tester.pageBack();
        await _pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isEmpty,
        );
        final historyBeforeClear = await runRealAsyncWithPump<FetchComicResult>(
          tester,
          () => methods.fetchHistory(1),
        );
        expect(historyBeforeClear.comics, hasLength(1));
        expect(historyBeforeClear.comics.single.id, comicId);
        expect(historyBeforeClear.comics.single.title, '仅下载阅读本');
        expect(
          historyBeforeClear.comics.indexWhere((comic) => comic.id == comicId),
          0,
        );
        expect(historyBeforeClear.comics.single.cover, isEmpty);
        expect(
          historyBeforeClear.comics.single.cover,
          isNot(contains('wnacg-download')),
        );

        await runRealAsyncWithPump<void>(tester, () => methods.clearHistory());
        await _pumpUntil(
          tester,
          () => find.byKey(quickResumeButtonKey).evaluate().isEmpty,
        );
        expect(find.byKey(quickResumeButtonKey), findsNothing);
        final historyAfterClear = await runRealAsyncWithPump<FetchComicResult>(
          tester,
          () => methods.fetchHistory(1),
        );
        expect(historyAfterClear.comics, isEmpty);
        expect(siteRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'resumes exact last-read chapter and page of a series without polluting history or auto-enabling AI',
      (tester) async {
        final root = await createTempRoot(tester, 'series_');
        const seriesId = 62000;
        const ch1Id = 62001;
        const ch2Id = 62002;
        const ch3Id = 62003;
        final ch2Urls = <String>[
          'https://img5.cdn.example.test/data/6200/02/001.png',
          'https://img5.cdn.example.test/data/6200/02/002.png',
          'https://img5.cdn.example.test/data/6200/02/003.png',
          'https://img5.cdn.example.test/data/6200/02/004.png',
          'https://img5.cdn.example.test/data/6200/02/005.png',
        ];

        site.setSiteHttpClient(
          MockClient((request) async {
            siteRequests.add(request.url);
            if (request.url.path == '/' || request.url.path.isEmpty) {
              return _utf8Html(_minimalHomeHtml);
            }
            if (request.url.path == '/photos-index-aid-$seriesId.html') {
              return _utf8Html(
                _seriesDetailHtml(
                  seriesId: seriesId,
                  chapterIds: const <int>[ch1Id, ch2Id, ch3Id],
                ),
              );
            }
            if (request.url.path == '/photos-item-aid-$ch2Id.html') {
              return _utf8Html(_readerPagesHtml(aid: ch2Id, urls: ch2Urls));
            }
            throw SocketException('Unexpected site request: ${request.url}');
          }),
        );

        await runRealAsyncWithPump<void>(tester, () async {
          await initStorage(root: root.path);
          await initAppConfigs(readerType: ReaderType.webtoon);
          for (var i = 0; i < ch2Urls.length; i++) {
            await _seedDiskCacheImage(
              url: ch2Urls[i],
              pngBytes: _createTestPng(width: 1, height: 1, seed: 20 + i),
              width: 1,
              height: 1,
            );
          }

          await methods.saveViewInfo(
            const ComicSimple(
              id: seriesId,
              cover: 'https://img5.cdn.example.test/data/6200/00/cover.png',
              title: '连载合集主标题',
              favouriteId: 0,
            ),
          );
          await methods.saveChapterProgress(ch1Id, 1);
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await methods.saveChapterProgress(ch2Id, 3);
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const HomeScreen(),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(quickResumeButtonKey));
        await _pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        await drainAsyncAndPump(tester, cycles: 3);

        final readerWidget =
            tester.widget<ComicReaderScreen>(find.byType(ComicReaderScreen));
        expect(readerWidget.comic.id, ch2Id);
        expect(readerWidget.initRank, 3);
        expect(readerWidget.series?.id, seriesId);
        expect(readerWidget.chapters.map((c) => c.id).toList(), <int>[
          ch1Id,
          ch2Id,
          ch3Id,
        ]);
        expect(readerWidget.chapterIndex, 1);
        expect(
          tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values,
          equals(<double>[3.0]),
        );

        // AI must not auto-start or issue any AI requests.
        expect(
          siteRequests.where(
            (u) =>
                u.path.contains('/ai') ||
                u.queryParameters['ctl'] == 'ai' ||
                u.queryParameters['act'] == 'ai',
          ),
          isEmpty,
        );
        expect(rawHttpRequests, isEmpty);

        // History list must still contain ONLY the parent series (no chapter leak).
        final historyRes = await runRealAsyncWithPump<FetchComicResult>(
          tester,
          () => methods.fetchHistory(1),
        );
        expect(historyRes.comics.map((c) => c.id).toList(), <int>[seriesId]);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'prefers offline downloaded series chapter with zero network when chapter is downloaded',
      (tester) async {
        final root = await createTempRoot(tester, 'series_offline_ch_');
        const seriesId = 63000;
        const ch2Id = 63002;
        const previousViewedAt = 1700000000000;

        await runRealAsyncWithPump<void>(tester, () async {
          await initStorage(root: root.path);
          await initAppConfigs(readerType: ReaderType.webtoon);
          await _seedCompletedOfflineDownload(
            comicId: ch2Id,
            title: '第2話 离线章节',
            pageCount: 5,
          );
          await methods.saveViewInfo(
            const ComicSimple(
              id: seriesId,
              cover: 'https://img5.cdn.example.test/data/6300/00/cover.png',
              title: '离线合集',
              favouriteId: 0,
            ),
          );
          expect(
            await db.update(
              'view_log',
              {'viewed_at': previousViewedAt},
              where: 'comic_id = ?',
              whereArgs: [seriesId],
            ),
            1,
          );
          await Future<void>.delayed(const Duration(milliseconds: 5));
          await methods.saveChapterProgress(ch2Id, 4);
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const HomeScreen(),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
        );

        siteRequests.clear();
        rawHttpRequests.clear();
        cacheNetworkAttempts = 0;

        await tester.tap(find.byKey(quickResumeButtonKey));
        await _pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        await drainAsyncAndPump(tester, cycles: 3);

        final readerWidget =
            tester.widget<ComicReaderScreen>(find.byType(ComicReaderScreen));
        expect(readerWidget.comic.id, ch2Id);
        expect(readerWidget.preserveProgressOnly, isTrue);
        expect(readerWidget.series, isNull);
        expect(
          tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values,
          equals(<double>[4.0]),
        );
        expect(siteRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);

        // History list remains clean (only seriesId, not ch2Id).
        final historyRes = await runRealAsyncWithPump<FetchComicResult>(
          tester,
          () => methods.fetchHistory(1),
        );
        expect(historyRes.comics.map((c) => c.id).toList(), <int>[seriesId]);

        final progressRows =
            await runRealAsyncWithPump<List<Map<String, Object?>>>(
          tester,
          () => db.query(
            'view_log',
            where: 'comic_id IN (?, ?)',
            whereArgs: [seriesId, ch2Id],
          ),
        );
        expect(progressRows, hasLength(2));
        final historyRow =
            progressRows.singleWhere((row) => row['comic_id'] == seriesId);
        expect(historyRow['title'], '离线合集');
        expect(
          historyRow['cover'],
          'https://img5.cdn.example.test/data/6300/00/cover.png',
        );
        expect(historyRow['viewed_at'], previousViewedAt);
        final chapterRow =
            progressRows.singleWhere((row) => row['comic_id'] == ch2Id);
        expect(chapterRow['title'], isEmpty);
        expect(chapterRow['cover'], isEmpty);
        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'network failure shows retryable error without mutating history, and retry opens saved progress',
      (tester) async {
        final root = await createTempRoot(tester, 'retry_');
        const comicId = 73001;
        const initialViewedAt = 1700000000000;
        var allowPages = false;
        final pageUrls = <String>[
          'https://img5.cdn.example.test/data/7300/01/001.png',
          'https://img5.cdn.example.test/data/7300/01/002.png',
          'https://img5.cdn.example.test/data/7300/01/003.png',
          'https://img5.cdn.example.test/data/7300/01/004.png',
        ];

        site.setSiteHttpClient(
          MockClient((request) async {
            siteRequests.add(request.url);
            if (request.url.path == '/' || request.url.path.isEmpty) {
              return _utf8Html(_minimalHomeHtml);
            }
            if (request.url.path == '/photos-item-aid-$comicId.html') {
              if (!allowPages) {
                throw const SocketException('Simulated network failure');
              }
              return _utf8Html(_readerPagesHtml(aid: comicId, urls: pageUrls));
            }
            throw SocketException('Unexpected request: ${request.url}');
          }),
        );

        await runRealAsyncWithPump<void>(tester, () async {
          await initStorage(root: root.path);
          await initAppConfigs(readerType: ReaderType.webtoon);
          for (var i = 0; i < pageUrls.length; i++) {
            await _seedDiskCacheImage(
              url: pageUrls[i],
              pngBytes: _createTestPng(width: 1, height: 1, seed: 40 + i),
              width: 1,
              height: 1,
            );
          }
          await db.insert('view_log', <String, Object?>{
            'comic_id': comicId,
            'title': '弱网重试测试本',
            'cover': 'https://img5.cdn.example.test/data/7300/01/cover.png',
            'favourite_id': 0,
            'last_page': 2,
            'viewed_at': initialViewedAt,
          });
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const HomeScreen(),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
        );

        // First tap fails -> shows ContentError, no comic title leaked, no DB write.
        await tester.tap(find.byKey(quickResumeButtonKey));
        await _pumpUntil(
          tester,
          () => find.byType(ContentError).evaluate().isNotEmpty,
        );
        expect(find.byType(ComicReaderScreen), findsNothing);
        expect(find.textContaining('弱网重试测试本'), findsNothing);

        final rowsAfterFail =
            await runRealAsyncWithPump<List<Map<String, Object?>>>(
          tester,
          () => db.query(
            'view_log',
            where: 'comic_id = ?',
            whereArgs: [comicId],
          ),
        );
        expect(rowsAfterFail, hasLength(1));
        expect(rowsAfterFail.first['last_page'], 2);
        expect(rowsAfterFail.first['viewed_at'], initialViewedAt);

        // Recover network and tap ContentError to retry -> enters reader at page 2.
        allowPages = true;
        await tester.tap(find.byType(ContentError));
        await _pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        await drainAsyncAndPump(tester, cycles: 3);

        expect(
          tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values,
          equals(<double>[2.0]),
        );

        // Single back press returns straight to HomeScreen (pushReplacement).
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pageBack();
        await tester.pump(const Duration(milliseconds: 400));
        await _pumpUntil(
          tester,
          () => find.byType(HomeScreen).evaluate().isNotEmpty &&
              find.byType(ComicReaderScreen).evaluate().isEmpty &&
              find.byType(QuickResumeLoadingScreen).evaluate().isEmpty,
        );

        await unmountAndFlush(tester);
      },
    );
  });
}

const String _minimalHomeHtml = '''
<!doctype html>
<html>
<body>
  <div class="title_sort">
    <div class="title_h2">最新<em>更新</em></div>
    <div class="r"><a href="/albums.html" title="最新更新">更多&gt;&gt;</a></div>
  </div>
  <div class="bodywrap">
    <div class="grid">
      <div class="gallary_wrap">
        <ul class="cc">
          <li class="li gallary_item">
            <div class="pic_box">
              <a href="/photos-index-aid-10001.html" title="首页占位作品">
                <img alt="首页占位作品" src="https://img4.example.test/home_placeholder.png" />
              </a>
            </div>
            <div class="info">
              <div class="title"><a href="/photos-index-aid-10001.html">首页占位作品</a></div>
              <div class="info_col">2026-12-13, 12張圖片</div>
            </div>
          </li>
        </ul>
      </div>
    </div>
  </div>
</body>
</html>
''';

const String _singleAlbumListHtml = '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-10001.html" title="列表占位作品">
            <img src="https://img4.example.test/list_placeholder.png" />
          </a>
        </div>
        <div class="info">
          <div class="title"><a href="/photos-index-aid-10001.html">列表占位作品</a></div>
        </div>
      </li>
    </ul>
  </div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator"><span class="thispage">1</span></div>
  </div>
</body>
</html>
''';

String _seriesDetailHtml({
  required int seriesId,
  required List<int> chapterIds,
}) {
  final links = StringBuffer();
  for (var i = 0; i < chapterIds.length; i++) {
    final cid = chapterIds[i];
    final num = i + 1;
    links.writeln(
      '<a class="tagshow" data-chid="$cid" '
      'href="/photos-slide-aid-$cid-sid-$seriesId.html" '
      'title="第$num話 章节标题">第$num話 章节标题</a>',
    );
  }
  return '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <p>簡介：测试合集</p>
    </div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="$seriesId" data-page="1" data-total="${chapterIds.length}" data-per="12" data-pageurl="/photos-index-aid-$seriesId-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">
    $links
  </div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator"><span class="thispage">1</span></div>
  </div>
</body>
</html>
''';
}

String _readerPagesHtml({
  required int aid,
  required List<String> urls,
}) {
  final captions = List<String>.generate(
    urls.length,
    (i) => '${(i + 1).toString().padLeft(3, '0')}.png',
  );
  final payload = jsonEncode(<String, Object>{
    'aid': aid,
    'page_caption': captions,
    'page_url': urls,
  });
  return '''
<!doctype html>
<html>
<body>
<script>
mReader.initData($payload);
</script>
</body>
</html>
''';
}

http.Response _utf8Html(String body) {
  return http.Response.bytes(
    utf8.encode(body),
    200,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

Future<void> _seedCompletedOfflineDownload({
  required int comicId,
  required String title,
  required int pageCount,
}) async {
  final downloadsRoot = Directory(p.join(dataDir.path, 'downloads', '$comicId'));
  await downloadsRoot.create(recursive: true);

  final coverRel = p.join('downloads', '$comicId', 'cover.png');
  final coverFile = File(p.join(dataDir.path, coverRel));
  await coverFile.writeAsBytes(
    _createTestPng(width: 1, height: 1, seed: comicId),
    flush: true,
  );

  final nowMs = DateTime.now().millisecondsSinceEpoch;
  await db.insert('downloads', <String, Object?>{
    'id': comicId,
    'host': _testHost,
    'cover': 'https://img4.example.test/dl_$comicId/cover.png',
    'title': title,
    'status': downloads_backend.downloadStatusSuccess,
    'cover_download': 1,
    'fetched_info': 1,
    'fetch_page': 1,
    'page_count': pageCount,
    'page_down': pageCount,
    'deleting': 0,
    'cover_path': coverRel,
    'labels_json': '[]',
    'tags_json': '[]',
    'description': '',
    'created_at': nowMs,
    'updated_at': nowMs,
  });

  for (var i = 0; i < pageCount; i++) {
    final pageRel = p.join('downloads', '$comicId', 'page_$i.png');
    final pageFile = File(p.join(dataDir.path, pageRel));
    await pageFile.writeAsBytes(
      _createTestPng(width: 1, height: 1, seed: comicId + i + 1),
      flush: true,
    );
    await db.insert('download_pages', <String, Object?>{
      'comic_id': comicId,
      'page_index': i,
      'width': 1,
      'height': 1,
      'format': 'png',
      'path': pageRel,
      'url': 'https://img4.example.test/dl_$comicId/p_$i.png',
      'caption': '${(i + 1).toString().padLeft(3, '0')}.png',
      'status': downloads_backend.downloadStatusSuccess,
    });
  }
}

Future<String> _seedDiskCacheImage({
  required String url,
  required Uint8List pngBytes,
  required int width,
  required int height,
}) async {
  final cacheDir = Directory(p.join(dataDir.path, 'cache', 'images'));
  await cacheDir.create(recursive: true);

  final cacheKey = sha256.convert(utf8.encode(url)).toString();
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

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final stopwatch = Stopwatch()..start();
  while (!condition()) {
    if (stopwatch.elapsed >= timeout) {
      fail('Timed out waiting for condition after ${stopwatch.elapsedMilliseconds}ms.');
    }
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _deleteDirBestEffort(Directory dir) async {
  if (!await dir.exists()) return;
  try {
    await dir.delete(recursive: true);
  } catch (_) {}
}

class _RejectAllHttpOverrides extends HttpOverrides {
  final void Function(String method, Uri uri) onRequest;

  _RejectAllHttpOverrides(this.onRequest);

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return _RejectAllHttpClient(onRequest);
  }
}

class _RejectAllHttpClient implements HttpClient {
  final void Function(String method, Uri uri) onRequest;

  _RejectAllHttpClient(this.onRequest);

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
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    onRequest(method, url);
    return Future<HttpClientRequest>.error(
      const SocketException('Offline test: raw HTTP disabled'),
    );
  }

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) {
    return openUrl(
      method,
      Uri(scheme: 'http', host: host, port: port, path: path),
    );
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);

  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);

  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);

  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);

  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      open('GET', host, port, path);

  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      open('POST', host, port, path);

  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      open('HEAD', host, port, path);

  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      open('PUT', host, port, path);

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      open('DELETE', host, port, path);

  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      open('PATCH', host, port, path);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
      'Offline HttpClient does not support ${invocation.memberName}',
    );
  }
}

Uint8List _createTestPng({
  required int width,
  required int height,
  int seed = 0,
}) {
  final output = BytesBuilder(copy: false);
  output.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);

  final ihdr = BytesBuilder(copy: false);
  _writeUint32BE(ihdr, width);
  _writeUint32BE(ihdr, height);
  ihdr.add(const <int>[8, 2, 0, 0, 0]);
  _writePngChunk(output, 'IHDR', ihdr.takeBytes());

  final rawScanlines = BytesBuilder(copy: false);
  var state = (seed + 1) * 0x9E3779B1;
  for (var y = 0; y < height; y++) {
    rawScanlines.addByte(0);
    for (var x = 0; x < width; x++) {
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      rawScanlines.addByte((state >>> 16) & 0xFF);
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      rawScanlines.addByte((state >>> 16) & 0xFF);
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      rawScanlines.addByte((state >>> 16) & 0xFF);
    }
  }
  final compressed = zlib.encode(rawScanlines.takeBytes());
  _writePngChunk(output, 'IDAT', compressed);
  _writePngChunk(output, 'IEND', const <int>[]);
  return output.takeBytes();
}

void _writePngChunk(BytesBuilder output, String type, List<int> data) {
  final typeBytes = ascii.encode(type);
  _writeUint32BE(output, data.length);
  output.add(typeBytes);
  output.add(data);

  final crcInput = BytesBuilder(copy: false)
    ..add(typeBytes)
    ..add(data);
  _writeUint32BE(output, _crc32(crcInput.takeBytes()));
}

void _writeUint32BE(BytesBuilder output, int value) {
  output.add(<int>[
    (value >>> 24) & 0xFF,
    (value >>> 16) & 0xFF,
    (value >>> 8) & 0xFF,
    value & 0xFF,
  ]);
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte & 0xFF;
    for (var i = 0; i < 8; i++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xEDB88320;
      } else {
        crc = crc >>> 1;
      }
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
