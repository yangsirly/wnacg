// Offline synthetic regressions for +46 mobile UpdateList shelf markup. No
// live network, real account data, or device interaction.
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

const String _warmShelfHtml = '''
<!doctype html>
<html>
  <body>
$_authChrome
$_folderNavBase
    <ul class="fav_list"></ul>
  </body>
</html>
''';

const String _folderBaseHtml = '''
<!doctype html>
<html>
  <body>
$_authChrome
$_folderNavBase
  </body>
</html>
''';

String _itemBoxFor(
  int comicId, {
  String linkPrefix = '',
  int? imageId,
  int? subnameId,
  int? textLinkId,
  String? title,
  String? deleteControl,
}) {
  final imageComicId = imageId ?? comicId;
  final subComicId = subnameId ?? comicId;
  final textComicId = textLinkId ?? comicId;
  final label = title ?? 'Shelf Work $comicId';
  final favDelNumber = 9000 + comicId;
  final control = deleteControl ??
      '<a href="javascript: void(0)" onclick="fav_del($favDelNumber);">删除</a>';
  return '''
<div class="itemBox">
  <div class="itemImg">
    <a href="${linkPrefix}photos-index-aid-$imageComicId.html"><img src="/images/$imageComicId.jpg" alt="Cover $imageComicId" /></a>
  </div>
  <div class="itemTxt">
    <div class="title">
      <p class="subname"><a href="${linkPrefix}photos-index-aid-$subComicId.html">$label</a></p>
    </div>
    <a href="${linkPrefix}photos-index-aid-$textComicId.html">阅读 $comicId</a>
    $control
  </div>
</div>
''';
}

String _shelfDocument({
  String? updateListInner,
  String folderNav = _folderNavBase,
  String extraBefore = '',
  String extraAfter = '',
}) {
  final list = updateListInner == null
      ? ''
      : '''
    <div class="UpdateList mt0">
      <div>
$updateListInner
      </div>
    </div>''';
  return '''
<!doctype html>
<html>
  <body>
$_authChrome
$folderNav
$extraBefore
$list
$extraAfter
  </body>
</html>
''';
}

String _updateListShelfPage({
  required int startId,
  required int count,
  String folderNav = _folderNavBase,
}) {
  final cards = List<String>.generate(
    count,
    (index) => _itemBoxFor(startId + index),
  ).join('\n');
  return _shelfDocument(
    updateListInner: cards,
    folderNav: folderNav,
  );
}

Future<account.AccountService> _warmService({
  required _InMemorySessionStore store,
  required Future<http.Response> Function(http.Request request) handler,
  String userAgent = account.accountDefaultUserAgent,
}) async {
  await store.writeCookie(_origin, 'sid=secret_session_46');
  return account.AccountService(
    store: store,
    userAgent: userAgent,
    client: MockClient(handler),
  );
}

Future<({account.AccountService service, List<http.Request> requests})>
    _warmShelfService(String shelfHtml) async {
  final store = _InMemorySessionStore();
  final requests = <http.Request>[];
  var warmed = false;
  final service = await _warmService(
    store: store,
    handler: (request) async {
      requests.add(request);
      expect(request.method, 'GET');
      expect(request.followRedirects, isFalse);
      expect(request.headers['Cookie'], 'sid=secret_session_46');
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
          return _html(_warmShelfHtml);
        }
      }
      if (request.url.path == '/users-users_fav.html') {
        return _html(shelfHtml);
      }
      return _html('not found', statusCode: 404);
    },
  );
  await service.favoritesPartitions(host: _origin);
  warmed = true;
  requests.clear();
  return (service: service, requests: requests);
}

Future<void> _expectRejectedShelf({
  required String name,
  required String shelfHtml,
}) async {
  final scenario = await _warmShelfService(shelfHtml);
  await expectLater(
    scenario.service.favoriteList(
      host: _origin,
      partitionId: 0,
      page: 1,
    ),
    throwsA(isA<account.AccountUnrecognizedFavoritesListException>()),
    reason: 'Must fail closed for: $name',
  );
  expect(
    scenario.requests.length,
    2,
    reason: 'Expected one mobile GET and one desktop retry for: $name',
  );
  expect(
    scenario.requests[0].headers['User-Agent'],
    account.accountDefaultUserAgent,
    reason: name,
  );
  expect(
    scenario.requests[1].headers['User-Agent'],
    account.accountDesktopUserAgent,
    reason: name,
  );
  expect(
    scenario.requests.every(
      (request) => request.url.path == '/users-users_fav.html',
    ),
    isTrue,
    reason: name,
  );
}

void main() {
  const gridCard = '''
    <div class="wn-fav-card">
      <div><a class="wn-fav-cover" href="/photos-index-aid-401.html">
        <div><img data-src="/images/401.jpg"></div>
      </a></div>
      <div class="wn-fav-info">
        <a class="wn-fav-title" href="photos-index-aid-401.html">Grid work</a>
        <a class="wn-fav-tag" href="/albums-index-tag-demo.html">Tag</a>
      </div>
    </div>''';
  const grid = '''
    <div id="wn-fav" class="mo-fav">
      <div id="wn-fav-grid" class="wn-fav-grid">$gridCard</div>
      <div class="wn-fav-grid"></div>
      <div class="block-pagination"><div class="page">
        <a href="/users-users_fav-page-2.html">2</a>
      </div></div>
      <button id="wn-fav-del-btn">Delete</button>
    </div>''';
  test('mobile wn-fav grid reads cards without inventing deletion IDs', () async {
    final fixture = await _warmShelfService(grid + ' ' * 88000);
    final result = await fixture.service.favoriteList(
      host: _origin,
      partitionId: 0,
      page: 1,
    );
    expect(fixture.requests, hasLength(1));
    expect(result.maxPage, 2);
    final work = result.comics.single;
    expect(work.id, 401);
    expect(work.title, 'Grid work');
    expect(work.cover, '$_origin/images/401.jpg');
    expect(work.favouriteId, 0);
    expect(work.favouriteRecordId, 0);
  });

  test('mobile grid rejects conflicting, foreign and unrelated cards', () async {
    for (final invalid in [
      grid.replaceFirst('401.html', '402.html'),
      grid.replaceFirst('/photos-', 'https://other.example/photos-'),
      grid.replaceFirst('id="wn-fav-grid"', 'id="suggestions"'),
      grid.replaceFirst('wn-fav-card', 'wn-fav-card promo'),
      grid.replaceFirst('class="wn-fav-card"', 'class="wn-fav-card" data-aid="402"'),
    ]) {
      final fixture = await _warmShelfService(invalid);
      await expectLater(
        fixture.service.favoriteList(host: _origin, partitionId: 0, page: 1),
        throwsA(isA<account.AccountUnrecognizedFavoritesListException>()),
      );
    }
  });

  const actions = '''
    <div class="wn-fav-acts">
      <a href="/photos-index-aid-401.html">立即阅读</a>
      <a href="javascript:void(0)" onclick="return confirmRemove('users-fav_del-id-9201.html')">删除</a>
    </div>''';
  const fullGrid = '''
    <div id="wn-fav" class="mo-fav">
      <div class="mo-fav-bar"><a href="/users-users_fav-c-10.html">1</a></div>
      <div id="wn-fav-grid" class="wn-fav-grid">
        <div class="wn-fav-card" data-aid="401">
          <label title="选择"><input value="401"><img src="/icon.png"></label>
          <div class="wn-fav-cwrap">
            <a class="wn-fav-cover" href="/photos-index-aid-401.html">
              <div class="sr_cwrap"><img src="//cdn.example/401.jpg" alt="" loading="lazy"></div>
            </a>
            $actions
          </div>
          <div class="wn-fav-info">
            <a class="wn-fav-title" href="/photos-index-aid-401.html" title="合成作品 完整标题">合成作品…</a>
            <div class="wn-fav-pills"><a class="wn-fav-cat" href="/users-users_fav-c-10.html">1</a></div>
            <div class="wn-fav-foot"><span title="日期">今天</span></div>
          </div>
        </div>
      </div>
      <div class="block-pagination"><div class="page">
        <a href="/users-users_fav-c-10-page-2.html">2</a>
      </div></div>
    </div>''';

  test('grid action links cannot name folders or extend pagination', () async {
    final page = fullGrid
        .replaceFirst('<a href="/users-users_fav-c-10.html">1</a>', '')
        .replaceFirst(actions, '''
          <div class="wn-fav-acts">
            <a href="/users-users_fav-c-10.html">查看分类</a>
            <a href="/users-users_fav-c-10-page-99.html">返回列表</a>
            <select name="favc_id"><option selected value="11">移至分类</option></select>
          </div>''');
    final service = await _warmService(
      store: _InMemorySessionStore(),
      handler: (request) async {
        expect(request.method, 'GET');
        if (request.url.path == '/users-login.html') return _html(_userCenterHtml);
        return _html(page);
      },
    );
    final folders = await service.favoritesPartitions(host: _origin);
    expect(folders.partitionList.map((f) => f.name), ['1']);
    final result = await service.favoriteList(
      host: _origin,
      partitionId: 10,
      page: 1,
      verifySelectedFolder: true,
    );
    expect(result.maxPage, 2);
  });

  test('grid folder and pagination preserve title, artwork and record identity', () async {
    final service = await _warmService(
      store: _InMemorySessionStore(),
      handler: (request) async {
        expect(request.method, 'GET');
        switch (request.url.path) {
          case '/users-login.html':
            return _html(_userCenterHtml);
          case '/users-users_fav.html':
          case '/users-users_fav-c-10.html':
            return _html(fullGrid + ' ' * 88000);
          case '/users-users_fav-c-10-page-2.html':
            return _html(fullGrid.replaceAll('401', '402').replaceAll('9201', '9202'));
          default:
            fail('Unexpected route');
        }
      },
    );
    final folders = await service.favoritesPartitions(host: _origin);
    expect(folders.partitionList.single.id, 10);
    expect(folders.partitionList.single.name, '1');
    final reader = service.favoritePageReader(host: _origin, partitionId: 10);
    for (final page in [1, 2]) {
      final result = await reader(page);
      expect(result.maxPage, 2);
      final work = result.comics.single;
      expect(work.title, '合成作品 完整标题');
      expect(work.id, 400 + page);
      expect(work.cover, 'https://cdn.example/${400 + page}.jpg');
      expect(work.favouriteId, 0);
      expect(work.favouriteRecordId, 9200 + page);
    }
  });

  test('grid ignores unsafe deletion bindings and never uses action labels', () async {
    for (final invalid in [
      actions.replaceFirst('users-fav_del', 'https://other.example/users-fav_del'),
      actions.replaceFirst('401.html', '402.html'),
      actions + actions.replaceFirst('9201', '9202'),
      actions.replaceFirst('9201', '0'),
    ]) {
      final fixture = await _warmShelfService(fullGrid
          .replaceFirst(actions, invalid)
          .replaceFirst(' title="合成作品 完整标题"', ''));
      final result = await fixture.service.favoriteList(
        host: _origin, partitionId: 0, page: 1,
      );
      expect(result.comics.single.title, '合成作品…');
      expect(result.comics.single.favouriteRecordId, 0);
      expect(result.comics.single.favouriteId, 0);
    }
  });

  tearDown(() {
    account.resetAccountServiceForTest();
  });

  group('Mobile UpdateList shelf +46', () {
    test(
        'favoriteList returns 20 unique cards from three same-work links and ignores bare JS fav_del numbers',
        () async {
      final scenario = await _warmShelfService(
        _updateListShelfPage(startId: 4601, count: 20),
      );

      final result = await scenario.service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 1,
      );

      final ids = result.comics.map((comic) => comic.id).toList();
      expect(result.comics.length, 20);
      expect(ids.toSet().length, 20);
      expect(ids, equals(List<int>.generate(20, (index) => 4601 + index)));
      for (final comic in result.comics) {
        expect(comic.title, 'Shelf Work ${comic.id}');
        expect(comic.cover, isNotEmpty);
        expect(comic.cover, contains('${comic.id}'));
        expect(comic.favouriteId, 0);
      }
      expect(result.currentPage, 1);
      expect(result.maxPage, 1);

      expect(scenario.requests.length, 1);
      expect(
        scenario.requests.single.url.toString(),
        '$_origin/users-users_fav.html',
      );
      expect(
        scenario.requests.single.headers['User-Agent'],
        account.accountDefaultUserAgent,
      );
      expect(
        scenario.requests.where(
          (request) =>
              request.headers['User-Agent'] == account.accountDesktopUserAgent,
        ),
        isEmpty,
      );
    });

    test(
        'favoriteFolderReadback parses a confirmed folder UpdateList with 20 unique items on mobile only',
        () async {
      final store = _InMemorySessionStore();
      final requests = <http.Request>[];
      final service = await _warmService(
        store: store,
        handler: (request) async {
          requests.add(request);
          expect(request.method, 'GET');
          expect(request.followRedirects, isFalse);
          expect(request.headers['Cookie'], 'sid=secret_session_46');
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
            return _html(_folderBaseHtml);
          }
          if (request.url.path == '/users-users_fav-c-10.html') {
            return _html(
              _updateListShelfPage(
                startId: 4701,
                count: 20,
                folderNav: _folderNav10,
              ),
            );
          }
          return _html('not found', statusCode: 404);
        },
      );

      final folders = await service.favoritesPartitions(host: _origin);
      expect(folders.partitionList.map((folder) => folder.id), contains(10));
      requests.clear();

      account.configureAccountServiceForTest(service);
      final readback = await account.favoriteFolderReadback(
        host: _origin,
        partitionId: 10,
        page: 1,
      );

      final ids = readback.comics.map((comic) => comic.id).toList();
      expect(readback.comics.length, 20);
      expect(ids.toSet().length, 20);
      expect(ids, equals(List<int>.generate(20, (index) => 4701 + index)));
      for (final comic in readback.comics) {
        expect(comic.title, 'Shelf Work ${comic.id}');
        expect(comic.cover, isNotEmpty);
        expect(comic.cover, contains('${comic.id}'));
        expect(comic.favouriteId, 0);
      }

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

    test('favoriteFolderReadback rejects a cross-origin folder UpdateList without fallback',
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
            return _html(_folderBaseHtml);
          }
          if (request.url.path == '/users-users_fav-c-10.html') {
            return _html(
              _shelfDocument(
                updateListInner: _itemBoxFor(
                  4799,
                  linkPrefix: 'https://evil.example/',
                ),
                folderNav: _folderNav10,
              ),
            );
          }
          return _html('not found', statusCode: 404);
        },
      );

      final folders = await service.favoritesPartitions(host: _origin);
      expect(folders.partitionList.map((folder) => folder.id), contains(10));
      requests.clear();

      account.configureAccountServiceForTest(service);
      await expectLater(
        account.favoriteFolderReadback(
          host: _origin,
          partitionId: 10,
          page: 1,
        ),
        throwsA(isA<account.AccountUnrecognizedFavoritesListException>()),
      );
      expect(
        requests.map((request) => request.url.path).toList(),
        equals(<String>[
          '/users-users_fav.html',
          '/users-users_fav-c-10.html',
        ]),
      );
      expect(
        requests.where(
          (request) =>
              request.headers['User-Agent'] == account.accountDesktopUserAgent,
        ),
        isEmpty,
      );
    });

    test('keeps same-origin cards and rejects cross-origin-only UpdateList cards',
        () async {
      await _expectRejectedShelf(
        name: 'cross-origin-only UpdateList cards',
        shelfHtml: _shelfDocument(
          updateListInner: _itemBoxFor(
            7101,
            linkPrefix: 'https://evil.example/',
          ),
        ),
      );

      final mixedHtml = _shelfDocument(
        updateListInner: <String>[
          _itemBoxFor(7199, linkPrefix: 'https://evil.example/'),
          _itemBoxFor(7102),
          _itemBoxFor(7103),
        ].join('\n'),
      );
      final scenario = await _warmShelfService(mixedHtml);
      final result = await scenario.service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 1,
      );
      expect(
        result.comics.map((comic) => comic.id).toList(),
        equals(<int>[7102, 7103]),
      );
      expect(result.comics.every((comic) => comic.favouriteId == 0), isTrue);
      expect(scenario.requests.length, 1);
      expect(
        scenario.requests.single.headers['User-Agent'],
        account.accountDefaultUserAgent,
      );
    });

    test('rejects unrelated UpdateList structures and bare/missing shelf markup',
        () async {
      final cases = <({String name, String html})>[
        (
          name: 'unrelated UpdateList itemBox with unrelated inner structure',
          html: _shelfDocument(
            updateListInner: '''
<div class="itemBox">
  <div class="misc"><a href="photos-index-aid-7201.html">Unrelated 7201</a></div>
</div>
''',
          ),
        ),
        (
          name: 'unrelated UpdateList rows without itemBox',
          html: _shelfDocument(
            updateListInner: '''
<div class="unrelatedRow"><a href="photos-index-aid-7202.html">Row 7202</a></div>
''',
          ),
        ),
        (
          name: 'missing list structure',
          html: _shelfDocument(),
        ),
        (
          name: 'empty UpdateList container',
          html: _shelfDocument(updateListInner: ''),
        ),
        (
          name: 'empty itemBox',
          html: _shelfDocument(updateListInner: '<div class="itemBox"></div>'),
        ),
        (
          name: 'itemBox with only a loose work link',
          html: _shelfDocument(
            updateListInner: '''
<div class="itemBox">
  <a href="photos-index-aid-7301.html">Loose 7301</a>
</div>
''',
          ),
        ),
      ];

      for (final item in cases) {
        await _expectRejectedShelf(name: item.name, shelfHtml: item.html);
      }
    });

    test(
        'excludes UpdateList cards whose generic fav_del control has zero, nonnumeric, or comment-only arguments',
        () async {
      final cases = <({String name, String control})>[
        (
          name: 'zero generic fav_del argument',
          control:
              '<a href="javascript: void(0)" onclick="fav_del(0);">删除</a>',
        ),
        (
          name: 'nonnumeric generic fav_del argument',
          control:
              """<a href="javascript: void(0)" onclick="fav_del('abc');">删除</a>""",
        ),
        (
          name: 'inert comment-only fav_del handler',
          control:
              '<a href="javascript: void(0)" onclick="/* fav_del */">删除</a>',
        ),
      ];

      for (final item in cases) {
        await _expectRejectedShelf(
          name: item.name,
          shelfHtml: _shelfDocument(
            updateListInner: _itemBoxFor(7401, deleteControl: item.control),
          ),
        );
      }
    });

    test('ignores recommendation, ad, navigation, related, and loose comic links',
        () async {
      final html = _shelfDocument(
        updateListInner: <String>[
          _itemBoxFor(7601),
          _itemBoxFor(7602),
        ].join('\n'),
        extraBefore: '''
    <div class="recommend"><a href="photos-index-aid-7691.html">Rec 7691</a></div>
    <div class="ad"><a href="photos-index-aid-7692.html">Ad 7692</a></div>
    <div class="related"><a href="photos-index-aid-7693.html">Related 7693</a></div>
''',
        extraAfter: '''
    <nav><a href="photos-index-aid-7694.html">Nav 7694</a></nav>
    <aside><a href="photos-index-aid-7695.html">Aside 7695</a></aside>
    <a href="photos-index-aid-7696.html">Loose 7696</a>
''',
      );
      final scenario = await _warmShelfService(html);
      final result = await scenario.service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 1,
      );
      expect(
        result.comics.map((comic) => comic.id).toList(),
        equals(<int>[7601, 7602]),
      );
      expect(result.comics.every((comic) => comic.favouriteId == 0), isTrue);
      expect(scenario.requests.length, 1);
      expect(
        scenario.requests.single.headers['User-Agent'],
        account.accountDefaultUserAgent,
      );
    });

    test('excludes UpdateList cards whose links disagree on the comic id',
        () async {
      final conflictingCard = _itemBoxFor(
        7502,
        subnameId: 7503,
        textLinkId: 7504,
        title: 'Conflicting Work',
      );
      final html = _shelfDocument(
        updateListInner: <String>[
          _itemBoxFor(7501),
          conflictingCard,
          _itemBoxFor(7505),
        ].join('\n'),
      );
      final scenario = await _warmShelfService(html);
      final result = await scenario.service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 1,
      );
      expect(
        result.comics.map((comic) => comic.id).toList(),
        equals(<int>[7501, 7505]),
      );
      expect(result.comics.every((comic) => comic.favouriteId == 0), isTrue);
      expect(scenario.requests.length, 1);
      expect(
        scenario.requests.single.headers['User-Agent'],
        account.accountDefaultUserAgent,
      );
    });

    test('returns only true UpdateList cards when side cards use the same markup',
        () async {
      final html = _shelfDocument(
        updateListInner: <String>[
          _itemBoxFor(7801),
          _itemBoxFor(7802),
        ].join('\n'),
        extraBefore: '''
    <div class="side">
${_itemBoxFor(7811)}
${_itemBoxFor(7812)}
    </div>
''',
        extraAfter: _itemBoxFor(7813),
      );
      final scenario = await _warmShelfService(html);
      final result = await scenario.service.favoriteList(
        host: _origin,
        partitionId: 0,
        page: 1,
      );
      expect(
        result.comics.map((comic) => comic.id).toList(),
        equals(<int>[7801, 7802]),
      );
      expect(result.comics.every((comic) => comic.favouriteId == 0), isTrue);
      expect(scenario.requests.length, 1);
      expect(
        scenario.requests.single.headers['User-Agent'],
        account.accountDefaultUserAgent,
      );
    });
  });
}
