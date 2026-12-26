import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io' show SocketException;

import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show
        Cookie,
        NavigationActionPolicy,
        UserScriptInjectionTime,
        WebResourceResponse;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/screens/site_login_screen.dart';

class InMemorySessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    final canonical = account.normalizeHttpsOrigin(origin);
    return entries[canonical];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    final canonical = account.normalizeHttpsOrigin(origin);
    entries[canonical] = account.sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    final canonical = account.normalizeHttpsOrigin(origin);
    entries.remove(canonical);
  }
}

const String _mirrorA = 'https://mirror-a.example';
const String _mirrorB = 'https://mirror-b.example';

http.Response _utf8Response(
  String body,
  int statusCode, {
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(utf8.encode(body), statusCode, headers: headers);
}

const String _loginFormHtml = '''
<!doctype html>
<html>
  <body>
    <form action="/users-login.html" method="post">
      <input type="text" name="login_name" />
      <input type="password" name="login_pass" />
      <button type="submit">登录</button>
    </form>
  </body>
</html>
''';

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

const String _favoritesPage1Html = '''
<!doctype html>
<html>
  <body>
    <div class="user_name">AliceTester</div>
    <a href="/users-logout.html">退出</a>
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      <a href="/users-users_fav-c-10.html">精选本子</a>
      <a href="/users-users_fav-c-20.html">待看列表</a>
      <a href="https://ads.thirdparty.example/users-users_fav-c-999.html">广告分类</a>
      <a href="/users-fav_class.html">收藏夹管理</a>
    </div>
    <ul class="fav_list">
      <li class="gallary_item">
        <a href="/photos-index-aid-1001.html" title="Comic One">
          <img data-original="//img.cdn.example/1001.jpg" src="data:image/gif;base64,R0lGODlhAQABAAAAACw=" />
        </a>
        <a href="/users-fav_del-aid-9001.html">删除</a>
      </li>
      <li class="ad_banner">
        <a href="https://promo.adnet.example/photos-index-aid-7777.html" title="Promo Ad">
          <img src="https://promo.adnet.example/banner.jpg" />
        </a>
      </li>
      <li class="gallary_item">
        <a href="/photos-index-aid-1002.html" title="Comic Two">
          <img src="/covers/1002.jpg" />
        </a>
        <a href="/users-fav_del-aid-9002.html">删除</a>
      </li>
    </ul>
    <div class="paginator">
      <a href="/users-users_fav-page-1.html">1</a>
      <a href="/users-users_fav-page-2.html">2</a>
      <a href="/users-users_fav-page-3.html">3</a>
    </div>
  </body>
</html>
''';

const String _favoritesPage2Html = '''
<!doctype html>
<html>
  <body>
    <a href="/users-logout.html">退出</a>
    <ul class="fav_list">
      <li class="gallary_item">
        <a href="/photos-index-aid-1003.html" title="Comic Three">
          <img src="https://img.cdn.example/1003.jpg" />
        </a>
        <a href="/users-fav_del-aid-9003.html">删除</a>
      </li>
    </ul>
    <div class="paginator">
      <a href="/users-users_fav-page-1.html">1</a>
      <a href="/users-users_fav-page-2.html">2</a>
      <a href="/users-users_fav-page-3.html">3</a>
    </div>
  </body>
</html>
''';

const String _partition10Html = '''
<!doctype html>
<html>
  <body>
    <a href="/users-logout.html">退出</a>
    <ul class="fav_list">
      <li class="gallary_item">
        <a href="/photos-index-aid-2001.html" title="Partition Comic">
          <img src="https://img.cdn.example/2001.jpg" />
        </a>
        <a href="/users-fav_del-aid-9201.html">删除</a>
      </li>
    </ul>
  </body>
</html>
''';

const String _saveFavFormHtml = '''
<!doctype html>
<html>
  <body>
    <a href="/users-logout.html">退出</a>
    <form action="/users-save_fav-id-1001.html" method="post">
      <input type="hidden" name="csrf_token" value="tok_abc" />
      <input type="hidden" name="aid" value="1001" />
      <select name="favc_id">
        <option value="10">精选本子</option>
        <option value="20">待看列表</option>
      </select>
      <button type="submit">保存收藏</button>
    </form>
  </body>
</html>
''';

const String _managePartitionsConfirmedHtml = '''
<!doctype html>
<html>
  <body>
    <a href="/users-logout.html">退出</a>
    <form action="/search/" method="get">
      <input type="text" name="q" />
      <button type="submit">搜索</button>
    </form>
    <form action="/users-fav_class_add.html" method="post">
      <input type="hidden" name="csrf" value="c1" />
      <input type="text" name="class_name" />
      <button type="submit">新建收藏夹</button>
    </form>
    <form action="/users-fav_class_edit-id-10.html" method="post">
      <input type="hidden" name="csrf" value="c2" />
      <input type="hidden" name="id" value="10" />
      <input type="text" name="class_name" value="精选本子" />
      <button type="submit">修改名称</button>
    </form>
    <a href="/users-fav_class_del-id-20.html">删除分类</a>
  </body>
</html>
''';

const String _favoritesWithoutManageFormsHtml = '''
<!doctype html>
<html>
  <body>
    <a href="/users-logout.html">退出</a>
    <form action="/search/" method="get">
      <input type="text" name="q" />
      <button type="submit">搜索</button>
    </form>
    <div class="fav_sidebar">
      <a href="/users-users_fav-c-10.html">精选本子</a>
    </div>
  </body>
</html>
''';

void main() {
  tearDown(() {
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
  });

  group('Origin normalization & secure storage key isolation', () {
    test('normalizes valid HTTPS origins and rejects unsafe origins', () {
      expect(
        account.normalizeHttpsOrigin('https://Mirror-A.Example/'),
        'https://mirror-a.example',
      );
      expect(
        account.normalizeHttpsOrigin('https://mirror-a.example:443/'),
        'https://mirror-a.example',
      );
      expect(
        account.normalizeHttpsOrigin('https://mirror-a.example:8443'),
        'https://mirror-a.example:8443',
      );

      for (final bad in const <String>[
        '',
        'http://mirror-a.example',
        'https://user:pass@mirror-a.example',
        'https://mirror-a.example/users-login.html',
        'https://mirror-a.example?a=1',
        'javascript:alert(1)',
      ]) {
        expect(
          () => account.normalizeHttpsOrigin(bad),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.invalidHost,
            ),
          ),
        );
      }
    });

    test('derives distinct opaque storage keys per HTTPS origin', () {
      final keyA = account.SecureSessionStore.storageKeyForOrigin(_mirrorA);
      final keyA2 = account.SecureSessionStore.storageKeyForOrigin(
        'https://MIRROR-A.EXAMPLE:443/',
      );
      final keyB = account.SecureSessionStore.storageKeyForOrigin(_mirrorB);
      final keyAPort = account.SecureSessionStore.storageKeyForOrigin(
        'https://mirror-a.example:8443',
      );

      expect(keyA, equals(keyA2));
      expect(keyA, isNot(equals(keyB)));
      expect(keyA, isNot(equals(keyAPort)));
      expect(keyA.contains('mirror-a'), isFalse);
    });
  });

  group('No-session, cookie verification, and error classification', () {
    test('issues zero HTTP requests when no session is stored', () async {
      var requestCount = 0;
      final store = InMemorySessionStore();
      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          requestCount++;
          return _utf8Response('unexpected', 500);
        }),
      );

      Future<void> expectNoLogin(Future<Object?> future) async {
        await expectLater(
          future,
          throwsA(
            isA<account.AccountException>()
                .having((e) => e.kind, 'kind', account.AccountErrorKind.noLogin)
                .having((e) => '$e', 'toString', contains('NO_LOGIN')),
          ),
        );
      }

      await expectNoLogin(service.loginUser(host: _mirrorA));
      await expectNoLogin(service.favoritesPartitions(host: _mirrorA));
      await expectNoLogin(
        service.favoriteList(host: _mirrorA, partitionId: 0, page: 1),
      );
      await expectNoLogin(
        service.favoriteComic(host: _mirrorA, comicId: 1001, partitionId: 10),
      );
      await expectNoLogin(
        service.deleteFavourite(host: _mirrorA, favouriteId: 9001),
      );
      await expectNoLogin(
        service.createFavoritesPartition(host: _mirrorA, name: 'Test'),
      );
      await expectNoLogin(
        service.renameFavoritesPartition(host: _mirrorA, id: 10, name: 'New'),
      );
      await expectNoLogin(
        service.deleteFavoritesPartition(host: _mirrorA, id: 10),
      );

      expect(requestCount, 0);
    });

    test('setCookies only persists after login verification succeeds', () async {
      final store = InMemorySessionStore();
      var shouldBeLoggedIn = false;
      var failWithNetwork = false;
      final observedFollowRedirects = <bool>[];
      final observedCookies = <String?>[];

      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          observedFollowRedirects.add(request.followRedirects);
          observedCookies.add(request.headers['Cookie']);
          if (failWithNetwork) {
            throw const SocketException('Network unreachable');
          }
          if (request.url.path == '/users-login.html') {
            if (!shouldBeLoggedIn) {
              return _utf8Response(_loginFormHtml, 200);
            }
            return _utf8Response(
              '',
              302,
              headers: const <String, String>{'location': '/users.html'},
            );
          }
          if (request.url.path == '/users.html') {
            return _utf8Response(_userCenterHtml, 200);
          }
          return _utf8Response('not found', 404);
        }),
      );

      // 1. Empty cookie -> NO_LOGIN, no network call, nothing saved.
      await expectLater(
        service.setCookies(host: _mirrorA, cookie: '   '),
        throwsA(
          isA<account.AccountException>().having(
            (e) => e.kind,
            'kind',
            account.AccountErrorKind.noLogin,
          ),
        ),
      );
      expect(observedCookies, isEmpty);
      expect(await service.hasSession(host: _mirrorA), isFalse);

      // 2. Unauthenticated cookie -> NO_LOGIN, nothing saved.
      await expectLater(
        service.setCookies(host: _mirrorA, cookie: 'sid=bad_secret_cookie'),
        throwsA(
          isA<account.AccountException>()
              .having((e) => e.kind, 'kind', account.AccountErrorKind.noLogin)
              .having(
                (e) => '$e',
                'no cookie leak',
                isNot(contains('bad_secret_cookie')),
              ),
        ),
      );
      expect(await service.hasSession(host: _mirrorA), isFalse);

      // 3. Network failure -> network error (not NO_LOGIN), nothing saved.
      failWithNetwork = true;
      await expectLater(
        service.setCookies(host: _mirrorA, cookie: 'sid=net_secret_cookie'),
        throwsA(
          isA<account.AccountException>()
              .having((e) => e.kind, 'kind', account.AccountErrorKind.network)
              .having((e) => '$e', 'not NO_LOGIN', isNot(contains('NO_LOGIN')))
              .having(
                (e) => '$e',
                'no cookie leak',
                isNot(contains('net_secret_cookie')),
              ),
        ),
      );
      expect(await service.hasSession(host: _mirrorA), isFalse);

      // 4. Verified login -> saves strictly for mirrorA only; mirrorB stays isolated.
      failWithNetwork = false;
      shouldBeLoggedIn = true;
      await service.setCookies(
        host: _mirrorA,
        cookie: 'sid=valid_token; Path=/; HttpOnly',
      );
      expect(await service.hasSession(host: _mirrorA), isTrue);
      expect(await service.hasSession(host: _mirrorB), isFalse);
      expect(store.entries[_mirrorA], 'sid=valid_token');
      expect(observedFollowRedirects, everyElement(isFalse));

      final user = await service.loginUser(host: _mirrorA);
      expect(user.nicename, 'AliceTester');
    });

    test(
      'distinguishes network/5xx errors from NO_LOGIN and keeps stored cookie',
      () async {
        final store = InMemorySessionStore();
        await store.writeCookie(_mirrorA, 'sid=persisted_token');

        var mode = 'socket';
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            switch (mode) {
              case 'socket':
                throw const SocketException('Connection refused');
              case '503':
                return _utf8Response('Service Unavailable', 503);
              case 'waf403':
                return _utf8Response(
                  '<html><body>Just a moment...</body></html>',
                  403,
                );
              case 'expired':
                return _utf8Response(_loginFormHtml, 200);
              default:
                return _utf8Response('ok', 200);
            }
          }),
        );

        for (final currentMode in const <String>['socket', '503', 'waf403']) {
          mode = currentMode;
          await expectLater(
            service.loginUser(host: _mirrorA),
            throwsA(
              isA<account.AccountException>()
                  .having(
                    (e) => e.kind,
                    'kind',
                    account.AccountErrorKind.network,
                  )
                  .having(
                    (e) => '$e',
                    'no NO_LOGIN',
                    isNot(contains('NO_LOGIN')),
                  )
                  .having(
                    (e) => '$e',
                    'no cookie leak',
                    isNot(contains('persisted_token')),
                  ),
            ),
          );
          // Stored session must remain intact during offline/network errors.
          expect(await service.hasSession(host: _mirrorA), isTrue);
        }

        mode = 'expired';
        await expectLater(
          service.loginUser(host: _mirrorA),
          throwsA(
            isA<account.AccountException>()
                .having((e) => e.kind, 'kind', account.AccountErrorKind.noLogin)
                .having((e) => '$e', 'has NO_LOGIN', contains('NO_LOGIN')),
          ),
        );
      },
    );
  });

  group('Anti-leakage: redirect blocking & cross-origin isolation', () {
    test(
      'blocks cross-origin and HTTP-downgrade redirects without forwarding cookies',
      () async {
        final store = InMemorySessionStore();
        await store.writeCookie(_mirrorA, 'sid=secret_cookie_value');

        final requestedUris = <Uri>[];
        var redirectLocation = 'https://evil.example/steal';

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            requestedUris.add(request.url);
            expect(request.followRedirects, isFalse);
            return _utf8Response(
              '',
              302,
              headers: <String, String>{'location': redirectLocation},
            );
          }),
        );

        await expectLater(
          service.loginUser(host: _mirrorA),
          throwsA(
            isA<account.AccountException>()
                .having(
                  (e) => e.kind,
                  'kind',
                  account.AccountErrorKind.crossOriginBlocked,
                )
                .having(
                  (e) => '$e',
                  'no cookie leak',
                  isNot(contains('secret_cookie_value')),
                ),
          ),
        );
        expect(requestedUris.length, 1);
        expect(requestedUris.single.host, 'mirror-a.example');

        // HTTP downgrade to the same host must also be blocked.
        requestedUris.clear();
        redirectLocation = 'http://mirror-a.example/users.html';
        await expectLater(
          service.loginUser(host: _mirrorA),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.crossOriginBlocked,
            ),
          ),
        );
        expect(requestedUris.length, 1);
      },
    );

    test(
      'blocks cross-origin form action on verified save_fav route',
      () async {
        final store = InMemorySessionStore();
        await store.writeCookie(_mirrorA, 'sid=secret_cookie_value');

        final requestedUris = <Uri>[];
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            requestedUris.add(request.url);
            return _utf8Response('''
            <html><body>
              <a href="/users-logout.html">退出</a>
              <form action="https://attacker.example/collect" method="post">
                <select name="favc_id"><option value="10">精选</option></select>
                <button type="submit">保存</button>
              </form>
            </body></html>
            ''', 200);
          }),
        );

        await expectLater(
          service.favoriteComic(host: _mirrorA, comicId: 1001, partitionId: 10),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.crossOriginBlocked,
            ),
          ),
        );
        expect(requestedUris.length, 1);
        expect(requestedUris.single.path, '/users-save_fav-id-1001.html');
      },
    );
  });

  group('Favorites flow (verified & page-confirmed routes)', () {
    test(
      'loads partitions, paginated favorites, save_fav, and fav_del',
      () async {
        final store = InMemorySessionStore();
        await store.writeCookie(_mirrorA, 'sid=ok_token');

        final submittedForms = <Map<String, Object?>>[];
        final requestedPaths = <String>[];

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            expect(request.url.host, 'mirror-a.example');
            expect(request.headers['Cookie'], 'sid=ok_token');
            expect(request.followRedirects, isFalse);
            requestedPaths.add('${request.method} ${request.url.path}');

            if (request.url.path == '/users-login.html') {
              return _utf8Response(
                '',
                302,
                headers: const <String, String>{'location': '/users.html'},
              );
            }
            if (request.url.path == '/users.html') {
              return _utf8Response(_userCenterHtml, 200);
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Response(_favoritesPage1Html, 200);
            }
            if (request.url.path == '/users-users_fav-page-2.html') {
              return _utf8Response(_favoritesPage2Html, 200);
            }
            if (request.url.path == '/users-users_fav-c-10.html') {
              return _utf8Response(_partition10Html, 200);
            }
            if (request.url.path == '/users-save_fav-id-1001.html' &&
                request.method == 'GET') {
              return _utf8Response(_saveFavFormHtml, 200);
            }
            if (request.url.path == '/users-save_fav-id-1001.html' &&
                request.method == 'POST') {
              submittedForms.add(<String, Object?>{
                'path': request.url.path,
                'fields': request.bodyFields,
              });
              return _utf8Response('{"ret": true}', 200);
            }
            if (request.url.path == '/users-fav_del-aid-9001.html') {
              return _utf8Response('{"ret": true}', 200);
            }
            return _utf8Response('not found', 404);
          }),
        );

        final partitionsRes = await service.favoritesPartitions(host: _mirrorA);
        expect(partitionsRes.partitionList.length, 2);
        expect(partitionsRes.partitionList[0].id, 10);
        expect(partitionsRes.partitionList[0].name, '精选本子');
        expect(partitionsRes.partitionList[1].id, 20);
        expect(partitionsRes.partitionList[1].name, '待看列表');

        // Page 1 all favorites (ad banner filtered out, fav_del ID extracted).
        final listPage1 = await service.favoriteList(
          host: _mirrorA,
          partitionId: 0,
          page: 1,
        );
        expect(listPage1.currentPage, 1);
        expect(listPage1.maxPage, 3);
        expect(listPage1.comics.length, 2);
        expect(listPage1.comics[0].id, 1001);
        expect(listPage1.comics[0].title, 'Comic One');
        expect(listPage1.comics[0].cover, 'https://img.cdn.example/1001.jpg');
        expect(listPage1.comics[0].favouriteId, 9001);
        expect(listPage1.comics[1].id, 1002);
        expect(listPage1.comics[1].cover, '$_mirrorA/covers/1002.jpg');
        expect(listPage1.comics[1].favouriteId, 9002);

        // Page 2 via confirmed pagination link.
        final listPage2 = await service.favoriteList(
          host: _mirrorA,
          partitionId: 0,
          page: 2,
        );
        expect(listPage2.currentPage, 2);
        expect(listPage2.comics.length, 1);
        expect(listPage2.comics.single.id, 1003);
        expect(listPage2.comics.single.favouriteId, 9003);

        // Partition 10 via confirmed partition link.
        final part10 = await service.favoriteList(
          host: _mirrorA,
          partitionId: 10,
          page: 1,
        );
        expect(part10.comics.length, 1);
        expect(part10.comics.single.id, 2001);
        expect(part10.comics.single.favouriteId, 9201);

        // Verified save_fav route submits confirmed form with hidden fields.
        await service.favoriteComic(
          host: _mirrorA,
          comicId: 1001,
          partitionId: 20,
        );
        expect(submittedForms.length, 1);
        expect(submittedForms.single['path'], '/users-save_fav-id-1001.html');
        expect(
          submittedForms.single['fields'],
          equals(<String, String>{
            'csrf_token': 'tok_abc',
            'aid': '1001',
            'favc_id': '20',
          }),
        );

        // Verified fav_del route.
        await service.deleteFavourite(host: _mirrorA, favouriteId: 9001);
        expect(requestedPaths, contains('GET /users-fav_del-aid-9001.html'));
      },
    );

    test(
      'executes partition create/rename/delete only when confirmed on page',
      () async {
        final store = InMemorySessionStore();
        await store.writeCookie(_mirrorA, 'sid=ok_token');

        final mutations = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html') {
              return _utf8Response(
                '',
                302,
                headers: const <String, String>{
                  'location': '/users-users_fav.html',
                },
              );
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Response(_favoritesPage1Html, 200);
            }
            if (request.url.path == '/users-fav_class.html') {
              return _utf8Response(_managePartitionsConfirmedHtml, 200);
            }
            if (request.url.path == '/users-fav_class_add.html' &&
                request.method == 'POST') {
              mutations.add(
                'CREATE:${request.bodyFields['csrf']}:${request.bodyFields['class_name']}',
              );
              return _utf8Response('{"ret": true}', 200);
            }
            if (request.url.path == '/users-fav_class_edit-id-10.html' &&
                request.method == 'POST') {
              mutations.add(
                'RENAME:${request.bodyFields['id']}:${request.bodyFields['class_name']}',
              );
              return _utf8Response('{"ret": true}', 200);
            }
            if (request.url.path == '/users-fav_class_del-id-20.html' &&
                request.method == 'GET') {
              mutations.add('DELETE:20');
              return _utf8Response('{"ret": true}', 200);
            }
            return _utf8Response('not found', 404);
          }),
        );

        await service.createFavoritesPartition(host: _mirrorA, name: '新分类');
        await service.renameFavoritesPartition(
          host: _mirrorA,
          id: 10,
          name: '已改名',
        );
        await service.deleteFavoritesPartition(host: _mirrorA, id: 20);

        expect(
          mutations,
          equals(<String>['CREATE:c1:新分类', 'RENAME:10:已改名', 'DELETE:20']),
        );
      },
    );

    test(
      'refuses unconfirmed partition write routes without guessing requests',
      () async {
        final store = InMemorySessionStore();
        await store.writeCookie(_mirrorA, 'sid=ok_token');

        final writeRequests = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.method != 'GET' ||
                request.url.path.contains('del') ||
                request.url.path.contains('add') ||
                request.url.path.contains('edit')) {
              writeRequests.add('${request.method} ${request.url.path}');
            }
            if (request.url.path == '/users-login.html') {
              return _utf8Response(
                '',
                302,
                headers: const <String, String>{
                  'location': '/users-users_fav.html',
                },
              );
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Response(_favoritesWithoutManageFormsHtml, 200);
            }
            return _utf8Response('not found', 404);
          }),
        );

        await expectLater(
          service.createFavoritesPartition(host: _mirrorA, name: 'Guess'),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.unsupportedRoute,
            ),
          ),
        );
        await expectLater(
          service.renameFavoritesPartition(
            host: _mirrorA,
            id: 10,
            name: 'Guess',
          ),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.unsupportedRoute,
            ),
          ),
        );
        await expectLater(
          service.deleteFavoritesPartition(host: _mirrorA, id: 10),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.unsupportedRoute,
            ),
          ),
        );

        expect(writeRequests, isEmpty);
      },
    );
  });

  group('login_state: async initLogin, broadcast, mirror switch & logout', () {
    test(
      'initLogin broadcasts completion, handles mirror switch, and isolates logout',
      () async {
        final store = InMemorySessionStore();
        await store.writeCookie(_mirrorA, 'sid=token_a');

        final requestedHosts = <String>[];
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            requestedHosts.add(request.url.host);
            if (request.url.host == 'mirror-a.example') {
              expect(request.headers['Cookie'], 'sid=token_a');
              return _utf8Response(_userCenterHtml, 200);
            }
            return _utf8Response('unexpected', 500);
          }),
        );
        account.configureAccountServiceForTest(service);
        login_state.resetLoginStateForTest();

        final observedStates = <login_state.LoginState>[];
        void listener() => observedStates.add(login_state.loginState);
        login_state.loginEvent.addListener(listener);
        addTearDown(() => login_state.loginEvent.removeListener(listener));

        // 1. Start on mirror B (no session): async initLogin resolves to noLogin
        //    with 0 HTTP requests and broadcasts transitions.
        host_config.host = _mirrorB;
        final initFuture = login_state.initLogin();
        expect(login_state.loginState, login_state.LoginState.logging);
        await initFuture;
        expect(login_state.loginState, login_state.LoginState.noLogin);
        expect(requestedHosts, isEmpty);
        expect(
          observedStates,
          equals(<login_state.LoginState>[
            login_state.LoginState.logging,
            login_state.LoginState.noLogin,
          ]),
        );

        // 2. Switch mirror to mirror A -> hostEvent triggers automatic re-verify.
        observedStates.clear();
        host_config.host = _mirrorA;
        host_config.hostEvent.value++;
        await login_state.activeLoginCheckFuture;
        expect(login_state.loginState, login_state.LoginState.success);
        expect(login_state.loginUserInfo?.nicename, 'AliceTester');
        expect(requestedHosts, equals(<String>['mirror-a.example']));
        expect(
          observedStates,
          equals(<login_state.LoginState>[
            login_state.LoginState.logging,
            login_state.LoginState.success,
          ]),
        );

        // 3. Switch back to mirror B -> no session on mirror B -> noLogin (no leak!).
        requestedHosts.clear();
        host_config.host = _mirrorB;
        host_config.hostEvent.value++;
        await login_state.activeLoginCheckFuture;
        expect(login_state.loginState, login_state.LoginState.noLogin);
        expect(login_state.loginUserInfo, isNull);
        expect(requestedHosts, isEmpty);

        // 4. Logout on mirror A clears only mirror A's session.
        await store.writeCookie(_mirrorB, 'sid=token_b');
        host_config.host = _mirrorA;
        await login_state.logout();
        expect(login_state.loginState, login_state.LoginState.noLogin);
        expect(await service.hasSession(host: _mirrorA), isFalse);
        expect(await service.hasSession(host: _mirrorB), isTrue);
      },
    );

    test(
      'supersedes stale in-flight verification when mirror switches mid-flight',
      () async {
        final store = InMemorySessionStore();
        await store.writeCookie(_mirrorA, 'sid=token_a');

        final slowMirrorACompleter = Completer<http.Response>();
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.host == 'mirror-a.example') {
              return slowMirrorACompleter.future;
            }
            return _utf8Response('unexpected', 500);
          }),
        );
        account.configureAccountServiceForTest(service);
        login_state.resetLoginStateForTest();

        host_config.host = _mirrorA;
        final staleFuture = login_state.initLogin();
        expect(login_state.loginState, login_state.LoginState.logging);

        // Switch to mirror B (no session) before mirror A responds.
        host_config.host = _mirrorB;
        host_config.hostEvent.value++;
        await login_state.activeLoginCheckFuture;
        expect(login_state.loginState, login_state.LoginState.noLogin);

        // Now mirror A finishes late with a valid user page; it must be ignored.
        slowMirrorACompleter.complete(_utf8Response(_userCenterHtml, 200));
        await staleFuture;
        expect(login_state.loginState, login_state.LoginState.noLogin);
        expect(login_state.loginUserInfo, isNull);
      },
    );
  });

  group('SiteLoginScreen WebView security policy', () {
    final origin = Uri.parse(_mirrorA);

    test(
      'restricts top-level navigation to same-origin HTTPS and blocks popups/schemes',
      () {
        expect(
          LoginWebViewPolicy.evaluateTopLevelNavigation(
            origin: origin,
            target: Uri.parse('$_mirrorA/users-login.html'),
          ),
          WebViewRequestDecision.allow,
        );
        expect(
          LoginWebViewPolicy.evaluateTopLevelNavigation(
            origin: origin,
            target: Uri.parse('$_mirrorA/users.html'),
          ),
          WebViewRequestDecision.allow,
        );
        expect(
          LoginWebViewPolicy.evaluateTopLevelNavigation(
            origin: origin,
            target: Uri.parse('$_mirrorB/users-login.html'),
          ),
          WebViewRequestDecision.blockCrossOriginTopLevel,
        );
        expect(
          LoginWebViewPolicy.evaluateTopLevelNavigation(
            origin: origin,
            target: Uri.parse('http://mirror-a.example/users-login.html'),
          ),
          WebViewRequestDecision.blockNonHttpsOrExternalScheme,
        );
        for (final external in const <String>[
          'intent://open#Intent;scheme=app;end',
          'tel:123456',
          'mailto:test@example.com',
          'weixin://dl/business',
          'javascript:alert(1)',
        ]) {
          expect(
            LoginWebViewPolicy.evaluateTopLevelNavigation(
              origin: origin,
              target: Uri.parse(external),
            ),
            WebViewRequestDecision.blockNonHttpsOrExternalScheme,
          );
        }
        expect(
          LoginWebViewPolicy.evaluatePopupWindow(
            origin: origin,
            target: Uri.parse('$_mirrorA/users-login.html'),
          ),
          WebViewRequestDecision.blockPopup,
        );
      },
    );

    test(
      'allows necessary login verification resources and blocks ads/trackers',
      () {
        for (final allowed in const <String>[
          '$_mirrorA/static/login.js',
          'https://challenges.cloudflare.com/turnstile/v0/api.js',
          'https://static.geetest.com/v4/gt4.js',
          'https://api.geetest.com/get.php',
          'https://js.hcaptcha.com/1/api.js',
          'https://www.google.com/recaptcha/api.js',
          'https://www.gstatic.com/recaptcha/releases/v1/recaptcha.js',
          'https://turing.captcha.qcloud.com/TCaptcha.js',
          'https://g.alicdn.com/AWSC/AWSC/awsc.js',
        ]) {
          expect(
            LoginWebViewPolicy.evaluateSubresource(
              origin: origin,
              target: Uri.parse(allowed),
            ),
            WebViewRequestDecision.allow,
            reason: 'Should allow verification/same-origin resource: $allowed',
          );
        }

        for (final adOrTracker in const <String>[
          'https://www.google-analytics.com/analytics.js',
          'https://www.googletagmanager.com/gtm.js',
          'https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js',
          'https://www.google.com/pagead/conversion.js',
          'https://hm.baidu.com/hm.js',
          'https://a.exoclick.com/ad-provider.js',
          'https://cdn.popads.net/pop.js',
        ]) {
          expect(
            LoginWebViewPolicy.evaluateSubresource(
              origin: origin,
              target: Uri.parse(adOrTracker),
            ),
            WebViewRequestDecision.blockAdOrTracker,
            reason: 'Should block ad/tracker: $adOrTracker',
          );
        }

        expect(
          LoginWebViewPolicy.evaluateSubresource(
            origin: origin,
            target: Uri.parse('https://unknown-thirdparty.example/widget.js'),
          ),
          WebViewRequestDecision.blockUnapprovedThirdParty,
        );

        expect(
          LoginWebViewPolicy.evaluateSubframeNavigation(
            origin: origin,
            target: Uri.parse('about:blank'),
          ),
          WebViewRequestDecision.allow,
        );
        expect(
          LoginWebViewPolicy.evaluateSubframeNavigation(
            origin: origin,
            target: Uri.parse(
              'https://challenges.cloudflare.com/cdn-cgi/challenge',
            ),
          ),
          WebViewRequestDecision.allow,
        );
        expect(
          LoginWebViewPolicy.evaluateSubframeNavigation(
            origin: origin,
            target: Uri.parse('https://unknown-iframe.example/ad.html'),
          ),
          WebViewRequestDecision.blockUnapprovedThirdParty,
        );
      },
    );

    test(
      'builds valid WKContentRuleList blockers and filters origin cookies',
      () {
        final blockers = LoginWebViewPolicy.buildIosMacOsContentBlockers();
        expect(blockers, isNotEmpty);
        for (final blocker in blockers) {
          final hasIf = blocker.trigger.ifDomain.isNotEmpty;
          final hasUnless = blocker.trigger.unlessDomain.isNotEmpty;
          expect(
            hasIf && hasUnless,
            isFalse,
            reason: 'WKContentRuleList forbids both ifDomain and unlessDomain',
          );
        }

        final filtered = LoginWebViewPolicy.filterOriginCookies(<Cookie>[
          Cookie(name: 'sid', value: 'abc123', domain: '.mirror-a.example'),
          Cookie(name: 'pref', value: '1', domain: 'mirror-a.example'),
          Cookie(name: 'track', value: 'evil', domain: 'ads.other.example'),
          Cookie(name: 'empty', value: '', domain: 'mirror-a.example'),
        ], origin: origin);
        expect(filtered, 'sid=abc123; pref=1');
      },
    );

    test(
      'enables Windows WebView2 dartRequestInterception policy and truthful scope notice',
      () {
        expect(
          LoginWebViewPolicy.isSupportedOperatingSystem('android'),
          isTrue,
        );
        expect(LoginWebViewPolicy.isSupportedOperatingSystem('ios'), isTrue);
        expect(LoginWebViewPolicy.isSupportedOperatingSystem('macos'), isTrue);
        expect(
          LoginWebViewPolicy.isSupportedOperatingSystem('windows'),
          isTrue,
        );
        expect(
          LoginWebViewPolicy.isSupportedOperatingSystem('Windows'),
          isTrue,
        );
        expect(LoginWebViewPolicy.isSupportedOperatingSystem('linux'), isFalse);
        expect(
          LoginWebViewPolicy.isSupportedOperatingSystem('fuchsia'),
          isFalse,
        );
        expect(LoginWebViewPolicy.isSupportedOperatingSystem(''), isFalse);

        expect(
          LoginWebViewPolicy.subresourceProtectionFor('android'),
          LoginWebViewSubresourceProtection.dartRequestInterception,
        );
        expect(
          LoginWebViewPolicy.subresourceProtectionFor('ios'),
          LoginWebViewSubresourceProtection.contentBlockers,
        );
        expect(
          LoginWebViewPolicy.subresourceProtectionFor('macos'),
          LoginWebViewSubresourceProtection.contentBlockers,
        );
        expect(
          LoginWebViewPolicy.subresourceProtectionFor('windows'),
          LoginWebViewSubresourceProtection.dartRequestInterception,
        );
        expect(
          LoginWebViewPolicy.subresourceProtectionFor('Windows'),
          LoginWebViewSubresourceProtection.dartRequestInterception,
        );
        expect(
          LoginWebViewPolicy.subresourceProtectionFor(' windows '),
          LoginWebViewSubresourceProtection.dartRequestInterception,
        );
        expect(
          LoginWebViewPolicy.subresourceProtectionFor('linux'),
          LoginWebViewSubresourceProtection.unsupported,
        );

        expect(
          LoginWebViewPolicy.supportsSubresourceInterception('android'),
          isTrue,
        );
        expect(
          LoginWebViewPolicy.supportsSubresourceInterception('ios'),
          isTrue,
        );
        expect(
          LoginWebViewPolicy.supportsSubresourceInterception('macos'),
          isTrue,
        );
        expect(
          LoginWebViewPolicy.supportsSubresourceInterception('windows'),
          isTrue,
        );
        expect(
          LoginWebViewPolicy.supportsSubresourceInterception('Windows'),
          isTrue,
        );
        expect(
          LoginWebViewPolicy.supportsSubresourceInterception('linux'),
          isFalse,
        );

        expect(
          LoginWebViewPolicy.usesDartRequestInterception('android'),
          isTrue,
        );
        expect(
          LoginWebViewPolicy.usesDartRequestInterception('windows'),
          isTrue,
        );
        expect(
          LoginWebViewPolicy.usesDartRequestInterception('Windows'),
          isTrue,
        );
        expect(LoginWebViewPolicy.usesDartRequestInterception('ios'), isFalse);
        expect(
          LoginWebViewPolicy.usesDartRequestInterception('macos'),
          isFalse,
        );
        expect(
          LoginWebViewPolicy.usesDartRequestInterception('linux'),
          isFalse,
        );

        expect(LoginWebViewPolicy.usesContentBlockers('android'), isFalse);
        expect(LoginWebViewPolicy.usesContentBlockers('windows'), isFalse);
        expect(LoginWebViewPolicy.usesContentBlockers('ios'), isTrue);
        expect(LoginWebViewPolicy.usesContentBlockers('macos'), isTrue);
        expect(LoginWebViewPolicy.usesContentBlockers('linux'), isFalse);

        // Platform disclosure must use plain Chinese guidance without raw
        // WebView API names while keeping isolation and platform boundaries clear.
        expect(
          LoginWebViewPolicy.platformRestrictionNotice,
          allOf([
            contains('当前分流隔离'),
            contains('广告与弹窗拦截'),
            contains('登录信息隔离'),
            contains('不会清空其他分流的缓存'),
            contains('无法拦截页面本身内嵌的推广内容'),
            contains('Linux 暂不支持内置登录页'),
            isNot(contains('shouldInterceptRequest')),
            isNot(contains('WKWebView')),
            isNot(contains('WKContentRuleList')),
            isNot(contains('contentBlockers')),
            isNot(contains('WebResourceRequested')),
            isNot(contains('403')),
            isNot(contains('Service Worker')),
            isNot(contains('WebSocket')),
            isNot(contains('about:blank')),
          ]),
        );

        final windowsInlineNotice =
            LoginWebViewPolicy.interceptionScopeNoticeFor('windows');
        expect(
          windowsInlineNotice,
          allOf(
            isNotNull,
            contains('弹窗与广告拦截'),
            contains('当前分流的登录状态'),
            isNot(contains('WebSocket')),
            isNot(contains('shouldInterceptRequest')),
          ),
        );
        expect(
          LoginWebViewPolicy.interceptionScopeNoticeFor('android'),
          equals(windowsInlineNotice),
        );
        expect(
          LoginWebViewPolicy.interceptionScopeNoticeFor('ios'),
          allOf(isNotNull, contains('弹窗与内容过滤'), contains('当前分流的登录状态')),
        );
        expect(
          LoginWebViewPolicy.interceptionScopeNoticeFor('macos'),
          allOf(isNotNull, contains('弹窗与内容过滤'), contains('当前分流的登录状态')),
        );
        expect(LoginWebViewPolicy.interceptionScopeNoticeFor('linux'), isNull);

        // Windows-specific external schemes are blocked on top-level, subframes,
        // and subresource interception.
        for (final winExternal in const <String>[
          'ms-windows-store://pdp/?ProductId=9NBLGGH4NNS1',
          'file:///C:/Windows/win.ini',
          'edge://settings',
        ]) {
          final uri = Uri.parse(winExternal);
          expect(
            LoginWebViewPolicy.evaluateTopLevelNavigation(
              origin: origin,
              target: uri,
            ),
            WebViewRequestDecision.blockNonHttpsOrExternalScheme,
          );
          expect(
            LoginWebViewPolicy.evaluateSubframeNavigation(
              origin: origin,
              target: uri,
            ),
            WebViewRequestDecision.blockNonHttpsOrExternalScheme,
          );
          expect(
            LoginWebViewPolicy.evaluateSubresource(origin: origin, target: uri),
            WebViewRequestDecision.blockNonHttpsOrExternalScheme,
          );
          final intercepted = LoginWebViewPolicy.interceptSubresourceRequest(
            origin: origin,
            target: uri,
          );
          expect(intercepted, isA<WebResourceResponse>());
          expect(intercepted!.statusCode, 403);
        }
      },
    );

    test(
      'passes through allowed requests for normal 200 and returns WebView2-compatible 403 for blocked requests',
      () {
        // Allowed requests return null so WebView2 / Android WebView executes
        // the normal network request (e.g. HTTP 200) without synthetic override.
        for (final allowed in const <String>[
          '$_mirrorA/users-login.html',
          '$_mirrorA/static/login.js',
          'https://MIRROR-A.EXAMPLE:443/users.html?from=login',
          'https://challenges.cloudflare.com/turnstile/v0/api.js',
          'https://static.geetest.com/v4/gt4.js',
          'https://www.google.com/recaptcha/api.js',
          'data:image/gif;base64,R0lGODlhAQABAAAAACw=',
        ]) {
          expect(
            LoginWebViewPolicy.interceptSubresourceRequest(
              origin: origin,
              target: Uri.parse(allowed),
            ),
            isNull,
            reason:
                'Allowed request should pass through for normal 200: $allowed',
          );
        }

        // Blocked requests return a WebView2-compatible 403 response with
        // non-empty short UTF-8 body, explicit headers, and HTTP reason phrase.
        final blockedTargets = <Uri?>[
          null,
          Uri.parse('https://www.google-analytics.com/analytics.js'),
          Uri.parse(
            'https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js',
          ),
          Uri.parse('https://unknown-thirdparty.example/widget.js'),
          Uri.parse('http://mirror-a.example/static/login.js'),
          Uri.parse('edge://settings'),
        ];

        for (final target in blockedTargets) {
          final response = LoginWebViewPolicy.interceptSubresourceRequest(
            origin: origin,
            target: target,
          );
          expect(
            response,
            isA<WebResourceResponse>(),
            reason:
                'Blocked target must return 403 WebResourceResponse: $target',
          );
          expect(response!.statusCode, 403);
          expect(response.reasonPhrase, isNotNull);
          expect(response.reasonPhrase!.trim(), isNotEmpty);
          expect(
            response.reasonPhrase,
            LoginWebViewPolicy.blockedSubresourceReasonPhrase,
          );
          expect(response.contentType, 'text/plain');
          expect(response.contentEncoding, 'utf-8');
          expect(response.headers, isNotNull);
          expect(response.headers, isNotEmpty);
          expect(
            response.headers!['Content-Type'],
            'text/plain; charset=utf-8',
          );
          expect(response.headers!['Cache-Control'], 'no-store');
          expect(response.data, isNotNull);
          expect(response.data, isNotEmpty);
          expect(
            utf8.decode(response.data!),
            LoginWebViewPolicy.blockedSubresourceBodyText,
          );
        }

        // Each response returns fresh mutable headers and data buffers.
        final first = LoginWebViewPolicy.buildBlockedSubresourceResponse();
        final second = LoginWebViewPolicy.buildBlockedSubresourceResponse();
        expect(identical(first.headers, second.headers), isFalse);
        expect(identical(first.data, second.data), isFalse);
        first.headers!['X-Test'] = '1';
        expect(second.headers!.containsKey('X-Test'), isFalse);
      },
    );

    test(
      'LoginWebViewPopupGuard injects document_start all-frame blocker and cancels native fallback',
      () {
        final scripts = LoginWebViewPopupGuard.buildInitialUserScripts();
        expect(scripts.length, 1);
        final script = scripts.single;
        expect(script.injectionTime, UserScriptInjectionTime.AT_DOCUMENT_START);
        expect(script.forMainFrameOnly, isFalse);
        expect(
          script.source,
          allOf([
            contains("Object.defineProperty(window, 'open'"),
            contains("addEventListener('click'"),
            contains("addEventListener('submit'"),
            contains('HTMLFormElement.prototype'),
            contains('formtarget'),
            contains('base[target]'),
          ]),
        );

        var now = DateTime.utc(2026, 12, 13, 12, 0, 0);
        final guard = LoginWebViewPopupGuard(
          origin: origin,
          fallbackBlockWindow: const Duration(seconds: 2),
          now: () => now,
        );

        // onCreateWindow always returns false (never hangs WebView2 deferral)
        // and arms a short-lived fallback block even for same-origin popups.
        expect(
          guard.handleCreateWindow(
            Uri.parse('https://MIRROR-A.EXAMPLE:443/popup#ad'),
          ),
          isFalse,
        );
        expect(guard.isBlockedFallback(Uri.parse('$_mirrorA/popup')), isTrue);
        expect(
          guard.evaluateNavigationAction(
            target: Uri.parse('$_mirrorA/popup'),
            isForMainFrame: true,
          ),
          NavigationActionPolicy.CANCEL,
        );
        // After consuming the blocked fallback, genuine same-origin nav is allowed.
        expect(
          guard.evaluateNavigationAction(
            target: Uri.parse('$_mirrorA/popup'),
            isForMainFrame: true,
          ),
          NavigationActionPolicy.ALLOW,
        );

        // Expired fallback blocks do not linger indefinitely.
        expect(
          guard.handleCreateWindow(Uri.parse('$_mirrorA/users.html')),
          isFalse,
        );
        now = now.add(const Duration(seconds: 3));
        expect(
          guard.isBlockedFallback(Uri.parse('$_mirrorA/users.html')),
          isFalse,
        );
        expect(
          guard.evaluateNavigationAction(
            target: Uri.parse('$_mirrorA/users.html'),
            isForMainFrame: true,
          ),
          NavigationActionPolicy.ALLOW,
        );

        // Navigation-layer restrictions remain intact for cross-origin and subframes.
        expect(
          guard.evaluateNavigationAction(
            target: Uri.parse('$_mirrorB/users-login.html'),
            isForMainFrame: true,
          ),
          NavigationActionPolicy.CANCEL,
        );
        expect(
          guard.evaluateNavigationAction(
            target: Uri.parse(
              'https://challenges.cloudflare.com/cdn-cgi/challenge',
            ),
            isForMainFrame: false,
          ),
          NavigationActionPolicy.ALLOW,
        );
        expect(
          guard.evaluateNavigationAction(
            target: Uri.parse('https://unknown-iframe.example/ad.html'),
            isForMainFrame: false,
          ),
          NavigationActionPolicy.CANCEL,
        );
      },
    );

    test(
      'evaluateLoginPageScope restricts login WebView to login/challenge paths and separates post-login landing from browsing',
      () {
        for (final loginUrl in const <String>[
          '$_mirrorA/users-login.html',
          '$_mirrorA/users-login.html?referer=%2F',
          '$_mirrorA/users-login_check.html',
          '$_mirrorA/users-reg.html',
          '$_mirrorA/users-forget_pwd.html',
          '$_mirrorA/cdn-cgi/challenge-platform/h/b/orchestrate/chl_page/v1',
          '$_mirrorA/?__cf_chl_tk=token123',
          '$_mirrorA/index.php?m=users&a=login',
        ]) {
          expect(
            LoginWebViewPolicy.evaluateLoginPageScope(
              origin: origin,
              target: Uri.parse(loginUrl),
            ),
            LoginPageNavigationScope.loginFlow,
            reason: 'Expected loginFlow for $loginUrl',
          );
        }

        for (final landingUrl in const <String>[
          '$_mirrorA/',
          _mirrorA,
          '$_mirrorA/index.html',
          '$_mirrorA/index.php',
          '$_mirrorA/users.html',
          '$_mirrorA/users-index.html',
          '$_mirrorA/users-users_fav.html',
          '$_mirrorA/users-users_fav-page-2.html',
        ]) {
          expect(
            LoginWebViewPolicy.evaluateLoginPageScope(
              origin: origin,
              target: Uri.parse(landingUrl),
            ),
            LoginPageNavigationScope.postLoginLanding,
            reason: 'Expected postLoginLanding for $landingUrl',
          );
        }

        for (final browsingUrl in const <String>[
          '$_mirrorA/albums.html',
          '$_mirrorA/albums-index-page-2.html',
          '$_mirrorA/albums-favorite_ranking.html',
          '$_mirrorA/photos-index-aid-1001.html',
          '$_mirrorA/photos-slide-aid-1001.html',
          '$_mirrorA/search/?q=test',
          '$_mirrorA/download-index-aid-1001.html',
          '$_mirrorA/users-fav_class.html',
          '$_mirrorA/users-save_fav-id-1001.html',
        ]) {
          expect(
            LoginWebViewPolicy.evaluateLoginPageScope(
              origin: origin,
              target: Uri.parse(browsingUrl),
            ),
            LoginPageNavigationScope.disallowedBrowsing,
            reason: 'Expected disallowedBrowsing for $browsingUrl',
          );
        }

        for (final blockedUrl in const <String>[
          '$_mirrorB/users-login.html',
          'http://mirror-a.example/users-login.html',
          'javascript:alert(1)',
          '$_mirrorA/analytics.js',
        ]) {
          expect(
            LoginWebViewPolicy.evaluateLoginPageScope(
              origin: origin,
              target: Uri.parse(blockedUrl),
            ),
            LoginPageNavigationScope.blockedBySecurityPolicy,
            reason: 'Expected blockedBySecurityPolicy for $blockedUrl',
          );
        }
      },
    );
  });

  group('AccountService lazy persistent HTTP client', () {
    test(
      'reuses one lazily owned HTTP client across sequential authenticated requests without closing per request',
      () async {
        final store = InMemorySessionStore();
        final createdClients = <_TrackingHttpClient>[];
        final receivedCookies = <String>[];

        final service = account.AccountService(
          store: store,
          clientFactory: () {
            final tracking = _TrackingHttpClient(
              MockClient((request) async {
                receivedCookies.add(request.headers['Cookie'] ?? '');
                if (request.url.path == '/users-users_fav.html') {
                  return _utf8Response(_favoritesPage1Html, 200);
                }
                return _utf8Response(_userCenterHtml, 200);
              }),
            );
            createdClients.add(tracking);
            return tracking;
          },
        );
        addTearDown(service.closeHttpClient);

        await store.writeCookie(_mirrorA, 'session=reuse123');
        expect(createdClients, isEmpty);

        final firstUser = await service.loginUser(host: _mirrorA);
        final secondUser = await service.loginUser(host: _mirrorA);
        final favorites = await service.favoriteList(
          host: _mirrorA,
          partitionId: 0,
          page: 1,
        );

        expect(firstUser.nicename, 'AliceTester');
        expect(secondUser.nicename, 'AliceTester');
        expect(favorites.comics, hasLength(2));
        expect(createdClients, hasLength(1));
        expect(createdClients.single.sendCount, greaterThanOrEqualTo(3));
        expect(createdClients.single.closeCount, 0);
        expect(receivedCookies, everyElement(contains('session=reuse123')));
      },
    );

    test(
      'closeHttpClient closes owned client once, lazily recreates on next request, and never closes injected client',
      () async {
        final store = InMemorySessionStore();
        final createdClients = <_TrackingHttpClient>[];

        final ownedService = account.AccountService(
          store: store,
          clientFactory: () {
            final tracking = _TrackingHttpClient(
              MockClient((_) async => _utf8Response(_userCenterHtml, 200)),
            );
            createdClients.add(tracking);
            return tracking;
          },
        );
        addTearDown(ownedService.closeHttpClient);

        await store.writeCookie(_mirrorA, 'session=recycle1');

        // Closing before any request is a safe no-op.
        ownedService.closeHttpClient();
        expect(createdClients, isEmpty);

        await ownedService.loginUser(host: _mirrorA);
        expect(createdClients, hasLength(1));
        expect(createdClients[0].closeCount, 0);

        // Closing disposes the owned client once and is idempotent.
        ownedService.closeHttpClient();
        ownedService.closeHttpClient();
        expect(createdClients[0].closeCount, 1);

        // Subsequent request lazily allocates a fresh owned client.
        final userAfterClose = await ownedService.loginUser(host: _mirrorA);
        expect(userAfterClose.nicename, 'AliceTester');
        expect(createdClients, hasLength(2));
        expect(createdClients[1].closeCount, 0);
        expect(createdClients[1].sendCount, greaterThanOrEqualTo(1));

        // Externally injected client is never closed by closeHttpClient().
        final injectedClient = _TrackingHttpClient(
          MockClient((_) async => _utf8Response(_userCenterHtml, 200)),
        );
        addTearDown(injectedClient.close);

        final injectedService = account.AccountService(
          store: store,
          client: injectedClient,
          clientFactory: () =>
              fail('clientFactory must not be called when client is injected'),
        );

        await injectedService.loginUser(host: _mirrorA);
        injectedService.closeHttpClient();
        expect(injectedClient.closeCount, 0);

        final userAfterInjectedClose = await injectedService.loginUser(
          host: _mirrorA,
        );
        expect(userAfterInjectedClose.nicename, 'AliceTester');
        expect(injectedClient.sendCount, greaterThanOrEqualTo(2));
        expect(injectedClient.closeCount, 0);
      },
    );

    test(
      'closeAccountHttpClient, configureAccountServiceForTest, and resetAccountServiceForTest close owned singleton client without closing injected client',
      () async {
        addTearDown(account.resetAccountServiceForTest);

        final store = InMemorySessionStore();
        final clientsA = <_TrackingHttpClient>[];
        final clientsB = <_TrackingHttpClient>[];

        final serviceA = account.AccountService(
          store: store,
          clientFactory: () {
            final tracking = _TrackingHttpClient(
              MockClient((_) async => _utf8Response(_userCenterHtml, 200)),
            );
            clientsA.add(tracking);
            return tracking;
          },
        );
        final serviceB = account.AccountService(
          store: store,
          clientFactory: () {
            final tracking = _TrackingHttpClient(
              MockClient((_) async => _utf8Response(_userCenterHtml, 200)),
            );
            clientsB.add(tracking);
            return tracking;
          },
        );

        await store.writeCookie(_mirrorA, 'session=singleton1');

        account.configureAccountServiceForTest(serviceA);
        await account.loginUser(host: _mirrorA);
        expect(clientsA, hasLength(1));
        expect(clientsA[0].closeCount, 0);

        account.closeAccountHttpClient();
        expect(clientsA[0].closeCount, 1);

        // Next request lazily creates a new client on serviceA.
        await account.loginUser(host: _mirrorA);
        expect(clientsA, hasLength(2));
        expect(clientsA[1].closeCount, 0);

        // Re-configuring with the identical instance does not close its client.
        account.configureAccountServiceForTest(serviceA);
        expect(clientsA[1].closeCount, 0);

        // Replacing singleton closes previous singleton's owned client.
        account.configureAccountServiceForTest(serviceB);
        expect(clientsA[1].closeCount, 1);

        await account.loginUser(host: _mirrorA);
        expect(clientsB, hasLength(1));
        expect(clientsB[0].closeCount, 0);

        // Resetting singleton closes previous singleton's owned client.
        account.resetAccountServiceForTest();
        expect(clientsB[0].closeCount, 1);

        // Singleton with an injected client never closes it on close/reset.
        final injectedClient = _TrackingHttpClient(
          MockClient((_) async => _utf8Response(_userCenterHtml, 200)),
        );
        addTearDown(injectedClient.close);

        final injectedService = account.AccountService(
          store: store,
          client: injectedClient,
        );
        account.configureAccountServiceForTest(injectedService);
        await account.loginUser(host: _mirrorA);
        account.closeAccountHttpClient();
        account.resetAccountServiceForTest();
        expect(injectedClient.closeCount, 0);
      },
    );
  });
}

class _TrackingHttpClient extends http.BaseClient {
  _TrackingHttpClient(this._inner);

  final http.Client _inner;
  int sendCount = 0;
  int closeCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sendCount++;
    return _inner.send(request);
  }

  @override
  void close() {
    closeCount++;
    _inner.close();
    super.close();
  }
}
