import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/rank_category_filter.dart';
import 'package:wnacg/screens/rank_category_filter_sheet.dart';
import 'package:wnacg/screens/rank_position_store.dart';
import 'package:wnacg/screens/rank_screen.dart';

const _host = 'https://rank-filter.example.com';
const _otherHost = 'https://other-filter.example.com';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Rank filter test rejects direct network');
}

ComicSimple _comic(int id, String title) => ComicSimple(
  id: id,
  cover: '/cover/$id.webp',
  title: title,
  favouriteId: 0,
);

http.Response _rankingHtml(List<(int id, String title)> items, {int page = 1}) {
  final cards = StringBuffer();
  for (final (id, title) in items) {
    cards.write('''
<li class="gallary_item">
  <div class="pic_box"><a href="/photos-index-aid-$id.html" title="$title">
    <img src="/cover/$id.webp" /></a></div>
  <div class="info"><div class="title"><a href="/photos-index-aid-$id.html">$title</a></div></div>
</li>''');
  }
  return http.Response.bytes(
    utf8.encode('''<html><body>
<div class="gallary_wrap"><ul class="cc">$cards</ul></div>
<div class="paginator"><span class="thispage">$page</span></div>
</body></html>'''),
    200,
    headers: const {'content-type': 'text/html; charset=utf-8'},
  );
}

void main() {
  group('RankCategoryFilter model and store', () {
    test('normalizes, deduplicates, orders canonically, and bounds size', () {
      final filter = RankCategoryFilter(
        mode: RankCategoryFilterMode.include,
        categoryIds: const [
          '1',
          'invalid',
          '',
          '5',
          '1',
          '12',
          '16',
          '2',
          '22',
          '3',
          '37',
        ],
      );
      expect(
        RankCategoryFilter(
          mode: RankCategoryFilterMode.exclude,
          categoryIds: const [],
        ),
        const RankCategoryFilter.none(),
      );
      expect(filter.isActive, isTrue);
      expect(filter.isExcludeBlocked, isFalse);
      expect(filter.categoryIds, hasLength(maxRankCategorySelections));
      expect(filter.categoryIds, const ['5', '1', '12', '16', '2', '22']);
      expect(filter.cacheKey, 'include:5,1,12,16,2,22');
    });

    test('serializes round-trip and rejects malformed payloads', () {
      final original = RankCategoryFilter(
        mode: RankCategoryFilterMode.exclude,
        categoryIds: const ['6', '5'],
      );
      final parsed = RankCategoryFilter.tryParseJson(original.toEncodedJson());
      expect(parsed, original);
      expect(parsed!.isExcludeBlocked, isTrue);
      expect(RankCategoryFilter.tryParseJson(''), isNull);
      expect(RankCategoryFilter.tryParseJson('not-json'), isNull);
      expect(
        RankCategoryFilter.tryParseJson('{"v":99,"mode":"include","categories":["5"]}'),
        isNull,
      );
      expect(
        RankCategoryFilter.tryParseJson('{"v":1,"mode":"maybe","categories":["5"]}'),
        isNull,
      );
    });

    test('store isolates filters per host and clears on inactive save', () async {
      final storage = <String, String>{};
      final store = RankCategoryFilterStore(
        readProperty: (k) async => storage[k] ?? '',
        writeProperty: (k, v) async => storage[k] = v,
      );
      final filterA = RankCategoryFilter(
        mode: RankCategoryFilterMode.include,
        categoryIds: const ['5', '1'],
      );
      await store.save(origin: _host, filter: filterA);
      expect(await store.load(origin: _host), filterA);
      expect(
        await store.load(origin: _otherHost),
        const RankCategoryFilter.none(),
      );
      await store.save(origin: _host, filter: const RankCategoryFilter.none());
      expect(
        await store.load(origin: _host),
        const RankCategoryFilter.none(),
      );
    });
  });

  group('fetchFilteredRankPage and merge', () {
    test('round-robin merge deduplicates by comic ID with stable order', () {
      final merged = mergeRankCategoryPages([
        [_comic(10, 'A1'), _comic(20, 'A2-dup'), _comic(30, 'A3')],
        [_comic(20, 'B1'), _comic(40, 'B2')],
        [_comic(10, 'C1-dup'), _comic(50, 'C2')],
      ]);
      expect(
        merged.map((c) => '${c.id}:${c.title}').toList(),
        ['10:A1', '20:B1', '40:B2', '50:C2', '30:A3'],
      );
    });

    test('include mode bounds concurrency and tracks partial failures', () async {
      final filter = RankCategoryFilter(
        mode: RankCategoryFilterMode.include,
        categoryIds: const ['5', '1', '12', '16'],
      );
      var inFlight = 0;
      var peakInFlight = 0;
      final calls = <String?>[];
      final result = await fetchFilteredRankPage(
        filter: filter,
        page: 1,
        fetchStream: (page, category) async {
          calls.add(category);
          inFlight++;
          if (inFlight > peakInFlight) peakInFlight = inFlight;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          inFlight--;
          if (category == '12') {
            throw StateError('Simulated stream error');
          }
          return FetchComicResult(
            comics: [_comic(int.parse(category!) * 10, 'c-$category')],
            currentPage: page,
            maxPage: category == '16' ? 3 : 2,
          );
        },
      );
      expect(peakInFlight, lessThanOrEqualTo(maxConcurrentRankCategoryRequests));
      expect(calls, const ['5', '1', '12', '16']);
      expect(result.requestedStreams, 4);
      expect(result.failedStreams, 1);
      expect(result.hasPartialFailure, isTrue);
      expect(result.page.maxPage, 3);
      expect(result.page.comics.map((c) => c.id), [50, 10, 160]);
    });

    test('exclude mode fails closed with zero requests', () async {
      final filter = RankCategoryFilter(
        mode: RankCategoryFilterMode.exclude,
        categoryIds: const ['5'],
      );
      var called = false;
      final result = await fetchFilteredRankPage(
        filter: filter,
        page: 1,
        fetchStream: (_, _) async {
          called = true;
          throw StateError('Must not be called');
        },
      );
      expect(called, isFalse);
      expect(result.excludeBlocked, isTrue);
      expect(result.requestedStreams, 0);
      expect(result.page.comics, isEmpty);
    });
  });

  group('RankScreen category filter UI', () {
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

    testWidgets(
      'supports include merge, exclude fail-closed, reset on 320dp large text',
      (tester) async {
        tester.view.physicalSize = const Size(320, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.runAsync(() async {
          final dir = await Directory.systemTemp.createTemp('rank_filter_ui_');
          root = dir;
          await initStorage(root: dir.path);
          host_config.host = _host;
          await writeProperty(
            'pager_controller_mode',
            PagerControllerMode.pager.toString(),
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

        final filterStorage = <String, String>{};
        final filterStore = RankCategoryFilterStore(
          readProperty: (k) async => filterStorage[k] ?? '',
          writeProperty: (k, v) async => filterStorage[k] = v,
        );
        final positionStorage = <String, String>{};
        final positionStore = RankPositionStore(
          readProperty: (k) async => positionStorage[k] ?? '',
          writeProperty: (k, v) async => positionStorage[k] = v,
        );

        final requestedPaths = <String>[];
        site.setSiteHttpClient(MockClient((request) async {
          requestedPaths.add(request.url.path);
          if (request.url.path.endsWith('-cate-5.html')) {
            return _rankingHtml([
              (101, 'shared-comic'),
              (501, 'doujin-only'),
            ]);
          }
          if (request.url.path.endsWith('-cate-1.html')) {
            return _rankingHtml([
              (101, 'shared-comic-dup'),
              (102, 'translated-only'),
            ]);
          }
          return _rankingHtml([(900, 'all-comic-1')]);
        }));

        Future<void> waitFor(Finder finder) async {
          final timer = Stopwatch()..start();
          while (timer.elapsed < const Duration(seconds: 8)) {
            await tester.pump(const Duration(milliseconds: 30));
            if (finder.evaluate().isNotEmpty) return;
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
          }
          fail('Timed out waiting for $finder. Requests: $requestedPaths');
        }

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 720),
                textScaler: TextScaler.linear(2.0),
              ),
              child: RankScreen(
                inMainTab: true,
                positionStore: positionStore,
                filterStore: filterStore,
              ),
            ),
          ),
        );

        await waitFor(find.text('all-comic-1'));
        expect(requestedPaths, ['/albums-favorite_ranking-type-day-cate.html']);
        expect(find.byKey(rankActiveFilterBarKey), findsNothing);
        expect(tester.takeException(), isNull);

        // Open filter sheet and select two categories in include mode.
        await tester.tap(find.byKey(rankFilterActionKey));
        await tester.pumpAndSettle();
        expect(find.byKey(rankFilterSheetKey), findsOneWidget);
        expect(find.byKey(rankFilterExcludeNoticeKey), findsNothing);
        await tester.tap(find.byKey(rankFilterCategoryKey('5')));
        await tester.tap(find.byKey(rankFilterCategoryKey('1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(rankFilterConfirmButtonKey));
        await waitFor(find.text('doujin-only'));
        await waitFor(find.text('translated-only'));
        expect(find.text('shared-comic'), findsOneWidget);
        expect(find.text('shared-comic-dup'), findsNothing);
        expect(find.byKey(rankActiveFilterBarKey), findsOneWidget);
        expect(requestedPaths, [
          '/albums-favorite_ranking-type-day-cate.html',
          '/albums-favorite_ranking-type-day-cate-5.html',
          '/albums-favorite_ranking-type-day-cate-1.html',
        ]);
        expect(
          await filterStore.load(origin: _host),
          RankCategoryFilter(
            mode: RankCategoryFilterMode.include,
            categoryIds: const ['5', '1'],
          ),
        );

        // Switch to exclude mode: shows warning in sheet and fails closed.
        final requestsBeforeExclude = requestedPaths.length;
        await tester.tap(find.byKey(rankFilterActionKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(rankFilterModeExcludeKey));
        await tester.pumpAndSettle();
        expect(find.byKey(rankFilterExcludeNoticeKey), findsOneWidget);
        await tester.tap(find.byKey(rankFilterConfirmButtonKey));
        await waitFor(find.byKey(rankExcludeBlockedPanelKey));
        expect(requestedPaths.length, requestsBeforeExclude);

        // Switch back to include from the blocked panel.
        await tester.tap(find.byKey(rankExcludeSwitchIncludeKey));
        await waitFor(find.text('doujin-only'));

        // Reset from active filter bar restores unfiltered route and clears store.
        await tester.tap(find.byKey(rankActiveFilterResetKey));
        await waitFor(find.text('all-comic-1'));
        expect(find.byKey(rankActiveFilterBarKey), findsNothing);
        expect(
          await filterStore.load(origin: _host),
          const RankCategoryFilter.none(),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
