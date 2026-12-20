// Offline widget tests for +44 detail favorite membership freshness: stale
// false-cache refresh via the proven single-work route, bounded same-folder
// readback past page one, and cross-account/scope guards. Synthetic data only.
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

const String _origin = 'https://detail-membership44.example.test';
const int _comicId = 944101;
const String _cookieOld = 'MPIC_AUTH=synth_member44_old';
const String _cookieNew = 'MPIC_AUTH=synth_member44_new';
const int _folderId = 11;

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
    <p>簡介：詳情收藏成員測試</p>
  </div>
  <div class="uwuinfo"><p>合成上傳者</p></div>
</body></html>
''';

const String _userCenterHtml = '''
<html><body>
  <p class="nikename_p">MembershipTester</p>
  <a href="/users-users_fav.html">我的收藏</a>
  <a href="/users-logout.html">退出</a>
</body></html>
''';

String _slideHtml(
  int comicId, {
  required int fav,
  bool logged = true,
}) {
  return '<html><body><script>window.mReader.cfg = {'
      "sid: 0, aid: '$comicId', fav: $fav, logged: ${logged ? 1 : 0}, "
      "saveFavUrl: '/users-save_fav-id-$comicId.html', "
      "favDelUrl: '/users-fav_del-aid-$comicId.html'"
      '};</script></body></html>';
}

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
            '<a href="/users-fav_del-aid-${id + 7000}.html">刪除</a>'
            '</li>',
      )
      .join('\n');
  return '''
<html><body>
  <p class="nikename_p">MembershipTester</p>
  <a href="/users-logout.html">退出</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    $links
  </div>
  <ul class="fav_list">$items</ul>
</body></html>
''';
}

String _folderPageHtml({
  required List<int> comicIds,
  int? nextPage,
}) {
  final items = comicIds
      .map(
        (id) =>
            '<li class="gallary_item">'
            '<a href="/photos-index-aid-$id.html" title="Work $id">Work $id</a>'
            '<a href="/users-fav_del-aid-${id + 7000}.html">刪除</a>'
            '</li>',
      )
      .join('\n');
  final pager = nextPage == null
      ? ''
      : '<div class="paginator">'
            '<a href="/users-users_fav-c-$_folderId-page-$nextPage.html">$nextPage</a>'
            '</div>';
  return '''
<html><body>
  <p class="nikename_p">MembershipTester</p>
  <a href="/users-logout.html">退出</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    <a href="/users-users_fav-c-$_folderId.html" class="active">目标夹</a>
  </div>
  <ul class="fav_list">
    $items
  </ul>
  $pager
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

    tempDir = Directory.systemTemp.createTempSync('wnacg_detail_member44_');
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
    int maxTicks = 160,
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

  void setSiteDetailMock() {
    site.setSiteHttpClient(
      MockClient((request) async {
        if (request.url.path == '/photos-index-aid-$_comicId.html') {
          return _utf8Html(_detailHtml);
        }
        return _utf8Html('not found', statusCode: 404);
      }),
    );
  }

  Future<void> signIn(
    WidgetTester tester, {
    String cookie = _cookieOld,
  }) async {
    await tester.runAsync(() async {
      await account.setCookies(host: _origin, cookie: cookie);
      await login_state.reloadLogin();
    });
  }

  Future<void> mountDetail(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: <NavigatorObserver>[routeObserver],
        home: const ComicInfoScreen(
          ComicSimple(
            id: _comicId,
            cover: '',
            title: '成员回查测试漫画',
            favouriteId: 0,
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

  http.Response loginRedirect() {
    return _utf8Html(
      '',
      statusCode: 302,
      headers: const <String, String>{'location': '/users.html'},
    );
  }

  testWidgets(
    'stale cached false membership refreshes once via the proven single-work status route without page crawling',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var favPageRequests = 0;
      var slideRequests = 0;
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/users-login.html') return loginRedirect();
        if (path == '/users.html') return _utf8Html(_userCenterHtml);
        if (path == '/users-users_fav.html') {
          favPageRequests++;
          return _utf8Html(
            _foldersAndShelfHtml(const <(int, String)>[(_folderId, '目标夹')]),
          );
        }
        if (path == '/photos-slide-aid-$_comicId.html') {
          slideRequests++;
          return _utf8Html(_slideHtml(_comicId, fav: 1));
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();
      await signIn(tester);

      final token = login_state.loginSessionToken!;
      await tester.runAsync(() async {
        expect(await fm.favorites.probe(token, _comicId), isFalse);
      });
      expect(fm.favorites.contains(token, _comicId), isFalse);
      final favBeforeMount = favPageRequests;

      await mountDetail(tester);
      await pumpUntil(
        tester,
        () => find.byKey(comicInfoFavoriteConfirmedIconKey).evaluate().isNotEmpty,
        reason: 'Stale cached false did not refresh to confirmed',
      );
      await settleAsync(tester);
      expect(slideRequests, 1);
      expect(favPageRequests, favBeforeMount);
      expect(fm.favorites.contains(token, _comicId), isTrue);
      expect(find.text('收藏成功'), findsNothing);

      // A later explicit route return sees fresh cached true and issues no
      // further network request.
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Center(child: Text('cover'))),
      ));
      await tester.pumpAndSettle();
      navigator.pop();
      await tester.pump();
      await settleAsync(tester);
      expect(slideRequests, 1);
      expect(favPageRequests, favBeforeMount);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'stale cached false preserves uncertainty when single-work status is unknown and never auto-repeats',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var slideRequests = 0;
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/users-login.html') return loginRedirect();
        if (path == '/users.html') return _utf8Html(_userCenterHtml);
        if (path == '/users-users_fav.html') {
          return _utf8Html(
            _foldersAndShelfHtml(const <(int, String)>[(_folderId, '目标夹')]),
          );
        }
        if (path == '/photos-slide-aid-$_comicId.html') {
          slideRequests++;
          // First refresh returns guest/unknown evidence (must not confirm);
          // a later explicit route return can refresh again on demand.
          if (slideRequests == 1) {
            return _utf8Html(_slideHtml(_comicId, fav: 0, logged: false));
          }
          return _utf8Html(_slideHtml(_comicId, fav: 1));
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();
      await signIn(tester);

      final token = login_state.loginSessionToken!;
      await tester.runAsync(() async {
        expect(await fm.favorites.probe(token, _comicId), isFalse);
      });

      await mountDetail(tester);
      await pumpUntil(tester, () => slideRequests == 1);
      await settleAsync(tester, rounds: 4);
      expect(slideRequests, 1);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);
      expect(fm.favorites.contains(token, _comicId), isFalse);
      expect(find.text('收藏成功'), findsNothing);

      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Center(child: Text('cover'))),
      ));
      await tester.pumpAndSettle();
      navigator.pop();
      await tester.pump();
      await pumpUntil(
        tester,
        () =>
            slideRequests == 2 &&
            find.byKey(comicInfoFavoriteConfirmedIconKey).evaluate().isNotEmpty,
        reason: 'Explicit route return did not refresh stale false cache',
      );
      expect(slideRequests, 2);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsOneWidget);
      expect(fm.favorites.contains(token, _comicId), isTrue);
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'stale cached false refresh from an old session cannot confirm after same-origin relogin',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      final slideGate = Completer<http.Response>();
      var slideRequests = 0;
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/users-login.html') return loginRedirect();
        if (path == '/users.html') return _utf8Html(_userCenterHtml);
        if (path == '/users-users_fav.html') {
          return _utf8Html(
            _foldersAndShelfHtml(
              const <(int, String)>[(_folderId, '目标夹')],
            ),
          );
        }
        if (path == '/photos-slide-aid-$_comicId.html') {
          slideRequests++;
          return slideGate.future;
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();
      await signIn(tester);

      final oldToken = login_state.loginSessionToken!;
      await tester.runAsync(() async {
        expect(await fm.favorites.probe(oldToken, _comicId), isFalse);
      });

      await mountDetail(tester);
      await pumpUntil(
        tester,
        () => slideRequests == 1,
        reason: 'Stale false refresh did not start',
      );
      await tester.runAsync(() async {
        await account.setCookies(host: _origin, cookie: _cookieNew);
        await login_state.reloadLogin();
      });
      final newToken = login_state.loginSessionToken!;
      expect(newToken, isNot(oldToken));

      slideGate.complete(_utf8Html(_slideHtml(_comicId, fav: 1)));
      await settleAsync(tester);
      expect(fm.favorites.contains(newToken, _comicId), isNot(isTrue));
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(find.byKey(comicInfoFavoriteUnfilledIconKey), findsOneWidget);
      expect(find.text('收藏成功'), findsNothing);
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'post-save readback confirms membership found on verified page two of the selected folder',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var saveWrites = 0;
      final paths = <String>[];
      final client = MockClient((request) async {
        final path = request.url.path;
        paths.add(path);
        if (path == '/users-login.html') return loginRedirect();
        if (path == '/users.html') return _utf8Html(_userCenterHtml);
        if (path == '/users-users_fav.html') {
          return _utf8Html(
            _foldersAndShelfHtml(const <(int, String)>[(_folderId, '目标夹')]),
          );
        }
        if (path == '/users-users_fav-c-$_folderId.html') {
          return _utf8Html(
            _folderPageHtml(comicIds: const <int>[_comicId + 55], nextPage: 2),
          );
        }
        if (path == '/users-users_fav-c-$_folderId-page-2.html') {
          return _utf8Html(
            _folderPageHtml(comicIds: const <int>[_comicId]),
          );
        }
        if (path == '/users-save_fav-id-$_comicId.html') {
          if (request.method == 'GET') {
            return _utf8Html('{"ret":false}');
          }
          saveWrites++;
          expect(request.bodyFields['favc_id'], '$_folderId');
          return _utf8Html('{"ret":true}');
        }
        if (path == '/photos-slide-aid-$_comicId.html') {
          return _utf8Html(_slideHtml(_comicId, fav: 0));
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();
      await signIn(tester);
      await mountDetail(tester);
      await settleAsync(tester);

      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(_folderId)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.text('收藏成功').evaluate().isNotEmpty,
        reason: 'Page-two readback did not confirm favorite success',
      );
      expect(saveWrites, 1);
      expect(
        paths.where((p) => p == '/users-users_fav-c-$_folderId-page-2.html'),
        hasLength(1),
      );
      expect(
        paths.where((p) => p.contains('-page-3')),
        isEmpty,
      );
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
    'post-save readback stays pending beyond the bounded page cap without crawling the whole library',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      var saveWrites = 0;
      final pageRequests = <int>[];
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/users-login.html') return loginRedirect();
        if (path == '/users.html') return _utf8Html(_userCenterHtml);
        if (path == '/users-users_fav.html') {
          return _utf8Html(
            _foldersAndShelfHtml(const <(int, String)>[(_folderId, '目标夹')]),
          );
        }
        if (path == '/users-users_fav-c-$_folderId.html') {
          return _utf8Html(
            _folderPageHtml(comicIds: const <int>[_comicId + 55], nextPage: 2),
          );
        }
        if (path == '/users-users_fav-c-$_folderId-page-2.html') {
          pageRequests.add(2);
          return _utf8Html(
            _folderPageHtml(comicIds: const <int>[_comicId + 56], nextPage: 3),
          );
        }
        if (path == '/users-users_fav-c-$_folderId-page-3.html') {
          pageRequests.add(3);
          return _utf8Html(
            _folderPageHtml(comicIds: const <int>[_comicId]),
          );
        }
        if (path == '/users-save_fav-id-$_comicId.html') {
          if (request.method == 'GET') {
            return _utf8Html('{"ret":false}');
          }
          saveWrites++;
          return _utf8Html('{"ret":true}');
        }
        if (path == '/photos-slide-aid-$_comicId.html') {
          return _utf8Html(_slideHtml(_comicId, fav: 0));
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();
      await signIn(tester);
      await mountDetail(tester);
      await settleAsync(tester);

      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(_folderId)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => find.byKey(comicInfoFavoriteUnverifiedIconKey).evaluate().isNotEmpty,
        reason: 'Bounded readback did not remain unverified pending',
      );
      expect(saveWrites, 1);
      expect(pageRequests, equals(<int>[2]));
      expect(find.text('收藏成功'), findsNothing);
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
    'relogin during page-two readback drops stale confirmation and leaves the new account untouched',
    (WidgetTester tester) async {
      final store = _MemSessionStore();
      final page2Gate = Completer<http.Response>();
      var saveWrites = 0;
      var page2Requests = 0;
      final client = MockClient((request) async {
        final path = request.url.path;
        if (path == '/users-login.html') return loginRedirect();
        if (path == '/users.html') return _utf8Html(_userCenterHtml);
        if (path == '/users-users_fav.html') {
          return _utf8Html(
            _foldersAndShelfHtml(const <(int, String)>[(_folderId, '目标夹')]),
          );
        }
        if (path == '/users-users_fav-c-$_folderId.html') {
          return _utf8Html(
            _folderPageHtml(comicIds: const <int>[_comicId + 55], nextPage: 2),
          );
        }
        if (path == '/users-users_fav-c-$_folderId-page-2.html') {
          page2Requests++;
          return page2Gate.future;
        }
        if (path == '/users-save_fav-id-$_comicId.html') {
          if (request.method == 'GET') {
            return _utf8Html('{"ret":false}');
          }
          saveWrites++;
          return _utf8Html('{"ret":true}');
        }
        if (path == '/photos-slide-aid-$_comicId.html') {
          return _utf8Html(_slideHtml(_comicId, fav: 0));
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(client.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: client),
      );
      setSiteDetailMock();
      await signIn(tester);
      await mountDetail(tester);
      await settleAsync(tester);

      await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byKey(favoriteFolderPickerDialogKey).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(favoriteFolderOptionKey(_folderId)));
      await tester.pump();
      await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
      await pumpUntil(
        tester,
        () => page2Requests == 1,
        reason: 'Bounded page-two readback did not start',
      );
      expect(saveWrites, 1);

      await tester.runAsync(() async {
        await account.setCookies(host: _origin, cookie: _cookieNew);
        await login_state.reloadLogin();
      });
      final newToken = login_state.loginSessionToken!;
      page2Gate.complete(
        _utf8Html(_folderPageHtml(comicIds: const <int>[_comicId])),
      );
      await settleAsync(tester);
      expect(find.byKey(comicInfoFavoriteSuccessSnackBarKey), findsNothing);
      expect(find.text('收藏成功'), findsNothing);
      expect(find.text('已提交，尚未确认是否加入该收藏夹'), findsNothing);
      expect(find.byKey(comicInfoFavoriteConfirmedIconKey), findsNothing);
      expect(fm.favorites.contains(newToken, _comicId), isNot(isTrue));
      expect(offlineGuard.blockedRequests, 0);
      await unmountAndDrain(tester);
      expect(tester.takeException(), isNull);
    },
  );
}
