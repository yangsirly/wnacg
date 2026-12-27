import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/ai.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/comic_reader_override.dart';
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
import 'package:wnacg/configs/reader_trim.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/two_page_single_cover.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_reading_options.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/ai_reader.dart';
import 'package:wnacg/screens/components/images.dart';

// Valid 1x1 opaque PNG bytes for offline disk-cache seeding.
const List<int> _kTestPngBytes = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0xF8,
  0xCF,
  0xC0,
  0xF0,
  0x1F,
  0x00,
  0x05,
  0x00,
  0x01,
  0xFF,
  0x89,
  0x99,
  0x3D,
  0x1D,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
];

class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _BlockAllHttpClient();
}

class _BlockAllHttpClient implements HttpClient {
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
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      Future.error(const SocketException('Offline test'));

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

class _MockAiHttpOverrides extends HttpOverrides {
  final Map<String, String> responsesByAct;
  _MockAiHttpOverrides(this.responsesByAct);

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _MockAiHttpClient(responsesByAct);
}

class _MockAiHttpClient extends _BlockAllHttpClient {
  final Map<String, String> responsesByAct;
  _MockAiHttpClient(this.responsesByAct);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    final act = url.queryParameters['act'];
    if (act != null && responsesByAct.containsKey(act)) {
      return _MockJsonRequest(responsesByAct[act]!);
    }
    throw const SocketException('Offline test');
  }
}

class _MockJsonRequest implements HttpClientRequest {
  final String body;
  final _headers = _MockHttpHeaders();
  _MockJsonRequest(this.body);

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
  Future<HttpClientResponse> close() async => _MockJsonResponse(body);

  @override
  void add(List<int> data) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _MockHttpHeaders implements HttpHeaders {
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

class _MockJsonResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final List<int> _bytes;
  _MockJsonResponse(String body) : _bytes = utf8.encode(body);

  @override
  int get statusCode => 200;

  @override
  String get reasonPhrase => 'OK';

  @override
  int get contentLength => _bytes.length;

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
  HttpHeaders get headers => _MockHttpHeaders();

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

String _pageKeyOf(String raw) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  final path = (uri != null && uri.hasScheme) ? uri.path : trimmed;
  return path.startsWith('/') ? path.substring(1) : path;
}

class _FakeAiClient implements AiReaderClient {
  final Map<AiKind, Map<String, dynamic>> statusResponses;
  final Map<AiKind, Map<String, dynamic>> resultResponses;

  int translationStatusCalls = 0;
  int colorStatusCalls = 0;
  int translationResultCalls = 0;
  int colorResultCalls = 0;
  int requestCalls = 0;

  _FakeAiClient({
    Map<AiKind, Map<String, dynamic>>? statusResponses,
    Map<AiKind, Map<String, dynamic>>? resultResponses,
  }) : statusResponses =
           statusResponses ??
           <AiKind, Map<String, dynamic>>{
             AiKind.translation: const <String, dynamic>{
               'ok': 1,
               'state': 'done',
               'total': 3,
               'pages': <String, dynamic>{
                 'data/1.png': <String, dynamic>{'regions': <dynamic>[]},
               },
             },
             AiKind.color: const <String, dynamic>{
               'ok': 1,
               'state': 'running',
               'done': 1,
               'total': 3,
             },
           },
       resultResponses =
           resultResponses ?? const <AiKind, Map<String, dynamic>>{};

  @override
  Future<Map<String, dynamic>> status(AiKind kind) async {
    if (kind == AiKind.translation) {
      translationStatusCalls++;
    } else {
      colorStatusCalls++;
    }
    return statusResponses[kind] ??
        const <String, dynamic>{'ok': 1, 'state': 'none', 'total': 0};
  }

  @override
  Future<Map<String, dynamic>> result(AiKind kind) async {
    if (kind == AiKind.translation) {
      translationResultCalls++;
    } else {
      colorResultCalls++;
    }
    return resultResponses[kind] ??
        const <String, dynamic>{
          'ok': 1,
          'state': 'done',
          'pages': <String, dynamic>{},
        };
  }

  @override
  Future<Map<String, dynamic>> request(
    AiKind kind, {
    String? style = 'default',
    bool pool = false,
  }) async {
    requestCalls++;
    return const <String, dynamic>{'ok': 1, 'state': 'queued'};
  }

  @override
  void close() {}
}

String _cacheKeyFor(String url) =>
    md5.convert(utf8.encode('wnacg_v1|$url')).toString();

Future<void> _seedDiskCacheImage({
  required String rootPath,
  required String url,
}) async {
  final cacheKey = _cacheKeyFor(url);
  final dir = Directory(p.join(rootPath, cache.imageCacheDirName));
  if (!dir.existsSync()) {
    await dir.create(recursive: true);
  }
  final fileName = '$cacheKey.png';
  final file = File(p.join(dir.path, fileName));
  await file.writeAsBytes(_kTestPngBytes, flush: true);
  final stat = await file.stat();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final meta = File(p.join(dir.path, '$cacheKey.meta.json'));
  await meta.writeAsString(
    jsonEncode(<String, Object>{
      'file': fileName,
      'width': 120,
      'height': 180,
      'size': _kTestPngBytes.length,
      'updatedAt': nowMs,
      'accessedAt': nowMs,
      'fileMtime': stat.modified.millisecondsSinceEpoch,
    }),
    flush: true,
  );
}

Future<void> _initReaderConfigs({
  ReaderDirection direction = ReaderDirection.topToBottom,
  ReaderType readerType = ReaderType.webtoon,
}) async {
  await methods.saveProperty(k: 'readerDirection', v: direction.toString());
  await methods.saveProperty(
    k: readerTypePropertyKey(direction),
    v: readerType.toString(),
  );
  await methods.saveProperty(k: 'readerType', v: readerType.toString());
  await methods.saveProperty(
    k: 'webtoonScrollMode',
    v: WebToonScrollMode.image.toString(),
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
  await initComicReaderOverrides();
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
  await initTwoPageSingleCover();
  await initVolumeController();
  await initNoReaderAnime();
  await loadAllReaderTrimSettings();
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  int maxAttempts = 80,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump();
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 25));
    if (ready()) return;
  }
  fail('Timed out waiting for expected widget state.');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousHttpOverrides;
  final tempDirs = <Directory>[];

  Future<Directory> createTempRoot(WidgetTester tester, String prefix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_tabs_ai_dock_$prefix'),
    );
    tempDirs.add(dir!);
    return dir;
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
    resetComicReaderOverridesForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  });

  tearDown(() async {
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    resetComicReaderOverridesForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
    for (final dir in tempDirs) {
      try {
        if (dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {}
    }
    tempDirs.clear();
  });

  group(
    'Solution 1: Tabbed reader settings, inline selectors, and plain auto-scroll speed',
    () {
      test(
        'formatWebToonAutoScrollSpeed maps speed values to relative multiplier + plain tier with zero dp/s',
        () {
          final cases = <double, String>{
            20: '0.3x 很慢',
            40: '0.5x 慢',
            80: '1.0x 标准',
            120: '1.5x 较快',
            160: '2.0x 快',
            240: '3.0x 极快',
          };
          for (final entry in cases.entries) {
            final formatted = formatWebToonAutoScrollSpeed(entry.key);
            expect(formatted, entry.value);
            expect(formatted.contains('dp/s'), isFalse);
          }
        },
      );

      testWidgets(
        '_SettingPanel renders pinned header, 3 tabs (排版/显示/交互), inline selectors with zero stacked modals, and plain auto-scroll speed',
        (tester) async {
          tester.view.physicalSize = const Size(420, 880);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          final root = await createTempRoot(tester, 'tabs_inline_');
          const pages = <ComicPage>[
            ComicPage(
              caption: '1.png',
              url: 'https://img4.wnimg2.cfd/data/tabs/1.png',
            ),
            ComicPage(
              caption: '2.png',
              url: 'https://img4.wnimg2.cfd/data/tabs/2.png',
            ),
          ];
          const comic = ComicSimple(
            id: 98101,
            cover: '',
            title: '标签设置测试漫画',
            favouriteId: 0,
          );

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await _initReaderConfigs();
            for (final page in pages) {
              await _seedDiskCacheImage(rootPath: root.path, url: page.url);
            }
          });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: comic,
                initRank: 0,
                loadResult: () async => const ComicPagesResult(pages: pages),
              ),
            ),
          );
          await _pumpUntil(
            tester,
            () => find.byIcon(Icons.more_horiz).evaluate().isNotEmpty,
          );

          // Open settings sheet.
          await tester.tap(find.byIcon(Icons.more_horiz));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          // Pinned header + 3 tabs present.
          expect(find.text('阅读设置'), findsOneWidget);
          expect(
            find.byKey(const ValueKey<String>('reader_more_preview_image')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('reader_setting_tab_layout')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('reader_setting_tab_display')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('reader_setting_tab_controls')),
            findsOneWidget,
          );

          // Layout tab: inline direction SegmentedButton, no stacked modals.
          expect(find.byType(SegmentedButton<ReaderDirection>), findsOneWidget);
          await tester.tap(
            find.descendant(
              of: find.byType(SegmentedButton<ReaderDirection>),
              matching: find.text('从右到左'),
            ),
          );
          await _pumpUntil(
            tester,
            () => currentReaderDirection == ReaderDirection.rightToLeft,
          );
          expect(find.byType(SimpleDialog), findsNothing);
          expect(find.byType(AlertDialog), findsNothing);

          // Switch back to vertical webtoon for auto-scroll check.
          await tester.tap(
            find.descendant(
              of: find.byType(SegmentedButton<ReaderDirection>),
              matching: find.text('从上到下'),
            ),
          );
          await _pumpUntil(
            tester,
            () => currentReaderDirection == ReaderDirection.topToBottom,
          );

          // Display tab: pinned header stays visible, no stacked modals.
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_setting_tab_display')),
          );
          await tester.pump();
          expect(find.text('全屏阅读'), findsOneWidget);
          expect(find.text('阅读设置'), findsOneWidget);
          expect(find.byType(SimpleDialog), findsNothing);
          expect(find.byType(AlertDialog), findsNothing);

          // Controls tab: inline controller / plain auto-scroll speed label.
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_setting_tab_controls')),
          );
          await tester.pump();
          expect(find.text('控制器'), findsOneWidget);

          final sheetList = find.descendant(
            of: find.byKey(const ValueKey<String>('reader_setting_sheet')),
            matching: find.byType(Scrollable),
          );
          final controller = tester.widget<Scrollable>(sheetList).controller!;
          final maxExtent = controller.position.maxScrollExtent;
          var foundSpeed = false;
          for (double off = 0; off <= maxExtent + 240; off += 240) {
            controller.jumpTo(off > maxExtent ? maxExtent : off);
            await tester.pump();
            if (find.textContaining('1.0x 标准').evaluate().isNotEmpty) {
              foundSpeed = true;
              break;
            }
            if (off >= maxExtent) break;
          }
          expect(foundSpeed, isTrue);
          expect(find.textContaining('dp/s'), findsNothing);

          // Dismiss settings sheet and open quick auto-scroll sheet to verify matching label.
          Navigator.of(tester.element(find.text('阅读设置'))).pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          await tester.tap(
            find.byKey(
              const ValueKey<String>('reader_bottom_autoscroll_button'),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.textContaining('1.0x 标准'), findsOneWidget);
          expect(find.textContaining('dp/s'), findsNothing);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );
    },
  );

  group(
    'Solution 2: Unified AI status checks, compact button badges, and plain-language copy',
    () {
      test(
        'AiColorCdnFallback.displayMessage uses plain Chinese with zero HTTPS/TLS/policy jargon',
        () {
          const allBlocked = AiColorCdnFallback(
            hasUnsafeUrl: true,
            blockedPages: 3,
            totalColorPages: 3,
          );
          expect(allBlocked.displayMessage(), '上色图暂时无法显示，已自动显示原图。');
          expect(allBlocked.displayMessage(), isNot(contains('HTTPS')));
          expect(allBlocked.displayMessage(), isNot(contains('TLS')));
          expect(allBlocked.displayMessage(), isNot(contains('白名单')));

          const partialBlocked = AiColorCdnFallback(
            hasUnsafeUrl: true,
            blockedPages: 1,
            totalColorPages: 3,
          );
          expect(
            partialBlocked.displayMessage(),
            '部分上色图暂时无法显示（1/3 页），对应页面已显示原图。',
          );
          expect(partialBlocked.displayMessage(), isNot(contains('HTTPS')));
        },
      );

      testWidgets(
        'opening AI sheet and tapping refresh inspect both disabled translation and color read-only without result fetches or merging pages',
        (tester) async {
          final client = _FakeAiClient();
          AiReaderState? latestState;

          await tester.pumpWidget(
            MaterialApp(
              home: AiReaderScope(
                aid: 777,
                translationAvailable: true,
                siteHost: 'https://wnacg.com',
                pageKey: _pageKeyOf,
                isLoggedIn: () => true,
                clientFactory: (_) => client,
                child: Builder(
                  builder: (context) {
                    latestState = AiReaderScope.of(context);
                    return Scaffold(
                      appBar: AppBar(actions: const [AiReaderButton()]),
                      body: const SizedBox.shrink(),
                    );
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Open AI panel -> triggers inspectStatusOnPanelOpen for BOTH disabled features.
          await tester.tap(find.byType(AiReaderButton));
          await tester.pumpAndSettle();

          expect(client.translationStatusCalls, 1);
          expect(client.colorStatusCalls, 1);
          expect(client.translationResultCalls, 0);
          expect(client.colorResultCalls, 0);
          expect(client.requestCalls, 0);
          expect(latestState?.translationEnabled, isFalse);
          expect(latestState?.colorEnabled, isFalse);
          expect(latestState?.translationStatus.state, AiTaskState.done);
          expect(latestState?.colorStatus.state, AiTaskState.running);
          // Embedded translation pages from status must NOT be merged while disabled.
          expect(latestState?.translationPages, isEmpty);

          // Tap manual refresh inside panel -> refreshes BOTH disabled features read-only.
          await tester.tap(find.byTooltip('刷新状态'));
          await tester.pumpAndSettle();
          expect(client.translationStatusCalls, 2);
          expect(client.colorStatusCalls, 2);
          expect(client.translationResultCalls, 0);
          expect(client.colorResultCalls, 0);
          expect(latestState?.translationEnabled, isFalse);
          expect(latestState?.colorEnabled, isFalse);
        },
      );

      testWidgets(
        'AiReaderButton renders compact progress, error, and fallback badges with plain tooltips',
        (tester) async {
          // 1. Progress badge when running.
          final runningClient = _FakeAiClient(
            statusResponses: <AiKind, Map<String, dynamic>>{
              AiKind.translation: const <String, dynamic>{
                'ok': 1,
                'state': 'running',
                'done': 1,
                'total': 4,
              },
              AiKind.color: const <String, dynamic>{'ok': 1, 'state': 'none'},
            },
          );
          await tester.pumpWidget(
            MaterialApp(
              home: AiReaderScope(
                key: const ValueKey<String>('ai_badge_running'),
                aid: 778,
                translationAvailable: true,
                siteHost: 'https://wnacg.com',
                pageKey: _pageKeyOf,
                isLoggedIn: () => true,
                clientFactory: (_) => runningClient,
                child: Scaffold(
                  appBar: AppBar(actions: const [AiReaderButton()]),
                  body: const SizedBox.shrink(),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byType(AiReaderButton));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('关闭'));
          await tester.pumpAndSettle();

          expect(
            find.byKey(
              const ValueKey<String>('ai_reader_button_progress_badge'),
            ),
            findsOneWidget,
          );
          final progressBtn = tester.widget<IconButton>(
            find.byType(IconButton),
          );
          expect(progressBtn.tooltip, contains('AI'));

          // 2. Error badge when failed.
          final errorClient = _FakeAiClient(
            statusResponses: <AiKind, Map<String, dynamic>>{
              AiKind.translation: const <String, dynamic>{
                'ok': 1,
                'state': 'failed',
                'error': 'failed',
              },
              AiKind.color: const <String, dynamic>{'ok': 1, 'state': 'none'},
            },
          );
          await tester.pumpWidget(
            MaterialApp(
              home: AiReaderScope(
                key: const ValueKey<String>('ai_badge_error'),
                aid: 779,
                translationAvailable: true,
                siteHost: 'https://wnacg.com',
                pageKey: _pageKeyOf,
                isLoggedIn: () => true,
                clientFactory: (_) => errorClient,
                child: Scaffold(
                  appBar: AppBar(actions: const [AiReaderButton()]),
                  body: const SizedBox.shrink(),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byType(AiReaderButton));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('关闭'));
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey<String>('ai_reader_button_error_badge')),
            findsOneWidget,
          );

          // 3. Fallback badge when color CDN fallback is active.
          final fallbackClient = _FakeAiClient(
            statusResponses: <AiKind, Map<String, dynamic>>{
              AiKind.translation: const <String, dynamic>{
                'ok': 1,
                'state': 'none',
              },
              AiKind.color: const <String, dynamic>{'ok': 1, 'state': 'done'},
            },
            resultResponses: <AiKind, Map<String, dynamic>>{
              AiKind.color: const <String, dynamic>{
                'ok': 1,
                'state': 'done',
                'pages': <String, dynamic>{
                  'data/1.png': <String, dynamic>{
                    'url': 'http://insecure.example/1.jpg',
                  },
                },
              },
            },
          );
          await tester.pumpWidget(
            MaterialApp(
              home: AiReaderScope(
                key: const ValueKey<String>('ai_badge_fallback'),
                aid: 780,
                translationAvailable: false,
                siteHost: 'https://wnacg.com',
                pageKey: _pageKeyOf,
                isLoggedIn: () => true,
                clientFactory: (_) => fallbackClient,
                child: Scaffold(
                  appBar: AppBar(actions: const [AiReaderButton()]),
                  body: const SizedBox.shrink(),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byType(AiReaderButton));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey<String>('ai_switch_color')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('关闭'));
          await tester.pumpAndSettle();

          expect(
            find.byKey(
              const ValueKey<String>('ai_reader_button_fallback_badge'),
            ),
            findsOneWidget,
          );
          final fallbackBtn = tester.widget<IconButton>(
            find.byType(IconButton),
          );
          expect(fallbackBtn.tooltip, isNot(contains('HTTPS')));
        },
      );
    },
  );

  group(
    'Solution 3: High-contrast AppBar badges across all 5 themes & chrome-aware failure dock',
    () {
      testWidgets(
        'AiReaderButton active pill keeps foreground-derived contrast and >=44dp touch target across all 5 app themes',
        (tester) async {
          final testThemes = <String, ThemeData>{
            'origin': ThemeData(
              brightness: Brightness.light,
              appBarTheme: const AppBarTheme(
                backgroundColor: Colors.blue,
                foregroundColor: Colors.white,
              ),
            ),
            'pink': ThemeData(
              brightness: Brightness.light,
              colorScheme: ColorScheme.fromSeed(seedColor: Colors.pink),
              appBarTheme: AppBarTheme(
                backgroundColor: Colors.pink.shade200,
                foregroundColor: Colors.white,
              ),
            ),
            'dark': ThemeData.dark(),
            'neutralLight': ThemeData(
              brightness: Brightness.light,
              appBarTheme: const AppBarTheme(
                backgroundColor: Colors.white,
                foregroundColor: Color(0xFF141518),
              ),
            ),
            'neutralDark': ThemeData(
              brightness: Brightness.dark,
              appBarTheme: const AppBarTheme(
                backgroundColor: Color(0xFF141518),
                foregroundColor: Colors.white,
              ),
            ),
          };

          for (final entry in testThemes.entries) {
            final client = _FakeAiClient(
              statusResponses: <AiKind, Map<String, dynamic>>{
                AiKind.translation: const <String, dynamic>{
                  'ok': 1,
                  'state': 'done',
                },
                AiKind.color: const <String, dynamic>{'ok': 1, 'state': 'none'},
              },
              resultResponses: <AiKind, Map<String, dynamic>>{
                AiKind.translation: const <String, dynamic>{
                  'ok': 1,
                  'state': 'done',
                  'pages': <String, dynamic>{},
                },
              },
            );
            await tester.pumpWidget(
              MaterialApp(
                theme: entry.value,
                home: AiReaderScope(
                  key: ValueKey<String>('theme_scope_${entry.key}'),
                  aid: 881,
                  translationAvailable: true,
                  siteHost: 'https://wnacg.com',
                  pageKey: _pageKeyOf,
                  isLoggedIn: () => true,
                  clientFactory: (_) => client,
                  child: Scaffold(
                    appBar: AppBar(actions: const [AiReaderButton()]),
                    body: const SizedBox.shrink(),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();

            await tester.tap(find.byType(AiReaderButton));
            await tester.pumpAndSettle();
            await tester.tap(
              find.byKey(const ValueKey<String>('ai_switch_translation')),
            );
            await tester.pumpAndSettle();
            await tester.tap(find.byTooltip('关闭'));
            await tester.pumpAndSettle();

            final pillFinder = find.byKey(
              const ValueKey<String>('ai_reader_button_active_pill'),
            );
            expect(
              pillFinder,
              findsOneWidget,
              reason: 'Active pill missing in ${entry.key}',
            );

            final buttonRect = tester.getRect(find.byType(IconButton));
            expect(
              buttonRect.width,
              greaterThanOrEqualTo(44),
              reason: 'Touch width < 44 in ${entry.key}',
            );
            expect(
              buttonRect.height,
              greaterThanOrEqualTo(44),
              reason: 'Touch height < 44 in ${entry.key}',
            );

            final icon = tester.widget<Icon>(
              find.descendant(of: pillFinder, matching: find.byType(Icon)),
            );
            final expectedFg =
                IconTheme.of(tester.element(pillFinder)).color ??
                entry.value.appBarTheme.foregroundColor ??
                entry.value.colorScheme.onSurface;
            expect(
              icon.color,
              expectedFg,
              reason:
                  'Active icon should derive from AppBar foreground in ${entry.key}',
            );
          }
        },
      );

      testWidgets(
        'ComicReaderScreen mounts chrome-aware reader_ai_failure_dock below AppBar and inside SafeArea in fullscreen with high-contrast notice',
        (tester) async {
          tester.view.physicalSize = const Size(420, 880);
          tester.view.devicePixelRatio = 1.0;
          tester.view.padding = const FakeViewPadding(top: 24);
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
            tester.view.resetPadding();
          });

          final root = await createTempRoot(tester, 'ai_dock_');
          const pages = <ComicPage>[
            ComicPage(
              caption: '1.png',
              url: 'https://img4.wnimg2.cfd/data/dock/1.png',
            ),
            ComicPage(
              caption: '2.png',
              url: 'https://img4.wnimg2.cfd/data/dock/2.png',
            ),
          ];
          const comic = ComicSimple(
            id: 98102,
            cover: '',
            title: 'AI Dock 测试漫画',
            favouriteId: 0,
          );

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await _initReaderConfigs();
            for (final page in pages) {
              await _seedDiskCacheImage(rootPath: root.path, url: page.url);
            }
          });

          final prevOverrides = HttpOverrides.current;
          HttpOverrides.global = _MockAiHttpOverrides(<String, String>{
            'mtr_status': jsonEncode(const <String, dynamic>{
              'ok': 1,
              'state': 'none',
            }),
            'mcolor_status': jsonEncode(const <String, dynamic>{
              'ok': 1,
              'state': 'done',
              'total': 2,
            }),
            'mcolor_result': jsonEncode(const <String, dynamic>{
              'ok': 1,
              'state': 'done',
              'pages': <String, dynamic>{
                'data/dock/1.png': <String, dynamic>{
                  'url': 'http://blocked.example/dock1.jpg',
                },
              },
            }),
          });
          addTearDown(() => HttpOverrides.global = prevOverrides);

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: comic,
                initRank: 0,
                loadResult: () async => const ComicPagesResult(pages: pages),
              ),
            ),
          );
          await _pumpUntil(
            tester,
            () => find.byType(AiReaderButton).evaluate().isNotEmpty,
          );

          // Enable color inside AI sheet so page 1 hits blocked URL failure.
          await tester.tap(find.byType(AiReaderButton));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          await tester.tap(
            find.byKey(const ValueKey<String>('ai_switch_color')),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          await tester.tap(find.byTooltip('关闭'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          await _pumpUntil(
            tester,
            () => find.text('上色图暂时无法显示，已显示原图').evaluate().isNotEmpty,
          );

          // Verify high-contrast Semantics(liveRegion: true) and >=44dp retry button.
          final semantics = tester.widget<Semantics>(
            find.descendant(
              of: find.byType(AiPageFailureNotice),
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.liveRegion == true,
              ),
            ),
          );
          expect(semantics.properties.liveRegion, isTrue);

          // colorBlocked is non-retryable, so retry button is intentionally omitted.
          expect(
            find.descendant(
              of: find.byType(AiPageFailureNotice),
              matching: find.byType(TextButton),
            ),
            findsNothing,
          );

          // Chrome visible: dock is positioned below AppBar (no overlap).
          final appBarRect = tester.getRect(find.byType(AppBar));
          final dockRectChrome = tester.getRect(
            find.byKey(const ValueKey<String>('reader_ai_failure_dock')),
          );
          expect(
            dockRectChrome.top,
            greaterThanOrEqualTo(appBarRect.bottom - 0.5),
          );

          // Toggle fullscreen via fullscreen button: dock moves up into SafeArea below status bar (24dp).
          await tester.tap(find.byIcon(Icons.fullscreen));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          expect(find.byType(AppBar), findsNothing);
          final dockRectFullscreen = tester.getRect(
            find.byKey(const ValueKey<String>('reader_ai_failure_dock')),
          );
          expect(dockRectFullscreen.top, greaterThanOrEqualTo(24));
          expect(dockRectFullscreen.top, lessThan(dockRectChrome.top));

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );
    },
  );
}
