import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/backend/history.dart' show saveViewInfo;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/feed_network.dart' show feedNetwork;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_screen.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/main_tab_header.dart';
import 'package:wnacg/screens/components/quick_resume.dart'
    show
        loadQuickResumeSnapshot,
        quickResumeButtonKey,
        setQuickResumeSnapshotLoaderForTest;
import 'package:wnacg/screens/rank_position_store.dart';
import 'package:wnacg/screens/rank_screen.dart';

const String _originA = 'https://mirror-a.example.test';
const String _originB = 'https://mirror-b.example.test';

ComicSimple _comic(int id, String title) => ComicSimple(
  id: id,
  cover: '$_originA/cover/$id.jpg',
  title: title,
  favouriteId: 0,
);

http.Response _utf8Html(String html) => http.Response.bytes(
  utf8.encode(html),
  200,
  headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
);

String _listPageHtml(List<({int id, String title})> items) {
  final cards = items
      .map(
        (item) =>
            '<li class="gallary_item">'
            '<div class="pic_box"><a href="/photos-index-aid-${item.id}.html">'
            '<img src="//img.mirror-a.example.test/${item.id}.jpg" /></a></div>'
            '<div class="info"><div class="title">'
            '<a href="/photos-index-aid-${item.id}.html">${item.title}</a>'
            '</div></div>'
            '</li>',
      )
      .join('\n');
  return '<!doctype html><html><body>'
      '<div class="gallary_wrap"><ul class="cc">$cards</ul></div>'
      '<div class="paginator"><span class="thispage">1</span></div>'
      '</body></html>';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];

  Future<Directory> initTempStorage(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_discover_$prefix');
    tempDirs.add(dir);
    await initStorage(root: dir.path);
    return dir;
  }

  Future<void> pumpUntil(WidgetTester tester, bool Function() predicate) async {
    final sw = Stopwatch()..start();
    while (!predicate()) {
      if (sw.elapsed > const Duration(seconds: 10)) {
        throw TimeoutException('pumpUntil timed out');
      }
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  setUp(() {
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () => throw const SocketException('Offline image'),
    );
    resetDiscoverAccessForTest();
  });

  tearDown(() async {
    cache.resetImageCacheForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    resetDiscoverAccessForTest();
    resetDiscoverForTest();
    setQuickResumeSnapshotLoaderForTest(null);
    await feedNetwork.debugResetForTest();
    await closeStorage();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('DiscoverFeedStore bounded memory & isolation', () {
    test(
      'preserves original order, deduplicates, enforces caps, and isolates origin/source',
      () {
        final store = DiscoverFeedStore(maxItemsPerSource: 4, maxOrigins: 2);
        final page1Comics = <ComicSimple>[
          _comic(101, '第一本'),
          _comic(102, '第二本'),
          _comic(101, '第一本重复'),
        ];
        final page1Result = FetchComicResult(
          comics: List<ComicSimple>.of(page1Comics),
          currentPage: 1,
          maxPage: 3,
        );

        store.recordLoadedPage(
          origin: _originA,
          source: DiscoverSource.updates,
          channelKey: 'all',
          channelLabel: '全部更新',
          page: 1,
          result: page1Result,
        );
        // Original pager result is never mutated.
        expect(page1Result.comics.length, 3);

        store.recordLoadedPage(
          origin: _originA,
          source: DiscoverSource.updates,
          channelKey: 'all',
          channelLabel: '全部更新',
          page: 2,
          result: FetchComicResult(
            comics: <ComicSimple>[
              _comic(102, '跨页重复'),
              _comic(103, '第三本'),
              _comic(104, '第四本'),
              _comic(105, '第五本'),
            ],
            currentPage: 2,
            maxPage: 3,
          ),
        );

        final snap = store.snapshotFor(
          origin: _originA,
          source: DiscoverSource.updates,
        );
        expect(snap.items.map((e) => e.comic.id).toList(), [
          102,
          103,
          104,
          105,
        ]);
        expect(snap.loadedPageCount, 2);
        expect(snap.evictedCount, 1);

        // Refresh page 1 places newest page-1 items first without duplicates.
        store.recordLoadedPage(
          origin: _originA,
          source: DiscoverSource.updates,
          channelKey: 'all',
          channelLabel: '全部更新',
          page: 1,
          result: FetchComicResult(
            comics: <ComicSimple>[_comic(106, '最新第一'), _comic(102, '第二本')],
            currentPage: 1,
            maxPage: 3,
          ),
        );
        final refreshed = store.snapshotFor(
          origin: _originA,
          source: DiscoverSource.updates,
        );
        expect(refreshed.items.map((e) => e.comic.id).toList(), [
          106,
          102,
          103,
          104,
        ]);

        // Source isolation: rank bucket stays empty when only updates recorded.
        expect(
          store
              .snapshotFor(origin: _originA, source: DiscoverSource.rank)
              .items,
          isEmpty,
        );

        // Origin isolation + maxOrigins LRU bound.
        store.recordLoadedPage(
          origin: _originB,
          source: DiscoverSource.rank,
          channelKey: 'day',
          channelLabel: '日榜',
          page: 1,
          result: FetchComicResult(
            comics: <ComicSimple>[_comic(201, '榜一')],
            currentPage: 1,
            maxPage: 1,
          ),
        );
        expect(
          store
              .snapshotFor(origin: _originB, source: DiscoverSource.rank)
              .items
              .single
              .stableKey,
          '$_originB#201',
        );
        store.recordLoadedPage(
          origin: 'https://mirror-c.example.test',
          source: DiscoverSource.updates,
          channelKey: 'all',
          channelLabel: '全部更新',
          page: 1,
          result: FetchComicResult(
            comics: <ComicSimple>[_comic(301, 'C站')],
            currentPage: 1,
            maxPage: 1,
          ),
        );
        expect(store.trackedOriginCount, 2);
        expect(
          store
              .snapshotFor(origin: _originA, source: DiscoverSource.updates)
              .items,
          isEmpty,
        );
      },
    );
  });

  group('DiscoverTextMatcher rules & Traditional/Simplified matching', () {
    test(
      'matches zh Traditional/Simplified via bundled OpenCC t2s, explains hits, and honors keepException priority',
      () async {
        final t2s = await loadZhConverter(ConvertDirection.t2s);
        final matcher = DiscoverTextMatcher(t2sConverter: t2s);
        final items = <DiscoverLoadedItem>[
          DiscoverLoadedItem(
            origin: _originA,
            source: DiscoverSource.updates,
            channelKey: 'all',
            channelLabel: '全部更新',
            page: 1,
            comic: _comic(1, '[社團A] 進擊的巨人 [漢化]'),
          ),
          DiscoverLoadedItem(
            origin: _originA,
            source: DiscoverSource.updates,
            channelKey: 'all',
            channelLabel: '全部更新',
            page: 1,
            comic: _comic(2, '[生肉] 日語原版作品'),
          ),
          DiscoverLoadedItem(
            origin: _originA,
            source: DiscoverSource.updates,
            channelKey: 'all',
            channelLabel: '全部更新',
            page: 1,
            comic: _comic(3, '[白名單作者] 生肉特輯'),
          ),
          DiscoverLoadedItem(
            origin: _originA,
            source: DiscoverSource.updates,
            channelKey: 'all',
            channelLabel: '全部更新',
            page: 1,
            comic: _comic(1, '[社團A] 進擊的巨人 [漢化]'),
          ),
        ];

        // Empty rules keep exact original deduplicated order with 0 excluded.
        final emptyEval = matcher.evaluate(
          items: items,
          rules: DiscoverRuleSet.empty,
        );
        expect(emptyEval.visibleFilteredItems.map((e) => e.item.comic.id), [
          1,
          2,
          3,
        ]);
        expect(emptyEval.excludedCount, 0);

        final rules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 's1',
            kind: DiscoverRuleKind.subscribe,
            keyword: '汉化',
          ),
          DiscoverRule(
            id: 's2',
            kind: DiscoverRuleKind.subscribe,
            keyword: '社团a',
            note: '社团',
          ),
          DiscoverRule(id: 'e1', kind: DiscoverRuleKind.exclude, keyword: '生肉'),
          DiscoverRule(
            id: 'k1',
            kind: DiscoverRuleKind.keepException,
            keyword: '白名单作者',
          ),
        ]);

        final eval = matcher.evaluate(items: items, rules: rules);
        expect(eval.totalCount, 3);
        expect(eval.excludedCount, 1);
        expect(eval.rescuedCount, 1);
        // Item 1 kept, item 2 excluded, item 3 rescued by keepException (original order preserved).
        expect(eval.visibleFilteredItems.map((e) => e.item.comic.id), [1, 3]);
        // Item 1 hit both s1 and s2 via繁简, appears ONCE with both reasons.
        expect(eval.visibleSubscriptionItems.length, 1);
        expect(
          eval.visibleSubscriptionItems.single.subscriptionExplanation,
          '命中订阅：汉化（繁简）、社团a（繁简）·社团',
        );
        expect(
          eval.visibleFilteredItems[1].filterExplanation,
          '优先保留：白名单作者（繁简）（覆盖排除：生肉）',
        );

        // showAllOverride reveals excluded item with explanation.
        final showAllEval = matcher.evaluate(
          items: items,
          rules: rules,
          showAllOverride: true,
        );
        expect(showAllEval.visibleFilteredItems.map((e) => e.item.comic.id), [
          1,
          2,
          3,
        ]);
        expect(showAllEval.visibleFilteredItems[1].isExcluded, isTrue);
        expect(
          showAllEval.visibleFilteredItems[1].filterExplanation,
          '已按排除隐藏：生肉',
        );
      },
    );

    test(
      'gracefully falls back to raw case-insensitive matching when converter unavailable',
      () {
        const matcher = DiscoverTextMatcher(t2sConverter: null);
        final items = <DiscoverLoadedItem>[
          DiscoverLoadedItem(
            origin: _originA,
            source: DiscoverSource.rank,
            channelKey: 'day',
            channelLabel: '日榜',
            page: 1,
            comic: _comic(10, 'Alpha [漢化]'),
          ),
        ];
        final rules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 's1',
            kind: DiscoverRuleKind.subscribe,
            keyword: 'alpha',
          ),
          DiscoverRule(
            id: 's2',
            kind: DiscoverRuleKind.subscribe,
            keyword: '汉化',
          ),
        ]);
        final eval = matcher.evaluate(items: items, rules: rules);
        expect(eval.usedZhConverter, isFalse);
        expect(eval.visibleSubscriptionItems.length, 1);
        expect(
          eval.visibleSubscriptionItems.single.subscriptionMatches.length,
          1,
        );
        expect(
          eval
              .visibleSubscriptionItems
              .single
              .subscriptionMatches
              .single
              .rule
              .id,
          's1',
        );
      },
    );
  });

  group('DiscoverRuleRepository KV persistence per source', () {
    test(
      'persists rules separately per source in SQLite properties without storing comic content',
      () async {
        await initTempStorage('kv');
        final repo = DiscoverRuleRepository();

        final updatesRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'u1',
            kind: DiscoverRuleKind.subscribe,
            keyword: '汉化',
          ),
          DiscoverRule(id: 'u2', kind: DiscoverRuleKind.exclude, keyword: '生肉'),
        ]);
        final rankRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'r1',
            kind: DiscoverRuleKind.keepException,
            keyword: '精选',
          ),
        ]);

        await repo.save(DiscoverSource.updates, updatesRules);
        await repo.save(DiscoverSource.rank, rankRules);

        expect(await repo.load(DiscoverSource.updates), updatesRules);
        expect(await repo.load(DiscoverSource.rank), rankRules);

        // Verify only rule keys exist in properties, no comic titles/data stored.
        final rows = await db.query('properties');
        final keys = rows.map((r) => r['k']).toSet();
        expect(
          keys,
          contains(
            DiscoverRuleRepository.storageKeyFor(DiscoverSource.updates),
          ),
        );
        expect(
          keys,
          contains(DiscoverRuleRepository.storageKeyFor(DiscoverSource.rank)),
        );
        for (final row in rows) {
          expect('${row['v']}', isNot(contains('cover')));
        }
      },
    );
  });

  group('Thin post-fetch hooks in BrowserScreen & RankScreen', () {
    testWidgets(
      'BrowserScreen and RankScreen record loaded pages without mutating pager results',
      (tester) async {
        await tester.runAsync(() async {
          await initTempStorage('hooks');
          await initPagerControllerMode();
          // Info view renders each visible comic title, giving readiness a real
          // visible result instead of a fixed delay.
          await writeProperty('pager_view_mode', PagerViewMode.info.toString());
          await initPagerViewMode();
          await initPagerColumnCount();
          await initShowViewedMark();
          // BrowserScreen initializes the shared preload policy on mount. Complete
          // its SQLite preference read outside fake async so no database timer is
          // left pending when the widget test tears down.
          await feedNetwork.debugResetForTest();
          await feedNetwork.ensureInitialized();
          // Seed one local history entry to prove Updates keeps quick resume
          // absent and performs zero quick-resume probes even with history.
          await saveViewInfo(_comic(9999, '续读探测记录'));
        });
        host_config.host = _originA;

        final discoverKv = <String, String>{};
        configureDiscoverAccessForTest(
          readProperty: (key) async => discoverKv[key] ?? '',
          writeProperty: (key, value) async {
            discoverKv[key] = value;
          },
        );
        expect(discoverEnabled.value, isFalse);
        expect(await setDiscoverEnabled(true), isTrue);
        expect(discoverEnabled.value, isTrue);

        final quickResumeProbeOwners = <String>[];
        setQuickResumeSnapshotLoaderForTest((owner) {
          quickResumeProbeOwners.add(owner);
          return loadQuickResumeSnapshot();
        });

        final requestedPaths = <String>[];
        site.setSiteHttpClient(
          MockClient((request) async {
            requestedPaths.add(request.url.path);
            if (request.url.path == '/albums.html' ||
                request.url.path.contains('albums-index')) {
              return _utf8Html(
                _listPageHtml(const [
                  (id: 501, title: '[漢化] 更新测试作A'),
                  (id: 502, title: '[生肉] 更新测试作B'),
                ]),
              );
            }
            if (request.url.path.contains('albums-favorite_ranking')) {
              return _utf8Html(
                _listPageHtml(const [(id: 601, title: '排行第一测试作')]),
              );
            }
            return _utf8Html('<html><body></body></html>');
          }),
        );

        await tester.pumpWidget(const MaterialApp(home: BrowserScreen()));
        await pumpUntil(
          tester,
          () =>
              discoverStore
                  .snapshotFor(origin: _originA, source: DiscoverSource.updates)
                  .isNotEmpty &&
              find.textContaining('更新测试作A').evaluate().isNotEmpty &&
              find.byKey(browserCategoryActionKey).evaluate().isNotEmpty,
        );

        // Updates uses the unified bar header keys and intentionally shows no
        // quick resume button or probe even though local history exists.
        expect(find.textContaining('更新测试作A'), findsOneWidget);
        expect(find.textContaining('更新测试作B'), findsOneWidget);
        expect(find.byKey(browserCategoryActionKey), findsOneWidget);
        expect(find.byKey(mainTabSearchActionKey), findsOneWidget);
        expect(find.byKey(mainTabSettingsActionKey), findsOneWidget);
        expect(find.byKey(quickResumeButtonKey), findsNothing);
        expect(quickResumeProbeOwners, isEmpty);

        final updatesSnap = discoverStore.snapshotFor(
          origin: _originA,
          source: DiscoverSource.updates,
        );
        expect(updatesSnap.loadedPageCount, 1);
        expect(updatesSnap.items.map((e) => e.comic.id), [501, 502]);
        expect(updatesSnap.items.map((e) => e.comic.cover), [
          'https://img.mirror-a.example.test/501.jpg',
          'https://img.mirror-a.example.test/502.jpg',
        ]);
        expect(updatesSnap.items.map((e) => e.channelKey), everyElement('all'));
        expect(
          updatesSnap.items.map((e) => e.channelLabel),
          everyElement('全部更新'),
        );
        expect(updatesSnap.items.map((e) => e.page), everyElement(1));
        expect(
          discoverStore
              .snapshotFor(origin: _originA, source: DiscoverSource.rank)
              .items,
          isEmpty,
        );
        expect(requestedPaths.where((p) => p == '/albums.html'), hasLength(1));
        expect(requestedPaths, hasLength(1));

        var pendingRankPositionReads = 0;
        final trackedPositionStore = RankPositionStore(
          readProperty: (key) async {
            pendingRankPositionReads++;
            try {
              return await readProperty(key);
            } finally {
              pendingRankPositionReads--;
            }
          },
          writeProperty: writeProperty,
        );

        await tester.pumpWidget(
          MaterialApp(home: RankScreen(positionStore: trackedPositionStore)),
        );
        await pumpUntil(
          tester,
          () =>
              discoverStore
                  .snapshotFor(origin: _originA, source: DiscoverSource.rank)
                  .isNotEmpty &&
              find.textContaining('排行第一测试作').evaluate().isNotEmpty &&
              find.byKey(rankPositionActionKey).evaluate().isNotEmpty,
        );
        expect(find.textContaining('排行第一测试作'), findsOneWidget);
        expect(find.byKey(rankPositionActionKey), findsOneWidget);
        expect(find.byKey(mainTabSearchActionKey), findsOneWidget);
        expect(find.byKey(mainTabSettingsActionKey), findsOneWidget);
        expect(find.byKey(quickResumeButtonKey), findsNothing);
        expect(quickResumeProbeOwners, isEmpty);

        final rankSnap = discoverStore.snapshotFor(
          origin: _originA,
          source: DiscoverSource.rank,
        );
        expect(rankSnap.loadedPageCount, 1);
        expect(rankSnap.items.map((e) => e.comic.id), [601]);
        expect(
          rankSnap.items.single.comic.cover,
          'https://img.mirror-a.example.test/601.jpg',
        );
        expect(rankSnap.items.single.channelKey, 'day');
        expect(rankSnap.items.single.channelLabel, '日榜');
        expect(rankSnap.items.single.page, 1);
        expect(
          find.byKey(
            const ValueKey((_originA, 'day', '')),
            skipOffstage: false,
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey((_originA, 'week', '')),
            skipOffstage: false,
          ),
          findsNothing,
        );
        final rankRequests = requestedPaths
            .where((p) => p.contains('albums-favorite_ranking'))
            .toList();
        expect(rankRequests, hasLength(1));
        expect(rankRequests.single, contains('type-day'));
        expect(
          requestedPaths.where(
            (p) =>
                p.contains('type-week') ||
                p.contains('type-month') ||
                p.contains('type-year'),
          ),
          isEmpty,
        );
        expect(requestedPaths, hasLength(2));

        final requestCountBeforeUnmount = requestedPaths.length;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        // Wait for RankScreen's real SQLite position lookup to finish on the FFI
        // isolate and cancel sqflite's lock-warning FakeTimer before teardown.
        await pumpUntil(tester, () => pendingRankPositionReads == 0);
        expect(pendingRankPositionReads, 0);
        expect(requestedPaths.length, requestCountBeforeUnmount);
      },
    );

    testWidgets(
      'opt-in gate blocks feed capture before enable, captures when enabled, and stops after disable',
      (tester) async {
        await tester.runAsync(() async {
          await initTempStorage('hooks_optin');
          await initPagerControllerMode();
          await writeProperty('pager_view_mode', PagerViewMode.info.toString());
          await initPagerViewMode();
          await initPagerColumnCount();
          await initShowViewedMark();
          await feedNetwork.debugResetForTest();
          await feedNetwork.ensureInitialized();
        });
        host_config.host = _originA;

        final discoverKv = <String, String>{};
        configureDiscoverAccessForTest(
          readProperty: (key) async => discoverKv[key] ?? '',
          writeProperty: (key, value) async {
            discoverKv[key] = value;
          },
        );

        final rankPositionKv = <String, String>{};
        final fakePositionStore = RankPositionStore(
          readProperty: (key) async => rankPositionKv[key] ?? '',
          writeProperty: (key, value) async {
            rankPositionKv[key] = value;
          },
        );

        var updatesFetchCount = 0;
        var rankFetchCount = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path == '/albums.html' ||
                request.url.path.contains('albums-index')) {
              updatesFetchCount++;
              return _utf8Html(
                _listPageHtml([
                  (
                    id: 510 + updatesFetchCount,
                    title: '更新门禁作#$updatesFetchCount',
                  ),
                ]),
              );
            }
            if (request.url.path.contains('albums-favorite_ranking')) {
              rankFetchCount++;
              return _utf8Html(
                _listPageHtml([
                  (id: 610 + rankFetchCount, title: '排行门禁作#$rankFetchCount'),
                ]),
              );
            }
            return _utf8Html('<html><body></body></html>');
          }),
        );

        // 1) Default disabled: feeds render normally with zero capture.
        expect(discoverEnabled.value, isFalse);
        await tester.pumpWidget(const MaterialApp(home: BrowserScreen()));
        await pumpUntil(
          tester,
          () => find.textContaining('更新门禁作#1').evaluate().isNotEmpty,
        );
        expect(
          discoverStore
              .snapshotFor(origin: _originA, source: DiscoverSource.updates)
              .items,
          isEmpty,
        );

        await tester.pumpWidget(
          MaterialApp(home: RankScreen(positionStore: fakePositionStore)),
        );
        await pumpUntil(
          tester,
          () => find.textContaining('排行门禁作#1').evaluate().isNotEmpty,
        );
        expect(
          discoverStore
              .snapshotFor(origin: _originA, source: DiscoverSource.rank)
              .items,
          isEmpty,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        // 2) Explicitly enabled: both BrowserScreen and RankScreen capture normally.
        expect(await setDiscoverEnabled(true), isTrue);
        expect(discoverEnabled.value, isTrue);
        expect(discoverKv[discoverEnabledPropertyKey], 'true');

        await tester.pumpWidget(const MaterialApp(home: BrowserScreen()));
        await pumpUntil(
          tester,
          () =>
              discoverStore
                  .snapshotFor(origin: _originA, source: DiscoverSource.updates)
                  .isNotEmpty &&
              find.textContaining('更新门禁作#2').evaluate().isNotEmpty,
        );
        expect(
          discoverStore
              .snapshotFor(origin: _originA, source: DiscoverSource.updates)
              .items
              .map((e) => e.comic.id),
          [512],
        );

        await tester.pumpWidget(
          MaterialApp(home: RankScreen(positionStore: fakePositionStore)),
        );
        await pumpUntil(
          tester,
          () =>
              discoverStore
                  .snapshotFor(origin: _originA, source: DiscoverSource.rank)
                  .isNotEmpty &&
              find.textContaining('排行门禁作#2').evaluate().isNotEmpty,
        );
        expect(
          discoverStore
              .snapshotFor(origin: _originA, source: DiscoverSource.rank)
              .items
              .map((e) => e.comic.id),
          [612],
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        // 3) Disabled again: in-memory capture is cleared and new fetches are not captured.
        expect(await setDiscoverEnabled(false), isTrue);
        expect(discoverEnabled.value, isFalse);
        expect(discoverKv[discoverEnabledPropertyKey], 'false');
        expect(
          discoverStore
              .snapshotFor(origin: _originA, source: DiscoverSource.updates)
              .items,
          isEmpty,
        );
        expect(
          discoverStore
              .snapshotFor(origin: _originA, source: DiscoverSource.rank)
              .items,
          isEmpty,
        );

        await tester.pumpWidget(const MaterialApp(home: BrowserScreen()));
        await pumpUntil(
          tester,
          () => find.textContaining('更新门禁作#3').evaluate().isNotEmpty,
        );
        expect(
          discoverStore
              .snapshotFor(origin: _originA, source: DiscoverSource.updates)
              .items,
          isEmpty,
        );

        await tester.pumpWidget(
          MaterialApp(home: RankScreen(positionStore: fakePositionStore)),
        );
        await pumpUntil(
          tester,
          () => find.textContaining('排行门禁作#3').evaluate().isNotEmpty,
        );
        expect(
          discoverStore
              .snapshotFor(origin: _originA, source: DiscoverSource.rank)
              .items,
          isEmpty,
        );
        expect(updatesFetchCount, 3);
        expect(rankFetchCount, 3);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  group('DiscoverScreen widget flows', () {
    testWidgets(
      'narrow dark screen: empty scope notice, rule CRUD, undo/clear, show-all, and detail navigation with zero fetches',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        host_config.host = _originA;
        final kv = <String, String>{};
        resetDiscoverForTest(
          ruleRepository: DiscoverRuleRepository(
            readProperty: (k) async => kv[k] ?? '',
            writeProperty: (k, v) async {
              kv[k] = v;
            },
          ),
          resetMatcher: false,
        );
        final converter = ZhConverter.fromDictionaries(
          phrasesText: '漢化\t汉化\n',
          charactersText: '漢\t汉\n化\t化\n',
        );
        discoverMatcherProvider.resetForTest(converter: converter);

        var networkRequests = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            networkRequests++;
            return _utf8Html('<html><body></body></html>');
          }),
        );

        // 1) Empty state when no pages have been loaded yet.
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: false),
            home: const DiscoverScreen(),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('DISCOVER_SCOPE_BANNER')), findsNothing);
        await tester.tap(find.byKey(const Key('DISCOVER_SETTINGS_ACTION')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('DISCOVER_SCOPE_BANNER')), findsOneWidget);
        expect(find.textContaining('仅对本次已加载页面生效'), findsOneWidget);
        Navigator.of(
          tester.element(find.byKey(const Key('DISCOVER_SCOPE_BANNER'))),
        ).pop();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('DISCOVER_NO_DATA_updates')),
          findsOneWidget,
        );
        expect(networkRequests, 0);

        // 2) Populate already-loaded updates in RAM; empty rules keep exact original list.
        discoverStore.recordLoadedPage(
          origin: _originA,
          source: DiscoverSource.updates,
          channelKey: 'all',
          channelLabel: '全部更新',
          page: 1,
          result: FetchComicResult(
            comics: <ComicSimple>[
              _comic(701, '[漢化] 森林物语'),
              _comic(702, '[生肉] 森林物语'),
            ],
            currentPage: 1,
            maxPage: 2,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('DISCOVER_ITEM_701')), findsOneWidget);
        expect(find.byKey(const Key('DISCOVER_ITEM_702')), findsOneWidget);
        expect(networkRequests, 0);

        // 3) Add a subscription rule ("汉化") -> matches Traditional "[漢化] 森林物语".
        await tester.tap(find.byKey(const Key('DISCOVER_ADD_RULE_ACTION')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('DISCOVER_RULE_KEYWORD_INPUT')),
          '汉化',
        );
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_SAVE_BUTTON')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('DISCOVER_TAB_SUBSCRIPTIONS')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('DISCOVER_ITEM_701')), findsOneWidget);
        expect(find.byKey(const Key('DISCOVER_ITEM_702')), findsNothing);
        expect(find.textContaining('命中订阅：汉化（繁简）'), findsOneWidget);

        // 4) Add an exclude rule ("森林") that hides ALL loaded items -> verify filtered-empty recovery.
        await tester.tap(find.byKey(const Key('DISCOVER_TAB_FILTERED')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('DISCOVER_ADD_RULE_ACTION')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('排除'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('DISCOVER_RULE_KEYWORD_INPUT')),
          '森林',
        );
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_SAVE_BUTTON')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('DISCOVER_FILTERED_EMPTY')),
          findsOneWidget,
        );
        expect(find.textContaining('已过滤 2 / 2 条'), findsOneWidget);

        // Toggle "暂看全部" to reveal hidden items.
        await tester.tap(find.byKey(const Key('DISCOVER_EMPTY_SHOW_ALL')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('DISCOVER_ITEM_701')), findsOneWidget);
        expect(find.byKey(const Key('DISCOVER_ITEM_702')), findsOneWidget);
        expect(find.textContaining('已按排除隐藏：森林'), findsWidgets);

        // Undo last rule change (removes exclude "森林") -> list restored automatically.
        await tester.tap(find.byKey(const Key('DISCOVER_SETTINGS_ACTION')));
        await tester.pumpAndSettle();
        final undoAction = find.byKey(const Key('DISCOVER_UNDO_ACTION'));
        await tester.ensureVisible(undoAction);
        await tester.pumpAndSettle();
        await tester.tap(undoAction);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('DISCOVER_ITEM_701')), findsOneWidget);
        expect(find.byKey(const Key('DISCOVER_ITEM_702')), findsOneWidget);

        // 5) Edit & delete rules in Rules tab + Clear & Undo.
        await tester.tap(find.byKey(const Key('DISCOVER_TAB_RULES')));
        await tester.pumpAndSettle();
        expect(find.text('汉化'), findsOneWidget);

        await tester.tap(find.byTooltip('编辑').first);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('DISCOVER_RULE_KEYWORD_INPUT')),
          '物语',
        );
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_SAVE_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.text('物语'), findsOneWidget);

        await tester.tap(find.byKey(const Key('DISCOVER_RULES_CLEAR_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('DISCOVER_RULES_EMPTY')), findsOneWidget);

        // Undo clear restores rule.
        await tester.tap(find.text('撤销清除'));
        await tester.pumpAndSettle();
        expect(find.text('物语'), findsOneWidget);

        // Delete rule directly.
        await tester.tap(find.byTooltip('删除').first);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('DISCOVER_RULES_EMPTY')), findsOneWidget);

        // Still zero network requests triggered by DiscoverScreen itself.
        expect(networkRequests, 0);

        // 6) Tap comic item navigates to existing ComicInfoScreen.
        await tester.tap(find.byKey(const Key('DISCOVER_TAB_FILTERED')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('DISCOVER_ITEM_701')));
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicInfoScreen).evaluate().isNotEmpty &&
              !tester.binding.hasScheduledFrame,
        );
        expect(find.byType(ComicInfoScreen), findsOneWidget);

        // Cleanly unmount before tearDown.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'recommendations reorder eligible loaded items and restore filtered source order',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        host_config.host = _originA;
        final rules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'recommend',
            kind: DiscoverRuleKind.subscribe,
            keyword: '推荐',
          ),
          DiscoverRule(
            id: 'exclude',
            kind: DiscoverRuleKind.exclude,
            keyword: '排除',
          ),
        ]);
        resetDiscoverForTest(
          ruleRepository: DiscoverRuleRepository(
            readProperty: (key) async =>
                key ==
                    DiscoverRuleRepository.storageKeyFor(DiscoverSource.updates)
                ? rules.encodeJson()
                : '',
            writeProperty: (_, _) async {},
          ),
          resetMatcher: false,
        );
        discoverMatcherProvider.resetForTest(
          converter: ZhConverter.fromDictionaries(
            phrasesText: '漢化\t汉化\n',
            charactersText: '漢\t汉\n',
          ),
        );
        discoverStore.recordLoadedPage(
          origin: _originA,
          source: DiscoverSource.updates,
          channelKey: 'all',
          channelLabel: '全部更新',
          page: 1,
          result: FetchComicResult(
            comics: <ComicSimple>[
              _comic(801, '普通标题'),
              _comic(802, '[推荐] 兴趣作品'),
              _comic(803, '[排除] 隐藏作品'),
            ],
            currentPage: 1,
            maxPage: 1,
          ),
        );

        await tester.pumpWidget(const MaterialApp(home: DiscoverScreen()));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('DISCOVER_ITEM_801')), findsOneWidget);
        expect(find.byKey(const Key('DISCOVER_ITEM_802')), findsOneWidget);
        expect(find.byKey(const Key('DISCOVER_ITEM_803')), findsNothing);

        await tester.tap(
          find.byKey(const Key('DISCOVER_RECOMMENDATIONS_TOGGLE')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('DISCOVER_RECOMMENDATIONS_LIST_updates')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('DISCOVER_ITEM_802')), findsOneWidget);
        expect(find.byKey(const Key('DISCOVER_ITEM_801')), findsOneWidget);
        expect(find.byKey(const Key('DISCOVER_ITEM_803')), findsNothing);
        expect(
          tester.getTopLeft(find.byKey(const Key('DISCOVER_ITEM_802'))).dy,
          lessThan(
            tester.getTopLeft(find.byKey(const Key('DISCOVER_ITEM_801'))).dy,
          ),
        );
        expect(tester.takeException(), isNull);

        await tester.tap(
          find.byKey(const Key('DISCOVER_RECOMMENDATIONS_TOGGLE')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('DISCOVER_FILTERED_LIST_updates')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('DISCOVER_ITEM_803')), findsNothing);
        expect(
          tester.getTopLeft(find.byKey(const Key('DISCOVER_ITEM_801'))).dy,
          lessThan(
            tester.getTopLeft(find.byKey(const Key('DISCOVER_ITEM_802'))).dy,
          ),
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    test(
      'DiscoverRuleRepository propagates load/save failures and serializes writes per source',
      () async {
        final storage = <String, String>{};
        var failRead = true;
        var failWrite = false;
        final writeEvents = <String>[];
        Completer<void>? firstWriteGate;

        final repo = DiscoverRuleRepository(
          readProperty: (key) async {
            if (failRead) {
              throw StateError('simulated read failure');
            }
            return storage[key] ?? '';
          },
          writeProperty: (key, value) async {
            writeEvents.add('start:$value');
            if (firstWriteGate != null) {
              final gate = firstWriteGate!;
              firstWriteGate = null;
              await gate.future;
            }
            if (failWrite) {
              writeEvents.add('fail:$value');
              throw StateError('simulated write failure');
            }
            storage[key] = value;
            writeEvents.add('done:$value');
          },
        );

        // 1) Read error propagates as DiscoverRuleStorageException.
        await expectLater(
          () => repo.load(DiscoverSource.updates),
          throwsA(
            isA<DiscoverRuleStorageException>()
                .having(
                  (e) => e.operation,
                  'operation',
                  DiscoverStorageOperation.load,
                )
                .having((e) => e.source, 'source', DiscoverSource.updates),
          ),
        );

        // 2) Malformed stored JSON also propagates instead of silently resetting to empty.
        failRead = false;
        storage[DiscoverRuleRepository.storageKeyFor(DiscoverSource.updates)] =
            '{corrupted-json';
        await expectLater(
          () => repo.load(DiscoverSource.updates),
          throwsA(
            isA<DiscoverRuleStorageException>().having(
              (e) => e.operation,
              'operation',
              DiscoverStorageOperation.load,
            ),
          ),
        );

        // 3) Write error propagates and does not deadlock subsequent writes.
        failWrite = true;
        final rulesA = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(id: 'a', kind: DiscoverRuleKind.subscribe, keyword: 'A'),
        ]);
        final rulesB = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(id: 'b', kind: DiscoverRuleKind.subscribe, keyword: 'B'),
        ]);
        await expectLater(
          () => repo.save(DiscoverSource.updates, rulesA),
          throwsA(
            isA<DiscoverRuleStorageException>().having(
              (e) => e.operation,
              'operation',
              DiscoverStorageOperation.save,
            ),
          ),
        );

        // 4) Concurrent writes to the same source are strictly serialized in FIFO order.
        failWrite = false;
        writeEvents.clear();
        final gate = Completer<void>();
        firstWriteGate = gate;

        final f1 = repo.save(DiscoverSource.updates, rulesA);
        final f2 = repo.save(DiscoverSource.updates, rulesB);
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // Write 2 must not start before Write 1 completes.
        expect(writeEvents.length, 1);
        expect(writeEvents.single, startsWith('start:'));
        expect(writeEvents.single, contains('"keyword":"A"'));

        gate.complete();
        await Future.wait<void>([f1, f2]);

        expect(writeEvents.length, 4);
        expect(writeEvents[1], startsWith('done:'));
        expect(writeEvents[2], startsWith('start:'));
        expect(writeEvents[3], startsWith('done:'));
        expect(await repo.load(DiscoverSource.updates), rulesB);
      },
    );

    testWidgets(
      'load failure blocks writes to protect existing rules and recovers on retry',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        host_config.host = _originA;
        final updatesKey = DiscoverRuleRepository.storageKeyFor(
          DiscoverSource.updates,
        );
        final originalRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'orig_1',
            kind: DiscoverRuleKind.subscribe,
            keyword: '原规则A',
          ),
        ]);
        final kv = <String, String>{updatesKey: originalRules.encodeJson()};
        var failUpdatesRead = true;
        var writeCalls = 0;

        resetDiscoverForTest(
          ruleRepository: DiscoverRuleRepository(
            readProperty: (key) async {
              if (key == updatesKey && failUpdatesRead) {
                throw StateError('transient storage read error');
              }
              return kv[key] ?? '';
            },
            writeProperty: (key, value) async {
              writeCalls++;
              kv[key] = value;
            },
          ),
          resetMatcher: false,
        );
        discoverMatcherProvider.resetForTest(
          converter: ZhConverter.fromDictionaries(
            phrasesText: '漢化\t汉化\n',
            charactersText: '漢\t汉\n',
          ),
        );

        await tester.pumpWidget(const MaterialApp(home: DiscoverScreen()));
        await tester.pumpAndSettle();

        // Friendly load-failure banner shown, no writes occurred.
        expect(
          find.byKey(const Key('DISCOVER_STORAGE_ERROR_BANNER')),
          findsOneWidget,
        );
        expect(find.textContaining('已暂停修改以防覆盖原规则'), findsOneWidget);
        expect(writeCalls, 0);

        // Tapping Add is blocked so original rules in KV cannot be overwritten.
        await tester.tap(find.byKey(const Key('DISCOVER_ADD_RULE_ACTION')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('DISCOVER_RULE_KEYWORD_INPUT')),
          findsNothing,
        );
        expect(writeCalls, 0);
        expect(kv[updatesKey], originalRules.encodeJson());

        // Rules tab shows load-failed state instead of misleading empty state.
        await tester.tap(find.byKey(const Key('DISCOVER_TAB_RULES')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('DISCOVER_RULES_LOAD_FAILED_updates')),
          findsOneWidget,
        );

        // Once storage recovers, tapping retry restores original rules intact.
        failUpdatesRead = false;
        await tester.tap(
          find.byKey(const Key('DISCOVER_STORAGE_RETRY_BUTTON')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('DISCOVER_STORAGE_ERROR_BANNER')),
          findsNothing,
        );
        expect(find.text('原规则A'), findsOneWidget);
        expect(writeCalls, 0);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'save & undo failures give friendly feedback without mutating state or corrupting undo',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        host_config.host = _originA;
        final updatesKey = DiscoverRuleRepository.storageKeyFor(
          DiscoverSource.updates,
        );
        final initialRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'r_init',
            kind: DiscoverRuleKind.subscribe,
            keyword: '初始订阅',
          ),
        ]);
        final kv = <String, String>{updatesKey: initialRules.encodeJson()};
        var failWrite = false;

        resetDiscoverForTest(
          ruleRepository: DiscoverRuleRepository(
            readProperty: (key) async => kv[key] ?? '',
            writeProperty: (key, value) async {
              if (failWrite) {
                throw StateError('disk full');
              }
              kv[key] = value;
            },
          ),
          resetMatcher: false,
        );
        discoverMatcherProvider.resetForTest(
          converter: ZhConverter.fromDictionaries(
            phrasesText: '漢化\t汉化\n',
            charactersText: '漢\t汉\n',
          ),
        );

        await tester.pumpWidget(const MaterialApp(home: DiscoverScreen()));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('DISCOVER_TAB_RULES')));
        await tester.pumpAndSettle();
        expect(find.text('初始订阅'), findsOneWidget);

        // Step 1: Successfully add a second rule (establishes undo snapshot = [初始订阅]).
        await tester.tap(find.byKey(const Key('DISCOVER_ADD_RULE_ACTION')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('DISCOVER_RULE_KEYWORD_INPUT')),
          '第二订阅',
        );
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_SAVE_BUTTON')));
        await tester.pumpAndSettle();

        expect(find.text('初始订阅'), findsOneWidget);
        expect(find.text('第二订阅'), findsOneWidget);
        expect(
          find.byKey(const Key('DISCOVER_RULES_UNDO_BUTTON')),
          findsOneWidget,
        );
        final kvAfterAdd = kv[updatesKey]!;
        expect(kvAfterAdd, contains('第二订阅'));

        // Step 2: Inject write failure and attempt to delete '第二订阅'.
        failWrite = true;
        final deleteButton = find.byTooltip('删除').last;
        await tester.ensureVisible(deleteButton);
        await tester.pumpAndSettle();
        await tester.tap(deleteButton);
        await tester.pumpAndSettle();

        // Must show friendly failure (never fake success), retain rule, and keep undo intact.
        expect(find.textContaining('删除规则失败'), findsWidgets);
        expect(find.textContaining('已删除订阅「第二订阅」'), findsNothing);
        expect(find.text('第二订阅'), findsOneWidget);
        expect(kv[updatesKey], kvAfterAdd);
        await tester.scrollUntilVisible(
          find.byKey(const Key('DISCOVER_RULES_UNDO_BUTTON')),
          -480,
          scrollable: find.descendant(
            of: find.byKey(const Key('DISCOVER_RULES_LIST_updates')),
            matching: find.byType(Scrollable),
          ),
        );
        expect(
          find.byKey(const Key('DISCOVER_RULES_UNDO_BUTTON')),
          findsOneWidget,
        );

        // Step 3: Attempt Undo while writes still fail -> must keep state and undo snapshot.
        await tester.tap(find.byKey(const Key('DISCOVER_RULES_UNDO_BUTTON')));
        await tester.pumpAndSettle();

        expect(find.textContaining('撤销失败'), findsWidgets);
        expect(find.text('第二订阅'), findsOneWidget);
        expect(kv[updatesKey], kvAfterAdd);
        expect(
          find.byKey(const Key('DISCOVER_RULES_UNDO_BUTTON')),
          findsOneWidget,
        );

        // Step 4: Recover storage and retry Undo -> cleanly reverts to [初始订阅].
        failWrite = false;
        await tester.tap(find.byKey(const Key('DISCOVER_RULES_UNDO_BUTTON')));
        await tester.pumpAndSettle();

        expect(find.text('初始订阅'), findsOneWidget);
        expect(find.text('第二订阅'), findsNothing);
        expect(kv[updatesKey], isNot(contains('第二订阅')));
        expect(kv[updatesKey], contains('初始订阅'));
        expect(
          find.byKey(const Key('DISCOVER_RULES_UNDO_BUTTON')),
          findsNothing,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'consecutive rapid deletes serialize cleanly without out-of-order overwrite',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(360, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        host_config.host = _originA;
        final updatesKey = DiscoverRuleRepository.storageKeyFor(
          DiscoverSource.updates,
        );
        final twoRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'r1',
            kind: DiscoverRuleKind.subscribe,
            keyword: '规则一',
          ),
          DiscoverRule(
            id: 'r2',
            kind: DiscoverRuleKind.subscribe,
            keyword: '规则二',
          ),
        ]);
        final kv = <String, String>{updatesKey: twoRules.encodeJson()};
        final writeGates = <Completer<void>>[];
        final writtenPayloads = <String>[];

        resetDiscoverForTest(
          ruleRepository: DiscoverRuleRepository(
            readProperty: (key) async => kv[key] ?? '',
            writeProperty: (key, value) async {
              final gate = Completer<void>();
              writeGates.add(gate);
              await gate.future;
              writtenPayloads.add(value);
              kv[key] = value;
            },
          ),
          resetMatcher: false,
        );
        discoverMatcherProvider.resetForTest(
          converter: ZhConverter.fromDictionaries(
            phrasesText: '漢化\t汉化\n',
            charactersText: '漢\t汉\n',
          ),
        );

        await tester.pumpWidget(const MaterialApp(home: DiscoverScreen()));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('DISCOVER_TAB_RULES')));
        await tester.pumpAndSettle();

        // Trigger delete r1, then immediately trigger delete r2 before write 1 finishes.
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_DELETE_r1')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_DELETE_r2')));
        await tester.pump();

        // Only write 1 is in flight; write 2 is strictly queued behind it.
        expect(writeGates.length, 1);

        // Complete write 1 (keeps only r2).
        writeGates[0].complete();
        await tester.pump();
        await tester.pump();

        // Now write 2 starts against the confirmed post-write-1 state.
        expect(writeGates.length, 2);
        expect(writtenPayloads.length, 1);
        expect(writtenPayloads[0], contains('规则二'));
        expect(writtenPayloads[0], isNot(contains('规则一')));

        // Complete write 2 (clears remaining r2).
        writeGates[1].complete();
        await tester.pumpAndSettle();

        expect(writtenPayloads.length, 2);
        expect(writtenPayloads[1], isEmpty);
        expect(kv[updatesKey], isEmpty);
        expect(find.byKey(const Key('DISCOVER_RULES_EMPTY')), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'rule editor scopes targets by kind, handles legacy targets, read-only completed rules, and numeric workDislike validation',
      (tester) async {
        host_config.host = _originA;
        final updatesKey = DiscoverRuleRepository.storageKeyFor(
          DiscoverSource.updates,
        );
        final legacyRules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'legacy_sub_dislike',
            kind: DiscoverRuleKind.subscribe,
            keyword: '999',
            target: DiscoverRuleTarget.workDislike,
          ),
        ]);
        final kv = <String, String>{updatesKey: legacyRules.encodeJson()};

        resetDiscoverForTest(
          ruleRepository: DiscoverRuleRepository(
            readProperty: (key) async => kv[key] ?? '',
            writeProperty: (key, value) async => kv[key] = value,
          ),
          resetMatcher: false,
        );
        discoverMatcherProvider.resetForTest(
          converter: ZhConverter.fromDictionaries(
            phrasesText: '漢化\t汉化\n',
            charactersText: '漢\t汉\n',
          ),
        );

        await tester.pumpWidget(const MaterialApp(home: DiscoverScreen()));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('DISCOVER_TAB_RULES')));
        await tester.pumpAndSettle();

        // 1) Legacy invalid subscribe+workDislike rule opens without dropdown assertion error.
        await tester.tap(
          find.byKey(const Key('DISCOVER_RULE_EDIT_legacy_sub_dislike')),
        );
        await tester.pumpAndSettle();
        final dialogFinder = find.byType(AlertDialog);
        expect(find.text('编辑规则'), findsOneWidget);
        expect(
          find.descendant(of: dialogFinder, matching: find.text('作品不喜欢')),
          findsOneWidget,
        );

        // Switching to keepException resets invalid target to title.
        await tester.tap(find.widgetWithText(ChoiceChip, '保留例外'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: dialogFinder, matching: find.text('标题')),
          findsOneWidget,
        );
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        // 2) Add new rule: subscribe scopes out dislike targets; exclude includes them.
        await tester.tap(find.byKey(const Key('DISCOVER_ADD_RULE_ACTION')));
        await tester.pumpAndSettle();

        final menuItemFinder = find.byType(
          DropdownMenuItem<DiscoverRuleTarget>,
        );
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_TARGET_INPUT')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: menuItemFinder, matching: find.text('已读至末页')),
          findsWidgets,
        );
        expect(
          find.descendant(of: menuItemFinder, matching: find.text('完结状态')),
          findsNothing,
        );
        expect(
          find.descendant(of: menuItemFinder, matching: find.text('作品不喜欢')),
          findsNothing,
        );
        expect(
          find.descendant(of: menuItemFinder, matching: find.text('系列不喜欢')),
          findsNothing,
        );
        // Close dropdown menu by selecting current item '标题'.
        await tester.tap(find.text('标题').last);
        await tester.pumpAndSettle();

        // Switch to exclude -> workDislike and seriesDislike become available.
        await tester.tap(find.widgetWithText(ChoiceChip, '排除'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_TARGET_INPUT')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: menuItemFinder, matching: find.text('作品不喜欢')),
          findsWidgets,
        );
        expect(
          find.descendant(of: menuItemFinder, matching: find.text('系列不喜欢')),
          findsWidgets,
        );

        // Select workDislike -> numeric keyboard and positive integer validation.
        await tester.tap(find.text('作品不喜欢').last);
        await tester.pumpAndSettle();

        final workIdField = tester.widget<TextField>(
          find.byKey(const Key('DISCOVER_RULE_KEYWORD_INPUT')),
        );
        expect(workIdField.keyboardType, TextInputType.number);

        await tester.enterText(
          find.byKey(const Key('DISCOVER_RULE_KEYWORD_INPUT')),
          'abc',
        );
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_SAVE_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.text('请输入正整数作品 ID'), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('DISCOVER_RULE_KEYWORD_INPUT')),
          '0',
        );
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_SAVE_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.text('请输入正整数作品 ID'), findsOneWidget);

        // Switching back to subscribe while workDislike is selected resets to title.
        await tester.tap(find.widgetWithText(ChoiceChip, '订阅'));
        await tester.pumpAndSettle();
        expect(find.text('标题'), findsOneWidget);

        // Switch back to exclude, select workDislike, and save valid positive ID.
        await tester.tap(find.widgetWithText(ChoiceChip, '排除'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_TARGET_INPUT')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('作品不喜欢').last);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('DISCOVER_RULE_KEYWORD_INPUT')),
          '12345',
        );
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_SAVE_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.text('12345'), findsOneWidget);

        // 3) Add read-only completed rule under exclude -> displays 已读至末页 instead of raw 'completed'.
        await tester.tap(find.byKey(const Key('DISCOVER_ADD_RULE_ACTION')));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ChoiceChip, '排除'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_TARGET_INPUT')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('已读至末页').last);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('DISCOVER_RULE_KEYWORD_INPUT')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('DISCOVER_RULE_COMPLETED_INFO')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('DISCOVER_RULE_SAVE_BUTTON')));
        await tester.pumpAndSettle();

        final savedSet = DiscoverRuleSet.decodeJson(kv[updatesKey] ?? '');
        final completedRule = savedSet.rules.firstWhere(
          (r) => r.target == DiscoverRuleTarget.completed,
        );
        expect(completedRule.keyword, 'completed');
        expect(find.text('completed'), findsNothing);
        expect(find.text('已读至末页'), findsWidgets);

        // 4) Duplicate completed rule under same kind is rejected even without text field.
        await tester.tap(find.byKey(const Key('DISCOVER_ADD_RULE_ACTION')));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ChoiceChip, '排除'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_TARGET_INPUT')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('已读至末页').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('DISCOVER_RULE_SAVE_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.text('同类型下已存在该规则'), findsOneWidget);

        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
