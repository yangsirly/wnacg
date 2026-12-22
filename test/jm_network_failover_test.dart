import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/jm_bridge.dart';
import 'package:wnacg/backend/jm_host_discovery.dart';

const _a = 'jm-a.example.test';
const _b = 'jm-b.example.test';
const _c = 'jm-c.example.test';

http.Response _htmlResponse(String html, [int statusCode = 200]) =>
    http.Response.bytes(
      utf8.encode(html),
      statusCode,
      headers: const {'content-type': 'text/html; charset=utf-8'},
    );

http.Response _page(String title) => _htmlResponse(
  '<html><body><h1 id="book-name">$title</h1></body></html>',
);

class _StreamClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest) handler;
  _StreamClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => handler(request);
}

http.StreamedResponse _streamPage(String title) => http.StreamedResponse(
  Stream<List<int>>.value(utf8.encode('<h1 id="book-name">$title</h1>')), 200,
);

void main() {
  group('cookie-less JM failover', () {
    test('continues after a transient client disconnect', () async {
      final hosts = <String>[];
      final client = MockClient((request) async {
        hosts.add(request.url.host);
        if (request.url.host == _a) throw http.ClientException('disconnected');
        return _page('Available mirror');
      });

      final metadata = await fetchJmAlbumMetadata(
        '12345',
        client: client,
        allowedHosts: const [_a, _b],
      );
      expect(metadata.title, 'Available mirror');
      expect(hosts, const [_a, _b]);
    });

    test('bounds a delayed discovery provider and proceeds to static host', () async {
      final hosts = <String>[];
      final client = MockClient((request) async {
        hosts.add(request.url.host);
        return _page('Static after discovery timeout');
      });

      final metadata = await fetchJmAlbumMetadata(
        '12345',
        client: client,
        allowedHosts: const [_a],
        timeout: const Duration(milliseconds: 400),
        hostProvider: () => Completer<List<String>>().future,
      );
      expect(metadata.title, 'Static after discovery timeout');
      expect(hosts, const [_a]);
    });

    test('does not request a redirect target twice across candidates', () async {
      final hosts = <String>[];
      final client = MockClient((request) async {
        hosts.add(request.url.host);
        if (request.url.host == _a) {
          return http.Response('', 301, headers: const {
            'location': 'https://$_b/album/12345/',
          });
        }
        if (request.url.host == _b) return http.Response('offline', 503);
        return _page('Third mirror');
      });

      final metadata = await fetchJmAlbumMetadata(
        '12345',
        client: client,
        allowedHosts: const [_a, _b, _c],
      );
      expect(metadata.title, 'Third mirror');
      expect(hosts, const [_a, _b, _c]);
    });

    for (final failure in <Exception>[
      const SocketException('synthetic socket failure'),
      const HandshakeException('synthetic TLS failure'),
      TimeoutException('synthetic timeout'),
      http.ClientException('synthetic client failure'),
    ]) {
      test('continues after ${failure.runtimeType}', () async {
        final hosts = <String>[];
        final client = _StreamClient((request) async {
          hosts.add(request.url.host);
          if (request.url.host == _a) throw failure;
          return _streamPage('Recovered album');
        });
        final result = await fetchJmAlbumMetadata('12345', client: client,
            allowedHosts: const [_a, _b]);
        expect(result.title, 'Recovered album');
        expect(hosts, const [_a, _b]);
      });
    }

    test('stream disconnect cancels failed body then uses next host', () async {
      var cancelled = false;
      final broken = StreamController<List<int>>(
        onCancel: () { cancelled = true; },
      );
      addTearDown(broken.close);
      final client = _StreamClient((request) async {
        if (request.url.host == _a) {
          broken.add(utf8.encode('<h1 id="book-name">unfinished'));
          broken.addError(http.ClientException('synthetic stream failure'));
          return http.StreamedResponse(broken.stream, 200);
        }
        return _streamPage('After disconnect');
      });
      final result = await fetchJmAlbumMetadata('12345', client: client,
          allowedHosts: const [_a, _b]);
      expect(result.title, 'After disconnect');
      expect(cancelled, isTrue);
    });

    test('send timeout reserves another route and cancels late response', () async {
      final pending = Completer<http.StreamedResponse>();
      var cancelled = false;
      final lateBody = StreamController<List<int>>(
        onCancel: () { cancelled = true; },
      );
      addTearDown(lateBody.close);
      final client = _StreamClient((request) async {
        if (request.url.host == _a) return pending.future;
        return _streamPage('After timeout');
      });
      final result = await fetchJmAlbumMetadata('12345', client: client,
          allowedHosts: const [_a, _b], timeout: const Duration(milliseconds: 300));
      expect(result.title, 'After timeout');
      pending.complete(http.StreamedResponse(lateBody.stream, 200));
      await Future<void>.delayed(Duration.zero);
      expect(cancelled, isTrue);
    });

    test('absolute body deadline defeats slow drip and cancels subscription', () async {
      Timer? timer;
      var cancelled = false;
      final drip = StreamController<List<int>>();
      drip.onListen = () {
        timer = Timer.periodic(const Duration(milliseconds: 5), (_) {
          drip.add(const [32]);
        });
      };
      drip.onCancel = () { cancelled = true; timer?.cancel(); };
      addTearDown(() async { timer?.cancel(); await drip.close(); });
      final client = _StreamClient((request) async => request.url.host == _a
          ? http.StreamedResponse(drip.stream, 200)
          : _streamPage('After slow drip'));
      final clock = Stopwatch()..start();
      final result = await fetchJmAlbumMetadata('12345', client: client,
          allowedHosts: const [_a, _b], timeout: const Duration(milliseconds: 300));
      expect(result.title, 'After slow drip');
      expect(cancelled, isTrue);
      expect(clock.elapsed, lessThan(const Duration(seconds: 1)));
    });

    test('all hanging routes finish within the one overall budget', () async {
      final hosts = <String>[];
      final client = _StreamClient((request) {
        hosts.add(request.url.host);
        return Completer<http.StreamedResponse>().future;
      });
      final clock = Stopwatch()..start();
      await expectLater(fetchJmAlbumMetadata('12345', client: client,
          allowedHosts: const [_a, _b], timeout: const Duration(milliseconds: 300)),
          throwsA(isA<JmBridgeException>()));
      expect(hosts, const [_a, _b]);
      expect(clock.elapsed, lessThan(const Duration(seconds: 1)));
    });

    for (final status in [301, 404, 500]) {
      test('cancels unused $status body without waiting for any bytes', () async {
        var cancelled = false;
        final neverEnds = StreamController<List<int>>(
          onCancel: () { cancelled = true; },
        );
        addTearDown(neverEnds.close);
        final client = _StreamClient((request) async {
          if (request.url.host == _a) {
            return http.StreamedResponse(neverEnds.stream, status,
                headers: const {'location': 'https://$_b/album/12345/'});
          }
          return _streamPage('No body drain');
        });
        final result = await fetchJmAlbumMetadata('12345', client: client,
            allowedHosts: const [_a, _b]);
        expect(result.title, 'No body drain');
        expect(cancelled, isTrue);
      });
    }

    test('oversized success body is cancelled before static fallback', () async {
      var cancelled = false;
      final oversized = StreamController<List<int>>(
        onCancel: () { cancelled = true; },
      );
      addTearDown(oversized.close);
      final client = _StreamClient((request) async {
        if (request.url.host == _a) {
          oversized.add(List<int>.filled(defaultJmMaxResponseBytes + 1, 32));
          return http.StreamedResponse(oversized.stream, 200);
        }
        return _streamPage('Bounded fallback');
      });
      final result = await fetchJmAlbumMetadata('12345', client: client,
          allowedHosts: const [_a, _b]);
      expect(result.title, 'Bounded fallback');
      expect(cancelled, isTrue);
    });

    test('duplicate redirects count actual distinct hosts and challenges', () async {
      const alias = 'jm-d.example.test';
      final hosts = <String>[];
      final client = MockClient((request) async {
        hosts.add(request.url.host);
        if (request.url.host == _b) {
          return http.Response('', 403, headers: const {'cf-mitigated': 'challenge'});
        }
        return http.Response('', 301, headers: const {
          'location': 'https://$_b/album/12345/',
        });
      });
      await expectLater(fetchJmAlbumMetadata('12345', client: client,
          allowedHosts: const [_a, _b, _c, alias]),
          throwsA(isA<JmBridgeChallengeException>()
            .having((e) => e.statusCode, 'status', 403)
            .having((e) => e.message, 'count', contains('已尝试 4 个'))
            .having((e) => e.message, 'challenge count', contains('其中 1 个'))));
      expect(hosts, const [_a, _b, _c, alias]);
    });

    for (final path in ['/', '/search?search_query=12345', '/album/999/',
      '/album/12345/?next=/', '/album/12345/#top', '/error',
      '/album/%31%32%33%34%35/', '/album/12345/?',
    ]) {
      test('rejects non-album or trick redirect $path before sending it', () async {
        final urls = <Uri>[];
        final client = MockClient((request) async {
          urls.add(request.url);
          if (request.url.host == _a) {
            return http.Response('', 302, headers: {'location': 'https://$_b$path'});
          }
          return _page('Correct route only');
        });
        final result = await fetchJmAlbumMetadata('12345', client: client,
            allowedHosts: const [_a, _b]);
        expect(result.title, 'Correct route only');
        expect(urls, [Uri.https(_a, '/album/12345/'), Uri.https(_b, '/album/12345/')]);
      });
    }

    for (final location in [
      'https://user@$_b/album/12345/',
      'https://$_b:443/album/12345/',
      'https://$_b:8443/album/12345/',
      'https://%6am-b.example.test/album/12345/',
      'https://jmcomic-unadvertised.site/album/12345/',
      'https://jmcomicvv.site/album/12345/',
      'http://$_b/album/12345/',
    ]) {
      test('rejects unsafe redirect authority $location but still fails over', () async {
        final hosts = <String>[];
        final client = MockClient((request) async {
          hosts.add(request.url.host);
          return request.url.host == _a
              ? http.Response('', 301, headers: {'location': location})
              : _page('Safe fallback');
        });
        final result = await fetchJmAlbumMetadata('12345', client: client,
            allowedHosts: const [_a, _b]);
        expect(result.title, 'Safe fallback');
        expect(hosts, const [_a, _b]);
      });
    }

    test('publication 301 and snapshot routes never request publication albums', () async {
      final urls = <Uri>[];
      final client = MockClient((request) async {
        urls.add(request.url);
        expect(request.headers.containsKey('cookie'), isFalse);
        expect(request.headers.containsKey('authorization'), isFalse);
        expect(request.headers.containsKey('referer'), isFalse);
        if (request.url.host == 'jmcomicgo.org') {
          expect(request.url.path, '/');
          return http.Response('', 301, headers: const {
            'location': 'https://jmcomicvv.site/',
          });
        }
        if (request.url.host == 'jmcomicvv.site') {
          expect(request.url.path, '/');
          return _htmlResponse('''
<title>发布页</title><link rel="canonical" href="https://jmcomicvv.site/">
<main><div class="international"><span>https://18comic.vip</span></div>
<div class="southeast_asia"><span>jmcomic-zzz.one</span><span>jmcomic-zzz.org</span></div>
<div class="china"><span>https://comic18j-fufi.com</span></div>
<div class="first_line"><span>https://comic18j-bubu.com</span></div>
<div class="second_line"><span>https://comic18j-kiki.com</span></div>
<div class="app"><span>https://jmcomic-app.site</span></div></main>
''');
        }
        return _page('Advertised album');
      });
      final result = await fetchJmAlbumMetadata('12345', client: client);
      expect(result.sourceUri?.host, '18comic.vip');
      expect(urls, [Uri.parse(defaultJmPublishPageUrl),
        Uri.parse('https://jmcomicvv.site/'), Uri.parse('https://18comic.vip/album/12345/')]);
    });

    test('publication host is forbidden even in an explicit allowlist', () async {
      final client = MockClient((_) async => fail('Must not send any request'));
      await expectLater(fetchJmAlbumMetadata('12345', client: client,
          allowedHosts: const ['jmcomicvv.site']),
          throwsA(isA<JmBridgeHostNotAllowedException>()));
    });

    test('preserves album canonical, og:url, plain h1 and suffix support', () async {
      final client = MockClient((_) async => _htmlResponse('''
<link rel="canonical" href="/album/12345">
<meta property="og:url" content="https://$_a/album/12345/">
<h1>Legitimate title - 禁漫天堂</h1>
<div class="tag-block">作者：<a>Fixture author</a></div>
'''));
      final result = await fetchJmAlbumMetadata('12345', client: client,
          allowedHosts: const [_a]);
      expect(result.title, 'Legitimate title');
      expect(result.author, 'Fixture author');
    });

    for (final html in [
      '<title>Generic marketing landing</title>',
      '<title>Search results - 禁漫天堂</title>',
      '<h1 id="book-name">404 Not Found</h1>',
      '<h1 id="book-name">首页</h1>',
      '<link rel="canonical" href="/"><h1 id="book-name">Wrong home</h1>',
      '<link rel="canonical" href="/album/999/"><h1 id="book-name">Wrong id</h1>',
      '<meta property="og:url" content="/search"><h1 id="book-name">Wrong search</h1>',
      '<title>Just a moment...</title><h1 id="book-name">Challenge</h1>',
    ]) {
      test('rejects non-album 200 shape ${html.hashCode}', () async {
        final client = MockClient((request) async => request.url.host == _a
            ? _htmlResponse(html) : _page('Verified fallback'));
        final result = await fetchJmAlbumMetadata('12345', client: client,
            allowedHosts: const [_a, _b]);
        expect(result.title, 'Verified fallback');
      });
    }

    test('rejects generic HTTP 200 pages and falls back', () async {
      final hosts = <String>[];
      final client = MockClient((request) async {
        hosts.add(request.url.host);
        if (request.url.host == _a) return _page('Home');
        return _page('Real album title');
      });

      final metadata = await fetchJmAlbumMetadata(
        '12345',
        client: client,
        allowedHosts: const [_a, _b],
      );
      expect(metadata.title, 'Real album title');
      expect(hosts, const [_a, _b]);
    });
  });
}
