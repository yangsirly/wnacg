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

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids real network access');
  }
}

class _MemorySessionStore implements account.SessionStore {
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
  required String comicTitle,
  int comicId = 77001,
  bool includePaginationTrap = true,
  bool includeManageLink = true,
}) {
  final folderLinks = folders
      .map((f) => '<a href="/users-users_fav-c-${f.id}.html">${f.name}</a>')
      .join('\n');
  final manageLink = includeManageLink
      ? '<a href="/users-fav_class.html">收藏夹管理</a>'
      : '';
  final paginator = includePaginationTrap
      ? '<div class="paginator"><a href="/users-users_fav-c-99-page-2.html">2</a></div>'
      : '<div class="paginator"><span class="thispage">1</span></div>';
  return '''
<!doctype html>
<html>
  <body>
    <div class="user_name">$username</div>
    <a href="/users-logout.html">退出登錄</a>
    <div class="fav_sidebar">
      <a href="/users-users_fav.html">全部</a>
      $folderLinks
      $manageLink
    </div>
    <ul class="fav_list">
      <li class="gallary_item">
        <a href="/photos-index-aid-$comicId.html" title="$comicTitle">$comicTitle</a>
        <a href="/users-fav_del-aid-88001.html">删除</a>
      </li>
    </ul>
    $paginator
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
      () => Directory.systemTemp.createTemp('wnacg_fav_folders_$suffix'),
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

  group('N-02: Digit-only shelf folder names consistent in manage and select', () {
    testWidgets(
      'manage sheet shows digit-only folders, excludes pagination trap, keeps created numeric folder visible, and avoids redundant refetch',
      (tester) async {
        await initTestEnv(tester, 'n02_numeric_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_n02');

        final createdNames = <String>[];
        var favRootGets = 0;
        var numericFolderGets = 0;

        List<({int id, String name})> currentFolders() => [
          (id: 21, name: '常规书架'),
          (id: 42, name: '1'),
          if (createdNames.contains('2026')) (id: 77, name: '2026'),
        ];

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml('FixtureReader'));
            }
            if (request.url.path == '/users-users_fav.html' &&
                request.method == 'GET') {
              favRootGets++;
              return _utf8Html(
                _favoritesHtml(
                  username: 'FixtureReader',
                  folders: currentFolders(),
                  comicTitle: '全部示例本',
                ),
              );
            }
            if (request.url.path == '/users-users_fav-c-42.html' &&
                request.method == 'GET') {
              numericFolderGets++;
              // Single-page folder: a page-2 link here would make the pager
              // legitimately prefetch page 2 (another root + c-42 GET), which
              // is not the post-close partition refetch this test guards.
              return _utf8Html(
                _favoritesHtml(
                  username: 'FixtureReader',
                  folders: currentFolders(),
                  comicTitle: '数字书架示例本-42',
                  comicId: 77042,
                  includePaginationTrap: false,
                ),
              );
            }
            if (request.url.path == '/users-fav_class.html' &&
                request.method == 'GET') {
              return _utf8Html(_managePartitionsFormHtml);
            }
            if (request.url.path == '/users-fav_class_add.html' &&
                request.method == 'POST') {
              final name = request.bodyFields['class_name'] ?? '';
              createdNames.add(name);
              return _utf8Html('{"ret": true}');
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());
        expect(login_state.loginState, login_state.LoginState.success);

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(tester, () => find.text('全部示例本').evaluate().isNotEmpty);

        // Unified top-bar selector opens bottom sheet with digit-only "1"
        // and excludes pagination "2" (no separate manage button).
        expect(
          find.byKey(const Key('FAVOURITE_PARTITION_MANAGE_BUTTON')),
          findsNothing,
        );
        expect(find.byKey(favouritePartitionSelectorKey), findsOneWidget);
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
          find.descendant(of: sheet, matching: find.text('常规书架')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('1')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('2')),
          findsNothing,
        );
        expect(createdNames, isEmpty);

        // Creating digit-only folder "2026" keeps it visible in manage sheet.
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
        await pumpUntil(
          tester,
          () => find
              .descendant(of: sheet, matching: find.text('2026'))
              .evaluate()
              .isNotEmpty,
        );
        expect(createdNames, equals(<String>['2026']));
        expect(
          find.descendant(of: sheet, matching: find.text('1')),
          findsOneWidget,
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();

        // Selecting "1" switches directly without an extra post-close partition GET.
        final favGetsBeforeSelect = favRootGets;
        await tester.tap(find.descendant(of: sheet, matching: find.text('1')));
        await pumpUntil(
          tester,
          () => find.text('数字书架示例本-42').evaluate().isNotEmpty,
        );
        expect(numericFolderGets, 1);
        expect(favRootGets - favGetsBeforeSelect, 1);
        expect(
          find.descendant(
            of: find.byKey(favouritePartitionSelectorKey),
            matching: find.text('1'),
          ),
          findsOneWidget,
        );

        // Selector already has newly created "2026" synced with zero extra GET.
        final favGetsBeforeReopen = favRootGets;
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await tester.pumpAndSettle();
        expect(favRootGets, favGetsBeforeReopen);
        expect(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('2026'),
          ),
          findsOneWidget,
        );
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
  });

  group('N-05: Fetch failure feedback, graceful retry, and empty distinction', () {
    testWidgets(
      'select dialog reports fetch failure, keeps All usable, retries cleanly, and never mutates',
      (tester) async {
        await initTestEnv(tester, 'n05_select_fail_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_n05a');

        var failFavorites = true;
        var favRootGets = 0;
        var mutationCalls = 0;

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.method != 'GET') {
              mutationCalls++;
            }
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml('FixtureReader'));
            }
            if (request.url.path == '/users-users_fav.html') {
              favRootGets++;
              if (failFavorites) {
                throw const SocketException('Simulated offline failure');
              }
              return _utf8Html(
                _favoritesHtml(
                  username: 'FixtureReader',
                  folders: const [(id: 42, name: '1')],
                  comicTitle: '恢复后全部示例本',
                ),
              );
            }
            if (request.url.path == '/users-users_fav-c-42.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: 'FixtureReader',
                  folders: const [(id: 42, name: '1')],
                  comicTitle: '恢复后数字书架本',
                  comicId: 77043,
                ),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());
        expect(login_state.loginState, login_state.LoginState.success);

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(tester, () => favRootGets >= 1);

        // Open selector while partition load failed -> clear failure feedback + retry, NOT empty.
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await pumpUntil(
          tester,
          () => find.byKey(favouriteManageRetryButtonKey).evaluate().isNotEmpty,
        );
        await settleRouteTransition(tester);
        final sheet = find.byType(BottomSheet);
        expect(
          find.byKey(const Key('FAVOURITE_PARTITION_RETRY_BUTTON')),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('全部')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('加载收藏夹失败，可稍后重试')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('暂无自定义收藏夹')),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('新建收藏夹')),
          findsNothing,
        );
        expect(mutationCalls, 0);

        // "全部" remains selectable even when partition fetch failed.
        await tester.tap(find.descendant(of: sheet, matching: find.text('全部')));
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsNothing);

        // Reopening while failed does not fire surprise background requests.
        final getsBeforeReopen = favRootGets;
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await settleRouteTransition(tester);
        expect(favRootGets, getsBeforeReopen);
        expect(find.byKey(favouriteManageRetryButtonKey), findsOneWidget);

        // Recover network and tap manual Retry -> digit-only "1" appears and is selectable.
        failFavorites = false;
        await tester.tap(find.byKey(favouriteManageRetryButtonKey));
        await pumpUntil(
          tester,
          () => find
              .descendant(of: sheet, matching: find.text('1'))
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('加载收藏夹失败，可稍后重试')),
          findsNothing,
        );
        expect(find.byKey(favouriteManageRetryButtonKey), findsNothing);
        expect(mutationCalls, 0);

        await tester.tap(find.descendant(of: sheet, matching: find.text('1')));
        await pumpUntil(
          tester,
          () => find.text('恢复后数字书架本').evaluate().isNotEmpty,
        );
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'distinguishes genuinely empty custom folders from fetch failure in select and manage',
      (tester) async {
        await initTestEnv(tester, 'n05_empty_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_n05b');

        var favRootGets = 0;
        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml('EmptyShelfUser'));
            }
            if (request.url.path == '/users-users_fav.html') {
              favRootGets++;
              return _utf8Html(
                _favoritesHtml(
                  username: 'EmptyShelfUser',
                  folders: const [],
                  comicTitle: '无分组收藏本',
                  includePaginationTrap: false,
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
          () => find.text('无分组收藏本').evaluate().isNotEmpty,
        );

        // Unified selector sheet shows empty-state copy, keeps "新建收藏夹"
        // enabled, and avoids redundant refetch on reopen.
        expect(
          find.byKey(const Key('FAVOURITE_PARTITION_MANAGE_BUTTON')),
          findsNothing,
        );
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await pumpUntil(
          tester,
          () => find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.text('暂无自定义收藏夹'),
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
          find.descendant(of: sheet, matching: find.text('暂无自定义收藏夹')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('新建收藏夹')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('加载收藏夹失败，可稍后重试')),
          findsNothing,
        );
        expect(find.byKey(favouriteManageRetryButtonKey), findsNothing);
        await tester.tap(find.descendant(of: sheet, matching: find.text('全部')));
        await tester.pumpAndSettle();

        final getsBeforeReopen = favRootGets;
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await tester.pumpAndSettle();
        expect(favRootGets, getsBeforeReopen);

        await tester.tap(
          find.descendant(of: sheet, matching: find.byIcon(Icons.close)),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'manage sheet reports fetch failure, hides create until loaded, and recovers on retry',
      (tester) async {
        await initTestEnv(tester, 'n05_manage_fail_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_n05c');

        var failFavorites = true;
        var favRootGets = 0;
        var mutationCalls = 0;

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.method != 'GET') {
              mutationCalls++;
            }
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml('ManageRetryUser'));
            }
            if (request.url.path == '/users-users_fav.html') {
              favRootGets++;
              if (failFavorites) {
                throw const SocketException('Simulated manage sheet offline');
              }
              return _utf8Html(
                _favoritesHtml(
                  username: 'ManageRetryUser',
                  folders: const [(id: 42, name: '1')],
                  comicTitle: '管理恢复本',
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
        await pumpUntil(tester, () => favRootGets >= 1);

        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await pumpUntil(
          tester,
          () => find.byKey(favouriteManageRetryButtonKey).evaluate().isNotEmpty,
        );
        // The fast offline failure renders before the sheet finishes sliding
        // in; let the entrance finish so the retry tap lands on-screen.
        await settleRouteTransition(tester);
        final sheet = find.byType(BottomSheet);
        expect(
          find.descendant(of: sheet, matching: find.text('全部')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('加载收藏夹失败，可稍后重试')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('暂无自定义收藏夹')),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('新建收藏夹')),
          findsNothing,
        );
        expect(mutationCalls, 0);

        failFavorites = false;
        await tester.tap(find.byKey(favouriteManageRetryButtonKey));
        await pumpUntil(
          tester,
          () => find
              .descendant(of: sheet, matching: find.text('1'))
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('新建收藏夹')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('加载收藏夹失败，可稍后重试')),
          findsNothing,
        );
        expect(find.byKey(favouriteManageRetryButtonKey), findsNothing);
        expect(mutationCalls, 0);

        await tester.tap(
          find.descendant(of: sheet, matching: find.byIcon(Icons.close)),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );
  });

  group('Account and host switch isolation for folder manage and select', () {
    testWidgets(
      'ignores stale in-flight manage sheet response and isolates folders across host/account switch',
      (tester) async {
        await initTestEnv(tester, 'host_switch_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_a');
        await store.writeCookie(_originB, 'MPIC_AUTH=fixture_tok_b');

        var holdOriginAManageFav = false;
        var originAManageHeld = false;
        var mutationCalls = 0;
        final staleOriginAResponse = Completer<http.Response>();

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.method != 'GET') {
              mutationCalls++;
            }
            final isOriginB = request.url.origin == _originB;
            final user = isOriginB ? 'UserB' : 'UserA';
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml(user));
            }
            if (request.url.path == '/users-users_fav.html') {
              if (!isOriginB && holdOriginAManageFav) {
                originAManageHeld = true;
                return staleOriginAResponse.future;
              }
              return _utf8Html(
                _favoritesHtml(
                  username: user,
                  folders: isOriginB
                      ? const [(id: 88, name: '99')]
                      : const [(id: 42, name: '1')],
                  comicTitle: isOriginB ? '乙源示例本' : '甲源示例本',
                  comicId: isOriginB ? 88002 : 77002,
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
        await pumpUntil(tester, () => find.text('甲源示例本').evaluate().isNotEmpty);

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
        await settleRouteTransition(tester);

        holdOriginAManageFav = true;
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.byIcon(Icons.refresh),
          ),
        );
        await pumpUntil(tester, () => originAManageHeld);

        // Switch host/account while Origin A manage request is still in-flight.
        await runRealAsync<void>(
          tester,
          () => host_config.applyHostSelection(_originB, isCustom: false),
        );
        await pumpUntil(
          tester,
          () => find.text('当前分流或账号已切换，请关闭后重试').evaluate().isNotEmpty,
        );

        // Stale Origin A response arrives late -> must be dropped completely.
        staleOriginAResponse.complete(
          _utf8Html(
            _favoritesHtml(
              username: 'UserA',
              folders: const [(id: 42, name: '1')],
              comicTitle: '甲源示例本',
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        final sheet = find.byType(BottomSheet);
        expect(
          find.descendant(of: sheet, matching: find.text('当前分流或账号已切换，请关闭后重试')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('1')),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('新建收藏夹')),
          findsNothing,
        );

        await tester.tap(
          find.descendant(of: sheet, matching: find.byIcon(Icons.close)),
        );
        await tester.pumpAndSettle();

        // Main screen now reflects Origin B's digit-only folder "99", never stale "1".
        await pumpUntil(
          tester,
          () =>
              host_config.host == _originB &&
              login_state.loginState == login_state.LoginState.success &&
              find.text('乙源示例本').evaluate().isNotEmpty,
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
        final nextSheet = find.byType(BottomSheet);
        await settleRouteTransition(tester);
        expect(
          find.descendant(of: nextSheet, matching: find.text('99')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: nextSheet, matching: find.text('1')),
          findsNothing,
        );
        expect(mutationCalls, 0);

        await tester.tap(
          find.descendant(of: nextSheet, matching: find.text('全部')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );
  });

  group('Unified top-bar selector, local shortcuts, fast path & CRUD', () {
    testWidgets(
      '320px low-motion: single visible header trigger, single-row local shortcuts, switching, accessible CRUD, and no duplicate or local names',
      (tester) async {
        await initTestEnv(tester, 'unified_320_crud_');
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final semantics = tester.ensureSemantics();
        try {
          final store = _MemorySessionStore();
          await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_unified');

          final folders = <({int id, String name})>[(id: 21, name: '常用夹')];
          var nextFolderId = 66;
          final switchedFolders = <int>[];

          String manageHtml() {
            final forms = folders
                .map(
                  (f) =>
                      '''
    <form action="/users-fav_class_edit-id-${f.id}.html" method="post">
      <input type="hidden" name="csrf" value="fixture_csrf" />
      <input type="hidden" name="id" value="${f.id}" />
      <input type="text" name="class_name" value="${f.name}" />
      <button type="submit">修改</button>
    </form>
    <a href="/users-fav_class_del-id-${f.id}.html">删除分类</a>''',
                )
                .join('\n');
            return '''
<!doctype html>
<html>
  <body>
    <a href="/users-logout.html">退出登錄</a>
    <form action="/users-fav_class_add.html" method="post">
      <input type="hidden" name="csrf" value="fixture_csrf" />
      <input type="text" name="class_name" />
      <button type="submit">新建收藏夹</button>
    </form>
    $forms
  </body>
</html>
''';
          }

          final service = account.AccountService(
            store: store,
            client: MockClient((request) async {
              final path = request.url.path;
              if (path == '/users-login.html' || path == '/users.html') {
                return _utf8Html(_userCenterHtml('UnifiedUser'));
              }
              if (path == '/users-users_fav.html' && request.method == 'GET') {
                return _utf8Html(
                  _favoritesHtml(
                    username: 'UnifiedUser',
                    folders: List.of(folders),
                    comicTitle: '统一书架全部本',
                    includePaginationTrap: false,
                  ),
                );
              }
              final folderMatch = RegExp(
                r'^/users-users_fav-c-(\d+)\.html$',
              ).firstMatch(path);
              if (folderMatch != null && request.method == 'GET') {
                final id = int.parse(folderMatch.group(1)!);
                switchedFolders.add(id);
                return _utf8Html(
                  _favoritesHtml(
                    username: 'UnifiedUser',
                    folders: List.of(folders),
                    comicTitle: '分类作品-$id',
                    comicId: 78000 + id,
                    includePaginationTrap: false,
                  ),
                );
              }
              if (path == '/users-fav_class.html' && request.method == 'GET') {
                return _utf8Html(manageHtml());
              }
              if (path == '/users-fav_class_add.html' &&
                  request.method == 'POST') {
                final name = (request.bodyFields['class_name'] ?? '').trim();
                folders.add((id: nextFolderId++, name: name));
                return _utf8Html('{"ret": true}');
              }
              final editMatch = RegExp(
                r'^/users-fav_class_edit-id-(\d+)\.html$',
              ).firstMatch(path);
              if (editMatch != null && request.method == 'POST') {
                final id = int.parse(editMatch.group(1)!);
                final name = (request.bodyFields['class_name'] ?? '').trim();
                final index = folders.indexWhere((f) => f.id == id);
                if (index >= 0) {
                  folders[index] = (id: id, name: name);
                }
                return _utf8Html('{"ret": true}');
              }
              final delMatch = RegExp(
                r'^/users-fav_class_del-id-(\d+)\.html$',
              ).firstMatch(path);
              if (delMatch != null && request.method == 'GET') {
                final id = int.parse(delMatch.group(1)!);
                folders.removeWhere((f) => f.id == id);
                return _utf8Html('{"ret": true}');
              }
              return _utf8Html('not found', statusCode: 404);
            }),
          );
          account.configureAccountServiceForTest(service);
          await runRealAsync<void>(tester, () => login_state.initLogin());

          await tester.pumpWidget(
            MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(disableAnimations: true, accessibleNavigation: true),
                child: child!,
              ),
              home: const FavouriteScreen(inMainTab: true),
            ),
          );
          await pumpUntil(
            tester,
            () => find.text('统一书架全部本').evaluate().isNotEmpty,
          );

          // Single visible header trigger at 320px with accessible label;
          // no duplicate manage button or body folder row.
          final selector = find.byKey(favouritePartitionSelectorKey);
          expect(selector, findsOneWidget);
          expect(
            find.descendant(of: find.byType(AppBar), matching: selector),
            findsOneWidget,
          );
          final rect = tester.getRect(selector);
          expect(rect.width, greaterThan(0));
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(320));
          expect(
            find.byKey(const Key('FAVOURITE_PARTITION_MANAGE_BUTTON')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('FAVOURITE_PARTITION_RETRY_BUTTON')),
            findsNothing,
          );
          expect(find.byTooltip('切换或管理收藏夹：全部'), findsOneWidget);
          expect(find.bySemanticsLabel('切换或管理收藏夹：全部'), findsOneWidget);

          // Single-row local shortcuts without duplicates, and share menu omits
          // legacy reading-lists import item.
          expect(find.byKey(favouriteHistoryEntryKey), findsOneWidget);
          expect(
            find.byKey(favouriteLocalReadingListsEntryKey),
            findsOneWidget,
          );
          expect(find.byKey(favouriteDownloadsEntryKey), findsOneWidget);
          for (final entry in <(Key, String)>[
            (favouriteHistoryEntryKey, '阅读历史'),
            (favouriteLocalReadingListsEntryKey, '我的清单'),
            (favouriteDownloadsEntryKey, '下载'),
          ]) {
            final control = find.byKey(entry.$1);
            expect(control.hitTestable(), findsOneWidget);
            expect(
              find.descendant(of: control, matching: find.text(entry.$2)),
              findsOneWidget,
            );
          }
          final historyRect = tester.getRect(
            find.byKey(favouriteHistoryEntryKey),
          );
          final listsRect = tester.getRect(
            find.byKey(favouriteLocalReadingListsEntryKey),
          );
          final downloadsRect = tester.getRect(
            find.byKey(favouriteDownloadsEntryKey),
          );
          expect(listsRect.top, historyRect.top);
          expect(downloadsRect.top, historyRect.top);
          expect(historyRect.right, lessThan(listsRect.left));
          expect(listsRect.right, lessThan(downloadsRect.left));
          expect(downloadsRect.right, lessThanOrEqualTo(320));
          expect(find.byKey(const Key('FAVOURITE_LATER_ENTRY')), findsNothing);
          expect(
            find.byKey(const Key('FAVOURITE_LOCAL_SHELF_ENTRY')),
            findsNothing,
          );
          expect(find.text('稍后再看'), findsNothing);
          expect(find.text('本地书架'), findsNothing);

          await tester.tap(find.byKey(favouriteShareMenuButtonKey));
          await tester.pumpAndSettle();
          expect(find.byKey(favouriteCopyShareMenuKey), findsOneWidget);
          expect(
            find.byKey(const Key('FAVOURITE_READING_LISTS_MENU')),
            findsNothing,
          );
          await tester.tapAt(const Offset(10, 500));
          await tester.pumpAndSettle();

          // Open unified sheet under low motion: no local names leak in.
          await tester.tap(selector);
          await tester.pumpAndSettle();
          final sheet = find.byType(BottomSheet);
          expect(sheet, findsOneWidget);
          expect(find.byType(SimpleDialog), findsNothing);
          expect(
            find.descendant(of: sheet, matching: find.byTooltip('刷新收藏夹')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: sheet, matching: find.byTooltip('关闭')),
            findsOneWidget,
          );
          for (final localName in const <String>[
            '阅读历史',
            '我的清单',
            '下载',
            '稍后再看',
            '本地书架',
          ]) {
            expect(
              find.descendant(of: sheet, matching: find.text(localName)),
              findsNothing,
            );
          }

          // Create folder via accessible sheet action.
          await tester.tap(
            find.descendant(of: sheet, matching: find.text('新建收藏夹')),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(TextField),
            ),
            '新书架',
          );
          await tester.tap(find.text('确认'));
          await pumpUntil(
            tester,
            () => find
                .descendant(of: sheet, matching: find.text('新书架'))
                .evaluate()
                .isNotEmpty,
          );
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();

          // Rename existing folder via accessible popup menu.
          final originalTile = find.ancestor(
            of: find.descendant(of: sheet, matching: find.text('常用夹')),
            matching: find.byType(ListTile),
          );
          await tester.tap(
            find.descendant(
              of: originalTile,
              matching: find.byTooltip('管理收藏夹'),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('编辑名称'));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(TextField),
            ),
            '精选书架',
          );
          await tester.tap(find.text('确认'));
          await pumpUntil(
            tester,
            () => find
                .descendant(of: sheet, matching: find.text('精选书架'))
                .evaluate()
                .isNotEmpty,
          );
          expect(
            find.descendant(of: sheet, matching: find.text('常用夹')),
            findsNothing,
          );
          await tester.pump(const Duration(seconds: 5));
          await tester.pumpAndSettle();

          // Switch to renamed folder -> updates header label & semantics.
          await tester.tap(
            find.descendant(of: sheet, matching: find.text('精选书架')),
          );
          await pumpUntil(
            tester,
            () => find.text('分类作品-21').evaluate().isNotEmpty,
          );
          expect(switchedFolders, equals(<int>[21]));
          expect(find.byTooltip('切换或管理收藏夹：精选书架'), findsOneWidget);
          expect(find.bySemanticsLabel('切换或管理收藏夹：精选书架'), findsOneWidget);

          // Delete active folder -> falls back to "全部".
          await tester.tap(selector);
          await tester.pumpAndSettle();
          final activeTile = find.ancestor(
            of: find.descendant(of: sheet, matching: find.text('精选书架')),
            matching: find.byType(ListTile),
          );
          await tester.tap(
            find.descendant(of: activeTile, matching: find.byTooltip('管理收藏夹')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('删除收藏夹'));
          await tester.pumpAndSettle();
          await tester.tap(
            find.descendant(
              of: find.byType(SimpleDialog),
              matching: find.text('删除'),
            ),
          );
          await pumpUntil(
            tester,
            () =>
                find.byType(BottomSheet).evaluate().isEmpty &&
                find.text('统一书架全部本').evaluate().isNotEmpty,
          );
          expect(find.byTooltip('切换或管理收藏夹：全部'), findsOneWidget);
          expect(find.bySemanticsLabel('切换或管理收藏夹：全部'), findsOneWidget);
          await tester.pump(const Duration(seconds: 5));
          expect(tester.takeException(), isNull);
          await unmountAndDrain(tester);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'fast unloaded and error path reuses in-flight refresh, keeps All usable, and recovers on retry',
      (tester) async {
        await initTestEnv(tester, 'fast_unloaded_error_');
        final store = _MemorySessionStore();
        await store.writeCookie(_originA, 'MPIC_AUTH=fixture_tok_fastpath');

        final holdInitial = Completer<void>();
        var failInitial = true;
        var favRootGets = 0;
        var mutationCalls = 0;

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            if (request.method != 'GET') {
              mutationCalls++;
            }
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(_userCenterHtml('FastPathUser'));
            }
            if (request.url.path == '/users-users_fav.html') {
              favRootGets++;
              if (!holdInitial.isCompleted) {
                await holdInitial.future;
              }
              if (failInitial) {
                throw const SocketException('Simulated fast-path failure');
              }
              return _utf8Html(
                _favoritesHtml(
                  username: 'FastPathUser',
                  folders: const [(id: 51, name: '恢复夹')],
                  comicTitle: '恢复后全部本',
                  includePaginationTrap: false,
                ),
              );
            }
            if (request.url.path == '/users-users_fav-c-51.html') {
              return _utf8Html(
                _favoritesHtml(
                  username: 'FastPathUser',
                  folders: const [(id: 51, name: '恢复夹')],
                  comicTitle: '恢复夹作品',
                  comicId: 79051,
                  includePaginationTrap: false,
                ),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        await runRealAsync<void>(tester, () => login_state.initLogin());

        await tester.pumpWidget(
          const MediaQuery(
            data: MediaQueryData(size: Size(320, 568), disableAnimations: true),
            child: MaterialApp(home: FavouriteScreen(inMainTab: true)),
          ),
        );
        await pumpUntil(tester, () => favRootGets >= 2);

        // Open selector while parent refresh is still in-flight: reuses
        // inFlightRefresh without issuing a duplicate GET.
        final getsBeforeOpen = favRootGets;
        await tester.tap(find.byKey(favouritePartitionSelectorKey));
        await settleRouteTransition(tester);
        final sheet = find.byType(BottomSheet);
        expect(sheet, findsOneWidget);
        expect(favRootGets, getsBeforeOpen);
        expect(
          find.descendant(of: sheet, matching: find.text('全部')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('正在载入收藏夹…')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('新建收藏夹')),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('暂无自定义收藏夹')),
          findsNothing,
        );

        // In-flight request fails -> open sheet transitions to error + retry.
        holdInitial.complete();
        await pumpUntil(
          tester,
          () => find.byKey(favouriteManageRetryButtonKey).evaluate().isNotEmpty,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('加载收藏夹失败，可稍后重试')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('正在载入收藏夹…')),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('暂无自定义收藏夹')),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('新建收藏夹')),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('全部')),
          findsOneWidget,
        );
        expect(mutationCalls, 0);

        // Recover and tap Retry -> folder appears and switches cleanly.
        failInitial = false;
        await tester.tap(find.byKey(favouriteManageRetryButtonKey));
        await pumpUntil(
          tester,
          () => find
              .descendant(of: sheet, matching: find.text('恢复夹'))
              .evaluate()
              .isNotEmpty,
        );
        expect(
          find.descendant(of: sheet, matching: find.text('新建收藏夹')),
          findsOneWidget,
        );
        expect(find.byKey(favouriteManageRetryButtonKey), findsNothing);
        expect(mutationCalls, 0);

        await tester.tap(
          find.descendant(of: sheet, matching: find.text('恢复夹')),
        );
        await pumpUntil(tester, () => find.text('恢复夹作品').evaluate().isNotEmpty);
        expect(
          find.descendant(
            of: find.byKey(favouritePartitionSelectorKey),
            matching: find.text('恢复夹'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
      },
    );
  });
}
