// Offline security regression tests for account scope switching,
// CloudSyncController scope isolation, Set-Cookie rotation persistence,
// and HTTP 403 challenge/permission classification.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cloud_sync/cloud_sync_buckets.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_controller.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_model.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_scheduler.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_store.dart';

import 'support/cloud_sync_fakes.dart';

const String _mirrorA = 'https://mirror-a.example';
const String _mirrorB = 'https://mirror-b.example';

class _ScopedMemorySessionStore implements account.AccountScopeSessionStore {
  final Map<String, String> cookies = <String, String>{};
  String? persistedScope;
  bool failWrites = false;
  int writeCount = 0;

  @override
  Future<String?> readCookie(String origin) async {
    return cookies[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    writeCount++;
    if (failWrites) {
      throw StateError('synthetic write failure');
    }
    cookies[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    cookies.remove(account.normalizeHttpsOrigin(origin));
  }

  @override
  Future<String?> readAccountScope() async => persistedScope;

  @override
  Future<void> writeAccountScope(String scopeHash) async {
    persistedScope = scopeHash;
  }

  @override
  Future<void> deleteAccountScope() async {
    persistedScope = null;
  }
}

class _AlwaysOnlineConnectivity implements CloudSyncConnectivity {
  @override
  bool get onWifi => true;

  @override
  bool get lowBattery => false;
}

class _RecordingSyncClient extends http.BaseClient {
  final List<String> requests = <String>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add('${request.method} ${request.url.path}');
    final payload = utf8.encode(
      jsonEncode(<String, Object?>{
        'token': 'unexpected-token',
        'sync_user_id': 'user-y',
        'nicename': 'AccountY',
      }),
    );
    return http.StreamedResponse(Stream<List<int>>.value(payload), 200);
  }
}

http.Response _htmlResponse(
  String html, {
  int status = 200,
  Map<String, String>? headers,
}) {
  return http.Response.bytes(
    utf8.encode(html),
    status,
    headers: <String, String>{
      'content-type': 'text/html; charset=utf-8',
      ...?headers,
    },
  );
}

String _userCenterHtml(String nicename) =>
    '''
<html><body>
<div class="user_name">$nicename</div>
<a href="/users-users_fav.html">我的收藏</a>
<a href="/users-logout.html">退出</a>
</body></html>''';

String _favPageHtml(String nicename) =>
    '''
<html><body>
<div class="user_name">$nicename</div>
<a href="/users-logout.html">退出</a>
<div class="fav_sidebar"><a href="/users-users_fav.html">全部</a></div>
<ul class="fav_list"></ul>
</body></html>''';

void main() {
  tearDown(() {
    account.removeSessionCheckpointInvalidator('security_regression_test');
    account.resetAccountServiceForTest();
  });

  group('P0: mirror account switch & CloudSync scope isolation', () {
    test(
      'loginUser notifies scoped invalidators when switching mirrors to another account and on NO_LOGIN',
      () async {
        final store = _ScopedMemorySessionStore();
        await store.writeCookie(_mirrorA, 'sid=acct_x');
        await store.writeCookie(_mirrorB, 'sid=acct_y');

        var expireMirrorB = false;
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            final host = request.url.host;
            if (request.url.path == '/users-login.html') {
              if (host == 'mirror-b.example' && expireMirrorB) {
                return _htmlResponse(
                  '<html><body><form action="/users-login.html">'
                  '<input name="login_name"><input type="password">'
                  '</form></body></html>',
                );
              }
              return _htmlResponse(
                '',
                status: 302,
                headers: const {'location': '/users.html'},
              );
            }
            if (request.url.path == '/users.html') {
              final name = host == 'mirror-a.example' ? 'AccountX' : 'AccountY';
              return _htmlResponse(_userCenterHtml(name));
            }
            return _htmlResponse('not found', status: 404);
          }),
        );

        final transitions = <(String?, String?)>[];
        account.addScopedSessionCheckpointInvalidator((prev, next) async {
          transitions.add((prev, next));
        }, key: 'security_regression_test');

        await service.loginUser(host: _mirrorA);
        final scopeX = service.activeAccountScope;
        expect(scopeX, isNotNull);
        expect(transitions, equals(<(String?, String?)>[(null, scopeX)]));

        // Re-verifying the same account should not fire a spurious transition.
        transitions.clear();
        await service.loginUser(host: _mirrorA);
        expect(transitions, isEmpty);

        // Switching mirror to another signed-in account must notify invalidators.
        await service.loginUser(host: _mirrorB);
        final scopeY = service.activeAccountScope;
        expect(scopeY, isNotNull);
        expect(scopeY, isNot(equals(scopeX)));
        expect(transitions, equals(<(String?, String?)>[(scopeX, scopeY)]));

        // NO_LOGIN clearing a persisted scope must also notify invalidators.
        transitions.clear();
        expireMirrorB = true;
        await expectLater(
          service.loginUser(host: _mirrorB),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.noLogin,
            ),
          ),
        );
        expect(service.activeAccountScope, isNull);
        expect(transitions, equals(<(String?, String?)>[(scopeY, null)]));
      },
    );

    test(
      'CloudSyncController._ensureSession aborts stale flush and resets state on scopeChanged without leaking old key or meta',
      () async {
        const scopeX =
            'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
        const scopeY =
            'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
        var currentScope = scopeX;
        var currentLogin = const CloudSyncLogin(
          loggedIn: true,
          nicename: 'AccountX',
          origin: _mirrorA,
          cookie: 'sid=acct_x',
          accountScope: scopeX,
        );

        final secrets = MemoryCloudSyncSecretStore();
        final metaByScope = <String, Map<String, String>>{
          scopeX: <String, String>{
            cloudSyncDeviceMetaKey: jsonEncode(<String, Object?>{
              'v': 1,
              'serverUrl': 'https://sync.example',
              'enabled': true,
              'recoveryConfirmed': true,
              'revs': <String, int>{'settings': 7},
              'digests': <String, String>{'settings': 'digest-x'},
            }),
          },
          scopeY: <String, String>{},
        };
        final local = _PerScopeLocalStore(
          scopeProvider: () => currentScope,
          metaByScope: metaByScope,
        );
        final keyX = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
        final wrappedX = Uint8List.fromList(List<int>.generate(16, (i) => i));
        await secrets.write(
          cloudSyncScopedSecretSuffix(
            cloudSyncDataKeyName,
            accountScope: scopeX,
          ),
          base64Encode(keyX),
        );
        await secrets.write(
          cloudSyncScopedSecretSuffix(
            cloudSyncWrappedKeyName,
            accountScope: scopeX,
          ),
          base64Encode(wrappedX),
        );

        final clock = ManualCloudSyncClock(
          DateTime.fromMillisecondsSinceEpoch(1760000000000),
        );
        final syncClient = _RecordingSyncClient();
        final controller = CloudSyncController(
          secrets: secrets,
          local: local,
          clock: clock,
          connectivity: _AlwaysOnlineConnectivity(),
          loginReader: () async => currentLogin,
          accountScopeProvider: () => currentScope,
          httpClient: syncClient,
          automatic: false,
        );

        await controller.load();
        expect(controller.enabled, isTrue);
        expect(controller.hasLocalKey, isTrue);
        expect(controller.nicename, 'AccountX');

        // Mark a bucket dirty and advance past debounce window.
        controller.noteLocalWrite(const <String>['settings']);
        clock.advance(const Duration(minutes: 2));

        // Simulate mirror switch to Account Y without prior invalidator callback.
        currentScope = scopeY;
        currentLogin = const CloudSyncLogin(
          loggedIn: true,
          nicename: 'AccountY',
          origin: _mirrorB,
          cookie: 'sid=acct_y',
          accountScope: scopeY,
        );

        await controller.flushAutomatic();

        // Must not call remote session/bucket APIs with Account X's key/state.
        expect(syncClient.requests, isEmpty);
        // Must not write Account X's metadata into Account Y's local store.
        expect(metaByScope[scopeY]![cloudSyncDeviceMetaKey], isNull);
        // Must have reset in-memory state and bootstrapped Account Y cleanly.
        expect(controller.nicename, 'AccountY');
        expect(controller.enabled, isFalse);
        expect(controller.hasLocalKey, isFalse);
        expect(controller.serverUrl, isEmpty);
      },
    );
  });

  group('P1: Set-Cookie rotation write-back to SessionStore', () {
    test(
      'persists rotated Set-Cookie across API calls and tolerates storage write failures',
      () async {
        final store = _ScopedMemorySessionStore();
        await store.writeCookie(_mirrorA, 'sid=v1; pref=1');
        final seenCookies = <String>[];

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            seenCookies.add(request.headers['Cookie'] ?? '');
            if (request.url.path == '/users-login.html') {
              return _htmlResponse(
                '',
                status: 302,
                headers: const {
                  'location': '/users.html',
                  'set-cookie': 'sid=v2; Path=/; HttpOnly',
                },
              );
            }
            if (request.url.path == '/users.html') {
              return _htmlResponse(_userCenterHtml('Tester'));
            }
            if (request.url.path == '/users-users_fav.html') {
              return _htmlResponse(
                _favPageHtml('Tester'),
                headers: const {'set-cookie': 'sid=v3; Path=/; HttpOnly'},
              );
            }
            return _htmlResponse('not found', status: 404);
          }),
        );

        await service.loginUser(host: _mirrorA);
        expect(await store.readCookie(_mirrorA), contains('sid=v2'));
        expect(await store.readCookie(_mirrorA), contains('pref=1'));

        // Subsequent API call reads rotated cookie v2 and rotates to v3.
        await service.favoritesPartitions(host: _mirrorA);
        expect(seenCookies.last, contains('sid=v2'));
        expect(await store.readCookie(_mirrorA), contains('sid=v3'));

        // Storage write failure during rotation must not fail valid response.
        store.failWrites = true;
        final service2 = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html') {
              return _htmlResponse(
                '',
                status: 302,
                headers: const {'location': '/users.html'},
              );
            }
            if (request.url.path == '/users.html') {
              return _htmlResponse(
                _userCenterHtml('Tester'),
                headers: const {'set-cookie': 'sid=v4; Path=/; HttpOnly'},
              );
            }
            return _htmlResponse('not found', status: 404);
          }),
        );
        final user = await service2.loginUser(host: _mirrorA);
        expect(user.nicename, 'Tester');
        expect(await store.readCookie(_mirrorA), contains('sid=v3'));
      },
    );

    test(
      'stale in-flight response with Set-Cookie never overwrites cleared or replaced session',
      () async {
        final store = _ScopedMemorySessionStore();
        await store.writeCookie(_mirrorA, 'sid=old');
        final favEntered = Completer<void>();
        final favRelease = Completer<void>();

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html') {
              return _htmlResponse(
                '',
                status: 302,
                headers: const {'location': '/users.html'},
              );
            }
            if (request.url.path == '/users.html') {
              return _htmlResponse(_userCenterHtml('User'));
            }
            if (request.url.path == '/users-users_fav.html') {
              if (!favEntered.isCompleted) {
                favEntered.complete();
              }
              await favRelease.future;
              return _htmlResponse(
                _favPageHtml('User'),
                headers: const {'set-cookie': 'sid=stale_rotated; Path=/'},
              );
            }
            return _htmlResponse('not found', status: 404);
          }),
        );

        await service.loginUser(host: _mirrorA);
        final inFlight = service.favoritesPartitions(host: _mirrorA);
        await favEntered.future;

        // Replace session while old request is still in flight.
        await service.setCookies(host: _mirrorA, cookie: 'sid=fresh_new');
        favRelease.complete();

        await expectLater(
          inFlight,
          throwsA(isA<account.AccountSessionChangedException>()),
        );
        expect(await store.readCookie(_mirrorA), equals('sid=fresh_new'));

        // Also verify clearSession cannot be resurrected by a stale request.
        final clearEntered = Completer<void>();
        final clearRelease = Completer<void>();
        final service2 = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html') {
              if (!clearEntered.isCompleted) {
                clearEntered.complete();
              }
              await clearRelease.future;
              return _htmlResponse(
                _userCenterHtml('User'),
                headers: const {'set-cookie': 'sid=ghost; Path=/'},
              );
            }
            return _htmlResponse('not found', status: 404);
          }),
        );
        final staleLogin = service2.loginUser(host: _mirrorA);
        await clearEntered.future;
        await service2.clearSession(host: _mirrorA);
        clearRelease.complete();
        await expectLater(
          staleLogin,
          throwsA(isA<account.AccountSessionChangedException>()),
        );
        expect(await store.readCookie(_mirrorA), isNull);
      },
    );
  });

  group('P1: HTTP 403 challenge priority & permission phrase tightening', () {
    test(
      '403 with challenge markers or bare generic permission phrase does not emit NO_LOGIN or clear scope',
      () async {
        final store = _ScopedMemorySessionStore();
        await store.writeCookie(_mirrorA, 'sid=valid');
        String? response403Body;

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (response403Body != null) {
              return _htmlResponse(response403Body, status: 403);
            }
            if (request.url.path == '/users-login.html') {
              return _htmlResponse(
                '',
                status: 302,
                headers: const {'location': '/users.html'},
              );
            }
            if (request.url.path == '/users.html') {
              return _htmlResponse(_userCenterHtml('ProtectedUser'));
            }
            return _htmlResponse('not found', status: 404);
          }),
        );

        await service.loginUser(host: _mirrorA);
        final initialScope = service.activeAccountScope;
        expect(initialScope, isNotNull);

        const nonNoLogin403Bodies = <String>[
          // WAF/Cloudflare challenge page that also mentions login/permission.
          '<html><title>Just a moment...</title><body>'
              '<div id="cf-challenge">请先登录 / 您没有权限</div></body></html>',
          // Bare Simplified Chinese permission denied without login cue.
          '<html><body><h1>403 Forbidden</h1><p>您没有权限访问此资源</p></body></html>',
          // Bare Traditional Chinese permission denied without login cue.
          '<html><body><h1>403 Forbidden</h1><p>您沒有權限存取此頁面</p></body></html>',
        ];

        for (final body in nonNoLogin403Bodies) {
          response403Body = body;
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
                    (e) => e.stage,
                    'stage',
                    account.AccountFailureStage.challengeOrBlocked,
                  ),
            ),
          );
          expect(service.activeAccountScope, equals(initialScope));
          expect(store.persistedScope, equals(initialScope));
        }

        // Genuine 403 login page with password form still emits NO_LOGIN.
        response403Body =
            '<html><body><form action="/users-login.html">'
            '<input name="login_name"><input type="password"></form></body></html>';
        await expectLater(
          service.loginUser(host: _mirrorA),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.noLogin,
            ),
          ),
        );
        expect(service.activeAccountScope, isNull);
        expect(store.persistedScope, isNull);

        // Re-login then verify 403 with permission phrase + login link emits NO_LOGIN.
        response403Body = null;
        await service.loginUser(host: _mirrorA);
        expect(service.activeAccountScope, equals(initialScope));

        response403Body =
            '<html><body><p>您没有权限</p>'
            '<a href="/users-login.html">点击登录</a></body></html>';
        await expectLater(
          service.loginUser(host: _mirrorA),
          throwsA(
            isA<account.AccountException>().having(
              (e) => e.kind,
              'kind',
              account.AccountErrorKind.noLogin,
            ),
          ),
        );
        expect(service.activeAccountScope, isNull);
      },
    );
  });
}

class _PerScopeLocalStore implements CloudSyncLocalStore {
  _PerScopeLocalStore({
    required String? Function() scopeProvider,
    required this.metaByScope,
  }) : _scopeProvider = scopeProvider;

  final String? Function() _scopeProvider;
  final Map<String, Map<String, String>> metaByScope;

  Map<String, String> _bucketMap(String? scope) {
    final key = scope ?? '';
    return metaByScope.putIfAbsent(key, () => <String, String>{});
  }

  @override
  Future<String?> readDeviceMeta() async {
    return _bucketMap(_scopeProvider())[cloudSyncDeviceMetaKey];
  }

  @override
  Future<CloudSyncLocalSnapshot> read({Set<String>? buckets}) async {
    return CloudSyncLocalSnapshot(
      properties: Map<String, String>.from(_bucketMap(_scopeProvider())),
      history: const <CloudSyncHistoryRow>[],
    );
  }

  @override
  Future<void> writeProperties(
    Map<String, String> values, {
    String? expectedAccountScope,
  }) async {
    final targetScope = expectedAccountScope ?? _scopeProvider();
    _bucketMap(targetScope).addAll(values);
  }

  @override
  Future<void> writeHistory(
    List<CloudSyncHistoryRow> rows, {
    String? expectedAccountScope,
  }) async {}
}
