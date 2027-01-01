// Offline synthetic tests for AccountService.favoritePageReader.
// No live network, real accounts, device access, or private data.
import 'dart:convert' show utf8;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;

const String _origin = 'https://mirror-a.example';
const String _otherOrigin = 'https://mirror-b.example';
const int _folderId = 20;

class _MemStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};
  int readCount = 0;

  @override
  Future<String?> readCookie(String origin) async {
    readCount++;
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

http.Response _loginRedirect() => _html(
  '',
  statusCode: 302,
  headers: const <String, String>{'location': '/users-users_fav.html'},
);

String _favHomeHtml() =>
    '''
<!doctype html>
<html><body>
  <a href="/users-logout.html">退出</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    <a href="/users-users_fav-c-$_folderId.html">合成夹</a>
  </div>
  <select name="favc_id">
    <option value="0">全部</option>
    <option value="$_folderId">合成夹</option>
  </select>
  <ul class="fav_list"></ul>
</body></html>''';

String _folderPageHtml({
  required int page,
  required int comicId,
  required int favId,
  int activeFolderId = _folderId,
  int totalPages = 3,
}) {
  final pagerLinks = List<String>.generate(totalPages, (i) {
    final p = i + 1;
    final href = p == 1
        ? '/users-users_fav-c-$_folderId.html'
        : '/users-users_fav-c-$_folderId-page-$p.html';
    return '<a href="$href">$p</a>';
  }).join('\n');
  return '''
<!doctype html>
<html><body>
  <a href="/users-logout.html">退出</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    <a href="/users-users_fav-c-$activeFolderId.html" class="active">合成夹</a>
  </div>
  <select name="favc_id">
    <option value="0">全部</option>
    <option value="$activeFolderId" selected>合成夹</option>
  </select>
  <ul class="fav_list">
    <li class="gallary_item">
      <a href="/photos-index-aid-$comicId.html" title="Work $comicId">Work $comicId</a>
      <a href="/users-fav_del-aid-$favId.html">删除</a>
    </li>
  </ul>
  <div class="paginator">$pagerLinks</div>
</body></html>''';
}

String _mobileUnrecognizedFolderHtml({int page = 1}) =>
    '''
<!doctype html>
<html><body>
  <a href="/users-logout.html">退出</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    <a href="/users-users_fav-c-$_folderId.html" class="active">合成夹</a>
  </div>
  <select name="favc_id">
    <option value="0">全部</option>
    <option value="$_folderId" selected>合成夹</option>
  </select>
  <div class="m_shelf_grid">
    <div class="m_card">
      <a href="/photos-index-aid-${6000 + page}.html" title="Mobile $page">Mobile $page</a>
    </div>
  </div>
</body></html>''';

Future<account.AccountService> _authedService(
  _MemStore store,
  Future<http.Response> Function(http.Request request) handler,
) async {
  await store.writeCookie(_origin, 'MPIC_AUTH=synth_50');
  return account.AccountService(
    store: store,
    client: MockClient((request) async {
      expect(request.url.origin, _origin);
      expect(request.followRedirects, isFalse);
      return handler(request);
    }),
  );
}

void main() {
  tearDown(account.resetAccountServiceForTest);

  for (final large in [false, true]) {
    test('folder requests follow entry cookie rotation (large=$large)', () async {
      final store = _MemStore();
      final service = await _authedService(store, (request) async {
        switch (request.url.path) {
          case '/users-login.html':
            return _loginRedirect();
          case '/users-users_fav.html':
            return _html(
              _favHomeHtml() + (large ? ' ' * 32768 : ''),
              headers: const {'set-cookie': 'MPIC_AUTH=rotated; Path=/'},
            );
          case '/users-users_fav-c-$_folderId.html':
          case '/users-users_fav-c-$_folderId-page-2.html':
            if (request.headers['cookie'] != 'MPIC_AUTH=rotated') {
              return _html(
                '',
                statusCode: 302,
                headers: const {'location': '/users-login.html'},
              );
            }
            final page = request.url.path.contains('page-2') ? 2 : 1;
            return _html(
              _folderPageHtml(page: page, comicId: 5000 + page, favId: 9000 + page),
            );
          default:
            fail('Unexpected request path');
        }
      });
      final reader = service.favoritePageReader(
        host: _origin,
        partitionId: _folderId,
      );
      expect((await reader(1)).comics.single.id, 5001);
      expect((await reader(2)).comics.single.id, 5002);
      expect(store.entries[_origin], 'MPIC_AUTH=synth_50');
    });
  }

  test(
    '3-page folder reuses home/partition with 1 GET per later page',
    () async {
      final store = _MemStore();
      final paths = <String>[];
      final service = await _authedService(store, (request) async {
        paths.add(request.url.path);
        switch (request.url.path) {
          case '/users-login.html':
            return _loginRedirect();
          case '/users-users_fav.html':
            return _html(_favHomeHtml());
          case '/users-users_fav-c-$_folderId.html':
            return _html(_folderPageHtml(page: 1, comicId: 5001, favId: 9001));
          case '/users-users_fav-c-$_folderId-page-2.html':
            return _html(_folderPageHtml(page: 2, comicId: 5002, favId: 9002));
          case '/users-users_fav-c-$_folderId-page-3.html':
            return _html(_folderPageHtml(page: 3, comicId: 5003, favId: 9003));
          default:
            return _html('not found', statusCode: 404);
        }
      });

      final reader = service.favoritePageReader(
        host: _origin,
        partitionId: _folderId,
      );
      expect(store.readCount, 0);
      expect(paths, isEmpty);

      final p1 = await reader(1);
      expect(p1.comics.single.id, 5001);
      expect(p1.comics.single.favouriteId, 9001);
      expect(p1.maxPage, 3);
      expect(paths, <String>[
        '/users-login.html',
        '/users-users_fav.html',
        '/users-users_fav-c-$_folderId.html',
      ]);

      paths.clear();
      final p2 = await reader(2);
      expect(p2.comics.single.id, 5002);
      expect(paths, <String>['/users-users_fav-c-$_folderId-page-2.html']);

      paths.clear();
      final p3 = await reader(3);
      expect(p3.comics.single.id, 5003);
      expect(paths, <String>['/users-users_fav-c-$_folderId-page-3.html']);

      paths.clear();
      final p4 = await reader(4);
      expect(p4.comics, isEmpty);
      expect(p4.currentPage, 4);
      expect(p4.maxPage, 3);
      expect(paths, isEmpty);

      // Re-reading page 1 fetches base URI directly without re-fetching home.
      paths.clear();
      final p1Again = await reader(1);
      expect(p1Again.comics.single.id, 5001);
      expect(paths, <String>['/users-users_fav-c-$_folderId.html']);

      // Fresh closure does not share state with the first reader, but reuses
      // the service-level confirmed favoritesListUri cache.
      paths.clear();
      final secondReader = service.favoritePageReader(
        host: _origin,
        partitionId: _folderId,
      );
      await secondReader(1);
      expect(paths, <String>[
        '/users-users_fav.html',
        '/users-users_fav-c-$_folderId.html',
      ]);
    },
  );

  test(
    'guards wrong page redirect, wrong partition alias, and unconfirmed folder',
    () async {
      final store = _MemStore();
      var mode = 'wrong_page';
      final service = await _authedService(store, (request) async {
        switch (request.url.path) {
          case '/users-login.html':
            return _loginRedirect();
          case '/users-users_fav.html':
            return _html(_favHomeHtml());
          case '/users-users_fav-c-$_folderId.html':
            return _html(_folderPageHtml(page: 1, comicId: 5101, favId: 9101));
          case '/users-users_fav-c-$_folderId-page-2.html':
            if (mode == 'wrong_page') {
              return _html(
                '',
                statusCode: 302,
                headers: const <String, String>{
                  'location': '/users-users_fav-c-$_folderId-page-1.html',
                },
              );
            }
            if (mode == 'wrong_partition') {
              return _html(
                '',
                statusCode: 302,
                headers: const <String, String>{
                  'location': '/users-users_fav-c-99-page-2.html',
                },
              );
            }
            return _html(
              _folderPageHtml(
                page: 2,
                comicId: 5102,
                favId: 9102,
                activeFolderId: 99,
              ),
            );
          case '/users-users_fav-c-$_folderId-page-1.html':
            return _html(_folderPageHtml(page: 1, comicId: 5101, favId: 9101));
          case '/users-users_fav-c-99-page-2.html':
            return _html(
              _folderPageHtml(
                page: 2,
                comicId: 5992,
                favId: 9992,
                activeFolderId: 99,
              ),
            );
          default:
            return _html('not found', statusCode: 404);
        }
      });

      final reader = service.favoritePageReader(
        host: _origin,
        partitionId: _folderId,
        verifySelectedFolder: true,
      );
      await reader(1);

      for (final nextMode in const <String>[
        'wrong_page',
        'wrong_partition',
        'wrong_active_folder',
      ]) {
        mode = nextMode;
        await expectLater(
          reader(2),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.invalidResponse,
            ),
          ),
        );
      }
    },
  );

  test('blocks cross-session relogin, logout, wrong origin, and mid-request change', () async {
    final store = _MemStore();
    var requestCount = 0;
    final requestPaths = <String>[];
    late account.AccountService service;
    var rotateInFlight = false;
    service = await _authedService(store, (request) async {
      requestCount++;
      requestPaths.add(request.url.path);
      if (request.url.path == '/users-login.html') {
        return _loginRedirect();
      }
      if (request.url.path == '/users-users_fav.html') {
        return _html(_favHomeHtml());
      }
      if (request.url.path == '/users-users_fav-c-$_folderId.html') {
        return _html(_folderPageHtml(page: 1, comicId: 5201, favId: 9201));
      }
      if (request.url.path == '/users-users_fav-c-$_folderId-page-2.html') {
        if (rotateInFlight) {
          rotateInFlight = false;
          await service.setCookies(host: _origin, cookie: 'MPIC_AUTH=synth_50');
        }
        return _html(_folderPageHtml(page: 2, comicId: 5202, favId: 9202));
      }
      return _html('not found', statusCode: 404);
    });

    final wrongOriginToken = service.currentSessionToken(host: _otherOrigin);
    final wrongOriginReader = service.favoritePageReader(
      host: _origin,
      partitionId: _folderId,
      expectedSession: wrongOriginToken,
    );
    await expectLater(
      wrongOriginReader(1),
      throwsA(isA<account.AccountSessionChangedException>()),
    );
    expect(requestCount, 0);

    final reader = service.favoritePageReader(
      host: _origin,
      partitionId: _folderId,
    );
    await reader(1);
    final countAfterP1 = requestCount;
    expect(countAfterP1, 3);
    requestPaths.clear();

    rotateInFlight = true;
    await expectLater(
      reader(2),
      throwsA(isA<account.AccountSessionChangedException>()),
    );
    // One page request triggers a synthetic session rotation. The rotation's
    // login verification necessarily adds its login and auth-gated favorites
    // requests; assert the exact traffic rather than counting that as reader
    // traffic.
    expect(requestPaths, <String>[
      '/users-users_fav-c-$_folderId-page-2.html',
      '/users-login.html',
      '/users-users_fav.html',
    ]);
    expect(requestCount, countAfterP1 + requestPaths.length);

    // Subsequent call after mid-request relogin fails with 0 extra requests.
    await expectLater(
      reader(2),
      throwsA(isA<account.AccountSessionChangedException>()),
    );
    expect(requestCount, countAfterP1 + requestPaths.length);
    expect(requestPaths, <String>[
      '/users-users_fav-c-$_folderId-page-2.html',
      '/users-login.html',
      '/users-users_fav.html',
    ]);

    // Logout invalidates a newly pinned reader with 0 requests.
    final logoutReader = service.favoritePageReader(
      host: _origin,
      partitionId: _folderId,
    );
    await service.clearSession(host: _origin);
    await expectLater(
      logoutReader(1),
      throwsA(isA<account.AccountSessionChangedException>()),
    );
    expect(requestCount, countAfterP1 + requestPaths.length);
    expect(requestPaths, <String>[
      '/users-users_fav-c-$_folderId-page-2.html',
      '/users-login.html',
      '/users-users_fav.html',
    ]);
  });

  test('supports pre-cancel and mid-request cancel without corrupting state', () async {
    final store = _MemStore();
    final paths = <String>[];
    var cancelled = true;
    var cancelOnP2 = false;
    final service = await _authedService(store, (request) async {
      paths.add(request.url.path);
      if (request.url.path == '/users-login.html') {
        return _loginRedirect();
      }
      if (request.url.path == '/users-users_fav.html') {
        return _html(_favHomeHtml());
      }
      if (request.url.path == '/users-users_fav-c-$_folderId.html') {
        return _html(_folderPageHtml(page: 1, comicId: 5301, favId: 9301));
      }
      if (request.url.path == '/users-users_fav-c-$_folderId-page-2.html') {
        if (cancelOnP2) {
          cancelOnP2 = false;
          cancelled = true;
        }
        return _html(_folderPageHtml(page: 2, comicId: 5302, favId: 9302));
      }
      return _html('not found', statusCode: 404);
    });

    final preCancelled = service.favoritePageReader(
      host: _origin,
      partitionId: _folderId,
      cancelled: () => cancelled,
    );
    await expectLater(
      preCancelled(1),
      throwsA(isA<account.AccountRequestCancelledException>()),
    );
    expect(store.readCount, 0);
    expect(paths, isEmpty);

    cancelled = false;
    await preCancelled(1);
    paths.clear();

    cancelOnP2 = true;
    await expectLater(
      preCancelled(2),
      throwsA(isA<account.AccountRequestCancelledException>()),
    );
    expect(paths, <String>['/users-users_fav-c-$_folderId-page-2.html']);

    // Clearing cancel flag allows page 2 to succeed with a single GET.
    cancelled = false;
    paths.clear();
    final p2 = await preCancelled(2);
    expect(p2.comics.single.id, 5302);
    expect(paths, <String>['/users-users_fav-c-$_folderId-page-2.html']);
  });

  test('carries desktop fallback from page 1 to pages 2-3 unless strict verify', () async {
    final store = _MemStore();
    final seen = <String>[];
    final service = await _authedService(store, (request) async {
      final isDesktop =
          request.headers['user-agent'] == account.accountDesktopUserAgent;
      seen.add('${isDesktop ? 'D' : 'M'} ${request.url.path}');
      if (request.url.path == '/users-login.html') {
        return _loginRedirect();
      }
      if (request.url.path == '/users-users_fav.html') {
        return _html(_favHomeHtml());
      }
      if (request.url.path == '/users-users_fav-c-$_folderId.html') {
        return isDesktop
            ? _html(_folderPageHtml(page: 1, comicId: 5401, favId: 9401))
            : _html(_mobileUnrecognizedFolderHtml(page: 1));
      }
      if (request.url.path == '/users-users_fav-c-$_folderId-page-2.html') {
        return _html(_folderPageHtml(page: 2, comicId: 5402, favId: 9402));
      }
      if (request.url.path == '/users-users_fav-c-$_folderId-page-3.html') {
        return _html(_folderPageHtml(page: 3, comicId: 5403, favId: 9403));
      }
      return _html('not found', statusCode: 404);
    });

    final reader = service.favoritePageReader(
      host: _origin,
      partitionId: _folderId,
    );
    final p1 = await reader(1);
    expect(p1.comics.single.id, 5401);
    expect(seen, <String>[
      'M /users-login.html',
      'M /users-users_fav.html',
      'M /users-users_fav-c-$_folderId.html',
      'D /users-users_fav-c-$_folderId.html',
    ]);

    seen.clear();
    final p2 = await reader(2);
    final p3 = await reader(3);
    expect(p2.comics.single.id, 5402);
    expect(p3.comics.single.id, 5403);
    expect(seen, <String>[
      'D /users-users_fav-c-$_folderId-page-2.html',
      'D /users-users_fav-c-$_folderId-page-3.html',
    ]);

    // Strict verification disallows desktop fallback.
    seen.clear();
    final strictReader = service.favoritePageReader(
      host: _origin,
      partitionId: _folderId,
      verifySelectedFolder: true,
    );
    await expectLater(
      strictReader(1),
      throwsA(isA<account.AccountUnrecognizedFavoritesListException>()),
    );
    expect(seen.where((entry) => entry.startsWith('D ')), isEmpty);
  });

  test(
    'favoriteList and favoritePageReader reject negative partitionId consistently',
    () async {
      final store = _MemStore();
      final paths = <String>[];
      final service = await _authedService(store, (request) async {
        paths.add(request.url.path);
        return _html('unexpected', statusCode: 500);
      });

      final expectedError = isA<account.AccountException>()
          .having(
            (e) => e.kind,
            'kind',
            account.AccountErrorKind.unsupportedRoute,
          )
          .having((e) => e.message, 'message', '无效的收藏夹 ID');

      await expectLater(
        service.favoriteList(host: _origin, partitionId: -1, page: 1),
        throwsA(expectedError),
      );
      await expectLater(
        service.favoritePageReader(host: _origin, partitionId: -1)(1),
        throwsA(expectedError),
      );
      expect(paths, isEmpty);
    },
  );
}
