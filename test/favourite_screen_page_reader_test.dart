import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/favorite_membership.dart' as fm;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/screens/favourite_screen.dart';

const String _originA = 'https://www.wnacg.buzz';
const String _originB = 'https://www.wnacg.site';
const int _folderId = 20;
const int _otherFolderId = 30;

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids real network access');
  }
}

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};
  int readCount = 0;

  @override
  Future<String?> readCookie(String origin) async {
    readCount++;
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

String _userCenterHtml(String username) =>
    '''
<!doctype html>
<html>
  <body>
    <p class="nikename_p">$username</p>
    <a href="/users-users_fav.html">我的收藏</a>
    <a href="/?ctl=users&amp;act=logout">退出登錄</a>
  </body>
</html>
''';

String _guestLoginHtml() => '''
<!doctype html>
<html>
  <body>
    <form action="/users-login.html" method="post">
      <input type="text" name="login_name" />
      <input type="password" name="login_pass" />
    </form>
  </body>
</html>
''';

String _favoritesPageHtml({
  required String username,
  required List<({int id, String name})> folders,
  required int page,
  required int maxPage,
  required String comicTitle,
  required int comicId,
  int? folderId,
}) {
  final folderLinks = folders
      .map((f) => '<a href="/users-users_fav-c-${f.id}.html">${f.name}</a>')
      .join('\n');
  final paginatorLinks = StringBuffer();
  for (var p = 1; p <= maxPage; p++) {
    if (p == page) {
      paginatorLinks.write('<span class="thispage">$p</span>');
    } else {
      final href = folderId == null
          ? (p == 1 ? '/users-users_fav.html' : '/users-users_fav-page-$p.html')
          : (p == 1
                ? '/users-users_fav-c-$folderId.html'
                : '/users-users_fav-c-$folderId-page-$p.html');
      paginatorLinks.write('<a href="$href">$p</a>');
    }
  }
  return '''
<!doctype html>
<html>
  <body>
    <div class="user_name">$username</div>
    <a href="/users-logout.html">退出登錄</a>
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      $folderLinks
    </div>
    <ul class="fav_list">
      <li class="gallary_item">
        <a href="/photos-index-aid-$comicId.html" title="$comicTitle">$comicTitle</a>
        <a href="/users-fav_del-aid-${comicId + 10000}.html">删除</a>
      </li>
    </ul>
    <div class="paginator">$paginatorLinks</div>
  </body>
</html>
''';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;
  late Zone testZone;

  Future<T> runRealAsync<T>(
    WidgetTester tester,
    Future<T> Function() action,
  ) async {
    var done = false;
    T? result;
    Object? error;
    StackTrace? stackTrace;

    testZone.run(() {
      Future<T>.sync(action).then(
        (value) {
          result = value;
          done = true;
        },
        onError: (Object e, StackTrace st) {
          error = e;
          stackTrace = st;
          done = true;
        },
      );
    });

    final sw = Stopwatch()..start();
    while (!done) {
      if (sw.elapsed > const Duration(seconds: 15)) {
        throw TimeoutException('runRealAsync timed out');
      }
      await tester.pump();
      if (done) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace ?? StackTrace.current);
    }
    return result as T;
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < timeout) {
      await tester.pump();
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 30));
      if (predicate()) return;
    }
    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .whereType<String>()
        .take(25)
        .join(' | ');
    fail(
      'Condition not satisfied within ${timeout.inMilliseconds}ms. '
      'texts=[$texts]',
    );
  }

  Future<void> settleRouteTransition(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> initTestEnv(
    WidgetTester tester,
    String suffix, {
    PagerControllerMode controllerMode = PagerControllerMode.pager,
  }) async {
    final dir = await runRealAsync<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_fav_reader_$suffix'),
    );
    tempDirs.add(dir);
    await runRealAsync<void>(tester, () async {
      await initStorage(root: dir.path);
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await writeProperty('pager_controller_mode', controllerMode.toString());
      await host_config.initHost();
      await initTheme();
      await initVersion();
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initDownloadThreadCount();
      await initContentConvert();
    });
  }

  Future<void> unmountAndDrain(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 6; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> selectFolder(WidgetTester tester, String folderName) async {
    await tester.tap(find.byKey(favouritePartitionSelectorKey));
    await pumpUntil(
      tester,
      () => find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.text(folderName),
          )
          .evaluate()
          .isNotEmpty,
    );
    await settleRouteTransition(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text(folderName),
      ),
    );
    await settleRouteTransition(tester);
  }

  setUp(() {
    testZone = Zone.current;
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline image cache in widget test'),
    );
    downloads.resetDownloadManagerConfig();
    login_state.resetLoginStateForTest();
    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() async {
    await downloads.stopDownloads();
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    resetContentConvertForTest();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    for (final dir in List<Directory>.from(tempDirs)) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  testWidgets(
    'folder pagination reuses favoritePageReader so pages 2 and 3 issue 1 GET each',
    (tester) async {
      await initTestEnv(tester, 'folder_reuse_');
      final store = _MemorySessionStore();
      await store.writeCookie(_originA, 'MPIC_AUTH=tok_folder_reuse');

      const folders = [
        (id: _folderId, name: 'Folder20'),
        (id: _otherFolderId, name: 'Folder30'),
      ];
      final recordedPaths = <String>[];

      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          recordedPaths.add(request.url.path);
          switch (request.url.path) {
            case '/users-login.html':
            case '/users.html':
              return _utf8Html(_userCenterHtml('ReaderUser'));
            case '/users-users_fav.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'ReaderUser',
                  folders: folders,
                  page: 1,
                  maxPage: 3,
                  comicTitle: 'AllPage1',
                  comicId: 1001,
                ),
              );
            case '/users-users_fav-page-2.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'ReaderUser',
                  folders: folders,
                  page: 2,
                  maxPage: 3,
                  comicTitle: 'AllPage2',
                  comicId: 1002,
                ),
              );
            case '/users-users_fav-c-$_folderId.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'ReaderUser',
                  folders: folders,
                  folderId: _folderId,
                  page: 1,
                  maxPage: 3,
                  comicTitle: 'Folder20Page1',
                  comicId: 2001,
                ),
              );
            case '/users-users_fav-c-$_folderId-page-2.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'ReaderUser',
                  folders: folders,
                  folderId: _folderId,
                  page: 2,
                  maxPage: 3,
                  comicTitle: 'Folder20Page2',
                  comicId: 2002,
                ),
              );
            case '/users-users_fav-c-$_folderId-page-3.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'ReaderUser',
                  folders: folders,
                  folderId: _folderId,
                  page: 3,
                  maxPage: 3,
                  comicTitle: 'Folder20Page3',
                  comicId: 2003,
                ),
              );
            default:
              return _utf8Html('not found', statusCode: 404);
          }
        }),
      );
      account.configureAccountServiceForTest(service);
      await runRealAsync<void>(tester, () => login_state.initLogin());

      await tester.pumpWidget(
        const MaterialApp(home: FavouriteScreen(inMainTab: true)),
      );
      await pumpUntil(
        tester,
        () => find.text('AllPage1').evaluate().isNotEmpty,
      );

      // Clear recorded paths right before selecting Folder20 so we count
      // strictly the HTTP GETs triggered by browsing pages 1 -> 2 -> 3.
      recordedPaths.clear();
      await selectFolder(tester, 'Folder20');
      await pumpUntil(
        tester,
        () => find.text('Folder20Page1').evaluate().isNotEmpty,
      );

      // Turn to page 2.
      await tester.tap(find.text('下一页'));
      await pumpUntil(
        tester,
        () => find.text('Folder20Page2').evaluate().isNotEmpty,
      );

      // Turn to page 3.
      await tester.tap(find.text('下一页'));
      await pumpUntil(
        tester,
        () => find.text('Folder20Page3').evaluate().isNotEmpty,
      );

      // Page 1 fetched base home + folder page 1 (2 GETs); page 2 and page 3
      // each issued exactly 1 GET with no redundant /users-users_fav.html or
      // folder page 1 re-fetches.
      expect(recordedPaths, <String>[
        '/users-users_fav.html',
        '/users-users_fav-c-$_folderId.html',
        '/users-users_fav-c-$_folderId-page-2.html',
        '/users-users_fav-c-$_folderId-page-3.html',
      ]);

      await unmountAndDrain(tester);
    },
  );

  testWidgets(
    'folder switch, host switch, and login session change discard the cached reader',
    (tester) async {
      await initTestEnv(tester, 'switches_');
      final store = _MemorySessionStore();
      await store.writeCookie(_originA, 'MPIC_AUTH=tok_origin_a_v1');
      await store.writeCookie(_originB, 'MPIC_AUTH=tok_origin_b_v1');

      const foldersA = [
        (id: _folderId, name: 'Folder20'),
        (id: _otherFolderId, name: 'Folder30'),
      ];
      const foldersB = [(id: _folderId, name: 'FolderB20')];

      final seenRequests = <({String origin, String path, String cookie})>[];

      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          final cookie = request.headers['cookie'] ?? '';
          seenRequests.add((
            origin: request.url.origin,
            path: request.url.path,
            cookie: cookie,
          ));
          final isB = request.url.origin == _originB;
          final user = isB
              ? 'UserB'
              : (cookie.contains('tok_origin_a_v2') ? 'UserA2' : 'UserA1');
          final folders = isB ? foldersB : foldersA;

          switch (request.url.path) {
            case '/users-login.html':
            case '/users.html':
              return _utf8Html(_userCenterHtml(user));
            case '/users-users_fav.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: user,
                  folders: folders,
                  page: 1,
                  maxPage: 2,
                  comicTitle: '${user}_All_P1',
                  comicId: isB ? 8001 : 1001,
                ),
              );
            case '/users-users_fav-page-2.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: user,
                  folders: folders,
                  page: 2,
                  maxPage: 2,
                  comicTitle: '${user}_All_P2',
                  comicId: isB ? 8002 : 1002,
                ),
              );
            case '/users-users_fav-c-$_folderId.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: user,
                  folders: folders,
                  folderId: _folderId,
                  page: 1,
                  maxPage: 2,
                  comicTitle: '${user}_F20_P1',
                  comicId: 2001,
                ),
              );
            case '/users-users_fav-c-$_folderId-page-2.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: user,
                  folders: folders,
                  folderId: _folderId,
                  page: 2,
                  maxPage: 2,
                  comicTitle: '${user}_F20_P2',
                  comicId: 2002,
                ),
              );
            case '/users-users_fav-c-$_otherFolderId.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: user,
                  folders: folders,
                  folderId: _otherFolderId,
                  page: 1,
                  maxPage: 2,
                  comicTitle: '${user}_F30_P1',
                  comicId: 3001,
                ),
              );
            case '/users-users_fav-c-$_otherFolderId-page-2.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: user,
                  folders: folders,
                  folderId: _otherFolderId,
                  page: 2,
                  maxPage: 2,
                  comicTitle: '${user}_F30_P2',
                  comicId: 3002,
                ),
              );
            default:
              return _utf8Html('not found', statusCode: 404);
          }
        }),
      );
      account.configureAccountServiceForTest(service);
      await runRealAsync<void>(tester, () => login_state.initLogin());

      await tester.pumpWidget(
        const MaterialApp(home: FavouriteScreen(inMainTab: true)),
      );
      await pumpUntil(
        tester,
        () => find.text('UserA1_All_P1').evaluate().isNotEmpty,
      );

      // 1. Switch to Folder20 and turn to page 2.
      await selectFolder(tester, 'Folder20');
      await pumpUntil(
        tester,
        () => find.text('UserA1_F20_P1').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('下一页'));
      await pumpUntil(
        tester,
        () => find.text('UserA1_F20_P2').evaluate().isNotEmpty,
      );

      // 2. Folder switch -> Folder30 discards old reader and starts fresh.
      seenRequests.clear();
      await selectFolder(tester, 'Folder30');
      await pumpUntil(
        tester,
        () => find.text('UserA1_F30_P1').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('下一页'));
      await pumpUntil(
        tester,
        () => find.text('UserA1_F30_P2').evaluate().isNotEmpty,
      );
      expect(seenRequests.map((r) => r.path).toList(), <String>[
        '/users-users_fav.html',
        '/users-users_fav-c-$_otherFolderId.html',
        '/users-users_fav-c-$_otherFolderId-page-2.html',
      ]);

      // 3. Login session change on Origin A discards old reader and uses new cookie.
      seenRequests.clear();
      await store.writeCookie(_originA, 'MPIC_AUTH=tok_origin_a_v2');
      await runRealAsync<void>(tester, () => login_state.reloadLogin());
      await pumpUntil(
        tester,
        () => find.text('UserA2_All_P1').evaluate().isNotEmpty,
      );
      final favReqsAfterSessionChange = seenRequests
          .where((r) => r.path.startsWith('/users-users_fav'))
          .toList();
      expect(favReqsAfterSessionChange, isNotEmpty);
      expect(
        favReqsAfterSessionChange.every(
          (r) => r.cookie.contains('tok_origin_a_v2'),
        ),
        isTrue,
      );

      // 4. Host switch to Origin B discards Origin A reader and uses Origin B cookie.
      seenRequests.clear();
      await runRealAsync<void>(
        tester,
        () => host_config.applyHostSelection(_originB, isCustom: false),
      );
      await pumpUntil(
        tester,
        () => find.text('UserB_All_P1').evaluate().isNotEmpty,
      );
      final originBFavReqs = seenRequests
          .where((r) => r.path.startsWith('/users-users_fav'))
          .toList();
      expect(originBFavReqs, isNotEmpty);
      expect(
        originBFavReqs.every(
          (r) => r.origin == _originB && r.cookie.contains('tok_origin_b_v1'),
        ),
        isTrue,
      );

      await unmountAndDrain(tester);
    },
  );

  testWidgets(
    'refreshFirstPage (page == 1 reload) discards cached reader and re-reads stored cookies',
    (tester) async {
      await initTestEnv(tester, 'refresh_first_page_');
      final store = _MemorySessionStore();
      await store.writeCookie(_originA, 'MPIC_AUTH=tok_v1');

      const folders = [(id: _folderId, name: 'Folder20')];
      final seenRequests = <({String path, String cookie})>[];

      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          final cookie = request.headers['cookie'] ?? '';
          seenRequests.add((path: request.url.path, cookie: cookie));
          final suffix = cookie.contains('tok_v2') ? 'V2' : 'V1';
          switch (request.url.path) {
            case '/users-login.html':
            case '/users.html':
              return _utf8Html(_userCenterHtml('RefreshUser'));
            case '/users-users_fav.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'RefreshUser',
                  folders: folders,
                  page: 1,
                  maxPage: 2,
                  comicTitle: 'All_$suffix',
                  comicId: 1001,
                ),
              );
            case '/users-users_fav-page-2.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'RefreshUser',
                  folders: folders,
                  page: 2,
                  maxPage: 2,
                  comicTitle: 'All_P2_$suffix',
                  comicId: 1002,
                ),
              );
            case '/users-users_fav-c-$_folderId.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'RefreshUser',
                  folders: folders,
                  folderId: _folderId,
                  page: 1,
                  maxPage: 2,
                  comicTitle: 'Folder20_P1_$suffix',
                  comicId: 2001,
                ),
              );
            case '/users-users_fav-c-$_folderId-page-2.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'RefreshUser',
                  folders: folders,
                  folderId: _folderId,
                  page: 2,
                  maxPage: 2,
                  comicTitle: 'Folder20_P2_$suffix',
                  comicId: 2002,
                ),
              );
            default:
              return _utf8Html('not found', statusCode: 404);
          }
        }),
      );
      account.configureAccountServiceForTest(service);
      await runRealAsync<void>(tester, () => login_state.initLogin());

      await tester.pumpWidget(
        const MaterialApp(home: FavouriteScreen(inMainTab: true)),
      );
      await pumpUntil(tester, () => find.text('All_V1').evaluate().isNotEmpty);

      await selectFolder(tester, 'Folder20');
      await pumpUntil(
        tester,
        () => find.text('Folder20_P1_V1').evaluate().isNotEmpty,
      );

      // Update stored cookie without changing session token, then trigger
      // _pagerController.refreshFirstPage(silent: true) via fm.favorites.
      seenRequests.clear();
      await store.writeCookie(_originA, 'MPIC_AUTH=tok_v2');
      fm.favorites.added(login_state.loginSessionToken!, 99999);

      await pumpUntil(
        tester,
        () => find.text('Folder20_P1_V2').evaluate().isNotEmpty,
      );

      // Page 1 refresh recreated the reader: it re-fetched base home + folder
      // page 1 using the fresh cookie tok_v2.
      expect(seenRequests.map((r) => r.path).toList(), <String>[
        '/users-users_fav.html',
        '/users-users_fav-c-$_folderId.html',
      ]);
      expect(seenRequests.every((r) => r.cookie.contains('tok_v2')), isTrue);

      // Subsequent page 2 reuses the refreshed reader with 1 GET and tok_v2.
      seenRequests.clear();
      await tester.tap(find.text('下一页'));
      await pumpUntil(
        tester,
        () => find.text('Folder20_P2_V2').evaluate().isNotEmpty,
      );
      expect(seenRequests.map((r) => r.path).toList(), <String>[
        '/users-users_fav-c-$_folderId-page-2.html',
      ]);
      expect(seenRequests.single.cookie, contains('tok_v2'));

      await unmountAndDrain(tester);
    },
  );

  testWidgets(
    'AccountErrorKind.noLogin during pagination drops cached reader and retry reads fresh cookies',
    (tester) async {
      await initTestEnv(tester, 'nologin_recovery_');
      final store = _MemorySessionStore();
      await store.writeCookie(_originA, 'MPIC_AUTH=tok_expired');

      const folders = [(id: _folderId, name: 'Folder20')];
      final seenPage3Cookies = <String>[];

      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          final cookie = request.headers['cookie'] ?? '';
          switch (request.url.path) {
            case '/users-login.html':
            case '/users.html':
              return _utf8Html(_userCenterHtml('RecoveryUser'));
            case '/users-users_fav.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'RecoveryUser',
                  folders: folders,
                  page: 1,
                  maxPage: 3,
                  comicTitle: 'All_P1',
                  comicId: 1001,
                ),
              );
            case '/users-users_fav-c-$_folderId.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'RecoveryUser',
                  folders: folders,
                  folderId: _folderId,
                  page: 1,
                  maxPage: 3,
                  comicTitle: 'Folder20_P1',
                  comicId: 2001,
                ),
              );
            case '/users-users_fav-c-$_folderId-page-2.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'RecoveryUser',
                  folders: folders,
                  folderId: _folderId,
                  page: 2,
                  maxPage: 3,
                  comicTitle: 'Folder20_P2',
                  comicId: 2002,
                ),
              );
            case '/users-users_fav-c-$_folderId-page-3.html':
              seenPage3Cookies.add(cookie);
              if (!cookie.contains('tok_refreshed')) {
                return _utf8Html(_guestLoginHtml());
              }
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'RecoveryUser',
                  folders: folders,
                  folderId: _folderId,
                  page: 3,
                  maxPage: 3,
                  comicTitle: 'Folder20_P3_Recovered',
                  comicId: 2003,
                ),
              );
            default:
              return _utf8Html('not found', statusCode: 404);
          }
        }),
      );
      account.configureAccountServiceForTest(service);
      await runRealAsync<void>(tester, () => login_state.initLogin());

      await tester.pumpWidget(
        const MaterialApp(home: FavouriteScreen(inMainTab: true)),
      );
      await pumpUntil(tester, () => find.text('All_P1').evaluate().isNotEmpty);

      await selectFolder(tester, 'Folder20');
      await pumpUntil(
        tester,
        () => find.text('Folder20_P1').evaluate().isNotEmpty,
      );

      await tester.tap(find.text('下一页'));
      await pumpUntil(
        tester,
        () => find.text('Folder20_P2').evaluate().isNotEmpty,
      );

      // Page 3 rejects the expired cookie with AccountErrorKind.noLogin.
      await tester.tap(find.text('下一页'));
      await pumpUntil(tester, () => find.text('(点击刷新)').evaluate().isNotEmpty);
      expect(seenPage3Cookies, isNotEmpty);
      expect(seenPage3Cookies.last, contains('tok_expired'));

      // Fresh cookies are written to the session store. Because noLogin
      // cleared the cached reader, retrying page 3 creates a fresh reader that
      // reads tok_refreshed from the store and succeeds.
      await store.writeCookie(_originA, 'MPIC_AUTH=tok_refreshed');
      await tester.tap(find.text('(点击刷新)'));
      await pumpUntil(
        tester,
        () => find.text('Folder20_P3_Recovered').evaluate().isNotEmpty,
      );
      expect(seenPage3Cookies.last, contains('tok_refreshed'));

      await unmountAndDrain(tester);
    },
  );

  testWidgets(
    'All Favorites (partitionId == 0) pagination reuses favoritePageReader with 1 GET per page',
    (tester) async {
      await initTestEnv(tester, 'all_favorites_reuse_');
      final store = _MemorySessionStore();
      await store.writeCookie(_originA, 'MPIC_AUTH=tok_all_fav');

      const folders = [(id: _folderId, name: 'Folder20')];
      final favPaths = <String>[];

      final service = account.AccountService(
        store: store,
        client: MockClient((request) async {
          if (request.url.path.startsWith('/users-users_fav')) {
            favPaths.add(request.url.path);
          }
          switch (request.url.path) {
            case '/users-login.html':
            case '/users.html':
              return _utf8Html(_userCenterHtml('AllFavUser'));
            case '/users-users_fav.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'AllFavUser',
                  folders: folders,
                  page: 1,
                  maxPage: 3,
                  comicTitle: 'AllFav_P1',
                  comicId: 4001,
                ),
              );
            case '/users-users_fav-page-2.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'AllFavUser',
                  folders: folders,
                  page: 2,
                  maxPage: 3,
                  comicTitle: 'AllFav_P2',
                  comicId: 4002,
                ),
              );
            case '/users-users_fav-page-3.html':
              return _utf8Html(
                _favoritesPageHtml(
                  username: 'AllFavUser',
                  folders: folders,
                  page: 3,
                  maxPage: 3,
                  comicTitle: 'AllFav_P3',
                  comicId: 4003,
                ),
              );
            default:
              return _utf8Html('not found', statusCode: 404);
          }
        }),
      );
      account.configureAccountServiceForTest(service);
      await runRealAsync<void>(tester, () => login_state.initLogin());

      await tester.pumpWidget(
        const MaterialApp(home: FavouriteScreen(inMainTab: true)),
      );
      await pumpUntil(
        tester,
        () => find.text('AllFav_P1').evaluate().isNotEmpty,
      );

      // Clear initial partition-list + page 1 fetches and verify pages 2 and 3
      // each issue exactly 1 GET with no base-page re-fetch.
      favPaths.clear();
      await tester.tap(find.text('下一页'));
      await pumpUntil(
        tester,
        () => find.text('AllFav_P2').evaluate().isNotEmpty,
      );

      await tester.tap(find.text('下一页'));
      await pumpUntil(
        tester,
        () => find.text('AllFav_P3').evaluate().isNotEmpty,
      );

      expect(favPaths, <String>[
        '/users-users_fav-page-2.html',
        '/users-users_fav-page-3.html',
      ]);

      await unmountAndDrain(tester);
    },
  );
}
