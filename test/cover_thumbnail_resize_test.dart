import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:math' as math;
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart'
    show downloadStatusSuccess, downloadsDirName;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/share/reading_lists_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/download_info_card.dart';
import 'package:wnacg/screens/components/feed_prefetch_controller.dart'
    show FeedVisibilityScope;
import 'package:wnacg/screens/components/images.dart';

const String _testHost = 'https://www.wnacg.buzz';
const String _cdnBase = 'https://t4.wnimg2.cfd/data/cover_resize_test';

const String _validDetailHtml = '''
<html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <a class="tagshow" href="/albums-index-tag-test.html">測試標籤</a>
    <p>簡介：測試漫畫簡介</p>
  </div>
  <div class="uwuinfo"><p>測試上傳者</p></div>
</body></html>
''';

Future<Uint8List> _encodeSolidPng({
  required int width,
  required int height,
  Color color = const Color(0xFF336699),
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
  }
}

int _expectedDisplayCacheWidth({
  required double width,
  required double height,
  required double dpr,
}) {
  return (math.max(width, height) * dpr * 1.25).round().clamp(64, 1536);
}

class _FakeResponse {
  final Uint8List body;

  const _FakeResponse({required this.body});
}

class _FakeNetwork {
  final List<Uri> requests = <Uri>[];
  Future<_FakeResponse> Function(Uri uri)? onRequest;

  HttpClient createClient() => _FakeHttpClient(this);

  Future<HttpClientResponse> _dispatch(Uri uri) async {
    requests.add(uri);
    final handler = onRequest;
    if (handler == null) {
      throw StateError('No fake HTTP handler registered for $uri');
    }
    final spec = await handler(uri);
    return _FakeHttpClientResponse(spec);
  }
}

class _FakeHttpClient implements HttpClient {
  final _FakeNetwork _network;

  _FakeHttpClient(this._network);

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _FakeHttpClientRequest(_network, url);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => getUrl(url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  final _FakeNetwork _network;

  _FakeHttpClientRequest(this._network, this.uri);

  @override
  final Uri uri;

  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  Future<HttpClientResponse> close() => _network._dispatch(uri);

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final _FakeResponse _spec;
  final HttpHeaders _headers;

  _FakeHttpClientResponse(this._spec)
    : _headers = _FakeHttpHeaders.withContentType('image/png');

  @override
  int get statusCode => HttpStatus.ok;

  @override
  HttpHeaders get headers => _headers;

  @override
  int get contentLength => _spec.body.length;

  @override
  String get reasonPhrase => '';

  @override
  bool get isRedirect => false;

  @override
  bool get persistentConnection => false;

  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_spec.body).listen(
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

  _FakeHttpHeaders();

  _FakeHttpHeaders.withContentType(String mime) {
    _values[HttpHeaders.contentTypeHeader] = <String>[mime];
  }

  @override
  ContentType? get contentType {
    final raw = value(HttpHeaders.contentTypeHeader);
    return raw == null ? null : ContentType.parse(raw);
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    _values
        .putIfAbsent(name.toLowerCase(), () => <String>[])
        .add(value.toString());
  }

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  String? value(String name) {
    final list = _values[name.toLowerCase()];
    return (list == null || list.isEmpty) ? null : list.first;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RejectingHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network disabled in widget test');
  }
}

class _FakeKv {
  final Map<String, String> values = <String, String>{};

  Future<String?> read(String key) async => values[key];

  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  ReadingListStore store() => ReadingListStore(read: read, write: write);
}

Future<void> _pumpUntilImage(
  WidgetTester tester, {
  Finder? finder,
  int maxRounds = 30,
}) async {
  final target = finder ?? find.byType(Image);
  for (var i = 0; i < maxRounds; i++) {
    await tester.pump();
    if (target.evaluate().isNotEmpty) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
  }
  await tester.pump();
}

Future<void> _drainAsync(WidgetTester tester, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

Future<void> _seedOfflineCover({
  required int comicId,
  required Uint8List pngBytes,
  String title = '离线封面测试',
}) async {
  final relativePath = p.join(downloadsDirName, '$comicId', 'cover.png');
  final file = File(p.join(dataDir.path, relativePath));
  await file.parent.create(recursive: true);
  await file.writeAsBytes(pngBytes, flush: true);

  await db.insert('downloads', <String, Object?>{
    'id': comicId,
    'host': _testHost,
    'cover': '$_cdnBase/offline_$comicId.png',
    'title': title,
    'status': downloadStatusSuccess,
    'cover_download': 1,
    'fetched_info': 1,
    'fetch_page': 1,
    'page_count': 12,
    'page_down': 12,
    'deleting': 0,
    'cover_path': relativePath,
    'labels_json': '[]',
    'tags_json': '[]',
    'description': '',
    'created_at': 1000,
    'updated_at': 1000,
  });
}

ComicDownloadDto _makeDownloadDto(int comicId, {String title = '离线封面测试'}) {
  return ComicDownloadDto(
    host: _testHost,
    id: comicId,
    cover: '$_cdnBase/offline_$comicId.png',
    title: title,
    status: downloadStatusSuccess,
    coverDownload: true,
    fetchedInfo: true,
    fetchPage: true,
    pageCount: 12,
    pageDown: 12,
    deleting: false,
    coverPath: p.join(downloadsDirName, '$comicId', 'cover.png'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Uint8List largeCoverPng;
  late Directory tempDir;
  late _FakeNetwork network;
  HttpOverrides? previousHttpOverrides;

  setUpAll(() async {
    largeCoverPng = await _encodeSolidPng(width: 1200, height: 1600);
  });

  setUp(() async {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectingHttpOverrides();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    cache.resetImageCacheForTest();
    tempDir = await Directory.systemTemp.createTemp('wnacg_cover_resize_');
    await initStorage(root: tempDir.path);
    await host_config.initHost();
    await initContentConvert();
    network = _FakeNetwork()
      ..onRequest = (_) async => _FakeResponse(body: largeCoverPng);
    cache.configureImageCacheForTest(httpClientFactory: network.createClient);
  });

  tearDown(() async {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    cache.resetImageCacheForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  testWidgets(
    'DownloadInfoCard resolves ResizeImage at display decode width and keeps 20 covers under 10 MiB with zero evictions',
    (WidgetTester tester) async {
      const dpr = 2.0;
      tester.view.devicePixelRatio = dpr;
      tester.view.physicalSize = const Size(400 * dpr, 900 * dpr);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      await tester.runAsync(() async {
        for (var i = 0; i < 20; i++) {
          await _seedOfflineCover(
            comicId: 910000 + i,
            pngBytes: largeCoverPng,
            title: '下载条目 $i',
          );
        }
      });

      final cards = List<ComicDownloadDto>.generate(
        20,
        (i) => _makeDownloadDto(910000 + i, title: '下载条目 $i'),
      );

      final expectedWidth = _expectedDisplayCacheWidth(
        width: 100 * coverWidth / coverHeight,
        height: 100,
        dpr: dpr,
      );

      final imageCache = PaintingBinding.instance.imageCache;
      final previousMaxBytes = imageCache.maximumSizeBytes;
      imageCache.maximumSizeBytes = 100 << 20;
      addTearDown(() => imageCache.maximumSizeBytes = previousMaxBytes);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: <Widget>[
                  for (final comic in cards) DownloadInfoCard(comic),
                ],
              ),
            ),
          ),
        ),
      );

      await _pumpUntilImage(tester);
      await _drainAsync(tester, rounds: 8);

      final comicImages = tester
          .widgetList<ComicImage>(find.byType(ComicImage))
          .toList();
      expect(comicImages, hasLength(20));
      for (final ci in comicImages) {
        expect(ci.resizeToDisplay, isTrue);
      }

      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(images, hasLength(20));
      for (final img in images) {
        expect(img.image, isA<ResizeImage>());
        final resized = img.image as ResizeImage;
        expect(resized.width, expectedWidth);
        expect(resized.imageProvider, isA<FileImage>());
      }

      // Wait for all 20 ResizeImage decodes to populate ImageCache.
      for (var round = 0; round < 60 && imageCache.currentSize < 20; round++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }

      // All 20 decoded covers fit comfortably under 10 MiB with zero evictions.
      expect(imageCache.currentSize, equals(20));
      expect(imageCache.currentSizeBytes, lessThan(10 * 1024 * 1024));
    },
  );

  testWidgets(
    'ReadingListsScreen._buildWorkCover enables resizeToDisplay and cancelWhenInactive and resolves ResizeImage',
    (WidgetTester tester) async {
      const dpr = 2.0;
      tester.view.devicePixelRatio = dpr;
      tester.view.physicalSize = const Size(420 * dpr, 900 * dpr);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final kv = _FakeKv();
      final store = kv.store();
      const coverUrl = '$_cdnBase/reading_list_work_1.png';
      await tester.runAsync(() async {
        await store.saveEntries(<ReadingListWorkEntry>[
          ReadingListWorkEntry(
            id: 5001,
            title: '书单测试作品',
            cover: coverUrl,
            pageCount: 24,
          ),
        ], name: '测试书单');
      });

      final feedActive = ValueNotifier<bool>(false);
      addTearDown(feedActive.dispose);

      await tester.pumpWidget(
        FeedVisibilityScope(
          isActive: false,
          activeListenable: feedActive,
          child: MaterialApp(home: ReadingListsScreen(storeForTest: store)),
        ),
      );
      await _drainAsync(tester, rounds: 4);

      // Open the saved reading list detail view so _buildWorkCover is mounted.
      await tester.tap(find.text('测试书单'));
      await _drainAsync(tester, rounds: 4);

      final comicImageFinder = find.byType(ComicImage);
      expect(comicImageFinder, findsOneWidget);
      final comicImage = tester.widget<ComicImage>(comicImageFinder);
      expect(comicImage.resizeToDisplay, isTrue);
      expect(comicImage.cancelWhenInactive, isTrue);
      // While FeedVisibilityScope is inactive, no network cover fetch fires.
      expect(network.requests, isEmpty);

      // Activating the scope triggers the load and resolves ResizeImage at 52x70 display width.
      feedActive.value = true;
      await _pumpUntilImage(tester);
      await _drainAsync(tester, rounds: 4);

      expect(network.requests, hasLength(1));
      final img = tester.widget<Image>(find.byType(Image));
      expect(img.image, isA<ResizeImage>());
      final resized = img.image as ResizeImage;
      expect(
        resized.width,
        _expectedDisplayCacheWidth(width: 52, height: 70, dpr: dpr),
      );
      expect(resized.imageProvider, isA<FileImage>());
    },
  );

  testWidgets(
    'HorizontalStretchComicImage resolves ResizeImage at bounded display decode width',
    (WidgetTester tester) async {
      const dpr = 2.0;
      tester.view.devicePixelRatio = dpr;
      tester.view.physicalSize = const Size(400 * dpr, 900 * dpr);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      const coverUrl = '$_cdnBase/horizontal_stretch_cover.png';
      const boxWidth = 180.0;
      final originSize = Size(coverWidth.toDouble(), coverHeight.toDouble());
      final expectedHeight = boxWidth * originSize.height / originSize.width;
      final expectedWidth = _expectedDisplayCacheWidth(
        width: boxWidth,
        height: expectedHeight,
        dpr: dpr,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: boxWidth,
                child: HorizontalStretchComicImage(
                  url: coverUrl,
                  originSize: originSize,
                ),
              ),
            ),
          ),
        ),
      );

      await _pumpUntilImage(tester);
      await _drainAsync(tester, rounds: 4);

      final comicImage = tester.widget<ComicImage>(find.byType(ComicImage));
      expect(comicImage.resizeToDisplay, isTrue);

      final img = tester.widget<Image>(find.byType(Image));
      expect(img.image, isA<ResizeImage>());
      final resized = img.image as ResizeImage;
      expect(resized.width, expectedWidth);
      expect(resized.imageProvider, isA<FileImage>());
    },
  );

  testWidgets(
    'ComicInfoScreen._buildCover resolves ResizeImage, reuses warmed ImageCache entry, and ComicImage reports native onTrueSize',
    (WidgetTester tester) async {
      const dpr = 2.0;
      tester.view.devicePixelRatio = dpr;
      tester.view.physicalSize = const Size(400 * dpr, 900 * dpr);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      site.setSiteHttpClient(
        MockClient((http.Request request) async {
          return http.Response.bytes(
            utf8.encode(_validDetailHtml),
            200,
            headers: const <String, String>{
              'content-type': 'text/html; charset=utf-8',
            },
          );
        }),
      );

      const coverUrl = '$_cdnBase/detail_header_cover.png';

      // Pre-cache the cover file on disk and verify onTrueSize reports native 1200x1600
      // even when resizeToDisplay: true decodes a resized bitmap.
      late CacheImageResult cached;
      await tester.runAsync(() async {
        cached = await cache.cacheImage(
          host: _testHost,
          url: coverUrl,
          ignoreFormat: true,
        );
      });
      expect(cached.width, 1200);
      expect(cached.height, 1600);

      Size? reportedTrueSize;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComicImage(
              url: coverUrl,
              width: 120,
              height: 160,
              resizeToDisplay: true,
              onTrueSize: (size) => reportedTrueSize = size,
            ),
          ),
        ),
      );
      await _pumpUntilImage(tester);
      await _drainAsync(tester, rounds: 4);
      expect(reportedTrueSize, const Size(1200, 1600));

      // Clear ImageCache, then mount ComicInfoScreen to observe its display decode width,
      // warm that exact ResizeImage key, and verify a second mount reuses the warmed entry.
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache.clear();
      imageCache.clearLiveImages();

      final comicSimple = ComicSimple(
        id: 778899,
        cover: coverUrl,
        title: '详情封面缓存复用测试',
        favouriteId: 0,
        pageCount: 18,
      );

      await tester.pumpWidget(MaterialApp(home: ComicInfoScreen(comicSimple)));
      await _pumpUntilImage(
        tester,
        finder: find.descendant(
          of: find.byKey(comicInfoCoverTapKey),
          matching: find.byType(Image),
        ),
      );
      await _drainAsync(tester, rounds: 4);

      final coverComicImage = tester.widget<ComicImage>(
        find.descendant(
          of: find.byKey(comicInfoCoverTapKey),
          matching: find.byType(ComicImage),
        ),
      );
      expect(coverComicImage.resizeToDisplay, isTrue);

      final expectedWidth = _expectedDisplayCacheWidth(
        width: coverComicImage.width!,
        height: coverComicImage.height!,
        dpr: dpr,
      );

      final coverImage = tester.widget<Image>(
        find.descendant(
          of: find.byKey(comicInfoCoverTapKey),
          matching: find.byType(Image),
        ),
      );
      expect(coverImage.image, isA<ResizeImage>());
      final resized = coverImage.image as ResizeImage;
      expect(resized.width, expectedWidth);
      expect(resized.imageProvider, isA<FileImage>());

      final key = await tester.runAsync(
        () => resized.obtainKey(ImageConfiguration.empty),
      );
      for (
        var round = 0;
        round < 40 && !imageCache.statusForKey(key!).keepAlive;
        round++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      expect(imageCache.statusForKey(key!).keepAlive, isTrue);
      final cachedCountAfterWarm = imageCache.currentSize;
      final cachedBytesAfterWarm = imageCache.currentSizeBytes;

      // Re-opening ComicInfoScreen with the warmed ResizeImage entry in ImageCache
      // must reuse the existing entry without decoding a second bitmap.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(MaterialApp(home: ComicInfoScreen(comicSimple)));
      await _pumpUntilImage(
        tester,
        finder: find.descendant(
          of: find.byKey(comicInfoCoverTapKey),
          matching: find.byType(Image),
        ),
      );
      await _drainAsync(tester, rounds: 4);

      expect(imageCache.currentSize, equals(cachedCountAfterWarm));
      expect(imageCache.currentSizeBytes, equals(cachedBytesAfterWarm));
      expect(imageCache.statusForKey(key).keepAlive, isTrue);

      // Unmount cleanly so pending timers/futures settle before tearDown.
      await tester.pumpWidget(const SizedBox.shrink());
      await _drainAsync(tester, rounds: 2);
    },
  );

  testWidgets(
    'ComicImage preserves resizeToDisplay: false default for full-resolution reader decoding',
    (WidgetTester tester) async {
      const coverUrl = '$_cdnBase/default_full_res.png';

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ComicImage(url: coverUrl, width: 120, height: 160),
          ),
        ),
      );

      await _pumpUntilImage(tester);
      await _drainAsync(tester, rounds: 4);

      final comicImage = tester.widget<ComicImage>(find.byType(ComicImage));
      expect(comicImage.resizeToDisplay, isFalse);

      final img = tester.widget<Image>(find.byType(Image));
      expect(img.image, isA<FileImage>());
      expect(img.image, isNot(isA<ResizeImage>()));
    },
  );
}
