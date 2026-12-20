import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart'
    show downloadStatusSuccess, downloadsDirName;
import 'package:wnacg/backend/offline.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/components/feed_prefetch_controller.dart'
    show FeedVisibilityScope;
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/file_photo_view_screen.dart';

const String _testHost = 'https://www.wnacg.buzz';
const String _cdnBase = 'https://img4.wnimg2.cfd/data/hardening';

final Uint8List _validPngBytes = Uint8List.fromList(const <int>[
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
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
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
]);

/// Same length and valid IHDR header as [_validPngBytes], with corrupted IDAT
/// payload so full image decoding fails even though file size matches metadata.
Uint8List _corruptBodySameSizePngBytes() {
  final copy = Uint8List.fromList(_validPngBytes);
  for (var i = 41; i < 55; i++) {
    copy[i] = 0xFF;
  }
  return copy;
}

class _FakeResponse {
  final int statusCode;
  final Uint8List body;

  const _FakeResponse({this.statusCode = HttpStatus.ok, required this.body});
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
  int get statusCode => _spec.statusCode;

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
      throw TimeoutException('Timed out waiting for test condition.');
    }
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
  }
  await tester.pump();
}

/// Drives [future] to completion from the fake-async test zone.
///
/// Never await futures created in the fake zone inside `tester.runAsync`:
/// their callbacks are queued as fake microtasks, which are only flushed by
/// `pump`, so the runAsync callback can never finish and poisons every later
/// runAsync in the file ("Reentrant call to runAsync() denied").
Future<T> _pumpFuture<T>(WidgetTester tester, Future<T> future) async {
  var done = false;
  late T value;
  Object? error;
  StackTrace? stackTrace;
  unawaited(
    future.then<void>(
      (T v) {
        value = v;
        done = true;
      },
      onError: (Object e, StackTrace s) {
        error = e;
        stackTrace = s;
        done = true;
      },
    ),
  );
  await _pumpUntil(tester, () => done);
  if (error != null) {
    Error.throwWithStackTrace(error!, stackTrace!);
  }
  return value;
}

/// Holds an exclusive db transaction so offline page lookups stay pending.
///
/// The whole lock lifecycle stays in the fake zone and is driven by pumps.
class _HeldTransaction {
  final Completer<void> _release = Completer<void>();
  late final Future<void> _done;

  static Future<_HeldTransaction> acquire(WidgetTester tester) async {
    final held = _HeldTransaction();
    final entered = Completer<void>();
    held._done = db.transaction((_) async {
      entered.complete();
      await held._release.future;
    });
    await _pumpFuture(tester, entered.future);
    return held;
  }

  Future<void> release(WidgetTester tester) async {
    if (!_release.isCompleted) {
      _release.complete();
    }
    await _pumpFuture(tester, _done);
  }
}

Future<Size> _resolveProviderSize(ImageProvider<Object> provider) {
  final completer = Completer<Size>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late ImageStreamListener listener;
  listener = ImageStreamListener(
    (ImageInfo info, bool _) {
      final size = Size(
        info.image.width.toDouble(),
        info.image.height.toDouble(),
      );
      info.dispose();
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete(size);
      }
    },
    onError: (Object error, StackTrace? stackTrace) {
      stream.removeListener(listener);
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    },
  );
  stream.addListener(listener);
  return completer.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late _FakeNetwork network;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('wnacg_image_hardening_');
    await initStorage(root: root.path);
    host_config.host = _testHost;
    clearResolvedImageMemoryCache();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    network = _FakeNetwork();
    cache.configureImageCacheForTest(httpClientFactory: network.createClient);
  });

  tearDown(() async {
    cache.resetImageCacheForTest();
    clearResolvedImageMemoryCache();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    await closeStorage();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  group('I01 cold webtoon decode sizing', () {
    test('webtoonDecodeCacheWidth caps only >16MP strips within budget', () {
      expect(webtoonDecodeCacheWidth(0, 1000), isNull);
      expect(webtoonDecodeCacheWidth(1800, 8000), isNull);
      expect(webtoonDecodeCacheWidth(4096, 4096), isNull);

      final target = webtoonDecodeCacheWidth(1800, 20000);
      expect(target, isNotNull);
      final cappedHeight = (20000 * target! / 1800).ceil();
      expect(target * cappedHeight, lessThanOrEqualTo(maxWebtoonDecodePixels));
      final nextWidth = target + 1;
      expect(
        nextWidth * (20000 * nextWidth / 1800).ceil(),
        greaterThan(maxWebtoonDecodePixels),
      );
    });

    testWidgets(
      'first cold webtoon ComicImage binds decode cap without parent rebuild',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          await db.insert('downloads', <String, Object?>{'id': 41});
          final file = File(
            p.join(dataDir.path, downloadsDirName, 'strip.png'),
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(_validPngBytes);
          await db.insert('download_pages', <String, Object?>{
            'comic_id': 41,
            'page_index': 0,
            'status': downloadStatusSuccess,
            'path': file.path,
            'width': 1800,
            'height': 20000,
          });
        });

        final reported = Completer<Size>();
        final txn = await _HeldTransaction.acquire(tester);
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: ComicImage(
                url: buildOfflineDownloadPageUri(41, 0),
                upscale: true,
                readerPageNumber: 1,
                onTrueSize: (Size size) {
                  if (!reported.isCompleted) {
                    reported.complete(size);
                  }
                },
              ),
            ),
          );
          expect(find.byType(ReaderPageLoading), findsOneWidget);
          expect(find.byType(Image), findsNothing);
          expect(reported.isCompleted, isFalse);
        } finally {
          await txn.release(tester);
        }
        await _pumpUntil(
          tester,
          () =>
              reported.isCompleted &&
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
        );

        final provider =
            tester.widget<Image>(find.byType(Image)).image as ResizeImage;
        expect(provider.imageProvider, isA<FileImage>());
        expect(provider.width, equals(webtoonDecodeCacheWidth(1800, 20000)));
        expect(provider.height, isNull);

        await tester.pumpWidget(
          MaterialApp(
            home: ComicImage(
              key: const ValueKey<String>('unguarded'),
              url: buildOfflineDownloadPageUri(41, 0),
              upscale: true,
              webtoonDecodeGuard: false,
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
        );
        expect(
          tester.widget<Image>(find.byType(Image)).image,
          isA<FileImage>(),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('I05 stale component state and placeholder cancellation', () {
    testWidgets(
      'reused ComicImage drops A during B lookup and opens B on long press',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          await db.insert('downloads', <String, Object?>{'id': 42});
          for (var i = 0; i < 2; i++) {
            final file = File(
              p.join(dataDir.path, downloadsDirName, 'reuse_$i.png'),
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(_validPngBytes);
            await db.insert('download_pages', <String, Object?>{
              'comic_id': 42,
              'page_index': i,
              'status': downloadStatusSuccess,
              'path': file.path,
              'width': i == 0 ? 1800 : 1,
              'height': i == 0 ? 20000 : 1,
            });
          }
        });

        Future<void> showPage(int index) async {
          final size = Completer<Size>();
          final txn = await _HeldTransaction.acquire(tester);
          try {
            await tester.pumpWidget(
              MaterialApp(
                home: ComicImage(
                  url: buildOfflineDownloadPageUri(42, index),
                  webtoonDecodeGuard: true,
                  useReaderPageLoading: true,
                  onTrueSize: (Size s) {
                    if (!size.isCompleted) {
                      size.complete(s);
                    }
                  },
                ),
              ),
            );
            expect(find.byType(ReaderPageLoading), findsOneWidget);
            expect(find.byType(Image), findsNothing);
            final previewTarget = find.byWidgetPredicate(
              (Widget w) => w is GestureDetector && w.onLongPress != null,
            );
            expect(
              find.descendant(
                of: find.byType(ComicImage),
                matching: previewTarget,
              ),
              findsNothing,
            );
          } finally {
            await txn.release(tester);
          }
          // Wait for the decoded frame in the fake zone; precacheImage inside
          // runAsync would wait on a decode started by the fake zone.
          await _pumpUntil(
            tester,
            () =>
                size.isCompleted &&
                find.byType(RawImage).evaluate().isNotEmpty &&
                tester.widget<RawImage>(find.byType(RawImage)).image != null,
          );
        }

        await showPage(0);
        final state = tester.state(find.byType(ComicImage));
        await showPage(1);
        expect(tester.state(find.byType(ComicImage)), same(state));

        final provider =
            tester.widget<Image>(find.byType(Image)).image as FileImage;
        expect(p.basename(provider.file.path), equals('reuse_1.png'));

        await tester.longPress(find.byType(Image));
        await tester.pump();
        final preview = tester.widget<FilePhotoViewScreen>(
          find.byType(FilePhotoViewScreen),
        );
        expect(preview.filePath, equals(provider.file.path));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'stale request completing or failing late after URL switch cannot corrupt B',
      (WidgetTester tester) async {
        const urlA = '$_cdnBase/stale_a.png';
        const urlB = '$_cdnBase/stale_b.png';
        final gateA = Completer<void>();
        final startedA = Completer<void>();
        final releasedA = Completer<void>();

        network.onRequest = (Uri uri) async {
          if (uri.path.endsWith('stale_a.png')) {
            if (!startedA.isCompleted) {
              startedA.complete();
            }
            await gateA.future;
            if (!releasedA.isCompleted) {
              releasedA.complete();
            }
            return _FakeResponse(
              statusCode: HttpStatus.internalServerError,
              body: Uint8List(0),
            );
          }
          return _FakeResponse(body: _validPngBytes);
        };

        var errorCalls = 0;
        final reportedSizes = <Size>[];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicImage(
                url: urlA,
                width: 120,
                height: 160,
                onTrueSize: reportedSizes.add,
                onNetworkError: () => errorCalls++,
              ),
            ),
          ),
        );
        await _pumpUntil(tester, () => startedA.isCompleted);

        final stateBefore = tester.state(find.byType(ComicImage));
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicImage(
                url: urlB,
                width: 120,
                height: 160,
                onTrueSize: reportedSizes.add,
                onNetworkError: () => errorCalls++,
              ),
            ),
          ),
        );
        expect(tester.state(find.byType(ComicImage)), same(stateBefore));
        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
        );

        gateA.complete();
        // The stale A chain runs in the fake zone; drive it with pumps.
        await _pumpUntil(tester, () => releasedA.isCompleted);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        expect(errorCalls, equals(0));
        expect(find.byIcon(Icons.error_outline), findsNothing);
        expect(reportedSizes, equals(<Size>[const Size(1, 1)]));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'inactive FeedVisibilityScope cancels pending load into loading placeholder and resumes',
      (WidgetTester tester) async {
        const blockerUrl = '$_cdnBase/blocker.png';
        const targetUrl = '$_cdnBase/cancel_target.png';
        final blockerGate = Completer<void>();
        final blockerStarted = Completer<void>();
        var targetRequests = 0;

        cache.configureImageCacheForTest(
          httpClientFactory: network.createClient,
          maxConcurrentDownloads: 1,
        );
        network.onRequest = (Uri uri) async {
          if (uri.path.endsWith('blocker.png')) {
            if (!blockerStarted.isCompleted) {
              blockerStarted.complete();
            }
            await blockerGate.future;
            return _FakeResponse(body: _validPngBytes);
          }
          targetRequests++;
          return _FakeResponse(body: _validPngBytes);
        };

        final blockerDone = Completer<void>();
        unawaited(
          cache
              .cacheImage(host: _testHost, url: blockerUrl)
              .whenComplete(() => blockerDone.complete()),
        );
        await _pumpUntil(tester, () => blockerStarted.isCompleted);

        final active = ValueNotifier<bool>(true);
        addTearDown(active.dispose);
        var errorCalls = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: FeedVisibilityScope(
                isActive: true,
                activeListenable: active,
                child: ComicImage(
                  url: targetUrl,
                  width: 100,
                  height: 140,
                  cancelWhenInactive: true,
                  onNetworkError: () => errorCalls++,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byIcon(Icons.downloading), findsOneWidget);

        // Going inactive cancels the queued load and keeps the loading placeholder.
        active.value = false;
        await tester.pump();
        blockerGate.complete();
        // blockerDone settles through fake-zone callbacks; never await it in
        // runAsync, which would deadlock the binding.
        await _pumpUntil(tester, () => blockerDone.isCompleted);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        expect(targetRequests, equals(0));
        expect(errorCalls, equals(0));
        expect(find.byIcon(Icons.downloading), findsOneWidget);
        expect(find.byIcon(Icons.error_outline), findsNothing);

        // Reactivating resumes and loads cleanly.
        active.value = true;
        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
        );
        expect(targetRequests, equals(1));
        expect(errorCalls, equals(0));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'pathFutureImage shows loading placeholder on replaced pending or cancelled future',
      (WidgetTester tester) async {
        final failed = Completer<String>();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: pathFutureImage(failed.future, 100, 140)),
          ),
        );
        failed.completeError(StateError('boom'));
        await tester.pump();
        await tester.pump();
        expect(find.byIcon(Icons.error_outline), findsOneWidget);

        final pending = Completer<String>();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: pathFutureImage(pending.future, 100, 140)),
          ),
        );
        await tester.pump();
        expect(find.byIcon(Icons.downloading), findsOneWidget);
        expect(find.byIcon(Icons.error_outline), findsNothing);

        pending.completeError(const cache.ImageRequestCancelledException());
        await tester.pump();
        await tester.pump();
        expect(find.byIcon(Icons.downloading), findsOneWidget);
        expect(find.byIcon(Icons.error_outline), findsNothing);
      },
    );

    testWidgets(
      'enabling cancelWhenInactive inside inactive FeedVisibilityScope does not fire a premature request',
      (WidgetTester tester) async {
        const urlA = '$_cdnBase/toggle_a.png';
        const urlB = '$_cdnBase/toggle_b.png';
        var requestsB = 0;
        network.onRequest = (Uri uri) async {
          if (uri.path.endsWith('toggle_b.png')) {
            requestsB++;
          }
          return _FakeResponse(body: _validPngBytes);
        };

        final active = ValueNotifier<bool>(false);
        addTearDown(active.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: FeedVisibilityScope(
                isActive: false,
                activeListenable: active,
                child: const ComicImage(
                  url: urlA,
                  width: 100,
                  height: 140,
                  cancelWhenInactive: false,
                ),
              ),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
        );

        final stateBefore = tester.state(find.byType(ComicImage));
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: FeedVisibilityScope(
                isActive: false,
                activeListenable: active,
                child: const ComicImage(
                  url: urlB,
                  width: 100,
                  height: 140,
                  cancelWhenInactive: true,
                ),
              ),
            ),
          ),
        );
        expect(tester.state(find.byType(ComicImage)), same(stateBefore));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        expect(requestsB, equals(0));
        expect(find.byIcon(Icons.downloading), findsOneWidget);
        expect(find.byIcon(Icons.error_outline), findsNothing);

        active.value = true;
        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
        );
        expect(requestsB, equals(1));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'missing cached disk file clears stale frame to loading placeholder while reloading',
      (WidgetTester tester) async {
        const url = '$_cdnBase/missing_disk_reload.png';
        final reloadGate = Completer<void>();
        final reloadStarted = Completer<void>();
        var requests = 0;
        network.onRequest = (Uri uri) async {
          requests++;
          if (requests > 1) {
            if (!reloadStarted.isCompleted) {
              reloadStarted.complete();
            }
            await reloadGate.future;
          }
          return _FakeResponse(body: _validPngBytes);
        };

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: ComicImage(url: url, width: 100, height: 140)),
          ),
        );
        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
        );
        expect(debugHasResolvedImageInMemoryCache(url), isTrue);

        final cachedPath =
            (tester.widget<Image>(find.byType(Image)).image as FileImage)
                .file
                .path;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();
        await tester.runAsync(() async {
          final file = File(cachedPath);
          if (await file.exists()) {
            await file.delete();
          }
        });

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: ComicImage(url: url, width: 100, height: 140)),
          ),
        );
        await _pumpUntil(tester, () => reloadStarted.isCompleted);
        expect(find.byIcon(Icons.downloading), findsOneWidget);
        expect(find.byIcon(Icons.error_outline), findsNothing);

        reloadGate.complete();
        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
        );
        expect(requests, equals(2));
        expect(find.byIcon(Icons.error_outline), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('I04 actual image corruption retry', () {
    testWidgets(
      'ComicImage recovers from same-length corrupted cached PNG on manual retry without auto-loop',
      (WidgetTester tester) async {
        const url = '$_cdnBase/corrupt_same_len.png';
        var requests = 0;
        network.onRequest = (Uri uri) async {
          requests++;
          return _FakeResponse(body: _validPngBytes);
        };

        await tester.runAsync(() async {
          final seeded = await cache.cacheImage(host: _testHost, url: url);
          final corrupt = _corruptBodySameSizePngBytes();
          expect(corrupt.length, equals(_validPngBytes.length));
          await File(seeded.localPath).writeAsBytes(corrupt, flush: true);
        });
        requests = 0;
        clearResolvedImageMemoryCache();
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ComicImage(
                url: url,
                width: 120,
                height: 160,
                resizeToDisplay: true,
                allowErrorRetry: true,
              ),
            ),
          ),
        );

        await _pumpUntil(tester, () => find.text('重试').evaluate().isNotEmpty);
        // Must wait for explicit manual retry rather than looping network fetches.
        expect(requests, equals(0));
        expect(find.byIcon(Icons.error_outline), findsOneWidget);

        await tester.tap(find.text('重试'));
        await tester.pump();

        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null &&
              find.byIcon(Icons.error_outline).evaluate().isEmpty,
        );
        expect(requests, equals(1));
        expect(find.byIcon(Icons.error_outline), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'ComicImage auto-refreshes 0x0 corrupt disk entry on strict read and recovers on manual retry after server error',
      (WidgetTester tester) async {
        // Part 1: cache.dart self-heals unreadable 0x0 disk entries on first strict read.
        const autoHealUrl = '$_cdnBase/corrupt_zero_dim_autoheal.png';
        var serveValid = false;
        var requests = 0;
        network.onRequest = (Uri uri) async {
          requests++;
          if (!serveValid) {
            return _FakeResponse(
              body: Uint8List.fromList(const <int>[0x00, 0x11, 0x22, 0x33]),
            );
          }
          return _FakeResponse(body: _validPngBytes);
        };

        await tester.runAsync(() async {
          final seeded = await cache.cacheImage(
            host: _testHost,
            url: autoHealUrl,
            ignoreFormat: true,
          );
          expect(seeded.width, equals(0));
          expect(seeded.height, equals(0));
        });
        serveValid = true;
        requests = 0;
        clearResolvedImageMemoryCache();
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ComicImage(
                url: autoHealUrl,
                width: 120,
                height: 160,
                ignoreFormat: false,
                allowErrorRetry: true,
              ),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null &&
              find.byIcon(Icons.error_outline).evaluate().isEmpty,
        );
        expect(requests, equals(1));
        expect(find.byIcon(Icons.error_outline), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        // Part 2: when server still returns corrupt bytes on strict read, ComicImage
        // shows manual retry without looping and recovers once server serves valid PNG.
        const retryUrl = '$_cdnBase/corrupt_zero_dim_retry.png';
        serveValid = false;
        requests = 0;
        // Part 1 ran cache maintenance in the fake zone, so seed here too;
        // awaiting that state inside runAsync deadlocks.
        final retrySeeded = await _pumpFuture(
          tester,
          cache.cacheImage(host: _testHost, url: retryUrl, ignoreFormat: true),
        );
        expect(retrySeeded.width, equals(0));
        expect(retrySeeded.height, equals(0));
        requests = 0;
        clearResolvedImageMemoryCache();
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ComicImage(
                url: retryUrl,
                width: 120,
                height: 160,
                ignoreFormat: false,
                allowErrorRetry: true,
              ),
            ),
          ),
        );

        await _pumpUntil(tester, () => find.text('重试').evaluate().isNotEmpty);
        expect(requests, equals(1));

        serveValid = true;
        await tester.tap(find.text('重试'));
        await tester.pump();

        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null &&
              find.byIcon(Icons.error_outline).evaluate().isEmpty,
        );
        expect(requests, equals(2));
        expect(find.byIcon(Icons.error_outline), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'ComicImage recovers from same-length corrupted cache for protocol-relative and site-relative URLs',
      (WidgetTester tester) async {
        for (final relativeUrl in const <String>[
          '//img4.wnimg2.cfd/data/hardening/rel_proto_corrupt.png',
          '/data/hardening/rel_path_corrupt.png',
        ]) {
          var requests = 0;
          network.onRequest = (Uri uri) async {
            requests++;
            return _FakeResponse(body: _validPngBytes);
          };

          // Earlier iterations ran cache maintenance in the fake zone; seed
          // there too and keep runAsync for plain file I/O only.
          final seeded = await _pumpFuture(
            tester,
            cache.cacheImage(host: _testHost, url: relativeUrl),
          );
          await tester.runAsync(
            () => File(
              seeded.localPath,
            ).writeAsBytes(_corruptBodySameSizePngBytes(), flush: true),
          );
          requests = 0;
          clearResolvedImageMemoryCache();
          PaintingBinding.instance.imageCache.clear();
          PaintingBinding.instance.imageCache.clearLiveImages();

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ComicImage(
                  key: ValueKey<String>(relativeUrl),
                  url: relativeUrl,
                  width: 120,
                  height: 160,
                  allowErrorRetry: true,
                ),
              ),
            ),
          );

          await _pumpUntil(tester, () => find.text('重试').evaluate().isNotEmpty);
          expect(requests, equals(0));

          await tester.tap(find.text('重试'));
          await tester.pump();

          await _pumpUntil(
            tester,
            () =>
                find.byType(RawImage).evaluate().isNotEmpty &&
                tester.widget<RawImage>(find.byType(RawImage)).image != null &&
                find.byIcon(Icons.error_outline).evaluate().isEmpty,
          );
          expect(requests, equals(1));
          expect(find.byIcon(Icons.error_outline), findsNothing);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }
      },
    );

    test(
      'ComicImageProvider evicts corrupted online cache, preserves valid and offline files, and syncs memory path invalidation',
      () async {
        const url = '$_cdnBase/provider_corrupt.png';
        var requests = 0;
        network.onRequest = (Uri uri) async {
          requests++;
          return _FakeResponse(body: _validPngBytes);
        };

        final seeded = await cache.cacheImage(host: _testHost, url: url);
        // Valid cached images must never be deleted by corruption verification.
        expect(
          await evictCorruptedCachedImage(
            url: url,
            expectedLocalPath: seeded.localPath,
          ),
          isFalse,
        );
        expect(await File(seeded.localPath).exists(), isTrue);

        // Shared invalidation clears in-memory resolved paths pointing to the file.
        rememberResolvedCoverImage(
          url,
          seeded,
          expectedEpoch: methods.imageCacheEpoch,
        );
        expect(debugHasResolvedImageInMemoryCache(url), isTrue);
        await invalidateResolvedImagePath(seeded.localPath, url: url);
        expect(debugHasResolvedImageInMemoryCache(url), isFalse);

        await File(
          seeded.localPath,
        ).writeAsBytes(_corruptBodySameSizePngBytes(), flush: true);
        requests = 0;
        clearResolvedImageMemoryCache();
        PaintingBinding.instance.imageCache.clear();
        PaintingBinding.instance.imageCache.clearLiveImages();

        final provider = ComicImageProvider(url: url);
        await expectLater(_resolveProviderSize(provider), throwsA(anything));
        expect(requests, equals(0));

        final recovered = await _resolveProviderSize(provider);
        expect(recovered, equals(const Size(1, 1)));
        expect(requests, equals(1));

        // Offline download originals must never be deleted on decode failure.
        await db.insert('downloads', <String, Object?>{'id': 43});
        final offlineFile = File(
          p.join(dataDir.path, downloadsDirName, 'offline_corrupt.png'),
        );
        await offlineFile.parent.create(recursive: true);
        await offlineFile.writeAsBytes(
          _corruptBodySameSizePngBytes(),
          flush: true,
        );
        await db.insert('download_pages', <String, Object?>{
          'comic_id': 43,
          'page_index': 0,
          'status': downloadStatusSuccess,
          'path': offlineFile.path,
          'width': 1,
          'height': 1,
        });

        final offlineProvider = ComicImageProvider(
          url: buildOfflineDownloadPageUri(43, 0),
        );
        await expectLater(
          _resolveProviderSize(offlineProvider),
          throwsA(anything),
        );
        expect(await offlineFile.exists(), isTrue);
      },
    );
  });
}
