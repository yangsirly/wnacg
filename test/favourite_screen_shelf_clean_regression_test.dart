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
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/screens/components/batch_download_helper.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/components/favorite_folder_picker.dart'
    show favoriteFolderConfirmButtonKey, favoriteFolderOptionKey;
import 'package:wnacg/screens/favourite_screen.dart';

const String _originA = 'https://www.wnacg.buzz';
const String _originB = 'https://www.wnacg.site';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids real network access');
  }
}

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};
  bool failReads = false;

  @override
  Future<String?> readCookie(String origin) async {
    if (failReads) {
      throw StateError('Simulated local session storage failure');
    }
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

String _favoritesHtml({
  required String username,
  required List<({int id, String name})> folders,
  required List<({int comicId, int favId, String title})> items,
}) {
  final folderLinks = folders
      .map((f) => '<a href="/users-users_fav-c-${f.id}.html">${f.name}</a>')
      .join('\n');
  final itemRows = items
      .map(
        (item) =>
            '''
      <li class="gallary_item">
        <a href="/photos-index-aid-${item.comicId}.html" title="${item.title}">${item.title}</a>
        <a href="/users-fav_del-aid-${item.favId}.html">删除</a>
      </li>''',
      )
      .join('\n');
  return '''
<!doctype html>
<html>
  <body>
    <div class="user_name">$username</div>
    <a href="/users-logout.html">退出登錄</a>
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      $folderLinks
      <a href="/users-fav_class.html">收藏夹管理</a>
    </div>
    <ul class="fav_list">
      $itemRows
    </ul>
    <div class="paginator"><span class="thispage">1</span></div>
  </body>
</html>
''';
}

const String _managePartitionsFormHtml = '''
<!doctype html>
<html>
  <body>
    <a href="/users-logout.html">退出登錄</a>
    <form action="/users-fav_class_add.html" method="post">
      <input type="hidden" name="csrf" value="fixture_csrf" />
      <input type="text" name="class_name" />
      <button type="submit">新建收藏夹</button>
    </form>
    <a href="/users-fav_class_del-id-42.html">删除分类</a>
  </body>
</html>
''';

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
        .take(20)
        .join(' | ');
    fail(
      'Condition not satisfied within ${timeout.inMilliseconds}ms. '
      'texts=[$texts]',
    );
  }

  /// Finishes modal sheet/dialog enter or exit animations without
  /// pumpAndSettle, which never settles while a progress indicator spins.
  Future<void> settleRouteTransition(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> initTestEnv(WidgetTester tester, String suffix) async {
    final dir = await runRealAsync<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_shelf_clean_$suffix'),
    );
    tempDirs.add(dir);
    await runRealAsync<void>(tester, () async {
      await initStorage(root: dir.path);
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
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
    fm.resetFavoriteMembershipForTest();
    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() async {
    await downloads.stopDownloads();
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    fm.resetFavoriteMembershipForTest();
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

  group('pass4 P1 #2: Favourite delete workflow locks source and session', () {
    testWidgets(
      'mid-batch delete aborts on host switch without touching new host and refuses stale callbacks after A->B->A',
      (tester) async {
        await initTestEnv(tester, 'batch_delete_host_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_a');
        await store.writeCookie(_originB, 'MPIC_AUTH=fixture_tok_b');

        final deleteCalls = <String>[];
        final firstDeleteCompleter = Completer<http.Response>();
        var firstDeleteHeld = false;

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            final isOriginB = request.url.origin == _originB;
            final user = isOriginB ? 'UserB' : 'UserA';
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml(user));
            }
            if (request.url.path.startsWith('/users-fav_del-aid-')) {
              deleteCalls.add('${request.url.origin}:${request.url.path}');
              if (!isOriginB &&
                  request.url.path == '/users-fav_del-aid-101.html' &&
                  !firstDeleteHeld) {
                firstDeleteHeld = true;
                return firstDeleteCompleter.future;
              }
              return _utf8Html('{"ret": true}');
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: user,
                  folders: isOriginB
                      ? const [(id: 88, name: '99')]
                      : const [(id: 42, name: '1')],
                  items: isOriginB
                      ? const [(comicId: 201, favId: 901, title: '乙源收藏-1')]
                      : const [
                          (comicId: 1, favId: 101, title: '甲源收藏-1'),
                          (comicId: 2, favId: 102, title: '甲源收藏-2'),
                        ],
                ),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(
          tester,
          () => find.text('甲源收藏-1').evaluate().isNotEmpty,
        );

        final stalePagerDelete = tester
            .widget<ComicPager>(find.byType(ComicPager))
            .onDeleteItems!;

        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('移除收藏'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(tester, () => firstDeleteHeld);

        // Switch host while item 101 delete is still in-flight.
        await runRealAsync<void>(
          tester,
          () => host_config.applyHostSelection(_originB, isCustom: false),
        );
        await pumpUntil(
          tester,
          () =>
              host_config.host == _originB &&
              find.text('乙源收藏-1').evaluate().isNotEmpty,
        );

        firstDeleteCompleter.complete(_utf8Html('{"ret": true}'));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        expect(
          deleteCalls,
          equals(<String>['$_originA:/users-fav_del-aid-101.html']),
        );
        expect(find.text('乙源收藏-1'), findsOneWidget);
        expect(find.textContaining('删除失败'), findsNothing);
        expect(find.textContaining('移除收藏失败'), findsNothing);
        expect(find.textContaining('项失败已保留'), findsNothing);
        expect(find.textContaining('已删除'), findsNothing);
        expect(find.textContaining('已移除'), findsNothing);

        // Switching back A -> B -> A must still refuse stale pager delete callbacks.
        await runRealAsync<void>(
          tester,
          () => host_config.applyHostSelection(_originA, isCustom: false),
        );
        await pumpUntil(
          tester,
          () =>
              host_config.host == _originA &&
              login_state.loginState == login_state.LoginState.success &&
              find.text('甲源收藏-1').evaluate().isNotEmpty,
        );

        final staleResult = await runRealAsync<ComicDeleteResult>(
          tester,
          () => stalePagerDelete(const <ComicSimple>[
            ComicSimple(id: 1, cover: '', title: '甲源收藏-1', favouriteId: 101),
            ComicSimple(id: 2, cover: '', title: '甲源收藏-2', favouriteId: 102),
          ]),
        );
        expect(staleResult.removed, isEmpty);
        expect(staleResult.failed, isEmpty);
        expect(
          staleResult.lastError,
          isA<account.AccountSessionChangedException>(),
        );
        expect(deleteCalls, hasLength(1));
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'refuses stale confirmation and aborts mid-batch delete across same-host account switch',
      (tester) async {
        await initTestEnv(tester, 'batch_delete_account_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_user_a');

        final deleteCalls = <String>[];
        final holdUserBDelete = Completer<http.Response>();
        var userBDeleteHeld = false;

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            final cookie = request.headers['Cookie'] ?? '';
            final isUserB = cookie.contains('fixture_tok_user_b');
            final user = isUserB ? 'UserB' : 'UserA';
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml(user));
            }
            if (request.url.path.startsWith('/users-fav_del-aid-')) {
              deleteCalls.add('$user:${request.url.path}');
              if (isUserB &&
                  request.url.path == '/users-fav_del-aid-301.html' &&
                  !userBDeleteHeld) {
                userBDeleteHeld = true;
                return holdUserBDelete.future;
              }
              return _utf8Html('{"ret": true}');
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: user,
                  folders: const [(id: 42, name: '1')],
                  items: isUserB
                      ? const [
                          (comicId: 31, favId: 301, title: '乙账号收藏-1'),
                          (comicId: 32, favId: 302, title: '乙账号收藏-2'),
                        ]
                      : const [
                          (comicId: 21, favId: 201, title: '甲账号收藏-1'),
                          (comicId: 22, favId: 202, title: '甲账号收藏-2'),
                        ],
                ),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(
          tester,
          () => find.text('甲账号收藏-1').evaluate().isNotEmpty,
        );

        // Open batch delete confirmation, then switch account on same host before confirming.
        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('移除收藏'));
        await tester.pumpAndSettle();

        await runRealAsync<void>(tester, () async {
          await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_user_b');
          await login_state.reloadLogin();
        });
        await pumpUntil(
          tester,
          () =>
              login_state.loginUserInfo?.nicename == 'UserB' &&
              find.text('乙账号收藏-1').evaluate().isNotEmpty,
        );

        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
        expect(deleteCalls, isEmpty);

        // Start batch delete on UserB, then switch back to UserA mid-batch -> 302 never sent.
        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('移除收藏'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(tester, () => userBDeleteHeld);

        await runRealAsync<void>(tester, () async {
          await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_user_a');
          await login_state.reloadLogin();
        });
        await pumpUntil(
          tester,
          () =>
              login_state.loginUserInfo?.nicename == 'UserA' &&
              find.text('甲账号收藏-1').evaluate().isNotEmpty,
        );

        holdUserBDelete.complete(_utf8Html('{"ret": true}'));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        expect(
          deleteCalls,
          equals(<String>['UserB:/users-fav_del-aid-301.html']),
        );
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );
  });

  group('pass4 P2 #4: Dialog live invalidation and non-blocking active writes', () {
    testWidgets(
      'open partition selector sheet refreshes immediately on host switch and refuses stale options',
      (tester) async {
        await initTestEnv(tester, 'picker_live_invalidate_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_a');
        await store.writeCookie(_originB, 'MPIC_AUTH=fixture_tok_b');

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            final isOriginB = request.url.origin == _originB;
            final user = isOriginB ? 'UserB' : 'UserA';
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml(user));
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: user,
                  folders: isOriginB
                      ? const [(id: 88, name: '99')]
                      : const [(id: 42, name: '1')],
                  items: isOriginB
                      ? const [(comicId: 201, favId: 901, title: '乙源本')]
                      : const [(comicId: 101, favId: 801, title: '甲源本')],
                ),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(tester, () => find.text('甲源本').evaluate().isNotEmpty);

        // Open selector sheet after folders are already loaded (no in-flight future).
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await pumpUntil(
          tester,
          () => find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.text('1'),
              )
              .evaluate()
              .isNotEmpty,
        );
        final sheet = find.byType(BottomSheet);
        await settleRouteTransition(tester);
        expect(
          find.descendant(of: sheet, matching: find.text('全部')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('1')),
          findsOneWidget,
        );

        // Switch host while selector sheet is open -> updates immediately in-place.
        await runRealAsync<void>(
          tester,
          () => host_config.applyHostSelection(_originB, isCustom: false),
        );
        await pumpUntil(
          tester,
          () => find
              .descendant(of: sheet, matching: find.text('当前分流或账号已切换，请关闭后重试'))
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('1')),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('全部')),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('关闭')),
          findsOneWidget,
        );

        await tester.tap(find.descendant(of: sheet, matching: find.text('关闭')));
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);

        // Reopening selector sheet now reflects Origin B's folder "99".
        await pumpUntil(
          tester,
          () =>
              host_config.host == _originB &&
              login_state.loginState == login_state.LoginState.success &&
              find.text('乙源本').evaluate().isNotEmpty,
        );
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await pumpUntil(
          tester,
          () => find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.text('99'),
              )
              .evaluate()
              .isNotEmpty,
        );
        await settleRouteTransition(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('全部'),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'manage sheet disables concurrent taps during active write, still allows closing, and refreshes parent after write finishes',
      (tester) async {
        await initTestEnv(tester, 'manage_active_write_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_write');

        var createSubmitted = false;
        var createCount = 0;
        var created2026 = false;
        final createCompleter = Completer<http.Response>();

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml('WriteUser'));
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: 'WriteUser',
                  folders: [
                    const (id: 42, name: '1'),
                    if (created2026) const (id: 77, name: '2026'),
                  ],
                  items: const [(comicId: 1, favId: 101, title: '书架本')],
                ),
              );
            }
            if (request.url.path == '/users-fav_class.html') {
              return _utf8Html(_managePartitionsFormHtml);
            }
            if (request.url.path == '/users-fav_class_add.html' &&
                request.method == 'POST') {
              createCount++;
              createSubmitted = true;
              return createCompleter.future;
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(tester, () => find.text('书架本').evaluate().isNotEmpty);

        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await pumpUntil(
          tester,
          () => find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.text('1'),
              )
              .evaluate()
              .isNotEmpty,
        );
        final sheet = find.byType(BottomSheet);
        await settleRouteTransition(tester);

        await tester.tap(
          find.descendant(of: sheet, matching: find.text('新建收藏夹')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          '2026',
        );
        await tester.tap(find.text('确认'));
        await pumpUntil(tester, () => createSubmitted);
        // Popping the name dialog resolves _create before the dialog's exit
        // animation ends; settle it so the next check only sees new dialogs.
        await settleRouteTransition(tester);
        expect(find.byType(AlertDialog), findsNothing);

        // Active write shows progress indicator and disables concurrent actions.
        expect(find.byKey(favouriteManageWriteProgressKey), findsOneWidget);
        await tester.tap(
          find.descendant(of: sheet, matching: find.text('新建收藏夹')),
        );
        await settleRouteTransition(tester);
        expect(find.byType(AlertDialog), findsNothing);
        await tester.tap(find.descendant(of: sheet, matching: find.text('1')));
        await tester.pump();
        expect(find.byType(BottomSheet), findsOneWidget);
        expect(createCount, 1);

        // Close button remains usable (never permanently blocks back/close).
        await tester.tap(
          find.descendant(of: sheet, matching: find.byIcon(Icons.close)),
        );
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);

        // Complete write after sheet closed -> parent refreshes and shows "2026".
        created2026 = true;
        createCompleter.complete(_utf8Html('{"ret": true}'));
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await pumpUntil(
          tester,
          () => find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.text('2026'),
              )
              .evaluate()
              .isNotEmpty,
        );
        await settleRouteTransition(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('全部'),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'manage sheet inner delete confirmation dialog invalidates on host switch without mutating',
      (tester) async {
        await initTestEnv(tester, 'manage_dialog_host_switch_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_a');
        await store.writeCookie(_originB, 'MPIC_AUTH=fixture_tok_b');

        var mutationCalls = 0;
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.method != 'GET' ||
                request.url.path.contains('fav_class_del')) {
              mutationCalls++;
            }
            final isOriginB = request.url.origin == _originB;
            final user = isOriginB ? 'UserB' : 'UserA';
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml(user));
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: user,
                  folders: isOriginB
                      ? const [(id: 88, name: '99')]
                      : const [(id: 42, name: '1')],
                  items: const [(comicId: 1, favId: 101, title: '书架本')],
                ),
              );
            }
            if (request.url.path == '/users-fav_class.html') {
              return _utf8Html(_managePartitionsFormHtml);
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(tester, () => find.text('书架本').evaluate().isNotEmpty);

        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await pumpUntil(
          tester,
          () => find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.text('1'),
              )
              .evaluate()
              .isNotEmpty,
        );
        final sheet = find.byType(BottomSheet);

        // Fast fixture data renders before the sheet finishes sliding in; let
        // the entrance finish so the menu tap lands on-screen.
        await settleRouteTransition(tester);

        // Open delete confirmation dialog for folder "1".
        await tester.tap(
          find.descendant(of: sheet, matching: find.byIcon(Icons.more_vert)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除收藏夹'));
        await tester.pumpAndSettle();
        final confirmDialog = find.byType(SimpleDialog);
        expect(
          find.descendant(of: confirmDialog, matching: find.text('删除')),
          findsOneWidget,
        );

        // Switch host while delete confirmation dialog is open -> invalidates live.
        await runRealAsync<void>(
          tester,
          () => host_config.applyHostSelection(_originB, isCustom: false),
        );
        await pumpUntil(
          tester,
          () => find
              .descendant(
                of: confirmDialog,
                matching: find.text('当前分流或账号已切换，请关闭后重试'),
              )
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.descendant(of: confirmDialog, matching: find.text('删除')),
          findsNothing,
        );
        await tester.tap(
          find.descendant(of: confirmDialog, matching: find.text('关闭')),
        );
        await tester.pumpAndSettle();

        // Underlying manage sheet is also invalidated and safely closable.
        expect(
          find.descendant(of: sheet, matching: find.text('当前分流或账号已切换，请关闭后重试')),
          findsOneWidget,
        );
        await tester.tap(
          find.descendant(of: sheet, matching: find.byIcon(Icons.close)),
        );
        await tester.pumpAndSettle();

        expect(mutationCalls, 0);
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );
  });

  group('session token guard: same-name replacement in-flight', () {
    testWidgets(
      'same-name replacement before confirmation and mid-batch discards stale writes and refreshes once',
      (tester) async {
        await initTestEnv(tester, 'same_name_inflight_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_same_a');

        final deleteCalls = <String>[];
        var deletePartitionCalls = 0;
        var bReloadChecks = 0;
        var cReloadChecks = 0;
        var countBReloads = false;
        var countCReloads = false;
        final holdFirstDelete = Completer<http.Response>();
        var firstDeleteHeld = false;

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            final cookie = request.headers['Cookie'] ?? '';
            final isC = cookie.contains('fixture_same_c');
            final isB = cookie.contains('fixture_same_b');
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              if (isB && countBReloads) bReloadChecks++;
              if (isC && countCReloads) cReloadChecks++;
              return _utf8Html(_userCenterHtml('SameName'));
            }
            if (request.url.path.contains('fav_class_del')) {
              deletePartitionCalls++;
              return _utf8Html('{"ret": true}');
            }
            if (request.url.path.startsWith('/users-fav_del-aid-')) {
              final tag = isC ? 'C' : (isB ? 'B' : 'A');
              deleteCalls.add('$tag:${request.url.path}');
              if (isB &&
                  request.url.path == '/users-fav_del-aid-301.html' &&
                  !firstDeleteHeld) {
                firstDeleteHeld = true;
                return holdFirstDelete.future;
              }
              return _utf8Html('{"ret": true}');
            }
            if (request.url.path == '/users-fav_class.html') {
              return _utf8Html(_managePartitionsFormHtml);
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: 'SameName',
                  folders: isC
                      ? const [(id: 99, name: '3')]
                      : (isB
                            ? const [(id: 77, name: '2026')]
                            : const [(id: 42, name: '1')]),
                  items: isC
                      ? const [(comicId: 41, favId: 401, title: '同名丙收藏-1')]
                      : (isB
                            ? const [
                                (comicId: 31, favId: 301, title: '同名乙收藏-1'),
                                (comicId: 32, favId: 302, title: '同名乙收藏-2'),
                              ]
                            : const [
                                (comicId: 21, favId: 201, title: '同名甲收藏-1'),
                                (comicId: 22, favId: 202, title: '同名甲收藏-2'),
                              ]),
                ),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());
        final tokenA = login_state.loginSessionToken;
        final versionA = login_state.loginSessionVersion;
        expect(tokenA, isNotNull);

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(
          tester,
          () => find.text('同名甲收藏-1').evaluate().isNotEmpty,
        );

        // Open delete-folder confirmation, then replace with same-name account B via setCookies.
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await pumpUntil(
          tester,
          () => find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.text('1'),
              )
              .evaluate()
              .isNotEmpty,
        );
        final sheet = find.byType(BottomSheet);
        await settleRouteTransition(tester);
        await tester.tap(
          find.descendant(of: sheet, matching: find.byIcon(Icons.more_vert)),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除收藏夹'));
        await tester.pumpAndSettle();
        final confirmDialog = find.byType(SimpleDialog);

        await runRealAsync<void>(
          tester,
          () => service.setCookies(
            host: _originA,
            cookie: 'MPIC_AUTH=fixture_same_b',
          ),
        );
        countBReloads = true;

        // Tapping confirm refuses stale write and triggers a single refresh.
        await tester.tap(
          find.descendant(of: confirmDialog, matching: find.text('删除')),
        );
        await pumpUntil(
          tester,
          () => find
              .descendant(
                of: confirmDialog,
                matching: find.text('当前分流或账号已切换，请关闭后重试'),
              )
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(
          find.descendant(of: confirmDialog, matching: find.text('关闭')),
        );
        await settleRouteTransition(tester);
        await tester.tap(
          find.descendant(of: sheet, matching: find.byIcon(Icons.close)),
        );
        await settleRouteTransition(tester);

        await pumpUntil(
          tester,
          () => find.text('同名乙收藏-1').evaluate().isNotEmpty,
        );
        expect(deletePartitionCalls, 0);
        expect(bReloadChecks, 1);
        expect(login_state.loginUserInfo?.nicename, 'SameName');
        expect(login_state.loginSessionVersion, greaterThan(versionA));
        expect(login_state.loginSessionToken, isNot(equals(tokenA)));

        // Verify numeric folder updated to B's "2026" and A's "1" is gone.
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await pumpUntil(
          tester,
          () => find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.text('2026'),
              )
              .evaluate()
              .isNotEmpty,
        );
        await settleRouteTransition(tester);
        expect(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('1'),
          ),
          findsNothing,
        );
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('全部'),
          ),
        );
        await settleRouteTransition(tester);

        // Start batch delete on B, then replace with same-name account C mid-batch.
        final tokenB = login_state.loginSessionToken;
        final versionB = login_state.loginSessionVersion;
        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('移除收藏'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(tester, () => firstDeleteHeld);

        await runRealAsync<void>(
          tester,
          () => service.setCookies(
            host: _originA,
            cookie: 'MPIC_AUTH=fixture_same_c',
          ),
        );
        countCReloads = true;
        holdFirstDelete.complete(_utf8Html('{"ret": true}'));

        await pumpUntil(
          tester,
          () => find.text('同名丙收藏-1').evaluate().isNotEmpty,
        );
        expect(deleteCalls, equals(<String>['B:/users-fav_del-aid-301.html']));
        expect(cReloadChecks, 1);
        expect(login_state.loginUserInfo?.nicename, 'SameName');
        expect(login_state.loginSessionVersion, greaterThan(versionB));
        expect(login_state.loginSessionToken, isNot(equals(tokenB)));
        expect(find.text('同名乙收藏-1'), findsNothing);
        expect(find.textContaining('删除失败'), findsNothing);
        expect(find.textContaining('移除收藏失败'), findsNothing);
        expect(find.textContaining('项失败已保留'), findsNothing);
        expect(find.textContaining('已删除'), findsNothing);
        expect(find.textContaining('已移除'), findsNothing);
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'concurrent in-flight shelf reads discard stale same-name data and refresh once',
      (tester) async {
        await initTestEnv(tester, 'same_name_read_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_read_a');

        final holdStaleFav = Completer<void>();
        var staleFavRequests = 0;
        var bReloadChecks = 0;
        var countBReloads = false;

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            final cookie = request.headers['Cookie'] ?? '';
            final isB = cookie.contains('fixture_read_b');
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              if (isB && countBReloads) bReloadChecks++;
              return _utf8Html(_userCenterHtml('SameName'));
            }
            if (request.url.path == '/users-users_fav.html') {
              if (!isB) {
                staleFavRequests++;
                await holdStaleFav.future;
                return _utf8Html(
                  _favoritesHtml(
                    username: 'SameName',
                    folders: const [(id: 42, name: '1')],
                    items: const [(comicId: 11, favId: 111, title: '旧同名书架本')],
                  ),
                );
              }
              return _utf8Html(
                _favoritesHtml(
                  username: 'SameName',
                  folders: const [(id: 88, name: '99')],
                  items: const [(comicId: 22, favId: 222, title: '新同名书架本')],
                ),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());
        final tokenA = login_state.loginSessionToken;
        final versionA = login_state.loginSessionVersion;

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(tester, () => staleFavRequests >= 2);

        await runRealAsync<void>(
          tester,
          () => service.setCookies(
            host: _originA,
            cookie: 'MPIC_AUTH=fixture_read_b',
          ),
        );
        countBReloads = true;
        holdStaleFav.complete();

        await pumpUntil(
          tester,
          () => find.text('新同名书架本').evaluate().isNotEmpty,
        );
        expect(find.text('旧同名书架本'), findsNothing);
        expect(bReloadChecks, 1);
        expect(login_state.loginUserInfo?.nicename, 'SameName');
        expect(login_state.loginSessionVersion, greaterThan(versionA));
        expect(login_state.loginSessionToken, isNot(equals(tokenA)));
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );
  });

  group(
    'login failure copy distinguishes storage failure from network error',
    () {
      testWidgets(
        'shows storage-preserved copy on AccountStorageException and network copy on network failure',
        (tester) async {
          await initTestEnv(tester, 'login_fail_copy_');
          final store = _MemorySessionStore();
          await store.writeCookie(_originA, 'MPIC_AUTH=fixture_storage_copy');
          store.failReads = true;

          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              throw const SocketException('Simulated offline mirror');
            }),
          );
          account.configureAccountServiceForTest(service);
          await runRealAsync<void>(tester, () => login_state.initLogin());
          expect(login_state.loginState, login_state.LoginState.fail);
          expect(login_state.lastLoginFailureStage, isNull);

          await tester.pumpWidget(
            const MaterialApp(home: FavouriteScreen(inMainTab: true)),
          );
          await pumpUntil(
            tester,
            () => find.text('登录态校验失败').evaluate().isNotEmpty,
          );
          expect(find.textContaining('本机会话存储读写失败'), findsOneWidget);
          expect(find.textContaining('已有登录信息已保留'), findsOneWidget);
          expect(find.textContaining('当前网络或站点不可达'), findsNothing);
          expect(find.byKey(favouriteHistoryEntryKey), findsOneWidget);
          expect(find.byKey(favouriteDownloadsEntryKey), findsOneWidget);

          // Once local storage recovers, a network error reports network copy.
          store.failReads = false;
          await runRealAsync<void>(tester, () => login_state.reloadLogin());
          expect(login_state.loginState, login_state.LoginState.fail);
          expect(
            login_state.lastLoginFailureStage,
            account.AccountFailureStage.networkError,
          );
          await pumpUntil(
            tester,
            () => find.textContaining('当前网络或站点不可达').evaluate().isNotEmpty,
          );
          expect(find.textContaining('本机会话存储读写失败'), findsNothing);
          expect(tester.takeException(), isNull);
          await unmountAndDrain(tester);
        },
      );
    },
  );

  group('batch move session isolation and filter reset on host switch', () {
    testWidgets(
      'aborts remaining move items immediately on host switch without deleting stale item or touching new host, and clears local filter',
      (tester) async {
        await initTestEnv(tester, 'move_session_abort_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_move_a');
        await store.writeCookie(_originB, 'MPIC_AUTH=fixture_move_b');

        final firstSaveStarted = Completer<void>();
        final releaseFirstSave = Completer<http.Response>();
        final writesOnA = <String>[];
        final writesOnB = <String>[];

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            final origin = '${request.url.scheme}://${request.url.host}';
            final path = request.url.path;
            final isA = origin == _originA;
            if (path == '/users-login.html' || path == '/users.html') {
              return _utf8Html(_userCenterHtml(isA ? 'UserA' : 'UserB'));
            }
            if (path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: isA ? 'UserA' : 'UserB',
                  folders: isA
                      ? const [(id: 11, name: '源夹A'), (id: 22, name: '目标夹A')]
                      : const [(id: 33, name: '源夹B')],
                  items: isA
                      ? const [
                          (comicId: 301, favId: 9301, title: '甲源本1'),
                          (comicId: 302, favId: 9302, title: '甲源本2'),
                        ]
                      : const [(comicId: 401, favId: 9401, title: '乙源本1')],
                ),
              );
            }
            if (path == '/users-users_fav-c-11.html' && isA) {
              return _utf8Html(
                _favoritesHtml(
                  username: 'UserA',
                  folders: const [
                    (id: 11, name: '源夹A'),
                    (id: 22, name: '目标夹A'),
                  ],
                  items: const [
                    (comicId: 301, favId: 9301, title: '甲源本1'),
                    (comicId: 302, favId: 9302, title: '甲源本2'),
                  ],
                ),
              );
            }
            final saveMatch = RegExp(
              r'^/users-save_fav-id-(\d+)\.html$',
            ).firstMatch(path);
            if (saveMatch != null) {
              if (request.method == 'GET') {
                return _utf8Html('{"ret": false}', statusCode: 405);
              }
              final comicId = int.parse(saveMatch.group(1)!);
              (isA ? writesOnA : writesOnB).add('SAVE:$comicId');
              if (isA && comicId == 301 && !firstSaveStarted.isCompleted) {
                firstSaveStarted.complete();
                return releaseFirstSave.future;
              }
              return _utf8Html('{"ret": true}');
            }
            final delMatch = RegExp(
              r'^/users-fav_del-aid-(\d+)\.html$',
            ).firstMatch(path);
            if (delMatch != null) {
              final favId = int.parse(delMatch.group(1)!);
              (isA ? writesOnA : writesOnB).add('DEL:$favId');
              return _utf8Html('{"ret": true}');
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(tester, () => find.text('甲源本1').evaluate().isNotEmpty);

        // Switch to folder 11 and set a local filter before selecting.
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('源夹A'),
          ),
        );
        await pumpUntil(tester, () => find.text('甲源本2').evaluate().isNotEmpty);
        await tester.pumpAndSettle();

        await tester.enterText(find.byKey(favouriteFilterInputKey), '甲源本');
        await tester.pump();
        expect(find.byKey(favouriteFilterClearButtonKey), findsOneWidget);

        // Start batch move of both items to folder 22.
        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全选'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(comicPagerMoveActionKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(favoriteFolderOptionKey(22)));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(favoriteFolderConfirmButtonKey));
        await pumpUntil(tester, () => firstSaveStarted.isCompleted);

        // Switch host while first item's save is in flight.
        await runRealAsync<void>(
          tester,
          () => host_config.applyHostSelection(_originB, isCustom: false),
        );
        releaseFirstSave.complete(_utf8Html('{"ret": true}'));

        await pumpUntil(tester, () => find.text('乙源本1').evaluate().isNotEmpty);
        await tester.pumpAndSettle();

        // Item 301 must NOT be deleted after host switch, item 302 must NOT be saved/deleted,
        // origin B must receive zero writes, and the local filter must be cleared.
        expect(writesOnA, equals(<String>['SAVE:301']));
        expect(writesOnB, isEmpty);
        expect(find.byKey(favouriteFilterClearButtonKey), findsNothing);
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );
  });

  group('FavouriteScreen batch download loaded items', () {
    testWidgets(
      'downloads loaded favorites via shared helper without remote writes and rejects stale capture after host switch',
      (tester) async {
        await initTestEnv(tester, 'fav_batch_download_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_a');
        await store.writeCookie(_originB, 'MPIC_AUTH=fixture_tok_b');
        final remoteWrites = <String>[];

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            final isA = request.url.origin == _originA;
            final path = request.url.path;
            if (path == '/users-login.html' || path == '/users.html') {
              return _utf8Html(_userCenterHtml(isA ? 'UserA' : 'UserB'));
            }
            if (path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: isA ? 'UserA' : 'UserB',
                  folders: const [(id: 11, name: '常用夹')],
                  items: isA
                      ? const [
                          (comicId: 401, favId: 9401, title: '收藏作品A1'),
                          (comicId: 402, favId: 9402, title: '收藏作品A2'),
                        ]
                      : const [(comicId: 501, favId: 9501, title: '收藏作品B1')],
                ),
              );
            }
            if (path.contains('fav_del') || path.contains('save_fav')) {
              remoteWrites.add('${request.method} $path');
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        final pushed = <List<ComicSimple>>[];
        final policy =
            FeedNetworkPolicy.forTesting(
                loadProperty: () async => '',
                saveProperty: (_) async {},
                monitorNetwork: false,
              )
              ..setDownloadOnlyWifi(false)
              ..debugSetKind(FeedNetworkKind.wifi);

        await tester.pumpWidget(
          MaterialApp(
            home: FavouriteScreen(
              inMainTab: true,
              batchDownloadStatusLookupForTest: (_) async => const <int, int>{
                401: downloads.downloadStatusSuccess,
              },
              batchDownloadPusherForTest: (list) async => pushed.add(list),
              networkPolicyForTest: policy,
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.text('收藏作品A1').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();

        // Partition selector key remains intact.
        expect(find.byKey(favouritePartitionSelectorKey), findsOneWidget);

        // Open more menu -> 下载当前已加载作品
        await tester.tap(find.byKey(favouriteShareMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(favouriteDownloadLoadedMenuKey), findsOneWidget);
        await tester.tap(find.byKey(favouriteDownloadLoadedMenuKey));
        await tester.pumpAndSettle();

        expect(find.byKey(batchDownloadConfirmDialogKey), findsOneWidget);
        expect(find.text('将加入下载队列：1 部作品'), findsOneWidget);
        expect(find.text('已跳过：1 部（已下载或在下载队列中）'), findsOneWidget);
        await tester.tap(find.byKey(batchDownloadConfirmButtonKey));
        await tester.pumpAndSettle();

        expect(pushed, hasLength(1));
        expect(pushed.single.map((c) => c.id).toList(), <int>[402]);
        expect(remoteWrites, isEmpty);

        // Open menu on origin A, switch host to origin B before selecting -> stale capture rejected.
        await tester.tap(find.byKey(favouriteShareMenuButtonKey));
        await tester.pumpAndSettle();
        await runRealAsync<void>(
          tester,
          () => host_config.applyHostSelection(_originB, isCustom: false),
        );
        await tester.tap(find.byKey(favouriteDownloadLoadedMenuKey));
        await tester.pumpAndSettle();

        expect(find.byKey(batchDownloadConfirmDialogKey), findsNothing);
        expect(pushed, hasLength(1));
        expect(remoteWrites, isEmpty);
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );
  });
}
