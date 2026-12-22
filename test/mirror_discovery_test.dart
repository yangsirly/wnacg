// Offline focused tests for dynamic mirror discovery using synthetic HTML
// fixtures only. No real network calls, cookies, credentials, or device access.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/mirror_discovery.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;

class _RejectNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test must not access network');
  }
}

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

const String _syntheticReleasePage = '''
<!doctype html>
<html>
<body>
  <section id="header">
    <h2>地址发布页</h2>
    <a href="https://wnacglink.com/">永久发布页</a>
    <a href="https://wnlink.ru/">备用发布页</a>
    <a href="https://wnacg01.link/">发布页1</a>
    <a href="https://wnacg02.link/">发布页2</a>
  </section>
  <section id="routes">
    <h2>最新可用网址</h2>
    <ul>
      <li><a href="https://WWW.Mirror-One.Example:443/">线路1</a></li>
      <li><a href="https://mirror-two.example/">线路2</a></li>
      <li><a href="https://www.mirror-one.example/">重复线路1</a></li>
      <li><a href="https://mirror-bad.example/path">带路径</a></li>
      <li><a href="https://mirror-bad.example/?ref=1">带查询</a></li>
      <li><a href="https://mirror-bad.example/#hash">带锚点</a></li>
      <li><a href="https://user:pass@mirror-bad.example/">带凭据</a></li>
      <li><a href="http://mirror-http.example/">非HTTPS</a></li>
      <li><a href="https://mirror-port.example:8443/">非443</a></li>
      <li><a href="https://1.2.3.4/">IPv4</a></li>
      <li><a href="https://[::1]/">IPv6</a></li>
      <li><a href="https://localhost/">localhost</a></li>
      <li><a href="https://sub.wnacglink.com/">发布页子域</a></li>
      <li><a href="https://t.me/synthetic_group">Telegram群</a></li>
      <li><a href="mailto:support@synthetic.example">联系邮箱</a></li>
      <li><a href="https://download.synthetic.example/app.apk" download>APK下载</a></li>
    </ul>
  </section>
  <section id="downloads">
    <h2>客户端下载</h2>
    <ul>
      <li><a href="https://apk-only.example/">不应该出现的APK区块域名</a></li>
    </ul>
  </section>
  <section id="contact">
    <h2>Telegram 与联系邮箱</h2>
    <a href="https://telegram-only.example/">不应该出现的TG区块域名</a>
  </section>
</body>
</html>
''';

void main() {
  HttpOverrides? previousOverrides;

  setUpAll(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetworkOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = previousOverrides;
  });

  group('normalizeMirrorOrigin', () {
    test('canonicalizes valid public HTTPS origins', () {
      expect(
        normalizeMirrorOrigin('  HTTPS://WWW.Mirror-A.Example:443/  '),
        'https://www.mirror-a.example',
      );
      expect(
        normalizeMirrorOrigin('https://mirror-b.example'),
        'https://mirror-b.example',
      );
    });

    test('rejects unsafe, non-canonical, local, IP, and release domains', () {
      const rejected = <String>[
        '',
        'http://mirror.example/',
        'https://user:pass@mirror.example/',
        'https://mirror.example/some/path',
        'https://mirror.example/?q=1',
        'https://mirror.example/#frag',
        'https://mirror.example:8443/',
        'https://127.0.0.1/',
        'https://192.168.1.1/',
        'https://[::1]/',
        'https://localhost/',
        'https://mirror.local/',
        'https://mirror.internal/',
        'https://wnacglink.com/',
        'https://wnacglink.net/',
        'https://sub.wnacglink.com/',
        'https://wnlink.ru/',
        'https://wnacg01.link/',
        'https://wnacg02.link/',
        'https://t.me/',
        'https://telegram.org/',
        'https://mirror.example/a\nb',
      ];
      for (final raw in rejected) {
        expect(normalizeMirrorOrigin(raw), isNull, reason: 'should reject $raw');
      }
    });
  });

  group('parseReleasePageMirrors', () {
    test('extracts only validated mirrors from latest-routes section', () {
      final mirrors = parseReleasePageMirrors(_syntheticReleasePage);
      expect(mirrors, <String>[
        'https://www.mirror-one.example',
        'https://mirror-two.example',
      ]);
    });

    test('supports flat sibling headings and stops at next heading', () {
      const flatHtml = '''
<!doctype html><html><body>
  <h2>Latest Available Mirrors</h2>
  <ul>
    <li><a href="https://alpha.example/">Alpha</a></li>
    <li><a href="https://beta.example/">Beta</a></li>
  </ul>
  <h2>APK Download</h2>
  <ul>
    <li><a href="https://gamma.example/">Should ignore</a></li>
  </ul>
</body></html>
''';
      expect(parseReleasePageMirrors(flatHtml), <String>[
        'https://alpha.example',
        'https://beta.example',
      ]);
    });

    test('fails closed when no latest-routes section exists', () {
      const noSection = '''
<html><body>
  <h2>客户端下载</h2>
  <a href="https://only-other.example/">Other</a>
</body></html>
''';
      expect(parseReleasePageMirrors(noSection), isEmpty);
    });

    test('caps parsed mirrors at maxMirrors', () {
      final links = List<String>.generate(
        10,
        (i) => '<li><a href="https://m$i.example/">M$i</a></li>',
      ).join();
      final html = '<h2>最新可用网址</h2><ul>$links</ul>';
      final result = parseReleasePageMirrors(html, maxMirrors: 3);
      expect(result, <String>[
        'https://m0.example',
        'https://m1.example',
        'https://m2.example',
      ]);
    });

    test('extracts only sites[*].url from window.__INITIAL_CONFIG__ fixture', () {
      const liveShapeFixture = '''
<!doctype html>
<html lang="zh-Hant">
<body>
  <div id="siteList" class="site-list"></div>
  <script>window.__INITIAL_CONFIG__={"brandName":"Example","note":"braces { } and \\"quotes\\"","releasePageUrl":"https://wnacglink.com","releaseBackupUrl":"https://wnacglink.net","recoveryEmail":"recovery@synthetic.example","telegramUrl":"https://t.me/+synthetic","probeTimeoutMs":6000,"sites":[{"name":"线路一","url":"https://WWW.Mirror-One.Shop:443/","probePath":"/favicon.ico","note":"推荐"},{"name":"线路二","url":"https://www.mirror-two.shop","probePath":"/favicon.ico"},{"name":"重复","url":"https://www.mirror-one.shop/"},{"name":"非法路径","url":"https://bad-path.shop/x"},{"name":"发布页","url":"https://wnacglink.net"},{"name":"非字符串","url":123},{"name":"APK伪装","url":"http://insecure.shop"}],"androidApp":{"version":"1.2.5","apkUrl":"https://apk-cdn.synthetic.example/android/app.apk","backupApkUrl":"https://apk-backup.synthetic.example/app.apk"},"iosPwa":{"entryPath":"/m/"}};</script>
  <script>
    if (window.__INITIAL_CONFIG__ && typeof window.__INITIAL_CONFIG__ === 'object') {
      var list = document.getElementById('siteList');
    }
  </script>
</body>
</html>
''';
      expect(parseReleasePageMirrors(liveShapeFixture), <String>[
        'https://www.mirror-one.shop',
        'https://www.mirror-two.shop',
      ]);
    });

    test('fails closed on malformed, oversized, or deeply nested config JSON', () {
      const malformed = '''
<html><body>
  <div id="siteList"></div>
  <script>window.__INITIAL_CONFIG__={"sites":[{"url":"https://a.example",}]};</script>
</body></html>
''';
      const nonJsonJs = '''
<html><body>
  <script>window.__INITIAL_CONFIG__={sites:[{url:'https://a.example'}]};</script>
</body></html>
''';
      final oversizedPad = 'x' * (maxInitialConfigChars + 16);
      final oversized = '''
<html><body>
  <script>window.__INITIAL_CONFIG__={"pad":"$oversizedPad","sites":[{"url":"https://a.example"}]};</script>
</body></html>
''';
      final deepOpen = List<String>.filled(40, '{"a":').join();
      final deepClose = List<String>.filled(40, '}').join();
      final deeplyNested = '''
<html><body>
  <script>window.__INITIAL_CONFIG__=$deepOpen"v"$deepClose;</script>
</body></html>
''';
      const nonListSites = '''
<html><body>
  <script>window.__INITIAL_CONFIG__={"sites":{"url":"https://a.example"},"androidApp":{"apkUrl":"https://apk.example"}};</script>
</body></html>
''';
      const externalScriptTag = '''
<html><body>
  <script src="https://cdn.example/init.js">window.__INITIAL_CONFIG__={"sites":[{"url":"https://a.example"}]};</script>
  <script type="application/json">window.__INITIAL_CONFIG__={"sites":[{"url":"https://b.example"}]};</script>
</body></html>
''';

      for (final html in <String>[
        malformed,
        nonJsonJs,
        oversized,
        deeplyNested,
        nonListSites,
        externalScriptTag,
      ]) {
        expect(parseReleasePageMirrors(html), isEmpty);
      }
    });

    test('caps config mirrors at maxMirrors and ignores non-sites fields', () {
      final sites = List<Map<String, String>>.generate(
        6,
        (i) => <String, String>{'url': 'https://cfg-$i.example'},
      );
      final payload = jsonEncode(<String, Object>{
        'releasePageUrl': 'https://only-release.example',
        'telegramUrl': 'https://t.me/synthetic',
        'sites': sites,
        'androidApp': <String, String>{
          'apkUrl': 'https://only-apk.example/app.apk',
        },
      });
      final html = '<html><body><script>window.__INITIAL_CONFIG__=$payload;</script></body></html>';
      expect(parseReleasePageMirrors(html, maxMirrors: 2), <String>[
        'https://cfg-0.example',
        'https://cfg-1.example',
      ]);
    });

    test('falls back to section-scoped anchors when config is absent', () {
      const htmlWithNoConfig = '''
<html><body>
  <script>window.__INITIAL_CONFIG__={"sites":[]};</script>
  <section>
    <h2>最新可用网址</h2>
    <a href="https://fallback-mirror.example/">Fallback</a>
  </section>
</body></html>
''';
      expect(parseReleasePageMirrors(htmlWithNoConfig), <String>[
        'https://fallback-mirror.example',
      ]);
    });
  });

  group('MirrorDiscoveryService cache & fallback', () {
    test('fetches without cookies or redirects and caches within TTL', () async {
      final props = <String, String>{};
      var now = DateTime.utc(2026, 12, 21, 12, 0);
      var requests = 0;

      final client = MockClient((request) async {
        requests++;
        expect(request.url.toString(), defaultReleasePageUrl);
        expect(request.followRedirects, isFalse);
        expect(request.headers.containsKey('cookie'), isFalse);
        expect(request.headers.containsKey('Cookie'), isFalse);
        expect(request.headers.containsKey('authorization'), isFalse);
        expect(request.headers.containsKey('Authorization'), isFalse);
        return _utf8Html(_syntheticReleasePage);
      });

      final service = MirrorDiscoveryService(
        clientFactory: () => client,
        propertyReader: (k) async => props[k] ?? '',
        propertyWriter: (k, v) async => props[k] = v,
        clock: () => now,
        cacheTtl: const Duration(hours: 6),
        maxMirrors: 4,
      );

      final first = await service.discoverMirrors();
      expect(first.fromCache, isFalse);
      expect(first.stale, isFalse);
      expect(first.hasError, isFalse);
      expect(first.mirrors, <String>[
        'https://www.mirror-one.example',
        'https://mirror-two.example',
      ]);
      expect(requests, 1);
      expect(props[mirrorCachePropertyKey], isNotNull);

      // Within TTL: served from cache without hitting the network.
      now = now.add(const Duration(hours: 2));
      final second = await service.discoverMirrors();
      expect(second.fromCache, isTrue);
      expect(second.stale, isFalse);
      expect(second.mirrors, first.mirrors);
      expect(requests, 1);

      // After TTL expiry: refreshes from release page.
      now = now.add(const Duration(hours: 5));
      final third = await service.discoverMirrors();
      expect(third.fromCache, isFalse);
      expect(third.stale, isFalse);
      expect(requests, 2);
    });

    test('falls back to last valid cache on HTTP failure or empty parse',
        () async {
      final props = <String, String>{};
      var now = DateTime.utc(2026, 12, 21, 12, 0);
      var mode = 'ok';
      host_config.host = host_config.defaultSiteHost;

      final client = MockClient((request) async {
        if (mode == '503') {
          return _utf8Html('unavailable', statusCode: 503);
        }
        if (mode == 'redirect') {
          return http.Response(
            '',
            302,
            headers: const <String, String>{
              'location': 'https://evil.example/',
            },
          );
        }
        if (mode == 'empty') {
          return _utf8Html('<html><body><p>no mirrors</p></body></html>');
        }
        return _utf8Html(_syntheticReleasePage);
      });

      final service = MirrorDiscoveryService(
        clientFactory: () => client,
        propertyReader: (k) async => props[k] ?? '',
        propertyWriter: (k, v) async => props[k] = v,
        clock: () => now,
        cacheTtl: const Duration(hours: 1),
      );

      final seeded = await service.discoverMirrors();
      expect(seeded.mirrors.length, 2);
      final savedSnapshot = props[mirrorCachePropertyKey];

      // Expired cache + 503/redirect/empty parse returns stale cache unchanged.
      now = now.add(const Duration(hours: 2));
      for (final failureMode in <String>['503', 'redirect', 'empty']) {
        mode = failureMode;
        final fallback = await service.discoverMirrors();
        expect(fallback.fromCache, isTrue, reason: failureMode);
        expect(fallback.stale, isTrue, reason: failureMode);
        expect(fallback.hasError, isTrue, reason: failureMode);
        expect(fallback.mirrors, seeded.mirrors, reason: failureMode);
        expect(props[mirrorCachePropertyKey], savedSnapshot);
        expect(host_config.host, host_config.defaultSiteHost);
      }
    });

    test('re-validates corrupted cache entries and enforces maxMirrors',
        () async {
      final props = <String, String>{
        mirrorCachePropertyKey: jsonEncode(<String, Object>{
          'fetchedAtMs': DateTime.utc(2026, 12, 21, 12, 0).millisecondsSinceEpoch,
          'mirrors': <String>[
            'http://insecure.example/',
            'https://wnacglink.com/',
            'https://good-1.example/',
            'https://good-2.example/',
            'https://good-3.example/',
          ],
        }),
      };

      final service = MirrorDiscoveryService(
        propertyReader: (k) async => props[k] ?? '',
        propertyWriter: (k, v) async => props[k] = v,
        maxMirrors: 2,
      );

      expect(await service.loadCachedMirrors(), <String>[
        'https://good-1.example',
        'https://good-2.example',
      ]);
    });
  });

  group('Host selection & origin isolation integration', () {
    tearDown(() {
      login_state.resetLoginStateForTest();
      mirrorDiscoveryService = MirrorDiscoveryService();
    });

    test('buildSelectableHostMap keeps presets first and skips duplicates/invalid',
        () {
      final map = host_config.buildSelectableHostMap(
        discoveredMirrors: const <String>[
          'https://www.wnacg.buzz/',
          'https://new-mirror.example:443/',
          'http://bad.example/',
          'https://bad.example/path',
        ],
      );
      expect(map.values.toList(), <String>[
        ...host_config.presetHostMap.keys,
        'https://new-mirror.example',
      ]);
      expect(map.containsKey('ACGBUZZ'), isTrue);
      expect(map.containsKey('发现 (new-mirror.example)'), isTrue);
    });

    testWidgets('chooseHost dialog shows presets, cached mirrors, and refresh option',
        (WidgetTester tester) async {
      final props = <String, String>{};
      final previousService = mirrorDiscoveryService;
      addTearDown(() => mirrorDiscoveryService = previousService);

      mirrorDiscoveryService = MirrorDiscoveryService(
        clientFactory: () => MockClient(
          (_) async => _utf8Html('error', statusCode: 503),
        ),
        propertyReader: (k) async => props[k] ?? '',
        propertyWriter: (k, v) async => props[k] = v,
      );
      props[mirrorCachePropertyKey] = jsonEncode(<String, Object>{
        'fetchedAtMs': DateTime.now().millisecondsSinceEpoch,
        'mirrors': const <String>['https://cached-mirror.example'],
      });
      host_config.host = host_config.defaultSiteHost;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => host_config.chooseHost(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('选择预设'), findsOneWidget);
      expect(find.text('刷新可用线路'), findsOneWidget);
      expect(find.text('手动输入'), findsOneWidget);

      await tester.tap(find.text('选择预设'));
      await tester.pumpAndSettle();
      expect(find.text('ACGBUZZ'), findsOneWidget);
      expect(find.text('发现 (cached-mirror.example)'), findsOneWidget);
      expect(host_config.host, host_config.defaultSiteHost);
    });

    test('new discovered mirror requires login while logged-in mirror is reused',
        () async {
      const originA = 'https://www.wnacg.buzz';
      const originNew = 'https://fresh-mirror.example';
      final sessions = <String, String>{originA: 'UserA'};

      login_state.resetLoginStateForTest(
        loginUserLoader: () async {
          final name = sessions[host_config.host];
          if (name == null) {
            throw const account.AccountException(
              account.AccountErrorKind.noLogin,
              'NO_LOGIN',
            );
          }
          return LoginUser(nicename: name);
        },
      );

      host_config.host = originA;
      await login_state.initLogin();
      expect(login_state.loginState, login_state.LoginState.success);
      expect(login_state.loginUserInfo?.nicename, 'UserA');

      // Simulate host switch broadcast to a newly discovered mirror.
      host_config.host = originNew;
      host_config.hostEvent.broadcast();
      await login_state.activeLoginCheckFuture;
      expect(login_state.loginState, login_state.LoginState.noLogin);
      expect(login_state.loginUserInfo, isNull);

      // Switching back to the previously logged-in mirror reuses its session.
      host_config.host = originA;
      host_config.hostEvent.broadcast();
      await login_state.activeLoginCheckFuture;
      expect(login_state.loginState, login_state.LoginState.success);
      expect(login_state.loginUserInfo?.nicename, 'UserA');
    });

    test('discoverMirrors enforces a single total deadline across slow chunks',
        () async {
      var cancelled = false;
      var chunkCount = 0;
      Timer? emitter;
      final client = _SlowStreamingClient(
        onSend: () {
          final controller = StreamController<List<int>>(
            onCancel: () {
              cancelled = true;
              emitter?.cancel();
            },
          );
          emitter = Timer.periodic(const Duration(milliseconds: 20), (_) {
            if (controller.isClosed) {
              return;
            }
            chunkCount += 1;
            controller.add(utf8.encode('<div>chunk $chunkCount</div>'));
          });
          return http.StreamedResponse(
            controller.stream,
            200,
            headers: const <String, String>{
              'content-type': 'text/html; charset=utf-8',
            },
          );
        },
      );

      final service = MirrorDiscoveryService(
        clientFactory: () => client,
        timeout: const Duration(milliseconds: 80),
        propertyReader: (_) async => '',
        propertyWriter: (_, __) async {},
      );

      final result = await service.discoverMirrors(forceRefresh: true);
      expect(result.mirrors, isEmpty);
      expect(result.error, isA<TimeoutException>());
      expect(cancelled, isTrue);
      expect(client.closed, isFalse);
      emitter?.cancel();
    });
  });
}

class _SlowStreamingClient extends http.BaseClient {
  _SlowStreamingClient({required this.onSend});

  final http.StreamedResponse Function() onSend;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    return onSend();
  }

  @override
  void close() {
    closed = true;
  }
}
