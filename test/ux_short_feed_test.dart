import 'dart:async';
import 'dart:convert' show ascii, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

const String _testHost = 'https://www.wnacg.buzz';
const String _cdnBase = 'https://t4.wnimg2.cfd/data/shortfeed';
const MethodChannel _feedNetworkChannel = MethodChannel('wnacg/feed_network');

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{
      'content-type': 'text/html; charset=utf-8',
    },
  );
}

String _albumListHtml({
  required int page,
  required int maxPage,
  int count = 20,
  String prefix = 'updates',
}) {
  final buf = StringBuffer()..write('<html><body><div class="gallary_wrap">');
  final base = (page - 1) * 100;
  for (var i = 0; i < count; i++) {
    final id = base + i + 1;
    buf.write('''
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-$id.html" title="$prefix-$page-$i">
            <img src="$_cdnBase/${prefix}_p${page}_i$i.png" />
          </a>
        </div>
        <div class="info">
          <div class="title"><a href="/photos-index-aid-$id.html">$prefix-$page-$i</a></div>
          <div class="info_col">20張照片，創建於2026-04-01</div>
        </div>
      </li>
    ''');
  }
  buf.write('</div><div class="f_left paginator">');
  for (var p = 1; p <= maxPage; p++) {
    buf.write('<a href="/albums-index-page-$p.html">$p</a>');
  }
  buf.write('</div></body></html>');
  return buf.toString();
}

List<ComicSimple> _makeComics(
  int page, {
  int count = 20,
  String prefix = 'short',
}) {
  final base = (page - 1) * 100;
  return List<ComicSimple>.generate(count, (i) {
    final id = base + i + 1;
    return ComicSimple(
      id: id,
      title: '$prefix-p$page-i$i',
      cover: '$_cdnBase/${prefix}_p${page}_i$i.png',
      favouriteId: 0,
    );
  });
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
    samplePng = _createTestPng(width: 12, height: 16, seed: 11);
  });

  Future<Directory> initEnv(
    WidgetTester tester,
    String suffix, {
    int columns = 4,
    PagerViewMode viewMode = PagerViewMode.cover,
    FeedNetworkKind networkKind = FeedNetworkKind.wifi,
    _ControllableImageNetwork? imageNetwork,
    int maxConcurrentDownloads = cache.defaultMaxConcurrentDownloads,
  }) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_ux_short_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory');
    }
    tempDirs.add(dir);
    await tester.runAsync(() async {
      await initStorage(root: dir.path);
      await writeProperty('host', _testHost);
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.stream.toString(),
      );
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
      if (predicate()) {
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await tester.pump(const Duration(milliseconds: 16));
      if (predicate()) {
        return;
      }
    }
    fail(
      'Condition not met within ${timeout.inMilliseconds}ms. '
      '${debugInfo?.call() ?? ''}',
    );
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
      await tester.pump(const Duration(seconds: 2));
      if (net != null && net.activeConcurrency == 0 && i >= 2) {
        break;
      }
    }
    clearResolvedImageMemoryCache();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  setUp(() async {
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_feedNetworkChannel, (call) async => null);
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_feedNetworkChannel, null);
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
    for (var i = 0; i < tempDirs.length; i++) {
      final dir = tempDirs[i];
      final exists = await dir.exists();
      if (exists) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('Scenario 1: Short / unfilled 3-col 411x1420 first screen prefetch', () {
    testWidgets(
      'actively visible 3-col 411x1420 short first screen prefetches Page 2 once, warms 3/3 Row-1 covers, commits at bottom with 0 spinner, and does NOT prematurely trigger Page 3 past Row 1 of Page 2',
      (tester) async {
        tester.view.physicalSize = const Size(411, 1420);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final net = _ControllableImageNetwork(
          defaultBytes: samplePng,
          defaultDelay: const Duration(milliseconds: 12),
          delayFn: realDelay,
        );
        await initEnv(tester, 'short3col', columns: 3, imageNetwork: net);

        final pageRequests = <int>[];
        final page2Done = Completer<void>();

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              appBar: AppBar(title: const Text('更新')),
              body: FeedVisibilityScope(
                isActive: true,
                child: ComicPager(
                  onPage: (page) async {
                    pageRequests.add(page);
                    await realDelay(const Duration(milliseconds: 80));
                    if (page == 2 && !page2Done.isCompleted) {
                      page2Done.complete();
                    }
                    return FetchComicResult(
                      comics: _makeComics(page, count: 20, prefix: 's3'),
                      currentPage: page,
                      maxPage: 5,
                    );
                  },
                ),
              ),
            ),
          ),
        );

        // Wait for Page 1 layout and one-shot Page 2 prefetch + Row 1 covers.
        await pumpUntil(
          tester,
          () =>
              pageRequests.contains(2) &&
              page2Done.isCompleted &&
              net.countFor('s3_p2_i0.png') >= 1 &&
              net.countFor('s3_p2_i1.png') >= 1 &&
              net.countFor('s3_p2_i2.png') >= 1,
          debugInfo: () =>
              'pages=$pageRequests, p2covers=[${net.countFor('s3_p2_i0.png')},'
              '${net.countFor('s3_p2_i1.png')},${net.countFor('s3_p2_i2.png')}]',
        );

        // Let idle settle and verify: NO prefetch chain to Page 3, NO auto-commit jump.
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
        await tester.pump();
        expect(pageRequests, equals(<int>[1, 2]));
        expect(find.text('已加载 1 / 5 页'), findsOneWidget);

        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        final pos1 = scrollable.position;
        expect(
          pos1.maxScrollExtent,
          lessThanOrEqualTo(pos1.viewportDimension * 0.5),
          reason: '3-col 411x1420 with 20 items should be a short first screen',
        );

        // Keep 20 items and reach the actual first-page bottom with a real drag.
        final grid = find.byType(GridView);
        final delegate = tester.widget<GridView>(grid).gridDelegate
            as SliverGridDelegateWithFixedCrossAxisCount;
        expect(delegate.crossAxisCount, 3);
        final rowHeight =
            tester.getSize(grid).width / delegate.crossAxisCount / delegate.childAspectRatio;
        await tester.drag(grid, Offset(0, -(pos1.maxScrollExtent + 120)));
        await tester.pump();
        expect(find.text('已加载 2 / 5 页'), findsOneWidget);
        expect(find.byType(CupertinoActivityIndicator), findsNothing);
        expect(find.text('加载中'), findsNothing);
        expect(pageRequests, equals(<int>[1, 2]));

        // Cross one actual three-column row, not the old four-column pixel height.
        final beforeRow = scrollable.position.pixels;
        await tester.drag(grid, Offset(0, -(rowHeight + 28)));
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await tester.pump();
        expect(
          scrollable.position.pixels - beforeRow,
          greaterThanOrEqualTo(rowHeight),
        );
        expect(
          pageRequests,
          equals(<int>[1, 2]),
          reason: 'Scrolling past Row 1 of Page 2 must not prematurely trigger Page 3',
        );

        // Enter the lower half of the remaining second-page scroll range.
        final remaining =
            scrollable.position.maxScrollExtent - scrollable.position.pixels;
        await tester.drag(grid, Offset(0, -(remaining * 0.55 + 24)));
        await pumpUntil(
          tester,
          () => pageRequests.contains(3),
          debugInfo: () => 'pages=$pageRequests',
        );
        expect(pageRequests, equals(<int>[1, 2, 3]));

        await unmountAndDrain(tester, net: net);
      },
    );

    testWidgets(
      'direct bottom commit still pre-warms next page Row-1 covers',
      (tester) async {
        tester.view.physicalSize = const Size(411, 1020);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final net = _ControllableImageNetwork(
          defaultBytes: samplePng,
          defaultDelay: const Duration(milliseconds: 5),
          delayFn: realDelay,
        );
        await initEnv(tester, 'direct_commit', columns: 3, imageNetwork: net);

        final page2Gate = Completer<void>();
        final pageRequests = <int>[];

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: FeedVisibilityScope(
                isActive: true,
                child: ComicPager(
                  onPage: (page) async {
                    pageRequests.add(page);
                    if (page == 2) {
                      await page2Gate.future;
                    }
                    return FetchComicResult(
                      comics: _makeComics(page, count: 20, prefix: 'dc'),
                      currentPage: page,
                      maxPage: 4,
                    );
                  },
                ),
              ),
            ),
          ),
        );

        await pumpUntil(tester, () => pageRequests.contains(2));

        final grid = find.byType(GridView);
        final pos = tester.state<ScrollableState>(find.byType(Scrollable)).position;
        expect(pos.maxScrollExtent, greaterThan(210));
        expect(pos.maxScrollExtent, lessThanOrEqualTo(pos.viewportDimension * 0.5));

        // Move within the seamless-commit region but stay outside the last
        // 140px, so the held request is still a background prefetch.
        await tester.drag(grid, Offset(0, -(pos.maxScrollExtent - 180)));
        await tester.pump();
        expect(pos.pixels, greaterThan(0));
        expect(
          pos.maxScrollExtent - pos.pixels,
          inInclusiveRange(145, pos.viewportDimension * 0.5),
        );
        expect(find.text('已加载 1 / 4 页'), findsOneWidget);
        expect(find.byType(CupertinoActivityIndicator), findsNothing);
        expect(pageRequests, equals(<int>[1, 2]));

        // Release Page 2 -> commits directly AND warms every Row 1 cover (3/3).
        page2Gate.complete();
        await pumpUntil(
          tester,
          () =>
              find.text('已加载 2 / 4 页').evaluate().isNotEmpty &&
              net.countFor('dc_p2_i0.png') >= 1 &&
              net.countFor('dc_p2_i1.png') >= 1 &&
              net.countFor('dc_p2_i2.png') >= 1,
          debugInfo: () =>
              'pages=$pageRequests, p2covers=[${net.countFor('dc_p2_i0.png')},'
              '${net.countFor('dc_p2_i1.png')},${net.countFor('dc_p2_i2.png')}]',
        );
        expect(pageRequests, equals(<int>[1, 2]));

        await unmountAndDrain(tester, net: net);
      },
    );

    testWidgets(
      'hidden tab does not prefetch short first screen, unfilled screen prefetches once, non-short screen stays at 0 extra fetches, and failure backs off',
      (tester) async {
        tester.view.physicalSize = const Size(411, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final net = _ControllableImageNetwork(
          defaultBytes: samplePng,
          defaultDelay: const Duration(milliseconds: 5),
          delayFn: realDelay,
        );

        // Part A: Initially hidden tab -> must NOT prefetch Page 2 while hidden,
        // and once activated on an unfilled (8-item) first screen, prefetches Page 2 once.
        await initEnv(tester, 'hidden_unfilled', columns: 4, imageNetwork: net);
        final hiddenPages = <int>[];
        final activeNotifier = ValueNotifier<bool>(false);

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: activeNotifier,
                builder: (context, active, _) => FeedVisibilityScope(
                  isActive: active,
                  child: ComicPager(
                    onPage: (page) async {
                      hiddenPages.add(page);
                      return FetchComicResult(
                        comics: _makeComics(page, count: 8, prefix: 'unfill'),
                        currentPage: page,
                        maxPage: 4,
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );

        await pumpUntil(tester, () => find.text('已加载 1 / 4 页').evaluate().isNotEmpty);
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await tester.pump();
        expect(
          hiddenPages,
          equals(<int>[1]),
          reason: 'Initially hidden tab must never prefetch Page 2',
        );

        // Activate tab -> unfilled screen triggers one-shot Page 2 prefetch (no Page 3).
        activeNotifier.value = true;
        await pumpUntil(tester, () => hiddenPages.contains(2));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
        await tester.pump();
        expect(hiddenPages, equals(<int>[1, 2]));
        await unmountAndDrain(tester, net: net);

        // Part B: Non-short first screen (2 columns, 20 items -> tall scroll extent)
        // stays at zero extra idle fetches on a non-eager mobile network; switching to
        // Wi-Fi deliberately allows only the adjacent page 2 proactive preload, bounded
        // with no Page 3 chaining.
        await initEnv(
          tester,
          'nonshort_2col',
          columns: 2,
          networkKind: FeedNetworkKind.mobile,
          imageNetwork: net,
        );
        expect(feedNetwork.kind, FeedNetworkKind.mobile);
        expect(feedNetwork.allowMobilePreload, isFalse);
        expect(feedNetwork.eager, isFalse);
        final nonShortPages = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: FeedVisibilityScope(
                isActive: true,
                child: ComicPager(
                  onPage: (page) async {
                    nonShortPages.add(page);
                    return FetchComicResult(
                      comics: _makeComics(page, count: 20, prefix: 'tall'),
                      currentPage: page,
                      maxPage: 4,
                    );
                  },
                ),
              ),
            ),
          ),
        );

        await pumpUntil(tester, () => find.text('已加载 1 / 4 页').evaluate().isNotEmpty);
        final tallScroll = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        expect(
          tallScroll.position.maxScrollExtent,
          greaterThan(tallScroll.position.viewportDimension * 0.5),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
        await tester.pump();
        expect(
          nonShortPages,
          equals(<int>[1]),
          reason: 'Non-eager mobile network must keep zero extra idle page fetches',
        );

        // Wi-Fi is a deliberate eager state: only Page 2 is warmed once, never Page 3.
        feedNetwork.debugSetKind(FeedNetworkKind.wifi);
        expect(feedNetwork.eager, isTrue);
        await tester.pump();
        await pumpUntil(tester, () => nonShortPages.contains(2));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
        await tester.pump();
        expect(
          nonShortPages,
          equals(<int>[1, 2]),
          reason: 'Proactive Wi-Fi idle preload must stay bounded to the adjacent page',
        );
        await unmountAndDrain(tester, net: net);

        // Part C: Failure backoff on short first screen -> no infinite retry.
        await initEnv(tester, 'short_fail', columns: 4, imageNetwork: net);
        final failPages = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: Scaffold(
              body: FeedVisibilityScope(
                isActive: true,
                child: ComicPager(
                  onPage: (page) async {
                    failPages.add(page);
                    if (page == 2) {
                      throw const SocketException('simulated network failure');
                    }
                    return FetchComicResult(
                      comics: _makeComics(page, count: 20, prefix: 'fail'),
                      currentPage: page,
                      maxPage: 4,
                    );
                  },
                ),
              ),
            ),
          ),
        );

        await pumpUntil(tester, () => failPages.contains(2));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 180)));
        await tester.pump();
        expect(
          failPages,
          equals(<int>[1, 2]),
          reason: 'Failed short-first-screen prefetch must back off with no retry loop',
        );
        await unmountAndDrain(tester, net: net);
      },
    );
  });

  group('Scenario 2: Tab / Route / Background cancel of queued visible covers', () {
    testWidgets(
      'switching Updates -> Bookshelf cancels all queued visible covers, and returning recovers cleanly without error flash or duplicate HTTP',
      (tester) async {
        // Three columns still need all original 20 covers mounted to test
        // exactly-once recovery, so the synthetic viewport is taller.
        tester.view.physicalSize = const Size(411, 1510);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final net = _ControllableImageNetwork(defaultBytes: samplePng);
        final firstWaveGate = Completer<void>();
        final startedCovers = <String>[];
        var gateOpen = false;

        net.onRequest = (Uri uri) async {
          final name = uri.pathSegments.last;
          startedCovers.add(name);
          if (!gateOpen) {
            await firstWaveGate.future;
          }
          return _FakeImageResponse.ok(samplePng);
        };

        await initEnv(
          tester,
          'tab_cancel',
          columns: 3,
          imageNetwork: net,
          maxConcurrentDownloads: 4,
        );

        site.setSiteHttpClient(
          MockClient((request) async {
            final match = RegExp(r'page-(\d+)').firstMatch(request.url.path);
            final page = match != null ? int.parse(match.group(1)!) : 1;
            return _utf8Html(
              _albumListHtml(page: page, maxPage: 3, count: 20, prefix: 'tab'),
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const AppScreen(initialIndex: 1),
          ),
        );

        // Wait until first 4 visible covers acquire the 4 download permits while
        // the remaining visible covers wait in the semaphore queue.
        await pumpUntil(
          tester,
          () =>
              find.text('已加载 1 / 3 页').evaluate().isNotEmpty &&
              startedCovers.length == 4,
          debugInfo: () => 'startedCovers=${startedCovers.length}',
        );
        final startedBeforeSwitch = List<String>.from(startedCovers);
        expect(startedBeforeSwitch.length, 4);

        // Switch from Updates to Bookshelf BEFORE the 4 active covers finish.
        await tester.tap(find.text('我的书架'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Release the 4 in-flight covers -> ZERO queued covers may dequeue!
        gateOpen = true;
        firstWaveGate.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pump();

        expect(
          startedCovers.length,
          equals(4),
          reason:
              'After switching to Bookshelf, 0 queued Updates covers may dequeue '
              '(started=$startedCovers)',
        );

        // Switch back to Updates -> previously paused covers recover cleanly
        // with zero error icons and zero duplicate HTTP requests.
        await tester.tap(find.text('更新'));
        await tester.pump();
        expect(find.byIcon(Icons.error_outline), findsNothing);

        await pumpUntil(
          tester,
          () => startedCovers.length >= 20 && net.activeConcurrency == 0,
          debugInfo: () => 'started=${startedCovers.length}',
        );
        await tester.pump();
        expect(find.byIcon(Icons.error_outline), findsNothing);

        for (var i = 0; i < 20; i++) {
          expect(
            net.countFor('tab_p1_i$i.png'),
            equals(1),
            reason: 'Cover tab_p1_i$i.png must be downloaded once without duplicates',
          );
        }

        await unmountAndDrain(tester, net: net);
      },
    );

    testWidgets(
      'route cover (Navigator.push/pop) and app background (paused/resumed) cancel queued visible covers and recover cleanly without error flash',
      (tester) async {
        tester.view.physicalSize = const Size(411, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        // Sub-case A: Route push / pop
        final netRoute = _ControllableImageNetwork(defaultBytes: samplePng);
        final routeGate = Completer<void>();
        var routeGateOpen = false;
        addTearDown(() {
          if (!routeGate.isCompleted) {
            routeGate.complete();
          }
        });
        final routeStarted = <String>[];
        netRoute.onRequest = (Uri uri) async {
          routeStarted.add(uri.pathSegments.last);
          if (!routeGateOpen) {
            await routeGate.future;
          }
          return _FakeImageResponse.ok(samplePng);
        };
        final routePolicy = FeedNetworkPolicy.forTesting(
          loadProperty: () async => 'false',
          saveProperty: (_) async {},
          monitorNetwork: false,
        );
        final routeDependencies = ComicPagerTestDependencies(
          enqueue: (_) async {},
          networkPolicy: routePolicy,
          coverBuilder: (context, comic) => const SizedBox.shrink(),
        );

        await initEnv(
          tester,
          'route_cancel',
          columns: 4,
          imageNetwork: netRoute,
          maxConcurrentDownloads: 2,
        );

        try {
          await tester.runAsync(() async {
            await routePolicy.ensureInitialized();
            await Future<void>.delayed(Duration.zero);
          });
          late NavigatorState navigator;
          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: Builder(
                builder: (context) {
                  navigator = Navigator.of(context);
                  return Scaffold(
                    body: ComicPager(
                      testDependencies: routeDependencies,
                      prefetchConfig: const FeedPrefetchConfig(enabled: false),
                      onPage: (page) async => FetchComicResult(
                        comics: _makeComics(page, count: 12, prefix: 'rt'),
                        currentPage: page,
                        maxPage: 1,
                      ),
                    ),
                  );
                },
              ),
            ),
          );

          await pumpUntil(
            tester,
            () => routeStarted.length == 2,
          );

          // Cover route with a detail-like page -> queued covers must cancel.
          unawaited(
            navigator.push<void>(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('COVERING_ROUTE')),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.text('COVERING_ROUTE'), findsOneWidget);

          routeGateOpen = true;
          routeGate.complete();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
          expect(
            routeStarted.length,
            equals(2),
            reason: 'Queued covers must not dequeue while route is covered',
          );

          // Pop back -> all 12 covers recover with zero error icon & 1 HTTP each.
          navigator.pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.byIcon(Icons.error_outline), findsNothing);

          await pumpUntil(
            tester,
            () => routeStarted.length >= 12 && netRoute.activeConcurrency == 0,
            debugInfo: () => 'routeStarted=${routeStarted.length}',
          );
          await tester.pump();
          expect(find.byIcon(Icons.error_outline), findsNothing);
          for (var i = 0; i < 12; i++) {
            expect(netRoute.countFor('rt_p1_i$i.png'), equals(1));
          }
        } finally {
          if (!routeGate.isCompleted) {
            routeGate.complete();
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 20));
          routePolicy.dispose();
          await tester.pump();
          await unmountAndDrain(tester, net: netRoute);
        }

        // Sub-case B: App background (paused) / foreground (resumed)
        final netBg = _ControllableImageNetwork(defaultBytes: samplePng);
        final bgGate = Completer<void>();
        var bgGateOpen = false;
        addTearDown(() {
          if (!bgGate.isCompleted) {
            bgGate.complete();
          }
        });
        final bgStarted = <String>[];
        netBg.onRequest = (Uri uri) async {
          bgStarted.add(uri.pathSegments.last);
          if (!bgGateOpen) {
            await bgGate.future;
          }
          return _FakeImageResponse.ok(samplePng);
        };
        final bgPolicy = FeedNetworkPolicy.forTesting(
          loadProperty: () async => 'false',
          saveProperty: (_) async {},
          monitorNetwork: false,
        );
        final bgDependencies = ComicPagerTestDependencies(
          enqueue: (_) async {},
          networkPolicy: bgPolicy,
          coverBuilder: (context, comic) => const SizedBox.shrink(),
        );

        await initEnv(
          tester,
          'bg_cancel',
          columns: 4,
          imageNetwork: netBg,
          maxConcurrentDownloads: 2,
        );

        try {
          await tester.runAsync(() async {
            await bgPolicy.ensureInitialized();
            await Future<void>.delayed(Duration.zero);
          });
          // Keep the shared policy out of the fake-zone lifecycle callbacks so
          // its monitoring future cannot become FakeAsync-bound for tearDown.
          await tester.runAsync(() => feedNetwork.debugResetForTest());
          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: Scaffold(
                body: ComicPager(
                  testDependencies: bgDependencies,
                  prefetchConfig: const FeedPrefetchConfig(enabled: false),
                  onPage: (page) async => FetchComicResult(
                    comics: _makeComics(page, count: 12, prefix: 'bg'),
                    currentPage: page,
                    maxPage: 1,
                  ),
                ),
              ),
            ),
          );

          await pumpUntil(
            tester,
            () => bgStarted.length == 2,
          );

          // Send app to background.
          addTearDown(() {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
          });
          tester.binding
              .handleAppLifecycleStateChanged(AppLifecycleState.paused);
          await tester.pump();

          bgGateOpen = true;
          bgGate.complete();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
          expect(
            bgStarted.length,
            equals(2),
            reason: 'Queued covers must not dequeue while app is in background',
          );

          // Return app to foreground -> recover cleanly without error flash.
          tester.binding
              .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump();
          expect(find.byIcon(Icons.error_outline), findsNothing);

          await pumpUntil(
            tester,
            () => bgStarted.length >= 12 && netBg.activeConcurrency == 0,
            debugInfo: () => 'bgStarted=${bgStarted.length}',
          );
          await tester.pump();
          expect(find.byIcon(Icons.error_outline), findsNothing);
          for (var i = 0; i < 12; i++) {
            expect(netBg.countFor('bg_p1_i$i.png'), equals(1));
          }
        } finally {
          if (!bgGate.isCompleted) {
            bgGate.complete();
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          bgPolicy.dispose();
          await tester.pump();
          await unmountAndDrain(tester, net: netBg);
        }
      },
    );

    testWidgets(
      'shared-URL active subscriber is protected when feed tab goes inactive, in-flight dedup holds, and reader/download default ComicImage is unaffected',
      (tester) async {
        final net = _ControllableImageNetwork(defaultBytes: samplePng);
        final blockerGate = Completer<void>();
        final started = <String>[];
        net.onRequest = (Uri uri) async {
          final name = uri.pathSegments.last;
          started.add(name);
          if (name == 'blocker.png') {
            await blockerGate.future;
          }
          return _FakeImageResponse.ok(samplePng);
        };

        await initEnv(
          tester,
          'shared_url',
          columns: 4,
          imageNetwork: net,
          maxConcurrentDownloads: 1,
        );

        const blockerUrl = '$_cdnBase/blocker.png';
        const sharedUrl = '$_cdnBase/shared_cover.png';
        const readerUrl = '$_cdnBase/reader_page.png';

        final feedActive = ValueNotifier<bool>(true);
        var activeSubscriberLoaded = false;
        var readerImageLoaded = false;

        // Hold the sole download permit so sharedUrl & readerUrl are queued.
        var blockerDone = false;
        unawaited(
          cache
              .cacheImage(
                host: _testHost,
                url: blockerUrl,
                ignoreFormat: true,
              )
              .whenComplete(() => blockerDone = true),
        );

        await pumpUntil(tester, () => started.contains('blocker.png'));

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  ValueListenableBuilder<bool>(
                    valueListenable: feedActive,
                    builder: (context, active, _) => FeedVisibilityScope(
                      isActive: active,
                      child: Row(
                        children: [
                          // Feed list cover (cancels when feed tab goes inactive)
                          ComicImage(
                            url: sharedUrl,
                            width: 60,
                            height: 80,
                            cancelWhenInactive: true,
                          ),
                          // Reader / download default (cancelWhenInactive: false)
                          ComicImage(
                            url: readerUrl,
                            width: 60,
                            height: 80,
                            onTrueSize: (_) {
                              readerImageLoaded = true;
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Separate active subscriber sharing sharedUrl (e.g. Bookshelf/Detail)
                  FeedVisibilityScope(
                    isActive: true,
                    child: ComicImage(
                      url: sharedUrl,
                      width: 60,
                      height: 80,
                      cancelWhenInactive: true,
                      onTrueSize: (_) {
                        activeSubscriberLoaded = true;
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();

        // Deactivate the feed tab BEFORE blocker finishes.
        feedActive.value = false;
        await tester.pump();

        // Release blocker -> both sharedUrl (protected by active subscriber) and
        // readerUrl (cancelWhenInactive: false) must still load cleanly with 1 HTTP each.
        blockerGate.complete();

        await pumpUntil(
          tester,
          () =>
              blockerDone &&
              activeSubscriberLoaded &&
              readerImageLoaded &&
              net.activeConcurrency == 0,
          debugInfo: () =>
              'blockerDone=$blockerDone, activeSub=$activeSubscriberLoaded, '
              'reader=$readerImageLoaded, started=$started',
        );

        expect(net.countFor('shared_cover.png'), equals(1));
        expect(net.countFor('reader_page.png'), equals(1));
        expect(find.byIcon(Icons.error_outline), findsNothing);

        // Reactivating feed tab gets instant cache hit with ZERO second HTTP request.
        feedActive.value = true;
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump();
        expect(net.countFor('shared_cover.png'), equals(1));
        expect(find.byIcon(Icons.error_outline), findsNothing);

        await unmountAndDrain(tester, net: net);
      },
    );
  });
}

class _FakeImageResponse {
  final int statusCode;
  final Uint8List body;
  final String contentType = 'image/png';

  const _FakeImageResponse({
    required this.statusCode,
    required this.body,
  });

  factory _FakeImageResponse.ok(Uint8List body) =>
      _FakeImageResponse(statusCode: 200, body: body);
}

class _ControllableImageNetwork {
  final Uint8List defaultBytes;
  final Duration defaultDelay;
  final Future<void> Function(Duration)? delayFn;
  Future<_FakeImageResponse> Function(Uri uri)? onRequest;

  final Map<String, int> _countsByName = <String, int>{};
  int activeConcurrency = 0;

  _ControllableImageNetwork({
    required this.defaultBytes,
    this.defaultDelay = Duration.zero,
    this.delayFn,
  });

  int countFor(String fileName) => _countsByName[fileName] ?? 0;

  HttpClient createClient() => _FakeHttpClient(this);

  Future<_FakeImageResponse> _handle(Uri uri) async {
    final key = uri.pathSegments.isNotEmpty ? uri.pathSegments.last : uri.path;
    _countsByName[key] = (_countsByName[key] ?? 0) + 1;
    activeConcurrency++;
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
      activeConcurrency--;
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
