import 'dart:async';
import 'dart:convert' show ascii;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/storage.dart';

const String _hostBuzz = 'https://www.wnacg.buzz';
const String _hostSite = 'https://www.wnacg.site';
const String _cdnBase = 'https://t4.wnimg2.cfd/data/reuse';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;
  late Uint8List samplePng;

  setUpAll(() {
    samplePng = _createTestPng(width: 8, height: 8, seed: 3);
  });

  setUp(() async {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectDirectHttpOverrides();
    cache.resetImageCacheForTest();
    final dir = await Directory.systemTemp.createTemp('wnacg_cover_reuse_');
    tempDirs.add(dir);
    await initStorage(root: dir.path);
  });

  tearDown(() async {
    cache.resetImageCacheForTest();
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

  test(
    'bounded exclusive-lease keep-alive reuses healthy clients up to max concurrency without sharing cookies',
    () async {
      final poolNet = _TrackedPoolNetwork(samplePng: samplePng);
      cache.configureImageCacheForTest(
        httpClientFactory: poolNet.createClient,
        maxConcurrentDownloads: 4,
      );

      // 1) Sequential downloads reuse a single warm client (1 client, 4 requests).
      for (var i = 0; i < 4; i++) {
        await cache.cacheImage(
          host: _hostBuzz,
          url: '$_cdnBase/seq_$i.png',
          ignoreFormat: true,
        );
      }
      expect(poolNet.createdClients.length, equals(1));
      expect(poolNet.totalRequests, equals(4));
      expect(poolNet.createdClients.first.closed, isFalse);
      expect(
        poolNet.createdClients.first.idleTimeout,
        lessThanOrEqualTo(cache.defaultKeepAliveIdleTimeout),
      );
      expect(poolNet.maxConcurrentOnSingleClient, equals(1));
      expect(poolNet.sawCookieOrAuthHeader, isFalse);

      // 2) Concurrent burst of 12 distinct covers stays bounded at <= 4 clients
      //    and never overlaps two requests on the same leased client.
      poolNet.perRequestDelay = const Duration(milliseconds: 20);
      await Future.wait(<Future<Object>>[
        for (var i = 0; i < 12; i++)
          cache.cacheImage(
            host: _hostBuzz,
            url: '$_cdnBase/burst_$i.png',
            ignoreFormat: true,
          ),
      ]);
      expect(poolNet.createdClients.length, lessThanOrEqualTo(4));
      expect(poolNet.createdClients.length, greaterThanOrEqualTo(2));
      expect(poolNet.totalRequests, equals(16));
      expect(poolNet.maxConcurrentOnSingleClient, equals(1));
      expect(poolNet.sawCookieOrAuthHeader, isFalse);
    },
  );

  test(
    'failure and timeout close only the affected client while healthy clients stay reusable, and stale keep-alive retries once on fresh client',
    () async {
      final poolNet = _TrackedPoolNetwork(samplePng: samplePng);
      cache.configureImageCacheForTest(
        httpClientFactory: poolNet.createClient,
        maxConcurrentDownloads: 2,
        requestTimeout: const Duration(milliseconds: 120),
      );

      // Warm 1 healthy client first.
      await cache.cacheImage(
        host: _hostBuzz,
        url: '$_cdnBase/warm.png',
        ignoreFormat: true,
      );
      expect(poolNet.createdClients.length, equals(1));
      final warmClient = poolNet.createdClients.first;

      // Run 1 healthy request + 1 failing HTTP 500 request concurrently.
      final healthyGate = Completer<void>();
      poolNet.onRequest = (client, uri) async {
        final name = uri.pathSegments.last;
        if (name == 'fail_500.png') {
          return _TrackedResponse(statusCode: 500, body: Uint8List(0));
        }
        if (name == 'healthy_parallel.png') {
          await healthyGate.future;
        }
        return _TrackedResponse.ok(samplePng);
      };

      final healthyFuture = cache.cacheImage(
        host: _hostBuzz,
        url: '$_cdnBase/healthy_parallel.png',
        ignoreFormat: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await expectLater(
        cache.cacheImage(
          host: _hostBuzz,
          url: '$_cdnBase/fail_500.png',
          ignoreFormat: true,
        ),
        throwsA(isA<cache.ImageCacheException>()),
      );
      expect(poolNet.createdClients.length, equals(2));
      final failedClient = poolNet.createdClients[1];
      expect(failedClient.closed, isTrue);
      expect(failedClient.forceClosed, isTrue);
      expect(warmClient.closed, isFalse);

      healthyGate.complete();
      await healthyFuture;
      expect(warmClient.closed, isFalse);

      // Timeout closes only the timed-out client.
      poolNet.onRequest = (client, uri) async {
        if (uri.pathSegments.last == 'slow_timeout.png') {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        return _TrackedResponse.ok(samplePng);
      };
      await expectLater(
        cache.cacheImage(
          host: _hostBuzz,
          url: '$_cdnBase/slow_timeout.png',
          ignoreFormat: true,
        ),
        throwsA(isA<cache.ImageCacheException>()),
      );
      expect(warmClient.closed, isTrue);
      expect(warmClient.forceClosed, isTrue);

      // Re-warm a client, then simulate remote keep-alive SocketException on
      // reuse: stale client is force-closed and request recovers once on fresh.
      poolNet.onRequest = null;
      await cache.cacheImage(
        host: _hostBuzz,
        url: '$_cdnBase/rewarm.png',
        ignoreFormat: true,
      );
      final staleClient = poolNet.createdClients.last;
      expect(staleClient.closed, isFalse);

      poolNet.onRequest = (client, uri) async {
        if (identical(client, staleClient)) {
          throw const SocketException('Connection reset by peer');
        }
        return _TrackedResponse.ok(samplePng);
      };
      final recovered = await cache.cacheImage(
        host: _hostBuzz,
        url: '$_cdnBase/stale_recover.png',
        ignoreFormat: true,
      );
      expect(recovered.localPath, isNotEmpty);
      expect(staleClient.closed, isTrue);
      expect(staleClient.forceClosed, isTrue);
      expect(poolNet.createdClients.last.closed, isFalse);
    },
  );

  test(
    'idle TTL eviction, site-origin isolation, cleanAllCache and factory swap never cross-reuse clients',
    () async {
      var now = DateTime(2026, 4, 1, 12, 0, 0);
      final netA = _TrackedPoolNetwork(samplePng: samplePng);
      cache.configureImageCacheForTest(
        httpClientFactory: netA.createClient,
        clock: () => now,
        maxConcurrentDownloads: 2,
      );

      // 1) Idle TTL expiry closes stale client on next borrow (no resident timer).
      await cache.cacheImage(
        host: _hostBuzz,
        url: '$_cdnBase/ttl_1.png',
        ignoreFormat: true,
      );
      expect(netA.createdClients.length, equals(1));
      final c1 = netA.createdClients.first;
      expect(c1.closed, isFalse);

      now = now.add(const Duration(seconds: 16));
      await cache.cacheImage(
        host: _hostBuzz,
        url: '$_cdnBase/ttl_2.png',
        ignoreFormat: true,
      );
      expect(c1.closed, isTrue);
      expect(netA.createdClients.length, equals(2));
      final c2 = netA.createdClients[1];
      expect(c2.closed, isFalse);

      // 2) Switching site origin closes previous origin's idle client immediately
      //    and never reuses across origins.
      await cache.cacheImage(
        host: _hostSite,
        url: '$_cdnBase/origin_site.png',
        ignoreFormat: true,
      );
      expect(c2.closed, isTrue);
      expect(netA.createdClients.length, equals(3));
      final cSite = netA.createdClients[2];
      expect(cSite.closed, isFalse);

      // 3) cleanAllCache closes idle clients and prevents cross-reset reuse.
      await cache.cleanAllCache();
      expect(cSite.closed, isTrue);

      await cache.cacheImage(
        host: _hostSite,
        url: '$_cdnBase/after_clean.png',
        ignoreFormat: true,
      );
      expect(netA.createdClients.length, equals(4));
      final cAfterClean = netA.createdClients[3];
      expect(cAfterClean.closed, isFalse);

      // 4) Replacing injected httpClientFactory closes old pool and isolates new factory.
      final netB = _TrackedPoolNetwork(samplePng: samplePng);
      cache.configureImageCacheForTest(httpClientFactory: netB.createClient);
      expect(cAfterClean.closed, isTrue);

      await cache.cacheImage(
        host: _hostSite,
        url: '$_cdnBase/net_b.png',
        ignoreFormat: true,
      );
      expect(netA.createdClients.length, equals(4));
      expect(netB.createdClients.length, equals(1));
    },
  );

  test(
    'gentle visible queue reprioritization moves off-screen covers behind newly visible Page 2 Row 1 without preempting still-on-screen first screen or raising concurrency',
    () async {
      final poolNet = _TrackedPoolNetwork(samplePng: samplePng);
      final startOrder = <String>[];
      final responseGates = <String, Completer<void>>{};
      final startedByName = <String, Completer<void>>{};
      Completer<void>? nextStartWaiter;
      var peakConc = 0;
      var active = 0;

      addTearDown(() {
        for (final gate in responseGates.values) {
          if (!gate.isCompleted) {
            gate.complete();
          }
        }
      });

      Completer<void> gateFor(String name) =>
          responseGates.putIfAbsent(name, Completer<void>.new);

      Completer<void> startedFor(String name) =>
          startedByName.putIfAbsent(name, Completer<void>.new);

      Future<void> waitForStartCount(int target) async {
        while (startOrder.length < target) {
          final waiter = Completer<void>();
          nextStartWaiter = waiter;
          await waiter.future;
        }
      }

      // Synchronize each queued call past its async disk-miss check so initial
      // FIFO order in _visibleWaiters is deterministic without wall-clock sleeps.
      Future<Future<Object>> enqueueQueuedCover(String name) async {
        final metaChecked = Completer<void>();
        final outerZone = Zone.current;
        var wrappedFirstMeta = false;
        late Future<Object> requestFuture;
        IOOverrides.runZoned(
          () {
            requestFuture = cache.cacheImage(
              host: _hostBuzz,
              url: '$_cdnBase/$name.png',
              ignoreFormat: true,
            );
          },
          createFile: (String path) {
            final base = outerZone.run(() => File(path));
            if (!wrappedFirstMeta && path.endsWith('.meta.json')) {
              wrappedFirstMeta = true;
              return _SignalExistsFile(base, metaChecked);
            }
            return base;
          },
        );
        await metaChecked.future;
        await Future<void>.delayed(Duration.zero);
        return requestFuture;
      }

      poolNet.onRequest = (client, uri) async {
        final name = uri.pathSegments.last.replaceAll('.png', '');
        startOrder.add(name);
        active++;
        if (active > peakConc) {
          peakConc = active;
        }
        final started = startedFor(name);
        if (!started.isCompleted) {
          started.complete();
        }
        final waiter = nextStartWaiter;
        if (waiter != null && !waiter.isCompleted) {
          nextStartWaiter = null;
          waiter.complete();
        }
        try {
          await gateFor(name).future;
          return _TrackedResponse.ok(samplePng);
        } finally {
          active--;
        }
      };

      cache.configureImageCacheForTest(
        httpClientFactory: poolNet.createClient,
        maxConcurrentDownloads: 2,
      );

      // Occupy both permits with 2 concurrent active downloads. Both permits
      // are free simultaneously after async disk-miss checks, so their relative
      // start order is unspecified; only full occupancy and non-preemption matter.
      final fActive1 = cache.cacheImage(
        host: _hostBuzz,
        url: '$_cdnBase/active1.png',
        ignoreFormat: true,
      );
      final fActive2 = cache.cacheImage(
        host: _hostBuzz,
        url: '$_cdnBase/active2.png',
        ignoreFormat: true,
      );
      await Future.wait(<Future<void>>[
        startedFor('active1').future,
        startedFor('active2').future,
      ]);
      expect(active, equals(2));
      expect(startOrder, unorderedEquals(<String>['active1', 'active2']));

      // Queue in deterministic FIFO order: 2 off-screen Page 1 covers, 1
      // shared URL, 2 still-on-screen Page 1 covers, and 2 newly visible
      // Page 2 Row-1 covers.
      const queuedNames = <String>[
        'off1',
        'off2',
        'shared_on',
        'p1_on1',
        'p1_on2',
        'p2_row1_a',
        'p2_row1_b',
      ];
      final queuedFutures = <Future<Object>>[];
      for (final name in queuedNames) {
        queuedFutures.add(await enqueueQueuedCover(name));
      }
      expect(startOrder.length, equals(2));
      expect(active, equals(2));

      // User scrolled past off1 & off2; shared_on, p1_on1..2, p2_row1_a..b are on-screen.
      cache.deprioritizeOffscreenVisibleImages(
        host: _hostBuzz,
        offscreenUrls: <String>[
          '$_cdnBase/off1.png',
          '$_cdnBase/off2.png',
          '$_cdnBase/shared_on.png', // also on-screen -> must NOT be demoted
        ],
        onscreenUrls: <String>[
          '$_cdnBase/shared_on.png',
          '$_cdnBase/p1_on1.png',
          '$_cdnBase/p1_on2.png',
          '$_cdnBase/p2_row1_a.png',
          '$_cdnBase/p2_row1_b.png',
        ],
      );
      expect(startOrder.length, equals(2));
      expect(active, equals(2));

      // Release one controlled response at a time while keeping the second
      // permit occupied so each queued waiter's real dispatch order is observed
      // deterministically without raising concurrency.
      const expectedQueuedOrder = <String>[
        'shared_on',
        'p1_on1',
        'p1_on2',
        'p2_row1_a',
        'p2_row1_b',
        'off1',
        'off2',
      ];
      final releaseOrder = List<String>.of(startOrder);
      for (var i = 0; i < expectedQueuedOrder.length; i++) {
        gateFor(releaseOrder[i]).complete();
        await waitForStartCount(i + 3);
        final dispatched = startOrder[i + 2];
        expect(dispatched, equals(expectedQueuedOrder[i]));
        expect(active, equals(2));
        releaseOrder.add(dispatched);
      }
      for (var i = expectedQueuedOrder.length; i < releaseOrder.length; i++) {
        gateFor(releaseOrder[i]).complete();
      }

      await Future.wait(<Future<Object>>[fActive1, fActive2, ...queuedFutures]);

      expect(peakConc, equals(2));
      expect(
        startOrder.sublist(0, 2),
        unorderedEquals(<String>['active1', 'active2']),
      );
      expect(startOrder.sublist(2), equals(expectedQueuedOrder));
    },
  );
}

class _TrackedResponse {
  final int statusCode;
  final Uint8List body;

  const _TrackedResponse({
    required this.statusCode,
    required this.body,
  });

  factory _TrackedResponse.ok(Uint8List body) =>
      _TrackedResponse(statusCode: 200, body: body);
}

class _TrackedPoolNetwork {
  final Uint8List samplePng;
  Duration perRequestDelay = Duration.zero;
  Future<_TrackedResponse> Function(_TrackedHttpClient client, Uri uri)?
      onRequest;

  final List<_TrackedHttpClient> createdClients = <_TrackedHttpClient>[];
  int totalRequests = 0;
  int maxConcurrentOnSingleClient = 0;
  bool sawCookieOrAuthHeader = false;

  _TrackedPoolNetwork({required this.samplePng});

  HttpClient createClient() {
    final client = _TrackedHttpClient(this);
    createdClients.add(client);
    return client;
  }

  Future<_TrackedResponse> _handle(
    _TrackedHttpClient client,
    Uri uri,
    _TrackedHttpHeaders headers,
  ) async {
    if (client.closed) {
      throw StateError('Attempted request on closed HttpClient');
    }
    if (headers[HttpHeaders.cookieHeader] != null ||
        headers[HttpHeaders.authorizationHeader] != null) {
      sawCookieOrAuthHeader = true;
    }
    totalRequests++;
    client.activeRequests++;
    if (client.activeRequests > maxConcurrentOnSingleClient) {
      maxConcurrentOnSingleClient = client.activeRequests;
    }
    try {
      if (onRequest != null) {
        return await onRequest!(client, uri);
      }
      if (perRequestDelay > Duration.zero) {
        await Future<void>.delayed(perRequestDelay);
      }
      return _TrackedResponse.ok(samplePng);
    } finally {
      client.activeRequests--;
    }
  }
}

class _TrackedHttpClient implements HttpClient {
  final _TrackedPoolNetwork _net;
  bool closed = false;
  bool forceClosed = false;
  int activeRequests = 0;

  _TrackedHttpClient(this._net);

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    if (closed) {
      throw StateError('getUrl called on closed HttpClient');
    }
    return _TrackedHttpClientRequest(_net, this, url);
  }

  @override
  void close({bool force = false}) {
    closed = true;
    if (force) {
      forceClosed = true;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TrackedHttpClientRequest implements HttpClientRequest {
  final _TrackedPoolNetwork _net;
  final _TrackedHttpClient _client;
  @override
  final Uri uri;
  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  final _TrackedHttpHeaders headers = _TrackedHttpHeaders();

  _TrackedHttpClientRequest(this._net, this._client, this.uri);

  @override
  Future<HttpClientResponse> close() async {
    final res = await _net._handle(_client, uri, headers);
    return _TrackedHttpClientResponse(res);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TrackedHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final _TrackedResponse _res;
  final _TrackedHttpHeaders _headers = _TrackedHttpHeaders();

  _TrackedHttpClientResponse(this._res) {
    _headers.set(HttpHeaders.contentTypeHeader, 'image/png');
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

class _TrackedHttpHeaders implements HttpHeaders {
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

class _SignalExistsFile implements File {
  final File _inner;
  final Completer<void> _onExistsDone;

  _SignalExistsFile(this._inner, this._onExistsDone);

  @override
  String get path => _inner.path;

  @override
  Future<bool> exists() async {
    try {
      return await _inner.exists();
    } finally {
      if (!_onExistsDone.isCompleted) {
        _onExistsDone.complete();
      }
    }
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
