// Offline only: synthetic sessions/pages and a mocked secure-storage channel.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/lab/recommend/folder_tag_checkpoint.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';

const _origin = 'https://scope-a.example';
const _otherOrigin = 'https://scope-b.example';
const _cookie = 'sid=synthetic-scope52';
const _userPage = '''
<html><body><div class="user_name">SameName</div>
<a href="/users-users_fav.html">我的收藏</a>
<a href="/users-logout.html">退出</a></body></html>''';
const _storageChannel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);

class _SecureStorageMock {
  final values = <String, String>{};
  int reads = 0;
  int writes = 0;
  bool failWrites = false;

  String key([String origin = _origin]) =>
      account.SecureSessionStore.storageKeyForOrigin(origin);

  Map<String, dynamic> payload([String origin = _origin]) =>
      jsonDecode(values[key(origin)]!) as Map<String, dynamic>;

  void seedLegacy({Object? scope}) {
    values[key()] = jsonEncode(<String, Object?>{
      'origin': _origin,
      'cookie': _cookie,
      'existingMetadata': 'preserved',
      'checkpointScope': ?scope,
    });
  }

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments as Map;
    final key = args['key'] as String;
    switch (call.method) {
      case 'read':
        reads++;
        return values[key];
      case 'write':
        writes++;
        if (failWrites) throw PlatformException(code: 'synthetic-write-failure');
        values[key] = args['value'] as String;
        return null;
      case 'delete':
        values.remove(key);
        return null;
      default:
        throw StateError('Unexpected secure-storage operation');
    }
  }
}

class _MemoryKv implements RecommendKvStore {
  final values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

// Old/custom stores need not adopt the optional metadata capability.
class _LegacyStore implements account.SessionStore {
  @override
  Future<String?> readCookie(String origin) async => _cookie;

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {}

  @override
  Future<void> deleteCookie(String origin) async {}
}

String _checkpointKey(String scope) => folderTagCheckpointScopeKey(
      verifiedAccountSiteScope: scope,
      styleId: 'default',
      folderId: 7,
      maxBooks: null,
    )!;

const _comic = ComicSimple(
  id: 1,
  title: 'synthetic-work',
  cover: '',
  favouriteId: 1,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _SecureStorageMock storage;
  late FolderTagCheckpointStore checkpointStore;
  late http.Client client;
  late account.AccountService service;
  var requests = 0;
  var authenticated = true;

  account.AccountService newService({account.SessionStore? store}) =>
      account.AccountService(
        store: store ?? const account.SecureSessionStore(),
        client: client,
      );

  Future<void> bindAndVerify(account.AccountService next) async {
    account.configureAccountServiceForTest(next);
    login_state.resetLoginStateForTest(
      loginUserLoader: () => account.loginUser(host: host_config.host),
    );
    await login_state.reloadLogin();
    expect(login_state.loginState, login_state.LoginState.success);
  }

  setUp(() {
    requests = 0;
    authenticated = true;
    storage = _SecureStorageMock();
    checkpointStore = FolderTagCheckpointStore(kv: _MemoryKv());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_storageChannel, storage.handle);
    host_config.host = _origin;
    login_state.resetLoginStateForTest();
    account.registerSessionCheckpointInvalidator(checkpointStore.resetSession);
    client = MockClient((request) async {
      requests++;
      if (!authenticated) {
        return http.Response(
          '<form action="/users-login.html" method="post">'
          '<input name="login_name"><input name="login_pass" '
          'type="password"></form>',
          200,
        );
      }
      if (request.url.path == '/users-login.html') {
        return http.Response('', 302, headers: {'location': '/users.html'});
      }
      return http.Response.bytes(utf8.encode(_userPage), 200);
    });
    service = newService();
    account.configureAccountServiceForTest(service);
  });

  tearDown(() {
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    account.registerSessionCheckpointInvalidator(() async {});
    client.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_storageChannel, null);
  });

  test('production scope survives restart and mirror switch', () async {
    const source = AccountOfficialFolderSource();
    expect(source, isA<FolderTagCheckpointScopeSource>());
    await service.setCookies(host: _origin, cookie: _cookie);
    final beforeVerify = requests;
    await bindAndVerify(service);
    expect(requests - beforeVerify, 2); // Existing verification only.
    final scopeA = source.verifiedFolderTagCheckpointScope!;
    expect(scopeA, matches(RegExp(r'^[0-9a-f]{64}$')));
    final reads = storage.reads;
    for (var i = 0; i < 5; i++) {
      expect(source.verifiedFolderTagCheckpointScope, scopeA);
      expect(source.sessionScopeKey, isNot(contains('SameName')));
      expect(source.sessionScopeKey, isNot(contains(_origin)));
    }
    expect(storage.reads, reads); // Build/guard getters never do storage I/O.

    final cache = checkpointStore;
    Future<FolderTagCheckpoint> open(String scope) => cache.open(
          scopeKey: _checkpointKey(scope),
          checkScope: () {},
          nowMs: () => 1700000000000,
        );
    final checkpoint = await open(scopeA);
    checkpoint.lookup(_comic);
    await checkpoint.record(1, ['tag-a'], checkScope: () {});
    await checkpoint.flush(checkScope: () {});

    service = newService(); // Restart: hydrate persisted scope before verify.
    account.configureAccountServiceForTest(service);
    expect(await service.loadPersistedAccountScope(), scopeA);
    expect(source.verifiedFolderTagCheckpointScope, scopeA);
    await bindAndVerify(service);
    expect(source.verifiedFolderTagCheckpointScope, scopeA);
    expect((await open(scopeA)).lookup(_comic), ['tag-a']);

    // A committed re-login clears the disposable checkpoint cache while
    // keeping the mirror-independent account scope stable for the same account.
    await service.setCookies(host: _origin, cookie: _cookie);
    await bindAndVerify(service);
    final scopeB = source.verifiedFolderTagCheckpointScope!;
    expect(scopeB, scopeA);
    expect((await open(scopeB)).lookup(_comic), isNull);

    // Switching mirrors preserves the mirror-independent account scope.
    const otherOriginStore = account.SecureSessionStore();
    await otherOriginStore.writeCookie(_otherOrigin, _cookie);
    host_config.host = _otherOrigin;
    await bindAndVerify(service);
    expect(source.verifiedFolderTagCheckpointScope, scopeB);
    expect(source.verifiedFolderTagCheckpointScope, scopeA);
    host_config.host = _origin;
    expect(source.verifiedFolderTagCheckpointScope, scopeA);
  });

  test('legacy verified session keeps the credential envelope byte-for-byte',
      () async {
    storage.seedLegacy();
    final original = storage.values[storage.key()];
    const store = account.SecureSessionStore();
    expect(await store.readCookie(_origin), _cookie);
    expect(service.verifiedSessionCheckpointScope(host: _origin), isNull);
    expect(storage.values[storage.key()], original);
    expect(storage.writes, 0);
    await service.loginUser(host: _origin);
    final scope = service.verifiedSessionCheckpointScope(host: _origin)!;
    expect(scope, matches(RegExp(r'^[0-9a-f]{64}$')));
    // Credential envelope stays untouched byte-for-byte; account scope is persisted separately.
    expect(storage.values[storage.key()], original);
    expect(
      storage.values[account.SecureSessionStore.accountScopeStorageKey],
      scope,
    );
    expect(requests, 2);
    final restarted = newService();
    expect(await restarted.loadPersistedAccountScope(), scope);
    expect(restarted.verifiedSessionCheckpointScope(host: _origin), scope);
    await restarted.loginUser(host: _origin);
    expect(restarted.verifiedSessionCheckpointScope(host: _origin), scope);
    expect(storage.values[storage.key()], original);
  });

  test('failed verification never creates or exposes a scope', () async {
    storage.seedLegacy();
    authenticated = false;
    await expectLater(
      service.loginUser(host: _origin),
      throwsA(isA<account.AccountException>()),
    );
    expect(service.verifiedSessionCheckpointScope(host: _origin), isNull);
    expect(storage.writes, 0);
    expect(storage.payload().containsKey('checkpointScope'), isFalse);
    authenticated = true;
    await service.loginUser(host: _origin);
    expect(service.verifiedSessionCheckpointScope(host: _origin), isNotNull);
    authenticated = false;
    await expectLater(
      service.loginUser(host: _origin),
      throwsA(isA<account.AccountException>()),
    );
    expect(service.verifiedSessionCheckpointScope(host: _origin), isNull);
  });

  test('local cache errors do not block valid legacy browsing', () async {
    storage.seedLegacy(scope: 'invalid-display-scope');
    final original = storage.values[storage.key()];
    storage.failWrites = true;
    final user = await service.loginUser(host: _origin);
    expect(user.nicename, 'SameName');
    expect(service.verifiedSessionCheckpointScope(host: _origin), isNotNull);
    expect(storage.values[storage.key()], original);
    expect(await service.hasSession(host: _origin), isTrue);

    final legacyService = newService(store: _LegacyStore());
    expect((await legacyService.loginUser(host: _origin)).nicename, 'SameName');
    expect(legacyService.verifiedSessionCheckpointScope(host: _origin), isNotNull);
  });

  test('failed login save preserves credentials and cache; success resets cache',
      () async {
    await service.setCookies(host: _origin, cookie: _cookie);
    await service.loginUser(host: _origin);
    final oldScope = service.verifiedSessionCheckpointScope(host: _origin)!;
    final original = storage.values[storage.key()];
    final cached = await checkpointStore.open(
      scopeKey: _checkpointKey(oldScope),
      checkScope: () {},
      nowMs: () => 1700000000000,
    );
    cached.lookup(_comic);
    await cached.record(1, ['tag-a'], checkScope: () {});
    await cached.flush(checkScope: () {});
    storage.failWrites = true;
    await expectLater(
      service.setCookies(host: _origin, cookie: _cookie),
      throwsA(isA<account.AccountStorageException>()),
    );
    expect(service.verifiedSessionCheckpointScope(host: _origin), oldScope);
    expect(storage.values[storage.key()], original);
    storage.failWrites = false;
    await service.loginUser(host: _origin);
    expect(service.verifiedSessionCheckpointScope(host: _origin), oldScope);
    expect((await checkpointStore.open(
      scopeKey: _checkpointKey(oldScope),
      checkScope: () {},
      nowMs: () => 1700000000000,
    )).lookup(_comic), ['tag-a']);
    await service.setCookies(host: _origin, cookie: _cookie);
    await service.loginUser(host: _origin);
    expect((await checkpointStore.open(
      scopeKey: _checkpointKey(oldScope),
      checkScope: () {},
      nowMs: () => 1700000000000,
    )).lookup(_comic), isNull);
  });

  test('save/logout drain the registered cache hook and invalidate RAM scope',
      () async {
    var clears = 0;
    account.registerSessionCheckpointInvalidator(() async { clears++; });
    await service.setCookies(host: _origin, cookie: _cookie);
    expect(clears, 1);
    await service.loginUser(host: _origin);
    expect(service.verifiedSessionCheckpointScope(host: _origin), isNotNull);
    final entered = Completer<void>();
    final release = Completer<void>();
    account.registerSessionCheckpointInvalidator(() async {
      entered.complete();
      await release.future;
    });
    var completed = false;
    final clearing = service.clearSession(host: _origin).then((_) {
      completed = true;
    });
    expect(service.verifiedSessionCheckpointScope(host: _origin), isNull);
    await entered.future;
    expect(completed, isFalse);
    release.complete();
    await clearing;
    expect(storage.values[storage.key()], isNull);
    expect(await service.hasSession(host: _origin), isFalse);

    // Disposable cache cleanup failure cannot block a verified login/logout.
    account.registerSessionCheckpointInvalidator(() async {
      throw StateError('synthetic-cache-failure');
    });
    await service.setCookies(host: _origin, cookie: _cookie);
    await service.clearSession(host: _origin);
  });
}
