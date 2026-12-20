// Offline synthetic regressions for +47 mobile UpdateList record-id delete
// bindings. No live network, real account data, credentials, or device access.
import 'dart:convert' show utf8;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;

const String _origin = 'https://mirror-a.example';
const String _cookie = 'sid=secret_session_record47';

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
  return http.Response.bytes(utf8.encode(body), statusCode, headers: headers);
}

const String _userCenterHtml = '''
<!doctype html>
<html><body>
  <div class="user_name">AliceTester</div>
  <nav>
    <a href="/users-users_fav.html">我的收藏</a>
    <a href="/users-logout.html">退出</a>
  </nav>
</body></html>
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
<html><body>
$_authChrome
$_folderNavBase
</body></html>
''';

String _listPageHtml(String updateListInner) => '''
<!doctype html>
<html><body>
$_authChrome
$_folderNavBase
    <div class="UpdateList mt0">
      <div>
$updateListInner
      </div>
    </div>
</body></html>
''';

String _folderPageHtml(String updateListInner) => '''
<!doctype html>
<html><body>
$_authChrome
$_folderNav10
    <div class="UpdateList mt0">
      <div>
$updateListInner
      </div>
    </div>
</body></html>
''';

String _deleteAnchor(String onclick, {bool singleAttrQuote = false}) {
  if (singleAttrQuote) {
    return "<a href='javascript:void(0)' onclick='$onclick'>删除</a>";
  }
  return '<a href="javascript:void(0)" onclick="$onclick">删除</a>';
}

String _recordCard({
  required int workId,
  required String title,
  required String deleteAction,
  String extra = '',
}) {
  final href = '/photos-index-aid-$workId.html';
  return '''
<div class="itemBox">
  <div class="itemImg">
    <a href="$href"><img src="/images/$workId.jpg" alt="Cover $workId" /></a>
  </div>
  <div class="itemTxt">
    <div class="title">
      <p class="subname"><a href="$href">$title</a></p>
    </div>
    <a href="$href">阅读 $workId</a>
    $deleteAction
$extra  </div>
</div>
''';
}

Future<void> _warm({
  required List<http.Request> requests,
  required String rootHtml,
  required String folderHtml,
}) async {
  final store = _InMemorySessionStore();
  await store.writeCookie(_origin, _cookie);
  final service = account.AccountService(
    store: store,
    userAgent: account.accountDefaultUserAgent,
    client: MockClient((request) async {
      requests.add(request);
      expect(request.method, 'GET');
      expect(request.followRedirects, isFalse);
      expect(request.headers['Cookie'], _cookie);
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
        return _html(rootHtml);
      }
      if (request.url.path == '/users-users_fav-c-10.html') {
        return _html(folderHtml);
      }
      return _html('not found', statusCode: 404);
    }),
  );
  final folders = await service.favoritesPartitions(host: _origin);
  expect(folders.partitionList.map((folder) => folder.id), contains(10));
  requests.clear();
  account.configureAccountServiceForTest(service);
}

void _expectOnlyReadOnlyGets(
  List<http.Request> requests,
  List<String> expectedPaths, {
  required String reason,
}) {
  expect(
    requests.map((request) => request.url.path).toList(),
    equals(expectedPaths),
    reason: reason,
  );
  for (final request in requests) {
    expect(request.method, 'GET', reason: reason);
    expect(request.followRedirects, isFalse, reason: reason);
    expect(request.headers['Cookie'], _cookie, reason: reason);
    expect(request.url.query, isEmpty, reason: reason);
    expect(
      request.headers['User-Agent'],
      account.accountDefaultUserAgent,
      reason: reason,
    );
    expect(
      request.url.toString(),
      isNot(contains('fav_del')),
      reason: reason,
    );
  }
  expect(
    requests.where(
      (request) =>
          request.headers['User-Agent'] == account.accountDesktopUserAgent,
    ),
    isEmpty,
    reason: reason,
  );
}

void main() {
  tearDown(() {
    account.resetAccountServiceForTest();
  });

  test(
      'ordinary favoriteList read accepts a mobile record-id binding with zero legacy favouriteId',
      () async {
    const int workId = 4801;
    const int recordId = 9107;
    const String title = 'Record Shelf Work 4801';
    final requests = <http.Request>[];
    await _warm(
      requests: requests,
      rootHtml: _listPageHtml(
        _recordCard(
          workId: workId,
          title: title,
          deleteAction: _deleteAnchor(
            "return confirmRemove('users-fav_del-id-$recordId.html')",
          ),
        ),
      ),
      folderHtml: _folderPageHtml(''),
    );

    final result = await account.favoriteList(
      host: _origin,
      partitionId: 0,
      page: 1,
    );

    final comic = result.comics.single;
    expect(comic.id, workId);
    expect(comic.favouriteRecordId, recordId);
    expect(comic.favouriteId, 0);
    expect(comic.shelfTargetKey, 'r$recordId');
    expect(comic.title, title);
    expect(comic.cover, '$_origin/images/$workId.jpg');
    expect(result.currentPage, 1);
    expect(result.maxPage, 1);
    _expectOnlyReadOnlyGets(
      requests,
      const <String>['/users-users_fav.html'],
      reason: 'ordinary mobile record read',
    );
  });

  test(
      'selected-folder readback accepts a slash-prefixed double-quoted mobile record-id binding',
      () async {
    const int workId = 4802;
    const int recordId = 9211;
    const String title = 'Record Shelf Work 4802';
    final requests = <http.Request>[];
    await _warm(
      requests: requests,
      rootHtml: _rootFavoritesHtml,
      folderHtml: _folderPageHtml(
        _recordCard(
          workId: workId,
          title: title,
          deleteAction: _deleteAnchor(
            'return confirmRemove("/users-fav_del-id-$recordId.html")',
            singleAttrQuote: true,
          ),
        ),
      ),
    );

    final readback = await account.favoriteFolderReadback(
      host: _origin,
      partitionId: 10,
      page: 1,
    );

    final comic = readback.comics.single;
    expect(comic.id, workId);
    expect(comic.favouriteRecordId, recordId);
    expect(comic.favouriteId, 0);
    expect(comic.shelfTargetKey, 'r$recordId');
    expect(comic.title, title);
    expect(comic.cover, '$_origin/images/$workId.jpg');
    expect(readback.currentPage, 1);
    expect(readback.maxPage, 1);
    _expectOnlyReadOnlyGets(
      requests,
      const <String>[
        '/users-users_fav.html',
        '/users-users_fav-c-10.html',
      ],
      reason: 'selected-folder mobile record readback',
    );
  });

  test(
      'selected-folder readback rejects mixed legacy/record, conflicting, malformed, foreign, query, and inert-comment bindings',
      () async {
    final cases = <({String name, String cardHtml})>[
      (
        name: 'mixed legacy -aid- and record delete targets',
        cardHtml: _recordCard(
          workId: 4801,
          title: 'Mixed Record Layout',
          deleteAction: _deleteAnchor(
            "return confirmRemove('users-fav_del-id-9107.html')",
          ),
          extra: '    <a href="/users-fav_del-aid-9001.html">旧删除</a>\n',
        ),
      ),
      (
        name: 'conflicting record IDs in one card',
        cardHtml: _recordCard(
          workId: 4801,
          title: 'Conflicting Record Layout',
          deleteAction:
              '${_deleteAnchor("return confirmRemove('users-fav_del-id-9107.html')")}\n'
              '    ${_deleteAnchor("return confirmRemove('users-fav_del-id-9207.html')")}',
        ),
      ),
      (
        name: 'malformed zero record ID',
        cardHtml: _recordCard(
          workId: 4801,
          title: 'Zero Record Layout',
          deleteAction: _deleteAnchor(
            "return confirmRemove('users-fav_del-id-0.html')",
          ),
        ),
      ),
      (
        name: 'malformed non-numeric record ID',
        cardHtml: _recordCard(
          workId: 4801,
          title: 'NonNumeric Record Layout',
          deleteAction: _deleteAnchor(
            "return confirmRemove('users-fav_del-id-91a7.html')",
          ),
        ),
      ),
      (
        name: 'malformed unquoted record target',
        cardHtml: _recordCard(
          workId: 4801,
          title: 'Unquoted Record Layout',
          deleteAction: _deleteAnchor(
            'return confirmRemove(users-fav_del-id-9107.html)',
          ),
        ),
      ),
      (
        name: 'foreign record URL',
        cardHtml: _recordCard(
          workId: 4801,
          title: 'Foreign Record Layout',
          deleteAction: _deleteAnchor(
            "return confirmRemove('https://evil.example/users-fav_del-id-9107.html')",
          ),
        ),
      ),
      (
        name: 'same-origin record URL with query',
        cardHtml: _recordCard(
          workId: 4801,
          title: 'Query Record Layout',
          deleteAction: _deleteAnchor(
            "return confirmRemove('/users-fav_del-id-9107.html?aid=4801')",
          ),
        ),
      ),
      (
        name: 'inert line-comment record handler',
        cardHtml: _recordCard(
          workId: 4801,
          title: 'Line Comment Record Layout',
          deleteAction: _deleteAnchor(
            "return false; // confirmRemove('users-fav_del-id-9107.html')",
          ),
        ),
      ),
      (
        name: 'inert block-comment record handler',
        cardHtml: _recordCard(
          workId: 4801,
          title: 'Block Comment Record Layout',
          deleteAction: _deleteAnchor(
            "/* confirmRemove('users-fav_del-id-9107.html') */ return false;",
          ),
        ),
      ),
    ];

    for (final item in cases) {
      final requests = <http.Request>[];
      await _warm(
        requests: requests,
        rootHtml: _rootFavoritesHtml,
        folderHtml: _folderPageHtml(item.cardHtml),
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
      _expectOnlyReadOnlyGets(
        requests,
        const <String>[
          '/users-users_fav.html',
          '/users-users_fav-c-10.html',
        ],
        reason: item.name,
      );
    }
  });
}
