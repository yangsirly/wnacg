import 'dart:async';
import 'dart:convert' show ascii;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/components/images.dart';

const String _testHost = 'https://www.wnacg.buzz';
const String _cdnBase = 'https://t4.wnimg2.cfd/data/mobilegate';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousHttpOverrides;
  late Uint8List samplePng;

  setUpAll(() {
    samplePng = _createTestPng(width: 12, height: 16, seed: 19);
  });

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _NoNetwork();
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    clearResolvedImageMemoryCache();
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() {
    try {
      feedNetwork.debugSetKind(null);
      WidgetsBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      cache.resetImageCacheForTest();
      resetContentConvertForTest();
      clearResolvedImageMemoryCache();
      PaintingBinding.instance.imageCache.clear();
    } finally {
      HttpOverrides.global = previousHttpOverrides;
    }
  });

  Future<void> initEnv(
    WidgetTester tester, {
    required PagerControllerMode controllerMode,
    required FeedNetworkKind networkKind,
    bool allowMobilePreload = false,
    _CountingImageNetwork? imageNetwork,
  }) async {
    final dir = await tester.runAsync(() async {
      // Keep synthetic temp roots under ignored build/coord43 instead of the
      // repository root; only this test's own directory is removed on teardown.
      final base = Directory(
        Directory.current.uri.resolve('build/coord43').toFilePath(),
      );
      await base.create(recursive: true);
      return base.createTemp('mobile_preload_gate_');
    });
    if (dir == null) fail('Could not create isolated storage for mobile gate test');
    // Register before initialization so failures still unmount the widgets,
    // drain disposal work, and close SQLite before deleting this test's root.
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      cache.resetImageCacheForTest();
      resetContentConvertForTest();
      clearResolvedImageMemoryCache();
      PaintingBinding.instance.imageCache.clear();
      await tester.runAsync(() async {
        await feedNetwork.setAllowMobilePreload(false);
        await closeStorage();
        if (await dir.exists()) await dir.delete(recursive: true);
        expect(await dir.exists(), isFalse);
      });
    });
    await tester.runAsync(() async {
      await initStorage(root: dir.path);
      await writeProperty('host', _testHost);
      await writeProperty('pager_controller_mode', controllerMode.toString());
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await writeProperty('pager_column_number', '1');
      await writeProperty('show_viewed_mark', 'false');
      await host_config.initHost();
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initContentConvert();
      await feedNetwork.ensureInitialized();
      await feedNetwork.setAllowMobilePreload(allowMobilePreload);
    });
    feedNetwork.debugSetKind(networkKind);
    cache.resetImageCacheForTest();
    if (imageNetwork != null) {
      cache.configureImageCacheForTest(
        httpClientFactory: imageNetwork.createClient,
        maxConcurrentDownloads: cache.defaultMaxConcurrentDownloads,
        connectionTimeout: const Duration(seconds: 5),
        requestTimeout: const Duration(seconds: 5),
      );
    }
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 8),
    String Function()? debugInfo,
  }) async {
    final watch = Stopwatch()..start();
    while (watch.elapsed < timeout) {
      await tester.pump();
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (predicate()) return;
    }
    fail(
      'Condition not met within ${timeout.inMilliseconds}ms. '
      '${debugInfo?.call() ?? ''}',
    );
  }

  Future<void> unmountAndDrain(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
  }

  List<ComicSimple> makeComics(int page, {required int count, required String prefix}) {
    final base = (page - 1) * 100;
    return List<ComicSimple>.generate(
      count,
      (i) => ComicSimple(
        id: base + i + 1,
        cover: '$_cdnBase/${prefix}_p${page}_i$i.png',
        title: '$prefix-P$page-Item$i',
        favouriteId: 0,
      ),
    );
  }

  testWidgets(
    'stream mode on mobile (switch off): blocks early next-page and offscreen cover prefetch while allowing actual end-of-list load',
    (tester) async {
      tester.view.physicalSize = const Size(400, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final net = _CountingImageNetwork(samplePng);
      await initEnv(
        tester,
        controllerMode: PagerControllerMode.stream,
        networkKind: FeedNetworkKind.mobile,
        allowMobilePreload: false,
        imageNetwork: net,
      );

      final requestedPages = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: Scaffold(
            body: ComicPager(
              showViewedMark: false,
              onPage: (page) async {
                requestedPages.add(page);
                return FetchComicResult(
                  comics: makeComics(page, count: 18, prefix: 'ms'),
                  currentPage: page,
                  maxPage: 2,
                );
              },
            ),
          ),
        ),
      );

      await pumpUntil(
        tester,
        () => find.text('已加载 1 / 2 页').evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();

      // Idle: zero page 2 fetch and zero far-offscreen cover prefetches.
      expect(requestedPages, equals(<int>[1]));
      for (var i = 14; i < 18; i++) {
        expect(
          net.countFor('ms_p1_i$i.png'),
          0,
          reason: 'Offscreen cover ms_p1_i$i.png must not be prefetched while idle',
        );
      }

      // Mid-list forward and reverse scroll: still zero speculative page 2 or offscreen cover prefetch.
      final scrollable = find.byType(Scrollable).first;
      await tester.drag(scrollable, const Offset(0, -180));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.drag(scrollable, const Offset(0, 60));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();

      final midPos = tester.state<ScrollableState>(scrollable).position;
      expect(midPos.extentAfter, greaterThan(400));
      expect(requestedPages, equals(<int>[1]));
      expect(net.countFor('ms_p1_i16.png'), 0);
      expect(net.countFor('ms_p1_i17.png'), 0);
      expect(net.countFor('ms_p2_i0.png'), 0);

      // Scroll all the way to the actual end of the list -> page 2 loads on demand.
      for (var i = 0; i < 14 && !requestedPages.contains(2); i++) {
        await tester.drag(scrollable, const Offset(0, -320));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await pumpUntil(
        tester,
        () => find.text('已加载 2 / 2 页').evaluate().isNotEmpty,
      );
      expect(requestedPages, equals(<int>[1, 2]));
      expect(find.byKey(comicPagerLoadMoreKey), findsNothing);

      // Overscroll past terminal page -> never requests page 3.
      await tester.drag(scrollable, const Offset(0, -400));
      await tester.pump(const Duration(milliseconds: 200));
      expect(requestedPages, equals(<int>[1, 2]));
      expect(tester.takeException(), isNull);

      await unmountAndDrain(tester);
    },
  );

  testWidgets(
    'stream mode on mobile (switch off): short unscrollable first screen never prefetches and allows explicit continue by tap and forward overscroll',
    (tester) async {
      tester.view.physicalSize = const Size(411, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final net = _CountingImageNetwork(samplePng);
      await initEnv(
        tester,
        controllerMode: PagerControllerMode.stream,
        networkKind: FeedNetworkKind.mobile,
        allowMobilePreload: false,
        imageNetwork: net,
      );

      final requestedPages = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: Scaffold(
            body: ComicPager(
              showViewedMark: false,
              onPage: (page) async {
                requestedPages.add(page);
                return FetchComicResult(
                  comics: makeComics(page, count: 2, prefix: 'short'),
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
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();

      final scrollable = find.byType(Scrollable).first;
      final pos = tester.state<ScrollableState>(scrollable).position;
      expect(pos.maxScrollExtent, equals(0.0));
      expect(requestedPages, equals(<int>[1]));
      expect(net.countFor('short_p2_i0.png'), 0);
      expect(find.byKey(comicPagerLoadMoreKey), findsOneWidget);
      expect(find.text('加载下一页'), findsOneWidget);

      // Explicit tap on load-more card loads page 2 cleanly.
      await tester.tap(find.byKey(comicPagerLoadMoreKey));
      await pumpUntil(
        tester,
        () => find.text('已加载 2 / 3 页').evaluate().isNotEmpty,
      );
      expect(requestedPages, equals(<int>[1, 2]));
      expect(find.text('short-P2-Item0'), findsOneWidget);
      expect(find.byKey(comicPagerLoadMoreKey), findsOneWidget);

      // Still unscrollable after page 2: explicit forward overscroll also loads page 3.
      expect(
        tester.state<ScrollableState>(scrollable).position.maxScrollExtent,
        equals(0.0),
      );
      await tester.drag(scrollable, const Offset(0, -180));
      await pumpUntil(
        tester,
        () => find.text('已加载 3 / 3 页').evaluate().isNotEmpty,
      );
      expect(requestedPages, equals(<int>[1, 2, 3]));
      expect(find.text('short-P3-Item0'), findsOneWidget);
      expect(find.byKey(comicPagerLoadMoreKey), findsNothing);
      expect(tester.takeException(), isNull);

      await unmountAndDrain(tester);
    },
  );

  testWidgets(
    'pager mode on mobile: switch off blocks scroll prefetch but explicit next-page works; switch on restores prefetch',
    (tester) async {
      tester.view.physicalSize = const Size(400, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final net = _CountingImageNetwork(samplePng);
      await initEnv(
        tester,
        controllerMode: PagerControllerMode.pager,
        networkKind: FeedNetworkKind.mobile,
        allowMobilePreload: false,
        imageNetwork: net,
      );

      final requestedPages = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: Scaffold(
            body: ComicPager(
              showViewedMark: false,
              onPage: (page) async {
                requestedPages.add(page);
                return FetchComicResult(
                  comics: makeComics(page, count: 18, prefix: 'pm'),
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

      // Scroll down page 1 into the normal prefetchLead zone with mobile switch OFF
      // -> must still issue zero page 2 or far-offscreen cover prefetches.
      final scrollable = find.byType(Scrollable).first;
      await tester.drag(scrollable, const Offset(0, -550));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.drag(scrollable, const Offset(0, -550));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();
      expect(requestedPages, equals(<int>[1]));
      expect(net.countFor('pm_p1_i17.png'), 0);
      expect(net.countFor('pm_p2_i0.png'), 0);

      // Explicit tap on 下一页 still fetches page 2 normally.
      await tester.tap(find.text('下一页'));
      await pumpUntil(
        tester,
        () => find.text('第 2 / 3 页').evaluate().isNotEmpty,
      );
      expect(requestedPages, equals(<int>[1, 2]));

      // Enable mobile preload -> scrolling into the same prefetchLead zone on
      // page 2 prefetches page 3 and warms its cover.
      await tester.runAsync(() => feedNetwork.setAllowMobilePreload(true));
      await tester.pump();
      await tester.drag(scrollable, const Offset(0, -550));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.drag(scrollable, const Offset(0, -550));
      await pumpUntil(
        tester,
        () => requestedPages.contains(3) && net.countFor('pm_p3_i0.png') >= 1,
        debugInfo: () => 'pages=$requestedPages p3cov=${net.countFor('pm_p3_i0.png')}',
      );
      expect(requestedPages, equals(<int>[1, 2, 3]));

      // Tapping 下一页 reuses prefetched page 3 with zero duplicate request.
      await tester.tap(find.text('下一页'));
      await tester.pump();
      expect(find.text('第 3 / 3 页'), findsOneWidget);
      expect(requestedPages, equals(<int>[1, 2, 3]));
      expect(tester.takeException(), isNull);

      await unmountAndDrain(tester);
    },
  );

  testWidgets(
    'dynamic switch Wi-Fi -> mobile (switch off) cancels in-flight prefetch and reveals explicit load-more; enabling mobile switch resumes preload',
    (tester) async {
      tester.view.physicalSize = const Size(400, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final net = _CountingImageNetwork(samplePng);
      await initEnv(
        tester,
        controllerMode: PagerControllerMode.stream,
        networkKind: FeedNetworkKind.wifi,
        allowMobilePreload: false,
        imageNetwork: net,
      );

      final requestedPages = <int>[];
      final firstPage2Gate = Completer<FetchComicResult>();
      var page2Calls = 0;

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: Scaffold(
            body: ComicPager(
              showViewedMark: false,
              onPage: (page) {
                requestedPages.add(page);
                if (page == 2 && ++page2Calls == 1) {
                  return firstPage2Gate.future;
                }
                return Future<FetchComicResult>.value(
                  FetchComicResult(
                    comics: makeComics(page, count: 14, prefix: 'dyn'),
                    currentPage: page,
                    maxPage: 4,
                  ),
                );
              },
            ),
          ),
        ),
      );

      // On Wi-Fi, page 2 prefetch starts automatically without bottom scroll.
      await pumpUntil(
        tester,
        () => find.text('已加载 1 / 4 页').evaluate().isNotEmpty &&
            requestedPages.contains(2),
      );
      expect(requestedPages, equals(<int>[1, 2]));
      expect(find.byKey(comicPagerLoadMoreKey), findsNothing);

      // Switch to mobile (switch off): cancels in-flight prefetch epoch and discards stale result.
      feedNetwork.debugSetKind(FeedNetworkKind.mobile);
      await tester.pump();
      firstPage2Gate.complete(
        FetchComicResult(
          comics: makeComics(2, count: 14, prefix: 'stale'),
          currentPage: 2,
          maxPage: 4,
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('已加载 1 / 4 页'), findsOneWidget);
      expect(find.text('stale-P2-Item0'), findsNothing);

      // Mid-list scroll under mobile(off) must not issue a new page 2 request.
      final scrollable = find.byType(Scrollable).first;
      await tester.drag(scrollable, const Offset(0, -180));
      await tester.pump(const Duration(milliseconds: 200));
      expect(requestedPages, equals(<int>[1, 2]));

      // Turn mobile preload ON -> resumes preloading automatically.
      await tester.runAsync(() => feedNetwork.setAllowMobilePreload(true));
      await tester.pump();
      await pumpUntil(
        tester,
        () => requestedPages.length >= 3,
        debugInfo: () => 'pages=$requestedPages',
      );
      expect(requestedPages, equals(<int>[1, 2, 2]));
      expect(find.byKey(comicPagerLoadMoreKey), findsNothing);
      expect(tester.takeException(), isNull);

      await unmountAndDrain(tester);
    },
  );
}

class _CountingImageNetwork {
  final Uint8List defaultBytes;
  final Map<String, int> _countsByName = <String, int>{};

  _CountingImageNetwork(this.defaultBytes);

  int countFor(String fileName) => _countsByName[fileName] ?? 0;

  HttpClient createClient() => _FakeHttpClient(this);

  Future<Uint8List> _handle(Uri uri) async {
    final key = uri.pathSegments.isNotEmpty ? uri.pathSegments.last : uri.path;
    _countsByName[key] = (_countsByName[key] ?? 0) + 1;
    return defaultBytes;
  }
}

class _FakeHttpClient implements HttpClient {
  final _CountingImageNetwork _net;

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
  final _CountingImageNetwork _net;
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
    final bytes = await _net._handle(uri);
    return _FakeHttpClientResponse(bytes);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final Uint8List _bytes;
  final _FakeHttpHeaders _headers = _FakeHttpHeaders();

  _FakeHttpClientResponse(this._bytes) {
    _headers.set(HttpHeaders.contentTypeHeader, 'image/png');
  }

  @override
  int get statusCode => 200;

  @override
  int get contentLength => _bytes.length;

  @override
  HttpHeaders get headers => _headers;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_bytes).listen(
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

class _NoNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Real networking disabled in mobile gate test');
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
