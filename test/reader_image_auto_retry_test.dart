import 'dart:async';
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/cache.dart'
    as cache
    show
        ImageCacheException,
        ImageRequestCancelledException,
        configureImageCacheForTest,
        resetImageCacheForTest;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/components/images.dart'
    show
        ComicImage,
        ImageAutoRetryPolicy,
        ImageAutoRetryScheduler,
        clearResolvedImageMemoryCache,
        isRetryableImageError;

const String _testHost = 'https://www.wnacg.buzz';
const String _cdnBase = 'https://img4.wnimg2.cfd/data/autoretry';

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

class _FakeResponse {
  final int statusCode;
  final Uint8List body;

  _FakeResponse({this.statusCode = HttpStatus.ok, Uint8List? body})
    : body = body ?? Uint8List(0);
}

class _FakeNetwork {
  Future<_FakeResponse> Function(Uri uri)? onRequest;
  HttpClient createClient() => _FakeHttpClient(this);

  Future<HttpClientResponse> _dispatch(Uri uri) async {
    final handler = onRequest;
    if (handler == null) {
      throw StateError('Unexpected request to $uri');
    }
    return _FakeHttpClientResponse(await handler(uri));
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
  final HttpHeaders _headers = _FakeHttpHeaders.withContentType('image/png');
  _FakeHttpClientResponse(this._spec);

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
    return Stream<List<int>>.fromIterable(<List<int>>[_spec.body]).listen(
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
  _FakeHttpHeaders.withContentType(String contentType) {
    _values[HttpHeaders.contentTypeHeader] = <String>[contentType];
  }

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  String? value(String name) {
    final list = _values[name.toLowerCase()];
    return (list == null || list.isEmpty) ? null : list.first;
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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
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

void main() {
  group('ImageAutoRetryPolicy & isRetryableImageError', () {
    test('uses bounded exponential-style default backoff delays', () {
      const policy = ImageAutoRetryPolicy();
      expect(policy.maxRetries, equals(3));
      expect(
        policy.delayForAttempt(0),
        equals(const Duration(milliseconds: 1000)),
      );
      expect(
        policy.delayForAttempt(1),
        equals(const Duration(milliseconds: 2500)),
      );
      expect(
        policy.delayForAttempt(2),
        equals(const Duration(milliseconds: 6000)),
      );
      expect(policy.delayForAttempt(3), isNull);
      expect(policy.delayForAttempt(-1), isNull);
    });

    test('classifies transient vs permanent/offline errors correctly', () {
      expect(isRetryableImageError(const SocketException('offline')), isTrue);
      expect(isRetryableImageError(TimeoutException('timeout')), isTrue);
      expect(
        isRetryableImageError(
          cache.ImageCacheException('Unexpected HTTP status 502.'),
        ),
        isTrue,
      );
      expect(
        isRetryableImageError(
          cache.ImageCacheException('Unexpected HTTP status 429.'),
        ),
        isTrue,
      );
      expect(
        isRetryableImageError(
          cache.ImageCacheException('Unexpected HTTP status 408.'),
        ),
        isTrue,
      );
      expect(isRetryableImageError(null), isTrue);

      // Non-retryable
      expect(
        isRetryableImageError(const cache.ImageRequestCancelledException()),
        isFalse,
      );
      expect(isRetryableImageError(const FormatException('bad url')), isFalse);
      expect(isRetryableImageError(ArgumentError('bad')), isFalse);
      expect(isRetryableImageError(UnsupportedError('nope')), isFalse);
      expect(
        isRetryableImageError(
          const SocketException('missing'),
          url: 'wnacg-download://123/0.png',
        ),
        isFalse,
      );
      expect(
        isRetryableImageError(
          cache.ImageCacheException('Unexpected HTTP status 404.'),
        ),
        isFalse,
      );
      expect(
        isRetryableImageError(
          cache.ImageCacheException('Unexpected HTTP status 403.'),
        ),
        isFalse,
      );
      expect(
        isRetryableImageError(
          cache.ImageCacheException('Image host is not allowed.'),
        ),
        isFalse,
      );
      expect(
        isRetryableImageError(
          cache.ImageCacheException('Request blocked by policy.'),
        ),
        isFalse,
      );
      expect(
        isRetryableImageError(
          cache.ImageCacheException('Too many redirects (status 302).'),
        ),
        isFalse,
      );
    });
  });

  group('ImageAutoRetryScheduler', () {
    testWidgets('deduplicates, backs off, and stops after maxRetries', (
      tester,
    ) async {
      final scheduler = ImageAutoRetryScheduler();
      var attempts = 0;

      // Same attempt key scheduled multiple times -> only one timer.
      expect(
        scheduler.scheduleRetry(attemptKey: 0, onRetry: () => attempts++),
        isTrue,
      );
      expect(
        scheduler.scheduleRetry(attemptKey: 0, onRetry: () => attempts++),
        isFalse,
      );
      expect(
        scheduler.scheduleRetry(attemptKey: 1, onRetry: () => attempts++),
        isFalse,
      );
      expect(scheduler.hasPendingRetry, isTrue);

      await tester.pump(const Duration(milliseconds: 999));
      expect(attempts, equals(0));
      await tester.pump(const Duration(milliseconds: 1));
      expect(attempts, equals(1));
      expect(scheduler.attemptsUsed, equals(1));

      // Duplicate notification for already-handled attemptKey 0 is ignored.
      expect(
        scheduler.scheduleRetry(attemptKey: 0, onRetry: () => attempts++),
        isFalse,
      );

      // 2nd retry: 2500ms
      expect(
        scheduler.scheduleRetry(attemptKey: 1, onRetry: () => attempts++),
        isTrue,
      );
      await tester.pump(const Duration(milliseconds: 2499));
      expect(attempts, equals(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(attempts, equals(2));
      expect(scheduler.attemptsUsed, equals(2));

      // 3rd retry: 6000ms
      expect(
        scheduler.scheduleRetry(attemptKey: 2, onRetry: () => attempts++),
        isTrue,
      );
      await tester.pump(const Duration(milliseconds: 5999));
      expect(attempts, equals(2));
      await tester.pump(const Duration(milliseconds: 1));
      expect(attempts, equals(3));
      expect(scheduler.attemptsUsed, equals(3));
      expect(scheduler.isExhausted, isTrue);

      // Exhausted: no 4th auto-retry.
      expect(
        scheduler.scheduleRetry(attemptKey: 3, onRetry: () => attempts++),
        isFalse,
      );
      await tester.pump(const Duration(seconds: 30));
      expect(attempts, equals(3));

      // Reset restores retry budget (used by manual retry / URL change / success).
      scheduler.reset();
      expect(scheduler.attemptsUsed, equals(0));
      expect(scheduler.isExhausted, isFalse);
      expect(
        scheduler.scheduleRetry(attemptKey: 0, onRetry: () => attempts++),
        isTrue,
      );
      scheduler.dispose();
      await tester.pump(const Duration(seconds: 10));
      expect(attempts, equals(3));
    });

    testWidgets('cancelPending cancels timer without resetting attemptsUsed', (
      tester,
    ) async {
      final scheduler = ImageAutoRetryScheduler();
      var attempts = 0;

      expect(
        scheduler.scheduleRetry(attemptKey: 0, onRetry: () => attempts++),
        isTrue,
      );
      await tester.pump(const Duration(milliseconds: 1000));
      expect(attempts, equals(1));
      expect(scheduler.attemptsUsed, equals(1));

      expect(
        scheduler.scheduleRetry(attemptKey: 1, onRetry: () => attempts++),
        isTrue,
      );
      scheduler.cancelPending();
      expect(scheduler.hasPendingRetry, isFalse);
      expect(scheduler.attemptsUsed, equals(1));
      await tester.pump(const Duration(seconds: 10));
      expect(attempts, equals(1));
      scheduler.dispose();
    });

    testWidgets('does not schedule non-retryable or offline errors', (
      tester,
    ) async {
      final scheduler = ImageAutoRetryScheduler();
      var attempts = 0;

      expect(
        scheduler.scheduleRetry(
          attemptKey: 0,
          url: 'wnacg-download://10/0.png',
          onRetry: () => attempts++,
        ),
        isFalse,
      );
      expect(
        scheduler.scheduleRetry(
          attemptKey: 1,
          error: cache.ImageCacheException('Unexpected HTTP status 404.'),
          onRetry: () => attempts++,
        ),
        isFalse,
      );
      expect(scheduler.hasPendingRetry, isFalse);
      await tester.pump(const Duration(seconds: 10));
      expect(attempts, equals(0));
      scheduler.dispose();
    });
  });

  group('ComicImage reader auto-retry', () {
    late Directory root;
    late _FakeNetwork network;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('wnacg_autoretry_');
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

    testWidgets(
      'auto-retries transient 503 after backoff and recovers automatically',
      (tester) async {
        const url = '$_cdnBase/transient_503.png';
        var requests = 0;
        network.onRequest = (_) async {
          requests++;
          if (requests == 1) {
            return _FakeResponse(statusCode: HttpStatus.serviceUnavailable);
          }
          return _FakeResponse(body: _validPngBytes);
        };

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ComicImage(
                url: url,
                width: 120,
                height: 160,
                allowErrorRetry: true,
                readerPageNumber: 1,
              ),
            ),
          ),
        );

        await _pumpUntil(tester, () => find.text('重试').evaluate().isNotEmpty);
        expect(requests, equals(1));

        await tester.pump(const Duration(milliseconds: 999));
        expect(requests, equals(1));
        await tester.pump(const Duration(milliseconds: 1));
        await _pumpUntil(tester, () => requests == 2);
        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
          timeout: const Duration(seconds: 5),
        );
        expect(requests, equals(2));
        expect(find.text('重试'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'caps automatic retries at 3 and preserves manual retry recovery',
      (tester) async {
        const url = '$_cdnBase/persistent_503.png';
        var requests = 0;
        var recover = false;
        network.onRequest = (_) async {
          requests++;
          if (!recover) {
            return _FakeResponse(statusCode: HttpStatus.serviceUnavailable);
          }
          return _FakeResponse(body: _validPngBytes);
        };

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ComicImage(
                url: url,
                width: 120,
                height: 160,
                allowErrorRetry: true,
                readerPageNumber: 2,
              ),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () => requests == 1 && find.text('重试').evaluate().isNotEmpty,
        );

        for (final delay in ImageAutoRetryPolicy.defaultBackoffDelays) {
          final before = requests;
          await tester.pump(delay);
          await _pumpUntil(tester, () => requests == before + 1);
        }
        expect(requests, equals(4));

        // Exhausted: no further auto-retries.
        await tester.pump(const Duration(seconds: 30));
        expect(requests, equals(4));

        // Manual retry remains available and recovers immediately.
        recover = true;
        await tester.tap(find.text('重试'));
        await _pumpUntil(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage)).image != null,
        );
        expect(requests, equals(5));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('does not auto-retry permanent 404 or offline URLs', (
      tester,
    ) async {
      const notFoundUrl = '$_cdnBase/missing_404.png';
      var requests = 0;
      network.onRequest = (_) async {
        requests++;
        return _FakeResponse(statusCode: HttpStatus.notFound);
      };

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ComicImage(
              url: notFoundUrl,
              width: 120,
              height: 160,
              allowErrorRetry: true,
              readerPageNumber: 3,
            ),
          ),
        ),
      );

      await _pumpUntil(
        tester,
        () => requests == 1 && find.text('重试').evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(seconds: 20));
      expect(requests, equals(1));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
