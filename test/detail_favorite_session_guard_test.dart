// Offline regression tests for ComicInfoScreen detail/favorite session guard.
// Synthetic cookies and pages only; no real account, network, or device.
import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/favorite_membership.dart' as fm;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/favorite_folder_picker.dart';
import 'package:wnacg/screens/favourite_screen.dart';

const String _origin = 'https://detail-guard.example.test';
const int _comicId = 880101;
const String _cookieOld = 'MPIC_AUTH=synth_user_old';
const String _cookieNew = 'MPIC_AUTH=synth_user_new';

http.Response _utf8Html(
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

const String _validDetailHtml = '''
<!doctype html>
<html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <a class="tagshow" href="/albums-index-tag-synth.html">合成標籤</a>
    <p>簡介：詳情會話守衛測試</p>
  </div>
  <div class="uwuinfo"><p>合成上傳者</p></div>
</body></html>
''';

// Intentionally identical display name for old and new sessions.
const String _sameNameUserCenterHtml = '''
<html><body>
  <p class="nikename_p">SameNameReader</p>
  <a href="/users-users_fav.html">我的收藏</a>
  <a href="/users-logout.html">退出</a>
</body></html>
''';

String _foldersHtml(List<(int, String)> folders) {
  final links = folders
      .map((f) => '<a href="/users-users_fav-c-${f.$1}.html">${f.$2}</a>')
      .join('\n');
  return '''
<html><body>
  <p class="nikename_p">SameNameReader</p>
  <a href="/users-logout.html">退出</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    $links
  </div>
  <ul class="fav_list"></ul>
</body></html>
''';
}

String _readbackHtml({
  required int folderId,
  required String folderName,
  required int comicId,
}) =>
    '''
<html><body>
  <a href="/users-logout.html">退出</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    <a href="/users-users_fav-c-$folderId.html">$folderName</a>
  </div>
  <ul class="fav_list">
    <li class="gallary_item">
      <a href="/photos-index-aid-$comicId.html" title="合成漫畫">合成漫畫</a>
      <a href="/users-fav_del-aid-901.html">刪除</a>
    </li>
  </ul>
</body></html>
''';

class _OfflineGuardHttpOverrides extends HttpOverrides {
  int blockedRequests = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    blockedRequests++;
    throw const SocketException('Network access is forbidden in tests.');
  }
}

class _CountingSessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};
  int readCalls = 0;
  int writeCalls = 0;
  int deleteCalls = 0;

  @override
  Future<String?> readCookie(String origin) async {
    readCalls++;
    return entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    writeCalls++;
    entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    deleteCalls++;
    entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _OfflineGuardHttpOverrides offlineGuard;
  HttpOverrides? previousHttpOverrides;

  setUp(() async {
    offlineGuard = _OfflineGuardHttpOverrides();
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = offlineGuard;

    tempDir = Directory.systemTemp.createTempSync('wnacg_detail_fav_guard_');
    await initStorage(root: tempDir.path);
    await host_config.initHost();
    host_config.host = _origin;
    await initContentConvert();
    await initDownloadThreadCount();
    login_state.resetLoginStateForTest();
    fm.resetFavoriteMembershipForTest();
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    login_state.resetLoginStateForTest();
    fm.resetFavoriteMembershipForTest();
    account.resetAccountServiceForTest();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    int maxTicks = 120,
    String? reason,
  }) async {
    for (var i = 0; i < maxTicks; i++) {
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (!predicate()) {
      fail(reason ?? 'pumpUntil timed out after $maxTicks ticks');
    }
  }

  Future<void> settleAsync(WidgetTester tester, {int rounds = 3}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
  }

  Future<void> drainDbBarrier(WidgetTester tester, {int passes = 2}) async {
    // Queue a real SQLite read from the fake-async zone (never inside runAsync)
    // so in-flight didPopNext/initState queries finish on sqflite's _rawLock and
    // cancel their 10s lock-warning FakeTimers before widget disposal.
    for (var pass = 0; pass < passes; pass++) {
      await tester.pump();
      var done = false;
      Object? error;
      StackTrace? stackTrace;
      unawaited(
        db
            .rawQuery('SELECT 1')
            .then<void>(
              (_) {
                done = true;
              },
              onError: (Object e, StackTrace s) {
                error = e;
                stackTrace = s;
                done = true;
              },
            ),
      );
      final sw = Stopwatch()..start();
      while (!done) {
        if (sw.elapsed > const Duration(seconds: 5)) {
          fail('Timed out draining pending SQLite queries');
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      if (error != null) {
        Error.throwWithStackTrace(error!, stackTrace!);
      }
      await tester.pump();
    }
  }

  Future<void> unmountAndDrain(WidgetTester tester) async {
    await drainDbBarrier(tester);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await drainDbBarrier(tester, passes: 1);
  }

  Future<void> mountDetail(
    WidgetTester tester, {
    Future<bool> Function(BuildContext)? openLoginForTest,
  }) async {
    site.setSiteHttpClient(
      MockClient((request) async {
        expect(request.url.origin, _origin);
        if (request.url.path == '/photos-index-aid-$_comicId.html') {
          return _utf8Html(_validDetailHtml);
        }
        return _utf8Html('not found', statusCode: 404);
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: <NavigatorObserver>[routeObserver],
        home: ComicInfoScreen(
          const ComicSimple(
            id: _comicId,
            cover: '',
            title: '會話守衛測試漫畫',
            favouriteId: 0,
          ),
          openLoginForTest: openLoginForTest,
        ),
      ),
    );
    await pumpUntil(
      tester,
      () => find.byKey(const Key('FAVOURITE_BUTTON')).evaluate().isNotEmpty,
      reason: 'ComicInfoScreen did not finish loading detail',
    );
  }

  testWidgets(
    'signed-out public detail load does zero account HTTP or session store work',
    (WidgetTester tester) async {
      final store = _CountingSessionStore();
      final accountCalls = <String>[];
      final client = MockClient((request) async {
        accountCalls.add('${request.method} ${request.url.path}');
        return _utf8Html('unexpected', statusCode: 500);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );

      await mountDetail(tester);
      expect(find.byKey(const Key('READ_BUTTON')), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(find.text('上傳者：合成上傳者'), findsNothing);
      expect(find.text('上传者：合成上傳者'), findsOneWidget);
      expect(store.readCalls, 0);
      expect(store.writeCalls, 0);
      expect(accountCalls, isEmpty);
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'same-name relogin during folder picker blocks stale favorite write before and after login broadcast',
    (WidgetTester tester) async {
      final store = _CountingSessionStore();
      final saveWrites = <String>[];
      var readbackCalls = 0;
      final client = MockClient((request) async {
        final cookie = request.headers['Cookie'] ?? '';
        final path = request.url.path;
        if (path == '/users-login.html') {
          return _utf8Html(
            '',
            statusCode: 302,
            headers: const <String, String>{'location': '/users.html'},
          );
        }
        if (path == '/users.html') {
          return _utf8Html(_sameNameUserCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          final isNew = cookie.contains('synth_user_new');
          return _utf8Html(
            _foldersHtml(
              isNew
                  ? const <(int, String)>[(21, '新号收藏夹一'), (22, '新号收藏夹二')]
                  : const <(int, String)>[(11, '旧号收藏夹一'), (12, '旧号收藏夹二')],
            ),
          );
        }
        if (path == '/users-save_fav-id-$_comicId.html') {
          if (request.method == 'GET') {
            return _utf8Html('{"ret":false}');
          }
          saveWrites.add('$cookie|${request.bodyFields['favc_id']}');
          return _utf8Html('{"ret":true}');
        }
        if (path == '/users-users_fav-c-21.html') {
          readbackCalls++;
          return _utf8Html(
            _readbackHtml(
              folderId: 21,
              folderName: '新号收藏夹一',
              comicId: _comicId,
            ),
          );
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );

      await tester.runAsync(() async {
        await account.setCookies(host: _origin, cookie: _cookieOld);
        await login_state.reloadLogin();
      });
      expect(login_state.loginState, login_state.LoginState.success);

      await mountDetail(tester);
      await settleAsync(tester);

      // 1. Open folder picker under old session, then replace session on disk
      //    with same-name relogin BEFORE reloadLogin() broadcasts.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.text('旧号收藏夹一').evaluate().isNotEmpty,
        reason: 'Old-session folder picker did not open',
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(favoriteFolderConfirmButtonKey))
            .onPressed,
        isNull,
      );
      await tester.runAsync(
        () => account.setCookies(host: _origin, cookie: _cookieNew),
      );
      await tester.tap(find.text('旧号收藏夹一'));
      await tester.pump();
      expect(find.text('确认收藏到「旧号收藏夹一」'), findsOneWidget);
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await settleAsync(tester);

      expect(saveWrites, isEmpty);
      expect(readbackCalls, 0);
      expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(find.text('请先登录'), findsNothing);
      expect(find.text('收藏失败'), findsNothing);

      // 2. While login_state still holds the stale pre-broadcast token,
      //    a fresh tap must not leak into the new session either.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await tester.pumpAndSettle();
      expect(find.byKey(favoriteFolderPickerDialogKey), findsNothing);
      expect(saveWrites, isEmpty);

      // 3. Once reloadLogin() finishes for the same-name new account, open the
      //    picker again and relogin with the SAME nickname + reloadLogin()
      //    while the picker is open -> still blocks stale write.
      await tester.runAsync(login_state.reloadLogin);
      expect(login_state.loginState, login_state.LoginState.success);
      await settleAsync(tester);

      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.text('新号收藏夹一').evaluate().isNotEmpty,
        reason: 'New-session folder picker did not open',
      );
      await tester.runAsync(() async {
        await account.setCookies(host: _origin, cookie: _cookieNew);
        await login_state.reloadLogin();
      });
      await tester.pump();
      await tester.tap(find.text('新号收藏夹一'));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await settleAsync(tester);
      expect(saveWrites, isEmpty);
      expect(readbackCalls, 0);

      // 4. Subsequent tap under the active new session succeeds with 1 write
      //    carrying the new cookie, 1 readback, and confirmed membership state.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(tester, () => find.text('新号收藏夹一').evaluate().isNotEmpty);
      await tester.tap(find.text('新号收藏夹一'));
      await tester.pump();
      expect(find.text('确认收藏到「新号收藏夹一」'), findsOneWidget);
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.text('收藏成功').evaluate().isNotEmpty,
        reason: 'Fresh session favorite did not confirm',
      );
      expect(saveWrites, equals(<String>['$_cookieNew|21']));
      expect(readbackCalls, 1);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(
        fm.favorites.contains(login_state.loginSessionToken!, _comicId),
        isTrue,
      );
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'same-name relogin mid-flight aborts folder discovery, GET->POST favorite write, and result readback',
    (WidgetTester tester) async {
      final store = _CountingSessionStore();
      Completer<http.Response>? favListGate;
      Completer<http.Response>? saveGetGate;
      Completer<http.Response>? readbackGate;
      var favListRequests = 0;
      var saveGetRequests = 0;
      var savePostRequests = 0;
      var readbackRequests = 0;

      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/users-login.html') {
          return _utf8Html(
            '',
            statusCode: 302,
            headers: const <String, String>{'location': '/users.html'},
          );
        }
        if (path == '/users.html') {
          return _utf8Html(_sameNameUserCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          favListRequests++;
          final gate = favListGate;
          if (gate != null) {
            favListGate = null;
            return gate.future;
          }
          return _utf8Html(_foldersHtml(const <(int, String)>[(11, '单夹')]));
        }
        if (path == '/users-save_fav-id-$_comicId.html') {
          if (request.method == 'GET') {
            saveGetRequests++;
            final gate = saveGetGate;
            if (gate != null) {
              saveGetGate = null;
              return gate.future;
            }
            return _utf8Html('{"ret":false}');
          }
          savePostRequests++;
          return _utf8Html('{"ret":true}');
        }
        if (path == '/users-users_fav-c-11.html') {
          readbackRequests++;
          final gate = readbackGate;
          if (gate != null) {
            readbackGate = null;
            return gate.future;
          }
          return _utf8Html(
            _readbackHtml(folderId: 11, folderName: '单夹', comicId: _comicId),
          );
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );

      await tester.runAsync(() async {
        await account.setCookies(host: _origin, cookie: _cookieOld);
        await login_state.reloadLogin();
      });
      await mountDetail(tester);
      await settleAsync(tester);

      // A. Relogin during folder discovery -> drops result, never opens picker
      //    or writes.
      final favBeforeA = favListRequests;
      final discoveryGate = Completer<http.Response>();
      favListGate = discoveryGate;
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => favListRequests == favBeforeA + 1,
        reason: 'Folder discovery request did not start',
      );
      await tester.runAsync(() async {
        await account.setCookies(host: _origin, cookie: _cookieNew);
        await login_state.reloadLogin();
      });
      discoveryGate.complete(
        _utf8Html(
          _foldersHtml(const <(int, String)>[(11, '旧夹一'), (12, '旧夹二')]),
        ),
      );
      await settleAsync(tester);
      expect(find.byKey(favoriteFolderPickerDialogKey), findsNothing);
      expect(saveGetRequests, 0);
      expect(savePostRequests, 0);
      expect(find.text('请先登录'), findsNothing);
      expect(find.text('收藏失败'), findsNothing);

      // B. Single-folder account still requires explicit manual selection +
      //    confirmation; relogin between favoriteComic GET and POST -> zero
      //    POST write, zero readback, no stale snackbar or login dialog.
      final getGate = Completer<http.Response>();
      saveGetGate = getGate;
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.text('单夹').evaluate().isNotEmpty,
        reason: 'Single-folder manual picker did not open',
      );
      expect(saveGetRequests, 0);
      expect(
        tester
            .widget<FilledButton>(find.byKey(favoriteFolderConfirmButtonKey))
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('单夹'));
      await tester.pump();
      expect(find.text('确认收藏到「单夹」'), findsOneWidget);
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => saveGetRequests == 1,
        reason: 'save_fav GET did not start',
      );
      await tester.runAsync(() async {
        await account.setCookies(host: _origin, cookie: _cookieOld);
        await login_state.reloadLogin();
      });
      getGate.complete(_utf8Html('{"ret":false}'));
      await settleAsync(tester);
      expect(savePostRequests, 0);
      expect(readbackRequests, 0);
      expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(find.text('请先登录'), findsNothing);
      expect(find.text('收藏失败'), findsNothing);

      // C. Relogin during favoriteFolderReadback -> drops stale confirmation
      //    feedback cleanly and never pollutes active membership state.
      final rbGate = Completer<http.Response>();
      readbackGate = rbGate;
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.text('单夹').evaluate().isNotEmpty,
        reason: 'Single-folder manual picker did not open for readback test',
      );
      await tester.tap(find.text('单夹'));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => readbackRequests == 1,
        reason: 'favoriteFolderReadback did not start',
      );
      expect(savePostRequests, 1);
      await tester.runAsync(() async {
        await account.setCookies(host: _origin, cookie: _cookieNew);
        await login_state.reloadLogin();
      });
      rbGate.complete(
        _utf8Html(
          _readbackHtml(folderId: 11, folderName: '单夹', comicId: _comicId),
        ),
      );
      await settleAsync(tester);
      expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(
        fm.favorites.contains(login_state.loginSessionToken!, _comicId),
        isNot(isTrue),
      );
      expect(find.text('收藏成功'), findsNothing);
      expect(find.text('已提交，尚未确认是否加入该收藏夹'), findsNothing);
      expect(find.text('请先登录'), findsNothing);
      expect(find.text('收藏失败'), findsNothing);
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'session change while empty-folder or login confirmation dialog is open cancels stale action',
    (WidgetTester tester) async {
      final store = _CountingSessionStore();
      var openLoginCount = 0;
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/users-login.html') {
          return _utf8Html(
            '',
            statusCode: 302,
            headers: const <String, String>{'location': '/users.html'},
          );
        }
        if (path == '/users.html') {
          return _utf8Html(_sameNameUserCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          return _utf8Html(_foldersHtml(const <(int, String)>[]));
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );

      await mountDetail(
        tester,
        openLoginForTest: (_) async {
          openLoginCount++;
          return true;
        },
      );

      // 1. Guest taps favorite -> "请先登录" dialog opens. Background login
      //    completes before user taps "去登录" -> stale login opener skipped.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.text('去登录').evaluate().isNotEmpty,
        reason: 'Login prompt dialog did not appear',
      );
      await tester.runAsync(() async {
        await account.setCookies(host: _origin, cookie: _cookieOld);
        await login_state.reloadLogin();
      });
      await tester.pump();
      await tester.tap(find.text('去登录'));
      await tester.pumpAndSettle();
      expect(openLoginCount, 0);

      // 2. Logged-in user with 0 folders taps favorite -> "没有可用收藏夹" opens.
      //    Same-name relogin happens before user taps "前往收藏" -> does not
      //    push FavouriteScreen for the stale session.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.text('前往收藏').evaluate().isNotEmpty,
        reason: 'Empty folders dialog did not appear',
      );
      await tester.runAsync(
        () => account.setCookies(host: _origin, cookie: _cookieNew),
      );
      await tester.tap(find.text('前往收藏'));
      await tester.pumpAndSettle();
      expect(find.byType(FavouriteScreen), findsNothing);
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );
}
