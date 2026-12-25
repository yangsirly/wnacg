import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/jm_bridge.dart';
import 'package:wnacg/backend/jm_host_discovery.dart';
import 'package:wnacg/backend/jm_id_lookup.dart';

const String _publishPageHtml = '''
<!doctype html>
<html>
  <body>
    <div class="international">
      <span>18comic-dynamic.org</span>
    </div>
  </body>
</html>
''';

void main() {
  setUp(() {
    resetJmIdLookupForTest();
    setJmBridgeHttpClient(null);
    setJmHttpClientFactoryForTest(null);
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  });

  tearDown(() {
    resetJmIdLookupForTest();
    setJmBridgeHttpClient(null);
    setJmHttpClientFactoryForTest(null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    '5 uncached comics reuse 1 publish-page fetch and 1 shared client (O(M) -> O(1))',
    () async {
      var clientAllocations = 0;
      var publishPageRequests = 0;
      var searchRequests = 0;
      final seenHosts = <String>[];

      setJmHttpClientFactoryForTest(() {
        clientAllocations++;
        return MockClient((request) async {
          expect(
            request.headers.keys.map((k) => k.toLowerCase()),
            isNot(contains('cookie')),
          );
          if (request.url.host == 'jmcomicgo.org') {
            publishPageRequests++;
            return http.Response(
              _publishPageHtml,
              200,
              headers: const {'content-type': 'text/html; charset=utf-8'},
            );
          }
          searchRequests++;
          seenHosts.add(request.url.host);
          final query = request.url.queryParameters['search_query'] ?? '';
          final id = 500000 + searchRequests;
          return http.Response(
            '<a href="/album/$id/" title="$query">$query</a>',
            200,
            headers: const {'content-type': 'text/html; charset=utf-8'},
          );
        });
      });

      configureJmIdLookupForTest(
        loadProperty: (_) async => '',
        saveProperty: (_, _) async {},
      );

      for (var i = 1; i <= 5; i++) {
        final resolved = await resolveJmIdForComicInBackground(
          comicId: 10000 + i,
          title: 'テスト作品$i',
        );
        expect(resolved, '${500000 + i}');
      }

      // Benchmark assertions: O(M) -> O(1) for both publish-page fetch and client allocation.
      expect(publishPageRequests, 1);
      expect(clientAllocations, 1);
      expect(searchRequests, 5);
      expect(seenHosts.every((h) => h == '18comic-dynamic.org'), isTrue);
    },
  );

  test(
    'concurrent uncached misses share one in-flight publish-page discovery fetch',
    () async {
      var publishPageRequests = 0;
      final publishCompleter = Completer<http.Response>();

      setJmHttpClientFactoryForTest(() {
        return MockClient((request) async {
          if (request.url.host == 'jmcomicgo.org') {
            publishPageRequests++;
            return publishCompleter.future;
          }
          final query = request.url.queryParameters['search_query'] ?? '';
          return http.Response(
            '<a href="/album/888111/" title="$query">$query</a>',
            200,
            headers: const {'content-type': 'text/html; charset=utf-8'},
          );
        });
      });

      configureJmIdLookupForTest(
        loadProperty: (_) async => '',
        saveProperty: (_, _) async {},
      );

      final futures = <Future<String?>>[
        resolveJmIdForComicInBackground(comicId: 20001, title: '同時取得作品A'),
        resolveJmIdForComicInBackground(comicId: 20002, title: '同時取得作品B'),
        resolveJmIdForComicInBackground(comicId: 20003, title: '同時取得作品C'),
      ];

      // Allow all three tasks to enter host discovery before completing.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      publishCompleter.complete(
        http.Response(
          _publishPageHtml,
          200,
          headers: const {'content-type': 'text/html; charset=utf-8'},
        ),
      );

      final results = await Future.wait(futures);
      expect(results, everyElement('888111'));
      expect(publishPageRequests, 1);
    },
  );

  test(
    'fetchJmAlbumMetadata without injected client reuses cached hosts populated by background lookup',
    () async {
      var clientAllocations = 0;
      var publishPageRequests = 0;
      final albumHosts = <String>[];

      // Simulate non-Android host where native transport is unavailable so HTML fallback runs.
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;

      setJmHttpClientFactoryForTest(() {
        clientAllocations++;
        return MockClient((request) async {
          if (request.url.host == 'jmcomicgo.org') {
            publishPageRequests++;
            return http.Response(
              _publishPageHtml,
              200,
              headers: const {'content-type': 'text/html; charset=utf-8'},
            );
          }
          if (request.url.path == '/search/photos') {
            return http.Response(
              '<a href="/album/424242/" title="共有テスト">共有テスト</a>',
              200,
              headers: const {'content-type': 'text/html; charset=utf-8'},
            );
          }
          if (request.url.path == '/album/424242/') {
            albumHosts.add(request.url.host);
            return http.Response(
              '<html><body><h1 id="book-name">共有テスト</h1></body></html>',
              200,
              headers: const {'content-type': 'text/html; charset=utf-8'},
            );
          }
          return http.Response('not found', 404);
        });
      });

      configureJmIdLookupForTest(
        loadProperty: (_) async => '',
        saveProperty: (_, _) async {},
      );

      final resolved = await resolveJmIdForComicInBackground(
        comicId: 30001,
        title: '共有テスト',
      );
      expect(resolved, '424242');
      expect(publishPageRequests, 1);

      final metadata = await fetchJmAlbumMetadata('424242');
      expect(metadata.jmId, '424242');
      expect(metadata.title, '共有テスト');
      // Zero extra publish-page requests and zero extra client allocations!
      expect(publishPageRequests, 1);
      expect(clientAllocations, 1);
      expect(albumHosts, <String>['18comic-dynamic.org']);
    },
  );

  test(
    'injected MockClient in fetchJmAlbumMetadata stays isolated from singleton cache',
    () async {
      var singletonPublishCalls = 0;
      var injectedPublishCalls = 0;

      setJmHttpClientFactoryForTest(() {
        return MockClient((request) async {
          if (request.url.host == 'jmcomicgo.org') {
            singletonPublishCalls++;
            return http.Response(_publishPageHtml, 200);
          }
          return http.Response('not found', 404);
        });
      });

      // Populate singleton cache.
      final cached = await defaultJmPublishPageHostProvider();
      expect(cached, <String>['18comic-dynamic.org']);
      expect(singletonPublishCalls, 1);

      // Call fetchJmAlbumMetadata with an injected MockClient -> must NOT use singleton cache.
      final injectedClient = MockClient((request) async {
        if (request.url.host == 'jmcomicgo.org') {
          injectedPublishCalls++;
          return http.Response(
            '<div class="international"><span>18comic-isolated.org</span></div>',
            200,
          );
        }
        if (request.url.host == '18comic-isolated.org' &&
            request.url.path == '/album/999001/') {
          return http.Response(
            '<html><body><h1 id="book-name">分離テスト</h1></body></html>',
            200,
            headers: const {'content-type': 'text/html; charset=utf-8'},
          );
        }
        return http.Response('not found', 404);
      });

      final metadata = await fetchJmAlbumMetadata(
        '999001',
        client: injectedClient,
      );
      expect(metadata.title, '分離テスト');
      expect(injectedPublishCalls, 1);
      expect(singletonPublishCalls, 1);
    },
  );
}
