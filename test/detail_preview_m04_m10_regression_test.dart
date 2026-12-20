import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/components/detail_preview.dart';

const String _testHost = 'https://www.wnacg.buzz';

final Uint8List _validPngBytes = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

/// Same length and valid IHDR header as [_validPngBytes], with corrupted IDAT
/// payload so full image decoding fails even when file size matches metadata.
Uint8List _corruptBodySameSizePngBytes() {
  final copy = Uint8List.fromList(_validPngBytes);
  for (var i = 41; i < 55; i++) {
    copy[i] = 0xFF;
  }
  return copy;
}

class _FakeResponse {
  final Uint8List body;
  final String contentType;

  const _FakeResponse({
    required this.body,
    this.contentType = 'image/png',
  });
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
    : _headers = _FakeHttpHeaders.withContentType(_spec.contentType);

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
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final stream = _spec.body.isEmpty
        ? const Stream<List<int>>.empty()
        : Stream<List<int>>.fromIterable(<List<int>>[_spec.body]);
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

  _FakeHttpHeaders();

  factory _FakeHttpHeaders.withContentType(String contentType) {
    final headers = _FakeHttpHeaders();
    headers._values[HttpHeaders.contentTypeHeader] = <String>[contentType];
    return headers;
  }

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final sw = Stopwatch()..start();
  while (!predicate()) {
    if (sw.elapsed > timeout) {
      throw TimeoutException('Timed out waiting for condition');
    }
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _unmountAndClearImageCache(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  for (var i = 0; i < 4; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
  }
  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('M04 detail preview bad image and decode retry', () {
    late _FakeNetwork network;
    late Directory tempRoot;

    setUp(() async {
      network = _FakeNetwork();
      tempRoot = await Directory.systemTemp.createTemp('wnacg_m04_preview_');
      await initStorage(root: tempRoot.path);
      host_config.host = _testHost;
      resetImageCacheForTest();
      configureImageCacheForTest(
        httpClientFactory: network.createClient,
        connectionTimeout: const Duration(seconds: 5),
        requestTimeout: const Duration(seconds: 5),
      );
    });

    tearDown(() async {
      resetImageCacheForTest();
      await closeStorage();
      if (await tempRoot.exists()) {
        try {
          await tempRoot.delete(recursive: true);
        } catch (_) {}
      }
    });

    test(
      'evictUnusableCachedImage removes corrupt cache entries without destroying valid or external files',
      () async {
        const validUrl = 'https://img4.wnimg2.cfd/data/t/m04/valid.png';
        const corruptZeroUrl = 'https://img4.wnimg2.cfd/data/t/m04/bad0.bin';
        const corruptBodyUrl = 'https://img4.wnimg2.cfd/data/t/m04/badbody.png';

        network.onRequest = (uri) async {
          if (uri.path.endsWith('bad0.bin')) {
            return _FakeResponse(
              body: Uint8List.fromList(const <int>[1, 2, 3, 4]),
              contentType: 'application/octet-stream',
            );
          }
          return _FakeResponse(body: _validPngBytes);
        };

        // 1. Valid cached PNG must never be destroyed.
        final validResult = await cacheImage(host: _testHost, url: validUrl);
        expect(
          await evictUnusableCachedImage(
            host: _testHost,
            url: validUrl,
            expectedLocalPath: validResult.localPath,
          ),
          isFalse,
        );
        expect(
          await evictUnusableCachedImage(
            host: _testHost,
            url: validUrl,
            expectedLocalPath: validResult.localPath,
            decodeWidth: 120,
          ),
          isFalse,
        );
        expect(await File(validResult.localPath).exists(), isTrue);

        // 2. External/download files and offline URIs must never be touched.
        final downloadsDir = Directory(p.join(tempRoot.path, 'downloads'));
        await downloadsDir.create(recursive: true);
        final externalFile = File(p.join(downloadsDir.path, 'keep.png'));
        await externalFile.writeAsBytes(const <int>[9, 8, 7, 6]);
        expect(
          await evictUnusableCachedImage(
            host: _testHost,
            url: 'wnacg-download://99/0',
            expectedLocalPath: externalFile.path,
          ),
          isFalse,
        );
        expect(
          await evictUnusableCachedImage(
            host: _testHost,
            url: validUrl,
            expectedLocalPath: externalFile.path,
          ),
          isFalse,
        );
        expect(await externalFile.exists(), isTrue);

        // 3. Previously cached undecodable 0x0 entry (ignoreFormat: true) is evicted.
        final badZero = await cacheImage(
          host: _testHost,
          url: corruptZeroUrl,
          ignoreFormat: true,
        );
        expect(badZero.width, 0);
        expect(await File(badZero.localPath).exists(), isTrue);
        expect(
          await evictUnusableCachedImage(
            host: _testHost,
            url: corruptZeroUrl,
          ),
          isTrue,
        );
        expect(await File(badZero.localPath).exists(), isFalse);

        // 4. Cached PNG whose pixel payload was corrupted in-place (same size)
        // is evicted on full-frame verification.
        final badBody = await cacheImage(host: _testHost, url: corruptBodyUrl);
        await File(badBody.localPath).writeAsBytes(_corruptBodySameSizePngBytes());
        expect(
          await evictUnusableCachedImage(
            host: _testHost,
            url: corruptBodyUrl,
            expectedLocalPath: badBody.localPath,
            decodeWidth: 120,
          ),
          isTrue,
        );
        expect(await File(badBody.localPath).exists(), isFalse);
      },
    );

    testWidgets(
      'DetailPreview rejects undecodable bytes and recovers on retry without looping',
      (tester) async {
        tester.view.physicalSize = const Size(360, 480);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        const url = 'https://img4.wnimg2.cfd/data/t/m04/retry_net.png';
        var serveValid = false;
        network.onRequest = (_) async => serveValid
            ? _FakeResponse(body: _validPngBytes)
            : _FakeResponse(
                body: Uint8List.fromList(const <int>[0xDE, 0xAD, 0xBE, 0xEF]),
                contentType: 'application/octet-stream',
              );

        final cover = ValueNotifier<bool>(true);
        addTearDown(cover.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: DetailPreview(
                  preview: site.ComicPreviewResult(
                    comicId: 401,
                    thumbnails: const <site.ComicPreviewThumbnail>[
                      site.ComicPreviewThumbnail(photoId: 1, url: url),
                    ],
                  ),
                  coverSettled: cover,
                  onOpenPage: (_) {},
                ),
              ),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () => find.byIcon(Icons.refresh).evaluate().isNotEmpty,
        );
        expect(network.requests, hasLength(1));
        expect(find.byType(Image), findsNothing);
        // Bad bytes must not have been persisted into image_cache.
        expect(
          await tester.runAsync(imageCacheSizeBytes),
          equals(0),
        );

        serveValid = true;
        await tester.tap(find.byIcon(Icons.refresh));
        await _pumpUntil(
          tester,
          () =>
              find.byType(Image).evaluate().isNotEmpty &&
              find.byIcon(Icons.refresh).evaluate().isEmpty,
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        expect(find.byType(Image), findsOneWidget);
        expect(find.byIcon(Icons.refresh), findsNothing);
        expect(network.requests, hasLength(2));
        expect(
          await tester.runAsync(imageCacheSizeBytes),
          greaterThan(0),
        );

        await _unmountAndClearImageCache(tester);
      },
    );

    testWidgets(
      'DetailPreview evicts corrupt cached body on Image.file decode failure and recovers on retry',
      (tester) async {
        tester.view.physicalSize = const Size(360, 480);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        const url = 'https://img4.wnimg2.cfd/data/t/m04/corrupt_disk.png';
        network.onRequest = (_) async => _FakeResponse(body: _validPngBytes);

        // Pre-populate a valid cache entry, then corrupt its IDAT bytes in place
        // (preserving size and metadata dimensions so cacheImage returns it).
        final seeded = await tester.runAsync(() async {
          final res = await cacheImage(host: _testHost, url: url);
          await File(res.localPath).writeAsBytes(_corruptBodySameSizePngBytes());
          return res;
        });
        expect(seeded, isNotNull);
        expect(network.requests, hasLength(1));

        final cover = ValueNotifier<bool>(true);
        addTearDown(cover.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: DetailPreview(
                  preview: site.ComicPreviewResult(
                    comicId: 402,
                    thumbnails: const <site.ComicPreviewThumbnail>[
                      site.ComicPreviewThumbnail(photoId: 2, url: url),
                    ],
                  ),
                  coverSettled: cover,
                  onOpenPage: (_) {},
                ),
              ),
            ),
          ),
        );

        // Image.file decode failure should surface retry and evict corrupt file.
        await _pumpUntil(
          tester,
          () => find.byIcon(Icons.refresh).evaluate().isNotEmpty,
        );
        await _pumpUntil(tester, () => !File(seeded!.localPath).existsSync());

        // Tapping retry should re-download the valid PNG and render it cleanly.
        await tester.tap(find.byIcon(Icons.refresh));
        await _pumpUntil(
          tester,
          () =>
              find.byType(Image).evaluate().isNotEmpty &&
              find.byIcon(Icons.refresh).evaluate().isEmpty,
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        expect(find.byType(Image), findsOneWidget);
        expect(find.byIcon(Icons.refresh), findsNothing);
        expect(network.requests, hasLength(2));
        expect(File(seeded!.localPath).existsSync(), isTrue);

        await _unmountAndClearImageCache(tester);
      },
    );

    testWidgets(
      'DetailPreview self-heals pre-existing 0x0 undecodable cache entry without retry loop',
      (tester) async {
        tester.view.physicalSize = const Size(360, 480);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        const url = 'https://img4.wnimg2.cfd/data/t/m04/stale_zero.bin';
        var serveValid = false;
        network.onRequest = (_) async => serveValid
            ? _FakeResponse(body: _validPngBytes)
            : _FakeResponse(
                body: Uint8List.fromList(const <int>[0x01, 0x02, 0x03, 0x04]),
                contentType: 'application/octet-stream',
              );

        final seeded = await tester.runAsync(
          () => cacheImage(host: _testHost, url: url, ignoreFormat: true),
        );
        expect(seeded, isNotNull);
        expect(seeded!.width, 0);
        expect(network.requests, hasLength(1));

        serveValid = true;
        final cover = ValueNotifier<bool>(true);
        addTearDown(cover.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: DetailPreview(
                  preview: site.ComicPreviewResult(
                    comicId: 403,
                    thumbnails: const <site.ComicPreviewThumbnail>[
                      site.ComicPreviewThumbnail(photoId: 3, url: url),
                    ],
                  ),
                  coverSettled: cover,
                  onOpenPage: (_) {},
                ),
              ),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.byType(Image).evaluate().isNotEmpty &&
              find.byIcon(Icons.refresh).evaluate().isEmpty,
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        expect(find.byType(Image), findsOneWidget);
        expect(find.byIcon(Icons.refresh), findsNothing);
        expect(network.requests, hasLength(2));

        await _unmountAndClearImageCache(tester);
      },
    );
  });

  group('M10 detail preview settled scroll, retry, resize, and cancellation', () {
    testWidgets(
      'stops viewport checks while scrolling after thumbnails settle and re-enables for retry',
      (tester) async {
        tester.view.physicalSize = const Size(320, 260);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final dir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('wnacg_m10_settled_'),
        );
        if (dir == null) fail('Could not create temp dir');
        addTearDown(() async {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });
        final pngFile = File(p.join(dir.path, 'ok.png'));
        await tester.runAsync(() => pngFile.writeAsBytes(_validPngBytes));
        final ready = CacheImageResult(
          localPath: pngFile.path,
          width: 1,
          height: 1,
        );

        final urls = List<String>.generate(
          6,
          (i) => 'https://thumbs.example.com/m10/$i.png',
        );
        var failTileOne = true;
        var viewportChecks = 0;
        final requested = <String>[];

        Future<CacheImageResult> load(
          String url,
          ImageRequestCancelToken token,
        ) {
          requested.add(url);
          if (url == urls[1] && failTileOne) {
            return Future<CacheImageResult>.error(StateError('transient fail'));
          }
          return Future<CacheImageResult>.value(ready);
        }

        final cover = ValueNotifier<bool>(true);
        final scrollController = ScrollController();
        addTearDown(cover.dispose);
        addTearDown(scrollController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                controller: scrollController,
                child: Column(
                  children: <Widget>[
                    const SizedBox(height: 60),
                    DetailPreview(
                      preview: site.ComicPreviewResult(
                        comicId: 1001,
                        thumbnails: List<site.ComicPreviewThumbnail>.generate(
                          urls.length,
                          (i) => site.ComicPreviewThumbnail(
                            photoId: i + 1,
                            url: urls[i],
                          ),
                        ),
                      ),
                      coverSettled: cover,
                      onOpenPage: (_) {},
                      imageLoaderForTest: load,
                      onViewportCheckForTest: () => viewportChecks++,
                    ),
                    const SizedBox(height: 500),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Scroll to bring row 2 into view so all 6 tiles settle (5 loaded, 1 failed).
        final row2 = tester.getRect(
          find.byKey(const Key('DETAIL_PREVIEW_TILE_4')),
        );
        final viewport = tester.getRect(find.byType(SingleChildScrollView));
        scrollController.jumpTo(row2.top - viewport.top);
        await tester.pumpAndSettle();

        expect(requested, unorderedEquals(urls));
        expect(find.byIcon(Icons.refresh), findsOneWidget);

        // Once settled (even with a failed tile waiting for manual retry),
        // scrolling must not trigger needless viewport checks.
        final settledChecks = viewportChecks;
        for (final offset in const <double>[0, 120, 260, 80, 0]) {
          scrollController.jumpTo(offset);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(viewportChecks, settledChecks);

        // Retrying the failed tile must re-enable viewport checking and recover.
        failTileOne = false;
        await tester.tap(find.byIcon(Icons.refresh));
        await tester.pumpAndSettle();

        expect(viewportChecks, greaterThan(settledChecks));
        expect(find.byIcon(Icons.refresh), findsNothing);
        expect(requested.where((u) => u == urls[1]), hasLength(2));

        // After retry settles, further scrolling again triggers zero viewport checks.
        final postRetryChecks = viewportChecks;
        for (final offset in const <double>[180, 320, 40, 220, 0]) {
          scrollController.jumpTo(offset);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(viewportChecks, postRetryChecks);

        await _unmountAndClearImageCache(tester);
      },
    );

    testWidgets(
      'preserves vertical resize discovery, offscreen cancellation, and settled resize layout',
      (tester) async {
        tester.view.physicalSize = const Size(320, 230);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final dir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('wnacg_m10_resize_'),
        );
        if (dir == null) fail('Could not create temp dir');
        addTearDown(() async {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });
        final pngFile = File(p.join(dir.path, 'ok.png'));
        await tester.runAsync(() => pngFile.writeAsBytes(_validPngBytes));
        final ready = CacheImageResult(
          localPath: pngFile.path,
          width: 1,
          height: 1,
        );

        final urls = List<String>.generate(
          6,
          (i) => 'https://thumbs.example.com/m10_resize/$i.png',
        );
        final row2Tokens = <String, ImageRequestCancelToken>{};
        final row2Completers = <Completer<CacheImageResult>>[];
        var holdRow2 = true;
        var viewportChecks = 0;

        Future<CacheImageResult> load(
          String url,
          ImageRequestCancelToken token,
        ) {
          if (urls.skip(3).contains(url) && holdRow2) {
            row2Tokens[url] = token;
            final completer = Completer<CacheImageResult>();
            token.addListener(() {
              if (!completer.isCompleted) {
                completer.completeError(const ImageRequestCancelledException());
              }
            });
            row2Completers.add(completer);
            return completer.future;
          }
          return Future<CacheImageResult>.value(ready);
        }

        final cover = ValueNotifier<bool>(true);
        final scrollController = ScrollController();
        addTearDown(cover.dispose);
        addTearDown(scrollController.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                controller: scrollController,
                child: Column(
                  children: <Widget>[
                    const SizedBox(height: 120),
                    DetailPreview(
                      preview: site.ComicPreviewResult(
                        comicId: 1002,
                        thumbnails: List<site.ComicPreviewThumbnail>.generate(
                          urls.length,
                          (i) => site.ComicPreviewThumbnail(
                            photoId: i + 1,
                            url: urls[i],
                          ),
                        ),
                      ),
                      coverSettled: cover,
                      onOpenPage: (_) {},
                      imageLoaderForTest: load,
                      onViewportCheckForTest: () => viewportChecks++,
                    ),
                    const SizedBox(height: 300),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initially only row 1 fits inside the 230px viewport.
        expect(row2Tokens, isEmpty);

        // Expanding height only (same width) reveals row 2 and starts 2 slots.
        tester.view.physicalSize = const Size(320, 620);
        await tester.pump();
        await tester.pump();
        expect(row2Tokens.keys, unorderedEquals(urls.skip(3).take(2)));
        expect(row2Tokens.values.every((t) => !t.isCancelled), isTrue);

        // Shrinking height back pushes row 2 offscreen and cancels in-flight work.
        tester.view.physicalSize = const Size(320, 230);
        await tester.pump();
        await tester.pump();
        expect(row2Tokens.values.every((t) => t.isCancelled), isTrue);

        // Allow row 2 to settle when expanded again.
        holdRow2 = false;
        tester.view.physicalSize = const Size(320, 620);
        await tester.pumpAndSettle();
        expect(find.byType(Image), findsNWidgets(6));

        // Width resize after settling updates tile geometry without extra scroll work.
        final widthBefore = tester
            .getSize(find.byKey(const Key('DETAIL_PREVIEW_TILE_1')))
            .width;
        final checksBeforeResize = viewportChecks;
        tester.view.physicalSize = const Size(480, 620);
        await tester.pumpAndSettle();
        final widthAfter = tester
            .getSize(find.byKey(const Key('DETAIL_PREVIEW_TILE_1')))
            .width;
        expect(widthAfter, greaterThan(widthBefore));
        expect(viewportChecks, checksBeforeResize);

        for (final completer in row2Completers) {
          if (!completer.isCompleted) {
            completer.complete(ready);
          }
        }
        await _unmountAndClearImageCache(tester);
      },
    );
  });
}
