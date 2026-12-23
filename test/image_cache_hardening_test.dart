import 'dart:async';
import 'dart:convert';
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart';
import 'package:wnacg/backend/storage.dart';

const String _testHost = 'https://www.cloudwn.shop';

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8A'
  'AQUBAScY42YAAAAASUVORK5CYII=',
);

Uint8List _corruptSameSizePng() {
  final copy = Uint8List.fromList(_png);
  for (var i = 41; i < copy.length - 12; i++) {
    copy[i] = 0xFF;
  }
  return copy;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final start = DateTime.utc(2026, 6, 1);
  late DateTime now;
  late Directory cacheDir;
  late FutureOr<_Response> Function(Uri uri) respond;
  late List<_Client> clients;

  Future<File> load(
    String key, {
    ImageLoadPriority priority = ImageLoadPriority.visible,
    ImageRequestCancelToken? cancelToken,
    String query = '',
  }) async {
    final result = await cacheImage(
      host: _testHost,
      url: '/$key.png$query',
      priority: priority,
      cancelToken: cancelToken,
    );
    return File(result.localPath);
  }

  setUpAll(() {
    HttpOverrides.global = _RejectAllNetworkOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('wnacg_q2cache_');
    addTearDown(() async {
      resetImageCacheForTest();
      await closeStorage();
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });
    await initStorage(root: root.path);
    cacheDir = await Directory(
      p.normalize(p.join(dataDir.path, imageCacheDirName)),
    ).create();
    now = start;
    clients = <_Client>[];
    respond = (_) => _Response(contentLength: _png.length);
    resetImageCacheForTest();
    configureImageCacheForTest(
      clock: () => now,
      maxConcurrentDownloads: 1,
      requestTimeout: const Duration(seconds: 5),
      connectionTimeout: const Duration(seconds: 5),
      httpClientFactory: () {
        final client = _Client((uri) => respond(uri));
        clients.add(client);
        return client;
      },
    );
  });

  test('I02 permit covers payload and metadata disk commit', () async {
    final atOpen = <(int, int)>[];
    respond = (_) {
      final files = cacheDir.listSync(followLinks: false).whereType<File>();
      atOpen.add((
        files.where((f) => f.path.endsWith('.png')).length,
        files.where((f) => f.path.endsWith('.meta.json')).length,
      ));
      return _Response(contentLength: _png.length);
    };

    await Future.wait(<Future<File>>[load('a'), load('b'), load('c')]);
    expect(atOpen, const <(int, int)>[(0, 0), (1, 1), (2, 2)]);
  });

  test(
    'I02 preserves visible preemption and prefetch cancellation while commit holds permit',
    () async {
      final firstOpened = Completer<void>();
      final gate = Completer<void>();
      final order = <String>[];
      respond = (uri) async {
        order.add(uri.path);
        if (uri.path == '/first.png') {
          if (!firstOpened.isCompleted) {
            firstOpened.complete();
          }
          await gate.future;
        }
        return _Response(contentLength: _png.length);
      };

      final first = load('first');
      await firstOpened.future;

      final cancelledToken = ImageRequestCancelToken();
      final cancelledPrefetch = load(
        'cancelled_prefetch',
        priority: ImageLoadPriority.prefetch,
        cancelToken: cancelledToken,
      );
      final keptPrefetch = load(
        'kept_prefetch',
        priority: ImageLoadPriority.prefetch,
      );
      final visible = load('urgent_visible');

      cancelledToken.cancel();
      await expectLater(
        cancelledPrefetch,
        throwsA(isA<ImageRequestCancelledException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      gate.complete();
      await Future.wait(<Future<File>>[first, keptPrefetch, visible]);

      expect(order, const <String>[
        '/first.png',
        '/urgent_visible.png',
        '/kept_prefetch.png',
      ]);
    },
  );

  test(
    'I03 warm inserts skip full scans and overflow honors deferred hits',
    () async {
      configureImageCacheForTest(maxCacheBytes: 3 * _png.length);
      final counted = _CountedDirectory(cacheDir);
      final outer = Zone.current;
      await IOOverrides.runZoned(
        () async {
          final a = await load('a');
          final initialListings = counted.listings;

          now = start.add(const Duration(milliseconds: 100));
          final b = await load('b');
          now = start.add(const Duration(milliseconds: 200));
          final c = await load('c');
          now = start.add(const Duration(milliseconds: 300));
          await load('a');
          expect(counted.listings, initialListings);

          now = start.add(const Duration(milliseconds: 400));
          final d = await load('d');
          expect(counted.listings, initialListings);
          expect(await b.exists(), isFalse);
          for (final file in <File>[a, c, d]) {
            expect(await file.readAsBytes(), _png);
          }
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
      );
    },
  );

  test(
    'I03 autoClean respects cutoff and deferred hits while keeping budget accurate',
    () async {
      configureImageCacheForTest(maxCacheBytes: 3 * _png.length);
      final counted = _CountedDirectory(cacheDir);
      final outer = Zone.current;
      await IOOverrides.runZoned(
        () async {
          final before = await load('before');
          final equal = await load('equal');
          final after = await load('after');
          final meta = File(p.setExtension(after.path, '.meta.json'));
          final originalMeta = await meta.readAsString();

          now = start.add(const Duration(milliseconds: 99));
          await load('before');
          await load('after');
          final cutoff = start.add(const Duration(milliseconds: 100));
          now = cutoff;
          await load('equal');
          now = cutoff.add(const Duration(milliseconds: 1));
          await load('after');
          expect(await meta.readAsString(), originalMeta);

          const age = Duration(days: 7);
          now = cutoff.add(age);
          await autoClean(expire: age.inMilliseconds);
          expect(await before.exists(), isFalse);
          expect(await equal.exists(), isFalse);
          expect(await after.readAsBytes(), _png);

          // Budget after autoClean reflects retained 1 entry: 2 more writes fit without scan.
          final afterCleanListings = counted.listings;
          now = now.add(const Duration(seconds: 1));
          final next1 = await load('next1');
          now = now.add(const Duration(seconds: 1));
          final next2 = await load('next2');
          expect(counted.listings, afterCleanListings);

          // 4th total entry exceeds 3x budget and evicts oldest (after) from index with 0 extra scans.
          now = now.add(const Duration(seconds: 1));
          final next3 = await load('next3');
          expect(counted.listings, afterCleanListings);
          expect(await after.exists(), isFalse);
          expect(await next1.exists(), isTrue);
          expect(await next2.exists(), isTrue);
          expect(await next3.exists(), isTrue);
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
      );
    },
  );

  test(
    'I03 evictUnusableCachedImage and cleanAllCache keep real capacity accurate',
    () async {
      configureImageCacheForTest(maxCacheBytes: 2 * _png.length);
      final a = await load('a');
      now = start.add(const Duration(seconds: 2));
      final b = await load('b');

      // Corrupt b in place with same-size invalid IDAT and evict safely.
      await b.writeAsBytes(_corruptSameSizePng(), flush: true);
      expect(
        await evictUnusableCachedImage(
          host: _testHost,
          url: '/b.png',
          expectedLocalPath: b.path,
        ),
        isTrue,
      );
      expect(await b.exists(), isFalse);
      expect(
        await evictUnusableCachedImage(
          host: _testHost,
          url: '/a.png',
          expectedLocalPath: a.path,
        ),
        isFalse,
      );

      // Reconciles real remaining capacity: writing c must not evict valid a.
      now = start.add(const Duration(seconds: 4));
      final c = await load('c');
      expect(await a.exists(), isTrue);
      expect(await c.exists(), isTrue);

      await cleanAllCache();
      now = start.add(const Duration(seconds: 6));
      final fresh1 = await load('fresh1');
      now = start.add(const Duration(seconds: 8));
      final fresh2 = await load('fresh2');
      expect(await fresh1.exists(), isTrue);
      expect(await fresh2.exists(), isTrue);
    },
  );

  test(
    'I07 oversized Content-Length rejects without hanging drain or listening to body',
    () async {
      configureImageCacheForTest(
        maxImageBytes: _png.length,
        requestTimeout: const Duration(seconds: 30),
      );

      final oversizedOk = _Response(
        contentLength: _png.length + 1,
        hangBody: true,
      );
      final oversizedRedirect = _Response(
        statusCode: HttpStatus.found,
        contentLength: _png.length + 1,
        headers: _Headers(<String, List<String>>{
          HttpHeaders.locationHeader: <String>[
            'https://www.cloudwn.shop/next.png',
          ],
        }),
        hangBody: true,
      );
      final oversizedError = _Response(
        statusCode: HttpStatus.internalServerError,
        contentLength: _png.length + 1,
        hangBody: true,
      );

      respond = (uri) {
        switch (uri.path) {
          case '/large-ok.png':
            return oversizedOk;
          case '/large-redirect.png':
            return oversizedRedirect;
          case '/large-error.png':
            return oversizedError;
          default:
            return _Response(contentLength: _png.length);
        }
      };

      await expectLater(load('large-ok'), throwsA(isA<ImageCacheException>()));
      expect(oversizedOk.listens, 0);
      expect(clients[0].forceClosed, isTrue);

      await expectLater(
        load('large-redirect'),
        throwsA(isA<ImageCacheException>()),
      );
      expect(oversizedRedirect.listens, 0);
      expect(clients[1].forceClosed, isTrue);

      await expectLater(
        load('large-error'),
        throwsA(isA<ImageCacheException>()),
      );
      expect(oversizedError.listens, 0);
      expect(clients[2].forceClosed, isTrue);
      expect(cacheDir.listSync(), isEmpty);

      final exact = await load('exact');
      expect(clients, hasLength(4));
      expect(await exact.readAsBytes(), _png);
    },
  );

  test(
    'I07 chunked oversized stream cancels subscription, discards client, and redacts query tokens',
    () async {
      configureImageCacheForTest(maxImageBytes: _png.length);
      final controller = StreamController<List<int>>();
      var cancelled = false;
      controller.onCancel = () {
        cancelled = true;
        if (!controller.isClosed) {
          unawaited(controller.close());
        }
      };
      controller.add(_png);
      controller.add(const <int>[0x00]);

      final chunkedOversized = _Response(
        contentLength: -1,
        customStream: controller.stream,
      );
      respond = (_) => chunkedOversized;

      ImageCacheException? caught;
      try {
        await load('chunked', query: '?sign=SECRET_SIG&token=SECRET_TOK');
      } on ImageCacheException catch (e) {
        caught = e;
      }
      expect(caught, isNotNull);
      expect(caught.toString(), isNot(contains('SECRET_SIG')));
      expect(caught.toString(), isNot(contains('SECRET_TOK')));
      expect(chunkedOversized.listens, 1);
      expect(cancelled, isTrue);
      expect(clients.single.forceClosed, isTrue);
      expect(cacheDir.listSync(), isEmpty);
    },
  );

  test(
    'pass3 bounded integrity validation avoids full huge decode and catches corrupt or oversized disk files',
    () async {
      expect(
        computeValidationDecodeSizeForTest(width: 6000, height: 4500),
        equals((targetWidth: 256, targetHeight: 192)),
      );
      expect(
        computeValidationDecodeSizeForTest(
          width: 6000,
          height: 4500,
          requestedWidth: 4096,
        ),
        equals((targetWidth: 256, targetHeight: 192)),
      );
      expect(
        computeValidationDecodeSizeForTest(
          width: 6000,
          height: 4500,
          requestedWidth: 120,
        ),
        equals((targetWidth: 120, targetHeight: 90)),
      );
      expect(
        computeValidationDecodeSizeForTest(width: 800, height: 25000),
        equals((targetWidth: 8, targetHeight: 256)),
      );
      expect(
        computeValidationDecodeSizeForTest(width: 10, height: 100000),
        equals((targetWidth: 1, targetHeight: 256)),
      );
      expect(
        computeValidationDecodeSizeForTest(width: 100, height: 80),
        equals((targetWidth: null, targetHeight: null)),
      );

      final largePng = _encodeSolidGrayPng(width: 1024, height: 768);
      respond = (_) =>
          _Response(contentLength: largePng.length, bodyBytes: largePng);
      final cachedLarge = await load('large-valid');

      // Valid large image passes bounded decode even when decodeWidth is null.
      expect(
        await evictUnusableCachedImage(
          host: _testHost,
          url: '/large-valid.png',
          expectedLocalPath: cachedLarge.path,
        ),
        isFalse,
      );
      expect(await cachedLarge.exists(), isTrue);

      // Same-size corrupted IDAT on the large image is detected and evicted.
      final corruptLarge = Uint8List.fromList(largePng);
      for (var i = 45; i < 65 && i < corruptLarge.length - 12; i++) {
        corruptLarge[i] = 0xFF;
      }
      await cachedLarge.writeAsBytes(corruptLarge, flush: true);
      expect(
        await evictUnusableCachedImage(
          host: _testHost,
          url: '/large-valid.png',
          expectedLocalPath: cachedLarge.path,
        ),
        isTrue,
      );
      expect(await cachedLarge.exists(), isFalse);
      expect(
        await File(p.setExtension(cachedLarge.path, '.meta.json')).exists(),
        isFalse,
      );

      // Externally oversized cached file (> maxImageBytes) is evicted directly.
      final validAgain = await load('oversized-disk');
      configureImageCacheForTest(maxImageBytes: largePng.length - 1);
      expect(
        await evictUnusableCachedImage(
          host: _testHost,
          url: '/oversized-disk.png',
          expectedLocalPath: validAgain.path,
        ),
        isTrue,
      );
      expect(await validAgain.exists(), isFalse);
    },
  );

  test(
    'pass3 chunked error, non-image, and redirects never perform unbounded response drain',
    () async {
      configureImageCacheForTest(requestTimeout: const Duration(seconds: 30));

      final chunked500 = _Response(
        statusCode: HttpStatus.internalServerError,
        contentLength: -1,
        hangBody: true,
      );
      final chunkedHtml = _Response(
        statusCode: HttpStatus.ok,
        contentLength: -1,
        headers: _Headers(<String, List<String>>{
          HttpHeaders.contentTypeHeader: <String>['text/html; charset=utf-8'],
        }),
        hangBody: true,
      );
      final blockedRedirect = _Response(
        statusCode: HttpStatus.found,
        contentLength: -1,
        headers: _Headers(<String, List<String>>{
          HttpHeaders.locationHeader: <String>[
            'https://evil.example.com/hijack.png',
          ],
        }),
        hangBody: true,
      );
      final chunkedValidRedirect = _Response(
        statusCode: HttpStatus.found,
        contentLength: -1,
        headers: _Headers(<String, List<String>>{
          HttpHeaders.locationHeader: <String>[
            'https://www.cloudwn.shop/final-ok.png',
          ],
        }),
        hangBody: true,
      );
      final lyingRedirectController = StreamController<List<int>>();
      var lyingRedirectCancelled = false;
      lyingRedirectController.onCancel = () {
        lyingRedirectCancelled = true;
        if (!lyingRedirectController.isClosed) {
          unawaited(lyingRedirectController.close());
        }
      };
      lyingRedirectController.add(Uint8List(70 * 1024));
      final lyingRedirect = _Response(
        statusCode: HttpStatus.found,
        contentLength: 16,
        headers: _Headers(<String, List<String>>{
          HttpHeaders.locationHeader: <String>[
            'https://www.cloudwn.shop/final-ok.png',
          ],
        }),
        customStream: lyingRedirectController.stream,
      );

      respond = (uri) {
        switch (uri.path) {
          case '/chunked-500.png':
            return chunked500;
          case '/chunked-html.png':
            return chunkedHtml;
          case '/blocked-redirect.png':
            return blockedRedirect;
          case '/chunked-redirect.png':
            return chunkedValidRedirect;
          case '/lying-redirect.png':
            return lyingRedirect;
          default:
            return _Response(contentLength: _png.length);
        }
      };

      await expectLater(
        load('chunked-500'),
        throwsA(isA<ImageCacheException>()),
      );
      expect(chunked500.listens, 0);
      expect(clients[0].forceClosed, isTrue);

      await expectLater(
        load('chunked-html'),
        throwsA(isA<ImageCacheException>()),
      );
      expect(chunkedHtml.listens, 0);
      expect(clients[1].forceClosed, isTrue);

      await expectLater(
        load('blocked-redirect'),
        throwsA(isA<ImageCacheException>()),
      );
      expect(blockedRedirect.listens, 0);
      expect(clients[2].forceClosed, isTrue);
      expect(cacheDir.listSync(), isEmpty);

      // Valid chunked redirect skips drain, force-closes old client, and succeeds on fresh client.
      final followedChunked = await load('chunked-redirect');
      expect(chunkedValidRedirect.listens, 0);
      expect(clients[3].forceClosed, isTrue);
      expect(await followedChunked.readAsBytes(), _png);

      // Valid redirect whose body exceeds 64 KiB cancels bounded drain and succeeds on fresh client.
      final followedLying = await load('lying-redirect');
      expect(lyingRedirect.listens, 1);
      expect(lyingRedirectCancelled, isTrue);
      expect(await followedLying.readAsBytes(), _png);
    },
  );

  test(
    'pass3 relative URL policy leaves no orphan bad entries and cleans corrupt cache without touching downloads or valid images',
    () async {
      final downloadFile = File(
        p.join(dataDir.path, 'downloads', '42', '001.jpg'),
      );
      await downloadFile.parent.create(recursive: true);
      const originalBytes = <int>[0xFF, 0xD8, 0xFF, 0xD9];
      await downloadFile.writeAsBytes(originalBytes, flush: true);

      var requestCount = 0;
      var serveCorrupt = true;
      respond = (_) {
        requestCount++;
        final bytes = serveCorrupt
            ? Uint8List.fromList(const <int>[1, 2, 3, 4])
            : _png;
        return _Response(contentLength: bytes.length, bodyBytes: bytes);
      };

      // Rejected relative, protocol-relative, backslash, non-443, and offline URLs never hit network or leave disk entries.
      for (final badUrl in const <String>[
        '//evil.example.com/bad.png',
        '///evil.example.com/bad.png',
        r'\\evil.example.com\bad.png',
        r'/bad\path.png',
        '//user:pass@img4.wnimg2.cfd/bad.png',
        '//img4.wnimg2.cfd:8443/bad.png',
        'wnacg-download://42/0',
      ]) {
        await expectLater(
          cacheImage(host: _testHost, url: badUrl),
          throwsA(isA<ImageCacheException>()),
        );
        expect(
          await evictUnusableCachedImage(
            host: _testHost,
            url: badUrl,
            expectedLocalPath: downloadFile.path,
          ),
          isFalse,
        );
      }
      expect(requestCount, 0);
      expect(cacheDir.listSync(), isEmpty);
      expect(await downloadFile.readAsBytes(), originalBytes);

      // Legacy 0x0 corrupt entry cached via relative & protocol-relative URLs self-heals in a single re-download.
      for (final relUrl in const <String>[
        '/rel-self-heal.png',
        '//img4.wnimg2.cfd/proto-self-heal.png',
      ]) {
        serveCorrupt = true;
        final bad = await cacheImage(
          host: _testHost,
          url: relUrl,
          ignoreFormat: true,
        );
        expect(bad.width, 0);
        expect(bad.height, 0);

        final beforeHeal = requestCount;
        serveCorrupt = false;
        final healed = await cacheImage(
          host: _testHost,
          url: relUrl,
          ignoreFormat: false,
        );
        expect(requestCount, beforeHeal + 1);
        expect(healed.width, 1);
        expect(healed.height, 1);
        expect(await File(healed.localPath).readAsBytes(), _png);

        // Fresh valid image is never deleted by evictUnusableCachedImage.
        expect(
          await evictUnusableCachedImage(
            host: _testHost,
            url: relUrl,
            expectedLocalPath: healed.localPath,
          ),
          isFalse,
        );
        expect(await File(healed.localPath).exists(), isTrue);

        // Corrupting the relative-URL cache file on disk lets evictUnusableCachedImage clean both files cleanly.
        await File(
          healed.localPath,
        ).writeAsBytes(_corruptSameSizePng(), flush: true);
        expect(
          await evictUnusableCachedImage(
            host: _testHost,
            url: relUrl,
            expectedLocalPath: healed.localPath,
          ),
          isTrue,
        );
        expect(await File(healed.localPath).exists(), isFalse);
        expect(
          await File(p.setExtension(healed.localPath, '.meta.json')).exists(),
          isFalse,
        );
      }

      expect(cacheDir.listSync(), isEmpty);
      expect(await downloadFile.readAsBytes(), originalBytes);
    },
  );

  test(
    'in-memory cache index performs zero directory scans across 10 consecutive full-cache writes',
    () async {
      configureImageCacheForTest(maxCacheBytes: 3 * _png.length);
      final counted = _CountedDirectory(cacheDir);
      final outer = Zone.current;
      await IOOverrides.runZoned(
        () async {
          final files = <File>[];
          for (var i = 0; i < 3; i++) {
            now = start.add(Duration(seconds: i + 1));
            files.add(await load('fill_$i'));
          }
          final listingsAfterHydration = counted.listings;
          expect(listingsAfterHydration, 1);

          for (var i = 0; i < 10; i++) {
            now = start.add(Duration(seconds: 10 + i));
            files.add(await load('overflow_$i'));
          }

          // Zero extra directory listings across all 10 full-cache writes.
          expect(counted.listings, listingsAfterHydration);

          // Exactly the 3 most recent entries survive in LRU order.
          for (var i = 0; i < files.length - 3; i++) {
            expect(await files[i].exists(), isFalse);
          }
          for (var i = files.length - 3; i < files.length; i++) {
            expect(await files[i].exists(), isTrue);
          }
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
      );
    },
  );

  test(
    'in-memory cache index preserves LRU tie-breakers, protectedKey, and key replacement without rescan',
    () async {
      final largePng = _encodeSolidGrayPng(width: 16, height: 16);
      expect(largePng.length, greaterThan(_png.length));

      // Allow 2 small PNGs, or test replacement + single oversized protectedKey.
      configureImageCacheForTest(maxCacheBytes: 2 * _png.length);
      final counted = _CountedDirectory(cacheDir);
      final outer = Zone.current;
      await IOOverrides.runZoned(
        () async {
          // Insert two entries at the exact same timestamp so tie-breaker is cacheKey.
          now = start.add(const Duration(seconds: 1));
          final first = await load('tie_a');
          final second = await load('tie_b');
          final listingsAfterHydration = counted.listings;
          expect(listingsAfterHydration, 1);

          // Determine lexicographically smaller cacheKey (stem of filename).
          final firstKey = p.basenameWithoutExtension(first.path);
          final secondKey = p.basenameWithoutExtension(second.path);
          final expectedEvicted = firstKey.compareTo(secondKey) < 0
              ? first
              : second;
          final expectedKept = identical(expectedEvicted, first)
              ? second
              : first;

          // Overflow evicts the lexicographically smaller cacheKey with 0 extra scans.
          now = start.add(const Duration(seconds: 2));
          final third = await load('tie_c');
          expect(counted.listings, listingsAfterHydration);
          expect(await expectedEvicted.exists(), isFalse);
          expect(await expectedKept.exists(), isTrue);
          expect(await third.exists(), isTrue);

          // Replace an existing key (after expiry forces re-download) without rescan.
          configureAutoCleanExpireMs(const Duration(seconds: 5).inMilliseconds);
          now = start.add(const Duration(seconds: 10));
          respond = (uri) {
            if (uri.path == '/tie_c.png') {
              return _Response(contentLength: _png.length, bodyBytes: _png);
            }
            return _Response(
              contentLength: largePng.length,
              bodyBytes: largePng,
            );
          };
          final replaced = await load('tie_c');
          expect(counted.listings, listingsAfterHydration);
          expect(await replaced.exists(), isTrue);

          // Writing an entry larger than maxCacheBytes evicts others but keeps protectedKey.
          configureAutoCleanExpireMs(null);
          now = start.add(const Duration(seconds: 12));
          final oversized = await load('oversized_protected');
          expect(counted.listings, listingsAfterHydration);
          expect(await oversized.exists(), isTrue);
          expect(await expectedKept.exists(), isFalse);
          expect(await replaced.exists(), isFalse);
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
      );
    },
  );

  test(
    'in-memory cache index removes corrupt entries without rescan on subsequent writes',
    () async {
      configureImageCacheForTest(maxCacheBytes: 2 * _png.length);
      final counted = _CountedDirectory(cacheDir);
      final outer = Zone.current;
      await IOOverrides.runZoned(
        () async {
          now = start.add(const Duration(seconds: 1));
          final a = await load('a');
          now = start.add(const Duration(seconds: 2));
          final b = await load('b');
          final listingsAfterHydration = counted.listings;
          expect(listingsAfterHydration, 1);

          // 1. Corrupt b in place and evict via evictUnusableCachedImage.
          await b.writeAsBytes(_corruptSameSizePng(), flush: true);
          expect(
            await evictUnusableCachedImage(
              host: _testHost,
              url: '/b.png',
              expectedLocalPath: b.path,
            ),
            isTrue,
          );
          expect(await b.exists(), isFalse);

          // Writing c fills the freed slot with 0 extra scans and keeps a.
          now = start.add(const Duration(seconds: 3));
          final c = await load('c');
          expect(counted.listings, listingsAfterHydration);
          expect(await a.exists(), isTrue);
          expect(await c.exists(), isTrue);

          // 2. Truncate c to 0 bytes so read-time _discardInvalidEntry removes it,
          //    then re-downloading c succeeds with 0 extra scans and keeps a.
          await c.writeAsBytes(const <int>[], flush: true);
          now = start.add(const Duration(seconds: 4));
          final cRecovered = await load('c');
          expect(counted.listings, listingsAfterHydration);
          expect(await a.exists(), isTrue);
          expect(await cRecovered.exists(), isTrue);
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
      );
    },
  );

  test(
    'in-memory cache index reconciles safely on external deletion, unexpected delete failure, and storage root switch',
    () async {
      configureImageCacheForTest(maxCacheBytes: 2 * _png.length);
      final counted = _CountedDirectory(cacheDir);
      final outer = Zone.current;
      final blockedPaths = <String>{};

      await IOOverrides.runZoned(
        () async {
          now = start.add(const Duration(seconds: 1));
          final a = await load('a');
          now = start.add(const Duration(seconds: 2));
          final b = await load('b');
          final listingsAfterHydration = counted.listings;
          expect(listingsAfterHydration, 1);

          // 1. External deletion of oldest entry (a) self-heals cleanly on overflow.
          await a.delete();
          await File(p.setExtension(a.path, '.meta.json')).delete();
          now = start.add(const Duration(seconds: 3));
          final c = await load('c');
          expect(counted.listings, listingsAfterHydration);
          expect(await b.exists(), isTrue);
          expect(await c.exists(), isTrue);

          // 2. Unexpected delete failure on both data and meta files of oldest (b)
          //    triggers a single fallback reconciliation scan without looping.
          final bMetaPath = p.normalize(p.setExtension(b.path, '.meta.json'));
          blockedPaths.add(p.normalize(b.path));
          blockedPaths.add(bMetaPath);
          now = start.add(const Duration(seconds: 4));
          final d = await load('d');
          blockedPaths.clear();

          expect(counted.listings, listingsAfterHydration + 1);
          expect(await d.exists(), isTrue);
          // b could not be deleted, so fallback evicted c instead to satisfy quota.
          expect(await b.exists(), isTrue);
          expect(await c.exists(), isFalse);
        },
        createDirectory: (path) => p.normalize(path) == cacheDir.path
            ? counted
            : outer.run(() => Directory(path)),
        createFile: (path) {
          final real = outer.run(() => File(path));
          if (blockedPaths.contains(p.normalize(path))) {
            return _FailingDeleteFile(real);
          }
          return real;
        },
      );

      // 3. Switching storage root invalidates the old directory index and hydrates the new one.
      final secondRoot = await Directory.systemTemp.createTemp(
        'wnacg_q2root2_',
      );
      addTearDown(() async {
        resetImageCacheForTest();
        await closeStorage();
        if (await secondRoot.exists()) {
          await secondRoot.delete(recursive: true);
        }
      });
      await closeStorage();
      await initStorage(root: secondRoot.path);
      final secondCacheDir = await Directory(
        p.normalize(p.join(dataDir.path, imageCacheDirName)),
      ).create(recursive: true);
      final counted2 = _CountedDirectory(secondCacheDir);

      await IOOverrides.runZoned(
        () async {
          now = start.add(const Duration(seconds: 10));
          final x = await load('x');
          expect(counted2.listings, 1);
          now = start.add(const Duration(seconds: 11));
          final y = await load('y');
          now = start.add(const Duration(seconds: 12));
          final z = await load('z');
          expect(counted2.listings, 1);
          expect(await x.exists(), isFalse);
          expect(await y.exists(), isTrue);
          expect(await z.exists(), isTrue);
        },
        createDirectory: (path) => p.normalize(path) == secondCacheDir.path
            ? counted2
            : outer.run(() => Directory(path)),
      );
    },
  );
}

class _RejectAllNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw StateError('Real network access is forbidden in unit tests.');
  }
}

class _CountedDirectory extends Fake implements Directory {
  _CountedDirectory(this.real);

  final Directory real;
  int listings = 0;

  @override
  String get path => real.path;

  @override
  Future<bool> exists() => real.exists();

  @override
  Future<Directory> create({bool recursive = false}) =>
      real.create(recursive: recursive);

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) {
    listings++;
    return real.list(recursive: recursive, followLinks: followLinks);
  }
}

class _FailingDeleteFile extends Fake implements File {
  _FailingDeleteFile(this._inner);

  final File _inner;

  @override
  String get path => _inner.path;

  @override
  Future<bool> exists() => _inner.exists();

  @override
  Future<FileStat> stat() => _inner.stat();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _inner.readAsString(encoding: encoding);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) {
    return Future<FileSystemEntity>.error(
      FileSystemException('Simulated locked file delete failure', _inner.path),
    );
  }
}

class _Client extends Fake implements HttpClient {
  _Client(this.respond);

  final FutureOr<_Response> Function(Uri uri) respond;
  bool forceClosed = false;

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = Duration.zero;

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _Request(() => respond(url));

  @override
  void close({bool force = false}) {
    forceClosed = force;
  }
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this._openResponse);

  final FutureOr<_Response> Function() _openResponse;

  @override
  final HttpHeaders headers = _Headers();

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 0;

  @override
  Future<HttpClientResponse> close() async => await _openResponse();
}

class _Headers extends Fake implements HttpHeaders {
  _Headers([Map<String, List<String>>? initial])
    : _values = <String, List<String>>{
        if (initial != null)
          for (final entry in initial.entries)
            entry.key.toLowerCase(): List<String>.from(entry.value),
      };

  final Map<String, List<String>> _values;

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response({
    required this.contentLength,
    this.statusCode = HttpStatus.ok,
    HttpHeaders? headers,
    this.hangBody = false,
    Stream<List<int>>? customStream,
    Uint8List? bodyBytes,
  }) : headers = headers ?? _Headers(),
       _customStream = customStream,
       _bodyBytes = bodyBytes ?? _png;

  int listens = 0;
  final bool hangBody;
  final Stream<List<int>>? _customStream;
  final Uint8List _bodyBytes;

  @override
  final int contentLength;

  @override
  final int statusCode;

  @override
  final HttpHeaders headers;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    listens++;
    final Stream<List<int>> stream;
    if (_customStream != null) {
      stream = _customStream;
    } else if (hangBody) {
      stream = StreamController<List<int>>().stream;
    } else {
      stream = Stream<List<int>>.value(_bodyBytes);
    }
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

Uint8List _encodeSolidGrayPng({required int width, required int height}) {
  final output = BytesBuilder(copy: false)
    ..add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final ihdr = BytesBuilder(copy: false);
  _writeUint32BE(ihdr, width);
  _writeUint32BE(ihdr, height);
  ihdr.add(const <int>[8, 0, 0, 0, 0]);
  _writePngChunk(output, 'IHDR', ihdr.takeBytes());
  final compressed = zlib.encode(Uint8List(height * (width + 1)));
  _writePngChunk(output, 'IDAT', compressed);
  _writePngChunk(output, 'IEND', const <int>[]);
  return output.takeBytes();
}

void _writePngChunk(BytesBuilder output, String type, List<int> data) {
  final typeBytes = ascii.encode(type);
  _writeUint32BE(output, data.length);
  output
    ..add(typeBytes)
    ..add(data);
  final crcInput = BytesBuilder(copy: false)
    ..add(typeBytes)
    ..add(data);
  _writeUint32BE(output, _crc32(crcInput.takeBytes()));
}

void _writeUint32BE(BytesBuilder output, int value) {
  output.add(<int>[
    (value >>> 24) & 0xFF,
    (value >>> 16) & 0xFF,
    (value >>> 8) & 0xFF,
    value & 0xFF,
  ]);
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte & 0xFF;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : crc >>> 1;
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
