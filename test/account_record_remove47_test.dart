// Offline synthetic regression tests for +47 mobile favourite-record removal.
// Only fake requests and pages are used; no live network, real account or device.
import 'dart:convert' show utf8;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;

const String _origin = 'https://mirror-record47.example';
const String _cookie = 'MPIC_AUTH=synth_record47';
const String _successBody =
    '<html><body><a href="/users-logout.html">退出登錄</a>刪除收藏成功</body></html>';

class _Store implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async =>
      entries[account.normalizeHttpsOrigin(origin)];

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

http.Response _resp(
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

class _FakeSite {
  _FakeSite(this.handler, {String? cookie = _cookie}) {
    if (cookie != null) {
      store.entries[_origin] = cookie;
    }
    final service = account.AccountService(
      store: store,
      client: MockClient((request) async {
        expect(request.url.origin, _origin);
        expect(request.followRedirects, isFalse);
        requests.add(request);
        calls.add('${request.method} ${request.url.path}');
        return handler(request);
      }),
    );
    account.configureAccountServiceForTest(service);
  }

  final Future<http.Response> Function(http.Request request) handler;
  final _Store store = _Store();
  final List<http.Request> requests = <http.Request>[];
  final List<String> calls = <String>[];
}

void main() {
  tearDown(() {
    account.resetAccountServiceForTest();
  });

  test(
    'removes a positive favourite record with one exact fav_del-id GET',
    () async {
      final site = _FakeSite((request) async => _resp(_successBody));
      final session = account.currentSessionToken(host: _origin);

      await account.deleteFavouriteRecord(
        host: _origin,
        favouriteRecordId: 8471,
        expectedSession: session,
      );

      expect(site.calls, equals(<String>['GET /users-fav_del-id-8471.html']));
      expect(site.requests, hasLength(1));
      final request = site.requests.single;
      expect(request.method, 'GET');
      expect(request.url.path, '/users-fav_del-id-8471.html');
      expect(request.url.query, isEmpty);
      expect(request.url.path, isNot(contains('-aid-')));
      expect(request.headers['Cookie'], _cookie);
    },
  );

  test(
    'zero/negative record ids and expired or missing session send no requests',
    () async {
      final site = _FakeSite((request) async => _resp(_successBody));

      for (final recordId in const <int>[0, -3]) {
        await expectLater(
          account.deleteFavouriteRecord(
            host: _origin,
            favouriteRecordId: recordId,
          ),
          throwsA(
            isA<account.AccountException>().having(
              (error) => error.kind,
              'kind',
              account.AccountErrorKind.invalidResponse,
            ),
          ),
          reason: 'record id $recordId must be rejected before I/O',
        );
      }

      final session = account.currentSessionToken(host: _origin);
      await account.clearSession(host: _origin);
      await expectLater(
        account.deleteFavouriteRecord(
          host: _origin,
          favouriteRecordId: 8501,
          expectedSession: session,
        ),
        throwsA(isA<account.AccountSessionChangedException>()),
      );
      await expectLater(
        account.deleteFavouriteRecord(host: _origin, favouriteRecordId: 8501),
        throwsA(
          isA<account.AccountException>().having(
            (error) => error.kind,
            'kind',
            account.AccountErrorKind.noLogin,
          ),
        ),
      );
      expect(site.requests, isEmpty);
    },
  );

  test(
    'ambiguous bodies, unsafe redirects, and failures stop after one GET',
    () async {
      final ambiguous = <({int recordId, String body})>[
        (
          recordId: 8611,
          body:
              '<html><body><a href="/users-logout.html">退出登錄</a>'
              '<form action="/users-fav_del-id-8613.html" method="post">'
              '<button type="submit">確認刪除</button></form>正在處理中</body></html>',
        ),
        (recordId: 8612, body: '{"state":"pending"}'),
      ];
      for (final item in ambiguous) {
        final site = _FakeSite((request) async => _resp(item.body));
        await expectLater(
          account.deleteFavouriteRecord(
            host: _origin,
            favouriteRecordId: item.recordId,
          ),
          throwsA(
            isA<account.AccountException>().having(
              (error) => error.kind,
              'kind',
              account.AccountErrorKind.invalidResponse,
            ),
          ),
          reason: 'ambiguous body for record ${item.recordId}',
        );
        expect(
          site.calls,
          equals(<String>['GET /users-fav_del-id-${item.recordId}.html']),
        );
        expect(site.requests.single.method, 'GET');
      }

      final redirects = <({String location, account.AccountErrorKind kind})>[
        (
          location: 'https://evil.example/users-fav_del-id-8621.html',
          kind: account.AccountErrorKind.crossOriginBlocked,
        ),
        (
          location:
              'http://mirror-record47.example/users-fav_del-id-8621.html',
          kind: account.AccountErrorKind.crossOriginBlocked,
        ),
        (
          location: '/users-fav_del-aid-8621.html',
          kind: account.AccountErrorKind.invalidResponse,
        ),
      ];
      for (final item in redirects) {
        final site = _FakeSite(
          (request) async => _resp(
            '',
            statusCode: 302,
            headers: <String, String>{'location': item.location},
          ),
        );
        await expectLater(
          account.deleteFavouriteRecord(
            host: _origin,
            favouriteRecordId: 8621,
          ),
          throwsA(
            isA<account.AccountException>().having(
              (error) => error.kind,
              'kind',
              item.kind,
            ),
          ),
          reason: 'redirect location ${item.location}',
        );
        expect(
          site.calls,
          equals(<String>['GET /users-fav_del-id-8621.html']),
        );
        expect(site.requests.single.method, 'GET');
      }

      final failures = <
        ({int recordId, http.Response response, account.AccountErrorKind kind})
      >[
        (
          recordId: 8631,
          response: _resp(
            '<html><body><a href="/users-logout.html">退出登錄</a>刪除收藏失敗'
            '<form action="/users-fav_del-id-8632.html" method="post">'
            '<button type="submit">重試</button></form></body></html>',
          ),
          kind: account.AccountErrorKind.invalidResponse,
        ),
        (
          recordId: 8641,
          response: _resp('not found', statusCode: 404),
          kind: account.AccountErrorKind.unsupportedRoute,
        ),
      ];
      for (final item in failures) {
        final site = _FakeSite((request) async => item.response);
        await expectLater(
          account.deleteFavouriteRecord(
            host: _origin,
            favouriteRecordId: item.recordId,
          ),
          throwsA(
            isA<account.AccountException>().having(
              (error) => error.kind,
              'kind',
              item.kind,
            ),
          ),
          reason: 'failure response for record ${item.recordId}',
        );
        expect(
          site.calls,
          equals(<String>['GET /users-fav_del-id-${item.recordId}.html']),
        );
        expect(site.requests.single.method, 'GET');
      }
    },
  );
}
