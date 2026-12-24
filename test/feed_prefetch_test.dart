import 'dart:async';
import 'dart:convert' show ascii, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/components/feed_prefetch_controller.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/rank_screen.dart';

const String _testHost = 'https://www.wnacg.buzz';
const String _cdnBase = 'https://t4.wnimg2.cfd/data/feed';

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{
      'content-type': 'text/html; charset=utf-8',
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;
  late Uint8List samplePng;
  late Zone realZone;

  Future<void> realDelay(Duration duration) {
    if (duration <= Duration.zero) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    realZone.run(() {
      Timer(duration, () {
        if (!completer.isCompleted) {
          completer.complete();
        }
      });
    });
    return completer.future;
  }

  setUpAll(() {
    samplePng = _createTestPng(width: 12, height: 16, seed: 7);
  });

  Future<Directory> initEnv(
    WidgetTester tester,
    String suffix, {
    PagerControllerMode controllerMode = PagerControllerMode.stream,
    PagerViewMode viewMode = PagerViewMode.cover,
    int columns = 3,
    _ControllableImageNetwork? imageNetwork,
    int maxConcurrentDownloads = cache.defaultMaxConcurrentDownloads,
    FeedNetworkKind networkKind = FeedNetworkKind.wifi,
  }) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_feed_prefetch_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory');
    }
    tempDirs.add(dir);
    await tester.runAsync(() async {
      await initStorage(root: dir.path);
      await writeProperty('host', _testHost);
      await writeProperty('pager_controller_mode', controllerMode.toString());
      await writeProperty('pager_view_mode', viewMode.toString());
      await writeProperty('pager_column_number', '$columns');
      await writeProperty('show_viewed_mark', 'false');
      await host_config.initHost();
      await initTheme();
      await initVersion();
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initDownloadThreadCount();
      await initContentConvert();
      await feedNetwork.ensureInitialized();
    });
    feedNetwork.debugSetKind(networkKind);
    clearResolvedImageMemoryCache();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    cache.resetImageCacheForTest();
    if (imageNetwork != null) {
      cache.configureImageCacheForTest(
        httpClientFactory: imageNetwork.createClient,
        maxConcurrentDownloads: maxConcurrentDownloads,
        connectionTimeout: const Duration(seconds: 5),
        requestTimeout: const Duration(seconds: 5),
      );
    }
    return dir;
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 10),
    String Function()? debugInfo,
  }) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < timeout) {
      await tester.pump();
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await tester.pump(const Duration(milliseconds: 16));
      if (predicate()) return;
    }
    fail(
      'Condition not met within ${timeout.inMilliseconds}ms. '
      '${debugInfo?.call() ?? ''}',
    );
  }

  /// Waits in bounded real time while pumping zero-duration frames so disk and
  /// decode completions can arrive via runAsync without fake-clock timers
  /// firing ahead of real cache I/O (which would abort a prefetch as timed out).
  Future<void> pumpUntilRealIo(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 5),
    String Function()? debugInfo,
  }) async {
    final sw = Stopwatch()..start();
    while (true) {
      await tester.pump();
      if (predicate()) return;
      if (sw.elapsed >= timeout) {
        fail(
          'Condition not met within ${timeout.inMilliseconds}ms. '
          '${debugInfo?.call() ?? ''}',
        );
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
  }

  /// 有界推进若干帧，替代依赖无限 ticker 停止的 pumpAndSettle。
  Future<void> pumpBounded(
    WidgetTester tester, {
    int frames = 8,
    Duration step = const Duration(milliseconds: 50),
    Duration realStep = const Duration(milliseconds: 2),
  }) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(step);
      await tester.runAsync(() => Future<void>.delayed(realStep));
    }
    await tester.pump();
  }

  Future<void> unmountAndDrain(
    WidgetTester tester, {
    _ControllableImageNetwork? net,
  }) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 6; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(seconds: 6));
      if (net != null && net._activeConcurrency == 0 && i >= 2) {
        break;
      }
    }
    clearResolvedImageMemoryCache();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  /// Drains the shared feed network subscription inside the live widget test
  /// zone so its cancel/listen chain cannot stay FakeAsync-bound when tearDown
  /// awaits the singleton after the test zone has ended.
  Future<void> resetSharedFeedNetwork(WidgetTester tester) async {
    debugPrint('feed_cleanup_reset_begin');
    var settled = false;
    Object? failure;
    StackTrace? failureStack;
    await tester.runAsync(() {
      unawaited(
        feedNetwork.debugResetForTest().then<void>(
          (_) {
            settled = true;
          },
          onError: (Object error, StackTrace stack) {
            failure = error;
            failureStack = stack;
            settled = true;
          },
        ),
      );
      return Future<void>.value();
    });
    final sw = Stopwatch()..start();
    const timeout = Duration(seconds: 10);
    while (!settled && sw.elapsed < timeout) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
    }
    await tester.pump();
    if (!settled) {
      fail(
        'feedNetwork.debugResetForTest did not settle within '
        '${timeout.inMilliseconds}ms',
      );
    }
    if (failure != null) {
      Error.throwWithStackTrace(failure!, failureStack!);
    }
    debugPrint('feed_cleanup_reset_done');
  }

  setUp(() async {
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    await feedNetwork.debugResetForTest();
    realZone = Zone.current;
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectDirectHttpOverrides();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
    resetContentConvertForTest();
    clearResolvedImageMemoryCache();
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() async {
    feedNetwork.debugSetKind(null);
    await feedNetwork.debugResetForTest();
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    cache.resetImageCacheForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    login_state.resetLoginStateForTest();
    resetContentConvertForTest();
    clearResolvedImageMemoryCache();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    for (final dir in List<Directory>.from(tempDirs)) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('Unit: cache.dart priority, promotion, dedup & cancellation', () {
    test(
      'visible request preempts queued prefetch, promotes in-flight prefetch, deduplicates, and cancels queued prefetch with zero HTTP calls',
      () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_cache_prio_');
        tempDirs.add(dir);
        await initStorage(root: dir.path);

        final net = _ControllableImageNetwork(defaultBytes: samplePng);
        final gates = <String, Completer<void>>{
          'p1': Completer<void>(),
          'p2': Completer<void>(),
          'p3': Completer<void>(),
          'p4': Completer<void>(),
          'v1': Completer<void>(),
        };
        final startedOrder = <String>[];

        net.onRequest = (Uri uri) async {
          final name = uri.pathSegments.last.split('.').first;
          startedOrder.add(name);
          await gates[name]?.future;
          return _FakeImageResponse.ok(samplePng);
        };

        // Total 2 permits -> prefetch capped at 1, reserving 1 permit for visible!
        cache.configureImageCacheForTest(
          httpClientFactory: net.createClient,
          maxConcurrentDownloads: 2,
        );

        final tok1 = cache.ImageRequestCancelToken();
        final tok2 = cache.ImageRequestCancelToken();
        final tok3 = cache.ImageRequestCancelToken();
        final tok4 = cache.ImageRequestCancelToken();

        final fP1 = cache.cacheImage(
          host: _testHost,
          url: '$_cdnBase/p1.png',
          ignoreFormat: true,
          priority: cache.ImageLoadPriority.prefetch,
          cancelToken: tok1,
        );
        final fP2 = cache.cacheImage(
          host: _testHost,
          url: '$_cdnBase/p2.png',
          ignoreFormat: true,
          priority: cache.ImageLoadPriority.prefetch,
          cancelToken: tok2,
        );
        final fP3 = cache.cacheImage(
          host: _testHost,
          url: '$_cdnBase/p3.png',
          ignoreFormat: true,
          priority: cache.ImageLoadPriority.prefetch,
          cancelToken: tok3,
        );
        final fP4 = cache.cacheImage(
          host: _testHost,
          url: '$_cdnBase/p4.png',
          ignoreFormat: true,
          priority: cache.ImageLoadPriority.prefetch,
          cancelToken: tok4,
        );

        await Future<void>.delayed(const Duration(milliseconds: 25));
        // Only 1 prefetch started because prefetch reserves 1 slot for visible!
        expect(startedOrder, equals(<String>['p1']));

        // Cancel p3 & p4 while still queued -> must NEVER hit network!
        tok3.cancel();
        tok4.cancel();
        await expectLater(
          fP3,
          throwsA(isA<cache.ImageRequestCancelledException>()),
        );
        await expectLater(
          fP4,
          throwsA(isA<cache.ImageRequestCancelledException>()),
        );

        // Now request visible v1 -> starts IMMEDIATELY using reserved visible slot!
        final fV1 = cache.cacheImage(
          host: _testHost,
          url: '$_cdnBase/v1.png',
          ignoreFormat: true,
          priority: cache.ImageLoadPriority.visible,
        );
        await Future<void>.delayed(const Duration(milliseconds: 25));
        expect(startedOrder, equals(<String>['p1', 'v1']));

        // Promote queued p2 by requesting it as visible -> deduplicates into 1 flight!
        final fP2Visible = cache.cacheImage(
          host: _testHost,
          url: '$_cdnBase/p2.png',
          ignoreFormat: true,
          priority: cache.ImageLoadPriority.visible,
        );
        // Cancel the original prefetch token for p2 -> visible waiter MUST NOT cancel!
        tok2.cancel();
        await expectLater(
          fP2,
          throwsA(isA<cache.ImageRequestCancelledException>()),
        );

        gates['v1']!.complete();
        await fV1;
        await Future<void>.delayed(const Duration(milliseconds: 25));
        // p2 runs immediately after v1 releases permit, even though p1 is still running!
        expect(startedOrder, equals(<String>['p1', 'v1', 'p2']));

        gates['p2']!.complete();
        final resP2 = await fP2Visible;
        expect(File(resP2.localPath).existsSync(), isTrue);

        gates['p1']!.complete();
        await fP1;

        // Exact request counts: p1=1, v1=1, p2=1, p3=0, p4=0!
        expect(net.countFor('p1.png'), 1);
        expect(net.countFor('v1.png'), 1);
        expect(net.countFor('p2.png'), 1);
        expect(net.countFor('p3.png'), 0);
        expect(net.countFor('p4.png'), 0);

        // Subsequent cache hit for p2 makes 0 network calls!
        var hitFromNetwork = true;
        await cache.cacheImage(
          host: _testHost,
          url: '$_cdnBase/p2.png',
          ignoreFormat: true,
          onMetric: (m) => hitFromNetwork = m.fromNetwork,
        );
        expect(hitFromNetwork, isFalse);
        expect(net.countFor('p2.png'), 1);
      },
    );
  });

  group('Controllable-delay simulation: Before vs After (Fast & Slow networks)', () {
    Future<_BenchmarkResult> runScrollBenchmark(
      WidgetTester tester, {
      required String label,
      required bool prefetchEnabled,
      required Duration pageDelay,
      required Duration coverDelay,
    }) async {
      final net = _ControllableImageNetwork(
        defaultBytes: samplePng,
        defaultDelay: coverDelay,
        delayFn: realDelay,
      );
      await initEnv(
        tester,
        'bench_${label}_${prefetchEnabled ? "after" : "before"}_',
        controllerMode: PagerControllerMode.stream,
        viewMode: PagerViewMode.cover,
        columns: 3,
        imageNetwork: net,
      );

      final pageRequests = <int>[];
      final pageStartOffsets = <int, double>{};
      final pageFinishTimes = <int, int>{};
      final clock = Stopwatch()..start();

      // 3 pages x 12 items = 36 comics (matching real wnacg 12 comics/page;
      // 4 rows/page on 360x380 -> 640px height, viewport ~350px, maxScrollExtent ~290px).
      List<ComicSimple> buildComics(int page) {
        final base = (page - 1) * 12;
        return List<ComicSimple>.generate(
          12,
          (i) => ComicSimple(
            id: 1000 + base + i,
            cover: '$_cdnBase/${label}_p${page}_i$i.png',
            title: 'Comic $page-$i',
            favouriteId: 0,
          ),
        );
      }

      tester.view.physicalSize = const Size(360, 380);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: Scaffold(
            body: ComicPager(
              showViewedMark: false,
              prefetchConfig: FeedPrefetchConfig(enabled: prefetchEnabled),
              onPage: (page) async {
                pageRequests.add(page);
                final scrollables = find.byType(Scrollable).evaluate();
                if (scrollables.isNotEmpty) {
                  final pos = tester
                      .state<ScrollableState>(find.byType(Scrollable).first)
                      .position;
                  pageStartOffsets[page] = pos.pixels;
                }
                await realDelay(pageDelay);
                pageFinishTimes[page] = clock.elapsedMilliseconds;
                return FetchComicResult(
                  comics: buildComics(page),
                  currentPage: page,
                  maxPage: 3,
                );
              },
            ),
          ),
        ),
      );

      // Wait for page 1 to load.
      await pumpUntil(
        tester,
        () => find.text('已加载 1 / 3 页').evaluate().isNotEmpty,
      );

      // Cold start / idle check: stay idle for 120ms -> MUST NOT fetch page 2!
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 120)),
      );
      await tester.pump();
      final coldStartPages = List<int>.of(pageRequests);

      // Let initial visible covers settle.
      await pumpUntil(
        tester,
        () => debugHasResolvedImageInMemoryCache(
          '$_cdnBase/${label}_p1_i0.png',
        ),
        timeout: const Duration(seconds: 5),
        debugInfo: () {
          final cacheDir = Directory('${dataDir.path}/image_cache');
          final files = cacheDir.existsSync() ? cacheDir.listSync().length : -1;
          return 'STAGE_P1_I0: netReqs=${net.totalRequests} active=${net._activeConcurrency} '
              'i0Reqs=${net.countFor("${label}_p1_i0.png")} cachedFiles=$files '
              'errs=${find.byIcon(Icons.error_outline).evaluate().length} '
              'loading=${find.byIcon(Icons.downloading).evaluate().length} '
              'imgs=${find.byType(Image).evaluate().length}';
        },
      );
      await tester.runAsync(
        () => Future<void>.delayed(
          coverDelay * 2 + const Duration(milliseconds: 120),
        ),
      );
      await tester.pump();

      final scrollableFinder = find.byType(Scrollable).first;
      final page1MaxExtent =
          tester.state<ScrollableState>(scrollableFinder).position.maxScrollExtent;

      // Progressive human-like scrolling down page 1 (stops >140px BEFORE bottom).
      await tester.drag(scrollableFinder, const Offset(0, -110));
      await tester.pump();

      final p2Cover0 = '$_cdnBase/${label}_p2_i0.png';
      final p1BottomCover = '$_cdnBase/${label}_p1_i9.png';

      if (prefetchEnabled) {
        // Wait for background prefetch of page 2 and its first cover to complete
        // BEFORE the user even reaches the bottom of page 1!
        await pumpUntil(
          tester,
          () =>
              pageFinishTimes.containsKey(2) &&
              debugHasResolvedImageInMemoryCache(p1BottomCover) &&
              debugHasResolvedImageInMemoryCache(p2Cover0),
          timeout: const Duration(seconds: 15),
        );
      } else {
        await tester.runAsync(
          () => Future<void>.delayed(
            pageDelay + coverDelay + const Duration(milliseconds: 80),
          ),
        );
        await tester.pump();
      }

      // Check whether page 2 & upcoming covers were warmed BEFORE arriving at bottom.
      final p1BottomCoverWarmedBeforeArrival =
          debugHasResolvedImageInMemoryCache(p1BottomCover);
      final p2FirstCoverWarmedBeforeArrival =
          debugHasResolvedImageInMemoryCache(p2Cover0);

      // Now scroll to bottom and measure wait until page 2 is loaded!
      final bottomArrivalSw = Stopwatch()..start();
      await tester.drag(scrollableFinder, const Offset(0, -320));
      await tester.pump();

      var sawBottomSpinner =
          find.byType(CupertinoActivityIndicator).evaluate().isNotEmpty;

      await pumpUntil(
        tester,
        () {
          if (find.byType(CupertinoActivityIndicator).evaluate().isNotEmpty) {
            sawBottomSpinner = true;
          }
          return find.text('已加载 2 / 3 页').evaluate().isNotEmpty;
        },
        timeout: const Duration(seconds: 15),
      );
      final page2WaitMs = bottomArrivalSw.elapsedMilliseconds;

      // Scroll slightly further so page 2's first row enters the viewport, and
      // measure cover readiness wait for p2Cover0!
      final coverWaitSw = Stopwatch()..start();
      await tester.drag(scrollableFinder, const Offset(0, -200));
      await tester.pump();
      await pumpUntil(
        tester,
        () => debugHasResolvedImageInMemoryCache(p2Cover0),
        timeout: const Duration(seconds: 15),
        debugInfo: () {
          final pos = tester.state<ScrollableState>(scrollableFinder).position;
          final mountedUrls = tester
              .widgetList<ComicImage>(find.byType(ComicImage))
              .map((w) => w.url.split('/').last)
              .toList();
          final cacheDir = Directory('${dataDir.path}/image_cache');
          final cachedFiles = cacheDir.existsSync()
              ? cacheDir
                  .listSync()
                  .map((e) => e.path.split(Platform.pathSeparator).last)
                  .toList()
              : <String>[];
          return 'prefetch=$prefetchEnabled pixels=${pos.pixels} max=${pos.maxScrollExtent} '
              'vp=${pos.viewportDimension} mounted=$mountedUrls '
              'netReqs=${net.totalRequests} active=${net._activeConcurrency} '
              'p2Cov0Reqs=${net.countFor("${label}_p2_i0.png")} '
              'cachedCount=${cachedFiles.length} sampleFiles=${cachedFiles.take(6).toList()} '
              'errs=${find.byIcon(Icons.error_outline).evaluate().length} '
              'loading=${find.byIcon(Icons.downloading).evaluate().length} '
              'imgs=${find.byType(Image).evaluate().length}';
        },
      );
      final p2CoverWaitMs = coverWaitSw.elapsedMilliseconds;

      final result = _BenchmarkResult(
        label: label,
        prefetchEnabled: prefetchEnabled,
        coldStartPages: coldStartPages,
        pageRequests: List<int>.of(pageRequests),
        page2StartOffset: pageStartOffsets[2] ?? -1,
        page1MaxExtent: page1MaxExtent,
        page2ArrivalWaitMs: page2WaitMs,
        p2CoverArrivalWaitMs: p2CoverWaitMs,
        sawBottomSpinner: sawBottomSpinner,
        p1BottomCoverWarmedBeforeArrival: p1BottomCoverWarmedBeforeArrival,
        p2FirstCoverWarmedBeforeArrival: p2FirstCoverWarmedBeforeArrival,
        totalCoverHttpRequests: net.totalRequests,
        duplicateCoverHttpRequests: net.duplicateRequestCount,
        peakCoverConcurrency: net.peakConcurrency,
      );

      await unmountAndDrain(tester);
      return result;
    }

    testWidgets(
      'Fast network (page=100ms, cover=50ms): prefetch beats arrival, eliminates bottom & cover wait without extra cold-start/duplicate requests',
      (tester) async {
        final before = await runScrollBenchmark(
          tester,
          label: 'fast',
          prefetchEnabled: false,
          pageDelay: const Duration(milliseconds: 100),
          coverDelay: const Duration(milliseconds: 50),
        );
        final after = await runScrollBenchmark(
          tester,
          label: 'fast',
          prefetchEnabled: true,
          pageDelay: const Duration(milliseconds: 100),
          coverDelay: const Duration(milliseconds: 50),
        );

        debugPrint('FAST BEFORE: $before');
        debugPrint('FAST AFTER : $after');

        // 冷启动：关闭预取的基线不自动续取；显式 Wi-Fi 前台仅受控续取相邻第 2 页。
        expect(before.coldStartPages, equals(<int>[1]));
        expect(after.coldStartPages, equals(<int>[1, 2]));

        // Prefetch started WELL BEFORE reaching bottom (pixels + 100 < maxScrollExtent)!
        expect(after.page2StartOffset, greaterThanOrEqualTo(0));
        expect(after.page2StartOffset + 100, lessThan(after.page1MaxExtent));

        // Bottom arrival wait dramatically drops vs baseline (no spinner wait!).
        expect(before.page2ArrivalWaitMs, greaterThanOrEqualTo(80));
        expect(after.page2ArrivalWaitMs, lessThan(before.page2ArrivalWaitMs));
        expect(after.sawBottomSpinner, isFalse);

        // Upcoming covers warmed BEFORE arrival -> 0ms network cover wait!
        expect(after.p1BottomCoverWarmedBeforeArrival, isTrue);
        expect(after.p2FirstCoverWarmedBeforeArrival, isTrue);
        expect(before.p2FirstCoverWarmedBeforeArrival, isFalse);
        expect(after.p2CoverArrivalWaitMs, lessThan(before.p2CoverArrivalWaitMs));

        // 精确计数：第 2 页仅请求一次，不预取第 3 页；封面零重复请求。
        expect(after.pageRequests, equals(<int>[1, 2]));
        expect(after.duplicateCoverHttpRequests, 0);
      },
    );

    testWidgets(
      'Slow network (page=340ms, cover=160ms): adaptive lead starts early, cuts bottom & cover wait and respects concurrency cap',
      (tester) async {
        final before = await runScrollBenchmark(
          tester,
          label: 'slow',
          prefetchEnabled: false,
          pageDelay: const Duration(milliseconds: 340),
          coverDelay: const Duration(milliseconds: 160),
        );
        final after = await runScrollBenchmark(
          tester,
          label: 'slow',
          prefetchEnabled: true,
          pageDelay: const Duration(milliseconds: 340),
          coverDelay: const Duration(milliseconds: 160),
        );

        debugPrint('SLOW BEFORE: $before');
        debugPrint('SLOW AFTER : $after');

        expect(before.coldStartPages, equals(<int>[1]));
        expect(after.coldStartPages, equals(<int>[1, 2]));
        expect(after.page2StartOffset + 100, lessThan(after.page1MaxExtent));
        expect(before.page2ArrivalWaitMs, greaterThanOrEqualTo(280));
        expect(after.page2ArrivalWaitMs, lessThan(before.page2ArrivalWaitMs));
        expect(after.sawBottomSpinner, isFalse);
        expect(after.p1BottomCoverWarmedBeforeArrival, isTrue);
        expect(after.p2FirstCoverWarmedBeforeArrival, isTrue);
        expect(before.p2FirstCoverWarmedBeforeArrival, isFalse);
        expect(after.p2CoverArrivalWaitMs, lessThan(before.p2CoverArrivalWaitMs));
        expect(after.pageRequests, equals(<int>[1, 2]));
        expect(after.duplicateCoverHttpRequests, 0);
        expect(
          after.peakCoverConcurrency,
          lessThanOrEqualTo(cache.defaultMaxConcurrentDownloads),
        );
      },
    );
  });

  group('Network gate: Wi-Fi adjacent-page warm-up, mobile/unknown conservative', () {
    testWidgets(
      'Wi-Fi continues exactly one adjacent page after covers are ready; mobile/offline/other stay idle',
      (tester) async {
        final net = _ControllableImageNetwork(defaultBytes: samplePng);
        await initEnv(
          tester,
          'network_gate_',
          controllerMode: PagerControllerMode.stream,
          viewMode: PagerViewMode.cover,
          columns: 3,
          imageNetwork: net,
          networkKind: FeedNetworkKind.mobile,
        );
        final requested = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                onPage: (page) async {
                  requested.add(page);
                  return FetchComicResult(
                    comics: List<ComicSimple>.generate(
                      12,
                      (i) => ComicSimple(
                        id: page * 100 + i,
                        cover: '$_cdnBase/gate_p${page}_i$i.png',
                        title: 'G$page-$i',
                        favouriteId: 0,
                      ),
                    ),
                    currentPage: page,
                    maxPage: 3,
                  );
                },
              ),
            ),
          ),
        );

        await pumpUntil(
          tester,
          () => find.text('已加载 1 / 3 页').evaluate().isNotEmpty,
        );
        await pumpUntil(
          tester,
          () => debugHasResolvedImageInMemoryCache('$_cdnBase/gate_p1_i0.png'),
          timeout: const Duration(seconds: 5),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)),
        );
        await tester.pump();
        expect(requested, equals(<int>[1]));
        expect(net.countFor('gate_p2_i0.png'), 0);

        for (final kind in <FeedNetworkKind>[
          FeedNetworkKind.other,
          FeedNetworkKind.offline,
        ]) {
          feedNetwork.debugSetKind(kind);
          await pumpBounded(tester, frames: 4);
          expect(requested, equals(<int>[1]));
          expect(net.countFor('gate_p2_i0.png'), 0);
        }

        feedNetwork.debugSetKind(FeedNetworkKind.wifi);
        await tester.pump();
        await pumpUntilRealIo(
          tester,
          () =>
              requested.contains(2) &&
              debugHasResolvedImageInMemoryCache('$_cdnBase/gate_p2_i0.png'),
          timeout: const Duration(seconds: 5),
          debugInfo: () =>
              'requested=$requested '
              'p2cov=${net.countFor('gate_p2_i0.png')} '
              'scheduled=${tester.binding.hasScheduledFrame}',
        );
        await pumpBounded(tester, frames: 4);
        expect(requested, equals(<int>[1, 2]));
        expect(net.countFor('gate_p2_i0.png'), 1);

        await unmountAndDrain(tester, net: net);
      },
    );
  });

  group('In-flight dedup, official order, comic-id dedup & last-page boundary', () {
    testWidgets(
      'reuses in-flight page prefetch when reaching bottom, deduplicates overlapping comic IDs in official order, and stops at maxPage',
      (tester) async {
        final net = _ControllableImageNetwork(defaultBytes: samplePng);
        await initEnv(tester, 'dedup_order_', imageNetwork: net);

        final page2Completer = Completer<FetchComicResult>();
        final requestedPages = <int>[];

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                onPage: (page) {
                  requestedPages.add(page);
                  if (page == 1) {
                    return Future<FetchComicResult>.value(
                      FetchComicResult(
                        comics: List<ComicSimple>.generate(
                          15,
                          (i) => ComicSimple(
                            id: 100 + i,
                            cover: '$_cdnBase/ord_1_$i.png',
                            title: 'Item ${100 + i}',
                            favouriteId: 0,
                          ),
                        ),
                        currentPage: 1,
                        maxPage: 2,
                      ),
                    );
                  }
                  if (page == 2) {
                    return page2Completer.future;
                  }
                  fail('Must never request page beyond maxPage (got $page)');
                },
              ),
            ),
          ),
        );

        await pumpUntil(
          tester,
          () => find.text('已加载 1 / 2 页').evaluate().isNotEmpty,
        );

        final scrollable = find.byType(Scrollable).first;
        // Scroll into the prefetch zone (still well above bottom) -> triggers page 2 prefetch.
        await tester.drag(scrollable, const Offset(0, -650));
        await tester.pump();
        expect(requestedPages, equals(<int>[1, 2]));

        // User scrolls all the way to bottom while page 2 is still in-flight!
        await tester.drag(scrollable, const Offset(0, -1200));
        await tester.pump();
        // In-flight dedup: STILL only ONE request for page 2!
        expect(requestedPages, equals(<int>[1, 2]));

        // Complete page 2 with overlapping IDs 113, 114 (shifted from page 1) + new 115..117.
        page2Completer.complete(
          const FetchComicResult(
            comics: [
              ComicSimple(id: 113, cover: '$_cdnBase/ord_1_13.png', title: 'Dup 113', favouriteId: 0),
              ComicSimple(id: 114, cover: '$_cdnBase/ord_1_14.png', title: 'Dup 114', favouriteId: 0),
              ComicSimple(id: 115, cover: '$_cdnBase/ord_2_15.png', title: 'New 115', favouriteId: 0),
              ComicSimple(id: 116, cover: '$_cdnBase/ord_2_16.png', title: 'New 116', favouriteId: 0),
              ComicSimple(id: 117, cover: '$_cdnBase/ord_2_17.png', title: 'New 117', favouriteId: 0),
            ],
            currentPage: 2,
            maxPage: 2,
          ),
        );

        await pumpUntil(
          tester,
          () => find.text('已加载 2 / 2 页').evaluate().isNotEmpty,
        );

        // Overscroll past end of page 2 -> must NEVER request page 3!
        await tester.drag(scrollable, const Offset(0, -1200));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        expect(requestedPages, equals(<int>[1, 2]));

        // Verify exact count & official order (15 original + 3 unique new = 18 items, no duplicate 113/114).
        final grid = tester.widget<GridView>(find.byType(GridView));
        expect(grid.childrenDelegate.estimatedChildCount, 18);

        await unmountAndDrain(tester);
      },
    );
  });

  group('Lifecycle cancellation, tab/rank switch, route cover, background & jump', () {
    testWidgets(
      'AppScreen tab switch, RankScreen sub-tab switch, route cover & app pause cancel queued prefetch, ignore stale results, and preserve scroll position',
      (tester) async {
        final imageNet = _ControllableImageNetwork(defaultBytes: samplePng);
        final holdCoverGate = Completer<void>();
        final heldCoverUrls = <String>[];

        imageNet.onRequest = (Uri uri) async {
          if (uri.path.contains('updates_p1_i')) {
            heldCoverUrls.add(uri.pathSegments.last);
            await holdCoverGate.future;
          }
          return _FakeImageResponse.ok(samplePng);
        };

        await initEnv(
          tester,
          'lifecycle_tabs_',
          controllerMode: PagerControllerMode.stream,
          viewMode: PagerViewMode.info,
          columns: 1,
          imageNetwork: imageNet,
          maxConcurrentDownloads: 2,
        );

        final updatesPage2Completer = Completer<http.Response>();
        final dayRankPage2Completer = Completer<http.Response>();
        var updatesPage2Attempts = 0;
        final sitePaths = <String>[];
        // BrowserScreen keys its ComicPager by site/tag/cate; scope readiness
        // and scroll lookup to this stable site key instead of a list row.
        final updatesPager = find.byKey(
          ValueKey<String>('${host_config.host}::'),
        );
        final updatesScrollable = find.descendant(
          of: updatesPager,
          matching: find.byType(Scrollable),
        );

        site.setSiteHttpClient(
          MockClient((request) async {
            sitePaths.add(request.url.path);
            if (request.url.path == '/') {
              return _utf8Html(_minimalHomeHtml());
            }
            if (request.url.path == '/albums.html') {
              return _utf8Html(
                _pagedListHtml(
                  prefix: '更新P1',
                  coverPrefix: 'updates_p1',
                  startId: 2000,
                  count: 14,
                  currentPage: 1,
                  maxPage: 4,
                ),
              );
            }
            if (request.url.path == '/albums-index-page-2.html') {
              updatesPage2Attempts++;
              if (updatesPage2Attempts == 1) {
                return updatesPage2Completer.future;
              }
              return _utf8Html(
                'page 2 retry unavailable',
                statusCode: 503,
              );
            }
            if (request.url.path == '/albums-favorite_ranking-type-day-cate.html') {
              return _utf8Html(
                _pagedListHtml(
                  prefix: '日榜P1',
                  coverPrefix: 'day_p1',
                  startId: 3000,
                  count: 14,
                  currentPage: 1,
                  maxPage: 3,
                ),
              );
            }
            if (request.url.path == '/albums-favorite_ranking-page-2-type-day-cate.html') {
              return dayRankPage2Completer.future;
            }
            if (request.url.path == '/albums-favorite_ranking-type-week-cate.html') {
              return _utf8Html(
                _pagedListHtml(
                  prefix: '周榜P1',
                  coverPrefix: 'week_p1',
                  startId: 4000,
                  count: 14,
                  currentPage: 1,
                  maxPage: 3,
                ),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );

        try {
          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: const AppScreen(initialIndex: 1),
            ),
          );

          await pumpUntil(
            tester,
            () => find.text('更新P1-1').evaluate().isNotEmpty,
          );
          expect(find.text('已加载 1 / 4 页'), findsOneWidget);

          // Scroll 更新 down into the realistic below-fold prefetch zone (not the
          // very top or bottom; the first row is intentionally disposed here).
          await tester.drag(updatesScrollable, const Offset(0, -750));
          await tester.pump();
          final updatesPosition =
              tester.state<ScrollableState>(updatesScrollable).position;
          final savedUpdatesOffset = updatesPosition.pixels;
          expect(savedUpdatesOffset, greaterThan(100));
          expect(savedUpdatesOffset, lessThan(updatesPosition.maxScrollExtent));
          expect(updatesPage2Attempts, 1);
          expect(sitePaths, contains('/albums-index-page-2.html'));

          // Switch main tab to 排行 -> cancels queued prefetch on 更新!
          await tester.tap(
            find.descendant(
              of: find.byKey(mainBottomNavKey),
              matching: find.text('排行'),
            ),
          );
          await pumpUntil(
            tester,
            () =>
                find.byType(RankScreen).evaluate().isNotEmpty &&
                find.text('日榜P1-1').evaluate().isNotEmpty,
          );

          // Complete stale 更新 page 2 while 更新 tab is inactive -> MUST be ignored!
          updatesPage2Completer.complete(
            _utf8Html(
              _pagedListHtml(
                prefix: '更新P2_STALE',
                coverPrefix: 'updates_p2',
                startId: 2500,
                count: 10,
                currentPage: 2,
                maxPage: 4,
              ),
            ),
          );
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();

          // Scroll 日榜 to trigger 日榜 page 2 prefetch, then immediately switch to 周榜!
          final rankScrollable = find.descendant(
            of: find.byType(RankScreen),
            matching: find.byType(Scrollable),
          );
          await tester.drag(rankScrollable, const Offset(0, -850));
          await tester.pump();
          expect(
            sitePaths,
            contains('/albums-favorite_ranking-page-2-type-day-cate.html'),
          );

          await tester.tap(find.text('周榜'));
          await pumpUntil(
            tester,
            () => find.text('周榜P1-1').evaluate().isNotEmpty,
          );

          // Resolve stale 日榜 page 2 after switching to 周榜 -> ZERO cross-rank pollution!
          dayRankPage2Completer.complete(
            _utf8Html(
              _pagedListHtml(
                prefix: '日榜P2_WRONG_RANK',
                coverPrefix: 'day_p2',
                startId: 3500,
                count: 10,
                currentPage: 2,
                maxPage: 3,
              ),
            ),
          );
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
          expect(find.text('日榜P2_WRONG_RANK-1'), findsNothing);
          expect(find.text('周榜P1-1'), findsOneWidget);

          // Switch back to 更新 -> scroll position preserved & stale 更新P2 was ignored!
          await tester.tap(
            find.descendant(
              of: find.byKey(mainBottomNavKey),
              matching: find.text('更新'),
            ),
          );
          await pumpUntil(
            tester,
            () {
              final navFinder = find.byKey(mainBottomNavKey);
              if (navFinder.evaluate().isEmpty) return false;
              final nav = tester.widget<BottomNavigationBar>(navFinder);
              if (nav.currentIndex != 1) return false;
              if (updatesPager.evaluate().isEmpty) return false;
              if (find
                  .descendant(
                    of: updatesPager,
                    matching: find.text('已加载 1 / 4 页'),
                  )
                  .evaluate()
                  .isEmpty) {
                return false;
              }
              if (find
                  .descendant(
                    of: updatesPager,
                    matching: find.textContaining('更新P1-'),
                  )
                  .evaluate()
                  .isEmpty) {
                return false;
              }
              if (updatesScrollable.evaluate().length != 1) return false;
              final pixels = tester
                  .state<ScrollableState>(updatesScrollable)
                  .position
                  .pixels;
              return pixels > 0 &&
                  (pixels - savedUpdatesOffset).abs() <= 1.0;
            },
            debugInfo: () {
              final navFinder = find.byKey(mainBottomNavKey);
              final nav = navFinder.evaluate().isEmpty
                  ? null
                  : tester.widget<BottomNavigationBar>(navFinder).currentIndex;
              final scrollables = updatesScrollable.evaluate();
              final pixels = scrollables.length == 1
                  ? tester
                        .state<ScrollableState>(updatesScrollable)
                        .position
                        .pixels
                  : null;
              final maxExtent = scrollables.length == 1
                  ? tester
                        .state<ScrollableState>(updatesScrollable)
                        .position
                        .maxScrollExtent
                  : null;
              return 'tab=$nav pager=${updatesPager.evaluate().length} '
                  'scrollables=${scrollables.length} '
                  'pixels=$pixels maxExtent=$maxExtent '
                  'saved=${savedUpdatesOffset.toStringAsFixed(1)} '
                  'loaded1=${find.descendant(of: updatesPager, matching: find.text("已加载 1 / 4 页")).evaluate().length} '
                  'updatesRows=${find.descendant(of: updatesPager, matching: find.textContaining("更新P1-")).evaluate().length} '
                  'attempts=$updatesPage2Attempts '
                  'scheduled=${tester.binding.hasScheduledFrame} '
                  'loading=${find.byType(CupertinoActivityIndicator).evaluate().length}';
            },
          );
          await pumpBounded(tester, frames: 6);
          // Leaving the tab canceled the epoch without clearing attempts; returning
          // schedules the single bounded adjacent-page retry for _nextPage == 2.
          await pumpUntil(
            tester,
            () => updatesPage2Attempts >= 2,
            timeout: const Duration(seconds: 5),
            debugInfo: () =>
                'updatesPage2Attempts=$updatesPage2Attempts '
                'attemptPaths=${sitePaths.where((path) => path == '/albums-index-page-2.html').length} '
                'tab=${tester.widget<BottomNavigationBar>(find.byKey(mainBottomNavKey)).currentIndex} '
                'scheduled=${tester.binding.hasScheduledFrame}',
          );
          expect(updatesPage2Attempts, 2);
          expect(find.text('更新P2_STALE-1'), findsNothing);
          expect(
            tester.state<ScrollableState>(updatesScrollable).position.pixels,
            closeTo(savedUpdatesOffset, 1.0),
          );
          expect(find.text('已加载 1 / 4 页'), findsOneWidget);

          // Push a covering route (simulating opening detail/reader) -> cancels prefetch;
          // popping back preserves exact reading return scroll position!
          final navState = tester.state<NavigatorState>(find.byType(Navigator));
          unawaited(
            navState.push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    const Scaffold(body: Text('COVERING_DETAIL_PAGE')),
              ),
            ),
          );
          await pumpUntil(
            tester,
            () => find.text('COVERING_DETAIL_PAGE').evaluate().isNotEmpty,
          );
          await pumpBounded(tester, frames: 8);
          expect(find.text('COVERING_DETAIL_PAGE'), findsOneWidget);

          navState.pop();
          await pumpUntil(
            tester,
            () => find.text('COVERING_DETAIL_PAGE').evaluate().isEmpty,
          );
          await pumpBounded(tester, frames: 8);
          expect(
            tester.state<ScrollableState>(updatesScrollable).position.pixels,
            closeTo(savedUpdatesOffset, 1.0),
          );

          // Simulate app going to background & resuming safely without errors.
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump();
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
        } finally {
          if (!holdCoverGate.isCompleted) {
            holdCoverGate.complete();
          }
          await unmountAndDrain(tester);
          await resetSharedFeedNetwork(tester);
        }
      },
    );

    testWidgets(
      'Stream mode page jump cancels in-flight prefetch and ignores stale response',
      (tester) async {
        final net = _ControllableImageNetwork(defaultBytes: samplePng);
        await initEnv(
          tester,
          'jump_cancel_',
          controllerMode: PagerControllerMode.stream,
          viewMode: PagerViewMode.info,
          columns: 1,
          imageNetwork: net,
        );

        final page2Completer = Completer<FetchComicResult>();
        final requested = <int>[];

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                onPage: (page) {
                  requested.add(page);
                  if (page == 1) {
                    return Future<FetchComicResult>.value(
                      FetchComicResult(
                        comics: List<ComicSimple>.generate(
                          14,
                          (i) => ComicSimple(
                            id: 100 + i,
                            cover: '$_cdnBase/jmp_1_$i.png',
                            title: 'P1-$i',
                            favouriteId: 0,
                          ),
                        ),
                        currentPage: 1,
                        maxPage: 6,
                      ),
                    );
                  }
                  if (page == 2) {
                    return page2Completer.future;
                  }
                  return Future<FetchComicResult>.value(
                    FetchComicResult(
                      comics: List<ComicSimple>.generate(
                        10,
                        (i) => ComicSimple(
                          id: page * 100 + i,
                          cover: '$_cdnBase/jmp_${page}_$i.png',
                          title: 'P$page-$i',
                          favouriteId: 0,
                        ),
                      ),
                      currentPage: page,
                      maxPage: 6,
                    ),
                  );
                },
              ),
            ),
          ),
        );

        await pumpUntil(
          tester,
          () => find.text('已加载 1 / 6 页').evaluate().isNotEmpty,
        );

        // Trigger page 2 background prefetch via scroll into prefetch zone.
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
        await tester.pump();
        expect(requested, equals(<int>[1, 2]));

        // Jump to page 4 even while background page 2 prefetch is still in flight!
        await tester.tap(find.text('已加载 1 / 6 页'));
        await pumpUntil(
          tester,
          () => find.byType(TextField).evaluate().isNotEmpty,
        );
        await pumpBounded(tester, frames: 6);
        await tester.enterText(find.byType(TextField), '4');
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find.text('P4-0').evaluate().isNotEmpty,
        );
        expect(find.text('已加载 4 / 6 页'), findsOneWidget);

        // Now complete stale page 2 -> MUST be ignored!
        page2Completer.complete(
          const FetchComicResult(
            comics: [
              ComicSimple(
                id: 299,
                cover: '$_cdnBase/jmp_2_stale.png',
                title: 'STALE_P2_ITEM',
                favouriteId: 0,
              ),
            ],
            currentPage: 2,
            maxPage: 6,
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();

        expect(find.text('STALE_P2_ITEM'), findsNothing);
        expect(find.text('P4-0'), findsOneWidget);
        expect(find.text('已加载 4 / 6 页'), findsOneWidget);

        await unmountAndDrain(tester);
      },
    );
  });

  group('Weak-network backoff, no infinite retry & manual retry recovery', () {
    testWidgets(
      'page prefetch backs off without infinite retries and recovers cleanly on manual retry tap; failed cover recovers on tap retry',
      (tester) async {
        final net = _ControllableImageNetwork(defaultBytes: samplePng);
        var failCover0 = true;
        net.onRequest = (Uri uri) async {
          if (uri.pathSegments.last == 'retry_p1_0.png' && failCover0) {
            return _FakeImageResponse.error(503);
          }
          return _FakeImageResponse.ok(samplePng);
        };

        var fakeNow = DateTime.utc(2026, 12, 14, 0, 0, 0);
        await initEnv(
          tester,
          'retry_backoff_',
          controllerMode: PagerControllerMode.stream,
          viewMode: PagerViewMode.cover,
          columns: 3,
          imageNetwork: net,
        );

        var failPage2 = true;
        var page2Attempts = 0;

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                prefetchConfig: FeedPrefetchConfig(
                  clock: () => fakeNow,
                  maxAutoPrefetchAttemptsPerPage: 2,
                ),
                onPage: (page) async {
                  if (page == 1) {
                    return FetchComicResult(
                      comics: List<ComicSimple>.generate(
                        18,
                        (i) => ComicSimple(
                          id: 500 + i,
                          cover: '$_cdnBase/retry_p1_$i.png',
                          title: 'R1-$i',
                          favouriteId: 0,
                        ),
                      ),
                      currentPage: 1,
                      maxPage: 3,
                    );
                  }
                  if (page == 2) {
                    page2Attempts++;
                    if (failPage2) {
                      throw const SocketException('Simulated weak network');
                    }
                    return FetchComicResult(
                      comics: List<ComicSimple>.generate(
                        6,
                        (i) => ComicSimple(
                          id: 600 + i,
                          cover: '$_cdnBase/retry_p2_$i.png',
                          title: 'R2-$i',
                          favouriteId: 0,
                        ),
                      ),
                      currentPage: 2,
                      maxPage: 3,
                    );
                  }
                  return FetchComicResult(
                    comics: const [],
                    currentPage: page,
                    maxPage: 3,
                  );
                },
              ),
            ),
          ),
        );

        await pumpUntil(
          tester,
          () => find.text('已加载 1 / 3 页').evaluate().isNotEmpty,
        );

        // Cover 0 failed -> stable error placeholder with retry button appears!
        await pumpUntil(
          tester,
          () => find.byIcon(Icons.error_outline).evaluate().isNotEmpty,
        );
        expect(find.text('重试'), findsOneWidget);

        // Tap cover retry after restoring network -> recovers cleanly!
        failCover0 = false;
        await tester.tap(find.text('重试'));
        await pumpUntil(
          tester,
          () =>
              find.byIcon(Icons.error_outline).evaluate().isEmpty &&
              debugHasResolvedImageInMemoryCache('$_cdnBase/retry_p1_0.png'),
        );
        expect(net.countFor('retry_p1_0.png'), 2);

        // Scroll into prefetch zone to trigger auto-prefetch attempt #1 for page 2 (fails).
        final scrollable = find.byType(Scrollable).first;
        await tester.drag(scrollable, const Offset(0, -950));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        expect(page2Attempts, 1);

        // Scrolling again DURING backoff window must NOT immediately retry!
        await tester.drag(scrollable, const Offset(0, -40));
        await tester.pump();
        expect(page2Attempts, 1);

        // Advance fake clock past backoff -> auto-prefetch attempt #2 runs and fails.
        fakeNow = fakeNow.add(const Duration(seconds: 3));
        await tester.drag(scrollable, const Offset(0, -140));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        expect(page2Attempts, 2);

        // Advance fake clock again and scroll repeatedly -> bounded cap (2) stops
        // automatic retries (ZERO infinite retry loop!).
        fakeNow = fakeNow.add(const Duration(seconds: 60));
        await tester.drag(scrollable, const Offset(0, -30));
        await tester.pump();
        await tester.drag(scrollable, const Offset(0, -30));
        await tester.pump();
        expect(page2Attempts, 2);

        // Scroll all the way to bottom -> explicit on-demand join runs and shows error card.
        await tester.drag(scrollable, const Offset(0, -1200));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
        expect(page2Attempts, 3);
        // Scroll the newly-appended error card row into view.
        await tester.drag(scrollable, const Offset(0, -400));
        await pumpUntil(
          tester,
          () => find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty,
        );

        // Restore network and tap retry -> loads page 2 cleanly!
        failPage2 = false;
        await tester.tap(find.text('连接不上啦, 请检查网络'));
        await pumpUntil(
          tester,
          () => find.text('已加载 2 / 3 页').evaluate().isNotEmpty,
        );
        expect(page2Attempts, 4);

        await unmountAndDrain(tester);
      },
    );
  });

  group('Pager mode (PagerControllerMode.pager) scroll prefetch & instant turn', () {
    testWidgets(
      'idle stays at 1 request; scrolling down prefetches page 2 so tapping 下一页 completes instantly with zero duplicate request',
      (tester) async {
        final net = _ControllableImageNetwork(
          defaultBytes: samplePng,
          defaultDelay: const Duration(milliseconds: 20),
          delayFn: realDelay,
        );
        await initEnv(
          tester,
          'pager_mode_',
          controllerMode: PagerControllerMode.pager,
          viewMode: PagerViewMode.info,
          columns: 1,
          imageNetwork: net,
        );

        final requested = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                onPage: (page) async {
                  requested.add(page);
                  await realDelay(const Duration(milliseconds: 120));
                  return FetchComicResult(
                    comics: List<ComicSimple>.generate(
                      12,
                      (i) => ComicSimple(
                        id: page * 100 + i,
                        cover: '$_cdnBase/pm_${page}_$i.png',
                        title: 'PM-$page-$i',
                        favouriteId: 0,
                      ),
                    ),
                    currentPage: page,
                    maxPage: 3,
                  );
                },
              ),
            ),
          ),
        );

        await pumpUntil(
          tester,
          () => find.text('第 1 / 3 页').evaluate().isNotEmpty,
        );

        // Idle -> zero extra page requests!
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump();
        expect(requested, equals(<int>[1]));

        // Scroll down into prefetch zone -> prefetches page 2 in background!
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -500));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump();
        expect(requested, equals(<int>[1, 2]));

        // Tap 下一页 -> instant commit from prefetched page 2 on Frame 0 (zero loading screen, zero duplicate request)!
        final sw = Stopwatch()..start();
        await tester.tap(find.text('下一页'));
        await tester.pump();
        expect(find.text('第 2 / 3 页'), findsOneWidget);
        expect(find.text('加载中'), findsNothing);
        expect(sw.elapsedMilliseconds, lessThan(110));
        expect(requested, equals(<int>[1, 2]));

        await unmountAndDrain(tester);
      },
    );
  });
}

class _BenchmarkResult {
  final String label;
  final bool prefetchEnabled;
  final List<int> coldStartPages;
  final List<int> pageRequests;
  final double page2StartOffset;
  final double page1MaxExtent;
  final int page2ArrivalWaitMs;
  final int p2CoverArrivalWaitMs;
  final bool sawBottomSpinner;
  final bool p1BottomCoverWarmedBeforeArrival;
  final bool p2FirstCoverWarmedBeforeArrival;
  final int totalCoverHttpRequests;
  final int duplicateCoverHttpRequests;
  final int peakCoverConcurrency;

  const _BenchmarkResult({
    required this.label,
    required this.prefetchEnabled,
    required this.coldStartPages,
    required this.pageRequests,
    required this.page2StartOffset,
    required this.page1MaxExtent,
    required this.page2ArrivalWaitMs,
    required this.p2CoverArrivalWaitMs,
    required this.sawBottomSpinner,
    required this.p1BottomCoverWarmedBeforeArrival,
    required this.p2FirstCoverWarmedBeforeArrival,
    required this.totalCoverHttpRequests,
    required this.duplicateCoverHttpRequests,
    required this.peakCoverConcurrency,
  });

  @override
  String toString() =>
      '[$label:${prefetchEnabled ? "after" : "before"}] '
      'coldPages=$coldStartPages pages=$pageRequests '
      'p2StartOffset=${page2StartOffset.toStringAsFixed(0)}/${page1MaxExtent.toStringAsFixed(0)} '
      'p2Wait=${page2ArrivalWaitMs}ms p2CoverWait=${p2CoverArrivalWaitMs}ms '
      'spinner=$sawBottomSpinner p1BotWarmed=$p1BottomCoverWarmedBeforeArrival '
      'p2Cov0Warmed=$p2FirstCoverWarmedBeforeArrival '
      'coverReqs=$totalCoverHttpRequests dupCoverReqs=$duplicateCoverHttpRequests '
      'peakConc=$peakCoverConcurrency';
}

String _minimalHomeHtml() {
  return '''
<!doctype html><html><body>
<div class="title_sort"><div class="title_h2">最新<em>更新</em></div><div class="r"><a href="/albums.html">更多</a></div></div>
<div class="bodywrap"><div class="grid"><div class="gallary_wrap"><ul class="cc">
<li class="li gallary_item"><div class="pic_box"><a href="/photos-index-aid-101.html" title="首页作品"><img src="//t4.wnimg2.cfd/data/feed/home_1.png"></a></div><div class="info"><div class="title"><a href="/photos-index-aid-101.html">首页作品</a></div></div></li>
</ul></div></div></div>
</body></html>
''';
}

String _pagedListHtml({
  required String prefix,
  required String coverPrefix,
  required int startId,
  required int count,
  required int currentPage,
  required int maxPage,
}) {
  final items = StringBuffer();
  for (var i = 1; i <= count; i++) {
    final id = startId + i;
    items.writeln('''
<li class="li gallary_item">
  <div class="pic_box">
    <a href="/photos-index-aid-$id.html" title="$prefix-$i">
      <img src="https://t4.wnimg2.cfd/data/feed/${coverPrefix}_i$i.png" />
    </a>
  </div>
  <div class="info">
    <div class="title"><a href="/photos-index-aid-$id.html">$prefix-$i</a></div>
  </div>
</li>
''');
  }
  final pages = StringBuffer();
  for (var p = 1; p <= maxPage; p++) {
    if (p == currentPage) {
      pages.write('<span class="thispage">$p</span>');
    } else {
      pages.write('<a href="/albums-index-page-$p.html">$p</a>');
    }
  }
  return '''
<!doctype html><html><body>
  <div class="gallary_wrap"><ul class="cc">$items</ul></div>
  <div class="f_left paginator">$pages</div>
</body></html>
''';
}

class _FakeImageResponse {
  final int statusCode;
  final Uint8List body;
  final String contentType;

  const _FakeImageResponse({
    required this.statusCode,
    required this.body,
    this.contentType = 'image/png',
  });

  factory _FakeImageResponse.ok(Uint8List bytes) =>
      _FakeImageResponse(statusCode: 200, body: bytes);

  factory _FakeImageResponse.error(int code) => _FakeImageResponse(
        statusCode: code,
        body: Uint8List(0),
        contentType: 'text/plain',
      );
}

class _ControllableImageNetwork {
  final Uint8List defaultBytes;
  final Duration defaultDelay;
  final Future<void> Function(Duration)? delayFn;
  Future<_FakeImageResponse> Function(Uri uri)? onRequest;

  int totalRequests = 0;
  int _activeConcurrency = 0;
  int peakConcurrency = 0;
  final Map<String, int> _countsByName = <String, int>{};

  _ControllableImageNetwork({
    required this.defaultBytes,
    this.defaultDelay = Duration.zero,
    this.delayFn,
  });

  int countFor(String fileName) => _countsByName[fileName] ?? 0;

  int get duplicateRequestCount {
    var dups = 0;
    for (final c in _countsByName.values) {
      if (c > 1) dups += (c - 1);
    }
    return dups;
  }

  HttpClient createClient() => _FakeHttpClient(this);

  Future<_FakeImageResponse> _handle(Uri uri) async {
    totalRequests++;
    final key = uri.pathSegments.isNotEmpty ? uri.pathSegments.last : uri.path;
    _countsByName[key] = (_countsByName[key] ?? 0) + 1;
    _activeConcurrency++;
    if (_activeConcurrency > peakConcurrency) {
      peakConcurrency = _activeConcurrency;
    }
    try {
      if (onRequest != null) {
        return await onRequest!(uri);
      }
      if (defaultDelay > Duration.zero) {
        if (delayFn != null) {
          await delayFn!(defaultDelay);
        } else {
          await Future<void>.delayed(defaultDelay);
        }
      }
      return _FakeImageResponse.ok(defaultBytes);
    } finally {
      _activeConcurrency--;
    }
  }
}

class _FakeHttpClient implements HttpClient {
  final _ControllableImageNetwork _net;

  _FakeHttpClient(this._net);

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _FakeHttpClientRequest(_net, url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  final _ControllableImageNetwork _net;
  @override
  final Uri uri;
  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  _FakeHttpClientRequest(this._net, this.uri);

  @override
  Future<HttpClientResponse> close() async {
    final res = await _net._handle(uri);
    return _FakeHttpClientResponse(res);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final _FakeImageResponse _res;
  final _FakeHttpHeaders _headers = _FakeHttpHeaders();

  _FakeHttpClientResponse(this._res) {
    _headers.set(HttpHeaders.contentTypeHeader, _res.contentType);
  }

  @override
  int get statusCode => _res.statusCode;

  @override
  int get contentLength => _res.body.length;

  @override
  HttpHeaders get headers => _headers;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final stream = _res.body.isEmpty
        ? const Stream<List<int>>.empty()
        : Stream<List<int>>.value(_res.body);
    return stream.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _values = <String, List<String>>{};

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>['$value'];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RejectDirectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

Uint8List _createTestPng({
  required int width,
  required int height,
  required int seed,
}) {
  final rawScanlines = BytesBuilder(copy: false);
  for (var y = 0; y < height; y++) {
    rawScanlines.addByte(0);
    for (var x = 0; x < width; x++) {
      rawScanlines.addByte((seed * 31 + x * 17) & 0xFF);
      rawScanlines.addByte((seed * 13 + y * 23) & 0xFF);
      rawScanlines.addByte((seed * 7 + x + y) & 0xFF);
      rawScanlines.addByte(0xFF);
    }
  }
  final compressed = Uint8List.fromList(zlib.encode(rawScanlines.toBytes()));
  final ihdr = BytesBuilder(copy: false)
    ..add(_uint32Be(width))
    ..add(_uint32Be(height))
    ..addByte(8)
    ..addByte(6)
    ..addByte(0)
    ..addByte(0)
    ..addByte(0);

  final png = BytesBuilder(copy: false)
    ..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10])
    ..add(_pngChunk('IHDR', ihdr.toBytes()))
    ..add(_pngChunk('IDAT', compressed))
    ..add(_pngChunk('IEND', Uint8List(0)));
  return png.toBytes();
}

Uint8List _pngChunk(String type, Uint8List data) {
  final typeBytes = ascii.encode(type);
  final crcInput = BytesBuilder(copy: false)
    ..add(typeBytes)
    ..add(data);
  final chunk = BytesBuilder(copy: false)
    ..add(_uint32Be(data.length))
    ..add(typeBytes)
    ..add(data)
    ..add(_uint32Be(_crc32(crcInput.toBytes())));
  return chunk.toBytes();
}

Uint8List _uint32Be(int value) => Uint8List.fromList(<int>[
      (value >> 24) & 0xFF,
      (value >> 16) & 0xFF,
      (value >> 8) & 0xFF,
      value & 0xFF,
    ]);

int _crc32(Uint8List bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xEDB88320;
      } else {
        crc >>>= 1;
      }
    }
  }
  return (~crc) & 0xFFFFFFFF;
}
