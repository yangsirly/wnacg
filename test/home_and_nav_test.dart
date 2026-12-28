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
import 'package:wnacg/backend/home.dart' as home_backend;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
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
import 'package:wnacg/lab/share/shelf_lists.dart' show ReadingListsScreen;
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/category_picker_sheet.dart';
import 'package:wnacg/screens/comic_histories_screen.dart';
import 'package:wnacg/screens/components/main_tab_header.dart';
import 'package:wnacg/screens/components/quick_resume.dart';
import 'package:wnacg/screens/downloads_screen.dart';
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/rank_screen.dart';
import 'package:wnacg/screens/search_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

const String _testHost = 'https://www.wnacg.buzz';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final siteRequests = <Uri>[];
  final accountRequests = <Uri>[];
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
      'texts=[$texts] accountRequests=$accountRequests',
    );
  }

  Future<void> openShelfRecords(WidgetTester tester) async {
    final shelf = find.byType(FavouriteScreen);
    expect(find.byKey(const Key('FAVOURITE_LOCAL_SHELF_ENTRY')), findsNothing);
    expect(find.text('本地书架'), findsNothing);
    expect(find.text('浏览历史'), findsNothing);
    for (final (key, label, page) in const [
      (favouriteHistoryEntryKey, '阅读历史', ComicHistoriesScreen),
      (favouriteLocalReadingListsEntryKey, '我的清单', ReadingListsScreen),
      (favouriteDownloadsEntryKey, '下载', DownloadsScreen),
    ]) {
      final entry = find.descendant(of: shelf, matching: find.byKey(key));
      expect(entry, findsOneWidget);
      expect(
        find.descendant(of: entry, matching: find.text(label)),
        findsOneWidget,
      );
      await tester.ensureVisible(entry);
      await tester.tap(entry);
      await pumpUntil(tester, () => find.byType(page).evaluate().isNotEmpty);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(shelf, findsOneWidget);
    }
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

  Future<void> initTestStorage(WidgetTester tester, String suffix) async {
    final dir = await runRealAsync<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_home_nav_$suffix'),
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

  setUp(() {
    testZone = Zone.current;
    siteRequests.clear();
    accountRequests.clear();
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

  group('Home backend parser (GET /)', () {
    test(
      'parses all 5 verified live homepage sections, strips ads/promos/trackers, and normalizes covers',
      () {
        final result = home_backend.parseHomePageHtml(
          _liveShapedHomeHtml(),
          baseUri: Uri.parse(_testHost),
        );

        expect(result.sections, hasLength(5));
        expect(
          result.sections.map((s) => s.title).toList(),
          equals(<String>['最新更新', '同人誌 CG畫集', '單行漫畫', '雜誌短篇', 'Cosplay 寫真']),
        );
        expect(
          result.sections.map((s) => s.cateId).toList(),
          equals(<String?>['', '5', '6', '7', '3']),
        );
        expect(
          result.sections.map((s) => s.morePath).toList(),
          equals(<String?>[
            '/albums.html',
            '/albums-index-cate-5.html',
            '/albums-index-cate-6.html',
            '/albums-index-cate-7.html',
            '/albums-index-cate-3.html',
          ]),
        );

        // Ads, promo links, tracking pixels, and cross-origin items are stripped.
        final allIds = result.sections
            .expand((s) => s.items)
            .map((item) => item.comic.id)
            .toList();
        expect(allIds, isNot(contains(999999)));
        expect(
          result.sections
              .expand((s) => s.items)
              .every((item) => item.comic.cover.startsWith('https://')),
          isTrue,
        );

        // Verifies subtitle and series badges parsed from live-shaped markup.
        final magazineItems = result.sections[3].items;
        expect(magazineItems.first.subtitle, '2026-12-13, 3話');
        expect(magazineItems.first.badges, equals(<String>['合集', '完結']));
      },
    );

    test(
      'throws SiteChallengeException on WAF challenge and SiteParseException on broken HTML',
      () {
        expect(
          () => home_backend.parseHomePageHtml(
            '<html><head><title>Just a moment...</title></head><body>_cf_chl_opt</body></html>',
            baseUri: Uri.parse(_testHost),
          ),
          throwsA(isA<site.SiteChallengeException>()),
        );
        expect(
          () => home_backend.parseHomePageHtml(
            '<html><body><div>no sections here</div></body></html>',
            baseUri: Uri.parse(_testHost),
          ),
          throwsA(isA<site.SiteParseException>()),
        );
        expect(
          () => home_backend.parseHomePageHtml(
            '   ',
            baseUri: Uri.parse(_testHost),
          ),
          throwsA(isA<site.SiteParseException>()),
        );
      },
    );

    test(
      'fetchHomePage sends single same-origin GET / and rejects cross-origin redirect',
      () async {
        final seen = <Uri>[];
        final okClient = MockClient((request) async {
          seen.add(request.url);
          return _utf8Html(_liveShapedHomeHtml());
        });
        final res = await home_backend.fetchHomePage(
          host: _testHost,
          client: okClient,
        );
        expect(seen, equals(<Uri>[Uri.parse('https://www.wnacg.buzz/')]));
        expect(res.sections, hasLength(5));

        final redirectClient = MockClient((request) async {
          return _utf8Html(
            '',
            statusCode: 302,
            headers: const <String, String>{
              'location': 'https://evil.example/',
            },
          );
        });
        await expectLater(
          home_backend.fetchHomePage(host: _testHost, client: redirectClient),
          throwsA(isA<site.SiteCrossOriginException>()),
        );
      },
    );
  });

  group('4-tab AppScreen navigation, lazy creation, state preservation, and UX', () {
    testWidgets(
      'lazily creates tabs, avoids duplicate requests, preserves scroll position, and keeps single-layer nav',
      (tester) async {
        await initTestStorage(tester, 'lazy_preserve_');
        site.setSiteHttpClient(
          MockClient((request) async {
            siteRequests.add(request.url);
            if (request.url.path == '/') {
              return _utf8Html(_liveShapedHomeHtml());
            }
            if (request.url.path == '/albums.html') {
              return _utf8Html(
                _manyComicsListHtml(prefix: '更新漫画', startId: 2000),
              );
            }
            if (request.url.path == '/albums-index-cate-5.html') {
              return _utf8Html(
                _manyComicsListHtml(prefix: '同人分类', startId: 3000),
              );
            }
            if (request.url.path.startsWith('/albums-favorite_ranking-')) {
              final isYear = request.url.path.contains('year');
              return _utf8Html(
                _manyComicsListHtml(
                  prefix: isYear ? '年榜漫画' : '日榜漫画',
                  startId: isYear ? 4500 : 4000,
                ),
              );
            }
            if (request.url.path == '/search/') {
              return _utf8Html(
                _manyComicsListHtml(prefix: '搜索结果', startId: 5000),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );

        await tester.binding.setSurfaceSize(const Size(420, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const AppScreen(),
          ),
        );
        await pumpUntil(tester, () => find.text('最新更新').evaluate().isNotEmpty);

        // Single bottom navigation bar with exact 4 destinations.
        expect(find.byKey(mainBottomNavKey), findsOneWidget);
        expect(find.byType(BottomNavigationBar), findsOneWidget);
        expect(find.text('首页'), findsWidgets);
        expect(find.text('更新'), findsOneWidget);
        expect(find.text('排行'), findsOneWidget);
        expect(find.text('我的书架'), findsOneWidget);

        // Only Home tab was created and fetched (lazy creation!).
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(find.byType(BrowserScreen), findsNothing);
        expect(find.byType(RankScreen), findsNothing);
        expect(find.byType(FavouriteScreen), findsNothing);
        expect(siteRequests.map((u) => u.path).toList(), equals(<String>['/']));

        // Scroll Home vertically and record offset.
        final homeScrollable = find
            .descendant(
              of: find.byKey(
                const PageStorageKey<String>('home_sections_list'),
              ),
              matching: find.byType(Scrollable),
            )
            .first;
        await tester.drag(homeScrollable, const Offset(0, -350));
        await tester.pumpAndSettle();
        final homeOffsetBeforeSwitch = tester
            .state<ScrollableState>(homeScrollable)
            .position
            .pixels;
        expect(homeOffsetBeforeSwitch, greaterThan(100));

        // Switch to 更新 tab -> BrowserScreen is created lazily and fetches /albums.html once.
        await tester.tap(
          find.descendant(
            of: find.byKey(mainBottomNavKey),
            matching: find.text('更新'),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.byType(BrowserScreen).evaluate().isNotEmpty &&
              find.text('更新漫画-1').evaluate().isNotEmpty,
        );
        expect(
          siteRequests.where((u) => u.path == '/albums.html'),
          hasLength(1),
        );

        // Updates tab uses the unified main bar without legacy scanner/three-bars menus or quick resume.
        final updatesAppBar = find.descendant(
          of: find.byType(BrowserScreen),
          matching: find.byType(AppBar),
        );
        expect(
          find.descendant(
            of: updatesAppBar,
            matching: find.byIcon(Icons.document_scanner),
          ),
          findsNothing,
        );
        expect(
          find.descendant(of: updatesAppBar, matching: find.byIcon(Icons.menu)),
          findsNothing,
        );
        expect(
          find.descendant(
            of: updatesAppBar,
            matching: find.byKey(quickResumeButtonKey),
          ),
          findsNothing,
        );
        final updatesCategoryRect = tester.getRect(
          find.descendant(
            of: updatesAppBar,
            matching: find.byKey(browserCategoryActionKey),
          ),
        );
        final updatesSearchRect = tester.getRect(
          find.descendant(
            of: updatesAppBar,
            matching: find.byKey(mainTabSearchActionKey),
          ),
        );
        final updatesSettingsRect = tester.getRect(
          find.descendant(
            of: updatesAppBar,
            matching: find.byKey(mainTabSettingsActionKey),
          ),
        );
        expect(updatesCategoryRect.left, lessThan(updatesSearchRect.left));
        expect(updatesSearchRect.left, lessThan(updatesSettingsRect.left));

        // Scroll 更新 tab and record offset.
        final updatesScrollable = find.descendant(
          of: find.byType(BrowserScreen),
          matching: find.byType(Scrollable),
        );
        await tester.drag(updatesScrollable, const Offset(0, -280));
        await tester.pumpAndSettle();
        final updatesOffsetBeforeSwitch = tester
            .state<ScrollableState>(updatesScrollable)
            .position
            .pixels;
        expect(updatesOffsetBeforeSwitch, greaterThan(50));

        // Switch to 排行 tab -> RankScreen lazily created, switch to 年榜.
        await tester.tap(
          find.descendant(
            of: find.byKey(mainBottomNavKey),
            matching: find.text('排行'),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.byType(RankScreen).evaluate().isNotEmpty &&
              find.text('日榜漫画-1').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('年榜'));
        await pumpUntil(
          tester,
          () => find.text('年榜漫画-1').evaluate().isNotEmpty,
        );

        // Switch to 我的书架 tab -> guest clearly prompted to log in, zero account requests!
        await tester.tap(
          find.descendant(
            of: find.byKey(mainBottomNavKey),
            matching: find.text('我的书架'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(FavouriteScreen), findsOneWidget);
        expect(find.byKey(favouriteGuestLoginPromptKey), findsOneWidget);
        expect(find.text('登录后查看我的书架'), findsOneWidget);
        expect(find.byKey(favouriteLoginButtonKey), findsOneWidget);
        expect(find.text('阅读历史'), findsOneWidget);
        expect(find.text('我的清单'), findsOneWidget);
        expect(find.text('下载'), findsOneWidget);
        expect(find.text('浏览历史'), findsNothing);
        expect(find.text('本地书架'), findsNothing);
        expect(accountRequests, isEmpty);

        final requestCountAfterAllTabs = siteRequests.length;

        // Switch back to 首页 -> scroll position preserved, ZERO duplicate requests!
        await tester.tap(
          find.descendant(
            of: find.byKey(mainBottomNavKey),
            matching: find.text('首页'),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.state<ScrollableState>(homeScrollable).position.pixels,
          closeTo(homeOffsetBeforeSwitch, 1.0),
        );
        expect(siteRequests.length, requestCountAfterAllTabs);

        // Switch back to 更新 -> scroll position preserved, ZERO duplicate requests!
        await tester.tap(
          find.descendant(
            of: find.byKey(mainBottomNavKey),
            matching: find.text('更新'),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.state<ScrollableState>(updatesScrollable).position.pixels,
          closeTo(updatesOffsetBeforeSwitch, 1.0),
        );
        expect(siteRequests.length, requestCountAfterAllTabs);

        // Switch back to 排行 -> 年榜 tab state preserved, ZERO duplicate requests!
        await tester.tap(
          find.descendant(
            of: find.byKey(mainBottomNavKey),
            matching: find.text('排行'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('年榜漫画-1'), findsOneWidget);
        expect(siteRequests.length, requestCountAfterAllTabs);

        // Switch to 首页, scroll back near top, and tap "更多" on 同人誌 CG畫集.
        await tester.tap(
          find.descendant(
            of: find.byKey(mainBottomNavKey),
            matching: find.text('首页'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.drag(homeScrollable, const Offset(0, 350));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('HOME_SECTION_MORE_cate-5')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('HOME_SECTION_MORE_cate-5')));
        await pumpUntil(
          tester,
          () => find.text('同人分类-1').evaluate().isNotEmpty,
        );
        expect(find.text('同人誌'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Search from Home opens SearchScreen cleanly.
        await tester.tap(find.byIcon(Icons.search));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '测试关键词');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await pumpUntil(
          tester,
          () =>
              find.byType(SearchScreen).evaluate().isNotEmpty &&
              find.text('搜索结果-1').evaluate().isNotEmpty,
        );
        expect(
          siteRequests.any(
            (u) => u.path == '/search/' && u.queryParameters['q'] == '测试关键词',
          ),
          isTrue,
        );

        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'preserves Home quick resume, removes Updates quick resume, and opens guest Bookshelf routes and Home settings offline',
      (tester) async {
        await initTestStorage(tester, 'offline_quick_');
        await runRealAsync<void>(tester, () async {
          await methods.saveViewInfo(
            const ComicSimple(
              id: 88001,
              cover: 'https://t4.cdn.example.test/data/t/88/01/cover.webp',
              title: '隐私测试标题_不可出现在首页顶栏',
              favouriteId: 0,
            ),
          );
        });

        site.setSiteHttpClient(
          MockClient((request) async {
            siteRequests.add(request.url);
            throw const SocketException("Failed host lookup: 'www.wnacg.buzz'");
          }),
        );

        await tester.binding.setSurfaceSize(const Size(420, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const AppScreen(),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.byKey(quickResumeButtonKey).evaluate().isNotEmpty &&
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty,
        );

        // Quick resume visible on Home without leaking title.
        expect(find.byKey(quickResumeButtonKey), findsOneWidget);
        expect(find.textContaining('隐私测试标题'), findsNothing);

        // Offline retry works without blocking.
        final attemptsBeforeRetry = siteRequests.length;
        await tester.tap(find.byKey(homeRetryAreaKey));
        await pumpUntil(
          tester,
          () =>
              siteRequests.length > attemptsBeforeRetry &&
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty,
        );

        // Local destinations have one owner and stay accessible as a guest.
        expect(find.byKey(favouriteHistoryEntryKey), findsNothing);
        expect(find.byKey(favouriteLocalReadingListsEntryKey), findsNothing);
        expect(find.byKey(favouriteDownloadsEntryKey), findsNothing);
        expect(find.text('阅读历史'), findsNothing);
        expect(find.text('我的清单'), findsNothing);
        expect(find.text('下载'), findsNothing);
        final requestsBeforeShelf = siteRequests.length;
        final bottomNav = find.byKey(mainBottomNavKey);
        await tester.tap(
          find.descendant(of: bottomNav, matching: find.text('我的书架')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(favouriteGuestLoginPromptKey), findsOneWidget);
        await openShelfRecords(tester);
        expect(siteRequests.length, requestsBeforeShelf);
        expect(accountRequests, isEmpty);
        await tester.tap(
          find.descendant(of: bottomNav, matching: find.text('首页')),
        );
        await tester.pumpAndSettle();

        // Home exposes category browsing directly in the unified primary action slot with settings last.
        expect(find.byKey(quickResumeButtonKey), findsOneWidget);
        final homeAppBar = find.descendant(
          of: find.byType(HomeScreen),
          matching: find.byType(AppBar),
        );
        expect(
          find.descendant(
            of: homeAppBar,
            matching: find.byKey(mainTabOverflowActionKey),
          ),
          findsNothing,
        );
        final homeCategoryRect = tester.getRect(
          find.descendant(
            of: homeAppBar,
            matching: find.byKey(homeCategoryActionKey),
          ),
        );
        final homeSearchRect = tester.getRect(
          find.descendant(
            of: homeAppBar,
            matching: find.byKey(mainTabSearchActionKey),
          ),
        );
        final homeSettingsRect = tester.getRect(
          find.descendant(
            of: homeAppBar,
            matching: find.byKey(mainTabSettingsActionKey),
          ),
        );
        expect(homeCategoryRect.left, lessThan(homeSearchRect.left));
        expect(homeSearchRect.left, lessThan(homeSettingsRect.left));
        await tester.tap(find.byKey(homeCategoryActionKey));
        final categorySheet = find.byKey(categoryPickerSheetKey);
        await pumpUntil(tester, () => categorySheet.evaluate().isNotEmpty);
        expect(
          find.descendant(of: categorySheet, matching: find.text('选择分类')),
          findsOneWidget,
        );
        Navigator.of(tester.element(categorySheet)).pop();
        await tester.pumpAndSettle();
        expect(find.byKey(quickResumeButtonKey), findsOneWidget);
        expect(find.textContaining('隐私测试标题'), findsNothing);

        // Settings entry works offline directly from Home.
        await tester.tap(find.byIcon(Icons.settings));
        await pumpUntil(
          tester,
          () => find.byType(SettingsScreen).evaluate().isNotEmpty,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();

        // Switch to 更新 tab -> quick resume is intentionally absent there.
        await tester.tap(
          find.descendant(
            of: find.byKey(mainBottomNavKey),
            matching: find.text('更新'),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byType(BrowserScreen).evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          find.descendant(
            of: find.byType(BrowserScreen),
            matching: find.byKey(quickResumeButtonKey),
          ),
          findsNothing,
        );

        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'renders cleanly without overflow on 320dp narrow screen across all 4 tabs and 2.0x text scale on Home & Bookshelf',
      (tester) async {
        await initTestStorage(tester, 'small_screen_');
        await runRealAsync<void>(tester, () async {
          await methods.saveViewInfo(
            const ComicSimple(
              id: 99001,
              cover: 'https://t4.cdn.example.test/data/t/99/01/cover.webp',
              title: '小屏测试作品',
              favouriteId: 0,
            ),
          );
        });

        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path == '/') {
              return _utf8Html(_liveShapedHomeHtml());
            }
            return _utf8Html(_manyComicsListHtml(prefix: '小屏项', startId: 6000));
          }),
        );

        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        // 1) Extreme narrow (320dp) + 2.0x accessibility text scale on Home,
        //    BottomNavigationBar, and Guest Bookshelf -> zero overflow.
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(2.0),
            ),
            child: MaterialApp(
              navigatorObservers: [routeObserver],
              theme: lightTheme,
              home: const AppScreen(),
            ),
          ),
        );
        await pumpUntil(tester, () => find.text('最新更新').evaluate().isNotEmpty);
        expect(tester.takeException(), isNull);

        await tester.tap(
          find.descendant(
            of: find.byKey(mainBottomNavKey),
            matching: find.text('我的书架'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);

        // 2) Full 4-tab switch at 320dp x 568dp (1.1x) and 360dp x 640dp (1.2x).
        for (final profile in const <({Size size, double scale})>[
          (size: Size(320, 568), scale: 1.1),
          (size: Size(360, 640), scale: 1.2),
        ]) {
          tester.view.physicalSize = profile.size;
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: profile.size,
                textScaler: TextScaler.linear(profile.scale),
              ),
              child: MaterialApp(
                navigatorObservers: [routeObserver],
                theme: lightTheme,
                home: AppScreen(key: UniqueKey()),
              ),
            ),
          );
          await pumpUntil(
            tester,
            () => find.text('最新更新').evaluate().isNotEmpty,
          );
          expect(tester.takeException(), isNull);

          for (final tabLabel in const <String>['更新', '排行', '我的书架', '首页']) {
            await tester.tap(
              find.descendant(
                of: find.byKey(mainBottomNavKey),
                matching: find.text(tabLabel),
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 250));
            expect(
              tester.takeException(),
              isNull,
              reason:
                  'Unexpected layout overflow on tab "$tabLabel" at ${profile.size} + ${profile.scale}x',
            );
          }
        }

        await unmountAndDrain(tester);
      },
    );

    testWidgets(
      'FavouriteScreen loads partitions and list when logged in and switches back to guest prompt on logout',
      (tester) async {
        await initTestStorage(tester, 'bookshelf_auth_');
        final store = _MemorySessionStore();
        await store.writeCookie(_testHost, 'MPIC_AUTH=tok_bookshelf');

        final service = account.AccountService(
          store: store,
          client: MockClient((request) async {
            accountRequests.add(request.url);
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(
                '<html><body><p class="nikename_p">ShelfReader</p>'
                '<a href="/users-users_fav.html">我的收藏</a>'
                '<a href="/?ctl=users&amp;act=logout">退出登錄</a></body></html>',
              );
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Html('''
<!doctype html><html><body>
  <div class="user_name">ShelfReader</div>
  <a href="/users-logout.html">退出登錄</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    <a href="/users-users_fav-c-11.html">精选书架</a>
  </div>
  <ul class="fav_list">
    <li class="gallary_item">
      <a href="/photos-index-aid-77001.html" title="收藏示例本">
        <img src="//t4.wnimg2.cfd/data/t/7700/01/cover.webp" />
      </a>
      <a href="/users-fav_del-aid-88001.html">删除</a>
    </li>
  </ul>
  <div class="paginator"><span class="thispage">1</span></div>
</body></html>
''');
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        );
        account.configureAccountServiceForTest(service);
        login_state.resetLoginStateForTest();
        await runRealAsync<void>(tester, () => login_state.initLogin());
        expect(login_state.loginState, login_state.LoginState.success);

        await tester.pumpWidget(
          const MaterialApp(home: FavouriteScreen(inMainTab: true)),
        );
        await pumpUntil(tester, () => find.text('收藏示例本').evaluate().isNotEmpty);
        expect(find.text('我的书架'), findsOneWidget);
        expect(find.byKey(favouriteGuestLoginPromptKey), findsNothing);
        final appBar = find.byType(AppBar);
        final partition = find.descendant(
          of: appBar,
          matching: find.byKey(favouritePartitionSelectorKey),
        );
        expect(find.byKey(favouritePartitionSelectorKey), findsOneWidget);
        expect(partition, findsOneWidget);
        expect(
          find.descendant(of: partition, matching: find.text('全部')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('FAVOURITE_PARTITION_MANAGE_BUTTON')),
          findsNothing,
        );
        final accountRequestsBeforeRecords = accountRequests.length;
        await openShelfRecords(tester);
        expect(accountRequests.length, accountRequestsBeforeRecords);

        // Logout cleanly switches back to explicit guest login prompt.
        await runRealAsync<void>(tester, () => login_state.logout());
        await pumpUntil(
          tester,
          () => find.byKey(favouriteGuestLoginPromptKey).evaluate().isNotEmpty,
        );
        expect(find.text('登录后查看我的书架'), findsOneWidget);

        await unmountAndDrain(tester);
      },
    );
  });
}

String _liveShapedHomeHtml() {
  String buildSection({
    required String mainTitle,
    required String emTitle,
    required String moreHref,
    required String moreTitle,
    required int startAid,
    required int count,
    bool includeAds = false,
    bool includeSeriesTag = false,
  }) {
    final items = StringBuffer();
    for (var i = 0; i < count; i++) {
      final aid = startAid + i;
      final isSeries = includeSeriesTag && i == 0;
      items.writeln('''
<li class="li gallary_item">
  <div class="pic_box">
    <a href="/photos-index-aid-$aid.html" title="$mainTitle作品-$aid">
      <img alt="$mainTitle作品-$aid" src="//t4.wnimg2.cfd/data/t/4131/${i + 1}/cover_$aid.webp">
    </a>
    ${isSeries ? '<span class="sr_tags"><span class="sr_ctag">合集</span><span class="sr_stag end">完結</span></span>' : ''}
  </div>
  <div class="info">
    <div class="title">
      <a href="/photos-index-aid-$aid.html" title="$mainTitle作品-$aid">$mainTitle作品-$aid</a>
    </div>
    <div class="info_col">
      ${isSeries ? '2026-12-13, 3話' : '2026-12-13, ${20 + i}張圖片'}
    </div>
</li>
''');
    }
    if (includeAds) {
      items.writeln('''
<li class="li gallary_item promo">
  <div class="pic_box">
    <a href="https://a.tp-lp5.org/photos-index-aid-999999.html" title="外部广告">
      <img src="https://ads.example.test/banner.webp">
    </a>
  </div>
</li>
''');
    }
    return '''
<div class="title_sort" class="cc">
  ${includeAds ? '<div><a href="https://a.tp-lp5.org/?attributionId=230" target="_blank"><img src="//t4.wnimg2.cfd/data/t/3725/09/skjjpc.gif"></a></div><div><div id="ad-6aea0846" data-adxad-v3="6aea0846"></div><script defer src="https://static.adxadserv.com/js/adbld.js"></script></div>' : ''}
  <div class="title_h2">$mainTitle<em>$emTitle</em></div>
  <div class="r"><a href="$moreHref" title="$moreTitle">更多&gt;&gt;</a></div>
</div>
<div class="bodywrap" class="cc">
  <div class="grid">
    <div class="gallary_wrap">
      <ul class="cc">
        $items
      </ul>
    </div>
  </div>
</div>
''';
  }

  return '''
<!doctype html>
<html>
<body>
  <div id="header">
    <div class="nav">
      <ul id="album_tabs">
        <li><a href="/">首頁</a></li>
        <li><a href="/albums.html">更新</a></li>
        <li><a href="https://wnbbs.cc/">論壇</a></li>
        <li><a href="https://www.yeyuai.me/explore/app/">绅漫AI</a></li>
      </ul>
    </div>
  </div>
  ${buildSection(mainTitle: '最新', emTitle: '更新', moreHref: '/albums.html', moreTitle: '最新更新', startAid: 413140, count: 6, includeAds: true)}
  ${buildSection(mainTitle: '同人誌', emTitle: 'CG畫集', moreHref: '/albums-index-cate-5.html', moreTitle: '同人誌&CG畫集', startAid: 413200, count: 4)}
  ${buildSection(mainTitle: '單行', emTitle: '漫畫', moreHref: '/albums-index-cate-6.html', moreTitle: '單行本', startAid: 413300, count: 4)}
  ${buildSection(mainTitle: '雜誌', emTitle: '短篇', moreHref: '/albums-index-cate-7.html', moreTitle: '雜誌&短篇', startAid: 413400, count: 4, includeSeriesTag: true)}
  ${buildSection(mainTitle: 'Cosplay', emTitle: '寫真', moreHref: '/albums-index-cate-3.html', moreTitle: 'Cosplay&寫真集', startAid: 413500, count: 4)}
  <div class="footer wrap">
    <noscript><div><img src="https://mc.yandex.ru/watch/88763966" alt="" /></div></noscript>
  </div>
</body>
</html>
''';
}

String _manyComicsListHtml({required String prefix, required int startId}) {
  final items = StringBuffer();
  for (var i = 1; i <= 16; i++) {
    final id = startId + i;
    items.writeln('''
<li class="li gallary_item">
  <div class="pic_box">
    <a href="/photos-index-aid-$id.html" title="$prefix-$i">
      <img src="https://t4.cdn.example.test/data/t/$id/cover.webp" />
    </a>
  </div>
  <div class="info">
    <div class="title"><a href="/photos-index-aid-$id.html">$prefix-$i</a></div>
  </div>
</li>
''');
  }
  return '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap"><ul class="cc">$items</ul></div>
  <div class="f_left paginator"><span class="thispage">1</span></div>
</body>
</html>
''';
}

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> _entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return _entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    _entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}
