import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/history.dart' as history;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart' show ComicSimple;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/components/feed_prefetch_controller.dart'
    show FeedVisibilityScope;
import 'package:wnacg/screens/rank_category_filter.dart';
import 'package:wnacg/screens/rank_position_store.dart';
import 'package:wnacg/screens/rank_screen.dart';

const _hostA = 'https://rank-tab-a.example.com';
const _hostB = 'https://rank-tab-b.example.com';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Rank TabBarView test rejects direct network');
}

http.Response _rankingPage(
  String period,
  int page, {
  String prefix = '',
  int maxPage = 2,
}) {
  final cards = StringBuffer();
  for (var index = 1; index <= 12; index++) {
    final id = page * 1000 + index;
    final title = '$prefix$period-$page-$index';
    cards.write('''
<li class="gallary_item">
  <div class="pic_box"><a href="/photos-index-aid-$id.html" title="$title">
    <img src="/cover/$id.webp" /></a></div>
  <div class="info"><div class="title"><a href="/photos-index-aid-$id.html">$title</a></div></div>
</li>''');
  }
  final links = [
    for (var n = 1; n <= maxPage; n++)
      if (n == page)
        '<span class="thispage">$n</span>'
      else
        '<a href="/albums-favorite_ranking-page-$n-type-$period-cate.html">$n</a>',
  ].join();
  return http.Response.bytes(
    utf8.encode('''<html><body>
<div class="gallary_wrap"><ul class="cc">$cards</ul></div>
<div class="paginator">$links</div>
</body></html>'''),
    200,
    headers: const {'content-type': 'text/html; charset=utf-8'},
  );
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
    cache.resetImageCacheForTest();
    HttpOverrides.global = originalOverrides;
    await closeStorage();
    final dir = root;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  Future<void> initRankEnv(
    WidgetTester tester,
    String prefix, {
    PagerControllerMode mode = PagerControllerMode.stream,
  }) async {
    tester.view.physicalSize = const Size(410, 800);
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
    });
  }

  Future<void> waitUntil(
    WidgetTester tester,
    bool Function() condition, {
    required String reason,
  }) async {
    final timer = Stopwatch()..start();
    while (timer.elapsed < const Duration(seconds: 8)) {
      await tester.pump(const Duration(milliseconds: 30));
      if (condition()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    fail(reason);
  }

  testWidgets(
    'swipe and tap switching preserve scroll state without refetch, keep unvisited tabs lazy, and update visibility/FAB/bookmark',
    (tester) async {
      await initRankEnv(tester, 'rank_tabbarview_swipe_');
      final positionStorage = <String, String>{};
      final positionStore = RankPositionStore(
        readProperty: (k) async => positionStorage[k] ?? '',
        writeProperty: (k, v) async => positionStorage[k] = v,
      );
      await positionStore.save(
        const RankBrowsePosition(
          period: 'day',
          category: _hostA,
          page: 1,
          comicId: 1001,
          comicTitle: 'day-1-1',
          indexInPage: 0,
          savedAtMillis: 10,
        ),
      );
      final filterStorage = <String, String>{};
      final filterStore = RankCategoryFilterStore(
        readProperty: (k) async => filterStorage[k] ?? '',
        writeProperty: (k, v) async => filterStorage[k] = v,
      );

      final requests = <(String origin, String period, int page)>[];
      site.setSiteHttpClient(
        MockClient((request) async {
          final match = RegExp(
            r'^/albums-favorite_ranking(?:-page-(\d+))?-type-(day|week|month|year)-cate\.html$',
          ).firstMatch(request.url.path);
          if (match == null) {
            throw StateError('Unexpected path: ${request.url.path}');
          }
          final page = int.parse(match.group(1) ?? '1');
          final period = match.group(2)!;
          requests.add((request.url.origin, period, page));
          final prefix = request.url.origin == _hostB ? 'b-' : '';
          return _rankingPage(period, page, prefix: prefix);
        }),
      );

      final parentActive = ValueNotifier<bool>(true);
      addTearDown(parentActive.dispose);

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: ValueListenableBuilder<bool>(
            valueListenable: parentActive,
            builder: (context, active, _) => FeedVisibilityScope(
              isActive: active,
              child: RankScreen(
                inMainTab: true,
                positionStore: positionStore,
                filterStore: filterStore,
              ),
            ),
          ),
        ),
      );

      await waitUntil(
        tester,
        () => find.text('day-1-1').evaluate().isNotEmpty,
        reason: 'Day page 1 did not load. Requests: $requests',
      );
      // Only day tab loaded; week/month/year remain lazy.
      expect(requests, [(_hostA, 'day', 1)]);
      expect(find.byType(TabBarView), findsOneWidget);

      // Scroll day tab down past back-to-top threshold.
      final dayScrollable = find.descendant(
        of: find.byType(ComicPager),
        matching: find.byType(Scrollable),
      );
      await tester.drag(dayScrollable, const Offset(0, -600));
      await tester.pumpAndSettle();
      await waitUntil(
        tester,
        () => find.byKey(rankBackToTopButtonKey).evaluate().isNotEmpty,
        reason: 'Back-to-top FAB did not appear after scrolling day tab',
      );
      final dayPixelsBeforeSwitch =
          tester.state<ScrollableState>(dayScrollable).position.pixels;
      expect(dayPixelsBeforeSwitch, greaterThan(comicPagerBackToTopScrollThresholdPx));

      // Swipe left horizontally to week tab.
      await tester.fling(find.byType(TabBarView), const Offset(-350, 0), 1000);
      await tester.pumpAndSettle();
      await waitUntil(
        tester,
        () => find.text('week-1-1').evaluate().isNotEmpty,
        reason: 'Week tab did not load after horizontal swipe. Requests: $requests',
      );
      // Month and year are still lazy; day was not refetched.
      expect(requests.where((r) => r.$2 == 'month' || r.$2 == 'year'), isEmpty);
      expect(requests.where((r) => r.$2 == 'day' && r.$3 == 1), hasLength(1));
      // Week tab is at top -> FAB hidden; week has no saved bookmark -> unsaved icon.
      expect(find.byKey(rankBackToTopButtonKey), findsNothing);
      final weekBookmarkIcon =
          (tester.widget<IconButton>(find.byKey(rankPositionActionKey)).icon as Icon)
              .icon;
      expect(weekBookmarkIcon, Icons.bookmark_add_outlined);

      // Verify FeedVisibilityScope: kept-alive off-screen day pane is inactive, week pane is active.
      final pagerElements = find
          .byType(ComicPager, skipOffstage: false)
          .evaluate()
          .toList();
      expect(pagerElements, hasLength(2));
      final activeFlags = [
        for (final element in pagerElements)
          FeedVisibilityScope.isActiveOf(element),
      ];
      expect(activeFlags, [false, true]);

      // Parent FeedVisibilityScope(isActive: false) deactivates all panes.
      parentActive.value = false;
      await tester.pump();
      expect(
        [
          for (final element in find
              .byType(ComicPager, skipOffstage: false)
              .evaluate())
            FeedVisibilityScope.isActiveOf(element),
        ],
        [false, false],
      );
      parentActive.value = true;
      await tester.pump();

      // Swipe right back to day tab: scroll offset, FAB, and bookmark restore with zero page-1 refetch.
      final dayPage1CountBeforeReturn =
          requests.where((r) => r.$2 == 'day' && r.$3 == 1).length;
      await tester.fling(find.byType(TabBarView), const Offset(350, 0), 1000);
      await tester.pumpAndSettle();
      expect(
        requests.where((r) => r.$2 == 'day' && r.$3 == 1).length,
        dayPage1CountBeforeReturn,
        reason: 'Returning to kept-alive day tab must not refetch page 1',
      );
      final dayPixelsAfterReturn = tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byType(ComicPager).first,
              matching: find.byType(Scrollable),
            ),
          )
          .position
          .pixels;
      expect(dayPixelsAfterReturn, closeTo(dayPixelsBeforeSwitch, 1.0));
      expect(find.byKey(rankBackToTopButtonKey), findsOneWidget);
      final dayBookmarkIcon =
          (tester.widget<IconButton>(find.byKey(rankPositionActionKey)).icon as Icon)
              .icon;
      expect(dayBookmarkIcon, Icons.bookmark_rounded);

      // Host switch resets all panes and fetches fresh page 1 for active tab.
      host_config.host = _hostB;
      host_config.hostEvent.broadcast();
      await waitUntil(
        tester,
        () => find.text('b-day-1-1').evaluate().isNotEmpty,
        reason: 'Host switch did not reset and reload day tab. Requests: $requests',
      );
      expect(requests.any((r) => r.$1 == _hostB && r.$2 == 'day' && r.$3 == 1), isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'tracks partial filter failure counts independently per ranking period',
    (tester) async {
      await initRankEnv(
        tester,
        'rank_tabbarview_partial_',
        mode: PagerControllerMode.pager,
      );
      final filterKey = rankCategoryFilterPropertyKey(origin: _hostA);
      final filterStorage = <String, String>{
        filterKey: RankCategoryFilter(categoryIds: const ['5', '1']).toEncodedJson(),
      };
      final filterStore = RankCategoryFilterStore(
        readProperty: (k) async => filterStorage[k] ?? '',
        writeProperty: (k, v) async => filterStorage[k] = v,
      );
      final positionStorage = <String, String>{};
      final positionStore = RankPositionStore(
        readProperty: (k) async => positionStorage[k] ?? '',
        writeProperty: (k, v) async => positionStorage[k] = v,
      );

      site.setSiteHttpClient(
        MockClient((request) async {
          final path = request.url.path;
          // Day period: cate-1 fails (partial failure 1/2), cate-5 succeeds.
          if (path.contains('-type-day-cate-1.html')) {
            return http.Response('upstream error', 500);
          }
          if (path.contains('-type-day-cate-5.html')) {
            return _rankingPage('day-c5', 1, maxPage: 1);
          }
          // Week period: both cate-5 and cate-1 succeed (0/2 failures).
          if (path.contains('-type-week-cate-5.html')) {
            return _rankingPage('week-c5', 1, maxPage: 1);
          }
          if (path.contains('-type-week-cate-1.html')) {
            return _rankingPage('week-c1', 1, maxPage: 1);
          }
          return _rankingPage('all', 1, maxPage: 1);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: RankScreen(
            inMainTab: true,
            positionStore: positionStore,
            filterStore: filterStore,
          ),
        ),
      );

      await waitUntil(
        tester,
        () => find.text('day-c5-1-1').evaluate().isNotEmpty,
        reason: 'Day filtered page did not load',
      );
      expect(find.textContaining('部分分类加载失败（1/2）'), findsOneWidget);

      // Switch to week tab: no partial failure warning.
      await tester.tap(find.text('周榜'));
      await tester.pumpAndSettle();
      await waitUntil(
        tester,
        () => find.text('week-c5-1-1').evaluate().isNotEmpty,
        reason: 'Week filtered page did not load',
      );
      expect(find.textContaining('部分分类加载失败'), findsNothing);

      // Switch back to day tab: day partial failure warning is preserved.
      await tester.tap(find.text('日榜'));
      await tester.pumpAndSettle();
      expect(find.textContaining('部分分类加载失败（1/2）'), findsOneWidget);

      // Resetting filter clears all panes and active filter bar.
      await tester.tap(find.byKey(rankActiveFilterResetKey));
      await waitUntil(
        tester,
        () => find.text('all-1-1').evaluate().isNotEmpty,
        reason: 'Resetting filter did not reload unfiltered day page',
      );
      expect(find.byKey(rankActiveFilterBarKey), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'kept-alive rank tabs refresh viewed badges immediately when showViewedMark toggles',
    (tester) async {
      await initRankEnv(tester, 'rank_tabbarview_viewed_toggle_');
      await tester.runAsync(() async {
        await writeProperty('showViewedMark', 'false');
        await initShowViewedMark();
        await history.saveViewInfo(
          const ComicSimple(
            id: 1001,
            title: 'day-1-1',
            cover: '/cover/1001.webp',
            favouriteId: 0,
          ),
        );
      });

      final requests = <(String period, int page)>[];
      site.setSiteHttpClient(
        MockClient((request) async {
          final match = RegExp(
            r'^/albums-favorite_ranking(?:-page-(\d+))?-type-(day|week|month|year)-cate\.html$',
          ).firstMatch(request.url.path);
          if (match == null) {
            throw StateError('Unexpected path: ${request.url.path}');
          }
          final page = int.parse(match.group(1) ?? '1');
          final period = match.group(2)!;
          requests.add((period, page));
          return _rankingPage(period, page, maxPage: 1);
        }),
      );

      final positionStorage = <String, String>{};
      final positionStore = RankPositionStore(
        readProperty: (k) async => positionStorage[k] ?? '',
        writeProperty: (k, v) async => positionStorage[k] = v,
      );
      final filterStorage = <String, String>{};
      final filterStore = RankCategoryFilterStore(
        readProperty: (k) async => filterStorage[k] ?? '',
        writeProperty: (k, v) async => filterStorage[k] = v,
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: RankScreen(
            inMainTab: true,
            positionStore: positionStore,
            filterStore: filterStore,
          ),
        ),
      );

      await waitUntil(
        tester,
        () => find.text('day-1-1').evaluate().isNotEmpty,
        reason: 'Day page 1 did not load',
      );
      expect(find.byIcon(Icons.visibility), findsNothing);

      // Visit week tab so day tab is kept alive offstage.
      await tester.tap(find.text('周榜'));
      await tester.pumpAndSettle();
      await waitUntil(
        tester,
        () => find.text('week-1-1').evaluate().isNotEmpty,
        reason: 'Week page 1 did not load',
      );
      final requestCountBeforeToggle = requests.length;

      // Toggle showViewedMark ON while day tab is offstage and kept alive.
      showViewedMark = true;
      showViewedMarkEvent.broadcast();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pumpAndSettle();

      // Switch back to day tab: viewed badge is shown immediately with zero refetch.
      await tester.tap(find.text('日榜'));
      await tester.pumpAndSettle();
      await waitUntil(
        tester,
        () => find.byIcon(Icons.visibility).evaluate().isNotEmpty,
        reason: 'Viewed badge did not appear on kept-alive day tab after toggle',
      );
      expect(requests.length, requestCountBeforeToggle);

      // Toggle showViewedMark OFF: viewed badge disappears immediately.
      showViewedMark = false;
      showViewedMarkEvent.broadcast();
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.visibility), findsNothing);

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
