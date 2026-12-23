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
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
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
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart'
    show shelfClearHistoryButtonKey, shelfMoreMenuButtonKey;
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_histories_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/ai_reader.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/components/quick_resume.dart';
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

const String _originA = 'https://www.wnacg.buzz';
const String _originB = 'https://www.wnacg.site';
const String _hostA = 'www.wnacg.buzz';
const String _hostB = 'www.wnacg.site';
const String _cookieA = 'MPIC_AUTH=tok_origin_alpha_synthetic';
const String _cookieB = 'MPIC_AUTH=tok_origin_beta_synthetic';

class _RecordedAccountRequest {
  final Uri url;
  final String cookieHeader;

  const _RecordedAccountRequest({
    required this.url,
    required this.cookieHeader,
  });

  @override
  String toString() =>
      '_RecordedAccountRequest(url: $url, cookiePresent: ${cookieHeader.isNotEmpty})';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final rawHttpRequests = <String>[];
  final siteRequests = <Uri>[];
  final accountRequests = <_RecordedAccountRequest>[];
  var cacheNetworkAttempts = 0;
  HttpOverrides? previousHttpOverrides;
  late Zone testZone;

  Future<T> runRealAsync<T>(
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

    final sw = Stopwatch()..start();
    while (!done) {
      if (sw.elapsed >= timeout) {
        throw TimeoutException(
          'runRealAsync timed out after ${sw.elapsedMilliseconds}ms',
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

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 10),
    String? debugLabel,
  }) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < timeout) {
      await tester.pump();
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 25));
      if (predicate()) return;
    }
    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .whereType<String>()
        .take(25)
        .join(' | ');
    fail(
      'Condition${debugLabel != null ? " [$debugLabel]" : ""} not satisfied '
      'within ${timeout.inMilliseconds}ms. '
      'texts=[$texts] siteRequests=$siteRequests accountRequests=$accountRequests',
    );
  }

  Future<void> drainAsyncAndPump(WidgetTester tester, {int cycles = 5}) async {
    for (var i = 0; i < cycles; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  Future<void> unmountAndDrain(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await drainAsyncAndPump(tester, cycles: 6);
    await tester.pump(const Duration(milliseconds: 400));
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  }

  Future<void> initIsolatedAppStorage(
    WidgetTester tester,
    String suffix, {
    String initialHost = _originA,
    ReaderType readerType = ReaderType.webtoon,
    PagerControllerMode pagerControllerMode = PagerControllerMode.stream,
  }) async {
    final dir = await runRealAsync<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_nav_flow_$suffix'),
    );
    tempDirs.add(dir);
    await runRealAsync<void>(tester, () async {
      await initStorage(root: dir.path);
      await methods.saveProperty(k: 'host', v: initialHost);
      await methods.saveProperty(k: 'fc_host', v: 'true');
      await methods.saveProperty(
        k: 'pager_view_mode',
        v: PagerViewMode.info.toString(),
      );
      await methods.saveProperty(
        k: 'pager_controller_mode',
        v: pagerControllerMode.toString(),
      );
      await methods.saveProperty(k: 'readerType', v: readerType.toString());
      await host_config.initHost();
      await initTheme();
      await initVersion();
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initDownloadThreadCount();
      await initContentConvert();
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
    });
  }

  Future<void> tapMainTab(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(
        of: find.byKey(mainBottomNavKey),
        matching: find.text(label),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
  }

  Future<void> waitForViewLogRank(
    WidgetTester tester,
    int comicId, {
    required int expectedRank,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final sw = Stopwatch()..start();
    var lastObserved = -1;
    while (sw.elapsed < timeout) {
      lastObserved = await runRealAsync<int>(
        tester,
        () => methods.loadViewLog(comicId),
      );
      if (lastObserved == expectedRank) {
        return;
      }
      await tester.pump(const Duration(milliseconds: 25));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
    }
    fail(
      'Expected view_log rank=$expectedRank for comicId=$comicId '
      'within ${timeout.inMilliseconds}ms, lastObserved=$lastObserved',
    );
  }

  setUp(() {
    testZone = Zone.current;
    rawHttpRequests.clear();
    siteRequests.clear();
    accountRequests.clear();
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

    downloads_backend.resetDownloadManagerConfig();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  });

  tearDown(() async {
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    resetContentConvertForTest();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
    for (final dir in List<Directory>.from(tempDirs)) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('AppScreen 4-tab Home quick-resume end-to-end flow', () {
    testWidgets(
      'Home quick-resume prefers completed offline download with zero network, writes back real reader page progress, re-resumes updated page, and disappears after clearing history',
      (tester) async {
        const comicId = 91001;
        const secretTitle = '首页隐私离线测试本_不可外泄';
        await initIsolatedAppStorage(tester, 'home_offline_e2e_');

        await runRealAsync<void>(tester, () async {
          await _seedCompletedOfflineDownload(
            comicId: comicId,
            title: secretTitle,
            pageCount: 6,
            host: _originA,
          );
          await methods.saveViewInfo(
            const ComicSimple(
              id: comicId,
              cover: 'https://t4.cdn.example.test/data/t/91/01/cover.png',
              title: secretTitle,
              favouriteId: 0,
            ),
          );
          await methods.updateViewLog(comicId, 1);
        });

        // Site server is reachable for Home `/` and Updates `/albums.html`,
        // but MUST NOT be called for comic detail/pages because a completed
        // offline download exists (offline-first).
        site.setSiteHttpClient(
          MockClient((request) async {
            siteRequests.add(request.url);
            if (request.url.path == '/') {
              return _utf8Html(_syntheticHomeHtml(label: '甲源首页'));
            }
            if (request.url.path == '/albums.html') {
              return _utf8Html(
                _syntheticListHtml(prefix: '更新项', startId: 2100),
              );
            }
            throw SocketException(
              'Offline-first quick resume must not request ${request.url}',
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const AppScreen(),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.byType(HomeScreen).evaluate().isNotEmpty &&
              find.text('最新更新').evaluate().isNotEmpty &&
              find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
          debugLabel: 'home loaded with quick resume button',
        );

        expect(find.byKey(mainBottomNavKey), findsOneWidget);
        expect(find.byKey(quickResumeButtonKey), findsOneWidget);
        expect(find.textContaining('首页隐私离线测试本'), findsNothing);

        // Clear initial Home `/` log; everything from tapping quick resume
        // through real reader page turn and back to Home must use ZERO network.
        siteRequests.clear();
        rawHttpRequests.clear();
        cacheNetworkAttempts = 0;

        await tester.tap(find.byKey(quickResumeButtonKey));
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty &&
              find
                  .byKey(const ValueKey<String>('reader_bottom_page_indicator'))
                  .evaluate()
                  .isNotEmpty,
          debugLabel: 'offline reader opened from Home quick resume',
        );
        await drainAsyncAndPump(tester, cycles: 3);

        // Directly opened offline reader at saved rank 1 (2/6), zero network, no AI.
        expect(find.byType(QuickResumeLoadingScreen), findsNothing);
        expect(find.byType(AiReaderScope), findsNothing);
        expect(_sliderValue(tester), 1);
        expect(_bottomPageIndicatorText(tester), '2/6');
        expect(siteRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);

        // Real page navigation inside ComicReaderScreen via bottom slider drag.
        await _dragHorizontalSliderToFraction(tester, 0.80);
        await pumpUntil(
          tester,
          () => _sliderValue(tester) >= 4,
          debugLabel: 'slider moved to page >= 5/6',
        );
        final jumpedRank = _sliderValue(tester);
        expect(jumpedRank, greaterThanOrEqualTo(4));
        expect(_bottomPageIndicatorText(tester), '${jumpedRank + 1}/6');

        // Wait for real reader progress queue to persist jumpedRank to view_log.
        await waitForViewLogRank(tester, comicId, expectedRank: jumpedRank);

        // Exit reader back to HomeScreen inside AppScreen (triggers RouteAware.didPopNext).
        await tester.pageBack();
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isEmpty &&
              find.byType(HomeScreen).evaluate().isNotEmpty &&
              find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
          debugLabel: 'returned to HomeScreen after first read',
        );
        expect(siteRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);

        // Second tap on Home quick resume must reopen at the newly persisted page.
        await tester.tap(find.byKey(quickResumeButtonKey));
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
          debugLabel: 'second offline reader open',
        );
        await drainAsyncAndPump(tester, cycles: 3);

        expect(find.byType(AiReaderScope), findsNothing);
        expect(_sliderValue(tester), jumpedRank);
        expect(_bottomPageIndicatorText(tester), '${jumpedRank + 1}/6');
        expect(siteRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);

        // Return to Home, then clear history through Bookshelf.
        await tester.pageBack();
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isEmpty &&
              find.byType(HomeScreen).evaluate().isNotEmpty,
          debugLabel: 'returned to HomeScreen before clearing history',
        );

        expect(find.byKey(favouriteHistoryEntryKey), findsNothing);
        await tapMainTab(tester, '我的书架');
        final shelfHistory = find.byKey(favouriteHistoryEntryKey);
        await pumpUntil(
          tester,
          () => shelfHistory.evaluate().isNotEmpty,
          debugLabel: 'guest Bookshelf exposes the history route',
        );
        await tester.ensureVisible(shelfHistory);
        await tester.tap(shelfHistory);
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicHistoriesScreen).evaluate().isNotEmpty &&
              find
                  .byKey(shelfMoreMenuButtonKey)
                  .hitTestable()
                  .evaluate()
                  .isNotEmpty,
          debugLabel: 'ComicHistoriesScreen opened from Bookshelf',
        );
        // Allow MaterialPageRoute push transition to settle into viewport bounds.
        await tester.pump(const Duration(milliseconds: 450));

        expect(
          find.byKey(shelfMoreMenuButtonKey).hitTestable(),
          findsOneWidget,
        );
        expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);
        expect(find.byIcon(Icons.delete_forever), findsNothing);
        await tester.tap(find.byKey(shelfMoreMenuButtonKey).hitTestable());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await pumpUntil(
          tester,
          () => find
              .byKey(shelfClearHistoryButtonKey)
              .hitTestable()
              .evaluate()
              .isNotEmpty,
          debugLabel: 'clear history overflow action is hit-testable',
        );
        await tester.tap(find.byKey(shelfClearHistoryButtonKey).hitTestable());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await pumpUntil(
          tester,
          () => find.text('确定').hitTestable().evaluate().isNotEmpty,
          debugLabel: 'clear history confirmation dialog',
        );
        await tester.tap(find.text('确定').hitTestable());
        await tester.pump(const Duration(milliseconds: 300));
        await pumpUntil(
          tester,
          () => find.text('确定').evaluate().isEmpty,
          debugLabel: 'clear history dialog dismissed',
        );
        await drainAsyncAndPump(tester, cycles: 3);

        await tester.pageBack();
        final homeTab = find.descendant(
          of: find.byKey(mainBottomNavKey),
          matching: find.text('首页'),
        );
        await pumpUntil(
          tester,
          () =>
              find.byType(FavouriteScreen).evaluate().isNotEmpty &&
              homeTab.hitTestable().evaluate().isNotEmpty,
          debugLabel:
              'Bookshelf restored and Home tab hit-testable after history clear',
        );
        await tapMainTab(tester, '首页');
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicHistoriesScreen).evaluate().isEmpty &&
              find.byType(HomeScreen).evaluate().isNotEmpty &&
              find.byKey(quickResumeButtonKey).evaluate().isEmpty,
          debugLabel: 'Home quick resume disappeared after clearing history',
        );

        expect(find.byKey(quickResumeButtonKey), findsNothing);
        expect(siteRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);

        // Switching to Updates tab confirms quick resume is gone there as well.
        await tapMainTab(tester, '更新');
        await pumpUntil(
          tester,
          () => find.byType(BrowserScreen).evaluate().isNotEmpty,
          debugLabel: 'Updates tab mounted after history clear',
        );
        await drainAsyncAndPump(tester, cycles: 2);
        expect(find.byKey(quickResumeButtonKey), findsNothing);
        expect(tester.takeException(), isNull);

        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'Home quick-resume works completely offline (site unreachable) for download-only progress row, writes back page, and hides on clearHistory',
      (tester) async {
        const comicId = 91002;
        await initIsolatedAppStorage(tester, 'home_pure_offline_');

        await runRealAsync<void>(tester, () async {
          await _seedCompletedOfflineDownload(
            comicId: comicId,
            title: '仅离线下载阅读本',
            pageCount: 5,
            host: _originA,
          );
          // Progress-only row (no saveViewInfo), matching DownloadInfoScreen.
          await methods.updateViewLog(comicId, 1);
        });

        // Default site MockClient throws SocketException for all requests.
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const AppScreen(),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
          debugLabel: 'offline Home shows error and quick resume button',
        );

        siteRequests.clear();
        rawHttpRequests.clear();
        cacheNetworkAttempts = 0;

        await tester.tap(find.byKey(quickResumeButtonKey));
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
          debugLabel: 'pure-offline reader opened from Home',
        );
        await drainAsyncAndPump(tester, cycles: 3);

        expect(_sliderValue(tester), 1);
        expect(_bottomPageIndicatorText(tester), '2/5');
        expect(find.byType(AiReaderScope), findsNothing);
        expect(siteRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);

        await _dragHorizontalSliderToFraction(tester, 0.90);
        await pumpUntil(
          tester,
          () => _sliderValue(tester) >= 3,
          debugLabel: 'pure-offline slider jumped forward',
        );
        final jumpedRank = _sliderValue(tester);
        await waitForViewLogRank(tester, comicId, expectedRank: jumpedRank);

        await tester.pageBack();
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isEmpty &&
              find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
          debugLabel: 'returned to offline Home',
        );

        await tester.tap(find.byKey(quickResumeButtonKey));
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
          debugLabel: 're-entered pure-offline reader at updated page',
        );
        await drainAsyncAndPump(tester, cycles: 3);
        expect(_sliderValue(tester), jumpedRank);
        expect(siteRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);

        await tester.pageBack();
        await pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isEmpty,
          debugLabel: 'back to offline Home before clearHistory',
        );

        // Clearing history updates HomeScreen reactively via historyChanges stream.
        await runRealAsync<void>(tester, () => methods.clearHistory());
        await pumpUntil(
          tester,
          () => find.byKey(quickResumeButtonKey).evaluate().isEmpty,
          debugLabel: 'quick resume hidden after clearHistory',
        );
        expect(find.byKey(quickResumeButtonKey), findsNothing);
        expect(tester.takeException(), isNull);

        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'Home quick-resume online standalone comic resolves via loading route, writes back real page, returns straight to Home on single back, and re-resumes updated page',
      (tester) async {
        const comicId = 91003;
        final pageUrls = List<String>.generate(
          6,
          (i) => 'https://img5.cdn.example.test/data/9100/03/00${i + 1}.png',
        );
        await initIsolatedAppStorage(tester, 'home_online_e2e_');

        await runRealAsync<void>(tester, () async {
          for (var i = 0; i < pageUrls.length; i++) {
            await _seedDiskCacheImage(
              url: pageUrls[i],
              pngBytes: _createTestPng(width: 8, height: 12, seed: 30 + i),
              width: 8,
              height: 12,
            );
          }
          await methods.saveViewInfo(
            const ComicSimple(
              id: comicId,
              cover: 'https://img5.cdn.example.test/data/9100/03/cover.png',
              title: '在线续读隐私本_不可露出',
              favouriteId: 0,
            ),
          );
          await methods.updateViewLog(comicId, 1);
        });

        site.setSiteHttpClient(
          MockClient((request) async {
            siteRequests.add(request.url);
            if (request.url.path == '/') {
              return _utf8Html(_syntheticHomeHtml(label: '甲源首页'));
            }
            if (request.url.path == '/photos-item-aid-$comicId.html') {
              return _utf8Html(_readerPagesHtml(aid: comicId, urls: pageUrls));
            }
            throw SocketException('Unexpected site request: ${request.url}');
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const AppScreen(),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.text('最新更新').evaluate().isNotEmpty &&
              find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
          debugLabel: 'online Home loaded with quick resume',
        );
        expect(find.textContaining('在线续读隐私本'), findsNothing);

        await tester.tap(find.byKey(quickResumeButtonKey));
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty &&
              find.byType(QuickResumeLoadingScreen).evaluate().isEmpty,
          debugLabel: 'online reader replaced loading route',
        );
        await drainAsyncAndPump(tester, cycles: 3);

        expect(_sliderValue(tester), 1);
        expect(_bottomPageIndicatorText(tester), '2/6');
        expect(
          siteRequests.where((u) => u.path == '/photos-item-aid-$comicId.html'),
          hasLength(1),
        );
        // No auto AI requests and no raw socket calls.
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
        expect(cacheNetworkAttempts, 0);

        // Real slider jump writes back updated rank.
        await _dragHorizontalSliderToFraction(tester, 0.78);
        await pumpUntil(
          tester,
          () => _sliderValue(tester) >= 4,
          debugLabel: 'online reader slider moved',
        );
        final jumpedRank = _sliderValue(tester);
        await waitForViewLogRank(tester, comicId, expectedRank: jumpedRank);

        // Single back press returns directly to HomeScreen (QuickResumeLoadingScreen was replaced).
        await tester.pageBack();
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isEmpty &&
              find.byType(QuickResumeLoadingScreen).evaluate().isEmpty &&
              find.byType(HomeScreen).evaluate().isNotEmpty,
          debugLabel: 'single back returned straight to HomeScreen',
        );

        // Second tap opens directly at the newly saved page.
        await tester.tap(find.byKey(quickResumeButtonKey));
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty &&
              find.byType(QuickResumeLoadingScreen).evaluate().isEmpty,
          debugLabel: 'online reader re-entered at updated page',
        );
        await drainAsyncAndPump(tester, cycles: 3);
        await tester.pump(const Duration(milliseconds: 450));
        expect(_sliderValue(tester), jumpedRank);
        expect(_bottomPageIndicatorText(tester), '${jumpedRank + 1}/6');

        await tester.pageBack();
        await pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isEmpty,
          debugLabel: 'back to HomeScreen',
        );
        await runRealAsync<void>(tester, () => methods.clearHistory());
        await pumpUntil(
          tester,
          () => find.byKey(quickResumeButtonKey).evaluate().isEmpty,
          debugLabel: 'online Home quick resume hidden after clearHistory',
        );
        expect(find.byKey(quickResumeButtonKey), findsNothing);
        expect(tester.takeException(), isNull);

        await unmountAndDrain(tester);
      },
    );
  });

  group(
    'AppScreen 4-tab kept-alive Bookshelf session isolation, host switch, logout, and stale async guards',
    () {
      testWidgets(
        'kept-alive Bookshelf tab resets to guest prompt after Settings UI logout while offstage on Home tab, with no stale content or post-logout requests',
        (tester) async {
          await initIsolatedAppStorage(tester, 'bookshelf_logout_');
          final store = _MemorySessionStore();
          await store.writeCookie(_originA, _cookieA);

          site.setSiteHttpClient(
            MockClient((request) async {
              siteRequests.add(request.url);
              if (request.url.path == '/') {
                return _utf8Html(_syntheticHomeHtml(label: '甲源首页'));
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );

          account.configureAccountServiceForTest(
            account.AccountService(
              store: store,
              client: MockClient((request) async {
                expect(request.method, 'GET');
                expect(request.url.origin, _originA);
                final cookie = request.headers['cookie'] ?? '';
                accountRequests.add(
                  _RecordedAccountRequest(
                    url: request.url,
                    cookieHeader: cookie,
                  ),
                );
                return _routeAccountResponse(
                  request: request,
                  cookieHeader: cookie,
                  includeNumericFolderFixture: true,
                );
              }),
            ),
          );

          await runRealAsync<void>(tester, () => login_state.initLogin());
          expect(login_state.loginState, login_state.LoginState.success);

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: const AppScreen(),
            ),
          );
          await pumpUntil(
            tester,
            () => find.text('甲源首页作品-41000').evaluate().isNotEmpty,
            debugLabel: 'Home loaded on Origin A',
          );

          // Open Bookshelf tab -> kept alive in AppScreen's IndexedStack.
          await tapMainTab(tester, '我的书架');
          await pumpUntil(
            tester,
            () =>
                find.byType(FavouriteScreen).evaluate().isNotEmpty &&
                find.text('甲源收藏-1').evaluate().isNotEmpty,
            debugLabel: 'Bookshelf loaded Origin A favorites',
          );

          // Authenticated Bookshelf and Detail use the same verified route for
          // the real numeric folder, not the similarly labeled pagination link.
          const numericFolderPath = '/users-users_fav-c-42.html';
          final selector = find
              .descendant(
                of: find.byType(AppBar),
                matching: find.byKey(favouritePartitionSelectorKey),
              )
              .hitTestable();
          final picker = find.byType(BottomSheet);
          Finder choice(String title) => find.ancestor(
            of: find.descendant(of: picker, matching: find.text(title)),
            matching: find.byType(ListTile),
          );
          final requestedNumericFolder = accountRequests.where(
            (request) => request.url.path == numericFolderPath,
          );
          expect(find.byKey(favouritePartitionSelectorKey), findsOneWidget);
          expect(find.byKey(favouritePartitionManageButtonKey), findsNothing);
          expect(
            find.descendant(of: selector, matching: find.text('全部')),
            findsOneWidget,
          );
          expect(requestedNumericFolder, isEmpty);
          await tester.tap(selector);
          await pumpUntil(
            tester,
            () => choice('1').evaluate().isNotEmpty,
            debugLabel: 'authenticated numeric partition choice is loaded',
          );
          // Loaded elements can precede the end of the sheet's slide animation.
          // Settle that transition, then hit the actual ListTile, not its label.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(picker, findsOneWidget);
          await tester.ensureVisible(choice('1'));
          await tester.pump();
          expect(choice('全部').hitTestable(), findsOneWidget);
          expect(choice('甲源精选').hitTestable(), findsOneWidget);
          expect(choice('1').hitTestable(), findsOneWidget);
          expect(choice('2'), findsNothing);
          expect(requestedNumericFolder, isEmpty);
          await tester.tap(choice('1').hitTestable());
          await pumpUntil(
            tester,
            () => find.text('甲源数字收藏本-42').evaluate().isNotEmpty,
            debugLabel: 'display-name 1 loads canonical Origin A partition 42',
          );
          expect(
            find.descendant(of: selector, matching: find.text('1')),
            findsOneWidget,
          );
          expect(find.text('甲源收藏-1'), findsNothing);
          expect(requestedNumericFolder, hasLength(1));
          expect(requestedNumericFolder.single.url.origin, _originA);
          expect(requestedNumericFolder.single.cookieHeader, _cookieA);
          expect(
            accountRequests.where(
              (request) => const {
                '/users-users_fav-c-1.html',
                '/users-users_fav-c-99.html',
              }.contains(request.url.path),
            ),
            isEmpty,
          );

          await tester.pump(const Duration(milliseconds: 400));
          await tester.tap(selector);
          await pumpUntil(
            tester,
            () => choice('全部').evaluate().isNotEmpty,
            debugLabel: 'All option available after opening numeric folder',
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          expect(choice('全部').hitTestable(), findsOneWidget);
          await tester.tap(choice('全部').hitTestable());
          await pumpUntil(
            tester,
            () => find.text('甲源收藏-1').evaluate().isNotEmpty,
            debugLabel: 'return from numeric folder to authenticated All shelf',
          );
          expect(find.text('甲源数字收藏本-42'), findsNothing);
          expect(requestedNumericFolder, hasLength(1));

          // Select Origin A partition 11 ("甲源精选") to ensure partition state
          // is also cleared on logout.
          await tester.tap(selector);
          await pumpUntil(
            tester,
            () => choice('甲源精选').hitTestable().evaluate().isNotEmpty,
            debugLabel: 'Origin A partition picker opened',
          );
          await tester.tap(choice('甲源精选').hitTestable());
          await pumpUntil(
            tester,
            () => find.text('甲源精选本-11').evaluate().isNotEmpty,
            debugLabel: 'Origin A partition 11 list loaded',
          );

          // Switch back to Home tab; Bookshelf remains alive offstage.
          await tapMainTab(tester, '首页');
          await tester.pumpAndSettle();
          expect(
            find.byType(FavouriteScreen, skipOffstage: false),
            findsOneWidget,
          );

          // Log out via real Settings -> LoginStateSetting -> 退出登录 UI flow.
          await tester.tap(find.byIcon(Icons.settings));
          await pumpUntil(
            tester,
            () =>
                find.byType(SettingsScreen).evaluate().isNotEmpty &&
                find.text('登录成功').evaluate().isNotEmpty,
            debugLabel: 'SettingsScreen opened showing logged-in state',
          );
          await tester.tap(find.text('登录成功'));
          await pumpUntil(
            tester,
            () => find.text('退出登录').evaluate().isNotEmpty,
            debugLabel: 'Account session dialog opened',
          );

          final accountCountAtLogout = accountRequests.length;
          await tester.tap(find.text('退出登录'));
          await pumpUntil(
            tester,
            () => find
                .byKey(login_state.logoutConfirmSubmitKey)
                .evaluate()
                .isNotEmpty,
            debugLabel: 'logout confirmation dialog opened',
          );
          await tester.tap(find.byKey(login_state.logoutConfirmSubmitKey));
          await pumpUntil(
            tester,
            () =>
                login_state.loginState == login_state.LoginState.noLogin &&
                find.text('未登录').evaluate().isNotEmpty,
            debugLabel: 'logout completed in Settings',
          );

          await tester.pageBack();
          await pumpUntil(
            tester,
            () => find.byType(SettingsScreen).evaluate().isEmpty,
            debugLabel: 'returned from Settings to AppScreen',
          );

          // Switch back to the kept-alive Bookshelf tab -> must show guest prompt,
          // zero stale Origin A items/partitions, and zero post-logout requests.
          await tapMainTab(tester, '我的书架');
          await pumpUntil(
            tester,
            () =>
                find.byKey(favouriteGuestLoginPromptKey).evaluate().isNotEmpty,
            debugLabel: 'kept-alive Bookshelf switched to guest prompt',
          );

          expect(find.text('登录后查看我的书架'), findsOneWidget);
          expect(find.byKey(favouriteLoginButtonKey), findsOneWidget);
          expect(find.text('甲源收藏-1'), findsNothing);
          expect(find.text('甲源精选本-11'), findsNothing);
          expect(find.text('甲源精选'), findsNothing);
          expect(find.byKey(favouritePartitionSelectorKey), findsNothing);
          expect(accountRequests.length, accountCountAtLogout);
          expect(
            await runRealAsync<String?>(
              tester,
              () => store.readCookie(_originA),
            ),
            isNull,
          );
          expect(rawHttpRequests, isEmpty);
          expect(tester.takeException(), isNull);

          await unmountAndDrain(tester);
        },
      );

      testWidgets(
        'kept-alive Bookshelf tab switching from logged-in Origin A to unauthenticated Origin B shows guest prompt with zero cross-origin requests or stale content',
        (tester) async {
          await initIsolatedAppStorage(tester, 'bookshelf_switch_guest_');
          final store = _MemorySessionStore();
          await store.writeCookie(_originA, _cookieA);
          // Intentionally NO cookie for _originB.

          site.setSiteHttpClient(
            MockClient((request) async {
              siteRequests.add(request.url);
              if (request.url.path == '/') {
                final label = request.url.host == _hostB ? '乙源首页' : '甲源首页';
                return _utf8Html(_syntheticHomeHtml(label: label));
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );

          account.configureAccountServiceForTest(
            account.AccountService(
              store: store,
              client: MockClient((request) async {
                final cookie = request.headers['cookie'] ?? '';
                accountRequests.add(
                  _RecordedAccountRequest(
                    url: request.url,
                    cookieHeader: cookie,
                  ),
                );
                return _routeAccountResponse(
                  request: request,
                  cookieHeader: cookie,
                );
              }),
            ),
          );

          await runRealAsync<void>(tester, () => login_state.initLogin());
          expect(login_state.loginState, login_state.LoginState.success);

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: const AppScreen(),
            ),
          );
          await pumpUntil(
            tester,
            () => find.text('甲源首页作品-41000').evaluate().isNotEmpty,
            debugLabel: 'Home loaded Origin A',
          );

          // Mount and load Bookshelf on Origin A, then keep it alive offstage.
          await tapMainTab(tester, '我的书架');
          await pumpUntil(
            tester,
            () => find.text('甲源收藏-1').evaluate().isNotEmpty,
            debugLabel: 'Bookshelf loaded Origin A',
          );
          await tapMainTab(tester, '首页');
          await tester.pumpAndSettle();

          final accountBeforeSwitch = accountRequests.length;
          final siteBeforeSwitch = siteRequests.length;

          // Switch mirror to unauthenticated Origin B while Bookshelf is kept alive offstage.
          final switched = await runRealAsync<bool>(
            tester,
            () => host_config.applyHostSelection(_originB, isCustom: false),
          );
          expect(switched, isTrue);

          await pumpUntil(
            tester,
            () =>
                login_state.loginState == login_state.LoginState.noLogin &&
                find.text('乙源首页作品-41000').evaluate().isNotEmpty,
            debugLabel: 'Origin B guest state & Home reloaded',
          );

          // Switch back to kept-alive Bookshelf tab.
          await tapMainTab(tester, '我的书架');
          await pumpUntil(
            tester,
            () =>
                find.byKey(favouriteGuestLoginPromptKey).evaluate().isNotEmpty,
            debugLabel: 'Bookshelf shows guest prompt on Origin B',
          );

          expect(find.text('登录后查看我的书架'), findsOneWidget);
          expect(find.text('甲源收藏-1'), findsNothing);
          expect(find.text('甲源精选'), findsNothing);
          expect(find.byKey(favouritePartitionSelectorKey), findsNothing);

          // Zero account requests fired after switching to unauthenticated Origin B.
          final postSwitchAccount = accountRequests.sublist(
            accountBeforeSwitch,
          );
          expect(postSwitchAccount, isEmpty);

          // All post-switch site requests target ONLY Origin B (zero Origin A calls).
          final postSwitchSite = siteRequests.sublist(siteBeforeSwitch);
          expect(postSwitchSite, isNotEmpty);
          expect(postSwitchSite.every((u) => u.host == _hostB), isTrue);

          // Strict origin cookie isolation across entire run.
          expect(
            accountRequests.every(
              (r) =>
                  r.url.host == _hostA &&
                  r.cookieHeader.contains(_cookieA) &&
                  !r.cookieHeader.contains(_cookieB),
            ),
            isTrue,
          );
          expect(rawHttpRequests, isEmpty);
          expect(tester.takeException(), isNull);

          await unmountAndDrain(tester);
        },
      );

      testWidgets(
        'kept-alive Bookshelf tab switching from logged-in Origin A to logged-in Origin B reloads Origin B, resets partition, and sends zero cross-origin requests',
        (tester) async {
          await initIsolatedAppStorage(tester, 'bookshelf_switch_authed_');
          final store = _MemorySessionStore();
          await store.writeCookie(_originA, _cookieA);
          await store.writeCookie(_originB, _cookieB);

          site.setSiteHttpClient(
            MockClient((request) async {
              siteRequests.add(request.url);
              if (request.url.path == '/') {
                final label = request.url.host == _hostB ? '乙源首页' : '甲源首页';
                return _utf8Html(_syntheticHomeHtml(label: label));
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );

          account.configureAccountServiceForTest(
            account.AccountService(
              store: store,
              client: MockClient((request) async {
                final cookie = request.headers['cookie'] ?? '';
                accountRequests.add(
                  _RecordedAccountRequest(
                    url: request.url,
                    cookieHeader: cookie,
                  ),
                );
                return _routeAccountResponse(
                  request: request,
                  cookieHeader: cookie,
                );
              }),
            ),
          );

          await runRealAsync<void>(tester, () => login_state.initLogin());
          expect(login_state.loginState, login_state.LoginState.success);
          expect(login_state.loginUserInfo?.nicename, 'AlphaReader');

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: const AppScreen(),
            ),
          );
          await pumpUntil(
            tester,
            () => find.text('甲源首页作品-41000').evaluate().isNotEmpty,
            debugLabel: 'Home loaded Origin A',
          );

          // Open Bookshelf on Origin A and choose Origin A partition 11.
          await tapMainTab(tester, '我的书架');
          await pumpUntil(
            tester,
            () => find.text('甲源收藏-1').evaluate().isNotEmpty,
            debugLabel: 'Bookshelf loaded Origin A all',
          );
          await tester.tap(
            find.byKey(favouritePartitionSelectorKey).hitTestable(),
          );
          await pumpUntil(
            tester,
            () => find
                .descendant(
                  of: find.byType(BottomSheet),
                  matching: find.text('甲源精选'),
                )
                .hitTestable()
                .evaluate()
                .isNotEmpty,
            debugLabel: 'Origin A partition sheet opened',
          );
          await tester.tap(
            find
                .descendant(
                  of: find.byType(BottomSheet),
                  matching: find.text('甲源精选'),
                )
                .hitTestable(),
          );
          await pumpUntil(
            tester,
            () => find.text('甲源精选本-11').evaluate().isNotEmpty,
            debugLabel: 'Origin A partition 11 loaded',
          );

          // Move back to Home tab so Bookshelf is kept alive offstage.
          await tapMainTab(tester, '首页');
          await tester.pumpAndSettle();

          final accountBeforeSwitch = accountRequests.length;
          final siteBeforeSwitch = siteRequests.length;

          // Switch mirror to logged-in Origin B.
          final switched = await runRealAsync<bool>(
            tester,
            () => host_config.applyHostSelection(_originB, isCustom: false),
          );
          expect(switched, isTrue);

          await pumpUntil(
            tester,
            () =>
                login_state.loginState == login_state.LoginState.success &&
                login_state.loginUserInfo?.nicename == 'BetaReader' &&
                find.text('乙源首页作品-41000').evaluate().isNotEmpty,
            debugLabel: 'Origin B authenticated and Home reloaded',
          );

          // Switch back to Bookshelf tab -> must show Origin B default ("全部")
          // list without any Origin A content or stale partition id 11.
          await tapMainTab(tester, '我的书架');
          await pumpUntil(
            tester,
            () => find.text('乙源收藏-1').evaluate().isNotEmpty,
            debugLabel: 'Bookshelf reloaded Origin B favorites',
          );

          expect(
            find.descendant(
              of: find.byKey(favouritePartitionSelectorKey),
              matching: find.text('全部'),
            ),
            findsOneWidget,
          );
          expect(find.text('乙源收藏-1'), findsOneWidget);
          expect(find.text('甲源收藏-1'), findsNothing);
          expect(find.text('甲源精选本-11'), findsNothing);
          expect(find.text('甲源精选'), findsNothing);

          // Partition selector must list ONLY Origin B partitions.
          await tester.tap(
            find.byKey(favouritePartitionSelectorKey).hitTestable(),
          );
          await pumpUntil(
            tester,
            () => find
                .descendant(
                  of: find.byType(BottomSheet),
                  matching: find.text('乙源书单'),
                )
                .hitTestable()
                .evaluate()
                .isNotEmpty,
            debugLabel: 'Origin B partition sheet opened',
          );
          expect(find.text('甲源精选'), findsNothing);
          await tester.tap(
            find
                .descendant(
                  of: find.byType(BottomSheet),
                  matching: find.text('乙源书单'),
                )
                .hitTestable(),
          );
          await pumpUntil(
            tester,
            () => find.text('乙源书单本-22').evaluate().isNotEmpty,
            debugLabel: 'Origin B partition 22 loaded',
          );

          // Verify zero cross-origin requests and zero cross-origin cookies.
          final postSwitchAccount = accountRequests.sublist(
            accountBeforeSwitch,
          );
          final postSwitchSite = siteRequests.sublist(siteBeforeSwitch);
          expect(postSwitchAccount, isNotEmpty);
          expect(postSwitchSite, isNotEmpty);
          expect(postSwitchAccount.every((r) => r.url.host == _hostB), isTrue);
          expect(postSwitchSite.every((u) => u.host == _hostB), isTrue);
          expect(
            postSwitchAccount.every(
              (r) =>
                  r.cookieHeader.contains(_cookieB) &&
                  !r.cookieHeader.contains(_cookieA),
            ),
            isTrue,
          );
          // Origin B must never be requested with Origin A's old partition id 11.
          expect(
            postSwitchAccount.any((r) => r.url.path.contains('-c-11')),
            isFalse,
          );
          expect(rawHttpRequests, isEmpty);
          expect(tester.takeException(), isNull);

          await unmountAndDrain(tester);
        },
      );

      testWidgets(
        'async stale Origin A favorites and partitions resolving after logout while Bookshelf is kept alive must not backfill',
        (tester) async {
          await initIsolatedAppStorage(tester, 'stale_after_logout_');
          final store = _MemorySessionStore();
          await store.writeCookie(_originA, _cookieA);

          final pendingOriginAFavCompleters = <Completer<http.Response>>[];

          site.setSiteHttpClient(
            MockClient((request) async {
              siteRequests.add(request.url);
              if (request.url.path == '/') {
                return _utf8Html(_syntheticHomeHtml(label: '甲源首页'));
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );

          account.configureAccountServiceForTest(
            account.AccountService(
              store: store,
              client: MockClient((request) async {
                final cookie = request.headers['cookie'] ?? '';
                accountRequests.add(
                  _RecordedAccountRequest(
                    url: request.url,
                    cookieHeader: cookie,
                  ),
                );
                if (request.url.host == _hostA &&
                    request.url.path == '/users-users_fav.html') {
                  final completer = Completer<http.Response>();
                  pendingOriginAFavCompleters.add(completer);
                  return completer.future;
                }
                return _routeAccountResponse(
                  request: request,
                  cookieHeader: cookie,
                );
              }),
            ),
          );

          await runRealAsync<void>(tester, () => login_state.initLogin());
          expect(login_state.loginState, login_state.LoginState.success);

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: const AppScreen(),
            ),
          );
          await pumpUntil(
            tester,
            () => find.text('甲源首页作品-41000').evaluate().isNotEmpty,
            debugLabel: 'Home loaded before delayed Bookshelf',
          );

          // Visit Bookshelf -> both _refreshPartitions() and ComicPager._fetch(1)
          // issue in-flight requests to Origin A and stay pending.
          await tapMainTab(tester, '我的书架');
          await pumpUntil(
            tester,
            () => pendingOriginAFavCompleters.length >= 2,
            debugLabel: 'Origin A partitions & list requests in-flight',
          );

          // Switch back to Home tab while Bookshelf stays alive with pending requests.
          await tapMainTab(tester, '首页');
          await tester.pump();

          // Log out while Origin A requests are still pending.
          await runRealAsync<void>(tester, () => login_state.logout());
          expect(login_state.loginState, login_state.LoginState.noLogin);
          await drainAsyncAndPump(tester, cycles: 2);

          // Complete all stale Origin A requests AFTER logout.
          for (final completer in pendingOriginAFavCompleters) {
            if (!completer.isCompleted) {
              completer.complete(
                _utf8Html(
                  _favoritesHtml(
                    userName: 'AlphaReader',
                    partitionId: 91,
                    partitionName: '甲源迟到分区',
                    comicId: 79001,
                    comicTitle: '甲源迟到旧漫-99',
                  ),
                ),
              );
            }
          }
          await drainAsyncAndPump(tester, cycles: 5);

          // Return to Bookshelf -> stale Origin A response must NOT backfill.
          await tapMainTab(tester, '我的书架');
          await pumpUntil(
            tester,
            () =>
                find.byKey(favouriteGuestLoginPromptKey).evaluate().isNotEmpty,
            debugLabel: 'Bookshelf stays on guest prompt after stale resolve',
          );
          expect(find.text('登录后查看我的书架'), findsOneWidget);
          expect(find.text('甲源迟到旧漫-99'), findsNothing);
          expect(find.text('甲源迟到分区'), findsNothing);
          expect(find.byKey(favouritePartitionSelectorKey), findsNothing);
          expect(rawHttpRequests, isEmpty);
          expect(tester.takeException(), isNull);

          await unmountAndDrain(tester);
        },
      );

      testWidgets(
        'async stale Origin A Home, favorites, and partition responses resolving after switching to Origin B must not backfill',
        (tester) async {
          await initIsolatedAppStorage(tester, 'stale_after_host_switch_');
          final store = _MemorySessionStore();
          await store.writeCookie(_originA, _cookieA);
          await store.writeCookie(_originB, _cookieB);

          final originAHomeCompleter = Completer<http.Response>();
          final pendingOriginAFavCompleters = <Completer<http.Response>>[];

          site.setSiteHttpClient(
            MockClient((request) async {
              siteRequests.add(request.url);
              if (request.url.path == '/') {
                if (request.url.host == _hostA &&
                    !originAHomeCompleter.isCompleted) {
                  return originAHomeCompleter.future;
                }
                return _utf8Html(_syntheticHomeHtml(label: '乙源首页新品'));
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );

          account.configureAccountServiceForTest(
            account.AccountService(
              store: store,
              client: MockClient((request) async {
                final cookie = request.headers['cookie'] ?? '';
                accountRequests.add(
                  _RecordedAccountRequest(
                    url: request.url,
                    cookieHeader: cookie,
                  ),
                );
                if (request.url.host == _hostA &&
                    request.url.path == '/users-users_fav.html') {
                  final completer = Completer<http.Response>();
                  pendingOriginAFavCompleters.add(completer);
                  return completer.future;
                }
                return _routeAccountResponse(
                  request: request,
                  cookieHeader: cookie,
                );
              }),
            ),
          );

          await runRealAsync<void>(tester, () => login_state.initLogin());
          expect(login_state.loginState, login_state.LoginState.success);

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: const AppScreen(),
            ),
          );
          await pumpUntil(
            tester,
            () => siteRequests.any((u) => u.host == _hostA && u.path == '/'),
            debugLabel: 'Origin A Home request in-flight',
          );

          // Open Bookshelf tab -> Origin A partitions & list requests hang in-flight.
          await tapMainTab(tester, '我的书架');
          await pumpUntil(
            tester,
            () => pendingOriginAFavCompleters.length >= 2,
            debugLabel: 'Origin A Bookshelf requests in-flight',
          );

          // Switch back to Home tab while both Home `/` and Bookshelf requests on
          // Origin A are still pending.
          await tapMainTab(tester, '首页');
          await tester.pump();

          final accountBeforeSwitch = accountRequests.length;
          final siteBeforeSwitch = siteRequests.length;

          // Switch to Origin B -> Origin B Home, login, partitions & list resolve promptly.
          final switched = await runRealAsync<bool>(
            tester,
            () => host_config.applyHostSelection(_originB, isCustom: false),
          );
          expect(switched, isTrue);

          await pumpUntil(
            tester,
            () =>
                login_state.loginState == login_state.LoginState.success &&
                login_state.loginUserInfo?.nicename == 'BetaReader' &&
                find.text('乙源首页新品作品-41000').evaluate().isNotEmpty,
            debugLabel: 'Origin B Home and auth resolved',
          );

          // Wait until Origin B favorites requests have also completed offstage.
          await tapMainTab(tester, '我的书架');
          await pumpUntil(
            tester,
            () => find.text('乙源收藏-1').evaluate().isNotEmpty,
            debugLabel:
                'Origin B Bookshelf resolved before stale responses arrive',
          );
          await tapMainTab(tester, '首页');
          await tester.pump();

          // NOW resolve all delayed Origin A responses (Home + Bookshelf partitions & list).
          originAHomeCompleter.complete(
            _utf8Html(_syntheticHomeHtml(label: '甲源迟到首页')),
          );
          for (final completer in pendingOriginAFavCompleters) {
            if (!completer.isCompleted) {
              completer.complete(
                _utf8Html(
                  _favoritesHtml(
                    userName: 'AlphaReader',
                    partitionId: 92,
                    partitionName: '甲源迟到书单',
                    comicId: 79002,
                    comicTitle: '甲源迟到收藏-99',
                  ),
                ),
              );
            }
          }
          await drainAsyncAndPump(tester, cycles: 6);

          // Home tab must still display ONLY Origin B content (no Origin A backfill).
          expect(find.text('乙源首页新品作品-41000'), findsOneWidget);
          expect(find.textContaining('甲源迟到首页'), findsNothing);

          // Bookshelf tab must still display ONLY Origin B comics & partitions.
          await tapMainTab(tester, '我的书架');
          await tester.pumpAndSettle();
          expect(find.text('乙源收藏-1'), findsOneWidget);
          expect(find.text('甲源迟到收藏-99'), findsNothing);

          await tester.tap(
            find.byKey(favouritePartitionSelectorKey).hitTestable(),
          );
          await pumpUntil(
            tester,
            () => find
                .descendant(
                  of: find.byType(BottomSheet),
                  matching: find.text('乙源书单'),
                )
                .hitTestable()
                .evaluate()
                .isNotEmpty,
            debugLabel: 'Origin B partition picker after stale resolve',
          );
          expect(find.text('甲源迟到书单'), findsNothing);
          expect(find.text('甲源精选'), findsNothing);

          // Dismiss sheet cleanly.
          await tester.tap(
            find
                .descendant(
                  of: find.byType(BottomSheet),
                  matching: find.text('全部'),
                )
                .hitTestable(),
          );
          await tester.pumpAndSettle();

          // Strict post-switch origin & cookie checks.
          final postSwitchAccount = accountRequests.sublist(
            accountBeforeSwitch,
          );
          final postSwitchSite = siteRequests.sublist(siteBeforeSwitch);
          expect(postSwitchAccount.every((r) => r.url.host == _hostB), isTrue);
          expect(postSwitchSite.every((u) => u.host == _hostB), isTrue);
          expect(
            postSwitchAccount.every(
              (r) =>
                  r.cookieHeader.contains(_cookieB) &&
                  !r.cookieHeader.contains(_cookieA),
            ),
            isTrue,
          );
          expect(rawHttpRequests, isEmpty);
          expect(tester.takeException(), isNull);

          await unmountAndDrain(tester);
        },
      );

      testWidgets(
        'async stale Origin A login verification resolving after switching to unauthenticated Origin B must not overwrite guest Bookshelf or fire favorites requests',
        (tester) async {
          await initIsolatedAppStorage(tester, 'stale_login_verify_');
          final store = _MemorySessionStore();
          await store.writeCookie(_originA, _cookieA);
          // No cookie for Origin B.

          final originALoginCompleter = Completer<http.Response>();

          site.setSiteHttpClient(
            MockClient((request) async {
              siteRequests.add(request.url);
              if (request.url.path == '/') {
                final label = request.url.host == _hostB ? '乙源首页' : '甲源首页';
                return _utf8Html(_syntheticHomeHtml(label: label));
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );

          account.configureAccountServiceForTest(
            account.AccountService(
              store: store,
              client: MockClient((request) async {
                final cookie = request.headers['cookie'] ?? '';
                accountRequests.add(
                  _RecordedAccountRequest(
                    url: request.url,
                    cookieHeader: cookie,
                  ),
                );
                if (request.url.host == _hostA &&
                    (request.url.path == '/users-login.html' ||
                        request.url.path == '/users.html')) {
                  return originALoginCompleter.future;
                }
                return _routeAccountResponse(
                  request: request,
                  cookieHeader: cookie,
                );
              }),
            ),
          );

          // Start Origin A login verification without awaiting; it hangs in-flight.
          unawaited(login_state.initLogin());
          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: const AppScreen(),
            ),
          );
          await pumpUntil(
            tester,
            () =>
                login_state.loginState == login_state.LoginState.logging &&
                accountRequests.any((r) => r.url.host == _hostA),
            debugLabel: 'Origin A login verification in-flight',
          );

          // Visit Bookshelf while verification is in-flight -> shows loading indicator.
          await tapMainTab(tester, '我的书架');
          await pumpUntil(
            tester,
            () => find.text('正在校验当前分流登录态...').evaluate().isNotEmpty,
            debugLabel: 'Bookshelf shows verifying state',
          );

          // Switch back to Home tab while Bookshelf is kept alive offstage.
          await tapMainTab(tester, '首页');
          await tester.pump();

          final accountBeforeSwitch = accountRequests.length;

          // Switch to unauthenticated Origin B -> immediately settles to noLogin.
          final switched = await runRealAsync<bool>(
            tester,
            () => host_config.applyHostSelection(_originB, isCustom: false),
          );
          expect(switched, isTrue);
          await pumpUntil(
            tester,
            () => login_state.loginState == login_state.LoginState.noLogin,
            debugLabel: 'Origin B settled to noLogin',
          );

          // Now complete Origin A's stale login verification with a 200 logged-in page.
          originALoginCompleter.complete(
            _utf8Html(_loggedInUserHtml('AlphaReader')),
          );
          await drainAsyncAndPump(tester, cycles: 5);

          // Stale login response must NOT overwrite Origin B guest state.
          expect(login_state.loginState, login_state.LoginState.noLogin);
          expect(login_state.loginUserInfo, isNull);

          await tapMainTab(tester, '我的书架');
          await pumpUntil(
            tester,
            () =>
                find.byKey(favouriteGuestLoginPromptKey).evaluate().isNotEmpty,
            debugLabel:
                'Bookshelf stays guest after stale login verification resolves',
          );
          expect(find.text('登录后查看我的书架'), findsOneWidget);
          expect(find.text('甲源收藏-1'), findsNothing);

          // Zero post-switch account requests and zero favorites requests overall.
          expect(accountRequests.sublist(accountBeforeSwitch), isEmpty);
          expect(
            accountRequests.where((r) => r.url.path.contains('users_fav')),
            isEmpty,
          );
          expect(rawHttpRequests, isEmpty);
          expect(tester.takeException(), isNull);

          await unmountAndDrain(tester);
        },
      );
    },
  );
}

http.Response _routeAccountResponse({
  required http.Request request,
  required String cookieHeader,
  bool includeNumericFolderFixture = false,
}) {
  final isOriginA = request.url.host == _hostA;
  final isOriginB = request.url.host == _hostB;
  if (!isOriginA && !isOriginB) {
    return _utf8Html('unexpected host', statusCode: 400);
  }
  final expectedCookie = isOriginA ? _cookieA : _cookieB;
  if (!cookieHeader.contains(expectedCookie)) {
    return _utf8Html(
      '<html><body><form action="/users-login.html">login required</form></body></html>',
    );
  }

  final userName = isOriginA ? 'AlphaReader' : 'BetaReader';
  if (request.url.path == '/users-login.html' ||
      request.url.path == '/users.html') {
    return _utf8Html(_loggedInUserHtml(userName));
  }

  if (isOriginA) {
    if (request.url.path == '/users-users_fav.html') {
      return _utf8Html(
        _favoritesHtml(
          userName: userName,
          partitionId: 11,
          partitionName: '甲源精选',
          comicId: 71001,
          comicTitle: '甲源收藏-1',
          includeNumericFolderFixture: includeNumericFolderFixture,
        ),
      );
    }
    if (includeNumericFolderFixture &&
        request.url.path == '/users-users_fav-c-42.html') {
      return _utf8Html(
        _favoritesHtml(
          userName: userName,
          partitionId: 42,
          partitionName: '1',
          comicId: 71042,
          comicTitle: '甲源数字收藏本-42',
        ),
      );
    }
    if (request.url.path == '/users-users_fav-c-11.html') {
      return _utf8Html(
        _favoritesHtml(
          userName: userName,
          partitionId: 11,
          partitionName: '甲源精选',
          comicId: 71011,
          comicTitle: '甲源精选本-11',
        ),
      );
    }
  } else {
    if (request.url.path == '/users-users_fav.html') {
      return _utf8Html(
        _favoritesHtml(
          userName: userName,
          partitionId: 22,
          partitionName: '乙源书单',
          comicId: 72001,
          comicTitle: '乙源收藏-1',
        ),
      );
    }
    if (request.url.path == '/users-users_fav-c-22.html') {
      return _utf8Html(
        _favoritesHtml(
          userName: userName,
          partitionId: 22,
          partitionName: '乙源书单',
          comicId: 72022,
          comicTitle: '乙源书单本-22',
        ),
      );
    }
  }

  return _utf8Html('not found: ${request.url.path}', statusCode: 404);
}

String _loggedInUserHtml(String userName) {
  return '<!doctype html><html><body>'
      '<p class="nikename_p">$userName</p>'
      '<a href="/users-users_fav.html">我的收藏</a>'
      '<a href="/?ctl=users&amp;act=logout">退出登錄</a>'
      '</body></html>';
}

String _favoritesHtml({
  required String userName,
  required int partitionId,
  required String partitionName,
  required int comicId,
  required String comicTitle,
  bool includeNumericFolderFixture = false,
}) {
  final numericFolderLink = includeNumericFolderFixture
      ? '<a href="/users-users_fav-c-42.html">1</a>'
      : '';
  // This case-variant paging alias is not a folder or an actual next page
  // in this single-page fixture. Detail separately covers explicit -page-2.
  final numericPaginationLink = includeNumericFolderFixture
      ? '<a href="/users-users_fav-c-99.html?Page=2">2</a>'
      : '';
  return '''
<!doctype html><html><body>
  <div class="user_name">$userName</div>
  <a href="/users-logout.html">退出登錄</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    <a href="/users-users_fav-c-$partitionId.html">$partitionName</a>
    $numericFolderLink
  </div>
  <ul class="fav_list">
    <li class="gallary_item">
      <a href="/photos-index-aid-$comicId.html" title="$comicTitle">
        <img src="//t4.cdn.example.test/data/t/$comicId/cover.webp" />
      </a>
      <a href="/users-fav_del-aid-${comicId + 10000}.html">删除</a>
    </li>
  </ul>
  <div class="paginator"><span class="thispage">1</span>$numericPaginationLink</div>
</body></html>
''';
}

String _syntheticHomeHtml({required String label}) {
  final items = StringBuffer();
  for (var i = 0; i < 4; i++) {
    final aid = 41000 + i;
    final title = '$label作品-$aid';
    items.writeln('''
<li class="li gallary_item">
  <div class="pic_box">
    <a href="/photos-index-aid-$aid.html" title="$title">
      <img alt="$title" src="//t4.cdn.example.test/data/t/4100/$i/cover_$aid.webp">
    </a>
  </div>
  <div class="info">
    <div class="title">
      <a href="/photos-index-aid-$aid.html" title="$title">$title</a>
    </div>
    <div class="info_col">2026-12-13, ${16 + i}張圖片</div>
  </div>
</li>
''');
  }
  return '''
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
        <ul class="cc">$items</ul>
      </div>
    </div>
  </div>
</body>
</html>
''';
}

String _syntheticListHtml({required String prefix, required int startId}) {
  final items = StringBuffer();
  for (var i = 1; i <= 4; i++) {
    final id = startId + i;
    items.writeln('''
<li class="li gallary_item">
  <div class="pic_box">
    <a href="/photos-index-aid-$id.html" title="$prefix-$i">
      <img src="https://t4.cdn.example.test/data/t/$id/cover.webp" />
    </a>
  </div>
  <div class="info">
    <div class="title"><a href="/photos-index-aid-$id.html">$prefix-$i</a></div>
  </div>
</li>
''');
  }
  return '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap"><ul class="cc">$items</ul></div>
  <div class="f_left paginator"><span class="thispage">1</span></div>
</body>
</html>
''';
}

String _readerPagesHtml({required int aid, required List<String> urls}) {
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

http.Response _utf8Html(
  String body, {
  int statusCode = 200,
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: <String, String>{
      'content-type': 'text/html; charset=utf-8',
      ...headers,
    },
  );
}

int _sliderValue(WidgetTester tester) {
  final slider = tester.widget<FlutterSlider>(find.byType(FlutterSlider));
  return (slider.values.first as num).round();
}

String _bottomPageIndicatorText(WidgetTester tester) {
  final text = tester.widget<Text>(
    find.byKey(const ValueKey<String>('reader_bottom_page_indicator')),
  );
  return text.data ?? '';
}

Future<void> _dragHorizontalSliderToFraction(
  WidgetTester tester,
  double fraction,
) async {
  final sliderFinder = find.byType(FlutterSlider);
  final sliderRect = tester.getRect(sliderFinder);
  final handlerFinder = find.descendant(
    of: sliderFinder,
    matching: find.byKey(const Key('rightHandler')),
  );
  final start = tester.getCenter(handlerFinder);
  final targetX =
      sliderRect.left + sliderRect.width * fraction.clamp(0.02, 0.98);
  final gesture = await tester.startGesture(start);
  await tester.pump();
  const steps = 8;
  final dx = (targetX - start.dx) / steps;
  for (var i = 0; i < steps; i++) {
    await gesture.moveBy(Offset(dx, 0));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 120));
}

Future<void> _seedCompletedOfflineDownload({
  required int comicId,
  required String title,
  required int pageCount,
  required String host,
}) async {
  final downloadsRoot = Directory(
    p.join(dataDir.path, 'downloads', '$comicId'),
  );
  await downloadsRoot.create(recursive: true);

  final coverRel = p.join('downloads', '$comicId', 'cover.png');
  final coverFile = File(p.join(dataDir.path, coverRel));
  await coverFile.writeAsBytes(
    _createTestPng(width: 8, height: 12, seed: comicId),
    flush: true,
  );

  final nowMs = DateTime.now().millisecondsSinceEpoch;
  await db.insert('downloads', <String, Object?>{
    'id': comicId,
    'host': host,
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
      _createTestPng(width: 8, height: 12, seed: comicId + i + 1),
      flush: true,
    );
    await db.insert('download_pages', <String, Object?>{
      'comic_id': comicId,
      'page_index': i,
      'width': 8,
      'height': 12,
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

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> _entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return _entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    _entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _entries.remove(account.normalizeHttpsOrigin(origin));
  }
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
