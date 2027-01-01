import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/jm_bridge.dart' as jm;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/numeric_search_source.dart' as numeric_source;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/components/comic_pager.dart'
    show comicPagerBackToTopScrollThresholdPx;
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/search_screen.dart';

const _hostA = 'https://btt-feed-a.example.com';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Offline test forbids direct network');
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

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const {'content-type': 'text/html; charset=utf-8'},
  );
}

String _galleryListHtml(
  String prefix, {
  int page = 1,
  int maxPage = 2,
  int count = 16,
  String? nextHref,
  String? prevHref,
}) {
  final cards = StringBuffer();
  for (var i = 1; i <= count; i++) {
    final id = page * 1000 + i;
    final title = '$prefix-P$page-$i';
    cards.write('''
<li class="gallary_item">
  <div class="pic_box"><a href="/photos-index-aid-$id.html" title="$title">
    <img src="/cover/$id.webp" /></a></div>
  <div class="info"><div class="title"><a href="/photos-index-aid-$id.html">$title</a></div></div>
</li>''');
  }
  final paginator = StringBuffer();
  if (prevHref != null) {
    paginator.write('<span class="prev"><a href="$prevHref">上一页</a></span>');
  }
  for (var p = 1; p <= maxPage; p++) {
    if (p == page) {
      paginator.write('<span class="thispage">$p</span>');
    } else {
      paginator.write('<a href="/albums-index-page-$p.html">$p</a>');
    }
  }
  if (nextHref != null) {
    paginator.write('<span class="next"><a href="$nextHref">下一页</a></span>');
  }
  return '''<!doctype html><html><body>
<div class="gallary_wrap"><ul class="cc">$cards</ul></div>
<div class="paginator">$paginator</div>
</body></html>''';
}

String _favoritesHtml({
  required List<({int id, String name})> folders,
  required int count,
  int page = 1,
}) {
  final folderLinks = folders
      .map((f) => '<a href="/users-users_fav-c-${f.id}.html">${f.name}</a>')
      .join('\n');
  final items = StringBuffer();
  for (var i = 1; i <= count; i++) {
    final id = 5000 + i;
    final title = '书架作品-$i';
    items.write('''
<li class="gallary_item">
  <a href="/photos-index-aid-$id.html" title="$title">$title</a>
  <a href="/users-fav_del-aid-${9000 + i}.html">删除</a>
</li>''');
  }
  return '''<!doctype html><html><body>
<p class="nikename_p">tester</p>
<div class="fav_folder">$folderLinks</div>
<div class="gallary_wrap"><ul class="cc">$items</ul></div>
<div class="paginator"><span class="thispage">$page</span></div>
</body></html>''';
}

void main() {
  Directory? root;
  HttpOverrides? originalOverrides;

  setUp(() {
    root = null;
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    cache.resetImageCacheForTest();
    HttpOverrides.global = originalOverrides;
    await closeStorage();
    final dir = root;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  Future<void> initEnv(
    WidgetTester tester,
    String prefix, {
    PagerControllerMode mode = PagerControllerMode.stream,
    Size size = const Size(410, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(prefix);
      root = dir;
      await initStorage(root: dir.path);
      host_config.host = _hostA;
      await writeProperty('pager_controller_mode', mode.toString());
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await writeProperty('show_viewed_mark', 'false');
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await numeric_source.initNumericSearchSource();
    });
  }

  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() condition, {
    required String reason,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final sw = Stopwatch()..start();
    while (!condition()) {
      if (sw.elapsed > timeout) {
        fail('Timed out waiting for: $reason');
      }
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  ScrollableState activeScrollable(WidgetTester tester) {
    final scrollables = tester.stateList<ScrollableState>(
      find.byType(Scrollable),
    );
    return scrollables.firstWhere(
      // The outgoing feed skeleton remains mounted during the cross-fade.
      (s) =>
          s.widget.axisDirection == AxisDirection.down &&
          s.position.physics.shouldAcceptUserOffset(s.position),
    );
  }

  testWidgets(
    'BrowserScreen: 160px threshold, one-tap return without network reload, reduce-motion jump, and multi-select suppression',
    (WidgetTester tester) async {
      await initEnv(tester, 'btt_browser_', mode: PagerControllerMode.stream);
      var page1Fetches = 0;
      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.path.contains('albums')) {
            page1Fetches++;
            return _utf8Html(_galleryListHtml('更新', page: 1, maxPage: 1));
          }
          return _utf8Html('<html></html>');
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const MediaQuery(
            data: MediaQueryData(size: Size(410, 800), disableAnimations: true),
            child: BrowserScreen(inMainTab: true),
          ),
        ),
      );

      await waitUntil(
        tester,
        () => find.text('更新-P1-1').evaluate().isNotEmpty,
        reason: 'BrowserScreen page 1 loaded',
      );
      expect(page1Fetches, 1);
      expect(find.byKey(browserBackToTopButtonKey), findsNothing);

      // Scroll below 160px threshold -> stays hidden.
      final scrollable = activeScrollable(tester);
      scrollable.position.jumpTo(comicPagerBackToTopScrollThresholdPx - 10);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(browserBackToTopButtonKey), findsNothing);

      // Scroll past 160px threshold -> appears.
      scrollable.position.jumpTo(comicPagerBackToTopScrollThresholdPx + 200);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(browserBackToTopButtonKey), findsOneWidget);

      // Enter multi-select -> button suppressed immediately.
      await tester.tap(find.text('选择'));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(browserBackToTopButtonKey), findsNothing);

      // Exit multi-select -> button reappears while still scrolled.
      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(browserBackToTopButtonKey), findsOneWidget);

      // Tap back-to-top with disableAnimations (reduce motion) -> instant jump to 0 without reload.
      await tester.tap(find.byKey(browserBackToTopButtonKey));
      await tester.pump();
      await tester.pump();
      expect(scrollable.position.pixels, closeTo(0, 1.0));
      expect(page1Fetches, 1);
      await tester.pump();
      expect(find.byKey(browserBackToTopButtonKey), findsNothing);
    },
  );

  testWidgets(
    'BrowserScreen sequentialOnly uploader feed: scrolls to top on page 1 without reload and hides on paged page 2',
    (WidgetTester tester) async {
      await initEnv(tester, 'btt_uploader_', mode: PagerControllerMode.pager);
      var page1Fetches = 0;
      site.setSiteHttpClient(
        MockClient((request) async {
          final path = request.url.path;
          if (path.contains('page-2')) {
            return _utf8Html(
              _galleryListHtml(
                '上传者',
                page: 2,
                maxPage: 2,
                prevHref: '/albums-user-uid-42.html',
              ),
            );
          }
          page1Fetches++;
          return _utf8Html(
            _galleryListHtml(
              '上传者',
              page: 1,
              maxPage: 2,
              nextHref: '/albums-user-page-2-uid-42.html',
            ),
          );
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const BrowserScreen(
            uploader: Uploader(
              name: 'alice',
              uid: '42',
              listPath: '/albums-user-uid-42.html',
            ),
            uploaderOrigin: _hostA,
          ),
        ),
      );

      await waitUntil(
        tester,
        () => find.text('上传者-P1-1').evaluate().isNotEmpty,
        reason: 'Uploader page 1 loaded',
      );
      expect(page1Fetches, 1);

      final scrollable = activeScrollable(tester);
      scrollable.position.jumpTo(320);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(browserBackToTopButtonKey), findsOneWidget);

      await tester.tap(find.byKey(browserBackToTopButtonKey));
      await tester.pumpAndSettle();
      expect(scrollable.position.pixels, closeTo(0, 1.0));
      expect(page1Fetches, 1);

      // Advance to page 2 in sequentialOnly pager mode -> button must stay hidden.
      await tester.tap(find.text('下一页'));
      await waitUntil(
        tester,
        () => find.text('上传者-P2-1').evaluate().isNotEmpty,
        reason: 'Uploader page 2 loaded',
      );
      final scrollableP2 = activeScrollable(tester);
      scrollableP2.position.jumpTo(320);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(browserBackToTopButtonKey), findsNothing);
    },
  );

  testWidgets(
    'SearchScreen: omitted on landing, scrolls to top without reload, and rebinds immediately in dual-source mode',
    (WidgetTester tester) async {
      await initEnv(tester, 'btt_search_', mode: PagerControllerMode.stream);
      var digitsFetches = 0;
      site.setSiteHttpClient(
        MockClient((request) async {
          final q = request.url.queryParameters['q'] ?? '';
          if (q == '123456') {
            digitsFetches++;
            return _utf8Html(_galleryListHtml('编号结果', page: 1, maxPage: 1));
          }
          return _utf8Html(_galleryListHtml('标题结果', page: 1, maxPage: 1));
        }),
      );

      // 1. Landing view omits back-to-top FAB.
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const SearchScreen(keyword: ''),
        ),
      );
      await tester.pump();
      expect(find.byKey(searchBackToTopButtonKey), findsNothing);

      // 2. Dual-source mode (`_both`): digits + resolved JM title.
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: SearchScreen(
            keyword: '123456',
            jmMetadataFetcher: (_) async => const jm.JmAlbumMetadata(
              jmId: '123456',
              title: '测试标题',
              author: '测试作者',
            ),
          ),
        ),
      );

      await waitUntil(
        tester,
        () =>
            find.text('编号结果-P1-1').evaluate().isNotEmpty &&
            find.byKey(searchTitleSourceKey).evaluate().isNotEmpty,
        reason: 'Dual-source search loaded',
      );
      expect(digitsFetches, 1);

      // Ensure digits tab is active and scroll past 160px.
      await tester.tap(find.byKey(searchDigitSourceKey));
      await tester.pump();
      final digitsScrollable = activeScrollable(tester);
      digitsScrollable.position.jumpTo(360);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(searchBackToTopButtonKey), findsOneWidget);

      // Switch to title tab (at offset 0) -> FAB hides immediately.
      await tester.tap(find.byKey(searchTitleSourceKey));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(searchBackToTopButtonKey), findsNothing);

      // Switch back to digits tab (still at offset 360) -> FAB reappears immediately.
      await tester.tap(find.byKey(searchDigitSourceKey));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(searchBackToTopButtonKey), findsOneWidget);

      // Tap back-to-top -> scrolls to 0 without refetching digits.
      await tester.tap(find.byKey(searchBackToTopButtonKey));
      await tester.pumpAndSettle();
      expect(digitsScrollable.position.pixels, closeTo(0, 1.0));
      expect(digitsFetches, 1);
      expect(find.byKey(searchBackToTopButtonKey), findsNothing);
    },
  );

  testWidgets(
    'FavouriteScreen: back-to-top scrolls without reload and hides on multi-select and sign-out',
    (WidgetTester tester) async {
      await initEnv(tester, 'btt_fav_', mode: PagerControllerMode.stream);
      final sessionStore = _MemorySessionStore();
      await sessionStore.writeCookie(_hostA, 'uid=1; auth=ok');
      var favPageFetches = 0;

      account.configureAccountServiceForTest(
        account.AccountService(
          store: sessionStore,
          client: MockClient((request) async {
            final path = request.url.path;
            if (path.contains('users-users_fav')) {
              favPageFetches++;
              return _utf8Html(
                _favoritesHtml(
                  folders: const [(id: 11, name: '默认收藏')],
                  count: 16,
                ),
              );
            }
            return _utf8Html('''<!doctype html><html><body>
<p class="nikename_p">tester</p>
<a href="/users-users_fav.html">我的收藏</a>
<a href="/?ctl=users&amp;act=logout">退出登錄</a>
</body></html>''');
          }),
        ),
      );

      await tester.runAsync(() async {
        await login_state.initLogin();
      });
      expect(login_state.loginState, login_state.LoginState.success);

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const FavouriteScreen(inMainTab: true),
        ),
      );

      await waitUntil(
        tester,
        () => find.text('书架作品-1').evaluate().isNotEmpty,
        reason: 'FavouriteScreen loaded',
      );
      final fetchesAfterLoad = favPageFetches;
      expect(find.byKey(favouriteBackToTopButtonKey), findsNothing);

      final scrollable = activeScrollable(tester);
      scrollable.position.jumpTo(360);
      await tester.pump();
      await tester.pump();
      final fabFinder = find.byKey(favouriteBackToTopButtonKey);
      expect(fabFinder, findsOneWidget);
      expect(tester.widget<FloatingActionButton>(fabFinder).tooltip, '回到书架顶部');

      // Multi-select hides FAB.
      await tester.tap(find.text('选择'));
      await tester.pump();
      await tester.pump();
      expect(fabFinder, findsNothing);

      // Cancel multi-select restores FAB.
      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.pump();
      expect(fabFinder, findsOneWidget);

      // Tap back-to-top -> scrolls to 0 without refetch.
      await tester.tap(fabFinder);
      await tester.pumpAndSettle();
      expect(scrollable.position.pixels, closeTo(0, 1.0));
      expect(favPageFetches, fetchesAfterLoad);
      expect(fabFinder, findsNothing);

      // Scroll again, then sign out -> FAB hides immediately.
      scrollable.position.jumpTo(360);
      await tester.pump();
      await tester.pump();
      expect(fabFinder, findsOneWidget);

      await tester.runAsync(() async {
        await login_state.logout();
      });
      await tester.pump();
      await tester.pump();
      expect(fabFinder, findsNothing);
    },
  );
}
