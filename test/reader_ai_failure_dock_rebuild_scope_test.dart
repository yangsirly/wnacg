import 'dart:async' show StreamSubscription;
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';
import 'dart:typed_data' show Uint8List;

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
import 'package:wnacg/screens/components/ai_reader.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/components/reader_press_zoom.dart';
import 'package:zoomable_positioned_list/zoomable_positioned_list.dart'
    as zoomable;

import '../tool/synthetic_png.dart';

class _RebuildCounter {
  _RebuildCounter(Iterable<Element> initialElements)
    : _seenElements = Set<Element>.of(initialElements);

  final Set<Element> _seenElements;
  int comicReader = 0;
  int appBar = 0;
  int readerPressZoom = 0;
  int zoomablePositionedList = 0;

  void record(Element element, bool _) {
    final isExisting = !_seenElements.add(element);
    if (!isExisting) return;
    final widget = element.widget;
    if (widget.runtimeType.toString() == '_ComicReader') {
      comicReader++;
    } else if (widget is AppBar) {
      appBar++;
    } else if (widget is ReaderPressZoom) {
      readerPressZoom++;
    } else if (widget is zoomable.ZoomablePositionedList) {
      zoomablePositionedList++;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_ai_dock_scope_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initReaderConfigs() async {
    await methods.saveProperty(
      k: 'readerType',
      v: ReaderType.webtoon.toString(),
    );
    await methods.saveProperty(
      k: 'readerDirection',
      v: ReaderDirection.topToBottom.toString(),
    );
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: ReaderControllerType.controller.toString(),
    );
    await methods.saveProperty(
      k: 'reader_slider_position',
      v: ReaderSliderPosition.bottom.toString(),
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
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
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

  testWidgets(
    'AI polling ticks with empty pageFailures trigger 0 _ComicReader, AppBar, ReaderPressZoom, and ZoomablePositionedList rebuilds while failure dock still appears and updates on fullscreen toggle',
    (tester) async {
      tester.view.physicalSize = const Size(420, 880);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: 24);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetPadding();
      });

      final root = await createTempRoot(tester, 'polling_');
      final pages = List<ComicPage>.generate(
        4,
        (i) => ComicPage(
          caption: '${i + 1}.png',
          url: 'https://img4.wnimg2.cfd/data/sc/ai_dock_scope_$i.png',
        ),
      );

      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initReaderConfigs();
        final png = _createTestPng(width: 100, height: 150);
        for (final page in pages) {
          await _seedDiskCacheImage(
            url: page.url,
            pngBytes: png,
            width: 100,
            height: 150,
          );
        }
      });

      var mcolorStatusPolls = 0;
      var emitFailureResult = false;
      final page1Path = Uri.parse(pages.first.url).path.replaceFirst('/', '');

      HttpOverrides.global = _DynamicMockAiHttpOverrides((Uri url) {
        final act = url.queryParameters['act'];
        if (act == 'mtr_status') {
          return jsonEncode(const <String, dynamic>{'ok': 1, 'state': 'none'});
        }
        if (act == 'mcolor_status') {
          mcolorStatusPolls++;
          if (!emitFailureResult) {
            return jsonEncode(const <String, dynamic>{
              'ok': 1,
              'state': 'running',
              'done': 0,
              'total': 4,
            });
          }
          return jsonEncode(const <String, dynamic>{
            'ok': 1,
            'state': 'done',
            'total': 4,
          });
        }
        if (act == 'mcolor_result') {
          return jsonEncode(<String, dynamic>{
            'ok': 1,
            'state': 'done',
            'pages': <String, dynamic>{
              page1Path: const <String, dynamic>{
                'url': 'http://blocked.example/dock1.jpg',
              },
            },
          });
        }
        return null;
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
          navigatorObservers: [routeObserver],
          home: ComicReaderScreen(
            comic: const ComicSimple(
              id: 92099,
              cover: 'https://img4.wnimg2.cfd/data/sc/cover.png',
              title: 'AI Dock Scope Test',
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
            find.byType(AiReaderButton).evaluate().isNotEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty,
      );

      // Enable AI color while backend reports state=running (starts 3s polling, empty pageFailures).
      await tester.tap(find.byType(AiReaderButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byKey(const ValueKey<String>('ai_switch_color')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byTooltip('关闭'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Wait for the initial enabled poll to settle and schedule the 3s timer.
      await _pumpUntil(tester, () => mcolorStatusPolls >= 2);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();

      final pollsBefore = mcolorStatusPolls;
      final counter = _RebuildCounter(tester.allElements);
      debugOnRebuildDirtyWidget = counter.record;
      try {
        for (var tick = 0; tick < 4; tick++) {
          await tester.pump(const Duration(seconds: 3));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
        }
      } finally {
        debugOnRebuildDirtyWidget = null;
      }

      expect(mcolorStatusPolls, greaterThanOrEqualTo(pollsBefore + 3));
      expect(counter.comicReader, equals(0));
      expect(counter.appBar, equals(0));
      expect(counter.readerPressZoom, equals(0));
      expect(counter.zoomablePositionedList, equals(0));
      expect(
        find.byKey(const ValueKey<String>('reader_ai_failure_dock')),
        findsNothing,
      );

      // Complete color job with a blocked URL so page 1 fails and dock appears.
      emitFailureResult = true;
      await tester.pump(const Duration(seconds: 3));
      await _pumpUntil(
        tester,
        () => find
            .byKey(const ValueKey<String>('reader_ai_failure_dock'))
            .evaluate()
            .isNotEmpty,
      );

      final dockRectChrome = tester.getRect(
        find.byKey(const ValueKey<String>('reader_ai_failure_dock')),
      );
      final appBarRect = tester.getRect(find.byType(AppBar));
      expect(dockRectChrome.top, greaterThanOrEqualTo(appBarRect.bottom - 0.5));

      // Toggle fullscreen -> dock updates SafeArea top inset immediately.
      await tester.tap(find.byIcon(Icons.fullscreen));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(AppBar), findsNothing);
      final dockRectFullscreen = tester.getRect(
        find.byKey(const ValueKey<String>('reader_ai_failure_dock')),
      );
      expect(dockRectFullscreen.top, greaterThanOrEqualTo(24));
      expect(dockRectFullscreen.top, lessThan(dockRectChrome.top));

      expect(tester.takeException(), isNull);
      await unmountAndFlush(tester);
    },
  );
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
    reason:
        'Timed out waiting for condition in reader_ai_failure_dock_rebuild_scope_test.',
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
}) => encodeRgbaPng(
  width: width,
  height: height,
  pixelAt: (x, y) => (
    (seed * 37 + x * 13) & 0xFF,
    (seed * 53 + y * 17) & 0xFF,
    (seed * 71 + x + y) & 0xFF,
    0xFF,
  ),
);

class _DynamicMockAiHttpOverrides extends HttpOverrides {
  _DynamicMockAiHttpOverrides(this._responder);

  final String? Function(Uri url) _responder;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _DynamicMockAiHttpClient(_responder);
}

class _DynamicMockAiHttpClient implements HttpClient {
  _DynamicMockAiHttpClient(this._responder);

  final String? Function(Uri url) _responder;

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
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final body = _responder(url);
    if (body != null) {
      return _MockAiJsonRequest(body);
    }
    throw const SocketException('Offline test: unmocked URL');
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw const SocketException('Offline test');
}

class _MockAiJsonRequest implements HttpClientRequest {
  _MockAiJsonRequest(this._body);

  final String _body;
  final HttpHeaders _headers = _MockAiHttpHeaders();

  @override
  HttpHeaders get headers => _headers;

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  bool persistentConnection = true;

  @override
  int contentLength = -1;

  @override
  Future<dynamic> addStream(Stream<List<int>> stream) async {
    await for (final _ in stream) {}
  }

  @override
  Future<HttpClientResponse> close() async => _MockAiJsonResponse(_body);

  @override
  void add(List<int> data) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _MockAiHttpHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  void removeAll(String name) {}

  @override
  void forEach(void Function(String name, List<String> values) action) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _MockAiJsonResponse extends Stream<List<int>>
    implements HttpClientResponse {
  _MockAiJsonResponse(String body) : _bytes = utf8.encode(body);

  final List<int> _bytes;
  final HttpHeaders _headers = _MockAiHttpHeaders();

  @override
  int get statusCode => 200;

  @override
  String get reasonPhrase => 'OK';

  @override
  int get contentLength => _bytes.length;

  @override
  HttpHeaders get headers => _headers;

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  bool get isRedirect => false;

  @override
  bool get persistentConnection => false;

  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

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
  dynamic noSuchMethod(Invocation invocation) => null;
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
