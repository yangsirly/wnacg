import 'dart:async';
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
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/rank_position_store.dart';
import 'package:wnacg/screens/rank_screen.dart';

const _host = 'https://rank-preload.example.com';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Rank preload fixture rejects direct network');
}

http.Response _rankingPage(String period, int page, {int maxPage = 3}) {
  final cards = StringBuffer();
  for (var index = 1; index <= 12; index++) {
    final id = page * 1000 + index;
    final title = '$period-$page-$index';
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

  Future<void> initStreamRankEnv(WidgetTester tester, String prefix) async {
    tester.view.physicalSize = const Size(410, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(prefix);
      root = dir;
      await initStorage(root: dir.path);
      host_config.host = _host;
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.stream.toString(),
      );
      await writeProperty(
        'pager_view_mode',
        PagerViewMode.info.toString(),
      );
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

  Finder pagerScrollable() => find.descendant(
        of: find.byType(ComicPager),
        matching: find.byType(Scrollable),
      );

  double currentPixels(WidgetTester tester) =>
      tester.state<ScrollableState>(pagerScrollable()).position.pixels;

  Finder savedPositionAction({int? page}) => find.byWidgetPredicate(
        (widget) =>
            widget is IconButton &&
            widget.key == rankPositionActionKey &&
            widget.onPressed != null &&
            widget.icon is Icon &&
            (widget.icon as Icon).icon == Icons.bookmark_rounded &&
            (page == null || widget.tooltip == '已存第 $page 页位置，点击管理'),
        description: 'enabled saved rank position action',
      );

  Future<void> tapRestoreFromBookmarkSheet(
    WidgetTester tester, {
    int? page,
  }) async {
    final action = savedPositionAction(page: page);
    await waitUntil(
      tester,
      () => action.hitTestable().evaluate().isNotEmpty,
      reason: 'Saved rank position action did not become ready',
    );
    await tester.tap(action);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    final restoreTile = find.byKey(rankRestorePositionButtonKey);
    await waitUntil(
      tester,
      () => restoreTile.hitTestable().evaluate().isNotEmpty,
      reason: 'Bookmark restore action did not appear in sheet',
    );
    await tester.tap(restoreTile);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
  }

  Future<void> scrollToStartPage2Preload(
    WidgetTester tester,
    List<(String, int)> requests,
  ) async {
    final scrollable = pagerScrollable();
    await tester.drag(scrollable, const Offset(0, -500));
    await tester.pump(const Duration(milliseconds: 40));
    await tester.drag(scrollable, const Offset(0, -500));
    await waitUntil(
      tester,
      () =>
          requests.contains(('day', 2)) &&
          find.text('加载中').evaluate().isNotEmpty,
      reason: 'Stream pager did not enter page-2 preload. Requests: $requests',
    );
  }

  testWidgets(
    'stream rank back-to-top and loaded-page bookmark restore succeed during page-2 preload',
    (tester) async {
      await initStreamRankEnv(tester, 'rank_preload_top_');
      final storage = <String, String>{};
      final writes = <(String, String)>[];
      final store = RankPositionStore(
        readProperty: (key) async => storage[key] ?? '',
        writeProperty: (key, value) async {
          writes.add((key, value));
          storage[key] = value;
        },
      );
      final requests = <(String, int)>[];
      final page2Completer = Completer<http.Response>();

      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.url.origin, _host);
          final match = RegExp(
            r'^/albums-favorite_ranking(?:-page-(\d+))?-type-(day|week|month|year)-cate\.html$',
          ).firstMatch(request.url.path);
          if (match == null) {
            throw StateError('Unexpected rank path: ${request.url.path}');
          }
          final page = int.parse(match.group(1) ?? '1');
          final period = match.group(2)!;
          requests.add((period, page));
          if (period == 'day' && page == 2) {
            return page2Completer.future;
          }
          return _rankingPage(period, page);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: RankScreen(inMainTab: true, positionStore: store),
        ),
      );

      await waitUntil(
        tester,
        () => find.text('day-1-1').evaluate().isNotEmpty,
        reason: 'Page 1 did not load. Requests: $requests',
      );
      expect(requests, [('day', 1)]);

      // Save bookmark at top of page 1 before triggering stream preload.
      await tester.tap(find.byKey(rankPositionActionKey));
      await waitUntil(
        tester,
        () => savedPositionAction(page: 1).evaluate().isNotEmpty,
        reason: 'Saved bookmark state did not appear on top action',
      );
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(writes, hasLength(1));

      await scrollToStartPage2Preload(tester, requests);
      await waitUntil(
        tester,
        () => find.byKey(rankBackToTopButtonKey).evaluate().isNotEmpty,
        reason: 'Back-to-top button did not appear while scrolled down',
      );
      expect(currentPixels(tester), greaterThan(comicPagerBackToTopScrollThresholdPx));

      // Tap back-to-top while page 2 is actively loading (_joining == true).
      await tester.tap(find.byKey(rankBackToTopButtonKey));
      await waitUntil(
        tester,
        () => currentPixels(tester) < 1.0,
        reason: 'Back-to-top did not return to top during preload',
      );
      await waitUntil(
        tester,
        () => find.byKey(rankBackToTopButtonKey).evaluate().isEmpty,
        reason: 'Back-to-top button stayed visible after returning to top',
      );
      expect(find.text('回到顶部失败，请稍后重试'), findsNothing);
      expect(writes, hasLength(1));

      // Scroll down again while page 2 is STILL loading and restore page 1 bookmark.
      await tester.drag(pagerScrollable(), const Offset(0, -450));
      await tester.pump(const Duration(milliseconds: 50));
      expect(currentPixels(tester), greaterThan(comicPagerBackToTopScrollThresholdPx));

      await tapRestoreFromBookmarkSheet(tester, page: 1);
      await waitUntil(
        tester,
        () => currentPixels(tester) < 1.0,
        reason: 'Loaded-page bookmark restore failed during preload',
      );
      await waitUntil(
        tester,
        () => savedPositionAction(page: 1).evaluate().isNotEmpty,
        reason: 'Saved rank position action did not re-enable after restore',
      );
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(find.text('恢复位置失败，请稍后重试'), findsNothing);
      expect(await tester.runAsync(() => history.hasViewLog(1001)), isFalse);

      // Complete page 2 preload and verify stream finishes cleanly at top.
      page2Completer.complete(_rankingPage('day', 2));
      await waitUntil(
        tester,
        () => find.text('已加载 2 / 3 页').evaluate().isNotEmpty,
        reason: 'In-flight page 2 preload did not finish cleanly',
      );
      expect(currentPixels(tester), lessThan(1.0));
      expect(requests, [('day', 1), ('day', 2)]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'stream rank bookmark restore to page 3 during page-2 preload preempts page 2 and drops stale response',
    (tester) async {
      await initStreamRankEnv(tester, 'rank_preload_stale_');
      final storage = <String, String>{};
      final store = RankPositionStore(
        readProperty: (key) async => storage[key] ?? '',
        writeProperty: (key, value) async => storage[key] = value,
      );
      await store.save(
        const RankBrowsePosition(
          period: 'day',
          category: _host,
          page: 3,
          comicId: 3001,
          comicTitle: 'day-3-1',
          indexInPage: 0,
          savedAtMillis: 100,
        ),
      );

      final requests = <(String, int)>[];
      final page2Completer = Completer<http.Response>();

      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.url.origin, _host);
          final match = RegExp(
            r'^/albums-favorite_ranking(?:-page-(\d+))?-type-(day|week|month|year)-cate\.html$',
          ).firstMatch(request.url.path);
          if (match == null) {
            throw StateError('Unexpected rank path: ${request.url.path}');
          }
          final page = int.parse(match.group(1) ?? '1');
          final period = match.group(2)!;
          requests.add((period, page));
          if (period == 'day' && page == 2) {
            return page2Completer.future;
          }
          return _rankingPage(period, page);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: RankScreen(inMainTab: true, positionStore: store),
        ),
      );

      await waitUntil(
        tester,
        () =>
            find.text('day-1-1').evaluate().isNotEmpty &&
            savedPositionAction(page: 3).evaluate().isNotEmpty,
        reason: 'Page 1 and saved bookmark state did not appear',
      );
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);

      await scrollToStartPage2Preload(tester, requests);

      // Restore page 3 bookmark while page 2 is still in flight.
      await tapRestoreFromBookmarkSheet(tester, page: 3);
      await waitUntil(
        tester,
        () => find.text('day-3-1').evaluate().isNotEmpty,
        reason: 'Page 3 bookmark restore did not load page 3. Requests: $requests',
      );
      expect(find.text('恢复位置失败，请稍后重试'), findsNothing);
      expect(requests, [('day', 1), ('day', 2), ('day', 3)]);

      // Late stale page-2 response must be discarded by loadVersion guard.
      page2Completer.complete(_rankingPage('day', 2));
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(find.text('day-2-1'), findsNothing);
      expect(find.text('day-3-1'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'stream rank bookmark restore to page 2 reuses in-flight page-2 preload without duplicate request',
    (tester) async {
      await initStreamRankEnv(tester, 'rank_preload_reuse_');
      final storage = <String, String>{};
      final store = RankPositionStore(
        readProperty: (key) async => storage[key] ?? '',
        writeProperty: (key, value) async => storage[key] = value,
      );
      await store.save(
        const RankBrowsePosition(
          period: 'day',
          category: _host,
          page: 2,
          comicId: 2001,
          comicTitle: 'day-2-1',
          indexInPage: 0,
          savedAtMillis: 101,
        ),
      );

      final requests = <(String, int)>[];
      final page2Completer = Completer<http.Response>();

      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.url.origin, _host);
          final match = RegExp(
            r'^/albums-favorite_ranking(?:-page-(\d+))?-type-(day|week|month|year)-cate\.html$',
          ).firstMatch(request.url.path);
          if (match == null) {
            throw StateError('Unexpected rank path: ${request.url.path}');
          }
          final page = int.parse(match.group(1) ?? '1');
          final period = match.group(2)!;
          requests.add((period, page));
          if (period == 'day' && page == 2) {
            return page2Completer.future;
          }
          return _rankingPage(period, page);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: RankScreen(inMainTab: true, positionStore: store),
        ),
      );

      await waitUntil(
        tester,
        () =>
            find.text('day-1-1').evaluate().isNotEmpty &&
            savedPositionAction(page: 2).evaluate().isNotEmpty,
        reason: 'Page 1 and saved bookmark state did not appear',
      );
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);

      await scrollToStartPage2Preload(tester, requests);
      expect(requests, [('day', 1), ('day', 2)]);

      // Restore page 2 bookmark while page 2 preload is already in flight.
      await tapRestoreFromBookmarkSheet(tester, page: 2);
      expect(
        requests,
        [('day', 1), ('day', 2)],
        reason: 'Must reuse in-flight page 2 preload instead of duplicating GET',
      );

      page2Completer.complete(_rankingPage('day', 2));
      await waitUntil(
        tester,
        () =>
            find.text('day-2-1').evaluate().isNotEmpty &&
            savedPositionAction(page: 2).evaluate().isNotEmpty,
        reason: 'Page 2 bookmark restore did not finish after preload completed',
      );
      expect(find.text('恢复位置失败，请稍后重试'), findsNothing);
      expect(currentPixels(tester), greaterThan(1200));
      expect(requests, [('day', 1), ('day', 2)]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
