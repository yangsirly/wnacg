import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart';
import 'package:wnacg/backend/home.dart';
import 'package:wnacg/backend/jm_bridge.dart';
import 'package:wnacg/backend/jm_id_lookup.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';

const String _siteOrigin = 'https://www.wnacg.buzz';
final Uri _siteBase = Uri.parse('$_siteOrigin/');

final Uint8List _oneByOnePng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8A'
  'AQUBAScY42YAAAAASUVORK5CYII=',
);

http.Response _htmlResp(
  String body, {
  int statusCode = 200,
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: <String, String>{
      'content-type': 'text/html; charset=utf-8',
      ...headers,
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    site.clearObservedSiteImageHostsForTest();
    resetJmIdLookupForTest();
  });

  group('P1-1: Mobile homepage HTML and empty mobile list containers', () {
    test('parseHomePageHtml parses mobile imgBox and UpdateList sections', () {
      const mobileHomeHtml = '''
<html><body>
  <div class="imgBox">
    <div class="Sub_H2">
      <span class="Title">最新更新</span>
      <a class="more" href="/albums.html">更多</a>
    </div>
    <ul class="col_3_2">
      <li>
        <a class="ImgA" href="/photos-index-aid-101.html">
          <img src="//t1.wnimg2.cfd/data/t/101.webp" />
        </a>
        <a class="txtA">移動首頁作品甲</a>
        <span class="info">28張圖片，創建於2026-02-01</span>
      </li>
      <li>
        <a class="ImgA" href="https://other.example.org/photos-index-aid-999.html">
          <img src="//t1.wnimg2.cfd/data/t/999.webp" />
        </a>
        <a class="txtA">跨站忽略</a>
      </li>
    </ul>
  </div>
  <div class="Sub_H2">同人誌 <a href="/albums-index-cate-1.html">更多</a></div>
  <div class="UpdateList">
    <div class="itemBox">
      <div class="itemImg">
        <a title="移動榜單作品乙" href="/photos-index-aid-202.html">
          <img src="//t2.wnimg2.cfd/data/t/202.webp" />
        </a>
      </div>
      <div class="itemTxt"><p class="txtItme">共40張</p></div>
    </div>
  </div>
</body></html>
''';
      final result = parseHomePageHtml(mobileHomeHtml, baseUri: _siteBase);
      expect(result.sections, hasLength(2));

      final first = result.sections[0];
      expect(first.id, 'latest');
      expect(first.title, '最新更新');
      expect(first.morePath, '/albums.html');
      expect(first.cateId, '');
      expect(first.items, hasLength(1));
      expect(first.items.single.comic.id, 101);
      expect(first.items.single.comic.title, '移動首頁作品甲');
      expect(
        first.items.single.comic.cover,
        'https://t1.wnimg2.cfd/data/t/101.webp',
      );
      expect(first.items.single.subtitle, '28張圖片，創建於2026-02-01');

      final second = result.sections[1];
      expect(second.id, 'cate-1');
      expect(second.title, '同人誌');
      expect(second.morePath, '/albums-index-cate-1.html');
      expect(second.cateId, '1');
      expect(second.items, hasLength(1));
      expect(second.items.single.comic.id, 202);
      expect(second.items.single.comic.title, '移動榜單作品乙');
    });

    test('empty mobile list containers return empty result without SiteParseException', () {
      const emptyContainers = <String>[
        '<div class="imgBox"><ul id="classify_container"></ul></div>',
        '<div class="imgBox"><ul class="col_3_2"></ul></div>',
        '<div class="UpdateList"></div>',
      ];
      for (final html in emptyContainers) {
        final result = site.parseComicListHtml(
          html,
          baseUri: _siteBase,
          pageNumber: 1,
          isSearchPage: false,
        );
        expect(result.comics, isEmpty, reason: html);
        expect(result.maxPage, 1, reason: html);
      }
    });
  });

  group('P1-2: JM same-host redirects', () {
    test('jm_id_lookup follows same-host 301 redirect and blocks loops/disallowed hosts', () async {
      final storage = <String, String>{};
      final requests = <Uri>[];
      final host = defaultJmMetadataHosts.first;
      final client = MockClient((request) async {
        requests.add(request.url);
        if (request.url.host != host) {
          return http.Response('', 503);
        }
        if (request.url.path == '/search/photos') {
          return http.Response(
            '',
            301,
            headers: <String, String>{
              'location': '/search/photos/?${request.url.query}',
            },
          );
        }
        return _htmlResp(
          '<div class="list-col">'
          '<a href="/album/554433/slug" title="SpringTrip - 禁漫天堂"></a>'
          '</div>',
        );
      });
      addTearDown(client.close);

      configureJmIdLookupForTest(
        loadProperty: (key) async => storage[key] ?? '',
        saveProperty: (key, value) async => storage[key] = value,
        client: client,
        hostProvider: () async => <String>[host],
      );

      final resolved = await resolveJmIdForComicInBackground(
        comicId: 3001,
        title: 'SpringTrip',
      );
      expect(resolved, '554433');
      expect(requests.map((u) => u.path), ['/search/photos', '/search/photos/']);

      // True URL loop must still fail without infinite recursion.
      resetJmIdLookupForTest();
      final loopRequests = <Uri>[];
      final loopClient = MockClient((request) async {
        loopRequests.add(request.url);
        final nextPath = request.url.path == '/search/photos'
            ? '/search/photos/'
            : '/search/photos';
        return http.Response(
          '',
          302,
          headers: <String, String>{'location': '$nextPath?${request.url.query}'},
        );
      });
      addTearDown(loopClient.close);

      configureJmIdLookupForTest(
        loadProperty: (_) async => '',
        saveProperty: (_, _) async {},
        client: loopClient,
        hostProvider: () async => <String>[host],
      );
      final loopResult = await resolveJmIdForComicInBackground(
        comicId: 3002,
        title: 'SpringTrip',
      );
      expect(loopResult, isNull);
      expect(
        loopRequests.where((u) => u.host == host).length,
        2,
      );

      // Disallowed redirect host must still be rejected.
      resetJmIdLookupForTest();
      final evilRequests = <Uri>[];
      final evilClient = MockClient((request) async {
        evilRequests.add(request.url);
        return http.Response(
          '',
          302,
          headers: const <String, String>{
            'location': 'https://evil.example.net/search/photos?search_query=x',
          },
        );
      });
      addTearDown(evilClient.close);

      configureJmIdLookupForTest(
        loadProperty: (_) async => '',
        saveProperty: (_, _) async {},
        client: evilClient,
        hostProvider: () async => <String>[host],
      );
      final evilResult = await resolveJmIdForComicInBackground(
        comicId: 3003,
        title: 'SpringTrip',
      );
      expect(evilResult, isNull);
      expect(evilRequests.any((u) => u.host == 'evil.example.net'), isFalse);
    });

    test('jm_bridge follows same-host 301 redirect and blocks loops/disallowed hosts', () async {
      const host = 'jm-a.example.test';
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        if (request.url.path == '/album/123456/') {
          return http.Response(
            '',
            301,
            headers: const <String, String>{'location': '/album/123456'},
          );
        }
        return _htmlResp('''
<html><head>
  <link rel="canonical" href="https://$host/album/123456" />
</head><body>
  <h1 id="book-name">同域重定向標題</h1>
</body></html>
''');
      });
      addTearDown(client.close);

      final meta = await fetchJmAlbumMetadata(
        '123456',
        client: client,
        allowedHosts: const <String>[host],
      );
      expect(meta.jmId, '123456');
      expect(meta.title, '同域重定向標題');
      expect(requests.map((u) => u.path), ['/album/123456/', '/album/123456']);

      // True URL loop must throw.
      final loopClient = MockClient((request) async {
        final next = request.url.path == '/album/123456/'
            ? '/album/123456'
            : '/album/123456/';
        return http.Response(
          '',
          302,
          headers: <String, String>{'location': next},
        );
      });
      addTearDown(loopClient.close);

      await expectLater(
        fetchJmAlbumMetadata(
          '123456',
          client: loopClient,
          allowedHosts: const <String>[host],
        ),
        throwsA(isA<JmBridgeException>()),
      );

      // Disallowed redirect host must throw JmBridgeHostNotAllowedException.
      final evilClient = MockClient(
        (_) async => http.Response(
          '',
          302,
          headers: const <String, String>{
            'location': 'https://evil.example.net/album/123456/',
          },
        ),
      );
      addTearDown(evilClient.close);

      await expectLater(
        fetchJmAlbumMetadata(
          '123456',
          client: evilClient,
          allowedHosts: const <String>[host],
        ),
        throwsA(isA<JmBridgeHostNotAllowedException>()),
      );
    });
  });

  group('P1-3: Runtime observed site image CDN host allowlist', () {
    test('registers observed CDN host from official HTML and allows cacheImage without cookies', () async {
      final root = await Directory.systemTemp.createTemp('wnacg_cdn_reg_');
      addTearDown(() async {
        resetImageCacheForTest();
        await closeStorage();
        if (await root.exists()) {
          await root.delete(recursive: true);
        }
      });
      await initStorage(root: root.path);

      final recordedHeaders = <Map<String, List<String>>>[];
      resetImageCacheForTest();
      configureImageCacheForTest(
        httpClientFactory: () => _CapturingPngHttpClient(recordedHeaders),
        connectionTimeout: const Duration(seconds: 5),
        requestTimeout: const Duration(seconds: 5),
      );

      final allowed = site.deriveAllowedImageSiteDomains('www.wnacg.buzz');
      const newCdnHost = 't1.wnimg3.example';
      const newCdnUrl = 'https://$newCdnHost/data/img.png';

      // Before observing official HTML, the new CDN host is rejected.
      expect(site.isAllowedSiteImageHost(newCdnHost, allowed), isFalse);
      await expectLater(
        cacheImage(host: _siteOrigin, url: newCdnUrl),
        throwsA(isA<ImageCacheException>()),
      );

      // Parse official HTML (including >= 32 KiB payload to verify isolate return path).
      final padding = ' ' * (site.defaultSiteHtmlIsolateOffloadBytes + 512);
      final homeClient = MockClient(
        (_) async => _htmlResp('''
<html><body>$padding
  <div class="imgBox">
    <div class="Sub_H2"><span class="Title">最新更新</span></div>
    <ul class="col_3_2">
      <li>
        <a class="ImgA" href="/photos-index-aid-501.html">
          <img src="$newCdnUrl" />
        </a>
        <a class="txtA">新圖床測試</a>
      </li>
    </ul>
  </div>
</body></html>
'''),
      );
      addTearDown(homeClient.close);

      final home = await fetchHomePage(host: _siteOrigin, client: homeClient);
      expect(home.sections.single.items.single.comic.cover, newCdnUrl);

      // Now the observed CDN host is allowed by site_frontend and cache.dart.
      expect(site.isAllowedSiteImageHost(newCdnHost, allowed), isTrue);
      final cached = await cacheImage(host: _siteOrigin, url: newCdnUrl);
      expect(cached.width, 1);
      expect(cached.height, 1);
      expect(recordedHeaders, hasLength(1));
      expect(
        recordedHeaders.single.keys.map((k) => k.toLowerCase()),
        isNot(contains('cookie')),
      );

      // Unobserved third-party host, private IP, and non-HTTPS remain rejected.
      for (final badUrl in const <String>[
        'https://unobserved.other.example/img.png',
        'https://127.0.0.1/img.png',
        'https://192.168.1.10/img.png',
        'http://$newCdnHost/img.png',
        'https://user:pass@$newCdnHost/img.png',
      ]) {
        await expectLater(
          cacheImage(host: _siteOrigin, url: badUrl),
          throwsA(isA<ImageCacheException>()),
          reason: 'Expected ImageCacheException for $badUrl',
        );
      }
    });

    test('registerObservedSiteImageHost rejects unsafe inputs and bounds capacity to 32', () {
      for (final bad in const <String>[
        '',
        '127.0.0.1',
        '192.168.0.1',
        '10.0.0.1',
        'localhost',
        'a.local',
        'a.localhost',
        'a.internal',
        'http://t1.wnimg3.example/img.png',
        'https://user:pass@t1.wnimg3.example/img.png',
        'https://t1.wnimg3.example:8443/img.png',
        'javascript:alert(1)',
        'data:image/png;base64,AAAA',
      ]) {
        expect(
          site.registerObservedSiteImageHost(bad),
          isFalse,
          reason: 'Must reject "$bad"',
        );
      }
      expect(site.observedSiteImageHostsSnapshot(), isEmpty);

      for (var i = 0; i < 40; i++) {
        expect(
          site.registerObservedSiteImageHost('https://cdn$i.wnimg3.example/a.png'),
          isTrue,
        );
      }
      final snapshot = site.observedSiteImageHostsSnapshot();
      expect(snapshot.length, 32);
      expect(snapshot.contains('cdn0.wnimg3.example'), isFalse);
      expect(snapshot.contains('cdn39.wnimg3.example'), isTrue);
    });
  });
}

class _CapturingPngHttpClient implements HttpClient {
  final List<Map<String, List<String>>> recordedHeaders;

  _CapturingPngHttpClient(this.recordedHeaders);

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  int? maxConnectionsPerHost;

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async =>
      _CapturingRequest(url, recordedHeaders);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CapturingRequest implements HttpClientRequest {
  @override
  final Uri uri;
  final List<Map<String, List<String>>> recordedHeaders;
  final _SimpleHeaders _headers = _SimpleHeaders();

  _CapturingRequest(this.uri, this.recordedHeaders);

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  HttpHeaders get headers => _headers;

  @override
  Future<HttpClientResponse> close() async {
    recordedHeaders.add(_headers.snapshot());
    return _PngResponse();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SimpleHeaders implements HttpHeaders {
  final Map<String, List<String>> _map = <String, List<String>>{};

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _map[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  List<String>? operator [](String name) => _map[name.toLowerCase()];

  Map<String, List<String>> snapshot() =>
      Map<String, List<String>>.from(_map);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PngResponse extends Stream<List<int>> implements HttpClientResponse {
  final _SimpleHeaders _headers = _SimpleHeaders()
    ..set(HttpHeaders.contentTypeHeader, 'image/png');

  @override
  int get statusCode => HttpStatus.ok;

  @override
  int get contentLength => _oneByOnePng.length;

  @override
  HttpHeaders get headers => _headers;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_oneByOnePng).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
