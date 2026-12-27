import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';

import '../tool/synthetic_png.dart';

const String _defaultSiteHost = 'https://www.cloudwn.shop';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  late _FakeNetwork network;
  late DateTime fakeNow;

  Future<Directory> createTempRoot(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_cache_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  setUpAll(() {
    HttpOverrides.global = _RejectAllNetworkOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = null;
  });

  setUp(() {
    network = _FakeNetwork();
    fakeNow = DateTime.utc(2026, 6, 1, 12, 0, 0);
    resetImageCacheForTest();
    configureImageCacheForTest(
      httpClientFactory: network.createClient,
      clock: () => fakeNow,
      connectionTimeout: const Duration(seconds: 5),
      requestTimeout: const Duration(seconds: 5),
    );
  });

  tearDown(() async {
    resetImageCacheForTest();
    await closeStorage();
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup for temporary test directories.
        }
      }
    }
    tempDirs.clear();
  });

  group('M2 image cache', () {
    test(
      'caches image into isolated dir, sends UA/Referer, decodes dimensions via ImageDescriptor, and hits disk cache',
      () async {
        final root = await createTempRoot('basic_');
        await initStorage(root: root.path);

        final pngBytes = _createTestPng(width: 37, height: 53, seed: 1);
        network.onRequest = (req) async =>
            _FakeResponseSpec.ok(pngBytes, contentType: 'image/png');

        const imageUrl = 'https://img4.wnimg2.cfd/data/2889/45/001.png';
        final first = await cacheImage(host: _defaultSiteHost, url: imageUrl);

        expect(first.width, 37);
        expect(first.height, 53);
        expect(await File(first.localPath).exists(), isTrue);
        expect(await File(first.localPath).readAsBytes(), equals(pngBytes));

        final expectedCacheDir = p.normalize(
          p.join(dataDir.path, imageCacheDirName),
        );
        expect(p.isWithin(expectedCacheDir, first.localPath), isTrue);
        expect(p.extension(first.localPath), '.png');

        expect(network.requests, hasLength(1));
        final recorded = network.requests.single;
        expect(recorded.uri.toString(), imageUrl);
        expect(recorded.followRedirects, isFalse);
        expect(recorded.maxRedirects, 0);
        expect(recorded.connectionTimeout, const Duration(seconds: 5));
        expect(
          recorded.headers[HttpHeaders.refererHeader],
          equals(<String>['https://www.cloudwn.shop/']),
        );
        final ua = recorded.headers[HttpHeaders.userAgentHeader]?.first ?? '';
        expect(ua, isNotEmpty);
        expect(ua, contains('Mozilla/5.0'));

        // Second request must hit local disk cache without touching the network.
        final second = await cacheImage(host: _defaultSiteHost, url: imageUrl);
        expect(second, equals(first));
        expect(network.requests, hasLength(1));
      },
    );

    test(
      'reuses cached image across changing signature parameters while separating distinct resources',
      () async {
        final root = await createTempRoot('signature_');
        await initStorage(root: root.path);

        final pngA = _createTestPng(width: 24, height: 18, seed: 10);
        final pngB = _createTestPng(width: 40, height: 30, seed: 20);
        final pngPage1 = _createTestPng(width: 16, height: 22, seed: 30);
        final pngPage2 = _createTestPng(width: 18, height: 26, seed: 40);

        network.onRequest = (req) async {
          final path = req.uri.path;
          if (path.endsWith('/001.jpg')) {
            return _FakeResponseSpec.ok(pngA, contentType: 'image/png');
          }
          if (path.endsWith('/002.jpg')) {
            return _FakeResponseSpec.ok(pngB, contentType: 'image/png');
          }
          if (path.endsWith('/pic.php')) {
            final page = req.uri.queryParameters['page'];
            if (page == '1') {
              return _FakeResponseSpec.ok(pngPage1, contentType: 'image/png');
            }
            if (page == '2') {
              return _FakeResponseSpec.ok(pngPage2, contentType: 'image/png');
            }
          }
          return _FakeResponseSpec.status(HttpStatus.notFound);
        };

        final r1 = await cacheImage(
          host: _defaultSiteHost,
          url:
              'https://img4.wnimg2.cfd/data/2889/45/001.jpg?t=1700000001&sign=aaa111&Expires=999',
        );
        final r2 = await cacheImage(
          host: _defaultSiteHost,
          url:
              'https://img4.wnimg2.cfd/data/2889/45/001.jpg?sign=bbb222&t=1700009999&token=ccc',
        );
        final r3 = await cacheImage(
          host: _defaultSiteHost,
          url:
              '//IMG4.WNIMG2.CFD:443/data/2889/45/001.jpg?X-Amz-Signature=ddd&X-Amz-Expires=60#section',
        );

        expect(r2, equals(r1));
        expect(r3, equals(r1));
        expect(r1.width, 24);
        expect(r1.height, 18);
        expect(network.requests, hasLength(1));
        // Original signature params are still forwarded on the initial download.
        expect(
          network.requests.single.uri.queryParameters['sign'],
          equals('aaa111'),
        );

        // Distinct path must not reuse the cached entry.
        final other = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/data/2889/45/002.jpg?sign=aaa111',
        );
        expect(other.localPath, isNot(equals(r1.localPath)));
        expect(other.width, 40);
        expect(other.height, 30);
        expect(network.requests, hasLength(2));

        // Dynamic endpoint keeps non-signature identity params while stripping signature params.
        final p1a = await cacheImage(
          host: _defaultSiteHost,
          url: '/pic.php?id=99&page=1&sign=s1&ts=100',
        );
        final p1b = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://www.cloudwn.shop/pic.php?page=1&id=99&sign=s2&ts=200',
        );
        final p2 = await cacheImage(
          host: _defaultSiteHost,
          url: '/pic.php?id=99&page=2&sign=s1&ts=100',
        );

        expect(p1b, equals(p1a));
        expect(p2.localPath, isNot(equals(p1a.localPath)));
        expect(p1a.width, 16);
        expect(p2.width, 18);
        expect(network.requests, hasLength(4));
      },
    );

    test(
      'enforces HTTPS and allowed site/image domains and rejects untrusted URLs before network access',
      () async {
        final root = await createTempRoot('allowlist_');
        await initStorage(root: root.path);

        final pngBytes = _createTestPng(width: 12, height: 14, seed: 3);
        network.onRequest = (req) async =>
            _FakeResponseSpec.ok(pngBytes, contentType: 'image/png');

        final rejectedUrls = <String>[
          'http://img4.wnimg2.cfd/data/1.png',
          'http://www.cloudwn.shop/data/1.png',
          'file:///etc/passwd',
          'https://evil.example.com/tracker.png',
          'https://wnimg2.cfd.evil.com/data/1.png',
          'https://notwnimg2.cfd/data/1.png',
          'https://127.0.0.1/data/1.png',
          'https://localhost/data/1.png',
          'https://img4.wnimg2.cfd:8443/data/1.png',
          'https://user:pass@img4.wnimg2.cfd/data/1.png',
          '',
          '   ',
        ];

        for (final badUrl in rejectedUrls) {
          await expectLater(
            cacheImage(host: _defaultSiteHost, url: badUrl),
            throwsA(isA<ImageCacheException>()),
            reason: 'Expected URL "$badUrl" to be rejected',
          );
        }

        // Non-HTTPS site host must also be rejected.
        await expectLater(
          cacheImage(host: 'http://www.cloudwn.shop', url: '/data/cover.png'),
          throwsA(isA<ImageCacheException>()),
        );

        // No network calls should have been made for any rejected URL.
        expect(network.requests, isEmpty);

        // Relative URL on current custom HTTPS site and its subdomain are allowed.
        final customRelative = await cacheImage(
          host: 'https://www.custom-mirror.example',
          url: '/covers/01.png',
        );
        expect(customRelative.width, 12);
        expect(
          network.requests.last.uri.toString(),
          'https://www.custom-mirror.example/covers/01.png',
        );

        final customSubdomain = await cacheImage(
          host: 'https://www.custom-mirror.example',
          url: 'https://cdn.custom-mirror.example/covers/02.png',
        );
        expect(customSubdomain.height, 14);
        expect(network.requests, hasLength(2));
      },
    );

    test(
      'blocks arbitrary redirects (external host, HTTP downgrade, loops) and permits bounded allowlisted HTTPS redirects',
      () async {
        final root = await createTempRoot('redirects_');
        await initStorage(root: root.path);

        final pngBytes = _createTestPng(width: 20, height: 25, seed: 5);
        network.onRequest = (req) async {
          switch (req.uri.path) {
            case '/redirect-external.png':
              return _FakeResponseSpec.redirect(
                HttpStatus.found,
                'https://ads.untrusted.example/banner.png',
              );
            case '/redirect-http.png':
              return _FakeResponseSpec.redirect(
                HttpStatus.movedPermanently,
                'http://img4.wnimg2.cfd/data/final.png',
              );
            case '/loop-a.png':
              return _FakeResponseSpec.redirect(
                HttpStatus.found,
                'https://img4.wnimg2.cfd/loop-b.png',
              );
            case '/loop-b.png':
              return _FakeResponseSpec.redirect(
                HttpStatus.found,
                'https://img4.wnimg2.cfd/loop-a.png',
              );
            case '/redirect-ok.png':
              return _FakeResponseSpec.redirect(
                HttpStatus.temporaryRedirect,
                'https://img2.wnimg2.cfd/final-ok.png',
              );
            case '/final-ok.png':
              return _FakeResponseSpec.ok(pngBytes, contentType: 'image/png');
            default:
              return _FakeResponseSpec.status(HttpStatus.notFound);
          }
        };

        await expectLater(
          cacheImage(
            host: _defaultSiteHost,
            url: 'https://img4.wnimg2.cfd/redirect-external.png',
          ),
          throwsA(isA<ImageCacheException>()),
        );
        expect(
          network.requests.any((r) => r.uri.host == 'ads.untrusted.example'),
          isFalse,
        );

        await expectLater(
          cacheImage(
            host: _defaultSiteHost,
            url: 'https://img4.wnimg2.cfd/redirect-http.png',
          ),
          throwsA(isA<ImageCacheException>()),
        );
        expect(network.requests.any((r) => r.uri.scheme == 'http'), isFalse);

        await expectLater(
          cacheImage(
            host: _defaultSiteHost,
            url: 'https://img4.wnimg2.cfd/loop-a.png',
          ),
          throwsA(isA<ImageCacheException>()),
        );

        final allowedRedirect = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/redirect-ok.png',
        );
        expect(allowedRedirect.width, 20);
        expect(allowedRedirect.height, 25);
        expect(await File(allowedRedirect.localPath).exists(), isTrue);
      },
    );

    test(
      'enforces request timeout, rejects HTML/empty/error responses, and leaves no temp files',
      () async {
        final root = await createTempRoot('errors_');
        await initStorage(root: root.path);

        configureImageCacheForTest(
          httpClientFactory: network.createClient,
          clock: () => fakeNow,
          connectionTimeout: const Duration(milliseconds: 80),
          requestTimeout: const Duration(milliseconds: 120),
        );

        network.onRequest = (req) async {
          switch (req.uri.path) {
            case '/hang-header.png':
              await Completer<void>().future;
              return _FakeResponseSpec.ok(
                _createTestPng(width: 4, height: 4, seed: 1),
              );
            case '/hang-body.png':
              return _FakeResponseSpec.hangingBody();
            case '/html-error.png':
              return _FakeResponseSpec.ok(
                Uint8List.fromList(utf8.encode('<html>blocked</html>')),
                contentType: 'text/html; charset=utf-8',
              );
            case '/empty.png':
              return _FakeResponseSpec.ok(
                Uint8List(0),
                contentType: 'image/png',
              );
            case '/server-error.png':
              return _FakeResponseSpec.status(HttpStatus.internalServerError);
            default:
              return _FakeResponseSpec.status(HttpStatus.notFound);
          }
        };

        for (final path in <String>[
          '/hang-header.png',
          '/hang-body.png',
          '/html-error.png',
          '/empty.png',
          '/server-error.png',
        ]) {
          await expectLater(
            cacheImage(
              host: _defaultSiteHost,
              url: 'https://img4.wnimg2.cfd$path',
            ),
            throwsA(isA<ImageCacheException>()),
            reason: 'Expected $path to fail',
          );
        }

        final cacheDir = Directory(p.join(dataDir.path, imageCacheDirName));
        if (await cacheDir.exists()) {
          final entries = await cacheDir.list().toList();
          expect(entries, isEmpty);
        }
      },
    );

    test(
      'handles ignoreFormat strictly when false and tolerates undecodable binary when true',
      () async {
        final root = await createTempRoot('ignore_format_');
        await initStorage(root: root.path);

        final opaqueBytes = Uint8List.fromList(<int>[0x01, 0x02, 0x03, 0x04]);
        network.onRequest = (req) async => _FakeResponseSpec.ok(
          opaqueBytes,
          contentType: 'application/octet-stream',
        );

        const url = 'https://img4.wnimg2.cfd/data/custom.bin';

        // Strict mode rejects undecodable bytes and does not cache them.
        await expectLater(
          cacheImage(host: _defaultSiteHost, url: url, ignoreFormat: false),
          throwsA(isA<ImageCacheException>()),
        );
        expect(network.requests, hasLength(1));

        // ignoreFormat: true allows caching with 0x0 fallback dimensions.
        final lenient = await cacheImage(
          host: _defaultSiteHost,
          url: url,
          ignoreFormat: true,
        );
        expect(lenient.width, 0);
        expect(lenient.height, 0);
        expect(
          await File(lenient.localPath).readAsBytes(),
          equals(opaqueBytes),
        );
        expect(network.requests, hasLength(2));

        // Subsequent ignoreFormat: true hits cache without network.
        final lenientHit = await cacheImage(
          host: _defaultSiteHost,
          url: url,
          ignoreFormat: true,
        );
        expect(lenientHit, equals(lenient));
        expect(network.requests, hasLength(2));

        // Strict mode still rejects the undecodable cached entry.
        await expectLater(
          cacheImage(host: _defaultSiteHost, url: url, ignoreFormat: false),
          throwsA(isA<ImageCacheException>()),
        );
      },
    );

    test(
      'deduplicates concurrent requests for the same canonical image into one network download',
      () async {
        final root = await createTempRoot('dedupe_');
        await initStorage(root: root.path);

        final pngBytes = _createTestPng(width: 31, height: 47, seed: 7);
        final releaseResponse = Completer<void>();

        network.onRequest = (req) async {
          await releaseResponse.future;
          return _FakeResponseSpec.ok(pngBytes, contentType: 'image/png');
        };

        final futures = <Future<CacheImageResult>>[
          for (var i = 0; i < 8; i++)
            cacheImage(
              host: _defaultSiteHost,
              url:
                  'https://img4.wnimg2.cfd/data/dedupe.png?t=${1700000000 + i}&sign=sig_$i',
            ),
        ];

        // Allow microtasks to schedule all concurrent calls before releasing.
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(network.requests, hasLength(1));

        releaseResponse.complete();
        final results = await Future.wait(futures);

        expect(network.requests, hasLength(1));
        for (final result in results) {
          expect(result, equals(results.first));
          expect(result.width, 31);
          expect(result.height, 47);
        }

        // Verify no leftover temporary files exist after atomic commit.
        final cacheDir = Directory(p.join(dataDir.path, imageCacheDirName));
        final names = (await cacheDir.list().toList())
            .map((e) => p.basename(e.path))
            .toList();
        expect(names.any((n) => n.startsWith('.tmp_')), isFalse);
      },
    );

    test('limits maximum concurrent network downloads', () async {
      final root = await createTempRoot('concurrency_');
      await initStorage(root: root.path);

      configureImageCacheForTest(
        httpClientFactory: network.createClient,
        clock: () => fakeNow,
        maxConcurrentDownloads: 2,
      );

      var active = 0;
      var peak = 0;
      final pngBytes = _createTestPng(width: 16, height: 16, seed: 9);

      network.onRequest = (req) async {
        active++;
        if (active > peak) {
          peak = active;
        }
        try {
          await Future<void>.delayed(const Duration(milliseconds: 40));
          return _FakeResponseSpec.ok(pngBytes, contentType: 'image/png');
        } finally {
          active--;
        }
      };

      final futures = <Future<CacheImageResult>>[
        for (var i = 0; i < 6; i++)
          cacheImage(
            host: _defaultSiteHost,
            url: 'https://img4.wnimg2.cfd/data/page_$i.png',
          ),
      ];

      final results = await Future.wait(futures);
      expect(results, hasLength(6));
      expect(network.requests, hasLength(6));
      expect(peak, lessThanOrEqualTo(2));
      expect(peak, equals(2));
    });

    test(
      'recovers cleanly when a cached file is externally corrupted or removed',
      () async {
        final root = await createTempRoot('recover_');
        await initStorage(root: root.path);

        final pngBytes = _createTestPng(width: 19, height: 23, seed: 11);
        network.onRequest = (req) async =>
            _FakeResponseSpec.ok(pngBytes, contentType: 'image/png');

        const url = 'https://img4.wnimg2.cfd/data/recoverable.png';
        final first = await cacheImage(host: _defaultSiteHost, url: url);
        expect(network.requests, hasLength(1));

        // Corrupt the cached payload by truncating it to 0 bytes.
        await File(first.localPath).writeAsBytes(const <int>[]);

        final recovered = await cacheImage(host: _defaultSiteHost, url: url);
        expect(network.requests, hasLength(2));
        expect(recovered.width, 19);
        expect(recovered.height, 23);
        expect(await File(recovered.localPath).readAsBytes(), equals(pngBytes));
      },
    );

    test(
      'enforces maxCacheBytes capacity limit by evicting least recently accessed entries',
      () async {
        final root = await createTempRoot('quota_');
        await initStorage(root: root.path);

        final imgA = _createTestPng(width: 32, height: 32, seed: 101);
        final imgB = _createTestPng(width: 32, height: 32, seed: 202);
        final imgC = _createTestPng(width: 32, height: 32, seed: 303);

        // Allow any two images at a time, but never all three simultaneously.
        final maxPair = <int>[
          imgA.length + imgB.length,
          imgA.length + imgC.length,
          imgB.length + imgC.length,
        ].reduce((a, b) => a > b ? a : b);
        final quota = maxPair + 64;
        expect(imgA.length + imgB.length + imgC.length, greaterThan(quota));

        configureImageCacheForTest(
          httpClientFactory: network.createClient,
          clock: () => fakeNow,
          maxCacheBytes: quota,
        );

        network.onRequest = (req) async {
          switch (req.uri.path) {
            case '/a.png':
              return _FakeResponseSpec.ok(imgA, contentType: 'image/png');
            case '/b.png':
              return _FakeResponseSpec.ok(imgB, contentType: 'image/png');
            case '/c.png':
              return _FakeResponseSpec.ok(imgC, contentType: 'image/png');
            default:
              return _FakeResponseSpec.status(HttpStatus.notFound);
          }
        };

        final resA = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/a.png',
        );

        fakeNow = fakeNow.add(const Duration(seconds: 10));
        final resB = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/b.png',
        );

        // Touch A so B becomes the least recently used entry.
        fakeNow = fakeNow.add(const Duration(seconds: 10));
        final resAHit = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/a.png',
        );
        expect(resAHit, equals(resA));
        expect(network.requests, hasLength(2));

        // Caching C exceeds capacity and must evict B while preserving A and C.
        fakeNow = fakeNow.add(const Duration(seconds: 10));
        final resC = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/c.png',
        );

        expect(await File(resA.localPath).exists(), isTrue);
        expect(await File(resC.localPath).exists(), isTrue);
        expect(await File(resB.localPath).exists(), isFalse);
        expect(network.requests, hasLength(3));
      },
    );

    test(
      'autoCleanStartupBounded expires by milliseconds and cleanAllCache clears cache without touching downloads or storage',
      () async {
        final root = await createTempRoot('cleanup_');
        await initStorage(root: root.path);
        await writeProperty('keep_me', 'persisted_value');

        // Simulate official downloaded comic files alongside the cache dir and legacy files in root.
        final downloadsDir = Directory(p.join(dataDir.path, 'downloads', '42'));
        await downloadsDir.create(recursive: true);
        final downloadedPage = File(p.join(downloadsDir.path, '001.jpg'));
        const downloadedBytes = <int>[0xFF, 0xD8, 0xFF, 0xD9];
        await downloadedPage.writeAsBytes(downloadedBytes);

        final legacyFile = File(p.join(root.path, 'legacy_data.bin'));
        const legacyBytes = <int>[9, 8, 7, 6];
        await legacyFile.writeAsBytes(legacyBytes);

        final pngOld = _createTestPng(width: 10, height: 12, seed: 1);
        final pngFresh = _createTestPng(width: 14, height: 16, seed: 2);
        network.onRequest = (req) async {
          if (req.uri.path.endsWith('old.png')) {
            return _FakeResponseSpec.ok(pngOld, contentType: 'image/png');
          }
          return _FakeResponseSpec.ok(pngFresh, contentType: 'image/png');
        };

        final oldRes = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/old.png',
        );

        // Advance clock by 5000ms and cache a fresh image.
        fakeNow = fakeNow.add(const Duration(milliseconds: 5000));
        final freshRes = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/fresh.png',
        );

        // Expire entries older than 3000ms -> old.png removed, fresh.png kept.
        expect(await autoCleanStartupBounded(expire: 3000), isTrue);

        expect(await File(oldRes.localPath).exists(), isFalse);
        expect(await File(freshRes.localPath).exists(), isTrue);

        // Downloads, SQLite properties, and root legacy files remain intact.
        expect(await downloadedPage.exists(), isTrue);
        expect(await downloadedPage.readAsBytes(), equals(downloadedBytes));
        expect(await readProperty('keep_me'), equals('persisted_value'));
        expect(await legacyFile.exists(), isTrue);
        expect(await legacyFile.readAsBytes(), equals(legacyBytes));

        // Explicit file mtime aging is also respected by autoCleanStartupBounded.
        final agedTime = fakeNow.subtract(const Duration(milliseconds: 10000));
        await File(freshRes.localPath).setLastModified(agedTime);
        expect(await autoCleanStartupBounded(expire: 3000), isTrue);
        expect(await File(freshRes.localPath).exists(), isFalse);

        // Re-cache fresh.png so cleanAllCache has real files to wipe.
        final recachedRes = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/fresh.png',
        );
        expect(await File(recachedRes.localPath).exists(), isTrue);

        // Negative expire is rejected.
        await expectLater(
          autoCleanStartupBounded(expire: -1),
          throwsArgumentError,
        );

        // cleanAllCache removes all remaining cached images, still preserving downloads & DB.
        await cleanAllCache();
        expect(await File(recachedRes.localPath).exists(), isFalse);

        final cacheDir = Directory(p.join(dataDir.path, imageCacheDirName));
        final remainingCacheFiles = await cacheDir.list().toList();
        expect(remainingCacheFiles, isEmpty);

        expect(await downloadedPage.exists(), isTrue);
        expect(await downloadedPage.readAsBytes(), equals(downloadedBytes));
        expect(await readProperty('keep_me'), equals('persisted_value'));
        expect(await legacyFile.exists(), isTrue);
        expect(await legacyFile.readAsBytes(), equals(legacyBytes));
      },
    );

    test(
      'rejects malicious lookalike domains, guessed CDN hosts, and unrelated mirrors while preserving current site and wnimg2.cfd subdomains',
      () async {
        final root = await createTempRoot('tight_allowlist_');
        await initStorage(root: root.path);

        final pngBytes = _createTestPng(width: 15, height: 21, seed: 13);
        network.onRequest = (req) async =>
            _FakeResponseSpec.ok(pngBytes, contentType: 'image/png');

        final rejectedForDefaultSite = <String>[
          // Malicious lookalike domains
          'https://img4.wnimg2.cfd.evil.com/data/1.png',
          'https://wnimg2.cfd.attacker.shop/data/1.png',
          'https://evil-wnimg2.cfd/data/1.png',
          'https://wnimg2-cfd.com/data/1.png',
          'https://img4.wnlmg2.cfd/data/1.png',
          'https://img4.wnimg20.cfd/data/1.png',
          'https://wnimg2.cfd/data/1.png',
          'https://cloudwn.shop.evil.com/data/1.png',
          'https://evil-cloudwn.shop/data/1.png',
          'https://mycloudwn.shop/data/1.png',
          'https://cloudwn-shop.com/data/1.png',
          // Unverified / guessed CDN domains
          'https://img4.wnimg.cfd/data/1.png',
          'https://img4.wnimg1.cfd/data/1.png',
          'https://img4.wnimg3.cfd/data/1.png',
          'https://img4.wnimg4.cfd/data/1.png',
          'https://img.wnimg.ru/data/1.png',
          'https://img.wnimg.cc/data/1.png',
          'https://img.qy0.ru/data/1.png',
          'https://img.hm0.ru/data/1.png',
          // Unrelated / unselected mirrors
          'https://www.wnacg.buzz/data/1.png',
          'https://img.wnacg.buzz/data/1.png',
          'https://www.wnmanga.shop/data/1.png',
          'https://www.wnacg.site/data/1.png',
          'https://www.wnacg05.cc/data/1.png',
          'https://www.wn01.cfd/data/1.png',
          'https://www.wn01.shop/data/1.png',
          'https://www.wn07.ru/data/1.png',
          'https://www.wnacg.com/data/1.png',
          'https://www.wnacg.org/data/1.png',
          'https://www.other-mirror.example/data/1.png',
        ];

        for (final badUrl in rejectedForDefaultSite) {
          await expectLater(
            cacheImage(host: _defaultSiteHost, url: badUrl),
            throwsA(isA<ImageCacheException>()),
            reason:
                'Expected URL "$badUrl" to be rejected for $_defaultSiteHost',
          );
        }

        // Custom mirror must also reject unrelated mirrors and lookalikes.
        const customWwwHost = 'https://www.custom-mirror.example';
        final rejectedForCustomMirror = <String>[
          'https://www.cloudwn.shop/data/1.png',
          'https://www.wnacg.buzz/data/1.png',
          'https://www.other-mirror.example/data/1.png',
          'https://evil-custom-mirror.example/data/1.png',
          'https://custom-mirror.example.evil.com/data/1.png',
        ];
        for (final badUrl in rejectedForCustomMirror) {
          await expectLater(
            cacheImage(host: customWwwHost, url: badUrl),
            throwsA(isA<ImageCacheException>()),
            reason: 'Expected URL "$badUrl" to be rejected for $customWwwHost',
          );
        }

        expect(network.requests, isEmpty);

        // Same-site custom mirror image hosts and verified wnimg2.cfd subdomains remain allowed.
        final customBare = await cacheImage(
          host: customWwwHost,
          url: 'https://custom-mirror.example/covers/bare.png',
        );
        final customSub = await cacheImage(
          host: customWwwHost,
          url: 'https://img.custom-mirror.example/covers/sub.png',
        );
        final bareHostSub = await cacheImage(
          host: 'https://custom-mirror.example',
          url: 'https://cdn.custom-mirror.example/covers/bare-sub.png',
        );
        final verifiedCdnSub = await cacheImage(
          host: customWwwHost,
          url: 'https://t4.wnimg2.cfd/data/cover.png',
        );

        expect(customBare.width, 15);
        expect(customSub.height, 21);
        expect(bareHostSub.width, 15);
        expect(verifiedCdnSub.height, 21);
        expect(network.requests, hasLength(4));
      },
    );

    test(
      'blocks redirects to unrelated mirrors, guessed CDNs, and malicious lookalike domains',
      () async {
        final root = await createTempRoot('tight_redirects_');
        await initStorage(root: root.path);

        final pngBytes = _createTestPng(width: 17, height: 19, seed: 17);
        network.onRequest = (req) async {
          switch (req.uri.path) {
            case '/redirect-mirror.png':
              return _FakeResponseSpec.redirect(
                HttpStatus.found,
                'https://www.wnacg.buzz/hijack.png',
              );
            case '/redirect-guessed-cdn.png':
              return _FakeResponseSpec.redirect(
                HttpStatus.found,
                'https://img4.wnimg3.cfd/hijack.png',
              );
            case '/redirect-lookalike.png':
              return _FakeResponseSpec.redirect(
                HttpStatus.found,
                'https://img4.wnimg2.cfd.evil.com/hijack.png',
              );
            case '/redirect-apex-cdn.png':
              return _FakeResponseSpec.redirect(
                HttpStatus.found,
                'https://wnimg2.cfd/hijack.png',
              );
            case '/redirect-same-site.png':
              return _FakeResponseSpec.redirect(
                HttpStatus.found,
                'https://cdn.custom-mirror.example/final.png',
              );
            case '/final.png':
              return _FakeResponseSpec.ok(pngBytes, contentType: 'image/png');
            default:
              return _FakeResponseSpec.status(HttpStatus.notFound);
          }
        };

        for (final path in <String>[
          '/redirect-mirror.png',
          '/redirect-guessed-cdn.png',
          '/redirect-lookalike.png',
          '/redirect-apex-cdn.png',
        ]) {
          await expectLater(
            cacheImage(
              host: _defaultSiteHost,
              url: 'https://img4.wnimg2.cfd$path',
            ),
            throwsA(isA<ImageCacheException>()),
            reason: 'Expected redirect at $path to be blocked',
          );
        }

        expect(
          network.requests.any(
            (r) =>
                r.uri.host == 'www.wnacg.buzz' ||
                r.uri.host == 'img4.wnimg3.cfd' ||
                r.uri.host == 'img4.wnimg2.cfd.evil.com' ||
                r.uri.host == 'wnimg2.cfd',
          ),
          isFalse,
        );

        final sameSiteRedirect = await cacheImage(
          host: 'https://www.custom-mirror.example',
          url: 'https://www.custom-mirror.example/redirect-same-site.png',
        );
        expect(sameSiteRedirect.width, 17);
        expect(sameSiteRedirect.height, 19);
      },
    );

    test(
      'never leaks signature parameters, query strings, or credentials in exceptions',
      () async {
        final root = await createTempRoot('redact_errors_');
        await initStorage(root: root.path);

        Future<ImageCacheException> captureError(Future<Object?> action) async {
          try {
            await action;
          } on ImageCacheException catch (e) {
            return e;
          }
          fail('Expected ImageCacheException to be thrown.');
        }

        void expectRedacted(
          ImageCacheException error,
          List<String> forbiddenSubstrings,
        ) {
          final uri = error.uri;
          if (uri != null) {
            expect(uri.hasQuery, isFalse);
            expect(uri.hasFragment, isFalse);
            expect(uri.userInfo, isEmpty);
          }
          final outputs = <String>[
            error.toString(),
            error.message,
            if (uri != null) uri.toString(),
            if (error.cause != null) error.cause.toString(),
          ];
          for (final text in outputs) {
            for (final forbidden in forbiddenSubstrings) {
              expect(
                text,
                isNot(contains(forbidden)),
                reason: 'Exception leaked "$forbidden" in "$text"',
              );
            }
          }
        }

        // 1. Disallowed host with signed query params and fragment.
        final disallowedHostErr = await captureError(
          cacheImage(
            host: _defaultSiteHost,
            url:
                'https://www.wnacg.buzz/data/1.png?t=1700000001&sign=SIG_SECRET_1&token=TOK_SECRET_1&X-Amz-Signature=AWS_SECRET_1#FRAG_SECRET_1',
          ),
        );
        expect(
          disallowedHostErr.uri?.toString(),
          'https://www.wnacg.buzz/data/1.png',
        );
        expectRedacted(disallowedHostErr, <String>[
          'SIG_SECRET_1',
          'TOK_SECRET_1',
          'AWS_SECRET_1',
          'FRAG_SECRET_1',
          'sign=',
          'token=',
          'X-Amz-Signature',
          '1700000001',
        ]);

        // 2. URL with userInfo credentials and signature params.
        final credsErr = await captureError(
          cacheImage(
            host: _defaultSiteHost,
            url:
                'https://alice:PASS_SECRET_2@img4.wnimg2.cfd/data/2.png?sign=SIG_SECRET_2',
          ),
        );
        expect(credsErr.uri?.toString(), 'https://img4.wnimg2.cfd/data/2.png');
        expectRedacted(credsErr, <String>[
          'alice',
          'PASS_SECRET_2',
          'SIG_SECRET_2',
          'sign=',
        ]);

        // 3. Malformed URL (FormatException cause) carrying signature params.
        final malformedErr = await captureError(
          cacheImage(
            host: _defaultSiteHost,
            url:
                'https://img4.wnimg2.cfd:badport/data/3.png?sign=SIG_SECRET_3&auth_key=AUTH_SECRET_3',
          ),
        );
        expectRedacted(malformedErr, <String>[
          'SIG_SECRET_3',
          'AUTH_SECRET_3',
          'sign=',
          'auth_key=',
        ]);

        // 4-7. Network, redirect, and decode failures with signed URLs.
        network.onRequest = (req) async {
          switch (req.uri.path) {
            case '/error-500.png':
              return _FakeResponseSpec.status(HttpStatus.internalServerError);
            case '/http-ex.png':
              throw HttpException(
                'Connection reset for ${req.uri}',
                uri: req.uri,
              );
            case '/state-err.png':
              throw StateError(
                'Upstream failed for ${req.uri} with token=TOK_SECRET_5',
              );
            case '/redir-disallowed.png':
              return _FakeResponseSpec.redirect(
                HttpStatus.found,
                'https://www.wnacg.buzz/dst.png?sign=DST_SIG_6&token=DST_TOK_6',
              );
            case '/redir-malformed.png':
              return _FakeResponseSpec.redirect(
                HttpStatus.found,
                'https://img4.wnimg2.cfd:badport/dst.png?sign=BAD_LOC_SIG_6',
              );
            case '/corrupt.png':
              return _FakeResponseSpec.ok(
                Uint8List.fromList(<int>[0x01, 0x02, 0x03, 0x04]),
                contentType: 'image/png',
              );
            default:
              return _FakeResponseSpec.status(HttpStatus.notFound);
          }
        };

        final statusErr = await captureError(
          cacheImage(
            host: _defaultSiteHost,
            url:
                'https://img4.wnimg2.cfd/error-500.png?t=1700000004&sign=SIG_SECRET_4&Expires=EXP_SECRET_4',
          ),
        );
        expect(
          statusErr.uri?.toString(),
          'https://img4.wnimg2.cfd/error-500.png',
        );
        expectRedacted(statusErr, <String>[
          'SIG_SECRET_4',
          'EXP_SECRET_4',
          'sign=',
          'Expires=',
          '1700000004',
        ]);

        final httpExErr = await captureError(
          cacheImage(
            host: _defaultSiteHost,
            url:
                'https://img4.wnimg2.cfd/http-ex.png?sign=SIG_SECRET_5A&X-Amz-Signature=AWS_SECRET_5A',
          ),
        );
        expectRedacted(httpExErr, <String>[
          'SIG_SECRET_5A',
          'AWS_SECRET_5A',
          'sign=',
          'X-Amz-Signature',
        ]);

        final stateErr = await captureError(
          cacheImage(
            host: _defaultSiteHost,
            url: 'https://img4.wnimg2.cfd/state-err.png?sign=SIG_SECRET_5B',
          ),
        );
        expectRedacted(stateErr, <String>[
          'SIG_SECRET_5B',
          'TOK_SECRET_5',
          'sign=',
          'token=',
        ]);

        final redirDisallowedErr = await captureError(
          cacheImage(
            host: _defaultSiteHost,
            url: 'https://img4.wnimg2.cfd/redir-disallowed.png?sign=SRC_SIG_6',
          ),
        );
        expectRedacted(redirDisallowedErr, <String>[
          'SRC_SIG_6',
          'DST_SIG_6',
          'DST_TOK_6',
          'sign=',
          'token=',
        ]);

        final redirMalformedErr = await captureError(
          cacheImage(
            host: _defaultSiteHost,
            url:
                'https://img4.wnimg2.cfd/redir-malformed.png?sign=SRC_MAL_SIG_6',
          ),
        );
        expectRedacted(redirMalformedErr, <String>[
          'SRC_MAL_SIG_6',
          'BAD_LOC_SIG_6',
          'sign=',
        ]);

        final decodeErr = await captureError(
          cacheImage(
            host: _defaultSiteHost,
            url:
                'https://img4.wnimg2.cfd/corrupt.png?sign=DECODE_SIG_7&token=DECODE_TOK_7',
            ignoreFormat: false,
          ),
        );
        expect(
          decodeErr.uri?.toString(),
          'https://img4.wnimg2.cfd/corrupt.png',
        );
        expectRedacted(decodeErr, <String>[
          'DECODE_SIG_7',
          'DECODE_TOK_7',
          'sign=',
          'token=',
        ]);
      },
    );

    test('throws StateError when storage is not initialized', () async {
      await closeStorage();

      await expectLater(
        cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/data/1.png',
        ),
        throwsStateError,
      );
      await expectLater(
        autoCleanStartupBounded(expire: 1000),
        throwsStateError,
      );
      await expectLater(cleanAllCache(), throwsStateError);
      await expectLater(imageCacheSizeBytes(), throwsStateError);
    });
  });

  group('setImageCacheMaxBytes & configurable disk cap', () {
    test(
      'validates positive bytes, updates currentImageCacheMaxBytes, and tolerates uninitialized storage',
      () async {
        await closeStorage();

        expect(currentImageCacheMaxBytes(), defaultMaxCacheBytes);
        expect(() => setImageCacheMaxBytes(0), throwsArgumentError);
        expect(() => setImageCacheMaxBytes(-1024), throwsArgumentError);

        // Lowering cap while storage is not initialized must not throw StateError.
        final trim = setImageCacheMaxBytes(128 * 1024 * 1024);
        expect(trim, isNull);
        expect(currentImageCacheMaxBytes(), 128 * 1024 * 1024);

        // Raising cap does not schedule a trim.
        final raiseTrim = setImageCacheMaxBytes(512 * 1024 * 1024);
        expect(raiseTrim, isNull);
        expect(currentImageCacheMaxBytes(), 512 * 1024 * 1024);
      },
    );

    test(
      'lowering cap trims warm cache index by LRU while keeping downloads and SQLite intact',
      () async {
        final root = await createTempRoot('cap_trim_warm_');
        await initStorage(root: root.path);

        final png1 = _createTestPng(width: 64, height: 64, seed: 101);
        final png2 = _createTestPng(width: 64, height: 64, seed: 102);
        final png3 = _createTestPng(width: 64, height: 64, seed: 103);

        final payloads = <String, Uint8List>{
          'https://img4.wnimg2.cfd/data/cap/1.png': png1,
          'https://img4.wnimg2.cfd/data/cap/2.png': png2,
          'https://img4.wnimg2.cfd/data/cap/3.png': png3,
        };
        network.onRequest = (req) async => _FakeResponseSpec.ok(
          payloads[req.uri.toString()]!,
          contentType: 'image/png',
        );

        // Seed a download file and SQLite property that must never be touched.
        final downloadFile = File(
          p.join(dataDir.path, 'downloads', '501', '001.jpg'),
        );
        await downloadFile.parent.create(recursive: true);
        await downloadFile.writeAsBytes(
          List<int>.filled(4096, 0x55),
          flush: true,
        );
        await writeProperty('preserve_after_cap_trim', 'ok');

        final r1 = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/data/cap/1.png',
        );
        fakeNow = fakeNow.add(const Duration(seconds: 10));
        final r2 = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/data/cap/2.png',
        );
        fakeNow = fakeNow.add(const Duration(seconds: 10));
        final r3 = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/data/cap/3.png',
        );

        // Wait for any initial hydration to settle so _cacheIndex is warm.
        await activeCacheIndexHydrationForTest;

        final size1 = await File(r1.localPath).length();
        final size2 = await File(r2.localPath).length();
        final size3 = await File(r3.localPath).length();
        // Set cap large enough for r3 (and maybe r2 if smaller), smaller than r1+r2+r3.
        final newCap = size3 + size2 - 1;
        expect(newCap, lessThan(size1 + size2 + size3));
        expect(newCap, greaterThanOrEqualTo(size3));

        final trimFuture = setImageCacheMaxBytes(newCap);
        expect(trimFuture, isNotNull);
        await trimFuture;

        // Oldest entry (r1) must be evicted; newest entry (r3) must remain.
        expect(await File(r1.localPath).exists(), isFalse);
        expect(await File(r3.localPath).exists(), isTrue);

        // Downloads and SQLite properties remain untouched.
        expect(await downloadFile.exists(), isTrue);
        expect(await readProperty('preserve_after_cap_trim'), 'ok');
      },
    );

    test(
      'lowering cap trims cold cache index via reconciliation without touching downloads',
      () async {
        final root = await createTempRoot('cap_trim_cold_');
        await initStorage(root: root.path);

        final pngOld = _createTestPng(width: 64, height: 64, seed: 201);
        final pngNew = _createTestPng(width: 64, height: 64, seed: 202);
        final payloads = <String, Uint8List>{
          'https://img4.wnimg2.cfd/data/cold/old.png': pngOld,
          'https://img4.wnimg2.cfd/data/cold/new.png': pngNew,
        };
        network.onRequest = (req) async => _FakeResponseSpec.ok(
          payloads[req.uri.toString()]!,
          contentType: 'image/png',
        );

        final oldEntry = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/data/cold/old.png',
        );
        fakeNow = fakeNow.add(const Duration(seconds: 30));
        final newEntry = await cacheImage(
          host: _defaultSiteHost,
          url: 'https://img4.wnimg2.cfd/data/cold/new.png',
        );
        await activeCacheIndexHydrationForTest;

        final newSize = await File(newEntry.localPath).length();

        // Simulate cold start: reset in-memory cache state while keeping disk files.
        resetImageCacheForTest();
        configureImageCacheForTest(
          httpClientFactory: network.createClient,
          clock: () => fakeNow,
        );

        final trimFuture = setImageCacheMaxBytes(newSize + 10);
        expect(trimFuture, isNotNull);
        await trimFuture;

        expect(await File(oldEntry.localPath).exists(), isFalse);
        expect(await File(newEntry.localPath).exists(), isTrue);
      },
    );
  });
}

class _RejectAllNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw StateError(
      'Real network access is forbidden in unit tests; use _FakeNetwork.',
    );
  }
}

class _RecordedRequest {
  final Uri uri;
  final Map<String, List<String>> headers;
  final bool followRedirects;
  final int maxRedirects;
  final Duration? connectionTimeout;

  const _RecordedRequest({
    required this.uri,
    required this.headers,
    required this.followRedirects,
    required this.maxRedirects,
    required this.connectionTimeout,
  });
}

class _FakeResponseSpec {
  final int statusCode;
  final Map<String, List<String>> headers;
  final Uint8List? body;
  final bool hangBody;

  const _FakeResponseSpec({
    required this.statusCode,
    this.headers = const <String, List<String>>{},
    this.body,
    this.hangBody = false,
  });

  factory _FakeResponseSpec.ok(Uint8List bytes, {String? contentType}) {
    return _FakeResponseSpec(
      statusCode: HttpStatus.ok,
      headers: <String, List<String>>{
        if (contentType != null) HttpHeaders.contentTypeHeader: [contentType],
      },
      body: bytes,
    );
  }

  factory _FakeResponseSpec.redirect(int statusCode, String location) {
    return _FakeResponseSpec(
      statusCode: statusCode,
      headers: <String, List<String>>{
        HttpHeaders.locationHeader: [location],
      },
      body: Uint8List(0),
    );
  }

  factory _FakeResponseSpec.status(int statusCode) {
    return _FakeResponseSpec(statusCode: statusCode, body: Uint8List(0));
  }

  factory _FakeResponseSpec.hangingBody() {
    return const _FakeResponseSpec(
      statusCode: HttpStatus.ok,
      headers: <String, List<String>>{
        HttpHeaders.contentTypeHeader: ['image/png'],
      },
      hangBody: true,
    );
  }
}

class _FakeNetwork {
  final List<_RecordedRequest> requests = <_RecordedRequest>[];
  Future<_FakeResponseSpec> Function(_RecordedRequest request)? onRequest;

  HttpClient createClient() => _FakeHttpClient(this);

  Future<HttpClientResponse> _dispatch(_RecordedRequest request) async {
    requests.add(request);
    final handler = onRequest;
    if (handler == null) {
      throw StateError('No fake HTTP handler registered for ${request.uri}.');
    }
    final spec = await handler(request);
    return _FakeHttpClientResponse.fromSpec(spec);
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

  bool closed = false;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    return _FakeHttpClientRequest(
      network: _network,
      uri: url,
      connectionTimeout: connectionTimeout,
    );
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) => getUrl(url);

  @override
  void close({bool force = false}) {
    closed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  final _FakeNetwork _network;
  final Duration? _connectionTimeout;

  _FakeHttpClientRequest({
    required _FakeNetwork network,
    required this.uri,
    required Duration? connectionTimeout,
  }) : _network = network,
       _connectionTimeout = connectionTimeout;

  @override
  final Uri uri;

  @override
  final _FakeHttpHeaders headers = _FakeHttpHeaders();

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  Future<HttpClientResponse> close() {
    final recorded = _RecordedRequest(
      uri: uri,
      headers: headers.snapshot(),
      followRedirects: followRedirects,
      maxRedirects: maxRedirects,
      connectionTimeout: _connectionTimeout,
    );
    return _network._dispatch(recorded);
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final Stream<List<int>> _stream;

  _FakeHttpClientResponse._({
    required this.statusCode,
    required this.headers,
    required this.contentLength,
    required Stream<List<int>> stream,
  }) : _stream = stream;

  factory _FakeHttpClientResponse.fromSpec(_FakeResponseSpec spec) {
    final headers = _FakeHttpHeaders.fromMap(spec.headers);
    if (spec.hangBody) {
      final controller = StreamController<List<int>>();
      // Emit a partial PNG header then stall indefinitely until cancelled.
      controller.add(const <int>[0x89, 0x50, 0x4E, 0x47]);
      controller.onCancel = () {
        if (!controller.isClosed) {
          unawaited(controller.close());
        }
      };
      return _FakeHttpClientResponse._(
        statusCode: spec.statusCode,
        headers: headers,
        contentLength: -1,
        stream: controller.stream,
      );
    }

    final bytes = spec.body ?? Uint8List(0);
    return _FakeHttpClientResponse._(
      statusCode: spec.statusCode,
      headers: headers,
      contentLength: bytes.length,
      stream: bytes.isEmpty
          ? const Stream<List<int>>.empty()
          : Stream<List<int>>.fromIterable(<List<int>>[bytes]),
    );
  }

  @override
  final int statusCode;

  @override
  final HttpHeaders headers;

  @override
  final int contentLength;

  @override
  String get reasonPhrase => '';

  @override
  bool get isRedirect => statusCode >= 300 && statusCode < 400;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return _stream.listen(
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

  factory _FakeHttpHeaders.fromMap(Map<String, List<String>> source) {
    final headers = _FakeHttpHeaders();
    source.forEach((key, values) {
      headers._values[key.toLowerCase()] = List<String>.from(values);
    });
    return headers;
  }

  Map<String, List<String>> snapshot() {
    return <String, List<String>>{
      for (final entry in _values.entries)
        entry.key: List<String>.from(entry.value),
    };
  }

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  String? value(String name) {
    final list = _values[name.toLowerCase()];
    if (list == null || list.isEmpty) {
      return null;
    }
    if (list.length > 1) {
      throw HttpException('More than one value for header $name');
    }
    return list.first;
  }

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    final key = name.toLowerCase();
    final list = _values.putIfAbsent(key, () => <String>[]);
    list.add(value.toString());
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  void removeAll(String name) {
    _values.remove(name.toLowerCase());
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    _values.forEach(action);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Builds a valid RGB PNG image of exact dimensions [width] x [height] using
/// standard PNG chunks and `dart:io`'s [zlib] encoder.
Uint8List _createTestPng({
  required int width,
  required int height,
  int seed = 0,
}) => encodeSeededRgbPng(width: width, height: height, seed: seed);
