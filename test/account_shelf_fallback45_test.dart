import 'dart:convert' show utf8;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;

class _InMemorySessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    entries[account.normalizeHttpsOrigin(origin)] =
        account.sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

const String _origin = 'https://mirror-a.example';

http.Response _html(
  String body, {
  int statusCode = 200,
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: headers,
  );
}

const String _userCenterHtml = '''
<!doctype html>
<html>
  <body>
    <div class="user_name">AliceTester</div>
    <nav>
      <a href="/users-users_fav.html">我的收藏</a>
      <a href="/users-logout.html">退出</a>
    </nav>
  </body>
</html>
''';

const String _mobileUnrecognizedAllShelfHtml = '''
<!doctype html>
<html>
  <body>
    <div class="user_name">AliceTester</div>
    <a href="/users-logout.html">退出</a>
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      <a href="/users-users_fav-c-10.html">精选本子</a>
    </div>
    <select name="favc_id">
      <option value="0">全部</option>
      <option value="10">精选本子</option>
    </select>
    <div class="m_shelf_grid">
      <div class="m_card">
        <a href="/photos-index-aid-3001.html" title="Mobile Shelf Item">Mobile Shelf Item</a>
      </div>
    </div>
  </body>
</html>
''';

const String _desktopRestoredAllShelfHtml = '''
<!doctype html>
<html>
  <body>
    <div class="user_name">AliceTester</div>
    <a href="/users-logout.html">退出</a>
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      <a href="/users-users_fav-c-10.html">精选本子</a>
    </div>
    <ul class="fav_list">
      <li class="gallary_item">
        <a href="/photos-index-aid-3001.html" title="Restored Comic">
          <img src="https://img.cdn.example/3001.jpg" />
        </a>
        <a href="/users-fav_del-aid-9301.html">删除</a>
      </li>
    </ul>
    <div class="paginator">
      <a href="/users-users_fav-page-1.html">1</a>
      <a href="/users-users_fav-page-2.html">2</a>
    </div>
  </body>
</html>
''';

const String _defaultOnlyWithoutListHtml = '''
<!doctype html>
<html>
  <body>
    <div class="user_name">AliceTester</div>
    <a href="/users-logout.html">退出</a>
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
    </div>
    <select name="favc_id">
      <option value="0">全部</option>
    </select>
  </body>
</html>
''';

const String _confirmedEmptyShelfHtml = '''
<!doctype html>
<html>
  <body>
    <a href="/users-logout.html">退出</a>
    <ul class="fav_list"></ul>
  </body>
</html>
''';

const String _mobileUnrecognizedFolder10Html = '''
<!doctype html>
<html>
  <body>
    <div class="user_name">AliceTester</div>
    <a href="/users-logout.html">退出</a>
    <div class="m_folder_body">
      <div class="m_card">
        <a href="/photos-index-aid-4010.html" title="Folder Comic">Folder Comic</a>
      </div>
    </div>
  </body>
</html>
''';

const String _desktopRestoredFolder10Html = '''
<!doctype html>
<html>
  <body>
    <a href="/users-logout.html">退出</a>
    <ul class="fav_list">
      <li class="gallary_item">
        <a href="/photos-index-aid-4010.html" title="Folder Comic">
          <img src="https://img.cdn.example/4010.jpg" />
        </a>
        <a href="/users-fav_del-aid-9410.html">删除</a>
      </li>
    </ul>
  </body>
</html>
''';

Future<account.AccountService> _warmService({
  required _InMemorySessionStore store,
  required Future<http.Response> Function(http.Request request) handler,
  String userAgent = account.accountDefaultUserAgent,
}) async {
  await store.writeCookie(_origin, 'sid=secret_session_45');
  final service = account.AccountService(
    store: store,
    userAgent: userAgent,
    client: MockClient(handler),
  );
  return service;
}

void main() {
  group('Shelf +45 single desktop-UA read-only fallback', () {
    test('verified all-shelf F10 shell gets one guarded desktop read', () async {
      final requests = <http.Request>[];
      var desktop = _desktopRestoredAllShelfHtml;
      var mobile = '<html><body><main>我的書架</main></body></html>';
      final service = await _warmService(
        store: _InMemorySessionStore(),
        handler: (request) async {
          expect(request.method, 'GET');
          expect(request.url.origin, _origin);
          if (request.url.path == '/users-login.html') {
            return _html(_userCenterHtml);
          }
          expect(request.url.path, account.verifiedFavoritesPath);
          requests.add(request);
          final isDesktop =
              request.headers['User-Agent'] == account.accountDesktopUserAgent;
          return _html(isDesktop ? desktop : mobile);
        },
      );
      await expectLater(
        service.favoriteList(host: _origin, partitionId: 0, page: 1),
        throwsA(predicate((e) => account.favoriteListIssueCode(e) == 'F10')),
      );
      expect(requests, hasLength(1));
      requests.clear();
      await service.loginUser(host: _origin);
      final reader = service.favoritePageReader(
        host: _origin,
        partitionId: 0,
        expectedSession: service.currentSessionToken(host: _origin),
      );
      expect((await reader(1)).comics.single.id, 3001);
      expect(requests.map((r) => r.headers['User-Agent']), [
        account.accountDefaultUserAgent,
        account.accountDesktopUserAgent,
      ]);

      requests.clear();
      mobile = _defaultOnlyWithoutListHtml + ' ' * 32768;
      desktop = _defaultOnlyWithoutListHtml;
      await expectLater(
        service.favoriteList(host: _origin, partitionId: 0, page: 1),
        throwsA(predicate((e) => account.favoriteListIssueCode(e) == 'F10/D10')),
      );
      expect(requests, hasLength(2));

      requests.clear();
      mobile = '<html><body>系统维护中，请稍后再试</body></html>';
      await expectLater(
        service.favoriteList(host: _origin, partitionId: 0, page: 1),
        throwsA(isA<account.AccountException>()),
      );
      expect(requests, hasLength(1));
    });

    test('restores all-shelf list with single desktop GET on same verified URL',
        () async {
      final store = _InMemorySessionStore();
      final requests = <http.Request>[];
      final service = await _warmService(
        store: store,
        handler: (request) async {
          requests.add(request);
          expect(request.method, 'GET');
          expect(request.followRedirects, isFalse);
          expect(request.headers['Cookie'], 'sid=secret_session_45');

          if (request.url.path == '/users-login.html') {
            return _html(
              '',
              statusCode: 302,
              headers: const <String, String>{'location': '/users.html'},
            );
          }
          if (request.url.path == '/users.html') {
            return _html(_userCenterHtml);
          }
          if (request.url.path == '/users-users_fav.html') {
            if (request.headers['User-Agent'] ==
                account.accountDesktopUserAgent) {
              return _html(_desktopRestoredAllShelfHtml);
            }
            return _html(_mobileUnrecognizedAllShelfHtml);
          }
          return _html('not found', statusCode: 404);
        },
      );

      // Warm route cache via folder discovery (same flow as FavouriteScreen).
      final folders = await service.favoritesPartitions(host: _origin);
      expect(folders.partitionList.map((e) => e.id), equals(<int>[10]));
      requests.clear();

      final result = await service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 1,
      );
      expect(result.comics.length, 1);
      expect(result.comics.single.id, 3001);
      expect(result.comics.single.title, 'Restored Comic');
      expect(result.comics.single.favouriteId, 9301);
      expect(result.maxPage, 2);

      // Exactly one mobile GET + one desktop fallback GET to the exact same URL.
      expect(requests.length, 2);
      expect(requests[0].url.toString(), '$_origin/users-users_fav.html');
      expect(requests[0].headers['User-Agent'], account.accountDefaultUserAgent);
      expect(requests[1].url.toString(), '$_origin/users-users_fav.html');
      expect(requests[1].headers['User-Agent'], account.accountDesktopUserAgent);
    });

    test('restores confirmed folder list with single desktop GET', () async {
      final store = _InMemorySessionStore();
      final requests = <http.Request>[];
      final service = await _warmService(
        store: store,
        handler: (request) async {
          requests.add(request);
          if (request.url.path == '/users-login.html') {
            return _html(
              '',
              statusCode: 302,
              headers: const <String, String>{'location': '/users.html'},
            );
          }
          if (request.url.path == '/users.html') {
            return _html(_userCenterHtml);
          }
          if (request.url.path == '/users-users_fav.html') {
            return _html(_desktopRestoredAllShelfHtml);
          }
          if (request.url.path == '/users-users_fav-c-10.html') {
            if (request.headers['User-Agent'] ==
                account.accountDesktopUserAgent) {
              return _html(_desktopRestoredFolder10Html);
            }
            return _html(_mobileUnrecognizedFolder10Html);
          }
          return _html('not found', statusCode: 404);
        },
      );

      await service.favoritesPartitions(host: _origin);
      requests.clear();

      final result = await service.favoriteList(
        host: _origin,
        partitionId: 10,
        page: 1,
      );
      expect(result.comics.length, 1);
      expect(result.comics.single.id, 4010);
      expect(result.comics.single.favouriteId, 9410);

      final desktopGets = requests
          .where(
            (r) => r.headers['User-Agent'] == account.accountDesktopUserAgent,
          )
          .toList();
      expect(desktopGets.length, 1);
      expect(
        desktopGets.single.url.toString(),
        '$_origin/users-users_fav-c-10.html',
      );
    });

    test('normal mobile list and confirmed empty list issue no extra GET',
        () async {
      final store = _InMemorySessionStore();
      var returnEmpty = false;
      final requests = <http.Request>[];
      final service = await _warmService(
        store: store,
        handler: (request) async {
          requests.add(request);
          if (request.url.path == '/users-login.html') {
            return _html(
              '',
              statusCode: 302,
              headers: const <String, String>{'location': '/users.html'},
            );
          }
          if (request.url.path == '/users.html') {
            return _html(_userCenterHtml);
          }
          if (request.url.path == '/users-users_fav.html') {
            return _html(
              returnEmpty ? _confirmedEmptyShelfHtml : _desktopRestoredAllShelfHtml,
            );
          }
          return _html('not found', statusCode: 404);
        },
      );

      await service.favoritesPartitions(host: _origin);
      requests.clear();

      final normal = await service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 1,
      );
      expect(normal.comics.length, 1);
      expect(requests.length, 1);
      expect(requests.single.headers['User-Agent'], account.accountDefaultUserAgent);

      requests.clear();
      returnEmpty = true;
      final empty = await service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 1,
      );
      expect(empty.comics, isEmpty);
      expect(requests.length, 1);
      expect(requests.single.headers['User-Agent'], account.accountDefaultUserAgent);
    });

    test(
        'unrecognized layout on both mobile and desktop never becomes empty, never loops, and throws typed privacy-safe exception',
        () async {
      final store = _InMemorySessionStore();
      final requests = <http.Request>[];
      final service = await _warmService(
        store: store,
        handler: (request) async {
          requests.add(request);
          if (request.url.path == '/users-login.html') {
            return _html(
              '',
              statusCode: 302,
              headers: const <String, String>{'location': '/users.html'},
            );
          }
          if (request.url.path == '/users.html') {
            return _html(_userCenterHtml);
          }
          if (request.url.path == '/users-users_fav.html') {
            return _html(_mobileUnrecognizedAllShelfHtml);
          }
          return _html('not found', statusCode: 404);
        },
      );

      await service.favoritesPartitions(host: _origin);
      requests.clear();

      await expectLater(
        service.favoriteList(host: _origin, partitionId: 0, page: 1),
        throwsA(
          isA<account.AccountUnrecognizedFavoritesListException>()
              .having(
                (e) => e.kind,
                'kind',
                account.AccountErrorKind.invalidResponse,
              )
              .having((e) => e.message, 'message', '无法确认返回的是收藏夹列表')
              .having(
                (e) => '$e',
                'no secret or html leak',
                allOf(
                  isNot(contains('secret_session_45')),
                  isNot(contains('AliceTester')),
                  isNot(contains('fav_sidebar')),
                ),
              ),
        ),
      );

      // Strictly 1 mobile GET + 1 desktop GET (no loop), session intact.
      expect(requests.length, 2);
      expect(requests[0].headers['User-Agent'], account.accountDefaultUserAgent);
      expect(requests[1].headers['User-Agent'], account.accountDesktopUserAgent);
      expect(await service.hasSession(host: _origin), isTrue);
    });

    test('already-desktop AccountService never issues a second GET', () async {
      final store = _InMemorySessionStore();
      final requests = <http.Request>[];
      final service = await _warmService(
        store: store,
        userAgent: account.accountDesktopUserAgent,
        handler: (request) async {
          requests.add(request);
          if (request.url.path == '/users-login.html') {
            return _html(
              '',
              statusCode: 302,
              headers: const <String, String>{'location': '/users.html'},
            );
          }
          if (request.url.path == '/users.html') {
            return _html(_userCenterHtml);
          }
          if (request.url.path == '/users-users_fav.html') {
            return _html(_mobileUnrecognizedAllShelfHtml);
          }
          return _html('not found', statusCode: 404);
        },
      );

      await service.favoritesPartitions(host: _origin);
      requests.clear();

      await expectLater(
        service.favoriteList(host: _origin, partitionId: 0, page: 1),
        throwsA(isA<account.AccountUnrecognizedFavoritesListException>()),
      );
      expect(requests.length, 1);
    });

    test(
        'guards: does not retry on error/maintenance page, nav-only shell, challenge, 403, 401, login, or redirect',
        () async {
      final guardCases = <({
        String name,
        http.Response Function() response,
        Matcher matcher,
      })>[
        (
          name: 'maintenance page with chrome and folder links',
          response: () => _html('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <div class="fav_sidebar"><a href="/users-users_fav-c-10.html">精选</a></div>
              <div class="notice">系统维护中，请稍后再试</div>
            </body></html>
          '''),
          matcher: isA<account.AccountUnrecognizedFavoritesListException>(),
        ),
        (
          name: 'error page with folder selector',
          response: () => _html('''
            <html><head><title>500 Internal Server Error</title></head><body>
              <a href="/users-logout.html">退出</a>
              <select name="favc_id"><option value="10">精选</option></select>
              <div class="error_page">发生错误</div>
            </body></html>
          '''),
          matcher: isA<account.AccountUnrecognizedFavoritesListException>(),
        ),
        (
          name: 'navigation-only shell without favorites markers',
          response: () => _html('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <nav><a href="/users.html">会员中心</a></nav>
            </body></html>
          '''),
          matcher: isA<account.AccountUnrecognizedFavoritesListException>(),
        ),
        (
          name: 'authenticated default-only fav_sidebar shell',
          response: () => _html(_defaultOnlyWithoutListHtml),
          matcher: isA<account.AccountUnrecognizedFavoritesListException>(),
        ),
        (
          name: 'unauthenticated navigation-only fav_sidebar shell',
          response: () => _html('''
            <html><body>
              <div class="fav_sidebar">
                <a href="/users-users_fav.html">全部</a>
                <a href="/users-users_fav-c-10.html">精选本子</a>
                <a href="/users-fav_class.html">管理</a>
              </div>
            </body></html>
          '''),
          matcher: isA<account.AccountUnrecognizedFavoritesListException>(),
        ),
        (
          name: 'unauthenticated bare comic link without auth signal',
          response: () => _html('''
            <html><body>
              <a href="/photos-index-aid-4103.html">Bare Link</a>
            </body></html>
          '''),
          matcher: isA<account.AccountUnrecognizedFavoritesListException>(),
        ),
        (
          name: 'HTTP 403 blocked / WAF challenge',
          response: () => _html(
            '<html><body>Just a moment...</body></html>',
            statusCode: 403,
          ),
          matcher: isA<account.AccountException>()
              .having((e) => e.kind, 'kind', account.AccountErrorKind.network)
              .having(
                (e) => e.stage,
                'stage',
                account.AccountFailureStage.challengeOrBlocked,
              ),
        ),
        (
          name: 'HTTP 401 unauthorized',
          response: () => _html('Unauthorized', statusCode: 401),
          matcher: isA<account.AccountException>().having(
            (e) => e.kind,
            'kind',
            account.AccountErrorKind.noLogin,
          ),
        ),
        (
          name: 'guest login-only HTML',
          response: () => _html('''
            <html><body>
              <a href="/users-login.html">登录</a>
              <div class="fav_sidebar"><a href="/users-users_fav-c-10.html">精选</a></div>
            </body></html>
          '''),
          matcher: isA<account.AccountUnrecognizedFavoritesListException>(),
        ),
        (
          name: 'meta-refresh redirect on favorites page',
          response: () => _html('''
            <html><head>
              <meta http-equiv="refresh" content="0;url=/users.html" />
            </head><body>
              <a href="/users-logout.html">退出</a>
              <div class="fav_sidebar"><a href="/users-users_fav-c-10.html">精选</a></div>
            </body></html>
          '''),
          matcher: isA<account.AccountUnrecognizedFavoritesListException>(),
        ),
        (
          name: 'malformed meta-refresh fails closed without FormatException',
          response: () => _html('''
            <html><head>
              <meta http-equiv="refresh" content="0;url=http://[::1" />
            </head><body>
              <a href="/users-logout.html">退出</a>
              <div class="fav_sidebar"><a href="/users-users_fav-c-42.html">1</a></div>
            </body></html>
          '''),
          matcher: isA<account.AccountUnrecognizedFavoritesListException>(),
        ),
      ];

      for (final c in guardCases) {
        final store = _InMemorySessionStore();
        final requests = <http.Request>[];
        var warmed = false;
        final service = await _warmService(
          store: store,
          handler: (request) async {
            requests.add(request);
            if (!warmed) {
              if (request.url.path == '/users-login.html') {
                return _html(
                  '',
                  statusCode: 302,
                  headers: const <String, String>{'location': '/users.html'},
                );
              }
              if (request.url.path == '/users.html') {
                return _html(_userCenterHtml);
              }
              if (request.url.path == '/users-users_fav.html') {
                return _html(_desktopRestoredAllShelfHtml);
              }
            }
            if (request.url.path == '/users-users_fav.html') {
              return c.response();
            }
            return _html('not found', statusCode: 404);
          },
        );

        await service.favoritesPartitions(host: _origin);
        warmed = true;
        requests.clear();

        await expectLater(
          service.favoriteList(host: _origin, partitionId: 0, page: 1),
          throwsA(c.matcher),
          reason: 'Guard case failed: ${c.name}',
        );
        expect(
          requests.where(
            (r) => r.headers['User-Agent'] == account.accountDesktopUserAgent,
          ),
          isEmpty,
          reason: 'Must not issue desktop retry for: ${c.name}',
        );
        expect(requests.length, 1, reason: 'Expected single GET for: ${c.name}');
      }
    });

    test('does not retry when mobile favorites route HTTP-redirected', () async {
      final store = _InMemorySessionStore();
      final requests = <http.Request>[];
      var warmed = false;
      final service = await _warmService(
        store: store,
        handler: (request) async {
          requests.add(request);
          if (!warmed) {
            if (request.url.path == '/users-login.html') {
              return _html(
                '',
                statusCode: 302,
                headers: const <String, String>{'location': '/users.html'},
              );
            }
            if (request.url.path == '/users.html') {
              return _html(_userCenterHtml);
            }
            if (request.url.path == '/users-users_fav.html') {
              return _html(_desktopRestoredAllShelfHtml);
            }
          }
          if (request.url.path == '/users-users_fav.html' &&
              request.url.query.isEmpty) {
            return _html(
              '',
              statusCode: 302,
              headers: const <String, String>{
                'location': '/users-users_fav.html?from=m',
              },
            );
          }
          if (request.url.path == '/users-users_fav.html' &&
              request.url.query == 'from=m') {
            return _html(_mobileUnrecognizedAllShelfHtml);
          }
          return _html('not found', statusCode: 404);
        },
      );

      await service.favoritesPartitions(host: _origin);
      warmed = true;
      requests.clear();

      await expectLater(
        service.favoriteList(host: _origin, partitionId: 0, page: 1),
        throwsA(isA<account.AccountUnrecognizedFavoritesListException>()),
      );
      expect(
        requests.where(
          (r) => r.headers['User-Agent'] == account.accountDesktopUserAgent,
        ),
        isEmpty,
      );
    });

    test('never touches verifySelectedFolder / favoriteFolderReadback',
        () async {
      final store = _InMemorySessionStore();
      final requests = <http.Request>[];
      final service = await _warmService(
        store: store,
        handler: (request) async {
          requests.add(request);
          if (request.url.path == '/users-login.html') {
            return _html(
              '',
              statusCode: 302,
              headers: const <String, String>{'location': '/users.html'},
            );
          }
          if (request.url.path == '/users.html') {
            return _html(_userCenterHtml);
          }
          if (request.url.path == '/users-users_fav.html') {
            return _html(_desktopRestoredAllShelfHtml);
          }
          if (request.url.path == '/users-users_fav-c-10.html') {
            return _html(_mobileUnrecognizedFolder10Html);
          }
          return _html('not found', statusCode: 404);
        },
      );

      await service.favoritesPartitions(host: _origin);
      requests.clear();

      await expectLater(
        service.favoriteList(
          host: _origin,
          partitionId: 10,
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
      expect(
        requests.where(
          (r) => r.headers['User-Agent'] == account.accountDesktopUserAgent,
        ),
        isEmpty,
      );
    });

    test(
        'blocks cross-origin, login, and same-origin redirects on desktop fallback without following',
        () async {
      for (final target in const <({
        String location,
        account.AccountErrorKind expectedKind,
      })>[
        (
          location: 'https://evil.example/users-users_fav.html',
          expectedKind: account.AccountErrorKind.crossOriginBlocked,
        ),
        (
          location: '/users-login.html',
          expectedKind: account.AccountErrorKind.noLogin,
        ),
        (
          location: '/users-users_fav.html?from=desktop',
          expectedKind: account.AccountErrorKind.invalidResponse,
        ),
      ]) {
        final store = _InMemorySessionStore();
        final requests = <http.Request>[];
        final service = await _warmService(
          store: store,
          handler: (request) async {
            requests.add(request);
            if (request.url.path == '/users-login.html') {
              return _html(
                '',
                statusCode: 302,
                headers: const <String, String>{'location': '/users.html'},
              );
            }
            if (request.url.path == '/users.html') {
              return _html(_userCenterHtml);
            }
            if (request.url.path == '/users-users_fav.html') {
              if (request.headers['User-Agent'] ==
                  account.accountDesktopUserAgent) {
                return _html(
                  '',
                  statusCode: 302,
                  headers: <String, String>{'location': target.location},
                );
              }
              return _html(_mobileUnrecognizedAllShelfHtml);
            }
            return _html('not found', statusCode: 404);
          },
        );

        await service.favoritesPartitions(host: _origin);
        requests.clear();

        await expectLater(
          service.favoriteList(host: _origin, partitionId: 0, page: 1),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              target.expectedKind,
            ),
          ),
        );
        expect(requests.length, 2);
        expect(
          requests[1].headers['User-Agent'],
          account.accountDesktopUserAgent,
        );
      }
    });

    test(
        'page 2 reuses desktop UA with strict verification after page-1 desktop fallback',
        () async {
      const desktopPage2Html = '''
<!doctype html>
<html>
  <body>
    <a href="/users-logout.html">退出</a>
    <ul class="fav_list">
      <li class="gallary_item">
        <a href="/photos-index-aid-3002.html" title="Restored Page 2">
          <img src="https://img.cdn.example/3002.jpg" />
        </a>
        <a href="/users-fav_del-aid-9302.html">删除</a>
      </li>
    </ul>
    <div class="paginator">
      <a href="/users-users_fav-page-1.html">1</a>
      <a href="/users-users_fav-page-2.html">2</a>
    </div>
  </body>
</html>
''';
      var page2Mode = 'ok';
      final store = _InMemorySessionStore();
      final requests = <http.Request>[];
      final service = await _warmService(
        store: store,
        handler: (request) async {
          requests.add(request);
          if (request.url.path == '/users-login.html') {
            return _html(
              '',
              statusCode: 302,
              headers: const <String, String>{'location': '/users.html'},
            );
          }
          if (request.url.path == '/users.html') {
            return _html(_userCenterHtml);
          }
          if (request.url.path == '/users-users_fav.html') {
            if (request.headers['User-Agent'] ==
                account.accountDesktopUserAgent) {
              return _html(_desktopRestoredAllShelfHtml);
            }
            return _html(_mobileUnrecognizedAllShelfHtml);
          }
          if (request.url.path == '/users-users_fav-page-2.html') {
            if (request.headers['User-Agent'] !=
                account.accountDesktopUserAgent) {
              return _html(_mobileUnrecognizedAllShelfHtml);
            }
            if (page2Mode == 'redirect') {
              return _html(
                '',
                statusCode: 302,
                headers: const <String, String>{
                  'location': '/users-users_fav-c-10-page-2.html',
                },
              );
            }
            return _html(desktopPage2Html);
          }
          return _html('not found', statusCode: 404);
        },
      );

      await service.favoritesPartitions(host: _origin);
      requests.clear();

      final page2 = await service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 2,
      );
      expect(page2.currentPage, 2);
      expect(page2.maxPage, 2);
      expect(page2.comics.single.id, 3002);
      expect(page2.comics.single.favouriteId, 9302);
      expect(requests.length, 3);
      expect(requests[0].headers['User-Agent'], account.accountDefaultUserAgent);
      expect(requests[1].headers['User-Agent'], account.accountDesktopUserAgent);
      expect(requests[2].url.path, '/users-users_fav-page-2.html');
      expect(requests[2].headers['User-Agent'], account.accountDesktopUserAgent);

      requests.clear();
      page2Mode = 'redirect';
      await expectLater(
        service.favoriteList(host: _origin, partitionId: 0, page: 2),
        throwsA(
          isA<account.AccountException>().having(
            (e) => e.kind,
            'kind',
            account.AccountErrorKind.invalidResponse,
          ),
        ),
      );
      expect(requests.length, 3);
      expect(requests[2].headers['User-Agent'], account.accountDesktopUserAgent);
    });

    test(
        'desktop fallback maintenance page with empty .fav_list throws instead of returning empty shelf',
        () async {
      const desktopMaintenanceWithEmptyList = '''
<!doctype html>
<html>
  <body>
    <a href="/users-logout.html">退出</a>
    <div class="notice">系统维护中，请稍后再试</div>
    <ul class="fav_list"></ul>
  </body>
</html>
''';
      final store = _InMemorySessionStore();
      final requests = <http.Request>[];
      final service = await _warmService(
        store: store,
        handler: (request) async {
          requests.add(request);
          if (request.url.path == '/users-login.html') {
            return _html(
              '',
              statusCode: 302,
              headers: const <String, String>{'location': '/users.html'},
            );
          }
          if (request.url.path == '/users.html') {
            return _html(_userCenterHtml);
          }
          if (request.url.path == '/users-users_fav.html') {
            if (request.headers['User-Agent'] ==
                account.accountDesktopUserAgent) {
              return _html(desktopMaintenanceWithEmptyList);
            }
            return _html(_mobileUnrecognizedAllShelfHtml);
          }
          return _html('not found', statusCode: 404);
        },
      );

      await service.favoritesPartitions(host: _origin);
      requests.clear();

      await expectLater(
        service.favoriteList(host: _origin, partitionId: 0, page: 1),
        throwsA(isA<account.AccountUnrecognizedFavoritesListException>()),
      );
      expect(requests.length, 2);
      expect(requests[1].headers['User-Agent'], account.accountDesktopUserAgent);
    });

    test('mobile comic title containing Forbidden still triggers desktop fallback',
        () async {
      const mobileWithForbiddenTitle = '''
<!doctype html>
<html>
  <body>
    <div class="user_name">AliceTester</div>
    <a href="/users-logout.html">退出</a>
    <div class="m_shelf_grid">
      <div class="m_card">
        <a href="/photos-index-aid-3001.html" title="Forbidden Garden">Forbidden Garden</a>
      </div>
    </div>
  </body>
</html>
''';
      final store = _InMemorySessionStore();
      final requests = <http.Request>[];
      final service = await _warmService(
        store: store,
        handler: (request) async {
          requests.add(request);
          if (request.url.path == '/users-login.html') {
            return _html(
              '',
              statusCode: 302,
              headers: const <String, String>{'location': '/users.html'},
            );
          }
          if (request.url.path == '/users.html') {
            return _html(_userCenterHtml);
          }
          if (request.url.path == '/users-users_fav.html') {
            if (request.headers['User-Agent'] ==
                account.accountDesktopUserAgent) {
              return _html(_desktopRestoredAllShelfHtml);
            }
            return _html(mobileWithForbiddenTitle);
          }
          return _html('not found', statusCode: 404);
        },
      );

      await service.favoritesPartitions(host: _origin);
      requests.clear();

      final result = await service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 1,
      );
      expect(result.comics.single.id, 3001);
      expect(requests.length, 2);
      expect(requests[1].headers['User-Agent'], account.accountDesktopUserAgent);
    });

    test(
        'logged-in mobile anchor-only numeric folder "1" triggers single desktop fallback and malformed desktop meta fails closed',
        () async {
      const mobileAnchorNumericFolderHtml = '''
<!doctype html>
<html>
  <body>
    <div class="user_name">AliceTester</div>
    <a href="/users-logout.html">退出</a>
    <div id="error"></div>
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      <a href="/users-users_fav-c-42.html">1</a>
    </div>
    <div class="m_empty_body"></div>
  </body>
</html>
''';
      const desktopMalformedMetaHtml = '''
<!doctype html>
<html>
  <head><meta http-equiv="refresh" content="0;url=http://[::1" /></head>
  <body>
    <a href="/users-logout.html">退出</a>
    <ul class="fav_list"></ul>
  </body>
</html>
''';
      var desktopMalformed = false;
      final store = _InMemorySessionStore();
      final requests = <http.Request>[];
      final service = await _warmService(
        store: store,
        handler: (request) async {
          requests.add(request);
          if (request.url.path == '/users-login.html') {
            return _html(
              '',
              statusCode: 302,
              headers: const <String, String>{'location': '/users.html'},
            );
          }
          if (request.url.path == '/users.html') {
            return _html(_userCenterHtml);
          }
          if (request.url.path == '/users-users_fav.html') {
            if (request.headers['User-Agent'] ==
                account.accountDesktopUserAgent) {
              return _html(
                desktopMalformed
                    ? desktopMalformedMetaHtml
                    : _desktopRestoredAllShelfHtml,
              );
            }
            return _html(mobileAnchorNumericFolderHtml);
          }
          return _html('not found', statusCode: 404);
        },
      );

      final folders = await service.favoritesPartitions(host: _origin);
      expect(
        folders.partitionList.map((e) => (e.id, e.name)).toList(),
        equals(<(int, String)>[(42, '1')]),
      );
      requests.clear();

      final restored = await service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 1,
      );
      expect(restored.comics.single.id, 3001);
      expect(requests.length, 2);
      expect(requests[0].headers['User-Agent'], account.accountDefaultUserAgent);
      expect(requests[1].headers['User-Agent'], account.accountDesktopUserAgent);

      requests.clear();
      desktopMalformed = true;
      await expectLater(
        service.favoriteList(host: _origin, partitionId: 0, page: 1),
        throwsA(
          isA<account.AccountException>().having(
            (e) => e.kind,
            'kind',
            account.AccountErrorKind.invalidResponse,
          ),
        ),
      );
      expect(requests.length, 2);
      expect(requests[1].headers['User-Agent'], account.accountDesktopUserAgent);
    });
  });
}
