// Offline focused tests for multi-line mirror session reuse and same-origin
// cookie isolation using synthetic fixtures only. No real cookies, credentials,
// network traffic, or device access.
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io' show HttpClient, HttpOverrides, SecurityContext, SocketException;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;

const String _mirrorA = 'https://mirror-a.example';
const String _mirrorB = 'https://mirror-b.example';
const String _sameSyntheticCookie = 'sid=synthetic_fixture_same_cookie';

const String _syntheticUserCenterHtml = '''
<!doctype html>
<html>
<body>
  <div class="user_name">SyntheticTester</div>
  <a href="/users-users_fav.html">我的收藏</a>
  <a href="/users-logout.html">退出</a>
</body>
</html>
''';

class _RejectNetworkOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test must not access network');
  }
}

class _FakeSecureStorage extends FlutterSecureStorage {
  final Map<String, String> values = <String, String>{};

  _FakeSecureStorage() : super();

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    return values[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    values.remove(key);
  }
}

http.Response _utf8Response(
  String body,
  int statusCode, {
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: headers,
  );
}

void main() {
  HttpOverrides? previousOverrides;

  setUpAll(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetworkOverrides();
  });

  tearDownAll(() {
    HttpOverrides.global = previousOverrides;
  });

  tearDown(() {
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
  });

  group('Multi-line session reuse & same-cookie origin isolation', () {
    test('SecureSessionStore rejects same cookie payload copied across origin keys',
        () async {
      final storage = _FakeSecureStorage();
      final store = account.SecureSessionStore(storage: storage);

      await store.writeCookie(_mirrorA, _sameSyntheticCookie);
      final keyA = account.SecureSessionStore.storageKeyForOrigin(_mirrorA);
      final keyB = account.SecureSessionStore.storageKeyForOrigin(_mirrorB);
      expect(keyA, isNot(equals(keyB)));
      expect(await store.readCookie(_mirrorA), _sameSyntheticCookie);
      expect(await store.readCookie(_mirrorB), isNull);

      // Copy mirror A's raw stored JSON (with embedded origin=mirrorA) into B's key.
      storage.values[keyB] = storage.values[keyA]!;
      expect(await store.readCookie(_mirrorB), isNull);

      // Even with a freshly written matching origin entry, B is isolated from A.
      storage.values[keyB] = jsonEncode(<String, String>{
        'origin': _mirrorB,
        'cookie': _sameSyntheticCookie,
      });
      expect(await store.readCookie(_mirrorB), _sameSyntheticCookie);
      await store.deleteCookie(_mirrorA);
      expect(await store.readCookie(_mirrorA), isNull);
      expect(await store.readCookie(_mirrorB), _sameSyntheticCookie);
    });

    test('reuses logged-in mirror, requires first login on never-used mirror',
        () async {
      final storage = _FakeSecureStorage();
      final store = account.SecureSessionStore(storage: storage);
      await store.writeCookie(_mirrorA, _sameSyntheticCookie);

      final requestedHosts = <String>[];
      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          requestedHosts.add(request.url.host);
          if (request.url.host == 'mirror-a.example' &&
              request.headers['Cookie'] == _sameSyntheticCookie) {
            return _utf8Response(_syntheticUserCenterHtml, 200);
          }
          return _utf8Response('unexpected', 500);
        }),
      );
      account.configureAccountServiceForTest(service);
      login_state.resetLoginStateForTest();

      // 1. Logged-in mirror A verifies and succeeds automatically.
      host_config.host = _mirrorA;
      await login_state.initLogin();
      expect(login_state.loginState, login_state.LoginState.success);
      expect(login_state.lastLoginFailureStage, isNull);
      expect(requestedHosts, equals(<String>['mirror-a.example']));

      // 2. Switching to never-used mirror B makes zero HTTP requests and requires login.
      requestedHosts.clear();
      host_config.host = _mirrorB;
      host_config.hostEvent.broadcast();
      await login_state.activeLoginCheckFuture;
      expect(login_state.loginState, login_state.LoginState.noLogin);
      expect(
        login_state.lastLoginFailureStage,
        account.AccountFailureStage.cookieReadEmpty,
      );
      expect(login_state.loginUserInfo, isNull);
      expect(requestedHosts, isEmpty);

      // 3. Switching back to mirror A reuses A's saved session automatically.
      host_config.host = _mirrorA;
      host_config.hostEvent.broadcast();
      await login_state.activeLoginCheckFuture;
      expect(login_state.loginState, login_state.LoginState.success);
      expect(login_state.loginUserInfo?.nicename, 'SyntheticTester');
      expect(requestedHosts, equals(<String>['mirror-a.example']));
    });

    test('blocks redirect from A to B without forwarding same synthetic cookie',
        () async {
      final storage = _FakeSecureStorage();
      final store = account.SecureSessionStore(storage: storage);
      // Both origins independently hold the exact same synthetic cookie value.
      await store.writeCookie(_mirrorA, _sameSyntheticCookie);
      await store.writeCookie(_mirrorB, _sameSyntheticCookie);

      final requestedHosts = <String>[];
      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          requestedHosts.add(request.url.host);
          if (request.url.host == 'mirror-a.example') {
            return _utf8Response(
              '',
              302,
              headers: const <String, String>{
                'location': '$_mirrorB/users.html',
              },
            );
          }
          return _utf8Response(_syntheticUserCenterHtml, 200);
        }),
      );

      await expectLater(
        service.loginUser(host: _mirrorA),
        throwsA(
          isA<account.AccountException>()
              .having((e) => e.kind, 'kind', account.AccountErrorKind.crossOriginBlocked)
              .having(
                (e) => e.stage,
                'stage',
                account.AccountFailureStage.crossOriginBlocked,
              ),
        ),
      );
      expect(requestedHosts, equals(<String>['mirror-a.example']));
      expect(requestedHosts, isNot(contains('mirror-b.example')));
    });

    test('logout on A keeps B session intact when both use same synthetic cookie',
        () async {
      final storage = _FakeSecureStorage();
      final store = account.SecureSessionStore(storage: storage);
      await store.writeCookie(_mirrorA, _sameSyntheticCookie);
      await store.writeCookie(_mirrorB, _sameSyntheticCookie);

      final requestedHosts = <String>[];
      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          requestedHosts.add(request.url.host);
          expect(request.headers['Cookie'], _sameSyntheticCookie);
          return _utf8Response(_syntheticUserCenterHtml, 200);
        }),
      );
      account.configureAccountServiceForTest(service);
      login_state.resetLoginStateForTest();

      host_config.host = _mirrorA;
      await login_state.initLogin();
      expect(login_state.loginState, login_state.LoginState.success);

      await login_state.logout();
      expect(login_state.loginState, login_state.LoginState.noLogin);
      expect(await service.hasSession(host: _mirrorA), isFalse);
      expect(await service.hasSession(host: _mirrorB), isTrue);

      // Switching to mirror B automatically reuses mirror B's independent session.
      requestedHosts.clear();
      host_config.host = _mirrorB;
      host_config.hostEvent.broadcast();
      await login_state.activeLoginCheckFuture;
      expect(login_state.loginState, login_state.LoginState.success);
      expect(requestedHosts, equals(<String>['mirror-b.example']));
    });
  });
}
