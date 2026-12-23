import 'dart:convert' show jsonEncode, utf8;

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' show Cookie;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/screens/site_login_screen.dart';

class _MemStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return entries[account.normalizeHttpsOrigin(origin)];
  }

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

http.Response _html(
  String body,
  int statusCode, {
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(utf8.encode(body), statusCode, headers: headers);
}

const String _mirror = 'https://www.wnacg.example';

// Matches observed public guest markup on live wnacg mirrors.
const String _realMobileLoginFormHtml = '''
<!doctype html>
<html>
  <head><title>登錄-紳士漫畫移動版</title></head>
  <body>
    <div class="loginBox">
      <form id="login_form" action="/users-check_login.html" method="post" onsubmit="return false;">
        <input type="text" name="login_name" placeholder="請輸入賬號">
        <input type="password" name="login_pass" placeholder="密碼">
        <input type="submit" class="LoginBtn" value="登 錄" name="submit">
      </form>
    </div>
  </body>
</html>
''';

// Matches observed public guest denial on live `/users.html` and `/users-users_fav.html`.
const String _realMobileGuestDeniedHtml = '''
<!doctype html>
<html>
  <body>
    <div class="header">
      <a class="icon head" href="/users-login.html"></a>
    </div>
    <div id="center_box">
      <div class="title title_c">您沒有權限，需要登錄！  </div>
      <div class="admin_field mt15 gray">你可以 <a href="/users-login.html">點擊這裡登錄</a> <a href="/">返回首頁</a></div>
    </div>
  </body>
</html>
''';

// Matches observed desktop guest denial using `onclick="Mui.box.show('/users-login.html')"`.
const String _realDesktopGuestDeniedHtml = '''
<!doctype html>
<html>
  <body>
    <div id="center_box">
      <div class="title title_c">您沒有權限，需要登錄！  </div>
      <div class="admin_field mt15 gray">你可以 <a href="javascript:void(0)" onclick="Mui.box.show('/users-login.html')">點擊這裡登錄</a> <a href="/">返回首頁</a></div>
    </div>
  </body>
</html>
''';

const String _mobileAuthedFavZeroItemsHtml = '''
<!doctype html>
<html>
  <body>
    <div class="header">
      <a class="icon head" href="/users.html"></a>
    </div>
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      <a href="/users-users_fav-c-12.html">默認收藏夾</a>
    </div>
  </body>
</html>
''';

const String _mobileAuthedUserCenterHtml = '''
<!doctype html>
<html>
  <body>
    <p class="nikename_p">MangaReaderTW</p>
    <a href="/users-users_fav.html">我的收藏</a>
    <a class="LogOutBtn" href="/?ctl=users&amp;act=logout">退出登錄</a>
  </body>
</html>
''';

void main() {
  tearDown(() {
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
  });

  group('Session verification false-negative & real-site regression', () {
    test(
      'succeeds when /users-login.html returns 200 login form even while logged in, by cross-checking /users-users_fav.html',
      () async {
        final store = _MemStore();
        final requestedPaths = <String>[];

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            expect(request.url.host, 'www.wnacg.example');
            expect(request.followRedirects, isFalse);
            requestedPaths.add(request.url.path);
            if (request.url.path == '/users-login.html') {
              return _html(_realMobileLoginFormHtml, 200);
            }
            if (request.url.path == '/users-users_fav.html') {
              return _html(_mobileAuthedFavZeroItemsHtml, 200);
            }
            if (request.url.path == '/users.html') {
              return _html(_mobileAuthedUserCenterHtml, 200);
            }
            return _html('not found', 404);
          }),
        );

        await service.setCookies(host: _mirror, cookie: 'MPIC_AUTH=valid_tok');
        expect(await service.hasSession(host: _mirror), isTrue);

        final user = await service.loginUser(host: _mirror);
        expect(user.nicename, 'MangaReaderTW');
        expect(
          requestedPaths,
          containsAllInOrder(<String>[
            '/users-login.html',
            '/users-users_fav.html',
            '/users.html',
          ]),
        );
      },
    );

    test(
      'rejects live-style guest denial markup (您沒有權限，需要登錄！) on both mobile and desktop',
      () async {
        for (final guestHtml in const <String>[
          _realMobileGuestDeniedHtml,
          _realDesktopGuestDeniedHtml,
        ]) {
          final store = _MemStore();
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.url.path == '/users-login.html') {
                return _html(_realMobileLoginFormHtml, 200);
              }
              if (request.url.path == '/users-users_fav.html' ||
                  request.url.path == '/users.html') {
                return _html(guestHtml, 200);
              }
              return _html('not found', 404);
            }),
          );

          await expectLater(
            service.setCookies(host: _mirror, cookie: 'guest_only=secret_999'),
            throwsA(
              isA<account.AccountException>()
                  .having(
                    (e) => e.kind,
                    'kind',
                    account.AccountErrorKind.noLogin,
                  )
                  .having(
                    (e) => e.stage,
                    'stage',
                    account.AccountFailureStage.siteRejectedUnauthenticated,
                  )
                  .having(
                    (e) => '$e',
                    'no secret leak',
                    isNot(contains('secret_999')),
                  ),
            ),
          );
          expect(await service.hasSession(host: _mirror), isFalse);
        }
      },
    );

    test(
      'follows same-origin inline JS redirect from /users-login.html and ignores cross-origin JS redirect',
      () async {
        final store = _MemStore();
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html') {
              return _html(
                '<html><body><script>window.location.href="/users.html";</script></body></html>',
                200,
              );
            }
            if (request.url.path == '/users.html') {
              return _html(
                '<html><body><div>賬號：TradUser</div><a href="/?ctl=users&act=logout">退出登錄</a></body></html>',
                200,
              );
            }
            return _html('not found', 404);
          }),
        );

        await service.setCookies(host: _mirror, cookie: 'sid=ok_js');
        final user = await service.loginUser(host: _mirror);
        expect(user.nicename, 'TradUser');

        // Cross-origin JS redirect must never be followed.
        final requestedHosts = <String>[];
        final crossService = account.AccountService(
          store: _MemStore(),
          client: MockClient((request) async {
            requestedHosts.add(request.url.host);
            if (request.url.path == '/users-login.html') {
              return _html(
                '<html><body><script>window.location.href="https://evil.example/steal";</script></body></html>',
                200,
              );
            }
            return _html(_realMobileGuestDeniedHtml, 200);
          }),
        );

        await expectLater(
          crossService.setCookies(host: _mirror, cookie: 'sid=secret_x'),
          throwsA(isA<account.AccountException>()),
        );
        expect(requestedHosts, everyElement('www.wnacg.example'));
      },
    );

    test(
      'distinguishes HTTP 200/403 anti-bot challenge and unrecognized 200 response from NO_LOGIN',
      () async {
        // 1. HTTP 200 Cloudflare challenge -> network + challengeOrBlocked
        final cf200Service = account.AccountService(
          store: _MemStore(),
          client: MockClient((request) async {
            return _html(
              '<html><head><title>Just a moment...</title></head><body>Checking your browser before accessing</body></html>',
              200,
            );
          }),
        );
        await expectLater(
          cf200Service.setCookies(host: _mirror, cookie: 'sid=secret_cf'),
          throwsA(
            isA<account.AccountException>()
                .having((e) => e.kind, 'kind', account.AccountErrorKind.network)
                .having(
                  (e) => e.stage,
                  'stage',
                  account.AccountFailureStage.challengeOrBlocked,
                )
                .having((e) => '$e', 'no leak', isNot(contains('secret_cf'))),
          ),
        );

        // 2. HTTP 403 WAF challenge -> network + challengeOrBlocked
        final cf403Service = account.AccountService(
          store: _MemStore(),
          client: MockClient((request) async {
            return _html(
              '<html><body>Attention Required! | Cloudflare</body></html>',
              403,
            );
          }),
        );
        await expectLater(
          cf403Service.setCookies(host: _mirror, cookie: 'sid=secret_403'),
          throwsA(
            isA<account.AccountException>()
                .having((e) => e.kind, 'kind', account.AccountErrorKind.network)
                .having(
                  (e) => e.stage,
                  'stage',
                  account.AccountFailureStage.challengeOrBlocked,
                ),
          ),
        );

        // 3. Unrecognized HTTP 200 response on /users-users_fav.html without unauth or auth markers -> siteSessionUnconfirmed
        final unknownService = account.AccountService(
          store: _MemStore(),
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html') {
              return _html(_realMobileLoginFormHtml, 200);
            }
            if (request.url.path == '/users-users_fav.html') {
              return _html(
                '<html><body><div>Site maintenance notice</div></body></html>',
                200,
              );
            }
            return _html('not found', 404);
          }),
        );
        await expectLater(
          unknownService.setCookies(host: _mirror, cookie: 'sid=secret_unk'),
          throwsA(
            isA<account.AccountException>()
                .having(
                  (e) => e.kind,
                  'kind',
                  account.AccountErrorKind.invalidResponse,
                )
                .having(
                  (e) => e.stage,
                  'stage',
                  account.AccountFailureStage.siteSessionUnconfirmed,
                ),
          ),
        );
      },
    );
  });

  group('Windows WebView2 cookie query & CDP parsing policy', () {
    final origin = Uri.parse(_mirror);

    test(
      'buildOriginCookieQueryUrls includes same-origin user/login paths and drops cross-origin/http URLs',
      () {
        final urls = LoginWebViewPolicy.buildOriginCookieQueryUrls(
          origin: origin,
          currentUrl: Uri.parse('$_mirror/users/profile?tab=1#top'),
          entryPath: '/users-reg.html',
        );
        expect(
          urls,
          containsAll(<String>[
            '$_mirror/',
            '$_mirror/users-reg.html',
            '$_mirror/users-login.html',
            '$_mirror/users.html',
            '$_mirror/users-users_fav.html',
            '$_mirror/users/profile?tab=1',
          ]),
        );
        expect(urls.toSet().length, urls.length);

        // Cross-origin and HTTP currentUrl are strictly excluded.
        final filteredCross = LoginWebViewPolicy.buildOriginCookieQueryUrls(
          origin: origin,
          currentUrl: Uri.parse('https://other.example/users.html'),
        );
        expect(
          filteredCross,
          isNot(contains('https://other.example/users.html')),
        );

        final filteredHttp = LoginWebViewPolicy.buildOriginCookieQueryUrls(
          origin: origin,
          currentUrl: Uri.parse('http://www.wnacg.example/users.html'),
        );
        expect(
          filteredHttp,
          isNot(contains('http://www.wnacg.example/users.html')),
        );
      },
    );

    test(
      'parseDevToolsCookies handles Map, JSON string, float expires, and malformed payloads safely',
      () {
        final payload = <String, dynamic>{
          'cookies': <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'MPIC_AUTH',
              'value': 'tok_123',
              'domain': '.wnacg.example',
              'path': '/',
              'expires': 1893456000.5,
              'httpOnly': true,
              'secure': true,
              'session': false,
            },
            <String, dynamic>{
              'name': 'PHPSESSID',
              'value': 'sess_456',
              'domain': 'www.wnacg.example',
              'path': '/users',
              'expires': -1,
              'httpOnly': true,
              'secure': true,
              'session': true,
            },
            <String, dynamic>{
              'name': 'empty_val',
              'value': '   ',
              'domain': 'www.wnacg.example',
            },
          ],
        };

        final fromMap = LoginWebViewPolicy.parseDevToolsCookies(payload);
        expect(fromMap.length, 2);
        expect(fromMap[0].name, 'MPIC_AUTH');
        expect(fromMap[0].isHttpOnly, isTrue);
        expect(fromMap[0].expiresDate, 1893456000);
        expect(fromMap[1].name, 'PHPSESSID');
        expect(fromMap[1].path, '/users');

        final fromJson = LoginWebViewPolicy.parseDevToolsCookies(
          jsonEncode(payload),
        );
        expect(fromJson.length, 2);

        expect(LoginWebViewPolicy.parseDevToolsCookies(null), isEmpty);
        expect(LoginWebViewPolicy.parseDevToolsCookies('not-json'), isEmpty);
        expect(
          LoginWebViewPolicy.parseDevToolsCookies(<String, dynamic>{}),
          isEmpty,
        );
      },
    );

    test(
      'filterOriginCookies prioritizes host-only and more specific path cookies and blocks other origins',
      () {
        final header = LoginWebViewPolicy.filterOriginCookies(<Cookie>[
          Cookie(
            name: 'sid',
            value: 'host_specific',
            domain: 'www.wnacg.example',
            path: '/users',
          ),
          Cookie(
            name: 'sid',
            value: 'parent_root',
            domain: '.wnacg.example',
            path: '/',
          ),
          Cookie(
            name: 'other',
            value: 'blocked',
            domain: 'evil.example',
            path: '/',
          ),
          Cookie(
            name: 'pref',
            value: 'zh',
            domain: '.wnacg.example',
            path: '/',
          ),
        ], origin: origin);

        expect(header, contains('sid=host_specific'));
        expect(header, isNot(contains('parent_root')));
        expect(header, contains('pref=zh'));
        expect(header, isNot(contains('other=blocked')));
      },
    );
  });

  group('Staged privacy-safe failure hints (SiteLoginScreen & login_state)', () {
    testWidgets(
      'displays distinct staged hints for empty cookie, unauth, challenge, and unconfirmed response without leaking cookie values',
      (WidgetTester tester) async {
        var mode = 'empty';
        SiteLoginWebViewTestBridge? capturedBridge;

        await tester.pumpWidget(
          MaterialApp(
            home: SiteLoginScreen(
              operatingSystemOverride: 'windows',
              hostOverride: _mirror,
              clearOriginCookiesForTest: (_) async {},
              readOriginCookiesForTest: (_) async {
                if (mode == 'empty') return '';
                return 'MPIC_AUTH=super_secret_cookie_value';
              },
              saveCookiesForTest: (_) async {
                switch (mode) {
                  case 'unauth':
                    throw account.AccountException.noLogin(
                      'NO_LOGIN: favorites page requires login',
                      stage: account
                          .AccountFailureStage
                          .siteRejectedUnauthenticated,
                    );
                  case 'challenge':
                    throw account.AccountException.network(
                      'Verification challenge returned',
                      stage: account.AccountFailureStage.challengeOrBlocked,
                    );
                  case 'unconfirmed':
                    throw account.AccountException.invalidResponse(
                      'Unable to confirm authenticated user',
                      stage: account.AccountFailureStage.siteSessionUnconfirmed,
                    );
                }
              },
              webViewBuilderForTest: (context, bridge) {
                capturedBridge = bridge;
                return const SizedBox.expand();
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        capturedBridge!.markWebViewReady();
        await tester.pumpAndSettle();

        Future<void> tapFinish() async {
          await tester.tap(
            find.byKey(const ValueKey('site_login_complete_button')),
          );
          await tester.pumpAndSettle();
        }

        mode = 'empty';
        await tapFinish();
        expect(find.textContaining('未检测到当前分流的登录状态'), findsOneWidget);
        expect(find.textContaining('阶段：'), findsNothing);

        mode = 'unauth';
        await tapFinish();
        expect(find.textContaining('还没有登录成功'), findsOneWidget);
        expect(find.textContaining('阶段：'), findsNothing);
        expect(find.textContaining('super_secret_cookie_value'), findsNothing);

        mode = 'challenge';
        await tapFinish();
        expect(find.textContaining('站点返回风控或人机校验拦截'), findsOneWidget);
        expect(find.textContaining('阶段：'), findsNothing);
        expect(find.textContaining('super_secret_cookie_value'), findsNothing);

        mode = 'unconfirmed';
        await tapFinish();
        expect(find.textContaining('未能确认登录状态'), findsOneWidget);
        expect(find.textContaining('阶段：'), findsNothing);
        expect(find.textContaining('super_secret_cookie_value'), findsNothing);
      },
    );

    test(
      'login_state tracks lastLoginFailureStage and resets cleanly on success/logout',
      () async {
        final store = _MemStore();
        await store.writeCookie(_mirror, 'sid=tok');
        var mode = 'challenge';

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (mode == 'challenge') {
              return _html('<html><body>Just a moment...</body></html>', 403);
            }
            return _html(_mobileAuthedUserCenterHtml, 200);
          }),
        );
        account.configureAccountServiceForTest(service);
        login_state.resetLoginStateForTest();
        host_config.host = _mirror;

        await login_state.initLogin();
        expect(login_state.loginState, login_state.LoginState.fail);
        expect(
          login_state.lastLoginFailureStage,
          account.AccountFailureStage.challengeOrBlocked,
        );

        mode = 'ok';
        await login_state.reloadLogin();
        expect(login_state.loginState, login_state.LoginState.success);
        expect(login_state.lastLoginFailureStage, isNull);
        expect(login_state.loginUserInfo?.nicename, 'MangaReaderTW');

        await login_state.logout();
        expect(login_state.loginState, login_state.LoginState.noLogin);
        expect(login_state.lastLoginFailureStage, isNull);
      },
    );
  });
}
