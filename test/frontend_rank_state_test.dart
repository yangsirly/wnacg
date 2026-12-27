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
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/lab/discover/creator_watch.dart'
    show creatorWatchController;
import 'package:wnacg/screens/rank_position_store.dart';
import 'package:wnacg/screens/rank_screen.dart';
import 'package:wnacg/screens/search_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

const _host = 'https://rank.example.com';
const _otherHost = 'https://other-rank.example.com';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Rank fixture rejects direct network');
}

http.Response _rankingPage(String period, int page) {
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
    for (final n in [1, 2])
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

  test(
    'rank bookmarks survive reopen and stay isolated by host and period',
    () async {
      final dir = await Directory.systemTemp.createTemp('frontend_rank_store_');
      root = dir;
      await initStorage(root: dir.path);
      const store = RankPositionStore();
      const day = RankBrowsePosition(
        period: 'day',
        category: _host,
        page: 2,
        comicId: 2004,
        comicTitle: 'day-2-4',
        indexInPage: 3,
        savedAtMillis: 42,
      );
      const week = RankBrowsePosition(
        period: 'week',
        category: _host,
        page: 1,
        comicId: 1002,
        comicTitle: 'week-1-2',
        indexInPage: 1,
        savedAtMillis: 43,
      );
      await store.save(day);
      await store.save(week);
      await closeStorage();
      await initStorage(root: dir.path);
      expect(await store.load(period: 'day', category: _host), day);
      expect(await store.load(period: 'week', category: _host), week);
      expect(await store.load(period: 'day', category: _otherHost), isNull);
      await store.clear(period: 'day', category: _host);
      expect(await store.load(period: 'day', category: _host), isNull);
      expect(await store.load(period: 'week', category: _host), week);
    },
  );

  test(
    'column defaults and legacy values normalize without overwriting storage',
    () async {
      for (final (raw, expected) in const [
        ('', pagerColumnNumberAuto),
        ('not-a-number', pagerColumnNumberAuto),
        ('4', 4),
        ('12', 6),
        ('0', pagerColumnNumberAuto),
      ]) {
        expect(
          normalizePagerColumnNumber(raw),
          expected,
          reason: 'stored value: "$raw"',
        );
      }
      final dir = await Directory.systemTemp.createTemp(
        'frontend_rank_columns_',
      );
      root = dir;
      await initStorage(root: dir.path);
      await writeProperty('pager_column_number', '12');
      await closeStorage();
      await initStorage(root: dir.path);
      await initPagerColumnCount();
      expect(pagerColumnNumber, 6);
      expect(await readProperty('pager_column_number'), '12');
    },
  );

  testWidgets('settings offer columns only for grid display', (tester) async {
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(
        'frontend_rank_settings_',
      );
      root = dir;
      await initStorage(root: dir.path);
      await host_config.initHost();
      await initTheme();
      await initVersion();
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await writeProperty('pager_column_number', '2');
      await initPagerViewMode();
      await initPagerControllerMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initDownloadThreadCount();
      await initContentConvert();
      await initNoReaderAnime();
      await initFullScreenPageNumber();
      await initViewLogClean();
      await initAutoCleanConfig();
      if (Platform.isAndroid || Platform.isIOS) await initAppOrientation();
      if (Platform.isAndroid) await initVolumeController();
    });
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(settingsCategoryAppearanceKey));
    await tester.pumpAndSettle();

    final scrollable = find
        .descendant(
          of: find.byType(SettingsCategoryScreen),
          matching: find.byType(Scrollable),
        )
        .first;

    Future<void> bringIntoView(Finder tile, {double delta = 120}) async {
      if (tile.evaluate().isEmpty) {
        await tester.scrollUntilVisible(tile, delta, scrollable: scrollable);
      }
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
    }

    final viewTile = find.byKey(settingsPagerViewModeKey);
    final columnTile = find.byKey(settingsPagerColumnNumberKey);
    await bringIntoView(columnTile);
    expect(tester.widget<ListTile>(columnTile).enabled, isFalse);
    expect(tester.widget<ListTile>(columnTile).onTap, isNull);
    await tester.tap(columnTile, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);

    await bringIntoView(viewTile, delta: -120);
    await tester.tap(viewTile);
    await tester.pumpAndSettle();
    await tester.tap(find.text('封面'));
    for (
      var i = 0;
      i < 30 && currentPagerViewMode != PagerViewMode.cover;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 25));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    expect(currentPagerViewMode, PagerViewMode.cover);

    await bringIntoView(columnTile);
    expect(tester.widget<ListTile>(columnTile).enabled, isTrue);
    expect(
      find.descendant(of: columnTile, matching: find.text('2 列')),
      findsOneWidget,
    );
    await tester.tap(columnTile);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog);
    expect(find.text('分页每行漫画数'), findsOneWidget);
    final options = tester.widgetList<ListTile>(
      find.descendant(of: dialog, matching: find.byType(ListTile)),
    );
    expect(options.map((option) => (option.title as Text).data), [
      '自动',
      '1 列',
      '2 列',
      '3 列',
      '4 列',
      '5 列',
      '6 列',
    ]);
    Navigator.of(tester.element(dialog)).pop();
    await tester.pumpAndSettle();
    expect(
      find.text('2 列'),
      findsOneWidget,
      reason: 'Cancel preserves the setting',
    );
    expect(pagerColumnNumber, 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
    'search header keeps search and sort without legacy layout sheet',
    (tester) async {
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp(
          'frontend_search_header_',
        );
        root = dir;
        await initStorage(root: dir.path);
        // Creator-watch storage must load outside fake time.
        await creatorWatchController.load();
        host_config.host = _host;
        await writeProperty('pager_view_mode', PagerViewMode.info.toString());
        await writeProperty(
          'pager_controller_mode',
          PagerControllerMode.stream.toString(),
        );
        await initPagerViewMode();
        await initPagerControllerMode();
        await initPagerColumnCount();
        await initShowViewedMark();
      });
      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.url.path, '/search/');
          return _rankingPage('search', 1);
        }),
      );
      await tester.pumpWidget(
        const MaterialApp(home: SearchScreen(keyword: '测试')),
      );
      await tester.pumpAndSettle();
      expect(find.text('search-1-1'), findsOneWidget);

      final appBar = find.descendant(
        of: find.byType(SearchScreen),
        matching: find.byType(AppBar),
      );
      expect(appBar, findsOneWidget);
      for (final icon in const [
        Icons.menu,
        Icons.view_quilt,
        Icons.view_day_outlined,
        Icons.view_column_sharp,
        Icons.repeat_one,
      ]) {
        expect(
          find.descendant(of: appBar, matching: find.byIcon(icon)),
          findsNothing,
        );
      }
      expect(
        find.descendant(of: appBar, matching: find.byIcon(Icons.search)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: appBar, matching: find.byIcon(Icons.settings)),
        findsNothing,
        reason: 'Deep search must not duplicate the main-tab settings entry',
      );
      expect(find.byType(SettingsScreen), findsNothing);
      final searchAction = find.descendant(
        of: appBar,
        matching: find.byIcon(Icons.search),
      );
      final sortAction = find.descendant(
        of: appBar,
        matching: find.byKey(const Key('SEARCH_SORT_BUTTON')),
      );
      expect(searchAction.hitTestable(), findsOneWidget);
      expect(sortAction.hitTestable(), findsOneWidget);
      expect(
        find.descendant(of: sortAction, matching: find.byIcon(Icons.sort)),
        findsOneWidget,
      );
      await tester.tap(sortAction);
      await tester.pumpAndSettle();
      for (final option in searchSortOptions) {
        expect(find.text(option.label), findsOneWidget);
      }
      expect(
        find.byType(CheckedPopupMenuItem<String>),
        findsNWidgets(searchSortOptions.length),
      );
      Navigator.of(tester.element(find.text('今日热度'))).pop();
      await tester.pumpAndSettle();
      await tester.tap(searchAction);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '测试',
      );
      expect(find.byIcon(Icons.settings), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'rank bookmark only writes from user action and restores after top',
    (tester) async {
      tester.view.physicalSize = const Size(410, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('frontend_rank_');
        root = dir;
        await initStorage(root: dir.path);
        host_config.host = _host;
        await writeProperty(
          'pager_controller_mode',
          PagerControllerMode.pager.toString(),
        );
        await writeProperty('pager_view_mode', PagerViewMode.info.toString());
        await writeProperty('show_viewed_mark', 'false');
        await initPagerControllerMode();
        await initPagerViewMode();
        await initPagerColumnCount();
        await initShowViewedMark();
      });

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
      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.url.origin, _host);
          expect(request.method, 'GET');
          final match = RegExp(
            r'^/albums-favorite_ranking(?:-page-(\d+))?-type-(day|week|month|year)-cate\.html$',
          ).firstMatch(request.url.path);
          if (match == null)
            throw StateError('Unexpected rank path: ${request.url.path}');
          final page = int.parse(match.group(1) ?? '1');
          final period = match.group(2)!;
          expect(page, inInclusiveRange(1, 2));
          requests.add((period, page));
          return _rankingPage(period, page);
        }),
      );

      Future<void> waitFor(Finder finder) async {
        final timer = Stopwatch()..start();
        while (timer.elapsed < const Duration(seconds: 8)) {
          await tester.pump(const Duration(milliseconds: 30));
          if (finder.evaluate().isNotEmpty) return;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        fail('Rank did not expose $finder. Requests: $requests');
      }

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

      Finder unsavedPositionAction() => find.byWidgetPredicate(
        (widget) =>
            widget is IconButton &&
            widget.key == rankPositionActionKey &&
            widget.onPressed != null &&
            widget.icon is Icon &&
            (widget.icon as Icon).icon == Icons.bookmark_add_outlined &&
            widget.tooltip == '记住当前位置',
        description: 'enabled unsaved rank position action',
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: RankScreen(inMainTab: true, positionStore: store),
        ),
      );
      await waitFor(find.text('day-1-1'));
      expect(requests, [('day', 1)]);
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(unsavedPositionAction(), findsOneWidget);
      expect(writes, isEmpty);

      final next = find.text('下一页');
      await tester.ensureVisible(next);
      await tester.tap(next);
      await waitFor(find.text('day-2-1'));
      expect(requests, [('day', 1), ('day', 2)]);
      expect(
        writes,
        isEmpty,
        reason: 'Opening another page records no bookmark',
      );

      await tester.tap(find.byKey(rankPositionActionKey));
      await waitFor(savedPositionAction(page: 2));
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(find.byKey(rankPositionActionKey), findsOneWidget);
      expect(writes, hasLength(1));
      final payload = jsonDecode(writes.single.$2) as Map<String, dynamic>;
      expect(payload['period'], 'day');
      expect(payload['page'], 2);
      expect(payload['category'], _host);
      expect(requests, [
        ('day', 1),
        ('day', 2),
      ], reason: 'Saving is local only');
      expect(await tester.runAsync(() => history.hasViewLog(2001)), isFalse);

      final backToTop = find.byKey(rankBackToTopButtonKey);
      await waitFor(backToTop);
      await tester.tap(backToTop);
      await waitFor(find.text('day-1-1'));
      await waitFor(savedPositionAction(page: 2));
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(
        writes,
        hasLength(1),
        reason: 'Returning to top preserves the bookmark',
      );

      final readySavedAction = savedPositionAction(page: 2).hitTestable();
      await waitFor(readySavedAction);
      await tester.tap(readySavedAction);
      await tester.pumpAndSettle();
      expect(find.byKey(rankRestorePositionButtonKey), findsOneWidget);
      expect(find.byKey(rankUpdatePositionButtonKey), findsOneWidget);
      expect(find.byKey(rankClearPositionButtonKey), findsOneWidget);
      await tester.tap(find.byKey(rankRestorePositionButtonKey));
      await waitFor(find.text('day-2-1'));
      await waitFor(readySavedAction);
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(
        writes,
        hasLength(1),
        reason: 'Restoring records no second bookmark',
      );

      await tester.tap(find.text('周榜'));
      await waitFor(find.text('week-1-1'));
      await waitFor(unsavedPositionAction());
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(
        writes,
        hasLength(1),
        reason: 'Changing period records no bookmark',
      );

      await tester.tap(find.text('日榜'));
      await waitFor(savedPositionAction(page: 2));
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      await tester.tap(savedPositionAction(page: 2));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(rankClearPositionButtonKey));
      await tester.pumpAndSettle();
      expect(unsavedPositionAction(), findsOneWidget);
      expect(find.byKey(rankSavedPositionBarKey), findsNothing);
      expect(writes, hasLength(2));
      expect(writes.last, (writes.first.$1, ''));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
