// Offline synthetic regressions for +46 mobile UpdateList delete-action URL
// targets during selected-folder readback. No live network, real account data,
// or device interaction.
import 'dart:convert' show utf8;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;

const String _origin = 'https://mirror-a.example';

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

const String _authChrome = '''
    <div class="user_name">AliceTester</div>
    <a href="/users-logout.html">退出</a>
''';

const String _folderNavBase = '''
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      <a href="/users-users_fav-c-10.html">精选本子</a>
    </div>
''';

const String _folderNav10 = '''
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      <a href="/users-users_fav-c-10.html" class="active">精选本子</a>
    </div>
''';

const String _rootFavoritesHtml = '''
<!doctype html>
<html>
  <body>
$_authChrome
$_folderNavBase
  </body>
</html>
''';

String _updateListCard({
  required int comicId,
  required String title,
  required String deleteHandler,
}) {
  return '''
<div class="itemBox">
  <div class="itemImg">
    <a href="photos-index-aid-$comicId.html"><img src="/images/$comicId.jpg" alt="Cover $comicId" /></a>
  </div>
  <div class="itemTxt">
    <div class="title">
      <p class="subname"><a href="photos-index-aid-$comicId.html">$title</a></p>
    </div>
    <a href="photos-index-aid-$comicId.html">阅读 $comicId</a>
    <button type="button" class="shelf-del" onclick="$deleteHandler">删除</button>
  </div>
</div>
''';
}

String _mixedTargetUpdateListCard({
  required String photoHref,
  required int localComicId,
  required String deleteHandler,
}) {
  return '''
<div class="itemBox">
  <div class="itemImg">
    <a href="$photoHref"><img src="/images/$localComicId.jpg" alt="Cover $localComicId" /></a>
  </div>
  <div class="itemTxt">
    <div class="title">
      <p class="subname"><a href="photos-index-aid-$localComicId.html">Mixed Target $localComicId</a></p>
    </div>
    <a href="photos-index-aid-$localComicId.html">阅读 $localComicId</a>
    <button type="button" class="shelf-del" onclick="$deleteHandler">删除</button>
  </div>
</div>
''';
}

String _folderPageHtml(String updateListInner) {
  return '''
<!doctype html>
<html>
  <body>
$_authChrome
$_folderNav10
    <div class="UpdateList mt0">
      <div>
$updateListInner
      </div>
    </div>
  </body>
</html>
''';
}

Future<void> _warmFolderReadback({
  required String updateListInner,
  required List<http.Request> requests,
}) async {
  final store = _InMemorySessionStore();
  await store.writeCookie(_origin, 'sid=secret_session_target46');
  final service = account.AccountService(
    store: store,
    userAgent: account.accountDefaultUserAgent,
    client: MockClient((request) async {
      requests.add(request);
      expect(request.method, 'GET');
      expect(request.followRedirects, isFalse);
      expect(request.headers['Cookie'], 'sid=secret_session_target46');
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
        return _html(_rootFavoritesHtml);
      }
      if (request.url.path == '/users-users_fav-c-10.html') {
        return _html(_folderPageHtml(updateListInner));
      }
      return _html('not found', statusCode: 404);
    }),
  );
  final folders = await service.favoritesPartitions(host: _origin);
  expect(folders.partitionList.map((folder) => folder.id), contains(10));
  requests.clear();
  account.configureAccountServiceForTest(service);
}

void main() {
  tearDown(() {
    account.resetAccountServiceForTest();
  });

  test(
      'favoriteFolderReadback recognizes a work whose fav_del handler carries a verified same-origin delete URL',
      () async {
    final requests = <http.Request>[];
    await _warmFolderReadback(
      requests: requests,
      updateListInner: _updateListCard(
        comicId: 4801,
        title: 'Url Handler Work 4801',
        deleteHandler: "javascript: fav_del('/users-fav_del-aid-9001.html');",
      ),
    );

    final readback = await account.favoriteFolderReadback(
      host: _origin,
      partitionId: 10,
      page: 1,
    );

    expect(readback.comics.length, 1);
    expect(readback.comics.single.id, 4801);
    expect(readback.comics.single.title, 'Url Handler Work 4801');
    expect(readback.comics.single.cover, contains('4801'));
    expect(readback.comics.single.favouriteId, 9001);
    expect(readback.currentPage, 1);
    expect(readback.maxPage, 1);
    expect(
      requests.map((request) => request.url.path).toList(),
      equals(<String>[
        '/users-users_fav.html',
        '/users-users_fav-c-10.html',
      ]),
    );
    for (final request in requests) {
      expect(
        request.headers['User-Agent'],
        account.accountDefaultUserAgent,
      );
    }
    expect(
      requests.where(
        (request) =>
            request.headers['User-Agent'] == account.accountDesktopUserAgent,
      ),
      isEmpty,
    );
  });

  test(
      'favoriteFolderReadback rejects contradictory, foreign, zero, and comment-only fav_del URL targets',
      () async {
    final cases = <({String name, String handler})>[
      (
        name: 'contradictory path/query delete target',
        handler: "javascript: fav_del('/users-fav_del-aid-9001.html?aid=9002');",
      ),
      (
        name: 'foreign delete URL target',
        handler:
            "javascript: fav_del('https://evil.example/users-fav_del-aid-9001.html');",
      ),
      (
        name: 'zero delete URL target',
        handler: "javascript: fav_del('/users-fav_del-aid-0.html');",
      ),
      (
        name: 'inert comment-only delete handler',
        handler: "// fav_del('/users-fav_del-aid-9001.html')",
      ),
    ];

    for (final item in cases) {
      final requests = <http.Request>[];
      await _warmFolderReadback(
        requests: requests,
        updateListInner: _updateListCard(
          comicId: 4801,
          title: 'Invalid Target 4801',
          deleteHandler: item.handler,
        ),
      );

      await expectLater(
        account.favoriteFolderReadback(
          host: _origin,
          partitionId: 10,
          page: 1,
        ),
        throwsA(isA<account.AccountUnrecognizedFavoritesListException>()),
        reason: 'Must fail closed for: ${item.name}',
      );
      expect(
        requests.map((request) => request.url.path).toList(),
        equals(<String>[
          '/users-users_fav.html',
          '/users-users_fav-c-10.html',
        ]),
        reason: item.name,
      );
      expect(
        requests.every(
          (request) =>
              request.headers['User-Agent'] ==
              account.accountDefaultUserAgent,
        ),
        isTrue,
        reason: item.name,
      );
    }
  });

  test(
      'favoriteFolderReadback does not reaccept a rejected mobile .UpdateList .itemBox via the legacy container fallback',
      () async {
    final cases = <({String name, String cardHtml})>[
      (
        name: 'two different comic aid links with explicit delete URL',
        cardHtml: _mixedTargetUpdateListCard(
          photoHref: 'photos-index-aid-4802.html',
          localComicId: 4801,
          deleteHandler: "javascript: fav_del('/users-fav_del-aid-9001.html');",
        ),
      ),
      (
        name: 'cross-origin photo link mixed with local link and explicit delete URL',
        cardHtml: _mixedTargetUpdateListCard(
          photoHref: 'https://cdn-evil.example/photos-index-aid-4801.html',
          localComicId: 4801,
          deleteHandler: "javascript: fav_del('/users-fav_del-aid-9001.html');",
        ),
      ),
    ];

    for (final item in cases) {
      final requests = <http.Request>[];
      await _warmFolderReadback(
        requests: requests,
        updateListInner: item.cardHtml,
      );

      await expectLater(
        account.favoriteFolderReadback(
          host: _origin,
          partitionId: 10,
          page: 1,
        ),
        throwsA(isA<account.AccountUnrecognizedFavoritesListException>()),
        reason: 'Rejected mobile card must not be reaccepted: ${item.name}',
      );
      expect(
        requests.map((request) => request.url.path).toList(),
        equals(<String>[
          '/users-users_fav.html',
          '/users-users_fav-c-10.html',
        ]),
        reason: item.name,
      );
      expect(
        requests.every(
          (request) =>
              request.headers['User-Agent'] ==
              account.accountDefaultUserAgent,
        ),
        isTrue,
        reason: item.name,
      );
      expect(
        requests.where(
          (request) =>
              request.headers['User-Agent'] == account.accountDesktopUserAgent,
        ),
        isEmpty,
        reason: item.name,
      );
    }
  });
}
