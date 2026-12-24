import 'dart:async';
import 'dart:convert' show utf8;

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show Cookie, NavigationActionPolicy, WebResourceErrorType;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/screens/components/official_webview_scaffold.dart';
import 'package:wnacg/screens/site_login_screen.dart';

const String _testOrigin = 'https://mirror-a.example';
const String _testOriginB = 'https://mirror-b.example';

class _LoginMemorySessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async =>
      entries[account.normalizeHttpsOrigin(origin)];

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

http.Response _strictUserCenterResponse(String nicename) {
  final html =
      '<!doctype html><html><body>'
      '<p class="nikename_p">$nicename</p>'
      '<a href="/users-users_fav.html">我的收藏</a>'
      '<a href="/users-logout.html">退出登錄</a>'
      '</body></html>';
  return http.Response.bytes(
    utf8.encode(html),
    200,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

void main() {
  testWidgets(
    'renders compact header, single status prompt, and on-demand security dialog',
    (WidgetTester tester) async {
      var clearedCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: SiteLoginScreen(
            operatingSystemOverride: 'android',
            hostOverride: _testOrigin,
            clearOriginCookiesForTest: (origin) async {
              expect(origin.toString(), _testOrigin);
              clearedCount++;
            },
            readOriginCookiesForTest: (_) async => 'sid=valid_token',
            saveCookiesForTest: (_) async {},
            webViewBuilderForTest: (_, _) =>
                const ColoredBox(color: Colors.white),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(clearedCount, 1);
      expect(find.text('站点登录'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('site_login_complete_button')),
        findsOneWidget,
      );
      expect(find.text('完成登录'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('site_login_status_bar')),
        findsOneWidget,
      );
      expect(
        find.text(LoginWebViewPolicy.platformRestrictionNotice),
        findsNothing,
      );

      await tester.tap(
        find.byKey(const ValueKey('site_login_security_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('site_login_security_dialog')),
        findsOneWidget,
      );
      expect(
        find.text(LoginWebViewPolicy.platformRestrictionNotice),
        findsOneWidget,
      );
      expect(
        find.text(LoginWebViewPolicy.interceptionScopeNoticeFor('android')!),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('site_login_security_dialog_close')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('site_login_security_dialog')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'keeps at most one compact status bar without overflow on narrow Android viewport',
    (WidgetTester tester) async {
      final errors = <FlutterErrorDetails>[];
      final oldOnError = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = oldOnError);

      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SiteLoginWebViewTestBridge? bridge;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(useMaterial3: false).copyWith(
            appBarTheme: AppBarTheme(
              backgroundColor: Colors.pink.shade200,
              foregroundColor: Colors.white,
            ),
          ),
          home: SiteLoginScreen(
            operatingSystemOverride: 'android',
            hostOverride: _testOrigin,
            clearOriginCookiesForTest: (_) async {},
            readOriginCookiesForTest: (_) async => '',
            saveCookiesForTest: (_) async {},
            webViewBuilderForTest: (_, b) {
              bridge = b;
              return const ColoredBox(color: Colors.white);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      bridge!.markWebViewReady();
      bridge!.setProgress(0.45);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('site_login_progress_bar')),
        findsOneWidget,
      );

      // Post-login landing followed by an error replaces the single status bar
      // in place instead of stacking multiple banners.
      await bridge!.handleNavigationAction(Uri.parse('$_testOrigin/'));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('site_login_complete_button')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('site_login_status_bar')),
        findsOneWidget,
      );
      expect(find.textContaining('未检测到当前分流的登录状态'), findsOneWidget);
      expect(
        errors,
        isEmpty,
        reason: 'Unexpected layout/overflow errors on 320x568: $errors',
      );
    },
  );

  testWidgets(
    'allows same-origin login & landing closed-loop, blocks browsing/cross-origin, and never auto-saves',
    (WidgetTester tester) async {
      SiteLoginWebViewTestBridge? bridge;
      var readCount = 0;
      var saveCount = 0;
      var reloadCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: SiteLoginScreen(
            operatingSystemOverride: 'android',
            hostOverride: _testOrigin,
            clearOriginCookiesForTest: (_) async {},
            readOriginCookiesForTest: (_) async {
              readCount++;
              return 'sid=user_session';
            },
            saveCookiesForTest: (_) async => saveCount++,
            webViewBuilderForTest: (_, b) {
              bridge = b;
              b.registerReloadHandler(() => reloadCount++);
              return const ColoredBox(color: Colors.white);
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      bridge!.markWebViewReady();
      await tester.pump();

      // Same-origin login, slider query, and verification subframe are allowed.
      expect(
        await bridge!.handleNavigationAction(
          Uri.parse('$_testOrigin/users-login.html'),
        ),
        NavigationActionPolicy.ALLOW,
      );
      expect(
        await bridge!.handleNavigationAction(
          Uri.parse('$_testOrigin/index.php?ctl=slider&act=get'),
        ),
        NavigationActionPolicy.ALLOW,
      );
      expect(
        await bridge!.handleNavigationAction(
          Uri.parse('https://challenges.cloudflare.com/cdn-cgi/challenge'),
          isForMainFrame: false,
        ),
        NavigationActionPolicy.ALLOW,
      );

      // Same-origin post-login landing (`/` and `/users.html`) is ALLOWED so
      // login redirect & cookie commit finish cleanly, without auto-save.
      expect(
        await bridge!.handleNavigationAction(Uri.parse('$_testOrigin/')),
        NavigationActionPolicy.ALLOW,
      );
      await bridge!.handleLoadStart(Uri.parse('$_testOrigin/users.html'));
      await tester.pump();
      expect(find.textContaining('已跳转到站点页面'), findsOneWidget);
      expect(readCount, 0);
      expect(saveCount, 0);
      expect(reloadCount, 0);

      // Explicit tap on "回登录页" reloads the login entry page.
      await tester.tap(find.byKey(const ValueKey('site_login_return_button')));
      await tester.pump();
      expect(reloadCount, 1);

      // General site browsing is cancelled in navigation & reloaded if started.
      expect(
        await bridge!.handleNavigationAction(
          Uri.parse('$_testOrigin/photos-index-aid-1001.html'),
        ),
        NavigationActionPolicy.CANCEL,
      );
      await tester.pump();
      expect(find.textContaining('已拦截网页浏览'), findsOneWidget);

      await bridge!.handleLoadStart(Uri.parse('$_testOrigin/albums.html'));
      await tester.pump();
      expect(reloadCount, 2);

      // Cross-origin & non-HTTPS top-level navigation are strictly cancelled.
      expect(
        await bridge!.handleNavigationAction(
          Uri.parse('https://www.yeyuai.me/'),
        ),
        NavigationActionPolicy.CANCEL,
      );
      expect(
        await bridge!.handleNavigationAction(
          Uri.parse('http://mirror-a.example/users-login.html'),
        ),
        NavigationActionPolicy.CANCEL,
      );
      await tester.pump();
      expect(find.textContaining('已拦截跨站、弹窗或非 HTTPS 跳转'), findsOneWidget);
      expect(readCount, 0);
      expect(saveCount, 0);
    },
  );

  testWidgets(
    'displays staged errors on verification failure and pops true on explicit completion',
    (WidgetTester tester) async {
      SiteLoginWebViewTestBridge? bridge;
      var cookieToReturn = '';
      Object? saveError;
      Completer<void>? saveCompleter;
      final savedCookies = <String>[];
      bool? routeResult;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                routeResult = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => SiteLoginScreen(
                      operatingSystemOverride: 'android',
                      hostOverride: _testOrigin,
                      clearOriginCookiesForTest: (_) async {},
                      readOriginCookiesForTest: (_) async => cookieToReturn,
                      saveCookiesForTest: (cookie) async {
                        if (saveCompleter != null) {
                          await saveCompleter.future;
                        }
                        if (saveError != null) throw saveError;
                        savedCookies.add(cookie);
                      },
                      webViewBuilderForTest: (_, b) {
                        bridge = b;
                        return const ColoredBox(color: Colors.white);
                      },
                    ),
                  ),
                );
              },
              child: const Text('打开登录'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开登录'));
      await tester.pumpAndSettle();
      bridge!.markWebViewReady();
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('site_login_complete_button')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('未检测到当前分流的登录状态'), findsOneWidget);
      expect(routeResult, isNull);

      cookieToReturn = 'sid=guest_secret_123';
      saveError = account.AccountException.noLogin('NO_LOGIN: guest');
      await tester.tap(
        find.byKey(const ValueKey('site_login_complete_button')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('还没有登录成功'), findsOneWidget);
      expect(find.textContaining('guest_secret_123'), findsNothing);
      expect(routeResult, isNull);

      saveError = account.AccountException.network('timeout');
      await tester.tap(
        find.byKey(const ValueKey('site_login_complete_button')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('网络或站点校验失败'), findsOneWidget);
      expect(routeResult, isNull);

      cookieToReturn = 'sid=valid_secret_456';
      saveError = null;
      saveCompleter = Completer<void>();
      await tester.tap(
        find.byKey(const ValueKey('site_login_complete_button')),
      );
      await tester.pump();
      expect(find.text('验证中…'), findsOneWidget);

      saveCompleter.complete();
      await tester.pumpAndSettle();
      expect(savedCookies, equals(<String>['sid=valid_secret_456']));
      expect(routeResult, isTrue);
    },
  );

  testWidgets('uses register copy and disables completion on unsupported OS', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SiteLoginScreen(
          path: '/users-reg.html',
          operatingSystemOverride: 'linux',
          hostOverride: _testOrigin,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('站点注册'), findsOneWidget);
    expect(find.text('完成注册'), findsOneWidget);
    final button = tester.widget<TextButton>(
      find.byKey(const ValueKey('site_login_complete_button')),
    );
    expect(button.onPressed, isNull);
  });

  group('SITE_COMPAT ad/tracker blocking & Android cookie path boundaries', () {
    final origin = Uri.parse(_testOrigin);

    test('explicitly blocks SITE_COMPAT ad, tracking, and promo domains', () {
      const blockedUrls = <String>[
        'https://static.adxadserv.com/js/adbld.js',
        'https://mc.yandex.ru/watch/123456',
        'https://www.yeyuai.me/promo.js',
        'https://l.erodatalabs.com/click',
        'https://a.tp-lp5.org/banner.js',
      ];
      for (final raw in blockedUrls) {
        final uri = Uri.parse(raw);
        expect(
          LoginWebViewPolicy.evaluateSubresource(origin: origin, target: uri),
          WebViewRequestDecision.blockAdOrTracker,
          reason: 'Expected blockAdOrTracker for subresource $raw',
        );
        expect(
          LoginWebViewPolicy.evaluateSubframeNavigation(
            origin: origin,
            target: uri,
          ),
          WebViewRequestDecision.blockAdOrTracker,
          reason: 'Expected blockAdOrTracker for subframe $raw',
        );
        final intercepted = LoginWebViewPolicy.interceptSubresourceRequest(
          origin: origin,
          target: uri,
        );
        expect(intercepted?.statusCode, 403);
      }

      final ifDomains = LoginWebViewPolicy.buildIosMacOsContentBlockers()
          .expand((b) => b.trigger.ifDomain)
          .toSet();
      expect(
        ifDomains,
        containsAll(<String>[
          '*adxadserv.com',
          '*mc.yandex.ru',
          '*yeyuai.me',
          '*erodatalabs.com',
          '*tp-lp5.org',
        ]),
      );
    });

    test(
      'queries /users/ subpath and preserves Android subpath/host cookie precedence',
      () {
        final queryUrls = LoginWebViewPolicy.buildOriginCookieQueryUrls(
          origin: origin,
          currentUrl: Uri.parse('$_testOrigin/users.html'),
        );
        expect(queryUrls, contains('$_testOrigin/users/'));

        // Older Android WebView fallback without GET_COOKIE_INFO returns
        // domain == null && path == null in RFC 6265 most-specific-first order.
        final legacyAndroidHeader = LoginWebViewPolicy.mergeOriginCookieBatches(
          <List<Cookie>>[
            <Cookie>[
              Cookie(name: 'sid', value: 'root_host'),
              Cookie(name: 'sid', value: 'root_parent'),
              Cookie(name: 'pref', value: 'zh'),
            ],
            <Cookie>[
              Cookie(name: 'sid', value: 'users_subpath'),
              Cookie(name: 'sid', value: 'root_host'),
              Cookie(name: 'pref', value: 'zh'),
            ],
          ],
          origin: origin,
        );
        expect(legacyAndroidHeader, contains('sid=users_subpath'));
        expect(legacyAndroidHeader, isNot(contains('root_host')));
        expect(legacyAndroidHeader, isNot(contains('root_parent')));
        expect(legacyAndroidHeader, contains('pref=zh'));

        // Modern Android WebView (GET_COOKIE_INFO) provides domain & path.
        final modernAndroidHeader = LoginWebViewPolicy.mergeOriginCookieBatches(
          <List<Cookie>>[
            <Cookie>[
              Cookie(
                name: 'sid',
                value: 'parent_root',
                domain: '.mirror-a.example',
                path: '/',
              ),
              Cookie(
                name: 'evil',
                value: 'leak',
                domain: 'other.example',
                path: '/',
              ),
            ],
            <Cookie>[
              Cookie(
                name: 'sid',
                value: 'host_users',
                domain: 'mirror-a.example',
                path: '/users',
              ),
            ],
          ],
          origin: origin,
        );
        expect(modernAndroidHeader, equals('sid=host_users'));
      },
    );
  });

  group('origin pinning and login_state coordination', () {
    setUp(() {
      host_config.host = _testOrigin;
      login_state.resetLoginStateForTest();
      account.resetAccountServiceForTest();
    });

    tearDown(() {
      host_config.host = host_config.defaultSiteHost;
      login_state.resetLoginStateForTest();
      account.resetAccountServiceForTest();
    });

    testWidgets(
      'pins async cookie save to captured origin when global host switches before save',
      (WidgetTester tester) async {
        final store = _LoginMemorySessionStore();
        await store.writeCookie(_testOrigin, 'sid=origin_a_old');
        await store.writeCookie(_testOriginB, 'sid=origin_b_existing');

        final verifyOrigins = <String>[];
        var originBRequests = 0;
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            verifyOrigins.add(request.url.origin);
            if (request.url.origin == _testOriginB) {
              originBRequests++;
            }
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _strictUserCenterResponse('SameName');
            }
            return http.Response('not found', 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        login_state.resetLoginStateForTest();

        final tokenABefore = account.currentSessionToken(host: _testOrigin);
        final tokenBBefore = account.currentSessionToken(host: _testOriginB);
        final readGate = Completer<String>();
        SiteLoginWebViewTestBridge? bridge;

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => SiteLoginScreen(
                          operatingSystemOverride: 'android',
                          clearOriginCookiesForTest: (_) async {},
                          readOriginCookiesForTest: (origin) {
                            expect(origin.toString(), _testOrigin);
                            return readGate.future;
                          },
                          webViewBuilderForTest: (_, b) {
                            bridge = b;
                            return const ColoredBox(color: Colors.white);
                          },
                        ),
                      ),
                    );
                  },
                  child: const Text('去登录'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('去登录'));
        await tester.pumpAndSettle();
        bridge!.markWebViewReady();
        await tester.pump();

        // Start async finish, then back out and switch global host before save runs.
        await tester.tap(
          find.byKey(const ValueKey('site_login_complete_button')),
        );
        await tester.pump();
        Navigator.of(tester.element(find.byType(SiteLoginScreen))).pop();
        await tester.pumpAndSettle();
        host_config.host = _testOriginB;

        readGate.complete('sid=origin_a_new');
        await tester.pumpAndSettle();

        expect(store.entries[_testOrigin], 'sid=origin_a_new');
        expect(store.entries[_testOriginB], 'sid=origin_b_existing');
        expect(verifyOrigins, isNotEmpty);
        expect(verifyOrigins, everyElement(_testOrigin));
        expect(originBRequests, 0);
        expect(account.isCurrentSession(tokenABefore), isFalse);
        expect(account.isCurrentSession(tokenBBefore), isTrue);
        expect(login_state.activeLoginCheckFuture, isNull);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'returns false when global host switches away while login screen stays current',
      (WidgetTester tester) async {
        final store = _LoginMemorySessionStore();
        await store.writeCookie(_testOriginB, 'sid=origin_b_keep');

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _strictUserCenterResponse('SameName');
            }
            return http.Response('not found', 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        login_state.resetLoginStateForTest();

        final readGate = Completer<String>();
        SiteLoginWebViewTestBridge? bridge;
        bool? routeResult;

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () async {
                    routeResult = await Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => SiteLoginScreen(
                          operatingSystemOverride: 'android',
                          clearOriginCookiesForTest: (_) async {},
                          readOriginCookiesForTest: (_) => readGate.future,
                          webViewBuilderForTest: (_, b) {
                            bridge = b;
                            return const ColoredBox(color: Colors.white);
                          },
                        ),
                      ),
                    );
                  },
                  child: const Text('去登录'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('去登录'));
        await tester.pumpAndSettle();
        bridge!.markWebViewReady();
        await tester.pump();

        await tester.tap(
          find.byKey(const ValueKey('site_login_complete_button')),
        );
        await tester.pump();
        host_config.host = _testOriginB;

        readGate.complete('sid=origin_a_saved');
        await tester.pumpAndSettle();

        expect(routeResult, isFalse);
        expect(store.entries[_testOrigin], 'sid=origin_a_saved');
        expect(store.entries[_testOriginB], 'sid=origin_b_keep');
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('WebView load/HTTP error recovery and toolbar reload', () {
    testWidgets(
      'migrates status bar to OfficialWebViewStatusBanner, recovers from main-frame load errors, ignores subframe/cancelled errors, and keeps WebView visible on HTTP 403/503',
      (WidgetTester tester) async {
        host_config.host = _testOrigin;
        addTearDown(() => host_config.host = host_config.defaultSiteHost);

        SiteLoginWebViewTestBridge? bridge;
        var reloadCount = 0;
        var mirrorSwitchCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: SiteLoginScreen(
              operatingSystemOverride: 'android',
              clearOriginCookiesForTest: (_) async {},
              readOriginCookiesForTest: (_) async => 'sid=ok',
              saveCookiesForTest: (_) async {},
              chooseMirrorForTest: (_) async {
                mirrorSwitchCount++;
                host_config.host = _testOriginB;
                return true;
              },
              webViewBuilderForTest: (_, b) {
                bridge = b;
                b.registerReloadHandler(() => reloadCount++);
                return const ColoredBox(
                  key: ValueKey('site_login_fake_webview'),
                  color: Colors.white,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Status bar is now rendered via OfficialWebViewStatusBanner.
        expect(find.byType(OfficialWebViewStatusBanner), findsOneWidget);
        expect(find.byKey(siteLoginReloadButtonKey), findsOneWidget);

        // Subframe and cancelled errors must not trigger the recovery panel.
        expect(
          bridge!.handleReceivedError(
            isForMainFrame: false,
            errorType: WebResourceErrorType.TIMEOUT,
            description: 'net::ERR_TIMED_OUT',
          ),
          isFalse,
        );
        expect(
          bridge!.handleReceivedError(
            isForMainFrame: true,
            errorType: WebResourceErrorType.CANCELLED,
            description: 'net::ERR_ABORTED',
          ),
          isFalse,
        );
        await tester.pump();
        expect(find.byKey(siteLoginErrorPanelKey), findsNothing);

        // Main-frame HTTP 403 displays dismissible banner without hiding WebView.
        expect(
          bridge!.handleReceivedHttpError(
            isForMainFrame: true,
            statusCode: 403,
            reasonPhrase: 'Forbidden',
          ),
          isTrue,
        );
        await tester.pump();
        expect(find.byKey(siteLoginHttpErrorBannerKey), findsOneWidget);
        expect(find.byKey(siteLoginErrorPanelKey), findsNothing);
        expect(
          find.byKey(const ValueKey('site_login_fake_webview')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(siteLoginHttpErrorDismissButtonKey));
        await tester.pump();
        expect(find.byKey(siteLoginHttpErrorBannerKey), findsNothing);

        // Main-frame load error shows in-place recovery panel with 重新加载 and 切换分流.
        expect(
          bridge!.handleReceivedError(
            isForMainFrame: true,
            errorType: WebResourceErrorType.TIMEOUT,
            description: 'net::ERR_TIMED_OUT',
          ),
          isTrue,
        );
        await tester.pump();
        expect(find.byKey(siteLoginErrorPanelKey), findsOneWidget);
        expect(find.text('页面加载失败'), findsOneWidget);
        expect(find.text('连接超时'), findsOneWidget);

        // AppBar reload clears the recovery panel and reloads.
        await tester.tap(find.byKey(siteLoginReloadButtonKey));
        await tester.pump();
        expect(reloadCount, 1);
        expect(find.byKey(siteLoginErrorPanelKey), findsNothing);

        // Trigger load error again and recover via 切换分流 button.
        bridge!.handleReceivedError(
          isForMainFrame: true,
          errorType: WebResourceErrorType.CANNOT_CONNECT_TO_HOST,
          description: 'net::ERR_CONNECTION_REFUSED',
        );
        await tester.pump();
        expect(find.byKey(siteLoginErrorSwitchMirrorButtonKey), findsOneWidget);

        await tester.tap(find.byKey(siteLoginErrorSwitchMirrorButtonKey));
        await tester.pumpAndSettle();
        expect(mirrorSwitchCount, 1);
        expect(reloadCount, 2);
        expect(find.byKey(siteLoginErrorPanelKey), findsNothing);
      },
    );
  });
}
