import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/jm_bridge.dart';
import 'package:wnacg/backend/jm_host_discovery.dart';

http.Response _htmlResponse(
  String html, {
  int statusCode = 200,
  Map<String, String> headers = const {'content-type': 'text/html; charset=utf-8'},
}) {
  return http.Response.bytes(
    utf8.encode(html),
    statusCode,
    headers: headers,
  );
}

void main() {
  tearDown(() {
    resetDefaultJmHostDiscoveryCache();
    setJmBridgeHttpClient(null);
  });

  group('normalizeJmDynamicHost', () {
    test('accepts strict JM-brand DNS hostnames', () {
      for (final host in const [
        '18comic.vip',
        '18comic.org',
        'www.18comic.vip',
        'comic18j.com',
        'comic18j-fufi.com',
        'comic18j-bubu.com',
        'comic18j-kiki.com',
        'www.comic18j-fufi.com',
        'jmcomic.me',
        'jmcomic1.me',
        'jmcomic2.onl',
        'jmcomicvv2.site',
        'jmcomic-zzz.one',
        'jmcomic-zzz.org',
        'jm-comic.club',
        'jm-comic1.cc',
        'jm18c-tw.club',
        'jm1234.cc',
        '  JMCOMIC1.ME  ',
      ]) {
        expect(isValidJmDynamicHost(host), isTrue, reason: 'Expected valid: $host');
      }
    });

    test('rejects publish hosts, spoofed domains, IPs, ports, userinfo, and paths', () {
      for (final bad in const [
        '',
        'jmcomicgo.org',
        'www.jmcomicgo.org',
        'jm365.work',
        'www.jm365.work',
        'jmcomicvv.site',
        'www.jmcomicvv.site',
        'evil.example.test',
        '18comic.evil.com',
        'comic18j.evil.com',
        'evil-comic18j.com',
        'jmcomic.attacker.org',
        'jmcomicvv.evil.com',
        'evil-jmcomicvv.site',
        'eviljmcomic.site',
        'jmcomicabcde.site',
        'jmcomic12345.site',
        'jmcomic-toolonglabel.site',
        'evil-18comic.com',
        'jm-uu.cc',
        'jm-uu.cc/ZNPJam',
        't.me',
        'discord.gg',
        's.blanmanager.com',
        'cdn.18comic.vip',
        'cdn.comic18j-fufi.com',
        'cdn.jmcomicvv.site',
        'api.jmcomicvv.site',
        'api.jmcomic.me',
        'a.b.18comic.vip',
        'a.b.comic18j-fufi.com',
        'a.b.jmcomicvv.site',
        '1.2.3.4',
        '[::1]',
        '18comic.vip:8443',
        'comic18j-fufi.com:8443',
        'jmcomicvv.site:8443',
        'user@18comic.vip',
        'user@comic18j-fufi.com',
        'user@jmcomicvv.site',
        '18comic.vip/album/1',
        'comic18j-fufi.com/album/1',
        'jmcomicvv.site/album/1',
        '18comic.vip?q=1',
        'jmcomicvv.site?q=1',
        '18comic.vip#top',
        'jmcomicvv.site#top',
        'comic18j-fufi.123',
        'jmcomicvv.123',
        'comic18j-toolonglabel.com',
        'bad host.vip',
        '.18comic.vip',
        '18comic.vip.',
        'jmcomicvv.site.',
        '18comic..vip',
        'jmcomicvv..site',
        'localhost',
      ]) {
        expect(isValidJmDynamicHost(bad), isFalse, reason: 'Expected rejected: $bad');
      }
    });
  });

  group('extractJmDynamicHostsFromHtml', () {
    test('extracts only explicit advertised route spans and deduplicates', () {
      const html = '''
<!doctype html>
<html>
<head>
  <link rel="canonical" href="https://jmcomic1.me/" />
  <meta property="og:url" content="https://jmcomic2.onl" />
  <script>var hidden = "https://jmcomic9.cc/";</script>
</head>
<body>
  <!-- https://jmcomic8.cc/ -->
  <p>Plain text mirror: https://jmcomic7.cc/ should be ignored.</p>
  <a href="https://jmcomic1.me/">Duplicate</a>
  <a href="https://jm-comic1.club/">Valid mirror</a>
  <a href="https://comic18j-fufi.com">Official comic18j mirror 1</a>
  <a href="https://comic18j-bubu.com/">Official comic18j mirror 2</a>
  <a href="https://comic18j-kiki.com/">Official comic18j mirror 3</a>
  <a href="https://jm-uu.cc/ZNPJam">App download link</a>
  <a href="https://t.me/+gYGHyVzaiFZhYTk1">Telegram link</a>
  <a href="https://discord.gg/V74p7HM">Discord link</a>
  <a href="https://s.blanmanager.com/QK82O">External iframe link</a>
  <div class="international"><span>https://18comic.vip</span><span>jmcomic1.me</span></div>
  <div class="app"><span>jmcomic2.onl</span></div>
  <a href="https://jmcomicgo.org/">Publish page itself</a>
  <a href="https://jm365.work/3YeBdF">Permanent redirect</a>
  <a href="https://evil.example.test/">Untrusted</a>
  <a href="https://18comic.evil.com/">Spoofed</a>
  <a href="https://comic18j.evil.com/">Spoofed comic18j</a>
  <a href="http://comic18j-fufi.com/">HTTP downgrade comic18j</a>
  <a href="https://comic18j-fufi.com:8443/">Non-default port comic18j</a>
  <a href="https://user@comic18j-fufi.com/">Userinfo comic18j</a>
  <a href="https://comic18j-fufi.com/album/123/">Non-root path comic18j</a>
  <a href="http://18comic.vip/">HTTP downgrade</a>
  <a href="https://18comic.vip:8443/">Non-default port</a>
  <a href="https://user@18comic.vip/">Userinfo</a>
  <a href="https://18comic.vip/album/123/">Non-root path</a>
  <a href="https://1.2.3.4/">IP literal</a>
  <a href="/relative/path">Relative</a>
</body>
</html>''';

      expect(
        extractJmDynamicHostsFromHtml(html),
        const [
          '18comic.vip',
          'jmcomic1.me',
        ],
      );
      expect(
        extractJmDynamicHostsFromHtml(html, maxHosts: 1),
        const ['18comic.vip'],
      );
    });

    test('extracts exact live publish-page web-route container spans including bare hosts', () {
      const liveSnapshot = '''
<meta charset="UTF-8"><meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>禁漫天堂發布頁-APP下載 回家的路</title>
<script async src="https://www.googletagmanager.com/gtag/js?id=G-SDZR7NL41W"></script>
<script>
  window.dataLayer = window.dataLayer || [];
  var ignored = "https://jmcomic9.cc";
</script>
<main class="snap-container">
  <div class="page main-content">
    <div class="wrap">
      <div>
        <p>國際通用網域</p><small>不支援日本/韓國路線</small>
        <div class="international"><span>https://18comic.vip</span>
</div>
      </div>
      <div>
        <p>東南亞路線建議使用</p>
        <div class="southeast_asia"><span>jmcomic-zzz.one</span>
<span>jmcomic-zzz.org</span>
</div>
      </div>
      <div>
        <p>內地網域</p><small>請使用Chrome瀏覽器開啟</small>
        <div class="china"><span>https://comic18j-fufi.com</span>
</div>
      </div>
      <div>
        <p>分流1</p>
        <div class="first_line"><span>https://comic18j-bubu.com</span>
</div>
      </div>
      <div>
        <p>分流2</p>
        <div class="second_line"><span>https://comic18j-kiki.com</span>
</div>
      </div>
      <div>
        <p>APP軟件下載!!!</p>
        <div class="app"><span>https://jm-uu.cc/ZNPJam</span>
</div>
      </div>
      <div>
        <p>如果地址無法打開，歡迎發送郵件告知:</p>
        <div class="email"><span><a href="/cdn-cgi/l/email-protection" class="__cf_email__">[email&#160;protected]</a></span>
</div>
      </div>
      <div>
        <p>或是直接到DC群或TG找管理員處理問題</p>
        <div class="discord"><span>discord.gg/V74p7HM</span>
<span>https://t.me/+gYGHyVzaiFZhYTk1</span>
</div>
      </div>
    </div>
  </div>
</main>
<script>document.addEventListener('DOMContentLoaded', () => {});</script>
<iframe src="https://s.blanmanager.com/QK82O" style="position:absolute;top:0;left:-1000px;pointer-events:none;border:0"></iframe>''';

      expect(
        extractJmDynamicHostsFromHtml(liveSnapshot),
        const [
          '18comic.vip',
          'jmcomic-zzz.one',
          'jmcomic-zzz.org',
          'comic18j-fufi.com',
          'comic18j-bubu.com',
          'comic18j-kiki.com',
        ],
      );
      expect(
        extractJmDynamicHostsFromHtml(liveSnapshot, maxHosts: 3),
        const [
          '18comic.vip',
          'jmcomic-zzz.one',
          'jmcomic-zzz.org',
        ],
      );
    });

    test('ignores valid-looking hosts outside explicit web-route containers and rejects unsafe route values', () {
      const html = '''
<main>
  <div class="app">
    <span>https://jm-uu.cc/ZNPJam</span>
    <span>jmcomic-app.cc</span>
  </div>
  <div class="discord">
    <span>discord.gg/V74p7HM</span>
    <span>https://jmcomic-dc.cc</span>
  </div>
  <div class="email">
    <span>jmcomic-mail.cc</span>
  </div>
  <div class="other">
    <span>https://jmcomic-other.cc</span>
  </div>
  <iframe src="https://jmcomic-frame.cc/">https://jmcomic-frame2.cc</iframe>
  <script>const mirror = "https://jmcomic-script.cc";</script>
  <div class="international">
    <span><script>const nested = "jmcomic-nested.cc";</script></span>
    <span><iframe>jmcomic-nested2.cc</iframe></span>
    <span>http://jmcomic-http.cc</span>
    <span>jmcomic-port.cc:8443</span>
    <span>user@jmcomic-user.cc</span>
    <span>jmcomic-path.cc/album/1</span>
    <span>https://jm-uu.cc/ZNPJam</span>
    <span>jmcomicgo.org</span>
    <span>18comic.evil.com</span>
    <span>jmcomic-zzz.one</span>
    <span>  https://jmcomic-zzz.one/  </span>
  </div>
</main>''';

      expect(
        extractJmDynamicHostsFromHtml(html),
        const ['jmcomic-zzz.one'],
      );
    });
  });

  group('JmPublishPageHostProvider', () {
    test('uses cookie-less HTTPS GET, follows safe redirect, and caches within TTL', () async {
      var now = DateTime.utc(2026, 12, 22, 1, 0, 0);
      final requests = <http.BaseRequest>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.host == 'jmcomicgo.org') {
          return http.Response('', 301, headers: const {
            'location': 'https://jmcomicvv.site/',
          });
        }
        if (request.url.host == 'jm365.work') {
          return http.Response(
            '',
            302,
            headers: const {'location': 'https://jmcomicvv.site/'},
          );
        }
        return _htmlResponse(
          '<div class="international"><span>jm-comic1.club</span></div>',
        );
      });

      final provider = JmPublishPageHostProvider(
        client: client,
        cacheTtl: const Duration(minutes: 15),
        clock: () => now,
      );

      final first = await provider();
      expect(first, const ['jm-comic1.club']);
      expect(requests, hasLength(2));
      for (final req in requests) {
        expect(req.method, 'GET');
        expect(req.url.scheme, 'https');
        expect(req.headers.containsKey('cookie'), isFalse);
        expect(req.headers.containsKey('authorization'), isFalse);
        expect(req.headers.containsKey('referer'), isFalse);
      }

      // Within TTL: no new HTTP requests.
      now = now.add(const Duration(minutes: 10));
      final cached = await provider();
      expect(cached, first);
      expect(requests, hasLength(2));

      // After TTL expiry: refetches cleanly.
      now = now.add(const Duration(minutes: 6));
      final refreshed = await provider();
      expect(refreshed, first);
      expect(requests, hasLength(4));
    });

    test('fails closed on challenge, untrusted redirect, and oversized response with negative TTL', () async {
      var now = DateTime.utc(2026, 12, 22, 1, 0, 0);
      var calls = 0;
      final client = MockClient((request) async {
        calls++;
        if (request.url.host == 'jmcomicgo.org') {
          return _htmlResponse(
            '<html><head><title>Just a moment...</title></head></html>',
            statusCode: 403,
            headers: const {
              'content-type': 'text/html; charset=utf-8',
              'cf-mitigated': 'challenge',
            },
          );
        }
        return http.Response(
          '',
          302,
          headers: const {'location': 'https://evil.example.test/'},
        );
      });

      final provider = JmPublishPageHostProvider(
        client: client,
        failureCacheTtl: const Duration(minutes: 1),
        clock: () => now,
      );

      expect(await provider(), isEmpty);
      expect(calls, 1);

      // Within failure TTL: does not hammer publish page.
      now = now.add(const Duration(seconds: 30));
      expect(await provider(), isEmpty);
      expect(calls, 1);

      // Oversized response also fails closed without throwing.
      final oversizedClient = MockClient((request) async {
        return _htmlResponse('a' * 2048);
      });
      final oversizedProvider = JmPublishPageHostProvider(
        client: oversizedClient,
        maxResponseBytes: 256,
      );
      expect(await oversizedProvider(), isEmpty);
    });

    test('follows trusted 301 publication redirect without using landing host as album host', () async {
      final seenUrls = <Uri>[];
      final client = MockClient((request) async {
        seenUrls.add(request.url);
        if (request.url.host == 'jmcomicgo.org') {
          return http.Response(
            '',
            301,
            headers: const {'location': 'https://jmcomicvv.site/'},
          );
        }
        return _htmlResponse(
          '<div class="international"><span>https://18comic.vip</span></div>'
          '<a href="https://jmcomic9.me/">link is not an advertisement</a>',
        );
      });

      final provider = JmPublishPageHostProvider(client: client);
      expect(await provider(), const ['18comic.vip']);
      expect(
        seenUrls,
        [
          Uri.parse('https://jmcomicgo.org/'),
          Uri.parse('https://jmcomicvv.site/'),
        ],
      );
    });

    test(
      'overrideClient neither reads nor populates provider cache or in-flight work',
      () async {
        final now = DateTime.utc(2026, 12, 22, 1, 0, 0);
        var defaultCalls = 0;
        final defaultInFlight = Completer<void>();
        final defaultStarted = Completer<void>();
        final defaultClient = MockClient((request) async {
          defaultCalls++;
          if (defaultCalls == 1) {
            if (!defaultStarted.isCompleted) defaultStarted.complete();
            await defaultInFlight.future;
          }
          return _htmlResponse(
            '<div class="international"><span>jm-comic1.club</span></div>',
          );
        });

        final provider = JmPublishPageHostProvider(
          client: defaultClient,
          cacheTtl: const Duration(minutes: 15),
          failureCacheTtl: const Duration(minutes: 1),
          clock: () => now,
        );

        // Failed overrideClient call must not populate failureCacheTtl.
        final failingOverride = MockClient((request) async {
          return _htmlResponse('blocked', statusCode: 503);
        });
        expect(await provider(overrideClient: failingOverride), isEmpty);

        // Successful overrideClient call must not populate provider cache.
        var overrideCalls = 0;
        final overrideClient = MockClient((request) async {
          overrideCalls++;
          return _htmlResponse(
            '<div class="international"><span>jmcomic9.me</span></div>',
          );
        });
        expect(
          await provider(overrideClient: overrideClient),
          const ['jmcomic9.me'],
        );
        expect(overrideCalls, 1);
        expect(defaultCalls, 0);

        // Concurrent default call and overrideClient call do not share _inFlight.
        final pendingDefault = provider();
        await defaultStarted.future;
        expect(
          await provider(overrideClient: overrideClient),
          const ['jmcomic9.me'],
        );
        expect(overrideCalls, 2);
        defaultInFlight.complete();
        expect(await pendingDefault, const ['jm-comic1.club']);
        expect(defaultCalls, 1);

        // Warm default cache is still bypassed by overrideClient and still served to default callers.
        expect(
          await provider(overrideClient: overrideClient),
          const ['jmcomic9.me'],
        );
        expect(overrideCalls, 3);
        expect(await provider(), const ['jm-comic1.club']);
        expect(defaultCalls, 1);
      },
    );
  });

  group('fetchJmAlbumMetadata dynamic discovery integration', () {
    test('tries newly discovered dynamic JM host before static fallback and never treats publish host as album host', () async {
      final seenHosts = <String>[];
      final client = MockClient((request) async {
        seenHosts.add(request.url.host);
        if (request.url.host == 'jmcomicgo.org') {
          return _htmlResponse(
            '<div class="international"><span>jmcomic9.me</span></div>'
            '<a href="https://jmcomicgo.org/">not a mirror advertisement</a>',
          );
        }
        if (request.url.host == 'jmcomic9.me') {
          return _htmlResponse(
            '<h1 id="book-name">Dynamic Mirror Title</h1>',
          );
        }
        return _htmlResponse('should not reach static host', statusCode: 500);
      });

      final metadata = await fetchJmAlbumMetadata(
        '427413',
        client: client,
      );
      expect(metadata.title, 'Dynamic Mirror Title');
      expect(metadata.sourceUri?.host, 'jmcomic9.me');
      expect(seenHosts, const ['jmcomicgo.org', 'jmcomic9.me']);
    });

    test('falls back to static allowlist when dynamic host fails or provider throws', () async {
      final seenHosts = <String>[];
      final client = MockClient((request) async {
        seenHosts.add(request.url.host);
        if (request.url.host == 'jmcomic9.me') {
          return _htmlResponse('error', statusCode: 502);
        }
        if (request.url.host == '18comic.vip') {
          return _htmlResponse('<h1 id="book-name">Static Host Title</h1>');
        }
        return _htmlResponse('error', statusCode: 500);
      });

      final fromStaticAfterDynamicFail = await fetchJmAlbumMetadata(
        '427413',
        client: client,
        hostProvider: () async => const [
          'jmcomicgo.org',
          'jm365.work',
          'evil.example.test',
          'jmcomic9.me',
        ],
      );
      expect(fromStaticAfterDynamicFail.title, 'Static Host Title');
      expect(seenHosts, const ['jmcomic9.me', '18comic.vip']);

      final thrownFallbackHosts = <String>[];
      final thrownClient = MockClient((request) async {
        thrownFallbackHosts.add(request.url.host);
        return _htmlResponse('<h1 id="book-name">Fallback Title</h1>');
      });
      final fromStaticAfterThrow = await fetchJmAlbumMetadata(
        '427413',
        client: thrownClient,
        hostProvider: () async => throw StateError('publish page down'),
      );
      expect(fromStaticAfterThrow.title, 'Fallback Title');
      expect(thrownFallbackHosts, const ['18comic.vip']);
    });

    test('blocks untrusted redirects from a newly discovered dynamic host', () async {
      final client = MockClient((request) async {
        return http.Response(
          '',
          302,
          headers: const {'location': 'https://evil.example.test/album/123/'},
        );
      });

      await expectLater(
        fetchJmAlbumMetadata(
          '123',
          client: client,
          hostProvider: () async => const ['jmcomic9.me'],
        ),
        throwsA(isA<JmBridgeHostNotAllowedException>()),
      );
    });
  });
}
