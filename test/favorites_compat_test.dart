import 'dart:convert' show utf8;
import 'dart:io' show SocketException;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};
  int deleteCalls = 0;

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
    deleteCalls++;
    entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

http.Response _resp(
  String body,
  int statusCode, {
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(utf8.encode(body), statusCode, headers: headers);
}

const String _origin = 'https://www.wnacg.example';

const String _mobileCategoryShellHtml = '''
<!doctype html>
<html>
  <head><title>紳士漫畫移動版-專注分享漢化本子</title></head>
  <body>
    <div class="header">
      <a class="icon head" href="/users-login.html"></a>
    </div>
    <nav class="cate_list">
      <a href="/albums.html">全部漫畫</a>
      <a href="/albums-index-cate-5.html">同人誌</a>
      <a href="/albums-index-cate-6.html">單行本</a>
    </nav>
  </body>
</html>
''';

const String _mobileCategoryShellNoLoginLinkHtml = '''
<!doctype html>
<html>
  <head><title>紳士漫畫移動版-專注分享漢化本子</title></head>
  <body>
    <nav class="cate_list">
      <a href="/albums.html">全部漫畫</a>
      <a href="/albums-index-cate-5.html">同人誌</a>
    </nav>
  </body>
</html>
''';

const String _desktopGuestDeniedHtml = '''
<!doctype html>
<html>
  <body>
    <div id="center_box">
      <div class="title title_c">您沒有權限，需要登錄！</div>
      <div class="admin_field mt15 gray">
        你可以 <a href="javascript:void(0)" onclick="Mui.box.show('/users-login.html')">點擊這裡登錄</a>
        <a href="/">返回首頁</a>
      </div>
    </div>
  </body>
</html>
''';

const String _desktopAuthedUserCenterHtml = '''
<!doctype html>
<html>
  <body>
    <div class="user_info">
      <span class="user_name">DesktopReader</span>
      <a href="/users-users_fav.html">我的收藏</a>
      <a href="/users-favclass.html">書架管理</a>
      <a href="/users-logout.html">退出登錄</a>
    </div>
  </body>
</html>
''';

const String _mobileLoginFormHtml = '''
<!doctype html>
<html>
  <head><title>登錄-紳士漫畫移動版</title></head>
  <body>
    <form id="login_form" action="/users-check_login.html" method="post" onsubmit="return false;">
      <input type="text" name="login_name" />
      <input type="password" name="login_pass" />
      <input type="submit" value="登 錄" />
    </form>
  </body>
</html>
''';

bool _isDesktopUa(http.Request request) {
  final ua = (request.headers['User-Agent'] ?? '').toLowerCase();
  return !ua.contains('mobile') &&
      !ua.contains('iphone') &&
      !ua.contains('android');
}

void main() {
  tearDown(() {
    account.resetAccountServiceForTest();
  });

  group('Favorites save_fav protocol (verified reader-bar POST + form fallback)', () {
    test(
      'supports direct POST /users-save_fav-id-<aid>.html with favc_id when GET returns ret:false without mutating',
      () async {
        final store = _MemorySessionStore();
        await store.writeCookie(_origin, 'MPIC_AUTH=tok_fav');

        final calls = <String>[];
        Map<String, String>? postedFields;

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            expect(request.url.host, 'www.wnacg.example');
            expect(request.followRedirects, isFalse);
            calls.add('${request.method} ${request.url.path}');
            if (request.url.path == '/users-save_fav-id-413056.html' &&
                request.method == 'GET') {
              return _resp('{"ret": false, "html": "請選擇書架"}', 200);
            }
            if (request.url.path == '/users-save_fav-id-413056.html' &&
                request.method == 'POST') {
              postedFields = request.bodyFields;
              return _resp('{"ret": true, "html": "已加入書架"}', 200);
            }
            return _resp('not found', 404);
          }),
        );

        await service.favoriteComic(
          host: _origin,
          comicId: 413056,
          partitionId: 42,
        );

        expect(
          calls,
          equals(<String>[
            'GET /users-save_fav-id-413056.html',
            'POST /users-save_fav-id-413056.html',
          ]),
        );
        expect(postedFields, equals(<String, String>{'favc_id': '42'}));
      },
    );

    test(
      'supports direct POST when GET returns HTTP 405 or non-form HTML and numeric ret:1',
      () async {
        for (final getResp in <http.Response>[
          _resp('Method Not Allowed', 405),
          _resp('<html><body><div>請選擇書架</div></body></html>', 200),
        ]) {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_fav');

          var postCount = 0;
          Map<String, String>? postedFields;

          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              expect(request.url.path, '/users-save_fav-id-5001.html');
              if (request.method == 'GET') {
                return getResp;
              }
              postCount++;
              postedFields = request.bodyFields;
              return _resp('{"ret": 1, "html": "收藏成功"}', 200);
            }),
          );

          await service.favoriteComic(
            host: _origin,
            comicId: 5001,
            partitionId: 7,
          );

          expect(postCount, 1);
          expect(postedFields, equals(<String, String>{'favc_id': '7'}));
        }
      },
    );

    test(
      'never sends duplicate POST when GET already succeeded via JSON or explicit text',
      () async {
        for (final getBody in const <String>[
          '{"ret": true, "html": "已加入書架"}',
          '<html><body><div class="success">收藏成功</div></body></html>',
        ]) {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_fav');

          var postCount = 0;
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.method == 'POST') {
                postCount++;
              }
              return _resp(getBody, 200);
            }),
          );

          await service.favoriteComic(
            host: _origin,
            comicId: 5002,
            partitionId: 9,
          );

          expect(postCount, 0);
        }
      },
    );

    test(
      'rejects bare GET {"ret":true} without partition evidence or explicit save success and never sends POST',
      () async {
        final store = _MemorySessionStore();
        await store.writeCookie(_origin, 'MPIC_AUTH=tok_bare_get');

        final calls = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            calls.add('${request.method} ${request.url.path}');
            if (request.method == 'GET' &&
                request.url.path == '/users-save_fav-id-5007.html') {
              return _resp('{"ret":true}', 200);
            }
            return _resp('not found', 404);
          }),
        );

        await expectLater(
          service.favoriteComic(host: _origin, comicId: 5007, partitionId: 9),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.invalidResponse,
            ),
          ),
        );
        expect(calls, equals(<String>['GET /users-save_fav-id-5007.html']));
      },
    );

    test(
      'refuses direct POST when partitionId <= 0 (site has no default shelf) and never guesses routes',
      () async {
        final store = _MemorySessionStore();
        await store.writeCookie(_origin, 'MPIC_AUTH=tok_fav');

        final postPaths = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.method == 'POST') {
              postPaths.add(request.url.path);
            }
            return _resp('{"ret": false, "html": "請選擇書架"}', 200);
          }),
        );

        await expectLater(
          service.favoriteComic(host: _origin, comicId: 5003, partitionId: 0),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.invalidResponse,
            ),
          ),
        );
        expect(postPaths, isEmpty);
      },
    );

    test(
      'rejects save_fav failure, numeric ret:0, empty JSON, unauth JSON/HTML, and challenge without sending POST on unauth/challenge',
      () async {
        // 1. Unauthenticated JSON on GET -> NO_LOGIN immediately, 0 POSTs.
        for (final unauthJson in const <String>[
          '{"ret": false, "html": "您沒有權限，需要登錄！"}',
          '{"ok": 0, "err": "請先登入", "login": 1}',
        ]) {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_secret');
          var postCount = 0;
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.method == 'POST') postCount++;
              return _resp(unauthJson, 200);
            }),
          );
          await expectLater(
            service.favoriteComic(
              host: _origin,
              comicId: 5004,
              partitionId: 12,
            ),
            throwsA(
              isA<account.AccountException>()
                  .having(
                    (e) => e.kind,
                    'kind',
                    account.AccountErrorKind.noLogin,
                  )
                  .having(
                    (e) => '$e',
                    'no leak',
                    isNot(contains('tok_secret')),
                  ),
            ),
          );
          expect(postCount, 0);
        }

        // 2. WAF challenge on GET -> challengeOrBlocked, 0 POSTs.
        {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_secret');
          var postCount = 0;
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.method == 'POST') postCount++;
              return _resp(
                '<html><head><title>Just a moment...</title></head><body>Checking your browser before accessing</body></html>',
                200,
              );
            }),
          );
          await expectLater(
            service.favoriteComic(
              host: _origin,
              comicId: 5004,
              partitionId: 12,
            ),
            throwsA(
              isA<account.AccountException>()
                  .having(
                    (e) => e.kind,
                    'kind',
                    account.AccountErrorKind.network,
                  )
                  .having(
                    (e) => e.stage,
                    'stage',
                    account.AccountFailureStage.challengeOrBlocked,
                  ),
            ),
          );
          expect(postCount, 0);
        }

        // 3. POST returns failure shapes -> invalidResponse (never false success).
        for (final badPostBody in const <String>[
          '{"ret": false, "html": "收藏失敗"}',
          '{"ret": 0, "html": "參數錯誤"}',
          '{"ret": "0"}',
          '{"ok": 0, "err": "busy"}',
          '{}',
          '<html><body><div>收藏失敗</div></body></html>',
          '<html><body><div>未知頁面</div></body></html>',
          '',
        ]) {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_secret');
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.method == 'GET') {
                return _resp('{"ret": false, "html": "請選擇書架"}', 200);
              }
              return _resp(badPostBody, 200);
            }),
          );
          await expectLater(
            service.favoriteComic(
              host: _origin,
              comicId: 5005,
              partitionId: 12,
            ),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.invalidResponse,
              ),
            ),
            reason: 'Expected failure for POST body: $badPostBody',
          );
        }
      },
    );
  });

  group('Favorites fav_del protocol (real-site text & strict response judgment)', () {
    test(
      'accepts verified real-site 刪除收藏成功 / 删除收藏成功 / alert / redirect responses',
      () async {
        final successBodies = <String>[
          '刪除收藏成功',
          '删除收藏成功',
          '<html><body><div id="center_box"><div class="title">刪除收藏成功</div></div></body></html>',
          "<script>alert('刪除收藏成功');location.href='/users-users_fav.html';</script>",
          '{"ret": 1, "html": "刪除收藏成功"}',
        ];

        for (final body in successBodies) {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_del');

          var callCount = 0;
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              callCount++;
              expect(request.method, 'GET');
              expect(request.url.path, '/users-fav_del-aid-413056.html');
              return _resp(body, 200);
            }),
          );

          await service.deleteFavourite(host: _origin, favouriteId: 413056);
          expect(callCount, 1);
        }

        // Same-origin 302 redirect back to favorites list after deletion.
        final store = _MemorySessionStore();
        await store.writeCookie(_origin, 'MPIC_AUTH=tok_del');
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-fav_del-aid-413056.html') {
              return _resp(
                '',
                302,
                headers: const <String, String>{
                  'location': '/users-users_fav.html',
                },
              );
            }
            if (request.url.path == '/users-users_fav.html') {
              return _resp(
                '<html><body><a href="/users-logout.html">退出</a><div class="fav_list"></div></body></html>',
                200,
              );
            }
            return _resp('not found', 404);
          }),
        );
        await service.deleteFavourite(host: _origin, favouriteId: 413056);
      },
    );

    test(
      'rejects ambiguous HTML, inline JS config string false-match, failure text, JSON ret:0, unauth, and challenge on fav_del',
      () async {
        // Must NOT falsely succeed on inline JS config (`favDelOk: '刪除收藏成功'`),
        // empty body, failure HTML, or unrecognized JSON.
        for (final badBody in const <String>[
          "<html><body><script>window.mReader={cfg:{favDelOk:'刪除收藏成功'}};</script><div>頁面異常</div></body></html>",
          '<html><body><div class="failed">操作失敗，記錄不存在</div></body></html>',
          '<html><body><div>找不到該收藏</div></body></html>',
          '',
          '{"ret": 0, "html": "刪除失敗"}',
          '{}',
        ]) {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_del');
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async => _resp(badBody, 200)),
          );
          await expectLater(
            service.deleteFavourite(host: _origin, favouriteId: 413056),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.invalidResponse,
              ),
            ),
            reason: 'fav_del must not falsely succeed on: $badBody',
          );
        }

        // Guest denial -> NO_LOGIN.
        {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_del');
          final service = account.AccountService(
            store: store,
            client: MockClient(
              (request) async => _resp(_desktopGuestDeniedHtml, 200),
            ),
          );
          await expectLater(
            service.deleteFavourite(host: _origin, favouriteId: 413056),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.noLogin,
              ),
            ),
          );
        }

        // HTTP 200 Cloudflare challenge -> challengeOrBlocked.
        {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_del');
          final service = account.AccountService(
            store: store,
            client: MockClient(
              (request) async => _resp(
                '<html><head><title>Just a moment...</title></head><body>_cf_chl_opt</body></html>',
                200,
              ),
            ),
          );
          await expectLater(
            service.deleteFavourite(host: _origin, favouriteId: 413056),
            throwsA(
              isA<account.AccountException>()
                  .having(
                    (e) => e.kind,
                    'kind',
                    account.AccountErrorKind.network,
                  )
                  .having(
                    (e) => e.stage,
                    'stage',
                    account.AccountFailureStage.challengeOrBlocked,
                  ),
            ),
          );
        }
      },
    );
  });

  group('Bookshelf entry /users-favclass.html recognition & no write guessing', () {
    test(
      'recognizes /users-favclass.html as manage route (not favorites list), confirms form on /users-favclass.html, and rejects unconfirmed writes',
      () async {
        final store = _MemorySessionStore();
        await store.writeCookie(_origin, 'MPIC_AUTH=tok_shelf');

        final requested = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            requested.add('${request.method} ${request.url.path}');
            if (request.url.path == '/users-login.html') {
              return _resp(_mobileLoginFormHtml, 200);
            }
            if (request.url.path == '/users-users_fav.html') {
              return _resp('''
              <html><body>
                <a href="/users-logout.html">退出登錄</a>
                <a href="/users-favclass.html">去建立書架</a>
              </body></html>
              ''', 200);
            }
            if (request.url.path == '/users-favclass.html') {
              return _resp('''
              <html><body>
                <a href="/users-logout.html">退出登錄</a>
                <form action="/users-favclass_add.html" method="post">
                  <input type="text" name="cname" />
                  <button type="submit">新建書架</button>
                </form>
              </body></html>
              ''', 200);
            }
            if (request.url.path == '/users-favclass_add.html' &&
                request.method == 'POST') {
              expect(request.bodyFields['cname'], '我的書架');
              return _resp('{"ret": true}', 200);
            }
            return _resp('not found', 404);
          }),
        );

        // Should read /users-favclass.html and submit only the confirmed form.
        await service.createFavoritesPartition(host: _origin, name: '我的書架');
        expect(requested, contains('GET /users-favclass.html'));
        expect(requested, contains('POST /users-favclass_add.html'));

        // Rename has no confirmed form/link on /users-favclass.html -> must refuse without guessing.
        final beforeCount = requested.length;
        await expectLater(
          service.renameFavoritesPartition(host: _origin, id: 10, name: '新名稱'),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.unsupportedRoute,
            ),
          ),
        );
        final afterOps = requested.sublist(beforeCount);
        expect(afterOps.where((r) => r.startsWith('POST ')), isEmpty);
      },
    );

    test(
      'recognizes authenticated /users-users_fav.html with same-origin logout link even when 0 comics',
      () async {
        final store = _MemorySessionStore();
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html') {
              return _resp(_mobileLoginFormHtml, 200);
            }
            if (request.url.path == '/users-users_fav.html') {
              // Weak shelf links alone no longer confirm login (authcore).
              return _resp(
                '<html><body><a href="/users-logout.html">退出</a><a href="/users-favclass.html">去建立書架</a></body></html>',
                200,
              );
            }
            return _resp('not found', 404);
          }),
        );

        await service.setCookies(host: _origin, cookie: 'MPIC_AUTH=tok_zero');
        expect(await service.hasSession(host: _origin), isTrue);
      },
    );
  });

  group(
    'Post-login response judgment: Mobile UA shell fallback & session preservation',
    () {
      test(
        'succeeds via Desktop UA /users.html fallback when Mobile UA returns category shell for logged-in user',
        () async {
          final store = _MemorySessionStore();
          final observedDesktopPaths = <String>[];

          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              final isDesktop = _isDesktopUa(request);
              if (isDesktop) {
                observedDesktopPaths.add(request.url.path);
              }
              if (request.url.path == '/users-login.html') {
                return _resp(_mobileLoginFormHtml, 200);
              }
              if (request.url.path == '/users-users_fav.html' && !isDesktop) {
                return _resp(_mobileCategoryShellHtml, 200);
              }
              if (request.url.path == '/users.html' && !isDesktop) {
                return _resp(_mobileCategoryShellHtml, 200);
              }
              if (request.url.path == '/users.html' && isDesktop) {
                return _resp(_desktopAuthedUserCenterHtml, 200);
              }
              return _resp('not found', 404);
            }),
          );

          await service.setCookies(
            host: _origin,
            cookie: 'MPIC_AUTH=valid_mobile_shell',
          );
          final user = await service.loginUser(host: _origin);
          expect(user.nicename, 'DesktopReader');
          expect(observedDesktopPaths, contains('/users.html'));
        },
      );

      test(
        'succeeds via Desktop UA fallback when /users-login.html redirects to mobile homepage/shell without user markers',
        () async {
          final store = _MemorySessionStore();
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              final isDesktop = _isDesktopUa(request);
              if (request.url.path == '/users-login.html') {
                return _resp(
                  '',
                  302,
                  headers: const <String, String>{'location': '/'},
                );
              }
              if (request.url.path == '/' && !isDesktop) {
                return _resp(_mobileCategoryShellNoLoginLinkHtml, 200);
              }
              if (request.url.path == '/users-users_fav.html' && !isDesktop) {
                return _resp(_mobileCategoryShellNoLoginLinkHtml, 200);
              }
              if (request.url.path == '/users.html' && isDesktop) {
                return _resp(_desktopAuthedUserCenterHtml, 200);
              }
              return _resp('not found', 404);
            }),
          );

          await service.setCookies(
            host: _origin,
            cookie: 'MPIC_AUTH=valid_home_redirect',
          );
          final user = await service.loginUser(host: _origin);
          expect(user.nicename, 'DesktopReader');
        },
      );

      test(
        'strictly rejects guest when Mobile UA returns category shell without denial text and Desktop UA returns 您沒有權限，需要登錄！',
        () async {
          final store = _MemorySessionStore();
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              final isDesktop = _isDesktopUa(request);
              if (request.url.path == '/users-login.html') {
                return _resp(_mobileLoginFormHtml, 200);
              }
              if (!isDesktop &&
                  (request.url.path == '/users-users_fav.html' ||
                      request.url.path == '/users.html')) {
                return _resp(_mobileCategoryShellNoLoginLinkHtml, 200);
              }
              if (isDesktop && request.url.path == '/users.html') {
                return _resp(_desktopGuestDeniedHtml, 200);
              }
              return _resp('not found', 404);
            }),
          );

          await expectLater(
            service.setCookies(
              host: _origin,
              cookie: 'guest_cookie=secret_guest_val',
            ),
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
                    'no leak',
                    isNot(contains('secret_guest_val')),
                  ),
            ),
          );
          expect(await service.hasSession(host: _origin), isFalse);
        },
      );

      test(
        'never clears persisted session cookie on any loginUser verification failure (unauth, challenge, network, unconfirmed, cross-origin, or Set-Cookie deletion)',
        () async {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=keep_this_session');

          var mode = 'unauth';
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              switch (mode) {
                case 'unauth':
                  return _resp(
                    _desktopGuestDeniedHtml,
                    200,
                    headers: const <String, String>{
                      'set-cookie': 'MPIC_AUTH=deleted; Path=/',
                    },
                  );
                case 'network':
                  throw const SocketException('Temporary DNS failure');
                case 'challenge':
                  return _resp(
                    '<html><head><title>Just a moment...</title></head><body>Checking your browser before accessing</body></html>',
                    200,
                  );
                case 'unconfirmed':
                  return _resp(
                    '<html><body><div>Temporary maintenance page</div></body></html>',
                    200,
                  );
                case 'cross_origin':
                  return _resp(
                    '',
                    302,
                    headers: const <String, String>{
                      'location': 'https://other-host.example/users.html',
                    },
                  );
                default:
                  return _resp('not found', 404);
              }
            }),
          );

          for (final failureMode in const <String>[
            'unauth',
            'network',
            'challenge',
            'unconfirmed',
            'cross_origin',
            'not_found',
          ]) {
            mode = failureMode;
            await expectLater(
              service.loginUser(host: _origin),
              throwsA(isA<account.AccountException>()),
              reason: 'Expected loginUser to throw for mode=$failureMode',
            );
            expect(
              await service.hasSession(host: _origin),
              isTrue,
              reason:
                  'Session must remain stored after failed check mode=$failureMode',
            );
            expect(
              store.entries[_origin],
              'MPIC_AUTH=keep_this_session',
              reason:
                  'Stored cookie value must remain intact for mode=$failureMode',
            );
            expect(store.deleteCalls, 0);
          }
        },
      );
    },
  );

  group('Account review regressions (AR-01..AR-05)', () {
    test(
      'AR-01: rejects ambiguous, conflicting, failure, or redirected GET save_fav responses without fallback POST and allows alert-only GET success',
      () async {
        for (final ambiguousGetBody in const <String>[
          '{}',
          '{"data": 1}',
          '{"status": "done"}',
          '{"html": "已加入書架"}',
          '{"ret": false, "html": "已加入書架"}',
          '{"ret": false, "html": "請勿重複收藏"}',
          '<html><body><div class="failed">請勿重複</div><div>已加入書架</div></body></html>',
          "<html><body><div>跳轉中</div><script>alert('已加入書架');</script></body></html>",
          '<html><body><div class="failed">操作失敗</div></body></html>',
          '<html><body><div>系統維護中</div></body></html>',
          '',
        ]) {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_ar01');
          var getCount = 0;
          var postCount = 0;

          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.method == 'GET') getCount++;
              if (request.method == 'POST') postCount++;
              return _resp(ambiguousGetBody, 200);
            }),
          );

          await expectLater(
            service.favoriteComic(host: _origin, comicId: 5101, partitionId: 9),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.invalidResponse,
              ),
            ),
            reason:
                'Ambiguous GET must not fall back to POST: $ambiguousGetBody',
          );
          expect(getCount, 1);
          expect(postCount, 0);
        }

        // GET 302 redirect away to /users-users_fav.html must not trigger fallback POST.
        {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_ar01_redir');
          var postCount = 0;
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.method == 'POST') postCount++;
              if (request.url.path == '/users-save_fav-id-5102.html') {
                return _resp(
                  '',
                  302,
                  headers: const <String, String>{
                    'location': '/users-users_fav.html',
                  },
                );
              }
              if (request.url.path == '/users-users_fav.html') {
                return _resp(
                  '<html><body><a href="/users-logout.html">退出</a><div class="fav_list"></div></body></html>',
                  200,
                );
              }
              return _resp('not found', 404);
            }),
          );

          await expectLater(
            service.favoriteComic(host: _origin, comicId: 5102, partitionId: 9),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.invalidResponse,
              ),
            ),
          );
          expect(postCount, 0);
        }

        // Alert-only explicit GET success still completes without duplicate POST.
        {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_ar01_alert');
          var getCount = 0;
          var postCount = 0;
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.method == 'GET') getCount++;
              if (request.method == 'POST') postCount++;
              return _resp("<script>alert('已加入書架');</script>", 200);
            }),
          );

          await service.favoriteComic(
            host: _origin,
            comicId: 5103,
            partitionId: 9,
          );
          expect(getCount, 1);
          expect(postCount, 0);
        }
      },
    );

    test(
      'AR-02: rejects HTTP 307/308 redirects on save_fav POST without replaying write and blocks cross-origin 307',
      () async {
        for (final statusCode in const <int>[307, 308]) {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_ar02');
          var postCount = 0;

          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.method == 'GET') {
                return _resp('{"ret": false, "html": "請選擇書架"}', 200);
              }
              if (request.method == 'POST') {
                postCount++;
                return _resp(
                  '',
                  statusCode,
                  headers: const <String, String>{
                    'location': '/users-save_fav-id-5104.html?retry=1',
                  },
                );
              }
              return _resp('not found', 404);
            }),
          );

          await expectLater(
            service.favoriteComic(
              host: _origin,
              comicId: 5104,
              partitionId: 12,
            ),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.invalidResponse,
              ),
            ),
            reason: 'POST HTTP $statusCode must not replay write',
          );
          expect(postCount, 1);
        }

        // Cross-origin 307 on confirmed form POST throws crossOriginBlocked with 1 POST.
        {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_ar02_x');
          var postCount = 0;
          final hosts = <String>[];
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              hosts.add(request.url.host);
              if (request.method == 'GET') {
                return _resp('''
                <html><body>
                  <form action="/users-save_fav-id-5105.html" method="post">
                    <select name="favc_id"><option value="12">書架</option></select>
                  </form>
                </body></html>
                ''', 200);
              }
              postCount++;
              return _resp(
                '',
                307,
                headers: const <String, String>{
                  'location':
                      'https://evil.example/users-save_fav-id-5105.html',
                },
              );
            }),
          );

          await expectLater(
            service.favoriteComic(
              host: _origin,
              comicId: 5105,
              partitionId: 12,
            ),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.crossOriginBlocked,
              ),
            ),
          );
          expect(postCount, 1);
          expect(hosts, everyElement('www.wnacg.example'));
        }
      },
    );

    test(
      'AR-03: enforces explicit partitionId and confirmed save_fav form binding without guessing or unconfirmed POST',
      () async {
        // 1. partitionId <= 0 issues 0 HTTP requests (never falls back to GET/form default).
        for (final invalidPartitionId in const <int>[0, -1]) {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_ar03');
          var requestCount = 0;
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              requestCount++;
              return _resp('{"ret": true}', 200);
            }),
          );

          await expectLater(
            service.favoriteComic(
              host: _origin,
              comicId: 5110,
              partitionId: invalidPartitionId,
            ),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.invalidResponse,
              ),
            ),
          );
          expect(requestCount, 0);
        }

        // 2. Unconfirmed form action (wrong comic ID or unrelated path) -> unsupportedRoute, 0 POST.
        for (final badFormHtml in const <String>[
          '<html><body><form action="/users-save_fav-id-9999.html" method="post"><select name="favc_id"><option value="20">A</option></select></form></body></html>',
          '<html><body><form action="/other-submit.html" method="post"><select name="favc_id"><option value="20">A</option></select></form></body></html>',
        ]) {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_ar03_form');
          var postCount = 0;
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.method == 'POST') postCount++;
              return _resp(badFormHtml, 200);
            }),
          );
          await expectLater(
            service.favoriteComic(
              host: _origin,
              comicId: 5110,
              partitionId: 20,
            ),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.unsupportedRoute,
              ),
            ),
          );
          expect(postCount, 0);
        }

        // 3. Confirmed save_fav form without matching partition binding -> invalidResponse, 0 POST.
        for (final unboundFormHtml in const <String>[
          '<html><body><form action="/users-save_fav-id-5110.html" method="post"><input type="hidden" name="csrf" value="c1" /></form></body></html>',
          '<html><body><form action="/users-save_fav-id-5110.html" method="post"><select name="lang"><option value="zh">中文</option></select></form></body></html>',
          '<html><body><form action="/users-save_fav-id-5110.html" method="post"><select name="favc_id"></select></form></body></html>',
          '<html><body><form action="/users-save_fav-id-5110.html" method="post"><input type="radio" name="favc_id" value="10" /></form></body></html>',
        ]) {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_ar03_bind');
          var postCount = 0;
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.method == 'POST') postCount++;
              return _resp(unboundFormHtml, 200);
            }),
          );
          await expectLater(
            service.favoriteComic(
              host: _origin,
              comicId: 5110,
              partitionId: 20,
            ),
            throwsA(
              isA<account.AccountException>().having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.invalidResponse,
              ),
            ),
          );
          expect(postCount, 0);
        }

        // 4. Confirmed save_fav form with matching radio option succeeds cleanly.
        {
          final store = _MemorySessionStore();
          await store.writeCookie(_origin, 'MPIC_AUTH=tok_ar03_radio');
          Map<String, String>? postedFields;
          var postCount = 0;
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.method == 'GET') {
                return _resp('''
                <html><body>
                  <form action="/users-save_fav-id-5110.html" method="post">
                    <input type="hidden" name="csrf" value="tok_r" />
                    <input type="radio" name="favc_id" value="10" />
                    <input type="radio" name="favc_id" value="20" />
                  </form>
                </body></html>
                ''', 200);
              }
              postCount++;
              postedFields = request.bodyFields;
              return _resp('{"ret": true}', 200);
            }),
          );
          await service.favoriteComic(
            host: _origin,
            comicId: 5110,
            partitionId: 20,
          );
          expect(postCount, 1);
          expect(
            postedFields,
            equals(<String, String>{'csrf': 'tok_r', 'favc_id': '20'}),
          );
        }
      },
    );

    test(
      'AR-04: rejects cross-origin and unrecognized folder/login markers during session verification',
      () async {
        // 1. Foreign/HTTP/invalid markers on /users-users_fav.html must NOT confirm login.
        for (final spoofedFavHtml in const <String>[
          '<html><body><a href="https://evil.example/users-favclass.html">去建立書架</a></body></html>',
          '<html><body><a href="http://www.wnacg.example/users-favclass.html">去建立書架</a></body></html>',
          '<html><body><a href="https://evil.example/users-fav_del-aid-100.html">刪除</a></body></html>',
          '<html><body><a href="https://evil.example/users-logout.html">退出</a></body></html>',
          '<html><body><a href="https://evil.example/users.html">SpoofedUser</a></body></html>',
          '<html><body><div class="fav_sidebar"><a href="/users-users_fav-c-0.html">零</a></div></body></html>',
          '<html><body><div class="fav_sidebar"></div></body></html>',
        ]) {
          final store = _MemorySessionStore();
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.url.path == '/users-login.html') {
                return _resp(_mobileLoginFormHtml, 200);
              }
              if (request.url.path == '/users-users_fav.html') {
                return _resp(spoofedFavHtml, 200);
              }
              return _resp('not found', 404);
            }),
          );

          await expectLater(
            service.setCookies(host: _origin, cookie: 'MPIC_AUTH=tok_spoof'),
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
            reason:
                'Must not trust spoofed/unrecognized marker: $spoofedFavHtml',
          );
          expect(await service.hasSession(host: _origin), isFalse);
        }

        // 2. Guest favorites page with login link + /users-favclass.html is rejected as NO_LOGIN.
        {
          final store = _MemorySessionStore();
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.url.path == '/users-login.html') {
                return _resp(_mobileLoginFormHtml, 200);
              }
              if (request.url.path == '/users-users_fav.html') {
                return _resp(
                  '<html><body><a href="/users-login.html">登錄</a><a href="/users-favclass.html">去建立書架</a></body></html>',
                  200,
                );
              }
              return _resp('not found', 404);
            }),
          );

          await expectLater(
            service.setCookies(
              host: _origin,
              cookie: 'MPIC_AUTH=tok_guest_fav',
            ),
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
                  ),
            ),
          );
          expect(await service.hasSession(host: _origin), isFalse);
        }

        // 3. Guest denial page with injected foreign logout link still rejects as NO_LOGIN.
        {
          final store = _MemorySessionStore();
          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              if (request.url.path == '/users-login.html') {
                return _resp(_mobileLoginFormHtml, 200);
              }
              if (request.url.path == '/users-users_fav.html') {
                return _resp(
                  '<html><body><div>您沒有權限，需要登錄！</div><a href="https://evil.example/users-logout.html">退出</a></body></html>',
                  200,
                );
              }
              return _resp('not found', 404);
            }),
          );

          await expectLater(
            service.setCookies(
              host: _origin,
              cookie: 'MPIC_AUTH=tok_foreign_lo',
            ),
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
                  ),
            ),
          );
          expect(await service.hasSession(host: _origin), isFalse);
        }
      },
    );

    test(
      'AR-05: ignores cross-origin fav_del id in favorite list and rejects cross-origin markers on folder readback',
      () async {
        final store = _MemorySessionStore();
        await store.writeCookie(_origin, 'MPIC_AUTH=tok_ar05');

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html') {
              return _resp(
                '',
                302,
                headers: const <String, String>{
                  'location': '/users-users_fav.html',
                },
              );
            }
            if (request.url.path == '/users-users_fav.html') {
              return _resp('''
              <html><body>
                <a href="/users-logout.html">退出</a>
                <div class="fav_sidebar">
                  <a href="/users-users_fav-c-42.html">1</a>
                </div>
                <ul class="fav_list">
                  <li class="gallary_item">
                    <a href="/photos-index-aid-6001.html" title="Foreign Del Link">Foreign Del Link</a>
                    <a href="https://evil.example/users-fav_del-aid-9999.html">删除</a>
                  </li>
                </ul>
              </body></html>
              ''', 200);
            }
            if (request.url.path == '/users-users_fav-c-42.html') {
              return _resp(
                '<html><body><a href="https://evil.example/users-favclass.html">書架管理</a></body></html>',
                200,
              );
            }
            return _resp('not found', 404);
          }),
        );

        final list = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(list.comics.single.id, 6001);
        expect(list.comics.single.favouriteId, 0);

        await expectLater(
          service.favoriteList(
            host: _origin,
            partitionId: 42,
            page: 1,
            verifySelectedFolder: true,
          ),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.invalidResponse,
            ),
          ),
        );
      },
    );
  });
}
