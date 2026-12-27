import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/components/comic_list.dart';
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/rank_screen.dart';

const String _testOrigin = 'https://www.wnacg.buzz';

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

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

String _homeHtml() {
  final sections = StringBuffer();
  for (var s = 1; s <= 5; s++) {
    final items = StringBuffer();
    for (var i = 1; i <= 4; i++) {
      final id = s * 100 + i;
      items.write('''
      <li class="gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-$id.html" title="首页分区$s-漫画$i">
            <img src="/data/home_$id.jpg" />
          </a>
        </div>
        <div class="info">
          <div class="title"><a href="/photos-index-aid-$id.html">首页分区$s-漫画$i</a></div>
        </div>
      </li>
      ''');
    }
    sections.write('''
    <div class="title_sort">
      <div class="title_h2">分区$s</div>
      <div class="r"><a href="/albums-index-cate-$s.html">更多&gt;&gt;</a></div>
    </div>
    <div class="bodywrap">
      <div class="grid">
        <div class="gallary_wrap">
          <ul class="cc">$items</ul>
        </div>
      </div>
    </div>
    ''');
  }
  return '<!doctype html><html><body>$sections</body></html>';
}

String _manyComicsListHtml({
  required String prefix,
  required int startId,
  int count = 24,
}) {
  final items = StringBuffer();
  for (var i = 0; i < count; i++) {
    final id = startId + i;
    items.write('''
    <li class="gallary_item">
      <div class="pic_box">
        <a href="/photos-index-aid-$id.html" title="$prefix-${i + 1}">
          <img src="/data/cover_$id.jpg" />
        </a>
      </div>
      <div class="info">
        <div class="title"><a href="/photos-index-aid-$id.html">$prefix-${i + 1}</a></div>
      </div>
    </li>
    ''');
  }
  return '''
<!doctype html>
<html>
  <body>
    <ul class="cc">$items</ul>
    <div class="paginator">
      <span class="thispage">1</span>
      <a href="/albums-index-page-2.html">2</a>
    </div>
  </body>
</html>
''';
}

String _favoritesHtml({int count = 24}) {
  final items = StringBuffer();
  for (var i = 0; i < count; i++) {
    final id = 6000 + i;
    final favId = 9000 + i;
    items.write('''
    <div class="asTB">
      <div class="box_cel u_listcon">
        <p class="l_title"><a href="/photos-index-aid-$id.html">收藏作品-${i + 1}</a></p>
        <p class="l_catg">分類：漢化</p>
        <p class="alopt"><a onclick="del_fav($favId)">刪除</a></p>
      </div>
      <div class="box_cel">
        <a href="/photos-index-aid-$id.html"><img src="/data/fav_$id.jpg" /></a>
      </div>
    </div>
    ''');
  }
  return '''
<!doctype html>
<html>
  <body>
    <p class="nikename_p">Tester</p>
    <div class="user_list">$items</div>
    <div class="paginator">
      <span class="thispage">1</span>
      <a href="/users-users_fav-page-2.html">2</a>
    </div>
  </body>
</html>
''';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final memoryStore = _MemorySessionStore();
  final tempDirs = <Directory>[];

  Future<void> initEnv(
    WidgetTester tester,
    String prefix, {
    bool loggedIn = true,
    PagerViewMode viewMode = PagerViewMode.titleAndCover,
    String columnSetting = '0',
  }) async {
    final root = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_$prefix'),
    );
    tempDirs.add(root!);
    await tester.runAsync(() async {
      await closeStorage();
      await initStorage(root: root.path);
      memoryStore.entries.clear();
      if (loggedIn) {
        await memoryStore.writeCookie(_testOrigin, 'PHPSESSID=adaptive_test');
      }
      await writeProperty('host', _testOrigin);
      await initHost();
      await writeProperty('pager_view_mode', viewMode.name);
      await initPagerViewMode();
      await writeProperty('pager_column_number', columnSetting);
      await initPagerColumnCount();
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.stream.name,
      );
      await initPagerControllerMode();
    });

    final mockClient = MockClient((request) async {
      final path = request.url.path;
      if (path == '/' || path.isEmpty) {
        return _utf8Html(_homeHtml());
      }
      if (path == '/albums.html' || path.startsWith('/albums-index')) {
        return _utf8Html(_manyComicsListHtml(prefix: '更新漫画', startId: 2000));
      }
      if (path.startsWith('/albums-favorite_ranking-')) {
        return _utf8Html(_manyComicsListHtml(prefix: '日榜漫画', startId: 4000));
      }
      if (path == '/users.html' || path == '/users-login.html') {
        return _utf8Html(
          '<!doctype html><html><body><p class="nikename_p">Tester</p><a href="/users-users_fav.html">我的收藏</a></body></html>',
        );
      }
      if (path.startsWith('/users-users_fav')) {
        return _utf8Html(_favoritesHtml());
      }
      return _utf8Html('not found', statusCode: 404);
    });

    site.setSiteHttpClient(mockClient);
    account.configureAccountServiceForTest(
      account.AccountService(store: memoryStore, client: mockClient),
    );
    resetLoginStateForTest();

    if (loggedIn) {
      await tester.runAsync(() => initLogin());
    }
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!predicate()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('Condition not satisfied within ${timeout.inMilliseconds}ms.');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  tearDown(() async {
    site.setSiteHttpClient(null);
    account.resetAccountServiceForTest();
    resetLoginStateForTest();
    await closeStorage();
    for (final dir in List<Directory>.from(tempDirs)) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('pager_column_number adaptive and manual modes', () {
    test('normalizes auto default and 1..6 manual overrides', () {
      expect(normalizePagerColumnNumber(''), pagerColumnNumberAuto);
      expect(normalizePagerColumnNumber('auto'), pagerColumnNumberAuto);
      expect(normalizePagerColumnNumber('0'), pagerColumnNumberAuto);
      expect(normalizePagerColumnNumber('invalid'), pagerColumnNumberAuto);
      expect(normalizePagerColumnNumber('-2'), pagerColumnNumberAuto);
      expect(normalizePagerColumnNumber('1'), 1);
      expect(normalizePagerColumnNumber('4'), 4);
      expect(normalizePagerColumnNumber('6'), 6);
      expect(normalizePagerColumnNumber('9'), 6);
    });

    test(
      'resolvePagerColumnCount scales 2..6 in auto mode and honors manual overrides',
      () {
        expect(resolvePagerColumnCount(320, configuredColumns: 0), 2);
        expect(resolvePagerColumnCount(500, configuredColumns: 0), 3);
        expect(resolvePagerColumnCount(700, configuredColumns: 0), 4);
        expect(resolvePagerColumnCount(850, configuredColumns: 0), 5);
        expect(resolvePagerColumnCount(1080, configuredColumns: 0), 6);
        expect(resolvePagerColumnCount(1600, configuredColumns: 0), 6);
        expect(resolvePagerColumnCount(1280, configuredColumns: 1), 1);
        expect(resolvePagerColumnCount(1280, configuredColumns: 4), 4);
        expect(resolvePagerColumnCount(360, configuredColumns: 6), 6);
      },
    );
  });

  group(
    'Adaptive AppScreen shell, constraint-driven grid, PopScope, and scroll-to-top',
    () {
      testWidgets(
        'transitions cleanly across 500dp BottomNavigationBar, 800dp compact NavigationRail, and 1280dp extended NavigationRail while preserving tab state',
        (tester) async {
          await initEnv(tester, 'adaptive_shell_resize_');

          await tester.binding.setSurfaceSize(const Size(500, 800));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: const AppScreen(),
            ),
          );
          await pumpUntil(tester, () => find.text('分区1').evaluate().isNotEmpty);

          // < 600dp: BottomNavigationBar with mainBottomNavKey.
          expect(find.byKey(mainBottomNavKey), findsOneWidget);
          expect(find.byKey(mainNavRailKey), findsNothing);

          // Switch to 更新 tab and scroll down.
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
          final updatesScrollable = find
              .descendant(
                of: find.byType(BrowserScreen),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.drag(updatesScrollable, const Offset(0, -300));
          await tester.pumpAndSettle();
          final offsetBeforeResize = tester
              .state<ScrollableState>(updatesScrollable)
              .position
              .pixels;
          expect(offsetBeforeResize, greaterThan(100));

          // 800dp: compact NavigationRail (extended == false) and active tab/scroll preserved.
          await tester.binding.setSurfaceSize(const Size(800, 800));
          await tester.pumpAndSettle();
          expect(find.byKey(mainBottomNavKey), findsNothing);
          expect(find.byKey(mainNavRailKey), findsOneWidget);
          expect(
            tester.widget<NavigationRail>(find.byKey(mainNavRailKey)).extended,
            isFalse,
          );
          expect(
            tester
                .widget<NavigationRail>(find.byKey(mainNavRailKey))
                .selectedIndex,
            1,
          );
          expect(
            tester.state<ScrollableState>(updatesScrollable).position.pixels,
            greaterThan(100),
          );

          // 1280dp: extended NavigationRail (extended == true) and active tab/scroll preserved.
          await tester.binding.setSurfaceSize(const Size(1280, 800));
          await tester.pumpAndSettle();
          expect(find.byKey(mainNavRailKey), findsOneWidget);
          expect(
            tester.widget<NavigationRail>(find.byKey(mainNavRailKey)).extended,
            isTrue,
          );
          expect(
            tester
                .widget<NavigationRail>(find.byKey(mainNavRailKey))
                .selectedIndex,
            1,
          );
          expect(
            tester.state<ScrollableState>(updatesScrollable).position.pixels,
            greaterThan(100),
          );

          // Grid columns in BrowserScreen are derived from local content width (1280 - 201 = 1079 -> 6 cols),
          // and comicListIndexAtOffset matches rendered row geometry.
          final grid = tester.widget<GridView>(
            find.descendant(
              of: find.byType(BrowserScreen),
              matching: find.byType(GridView),
            ),
          );
          final delegate =
              grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
          final contentWidth = tester.getSize(find.byType(BrowserScreen)).width;
          expect(contentWidth, lessThan(1100));
          expect(
            delegate.crossAxisCount,
            resolvePagerColumnCount(contentWidth),
          );
          final listCtx = tester.element(
            find.descendant(
              of: find.byType(BrowserScreen),
              matching: find.byType(ComicList),
            ),
          );
          final rowOffset =
              comicListOffsetAtIndex(listCtx, delegate.crossAxisCount) -
              comicListOffsetAtIndex(listCtx, 0);
          expect(delegate.mainAxisExtent, closeTo(rowOffset - 10.0, 0.5));
          expect(
            comicListIndexAtOffset(listCtx, rowOffset + 1.0, 24),
            delegate.crossAxisCount,
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );

      testWidgets(
        'PopScope returns to Home from other tabs and requires double back within 2s on Home',
        (tester) async {
          await initEnv(tester, 'adaptive_shell_pop_guard_');

          await tester.binding.setSurfaceSize(const Size(420, 800));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          var now = DateTime(2026, 12, 26, 12, 0, 0);
          var exitCalls = 0;

          await tester.pumpWidget(
            MaterialApp(
              navigatorObservers: [routeObserver],
              home: AppScreen(
                initialIndex: 1,
                nowProvider: () => now,
                onExitApp: () => exitCalls++,
              ),
            ),
          );
          await pumpUntil(
            tester,
            () => find.text('更新漫画-1').evaluate().isNotEmpty,
          );
          expect(
            tester
                .widget<BottomNavigationBar>(find.byKey(mainBottomNavKey))
                .currentIndex,
            1,
          );

          // First system back on 更新 switches to 首页 without exiting.
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<BottomNavigationBar>(find.byKey(mainBottomNavKey))
                .currentIndex,
            0,
          );
          expect(exitCalls, 0);

          // First back on 首页 shows toast and does not exit.
          await tester.binding.handlePopRoute();
          await tester.pump();
          expect(find.text('再按一次退出应用'), findsOneWidget);
          expect(exitCalls, 0);

          // Second back within 2s exits.
          now = now.add(const Duration(milliseconds: 1200));
          await tester.binding.handlePopRoute();
          await tester.pump();
          expect(exitCalls, 1);

          // Drain styled_toast and storage timers cleanly.
          await tester.pumpWidget(const SizedBox.shrink());
          for (var i = 0; i < 6; i++) {
            await tester.pump();
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 25)),
            );
            await tester.pump(const Duration(milliseconds: 50));
          }
          await tester.pump(const Duration(seconds: 12));
        },
      );

      testWidgets(
        're-tapping active tab scrolls to top across all 4 tabs and respects reduced motion',
        (tester) async {
          await initEnv(tester, 'adaptive_shell_reselect_');

          await tester.binding.setSurfaceSize(const Size(800, 800));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          await tester.pumpWidget(
            MediaQuery(
              data: const MediaQueryData(
                size: Size(800, 800),
                disableAnimations: true,
              ),
              child: MaterialApp(
                navigatorObservers: [routeObserver],
                home: const AppScreen(),
              ),
            ),
          );
          await pumpUntil(tester, () => find.text('分区1').evaluate().isNotEmpty);

          Future<void> tapRailTab(String label) async {
            await tester.tap(
              find.descendant(
                of: find.byKey(mainNavRailKey),
                matching: find.text(label),
              ),
            );
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 120));
          }

          // 1) Home tab scroll + re-tap.
          final homeScrollable = find
              .descendant(
                of: find.byKey(
                  const PageStorageKey<String>('home_sections_list'),
                ),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.drag(homeScrollable, const Offset(0, -400));
          await tester.pumpAndSettle();
          expect(
            tester.state<ScrollableState>(homeScrollable).position.pixels,
            greaterThan(100),
          );
          await tapRailTab('首页');
          expect(
            tester.state<ScrollableState>(homeScrollable).position.pixels,
            closeTo(0.0, 1.0),
          );

          // 2) Updates tab scroll + re-tap.
          await tapRailTab('更新');
          await pumpUntil(
            tester,
            () => find.text('更新漫画-1').evaluate().isNotEmpty,
          );
          final updatesScrollable = find
              .descendant(
                of: find.byType(BrowserScreen),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.drag(updatesScrollable, const Offset(0, -400));
          await tester.pumpAndSettle();
          expect(
            tester.state<ScrollableState>(updatesScrollable).position.pixels,
            greaterThan(100),
          );
          await tapRailTab('更新');
          await tester.pumpAndSettle();
          expect(
            tester.state<ScrollableState>(updatesScrollable).position.pixels,
            closeTo(0.0, 1.0),
          );

          // 3) Rank tab scroll + re-tap.
          await tapRailTab('排行');
          await pumpUntil(
            tester,
            () => find.text('日榜漫画-1').evaluate().isNotEmpty,
          );
          final rankScrollable = find
              .descendant(
                of: find.descendant(
                  of: find.byType(RankScreen),
                  matching: find.byType(ComicList),
                ),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.drag(rankScrollable, const Offset(0, -400));
          await tester.pumpAndSettle();
          expect(
            tester.state<ScrollableState>(rankScrollable).position.pixels,
            greaterThan(100),
          );
          await tapRailTab('排行');
          await tester.pumpAndSettle();
          expect(
            tester.state<ScrollableState>(rankScrollable).position.pixels,
            closeTo(0.0, 1.0),
          );

          // 4) Bookshelf tab scroll + re-tap.
          await tapRailTab('我的书架');
          await pumpUntil(
            tester,
            () => find.text('收藏作品-1').evaluate().isNotEmpty,
          );
          final favScrollable = find
              .descendant(
                of: find.descendant(
                  of: find.byType(FavouriteScreen),
                  matching: find.byType(ComicList),
                ),
                matching: find.byType(Scrollable),
              )
              .first;
          await tester.drag(favScrollable, const Offset(0, -400));
          await tester.pumpAndSettle();
          expect(
            tester.state<ScrollableState>(favScrollable).position.pixels,
            greaterThan(100),
          );
          await tapRailTab('我的书架');
          await tester.pumpAndSettle();
          expect(
            tester.state<ScrollableState>(favScrollable).position.pixels,
            closeTo(0.0, 1.0),
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );

      testWidgets(
        'PagerViewMode.info stays single column with readable max-width padding on wide containers',
        (tester) async {
          await initEnv(
            tester,
            'adaptive_info_width_',
            viewMode: PagerViewMode.info,
            loggedIn: false,
          );

          await tester.binding.setSurfaceSize(const Size(1280, 800));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final comics = List<ComicSimple>.generate(
            4,
            (i) => ComicSimple(
              id: 100 + i,
              title: '信息模式作品-${i + 1}',
              cover: '',
              favouriteId: 0,
              pageCount: 20,
            ),
          );

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(body: ComicList(data: comics)),
            ),
          );
          await tester.pump();

          final listView = tester.widget<ListView>(find.byType(ListView));
          final padding = listView.padding! as EdgeInsets;
          expect(padding.left, closeTo((1280.0 - 840.0) / 2.0, 0.5));
          expect(padding.right, closeTo((1280.0 - 840.0) / 2.0, 0.5));
          expect(currentComicListCrossAxisCount(), 1);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );
    },
  );
}
