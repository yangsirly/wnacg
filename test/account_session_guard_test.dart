// Offline regression tests for per-origin session guards (authcore).
// Synthetic cookies and pages only; no real account, network or device.
import 'dart:convert' show utf8;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;

const String _origin = 'https://mirror-a.example';
const String _otherOrigin = 'https://mirror-b.example';

class _Store implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};
  Object? readError;
  int deletes = 0;

  @override
  Future<String?> readCookie(String origin) async {
    if (readError != null) throw readError!;
    return entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    deletes++;
    entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

http.Response _resp(String body, [int status = 200, String? location]) {
  return http.Response.bytes(
    utf8.encode(body),
    status,
    headers: location == null ? const {} : {'location': location},
  );
}

// Same display name for every account: identity must not rely on it.
const String _userCenter = '''
<html><body><div class="user_name">SameName</div>
<a href="/users-users_fav.html">我的收藏</a>
<a href="/users-logout.html">退出</a></body></html>''';

String _favPage({required bool withFolder10}) =>
    '''
<html><body><div class="user_name">SameName</div>
<a href="/users-logout.html">退出</a>
<div class="fav_sidebar"><a href="/users-users_fav.html">全部</a>
${withFolder10 ? '<a href="/users-users_fav-c-10.html">旧号书架</a>' : ''}
<a href="/users-users_fav-c-20.html">书架二</a></div>
<ul class="fav_list"></ul></body></html>''';

/// Common site: login 302 -> user center -> favorites; delegates the rest.
Future<http.Response> Function(http.Request) _site(
  List<String> log, {
  Future<http.Response?> Function(http.Request request)? extra,
}) {
  return (request) async {
    log.add('${request.method} ${request.url.path}');
    final custom = await extra?.call(request);
    if (custom != null) return custom;
    final path = request.url.path;
    if (path == '/users-login.html') return _resp('', 302, '/users.html');
    if (path == '/users.html') return _resp(_userCenter);
    if (path == '/users-users_fav.html') {
      final old = (request.headers['Cookie'] ?? '').contains('sid=old');
      return _resp(_favPage(withFolder10: old));
    }
    return _resp('not found', 404);
  };
}

Matcher get _sessionChanged =>
    throwsA(isA<account.AccountSessionChangedException>());

void main() {
  tearDown(account.resetAccountServiceForTest);

  group('session token', () {
    test(
      'changes on same-cookie relogin and logout, per origin only',
      () async {
        final store = _Store();
        final log = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient(_site(log)),
        );
        final a0 = service.currentSessionToken(host: _origin);
        final b0 = service.currentSessionToken(host: _otherOrigin);
        expect(service.currentSessionToken(host: _origin), a0);
        expect('$a0', 'AccountSessionToken($_origin)');

        await service.setCookies(host: _origin, cookie: 'sid=old');
        final a1 = service.currentSessionToken(host: _origin);
        expect(service.isCurrentSession(a0), isFalse);
        expect(service.isCurrentSession(b0), isTrue);
        expect('$a1', isNot(contains('sid')));
        expect('$a1', isNot(contains('SameName')));

        // Same cookie, same display name: still a new session.
        await service.setCookies(host: _origin, cookie: 'sid=old');
        expect(service.isCurrentSession(a1), isFalse);
        final a2 = service.currentSessionToken(host: _origin);
        await service.clearSession(host: _origin);
        expect(service.isCurrentSession(a2), isFalse);
        expect(service.isCurrentSession(b0), isTrue);

        // Tokens from another service instance never match.
        final other = account.AccountService(store: store);
        expect(other.isCurrentSession(a0), isFalse);
      },
    );

    test(
      'stale token rejects every write and read with zero requests',
      () async {
        final store = _Store();
        final log = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient(_site(log)),
        );
        await service.setCookies(host: _origin, cookie: 'sid=old');
        final stale = service.currentSessionToken(host: _origin);
        await service.setCookies(host: _origin, cookie: 'sid=old');
        final wrongOrigin = service.currentSessionToken(host: _otherOrigin);
        log.clear();

        final calls = <Future<Object?> Function(account.AccountSessionToken)>[
          (t) => service.favoriteComic(
            host: _origin,
            comicId: 1,
            partitionId: 20,
            expectedSession: t,
          ),
          (t) => service.deleteFavourite(
            host: _origin,
            favouriteId: 9,
            expectedSession: t,
          ),
          (t) => service.createFavoritesPartition(
            host: _origin,
            name: 'n',
            expectedSession: t,
          ),
          (t) => service.renameFavoritesPartition(
            host: _origin,
            id: 20,
            name: 'n',
            expectedSession: t,
          ),
          (t) => service.deleteFavoritesPartition(
            host: _origin,
            id: 20,
            expectedSession: t,
          ),
          (t) => service.favoriteList(
            host: _origin,
            partitionId: 0,
            page: 1,
            expectedSession: t,
          ),
          (t) => service.favoritesPartitions(host: _origin, expectedSession: t),
        ];
        for (final call in calls) {
          await expectLater(call(stale), _sessionChanged);
          await expectLater(call(wrongOrigin), _sessionChanged);
        }
        expect(log, isEmpty);
      },
    );
  });

  group('session change while a call is running', () {
    test('same-name relogin between GET and POST stops the write', () async {
      final store = _Store()..entries[_origin] = 'sid=old';
      final log = <String>[];
      late final account.AccountService service;
      service = account.AccountService(
        store: store,
        client: MockClient(
          _site(
            log,
            extra: (request) async {
              if (request.url.path == '/users-save_fav-id-7.html' &&
                  request.method == 'GET') {
                await service.setCookies(host: _origin, cookie: 'sid=new');
                return _resp('{"ret": false, "html": "請選擇書架"}');
              }
              return null;
            },
          ),
        ),
      );

      await expectLater(
        service.favoriteComic(host: _origin, comicId: 7, partitionId: 20),
        _sessionChanged,
      );
      expect(log, contains('GET /users-save_fav-id-7.html'));
      expect(log.where((e) => e.startsWith('POST')), isEmpty);
      expect(store.entries[_origin], 'sid=new');
    });

    test(
      'read across relogin fails and leaves no stale folder routes',
      () async {
        final store = _Store()..entries[_origin] = 'sid=old';
        final log = <String>[];
        var switched = false;
        late final account.AccountService service;
        service = account.AccountService(
          store: store,
          client: MockClient(
            _site(
              log,
              extra: (request) async {
                final cookie = request.headers['Cookie'] ?? '';
                if (!switched &&
                    request.url.path == '/users-users_fav.html' &&
                    cookie.contains('sid=old')) {
                  switched = true;
                  await service.setCookies(host: _origin, cookie: 'sid=new');
                  return _resp(_favPage(withFolder10: true));
                }
                return null;
              },
            ),
          ),
        );

        await expectLater(
          service.favoriteList(host: _origin, partitionId: 0, page: 1),
          _sessionChanged,
        );
        log.clear();
        await expectLater(
          service.favoriteList(host: _origin, partitionId: 10, page: 1),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.unsupportedRoute,
            ),
          ),
        );
        expect(log, isNot(contains('GET /users-users_fav-c-10.html')));
        final parts = await service.favoritesPartitions(host: _origin);
        expect(parts.partitionList.map((p) => p.id), isNot(contains(10)));
      },
    );
  });

  group('weak login markers', () {
    const mobileLogin =
        '<html><body><form action="/users-check_login.html" method="post">'
        '<input type="text" name="login_name"/>'
        '<input type="password" name="login_pass"/></form></body></html>';

    Future<http.Response> Function(http.Request) site(
      String favBody,
      String desktopBody,
      List<String> desktopPaths,
    ) {
      return (request) async {
        final path = request.url.path;
        if ((request.headers['User-Agent'] ?? '').contains('Windows NT')) {
          desktopPaths.add(path);
          return desktopBody.isEmpty ? _resp('x', 404) : _resp(desktopBody);
        }
        if (path == '/users-login.html') return _resp(mobileLogin);
        if (path == '/users-users_fav.html') return _resp(favBody);
        return _resp('not found', 404);
      };
    }

    test('structure-only page does not skip the desktop guest check', () async {
      const weakShell = '''<html><body><div class="fav_list"></div>
<a href="/users-favclass.html">書架管理</a>
<a href="/users-users_fav-c-12.html">分類</a>
<a href="/users-fav_del-aid-5.html">刪除</a></body></html>''';
      const guest =
          '<html><body><a href="/users-login.html">登錄</a></body></html>';
      final store = _Store();
      final desktop = <String>[];
      final service = account.AccountService(
        store: store,
        client: MockClient(site(weakShell, guest, desktop)),
      );
      await expectLater(
        service.setCookies(host: _origin, cookie: 'sid=guest'),
        throwsA(
          isA<account.AccountException>().having(
            (e) => e.kind,
            'kind',
            account.AccountErrorKind.noLogin,
          ),
        ),
      );
      expect(desktop, isNotEmpty);
      expect(await service.hasSession(host: _origin), isFalse);
    });

    test('plain logout text without a link does not confirm login', () async {
      const page =
          '<html><body><a>退出</a><div class="fav_list"></div></body></html>';
      final store = _Store();
      final service = account.AccountService(
        store: store,
        client: MockClient(site(page, '', <String>[])),
      );
      await expectLater(
        service.setCookies(host: _origin, cookie: 'sid=guest'),
        throwsA(isA<account.AccountException>()),
      );
      expect(await service.hasSession(host: _origin), isFalse);
    });

    test(
      'query-style favorite links are not followed as user-center pages',
      () async {
        const weakQueryShell = '''<html><body><div class="fav_list"></div>
<a href="/?ctl=users&amp;act=users_fav&amp;c=12">分類</a>
<a href="/?ctl=users&amp;act=fav&amp;c=0">零</a></body></html>''';
        const guest =
            '<html><body><a href="/users-login.html">登錄</a></body></html>';
        final store = _Store();
        final desktop = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient(site(weakQueryShell, guest, desktop)),
        );
        await expectLater(
          service.setCookies(host: _origin, cookie: 'sid=guest'),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.noLogin,
            ),
          ),
        );
        expect(desktop, isNotEmpty);
        expect(await service.hasSession(host: _origin), isFalse);
      },
    );

    test(
      'favorites landing with logout link and folder links keeps main list',
      () async {
        final store = _Store()..entries[_origin] = 'sid=ok';
        final requested = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            requested.add(request.url.path);
            if (request.url.path == '/users-login.html') {
              return _resp('', 302, '/users-users_fav.html');
            }
            if (request.url.path == '/users-users_fav.html') {
              return _resp('''<html><body>
<a href="/users-logout.html">退出</a>
<div class="fav_sidebar"><a href="/users-users_fav-c-42.html">書架</a></div>
<ul class="fav_list"><li class="gallary_item">
<a href="/photos-index-aid-7001.html" title="Keep Me">Keep Me</a>
</li></ul></body></html>''');
            }
            return _resp('not found', 404);
          }),
        );
        final list = await service.favoriteList(
          host: _origin,
          partitionId: 0,
          page: 1,
        );
        expect(list.comics.single.id, 7001);
        expect(requested, isNot(contains('/users-users_fav-c-42.html')));
      },
    );
  });

  test('storage read failure is reported as storage and keeps data', () async {
    final store = _Store()
      ..entries[_origin] = 'sid=old'
      ..readError = StateError('keystore locked');
    final log = <String>[];
    final service = account.AccountService(
      store: store,
      client: MockClient(_site(log)),
    );
    final isStorage = isA<account.AccountStorageException>()
        .having((e) => e.kind, 'kind', account.AccountErrorKind.invalidResponse)
        .having((e) => '$e', 'text', isNot(contains('keystore')));
    await expectLater(service.loginUser(host: _origin), throwsA(isStorage));
    await expectLater(service.hasSession(host: _origin), throwsA(isStorage));
    expect(log, isEmpty);
    expect(store.deletes, 0);
    expect(store.entries[_origin], 'sid=old');
  });

  group('login_state session version', () {
    setUp(() => host_config.host = _origin);
    tearDown(() => login_state.resetLoginStateForTest());

    test('same-name relogin changes version and token', () async {
      final service = account.AccountService(
        store: _Store(),
        client: MockClient(_site(<String>[])),
      );
      account.configureAccountServiceForTest(service);
      login_state.resetLoginStateForTest(
        loginUserLoader: () => account.loginUser(host: _origin),
      );
      await account.setCookies(host: _origin, cookie: 'sid=old');
      await login_state.reloadLogin();
      expect(login_state.loginState, login_state.LoginState.success);
      final v1 = login_state.loginSessionVersion;
      final t1 = login_state.loginSessionToken;
      expect(t1, isNotNull);
      expect(account.isCurrentSession(t1!), isTrue);

      await account.setCookies(host: _origin, cookie: 'sid=new');
      expect(account.isCurrentSession(t1), isFalse);
      await login_state.reloadLogin();
      expect(login_state.loginUserInfo?.nicename, 'SameName');
      expect(login_state.loginSessionVersion, isNot(v1));
      expect(login_state.loginSessionToken, isNot(t1));
      expect(account.isCurrentSession(login_state.loginSessionToken!), isTrue);
    });

    test('retries once when the session changes mid-check', () async {
      var calls = 0;
      login_state.resetLoginStateForTest(
        loginUserLoader: () async {
          calls++;
          if (calls == 1) throw const account.AccountSessionChangedException();
          return const LoginUser(nicename: 'SameName');
        },
      );
      await login_state.reloadLogin();
      expect(calls, 2);
      expect(login_state.loginState, login_state.LoginState.success);
    });

    test('storage failure is not network and clears nothing', () async {
      var cleared = 0;
      login_state.resetLoginStateForTest(
        loginUserLoader: () async =>
            throw const account.AccountStorageException(),
        sessionClearer: () async => cleared++,
      );
      await login_state.reloadLogin();
      expect(login_state.loginState, login_state.LoginState.fail);
      expect(login_state.lastLoginFailureStage, isNull);
      expect(login_state.loginSessionToken, isNull);
      expect(cleared, 0);
    });
  });
}
