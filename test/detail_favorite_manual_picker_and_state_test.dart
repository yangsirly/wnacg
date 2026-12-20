// Offline widget tests for ComicInfoScreen manual favorite picker, truthful
// feedback, membership state reactivity, and lifecycle guards.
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

const String _originA = 'https://detail-fav-a.example.test';
const String _originB = 'https://detail-fav-b.example.test';
const int _comicId = 890201;
const int _comicId2 = 890202;
const String _cookieA = 'MPIC_AUTH=synth_detail_a';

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

const String _detailHtml = '''
<!doctype html>
<html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <a class="tagshow" href="/albums-index-tag-synth.html">合成標籤</a>
    <p>簡介：詳情收藏測試</p>
  </div>
  <div class="uwuinfo"><p>合成上傳者</p></div>
</body></html>
''';

const String _userCenterHtml = '''
<html><body>
  <p class="nikename_p">DetailFavTester</p>
  <a href="/users-users_fav.html">我的收藏</a>
  <a href="/users-logout.html">退出</a>
</body></html>
''';

String _foldersAndShelfHtml(
  List<(int, String)> folders, {
  List<int> comicIds = const <int>[],
}) {
  final links = folders
      .map((f) => '<a href="/users-users_fav-c-${f.$1}.html">${f.$2}</a>')
      .join('\n');
  final items = comicIds
      .map(
        (id) =>
            '<li class="gallary_item">'
            '<a href="/photos-index-aid-$id.html" title="合成漫畫$id">合成漫畫$id</a>'
            '<a href="/users-fav_del-aid-$id.html">刪除</a>'
            '</li>',
      )
      .join('\n');
  return '''
<html><body>
  <p class="nikename_p">DetailFavTester</p>
  <a href="/users-logout.html">退出</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    $links
  </div>
  <ul class="fav_list">$items</ul>
</body></html>
''';
}

class _OfflineGuardHttpOverrides extends HttpOverrides {
  int blockedRequests = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    blockedRequests++;
    throw const SocketException('Network access is forbidden in tests.');
  }
}

class _MemSessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _OfflineGuardHttpOverrides offlineGuard;
  HttpOverrides? previousHttpOverrides;

  setUp(() async {
    offlineGuard = _OfflineGuardHttpOverrides();
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = offlineGuard;

    tempDir = Directory.systemTemp.createTempSync('wnacg_detail_fav_picker_');
    await initStorage(root: tempDir.path);
    await host_config.initHost();
    host_config.host = _originA;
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
    for (var pass = 0; pass < passes; pass++) {
      await tester.pump();
      var done = false;
      Object? error;
      StackTrace? stackTrace;
      unawaited(
        db
            .rawQuery('SELECT 1')
            .then<void>(
              (_) => done = true,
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

  void setSiteDetailMock({Set<int> validIds = const <int>{_comicId, _comicId2}}) {
    site.setSiteHttpClient(
      MockClient((request) async {
        for (final id in validIds) {
          if (request.url.path == '/photos-index-aid-$id.html') {
            return _utf8Html(_detailHtml);
          }
        }
        return _utf8Html('not found', statusCode: 404);
      }),
    );
  }

  Future<void> mountDetail(
    WidgetTester tester, {
    int comicId = _comicId,
    int favouriteId = 0,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: <NavigatorObserver>[routeObserver],
        home: ComicInfoScreen(
          ComicSimple(
            id: comicId,
            cover: '',
            title: '手动收藏测试漫画$comicId',
            favouriteId: favouriteId,
          ),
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
    'single-folder manual chooser requires explicit selection and confirmation; cancel, barrier tap, and back never mutate',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var saveWrites = 0;
      var readbackCalls = 0;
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
          return _utf8Html(_userCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          return _utf8Html(
            _foldersAndShelfHtml(const <(int, String)>[(11, '单夹收藏')]),
          );
        }
        if (path == '/users-save_fav-id-$_comicId.html') {
          if (request.method == 'GET') {
            return _utf8Html('{"ret":false}');
          }
          saveWrites++;
          expect(request.bodyFields['favc_id'], '11');
          return _utf8Html('{"ret":true}');
        }
        if (path == '/users-users_fav-c-11.html') {
          readbackCalls++;
          return _utf8Html(
            _foldersAndShelfHtml(
              const <(int, String)>[(11, '单夹收藏')],
              comicIds: const <int>[_comicId],
            ),
          );
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();

      await tester.runAsync(() async {
        await account.setCookies(host: _originA, cookie: _cookieA);
        await login_state.reloadLogin();
      });
      await mountDetail(tester);
      await settleAsync(tester);

      // Initial state: unfilled outlined heart with accessible tooltip.
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(
        tester
            .widget<FloatingActionButton>(
              find.byKey(const Key('FAVOURITE_BUTTON')),
            )
            .tooltip,
        '收藏',
      );

      // 1. Open single-folder picker: nothing pre-selected, confirm disabled.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Single-folder manual picker did not open',
      );
      expect(saveWrites, 0);
      expect(
        tester
            .widget<FilledButton>(find.byKey(favoriteFolderConfirmButtonKey))
            .onPressed,
        isNull,
      );
      expect(find.text('确认收藏'), findsOneWidget);

      // Selecting the folder names the destination but does not write yet.
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      expect(find.text('确认收藏到「单夹收藏」'), findsOneWidget);
      expect(saveWrites, 0);

      // Cancel button closes without writing.
      await tester.tap(find.byKey(favoriteFolderCancelButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(favoriteFolderPickerDialogKey), findsNothing);
      expect(saveWrites, 0);

      // 2. Tap outside barrier after selecting -> closes without writing.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.byKey(favoriteFolderPickerDialogKey), findsNothing);
      expect(saveWrites, 0);

      // 3. System back / maybePop after selecting -> closes without writing.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      final dialogCtx = tester.element(find.byKey(favoriteFolderPickerDialogKey));
      await Navigator.of(dialogCtx).maybePop();
      await tester.pumpAndSettle();
      expect(find.byKey(favoriteFolderPickerDialogKey), findsNothing);
      expect(saveWrites, 0);

      // 4. Explicit confirm submits once, confirms readback, updates UI + cache.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.byKey(comicInfoFavoriteSuccessSnackBarKey).evaluate().isNotEmpty,
        reason: 'Confirmed favorite snackbar did not appear',
      );
      expect(find.text('收藏成功'), findsOneWidget);
      expect(saveWrites, 1);
      expect(readbackCalls, 1);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsNothing);
      expect(
        tester
            .widget<FloatingActionButton>(
              find.byKey(const Key('FAVOURITE_BUTTON')),
            )
            .tooltip,
        '已收藏（点击选择收藏夹）',
      );
      expect(
        fm.favorites.contains(login_state.loginSessionToken!, _comicId),
        isTrue,
      );
      expect(offlineGuard.blockedRequests, 0);

      // 5. Re-selecting the same confirmed target with positive readback must
      //    not issue a second write and shows exact duplicate feedback.
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Re-selection picker did not open',
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.text('已在该收藏夹，无需重复添加').evaluate().isNotEmpty,
        reason: 'Exact same-folder duplicate feedback did not appear',
      );
      expect(saveWrites, 1);
      expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);
      expect(find.text('收藏成功'), findsNothing);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsNothing);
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
    'numeric folder names require manual selection, confirm destination label, and in-flight lock blocks tap spam',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      final readbackGate = Completer<http.Response>();
      var saveWrites = 0;
      var readbackCalls = 0;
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
          return _utf8Html(_userCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          return _utf8Html(
            _foldersAndShelfHtml(
              const <(int, String)>[(42, '1'), (43, '2025'), (44, '常规收藏夹')],
            ),
          );
        }
        if (path == '/users-save_fav-id-$_comicId.html') {
          if (request.method == 'GET') {
            return _utf8Html('{"ret":false}');
          }
          saveWrites++;
          expect(request.bodyFields['favc_id'], '43');
          return _utf8Html('{"ret":true}');
        }
        if (path == '/users-users_fav-c-43.html') {
          readbackCalls++;
          return readbackGate.future;
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();

      await tester.runAsync(() async {
        await account.setCookies(host: _originA, cookie: _cookieA);
        await login_state.reloadLogin();
      });
      await mountDetail(tester);
      await settleAsync(tester);

      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );

      // Numeric folder names are selectable; default selection is empty.
      expect(find.byKey(favoriteFolderOptionKey(42)), findsOneWidget);
      expect(find.byKey(favoriteFolderOptionKey(43)), findsOneWidget);
      expect(find.byKey(favoriteFolderOptionKey(44)), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(favoriteFolderConfirmButtonKey))
            .onPressed,
        isNull,
      );

      await tester.tap(find.byKey(favoriteFolderOptionKey(42)));
      await tester.pump();
      expect(find.text('确认收藏到「1」'), findsOneWidget);

      await tester.tap(find.byKey(favoriteFolderOptionKey(43)));
      await tester.pump();
      expect(find.text('确认收藏到「2025」'), findsOneWidget);
      expect(saveWrites, 0);

      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => readbackCalls == 1,
        reason: 'Selected numeric folder readback did not start',
      );
      expect(saveWrites, 1);
      expect(find.byKey(comicInfoFavoriteSubmittingKey), findsOneWidget);

      // Spam taps while request is in flight must not enqueue duplicate writes.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await tester.pump(const Duration(milliseconds: 50));
      expect(saveWrites, 1);
      expect(readbackCalls, 1);

      readbackGate.complete(
        _utf8Html(
          _foldersAndShelfHtml(
            const <(int, String)>[(42, '1'), (43, '2025'), (44, '常规收藏夹')],
            comicIds: const <int>[_comicId],
          ),
        ),
      );
      await pumpUntil(
        tester,
        () => find.byKey(comicInfoFavoriteSuccessSnackBarKey).evaluate().isNotEmpty,
        reason: 'Confirmed favorite snackbar did not appear after readback',
      );
      expect(saveWrites, 1);
      expect(readbackCalls, 1);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'unverified submission shows distinct pending state without false success and network errors allow manual retry without auto-resubmit',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var failFoldersNetwork = true;
      var failSaveNetwork = false;
      var saveWrites = 0;
      var readbackCalls = 0;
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
          return _utf8Html(_userCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          if (failFoldersNetwork) {
            throw const SocketException('synthetic folder network outage');
          }
          return _utf8Html(
            _foldersAndShelfHtml(const <(int, String)>[(11, '目标夹')]),
          );
        }
        if (path == '/users-save_fav-id-$_comicId.html') {
          if (request.method == 'GET') {
            return _utf8Html('{"ret":false}');
          }
          saveWrites++;
          if (failSaveNetwork) {
            throw const SocketException('synthetic save network outage');
          }
          return _utf8Html('{"ret":true}');
        }
        if (path == '/users-users_fav-c-11.html') {
          readbackCalls++;
          // Returns a different comic so readback cannot confirm _comicId.
          return _utf8Html(
            _foldersAndShelfHtml(
              const <(int, String)>[(11, '目标夹')],
              comicIds: const <int>[_comicId + 99],
            ),
          );
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();

      await tester.runAsync(() async {
        await account.setCookies(host: _originA, cookie: _cookieA);
        await login_state.reloadLogin();
      });
      await mountDetail(tester);
      await settleAsync(tester);

      // A. Network error loading folders -> truthful error + manual retry button.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.text('网络异常，加载收藏夹失败').evaluate().isNotEmpty,
        reason: 'Folder network error snackbar did not appear',
      );
      expect(saveWrites, 0);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);

      // Let the error snackbar finish its entrance animation so its Retry
      // action is on-screen and hit-testable.
      await tester.pumpAndSettle();

      // Tapping Retry re-opens picker cleanly without auto-submitting.
      failFoldersNetwork = false;
      await tester.tap(find.text('重试'));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Manual retry did not reopen folder picker',
      );
      expect(saveWrites, 0);

      // B. Submission succeeds on POST, but readback does not confirm comic ->
      //    distinct unverified pending icon, never confirmed/success.
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.text('已提交，尚未确认是否加入该收藏夹').evaluate().isNotEmpty,
        reason: 'Unverified submission notice did not appear',
      );
      expect(saveWrites, 1);
      expect(readbackCalls, 1);
      expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);
      expect(find.text('收藏成功'), findsNothing);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsOneWidget);
      expect(
        tester
            .widget<FloatingActionButton>(
              find.byKey(const Key('FAVOURITE_BUTTON')),
            )
            .tooltip,
        '收藏待确认（点击重新选择收藏夹）',
      );
      expect(
        fm.favorites.contains(login_state.loginSessionToken!, _comicId),
        isNot(isTrue),
      );

      // C. Re-selecting the same pending target first runs same-folder
      //    readback; still unconfirmed shows explicit duplicate warning and
      //    never writes until 仍要提交 is pressed once.
      failSaveNetwork = true;
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.text('仍要提交').evaluate().isNotEmpty,
        reason: 'Explicit duplicate warning did not appear',
      );
      await tester.pumpAndSettle();
      expect(saveWrites, 1);
      expect(readbackCalls, 2);
      expect(find.text('网络异常，收藏失败'), findsNothing);
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsOneWidget);

      // Cancelling the warning leaves originals and counters untouched.
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('仍要提交'), findsNothing);
      expect(saveWrites, 1);
      expect(readbackCalls, 2);
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsOneWidget);

      // Closing the warning likewise leaves originals and counters untouched.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.text('仍要提交').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(saveWrites, 1);
      expect(readbackCalls, 3);
      final warningCtx = tester.element(find.text('仍要提交'));
      await Navigator.of(warningCtx).maybePop();
      await tester.pumpAndSettle();
      expect(find.text('仍要提交'), findsNothing);
      expect(saveWrites, 1);
      expect(readbackCalls, 3);
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsOneWidget);
      expect(
        fm.favorites.contains(login_state.loginSessionToken!, _comicId),
        isNot(isTrue),
      );

      // Only pressing 仍要提交 once allows the repeated write.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.text('仍要提交').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(saveWrites, 1);
      expect(readbackCalls, 4);
      await tester.tap(find.text('仍要提交'));
      await pumpUntil(
        tester,
        () => find.text('网络异常，收藏失败').evaluate().isNotEmpty,
        reason: 'Save network error snackbar did not appear',
      );
      expect(saveWrites, 2);
      expect(readbackCalls, 4);

      // Wait for the error snackbar entrance animation before tapping Retry.
      await tester.pumpAndSettle();
      await tester.tap(find.text('重试'));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      // Must NOT auto-resubmit POST on retry.
      expect(saveWrites, 2);
      await tester.tap(find.byKey(favoriteFolderCancelButtonKey));
      await tester.pumpAndSettle();
      expect(saveWrites, 2);

      // D. Re-selection after the failed/timeout write also runs same-folder
      //    readback first and still requires explicit 仍要提交 to write.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.text('仍要提交').evaluate().isNotEmpty,
        reason: 'Timeout-uncertain duplicate warning did not appear',
      );
      await tester.pumpAndSettle();
      expect(saveWrites, 2);
      expect(readbackCalls, 5);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(saveWrites, 2);
      expect(readbackCalls, 5);
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'timed-out POST writes once, reports truthful error, then same-target re-selection performs exactly one read-only recheck and cancel issues no extra write',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var saveWrites = 0;
      var savePosts = 0;
      var readbackCalls = 0;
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
          return _utf8Html(_userCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          return _utf8Html(
            _foldersAndShelfHtml(const <(int, String)>[(11, '目标夹')]),
          );
        }
        if (path == '/users-save_fav-id-$_comicId.html') {
          if (request.method == 'GET') {
            return _utf8Html('{"ret":false}');
          }
          saveWrites++;
          savePosts++;
          expect(request.bodyFields['favc_id'], '11');
          throw TimeoutException('synthetic save POST timeout');
        }
        if (path == '/users-users_fav-c-11.html') {
          readbackCalls++;
          // Readback cannot confirm the timed-out submission.
          return _utf8Html(
            _foldersAndShelfHtml(
              const <(int, String)>[(11, '目标夹')],
              comicIds: const <int>[_comicId + 99],
            ),
          );
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();

      await tester.runAsync(() async {
        await account.setCookies(host: _originA, cookie: _cookieA);
        await login_state.reloadLogin();
      });
      await mountDetail(tester);
      await settleAsync(tester);

      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Timeout test folder picker did not open',
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.text('网络异常，收藏失败').evaluate().isNotEmpty,
        reason: 'Timeout POST did not surface truthful network error',
      );

      // Exactly one POST was charged; no premature success or confirmation.
      expect(saveWrites, 1);
      expect(savePosts, 1);
      expect(readbackCalls, 0);
      expect(find.text('收藏成功'), findsNothing);
      expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);
      expect(
        fm.favorites.contains(login_state.loginSessionToken!, _comicId),
        isNot(isTrue),
      );
      await tester.pumpAndSettle();

      // Re-selecting the same target must first run exactly one bounded
      // same-folder readback, then require explicit duplicate confirmation.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Timeout re-selection picker did not open',
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.text('仍要提交').evaluate().isNotEmpty,
        reason: 'Timeout re-selection did not show explicit duplicate warning',
      );
      await tester.pumpAndSettle();
      expect(saveWrites, 1);
      expect(savePosts, 1);
      expect(readbackCalls, 1);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);

      // Cancelling the warning must not issue another write or confirm state.
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('仍要提交'), findsNothing);
      expect(saveWrites, 1);
      expect(savePosts, 1);
      expect(readbackCalls, 1);
      expect(find.text('收藏成功'), findsNothing);
      expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(
        fm.favorites.contains(login_state.loginSessionToken!, _comicId),
        isNot(isTrue),
      );
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'stale history favouriteId is ignored; UI reacts immediately to fm.favorites recordPage/added/removed and allows explicit destination choice when already favorite',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var favPageRequests = 0;
      var saveWrites = 0;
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
          return _utf8Html(_userCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          favPageRequests++;
          return _utf8Html(
            _foldersAndShelfHtml(
              const <(int, String)>[(11, '收藏夹A'), (12, '收藏夹B')],
            ),
          );
        }
        if (path.startsWith('/users-save_fav-id-')) {
          saveWrites++;
          return _utf8Html('{"ret":true}');
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();

      await tester.runAsync(() async {
        await account.setCookies(host: _originA, cookie: _cookieA);
        await login_state.reloadLogin();
      });

      // Stale non-zero favouriteId from history must NEVER mark confirmed.
      await mountDetail(tester, comicId: _comicId, favouriteId: 777);
      await settleAsync(tester);

      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      // At most one cheap read-only probe ran for this eligible detail.
      expect(favPageRequests, 1);
      expect(saveWrites, 0);

      final token = login_state.loginSessionToken!;

      // Shelf discovery via recordPage immediately flips icon to confirmed.
      fm.favorites.recordPage(token, const <int>[_comicId]);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsNothing);
      expect(
        tester
            .widget<FloatingActionButton>(
              find.byKey(const Key('FAVOURITE_BUTTON')),
            )
            .tooltip,
        '已收藏（点击选择收藏夹）',
      );

      // Already-favorite tap does NO automatic write; still opens explicit
      // manual destination chooser.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      expect(saveWrites, 0);
      expect(
        find.text('当前漫画已在收藏中；如需加入指定收藏夹，请先手动选择并确认。'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(favoriteFolderCancelButtonKey));
      await tester.pumpAndSettle();
      expect(saveWrites, 0);

      // Shelf removal immediately flips icon back to unfilled heart.
      fm.favorites.removed(token, _comicId);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);

      // External confirmed addition immediately flips icon back to solid heart.
      fm.favorites.added(token, _comicId);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);

      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'cached membership skips probe; comic switch, logout, and host switch guard favorite state cleanly',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var favPageRequests = 0;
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
          return _utf8Html(_userCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          favPageRequests++;
          return _utf8Html(
            _foldersAndShelfHtml(const <(int, String)>[(11, '默认')]),
          );
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();

      await tester.runAsync(() async {
        await account.setCookies(host: _originA, cookie: _cookieA);
        await login_state.reloadLogin();
      });
      final tokenA = login_state.loginSessionToken!;
      fm.favorites.recordPage(tokenA, const <int>[_comicId]);

      final comicNotifier = ValueNotifier<ComicSimple>(
        const ComicSimple(
          id: _comicId,
          cover: '',
          title: '缓存已收藏漫画',
          favouriteId: 0,
        ),
      );
      addTearDown(comicNotifier.dispose);

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: ValueListenableBuilder<ComicSimple>(
            valueListenable: comicNotifier,
            builder: (_, comic, _) => ComicInfoScreen(comic),
          ),
        ),
      );
      await pumpUntil(
        tester,
        () => find.byKey(const Key('FAVOURITE_BUTTON')).evaluate().isNotEmpty,
      );
      await settleAsync(tester);

      // Cached membership shows confirmed icon immediately with ZERO probe calls.
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(favPageRequests, 0);

      // Switching to a different comic resets visual state to unfilled and runs
      // at most one probe for the new comic.
      comicNotifier.value = const ComicSimple(
        id: _comicId2,
        cover: '',
        title: '另一本未收藏漫画',
        favouriteId: 0,
      );
      await pumpUntil(
        tester,
        () => find.byKey(comicInfoFavoriteUnfilledIconKey).evaluate().isNotEmpty,
        reason: 'Switching comic did not update favorite button to unfilled',
      );
      await settleAsync(tester);
      expect(favPageRequests, lessThanOrEqualTo(1));

      // Confirm comic2, then logout -> immediately reverts to unfilled heart.
      fm.favorites.added(tokenA, _comicId2);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);

      await tester.runAsync(login_state.logout);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);

      // Re-login on originA, confirm comic2, then switch host to originB ->
      // originA membership never leaks onto originB.
      await tester.runAsync(() async {
        await account.setCookies(host: _originA, cookie: _cookieA);
        await login_state.reloadLogin();
      });
      final tokenA2 = login_state.loginSessionToken!;
      fm.favorites.added(tokenA2, _comicId2);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);

      host_config.host = _originB;
      host_config.hostEvent.broadcast();
      await pumpUntil(
        tester,
        () => find.byKey(comicInfoFavoriteUnfilledIconKey).evaluate().isNotEmpty,
        reason: 'Host switch did not clear confirmed favorite icon',
      );
      await settleAsync(tester);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);

      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'failed membership probe is rechecked only on explicit route return and cached hit skips extra requests',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var favPageRequests = 0;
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
          return _utf8Html(_userCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          favPageRequests++;
          if (favPageRequests == 1) {
            throw const SocketException('synthetic probe outage');
          }
          return _utf8Html(
            _foldersAndShelfHtml(
              const <(int, String)>[(11, '默认')],
              comicIds: const <int>[_comicId],
            ),
          );
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();

      await tester.runAsync(() async {
        await account.setCookies(host: _originA, cookie: _cookieA);
        await login_state.reloadLogin();
      });
      await mountDetail(tester);
      await pumpUntil(
        tester,
        () => favPageRequests == 1,
        reason: 'Initial read-only membership probe did not run',
      );
      await settleAsync(tester);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);

      Future<void> coverAndReturn() async {
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        navigator.push(MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Center(child: Text('cover'))),
        ));
        await tester.pumpAndSettle();
        navigator.pop();
        await tester.pump();
      }

      // Returning to the detail route retries the failed probe once and
      // recovers the confirmed heart without any write.
      await coverAndReturn();
      await pumpUntil(
        tester,
        () => favPageRequests == 2,
        reason: 'Service return did not retry the failed membership probe',
      );
      await settleAsync(tester);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);

      // Fresh cached membership means the next return issues no extra probe.
      await coverAndReturn();
      await settleAsync(tester);
      expect(favPageRequests, 2);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'explicit confirmation under partial login failure state shows confirmed heart for the valid stored session',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var favPageRequests = 0;
      var saveWrites = 0;
      var readbackCalls = 0;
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
          return _utf8Html(_userCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          favPageRequests++;
          return _utf8Html(
            _foldersAndShelfHtml(const <(int, String)>[(11, '目标夹')]),
          );
        }
        if (path == '/users-save_fav-id-$_comicId.html') {
          if (request.method == 'GET') {
            return _utf8Html('{"ret":false}');
          }
          saveWrites++;
          return _utf8Html('{"ret":true}');
        }
        if (path == '/users-users_fav-c-11.html') {
          readbackCalls++;
          return _utf8Html(
            _foldersAndShelfHtml(
              const <(int, String)>[(11, '目标夹')],
              comicIds: const <int>[_comicId],
            ),
          );
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();

      login_state.resetLoginStateForTest(
        loginUserLoader: () async =>
            throw Exception('synthetic partial login verification failure'),
      );
      await tester.runAsync(() async {
        await account.setCookies(host: _originA, cookie: _cookieA);
        await login_state.reloadLogin();
      });
      expect(login_state.loginState, login_state.LoginState.fail);
      expect(login_state.loginSessionToken, isNull);

      await mountDetail(tester);
      await settleAsync(tester);
      expect(favPageRequests, 0);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);

      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Folder picker did not open in partial login state',
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.byKey(comicInfoFavoriteSuccessSnackBarKey).evaluate().isNotEmpty,
        reason: 'Confirmed favorite snackbar did not appear in partial login state',
      );
      expect(saveWrites, 1);
      expect(readbackCalls, 1);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsNothing);
      expect(
        tester
            .widget<FloatingActionButton>(
              find.byKey(const Key('FAVOURITE_BUTTON')),
            )
            .tooltip,
        '已收藏（点击选择收藏夹）',
      );
      final token = account.currentSessionToken(host: _originA);
      expect(fm.favorites.contains(token, _comicId), isTrue);
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'unverified pending marker survives unrelated comic mutations and clears when this comic resolves',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var saveWrites = 0;
      var favListRequests = 0;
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
          return _utf8Html(_userCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          favListRequests++;
          return _utf8Html(
            _foldersAndShelfHtml(const <(int, String)>[(11, '目标夹')]),
          );
        }
        if (path == '/users-save_fav-id-$_comicId.html') {
          if (request.method == 'GET') {
            return _utf8Html('{"ret":false}');
          }
          saveWrites++;
          return _utf8Html('{"ret":true}');
        }
        if (path == '/users-users_fav-c-11.html') {
          return _utf8Html(
            _foldersAndShelfHtml(
              const <(int, String)>[(11, '目标夹')],
              comicIds: const <int>[_comicId + 99],
            ),
          );
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();

      await tester.runAsync(() async {
        await account.setCookies(host: _originA, cookie: _cookieA);
        await login_state.reloadLogin();
      });
      final token = login_state.loginSessionToken!;
      await mountDetail(tester);
      await settleAsync(tester);
      await pumpUntil(
        tester,
        () => fm.favorites.contains(token, _comicId) == false,
        reason: 'Initial read-only probe did not confirm absent membership',
      );

      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.text('已提交，尚未确认是否加入该收藏夹').evaluate().isNotEmpty,
        reason: 'Unverified submission notice did not appear',
      );
      expect(saveWrites, 1);
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsOneWidget);

      expect(fm.favorites.contains(token, _comicId), isFalse);
      fm.favorites.added(token, _comicId2);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsNothing);
      fm.favorites.removed(token, _comicId2);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsNothing);

      // Drop cached evidence and re-run a fresh read-only negative probe: a
      // read-only negative must never clear pending.
      fm.favorites.resetForTest(resetRevision: false);
      fm.favorites.recordPage(token, const <int>[_comicId2]);
      final beforeReadOnlyProbe = favListRequests;
      await tester.runAsync(() async {
        expect(await fm.favorites.probe(token, _comicId), isFalse);
      });
      await tester.pump();
      expect(favListRequests, greaterThan(beforeReadOnlyProbe));
      expect(fm.favorites.contains(token, _comicId), isFalse);
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsNothing);

      // A confirmed addition of this same comic independently clears pending.
      fm.favorites.added(token, _comicId);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsNothing);

      fm.favorites.removed(token, _comicId);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsNothing);

      // Recreate pending from a known-false cached membership, then verify a
      // confirmed removal of this same comic clears pending.
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Second picker did not open',
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.byKey(comicInfoFavoriteUnverifiedIconKey).evaluate().isNotEmpty,
        reason: 'Second unverified submission did not show pending state',
      );
      expect(saveWrites, 2);
      expect(fm.favorites.contains(token, _comicId), isFalse);
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsOneWidget);

      fm.favorites.removed(token, _comicId);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      await tester.runAsync(login_state.logout);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteUnverifiedIconKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'same-folder confirmed re-selection writes nothing; different folder is allowed, and confirmed removal allows a fresh add',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var saveWrites = 0;
      final wroteFolders = <String>[];
      var readbacks11 = 0;
      var readbacks12 = 0;
      var inFolder11 = false;
      var inFolder12 = false;
      const folders = <(int, String)>[(11, '收藏夹A'), (12, '收藏夹B')];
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
          return _utf8Html(_userCenterHtml);
        }
        if (path == '/users-users_fav.html') {
          return _utf8Html(_foldersAndShelfHtml(folders));
        }
        if (path == '/users-save_fav-id-$_comicId.html') {
          if (request.method == 'GET') {
            return _utf8Html('{"ret":false}');
          }
          saveWrites++;
          final favc = request.bodyFields['favc_id']!;
          wroteFolders.add(favc);
          if (favc == '11') inFolder11 = true;
          if (favc == '12') inFolder12 = true;
          return _utf8Html('{"ret":true}');
        }
        if (path == '/users-users_fav-c-11.html') {
          readbacks11++;
          return _utf8Html(
            _foldersAndShelfHtml(
              folders,
              comicIds: inFolder11 ? const <int>[_comicId] : const <int>[],
            ),
          );
        }
        if (path == '/users-users_fav-c-12.html') {
          readbacks12++;
          return _utf8Html(
            _foldersAndShelfHtml(
              folders,
              comicIds: inFolder12 ? const <int>[_comicId] : const <int>[],
            ),
          );
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();

      await tester.runAsync(() async {
        await account.setCookies(host: _originA, cookie: _cookieA);
        await login_state.reloadLogin();
      });
      await mountDetail(tester);
      await settleAsync(tester);
      final token = login_state.loginSessionToken!;

      Future<void> chooseFolder(int folderId) async {
        await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
        await pumpUntil(
          tester,
          () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
          reason: 'Folder picker did not open for folder $folderId',
        );
        await tester.tap(find.byKey(favoriteFolderOptionKey(folderId)));
        await tester.pump();
        await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      }

      Future<void> letFeedbackExpire() async {
        // Settle the SnackBar entrance first so its display timer starts,
        // then wait past its duration and settle the exit animation.
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);
      }

      // First add to folder 11 writes once and confirms via positive readback.
      await chooseFolder(11);
      await pumpUntil(
        tester,
        () => find.byKey(comicInfoFavoriteSuccessSnackBarKey).evaluate().isNotEmpty,
        reason: 'Initial folder 11 favorite snackbar did not appear',
      );
      expect(saveWrites, 1);
      expect(wroteFolders, <String>['11']);
      expect(readbacks11, 1);
      expect(readbacks12, 0);
      expect(find.text('收藏成功'), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(fm.favorites.contains(token, _comicId), isTrue);
      await letFeedbackExpire();

      // Re-selecting the confirmed same folder must not POST again.
      await chooseFolder(11);
      await pumpUntil(
        tester,
        () => find.text('已在该收藏夹，无需重复添加').evaluate().isNotEmpty,
        reason: 'Exact same-folder duplicate feedback did not appear',
      );
      expect(saveWrites, 1);
      expect(wroteFolders, <String>['11']);
      expect(readbacks12, 0);
      expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);
      expect(find.text('收藏成功'), findsNothing);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(fm.favorites.contains(token, _comicId), isTrue);
      await letFeedbackExpire();

      // Adding the same comic to a different folder is still allowed.
      await chooseFolder(12);
      await pumpUntil(
        tester,
        () => find.byKey(comicInfoFavoriteSuccessSnackBarKey).evaluate().isNotEmpty,
        reason: 'Different-folder favorite snackbar did not appear',
      );
      expect(saveWrites, 2);
      expect(wroteFolders, <String>['11', '12']);
      // The comic is already favorite, so folder 12 gets one legitimate
      // pre-write read-only recheck plus one post-write confirmation readback;
      // folder 11's readback count is untouched and no extra POST occurs.
      expect(readbacks12, 2);
      expect(readbacks11, 2);
      expect(find.text('收藏成功'), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(fm.favorites.contains(token, _comicId), isTrue);
      await letFeedbackExpire();

      // Confirmed removal clears prior target state: a fresh add to folder 11
      // writes and confirms again instead of being treated as duplicate.
      inFolder11 = false;
      inFolder12 = false;
      fm.favorites.removed(token, _comicId);
      await tester.pump();
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      final readbacks11BeforeReadd = readbacks11;
      await chooseFolder(11);
      await pumpUntil(
        tester,
        () => find.byKey(comicInfoFavoriteSuccessSnackBarKey).evaluate().isNotEmpty,
        reason: 'Fresh favorite snackbar after confirmed removal did not appear',
      );
      expect(saveWrites, 3);
      expect(wroteFolders, <String>['11', '12', '11']);
      expect(readbacks11, greaterThan(readbacks11BeforeReadd));
      expect(find.text('收藏成功'), findsOneWidget);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(fm.favorites.contains(token, _comicId), isTrue);
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  Future<void> runRepeatSameFolderReadbackFailure(
    WidgetTester tester, {
    required http.Response Function() folderReadbackError,
    required Future<void> Function() expectFailureUi,
  }) async {
    final store = _MemSessionStore();
    const folders = <(int, String)>[(11, '目标夹')];
    var inFolder = false;
    var armed = false;
    var saveGets = 0;
    var savePosts = 0;
    var initialReadbacks = 0;
    var armedListReads = 0;
    var armedFolderReads = 0;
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
        return _utf8Html(_userCenterHtml);
      }
      if (path == '/users-users_fav.html') {
        if (armed) armedListReads++;
        return _utf8Html(_foldersAndShelfHtml(folders));
      }
      if (path == '/users-save_fav-id-$_comicId.html') {
        if (request.method == 'GET') {
          saveGets++;
          return _utf8Html('{"ret":false}');
        }
        savePosts++;
        expect(request.bodyFields['favc_id'], '11');
        inFolder = true;
        return _utf8Html('{"ret":true}');
      }
      if (path == '/users-users_fav-c-11.html') {
        if (armed) {
          armedFolderReads++;
          return folderReadbackError();
        }
        initialReadbacks++;
        return _utf8Html(
          _foldersAndShelfHtml(
            folders,
            comicIds: inFolder ? const <int>[_comicId] : const <int>[],
          ),
        );
      }
      return _utf8Html('not found', statusCode: 404);
    });
    addTearDown(client.close);
    account.configureAccountServiceForTest(
      account.AccountService(store: store, client: client),
    );
    setSiteDetailMock();

    await tester.runAsync(() async {
      await account.setCookies(host: _originA, cookie: _cookieA);
      await login_state.reloadLogin();
    });
    await mountDetail(tester);
    await settleAsync(tester);
    final token = login_state.loginSessionToken!;

    Future<void> chooseFolder11() async {
      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
        reason: 'Folder picker did not open for folder 11',
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(11)));
      await tester.pump();
    }

    // Initial explicit add records the attempted (comic, folder) pair.
    await chooseFolder11();
    await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
    await pumpUntil(
      tester,
      () => find.byKey(comicInfoFavoriteSuccessSnackBarKey).evaluate().isNotEmpty,
      reason: 'Initial favorite confirmation did not appear',
    );
    expect(saveGets, 1);
    expect(savePosts, 1);
    expect(initialReadbacks, 1);
    expect(armedListReads, 0);
    expect(armedFolderReads, 0);
    expect(fm.favorites.contains(token, _comicId), isTrue);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);

    // Repeat the same folder: open and select in the picker first, then arm
    // the readback failure so only the explicit confirm's pre-write readback
    // receives it.
    await chooseFolder11();
    expect(armedListReads, 0);
    expect(armedFolderReads, 0);
    armed = true;
    await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
    await expectFailureUi();

    // The duplicate recheck readback was actually issued exactly once, no
    // duplicate warning appeared, and no additional save was attempted.
    expect(armedListReads, 1);
    expect(armedFolderReads, 1);
    expect(saveGets, 1);
    expect(savePosts, 1);
    expect(initialReadbacks, 1);
    expect(find.text('仍要提交'), findsNothing);
    expect(find.text('可能重复收藏'), findsNothing);
    expect(
      find.byKey(const Key('FAVORITE_DUPLICATE_WARNING_PROCEED')),
      findsNothing,
    );
    expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);
    expect(find.text('收藏成功'), findsNothing);
    expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
    expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsNothing);
    expect(fm.favorites.contains(token, _comicId), isTrue);
    expect(offlineGuard.blockedRequests, 0);
    await unmountAndDrain(tester);
    expect(tester.takeException(), isNull);
  }

  testWidgets(
    'repeat same-folder pre-write readback expired login prompts login without 仍要提交 or extra save',
    (WidgetTester tester) async {
      await runRepeatSameFolderReadbackFailure(
        tester,
        folderReadbackError: () => _utf8Html(
          '',
          statusCode: 302,
          headers: const <String, String>{'location': '/users-login.html'},
        ),
        expectFailureUi: () async {
          await pumpUntil(
            tester,
            () => find.text('请先登录').evaluate().isNotEmpty,
            reason: 'Expired login readback did not show login prompt',
          );
          expect(find.text('收藏成功'), findsNothing);
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
        },
      );
    },
  );

  testWidgets(
    'repeat same-folder pre-write readback unsafe redirect is blocked without 仍要提交 or extra save',
    (WidgetTester tester) async {
      await runRepeatSameFolderReadbackFailure(
        tester,
        folderReadbackError: () => _utf8Html(
          '',
          statusCode: 302,
          headers: const <String, String>{
            'location': 'https://unsafe-redirect.example.test/steal',
          },
        ),
        expectFailureUi: () async {
          await pumpUntil(
            tester,
            () => find
                .text('检测到跨站跳转并已拦截，请检查分流后重试')
                .evaluate()
                .isNotEmpty,
            reason: 'Unsafe redirect readback did not show cross-origin notice',
          );
        },
      );
    },
  );

  testWidgets(
    'repeat same-folder pre-write readback challenge is reported without 仍要提交 or extra save',
    (WidgetTester tester) async {
      await runRepeatSameFolderReadbackFailure(
        tester,
        folderReadbackError: () => _utf8Html(
          '<html><body>Just a moment... cf-browser-verification</body></html>',
          statusCode: 403,
        ),
        expectFailureUi: () async {
          await pumpUntil(
            tester,
            () => find.text('站点返回验证拦截，收藏失败').evaluate().isNotEmpty,
            reason: 'Challenge readback did not show verification notice',
          );
        },
      );
    },
  );
}
