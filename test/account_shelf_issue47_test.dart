// Offline synthetic regressions for +47 favorites-list diagnostic issue codes.
// No live network, real account data, credentials, or device interaction.
import 'dart:convert' show utf8;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;

const String _origin = 'https://mirror-a.example';
const String _cookie = 'sid=secret_session_target47';
const String _syntheticTitle = 'PrivateSyntheticTitle47';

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

String _folderPageHtml(String updateListInner) {
  return '''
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
}

const String _desktopUnrecognizedHtml = '''
<!doctype html>
<html><body>
$_authChrome
    <div class="desktop-shell">Synthetic desktop shell 47</div>
</body></html>
''';

String _card({required String deleteControl, bool includeTxt = true}) {
  const int comicId = 4801;
  final txt = includeTxt
      ? '''
  <div class="itemTxt">
    <div class="title">
      <p class="subname"><a href="photos-index-aid-$comicId.html">$_syntheticTitle</a></p>
    </div>
    <a href="photos-index-aid-$comicId.html">阅读 $comicId</a>
    $deleteControl
  </div>'''
      : '';
  return '''
<div class="itemBox">
  <div class="itemImg">
    <a href="photos-index-aid-$comicId.html"><img src="/images/$comicId.jpg" alt="Cover $comicId" /></a>
  </div>
$txt
</div>
''';
}

Future<List<http.Request>> _warmFolderReadback({
  required String folderInner,
}) async {
  final requests = <http.Request>[];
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
        return _html(_rootFavoritesHtml);
      }
      if (request.url.path == '/users-users_fav-c-10.html') {
        if (request.headers['User-Agent'] ==
            account.accountDesktopUserAgent) {
          return _html(_desktopUnrecognizedHtml);
        }
        return _html(_folderPageHtml(folderInner));
      }
      return _html('not found', statusCode: 404);
    }),
  );
  final folders = await service.favoritesPartitions(host: _origin);
  expect(folders.partitionList.map((folder) => folder.id), contains(10));
  requests.clear();
  account.configureAccountServiceForTest(service);
  return requests;
}

void _expectNoRawDetails(
  String? issueCode,
  account.AccountUnrecognizedFavoritesListException error,
  String reason,
) {
  for (final raw in const <String>[_syntheticTitle, _cookie]) {
    expect(issueCode, isNot(contains(raw)), reason: reason);
    expect(error.message, isNot(contains(raw)), reason: reason);
    expect(error.toString(), isNot(contains(raw)), reason: reason);
  }
}

void main() {
  tearDown(() {
    account.resetAccountServiceForTest();
  });

  test(
      'favoriteListIssueCode maps only typed favorites errors and reflects no raw text',
      () {
    const String sensitive = 'F12 synthetic_secret_cookie $_syntheticTitle';

    expect(account.favoriteListIssueCode(null), isNull);
    expect(account.favoriteListIssueCode('F12'), isNull);
    expect(account.favoriteListIssueCode(sensitive), isNull);
    expect(
      account.favoriteListIssueCode(
        account.AccountException.noLogin('NO_LOGIN: $sensitive'),
      ),
      isNull,
    );
    expect(
      account.favoriteListIssueCode(
        account.AccountException.invalidResponse('F12'),
      ),
      isNull,
    );
    expect(
      account.favoriteListIssueCode(
        account.AccountException.invalidResponse(sensitive),
      ),
      isNull,
    );
    expect(
      account.favoriteListIssueCode(
        account.AccountException.invalidResponse(
          sensitive,
          stage: account.AccountFailureStage.challengeOrBlocked,
        ),
      ),
      isNull,
    );
    expect(
      account.favoriteListIssueCode(
        account.AccountException.network(
          sensitive,
          stage: account.AccountFailureStage.challengeOrBlocked,
        ),
      ),
      isNull,
    );
    expect(
      account.favoriteListIssueCode(const account.AccountStorageException()),
      isNull,
    );
    expect(
      account.favoriteListIssueCode(
        const account.AccountSessionChangedException(),
      ),
      isNull,
    );

    final unconfirmed = account.AccountException.invalidResponse(
      sensitive,
      stage: account.AccountFailureStage.siteSessionUnconfirmed,
    );
    final code = account.favoriteListIssueCode(unconfirmed);
    expect(code, equals('F01'));
    expect(code, isNot(contains('F12')));
    expect(code, isNot(contains('secret')));
  });

  test(
      'favoriteFolderReadback reports typed mobile rejection codes without desktop retry or raw details',
      () async {
    final innerByCode = <String, String>{
      'F11': _card(deleteControl: ''),
      'F12': _card(
        deleteControl:
            '<button type="button" class="shelf-del" '
            "onclick=\"javascript: fav_del('/users-fav_del-aid-0.html');\">"
            '删除</button>',
      ),
      'F13': _card(
        deleteControl:
            '<button type="button" class="shelf-del" '
            'onclick="javascript: fav_del(someHandler);">删除</button>',
      ),
      'F14': _card(deleteControl: '', includeTxt: false),
    };
    final innerByName = <String, String>{
      'mobile delete link with non-aid record target': _card(
        deleteControl: '<a href="/users-fav_del-id-0.html">删除</a>',
      ),
      'mobile delete inert return handler unsupported': _card(
        deleteControl:
            '<button type="button" class="shelf-del" '
            "onclick=\"return; fav_del('/users-fav_del-aid-0.html');\">"
            '删除</button>',
      ),
      'mobile delete typeof handler unsupported': _card(
        deleteControl:
            '<button type="button" class="shelf-del" '
            "onclick=\"typeof fav_del === 'function';\">"
            '删除</button>',
      ),
    };
    const cases = <({String name, String code})>[
      (name: 'mobile card without delete control', code: 'F11'),
      (name: 'mobile delete control with non-aid target', code: 'F12'),
      (name: 'mobile delete link with non-aid record target', code: 'F12'),
      (name: 'mobile delete onclick handler unsupported', code: 'F13'),
      (
        name: 'mobile delete inert return handler unsupported',
        code: 'F13',
      ),
      (name: 'mobile delete typeof handler unsupported', code: 'F13'),
      (name: 'mobile card layout rejected', code: 'F14'),
    ];

    for (final item in cases) {
      final requests = await _warmFolderReadback(
        folderInner: innerByName[item.name] ?? innerByCode[item.code]!,
      );

      account.AccountUnrecognizedFavoritesListException? caught;
      try {
        await account.favoriteFolderReadback(
          host: _origin,
          partitionId: 10,
          page: 1,
        );
      } on account.AccountUnrecognizedFavoritesListException catch (error) {
        caught = error;
      }
      expect(caught, isNotNull, reason: item.name);
      final error = caught!;
      final code = account.favoriteListIssueCode(error);
      expect(code, equals(item.code), reason: item.name);
      expect(error.message, equals('无法确认返回的是收藏夹列表'), reason: item.name);
      _expectNoRawDetails(code, error, item.name);

      expect(
        requests.map((request) => request.url.path).toList(),
        equals(<String>[
          '/users-users_fav.html',
          '/users-users_fav-c-10.html',
        ]),
        reason: item.name,
      );
      for (final request in requests) {
        expect(request.method, 'GET', reason: item.name);
        expect(request.followRedirects, isFalse, reason: item.name);
        expect(request.headers['Cookie'], _cookie, reason: item.name);
        expect(
          request.headers['User-Agent'],
          account.accountDefaultUserAgent,
          reason: item.name,
        );
      }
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

  test(
      'favoriteList combines mobile and desktop rejection codes with exactly one read-only fallback GET',
      () async {
    final requests = await _warmFolderReadback(
      folderInner: _card(deleteControl: ''),
    );

    account.AccountUnrecognizedFavoritesListException? caught;
    try {
      await account.favoriteList(host: _origin, partitionId: 10, page: 1);
    } on account.AccountUnrecognizedFavoritesListException catch (error) {
      caught = error;
    }
    expect(caught, isNotNull, reason: 'combined mobile/desktop rejection');
    final error = caught!;
    final code = account.favoriteListIssueCode(error);
    expect(code, equals('F11/D10'));
    expect(error.message, equals('无法确认返回的是收藏夹列表'));
    _expectNoRawDetails(code, error, 'combined mobile/desktop rejection');

    expect(
      requests.map((request) => request.url.path).toList(),
      equals(<String>[
        '/users-users_fav.html',
        '/users-users_fav-c-10.html',
        '/users-users_fav-c-10.html',
      ]),
    );
    expect(
      requests.map((request) => request.headers['User-Agent']).toList(),
      equals(<String>[
        account.accountDefaultUserAgent,
        account.accountDefaultUserAgent,
        account.accountDesktopUserAgent,
      ]),
    );
    for (final request in requests) {
      expect(request.method, 'GET');
      expect(request.followRedirects, isFalse);
      expect(request.headers['Cookie'], _cookie);
    }
  });
}
