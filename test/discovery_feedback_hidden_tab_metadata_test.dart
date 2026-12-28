import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/discover/feed_exclusions.dart';
import 'package:wnacg/lab/discover/feed_personalization_coordinator.dart';
import 'package:wnacg/lab/discover/recommend_preference_bridge.dart';
import 'package:wnacg/lab/recommend/discover_exclusion_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/preference_insights.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/feed_exclusion_controller.dart';

class _MemKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _FakeLocalSource implements RecommendLocalDataSource {
  final List<RecommendLocalWork> works;

  _FakeLocalSource(this.works);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => RecommendLocalDataset(
    taggedWorks: works,
    untaggedLocalCount: 0,
    taggedHistoryCount: works.length,
    untaggedHistoryCount: 0,
  );
}

class _FakeFolderSource implements OfficialFolderSource {
  @override
  bool get isLoggedIn => false;

  @override
  String get sessionScopeKey => 'guest';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async =>
      FetchComicResult(
        comics: const <ComicSimple>[],
        currentPage: page,
        maxPage: 1,
      );
}

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Network disabled in offline test');
  }
}

ComicSimple _comic(int id, {String? title}) => ComicSimple(
  id: id,
  title: title ?? 'Work #$id',
  cover: '',
  favouriteId: 0,
  pageCount: 24,
  listedDate: DateTime.utc(2026, 4, 1),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousHttpOverrides;
  final tempDirs = <Directory>[];

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < timeout) {
      await tester.pump();
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 25));
      if (predicate()) return;
    }
    fail('Condition not satisfied within ${timeout.inMilliseconds}ms');
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    host_config.host = 'https://www.wnacg.buzz';
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
    discoverStore.clear();
    discoverFilterMetadata.clear();
    discoverFeedRuleCache.clear();
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    resetRecommendPreferenceBridgeForTest();
    resetDiscoverExclusionBridgeForTest();
    resetFeedPersonalizationCoordinatorForTest();
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    discoverStore.clear();
    discoverFilterMetadata.clear();
    discoverFeedRuleCache.clear();
    resetDiscoverAccessForTest();
    resetDiscoverFeedExclusionsForTest();
    resetDiscoverForTest();
    resetRecommendPreferenceBridgeForTest();
    resetDiscoverExclusionBridgeForTest();
    resetFeedPersonalizationCoordinatorForTest();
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

  group('Solution 2: Local titles, preview taps, and unlocked hidden tab', () {
    testWidgets(
      'PreferenceInsightsScreen resolves local titles from discoverFilterMetadata, SQLite view_log, and downloads, supports preview tap vs restore, and unlocks Hidden tab when opt-in is OFF',
      (tester) async {
        const origin = 'https://www.wnacg.buzz';
        host_config.host = origin;
        await tester.runAsync(() async {
          final dir = await Directory.systemTemp.createTemp(
            'wnacg_hidden_tab_test_',
          );
          tempDirs.add(dir);
          await initStorage(root: dir.path);

          // Seed view_log for work 201 and downloads for work 202.
          await db.insert('view_log', <String, Object?>{
            'comic_id': 201,
            'title': 'SQLite ViewLog Title 201',
            'cover': 'https://www.wnacg.buzz/cover201.jpg',
            'favourite_id': 0,
            'last_page': 5,
            'viewed_at': 1700000000000,
          });
          await db.insert('downloads', <String, Object?>{
            'id': 202,
            'host': origin,
            'title': 'SQLite Download Title 202',
            'cover': 'https://www.wnacg.buzz/cover202.jpg',
            'deleting': 0,
          });
        });

        // Seed discoverFilterMetadata for work 203.
        final metadataIndex = DiscoverFilterMetadataIndex()
          ..setBridgedNeedsMetadata(true);
        metadataIndex.recordFetchedDetail(
          enabled: true,
          origin: origin,
          comicId: 203,
          metadata: const DiscoverDetailMetadata(
            title: 'RAM Metadata Title 203',
            tags: <String>['纯爱'],
          ),
        );

        final kv = _MemKv();
        final stateStore = DiscoveryStateStore(kv: kv, scopeProvider: () => '');
        await stateStore.dismiss(const <int>[201, 202, 203, 204]);

        // Reading Preferences is OFF (opt-out user).
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
          localDataSource: _FakeLocalSource(const <RecommendLocalWork>[]),
          folderSource: _FakeFolderSource(),
          discoveryStateStore: stateStore,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: PreferenceInsightsScreen(
              controller: controller,
              discoveryStateStore: stateStore,
              metadataIndexForTest: metadataIndex,
              originProviderForTest: () => origin,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // TabBar is visible even though Reading Preferences is OFF.
        expect(find.byKey(preferenceInsightsTabBarKey), findsOneWidget);
        expect(find.byKey(preferenceInsightsOptInOffKey), findsOneWidget);

        // Feedback tab still shows opt-in-off view.
        await tester.tap(find.byKey(preferenceInsightsFeedbackTabKey));
        await tester.pumpAndSettle();
        expect(find.byKey(preferenceInsightsOptInOffKey), findsOneWidget);

        // Hidden tab is unlocked and resolves all 3 local title sources + fallback.
        await tester.tap(find.byKey(preferenceInsightsHiddenTabKey));
        await tester.pumpAndSettle();
        await pumpUntil(
          tester,
          () => find.text('SQLite ViewLog Title 201').evaluate().isNotEmpty,
        );

        expect(find.byKey(preferenceInsightsHiddenListKey), findsOneWidget);
        expect(find.text('SQLite ViewLog Title 201'), findsOneWidget);
        expect(find.text('SQLite Download Title 202'), findsOneWidget);
        expect(find.text('RAM Metadata Title 203'), findsOneWidget);
        expect(find.text('作品 #204'), findsOneWidget);

        // Tapping 恢复 restores work 202 WITHOUT navigating to ComicInfoScreen.
        await tester.tap(
          find.byKey(preferenceInsightsHiddenRestoreButtonKey(202)),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ComicInfoScreen), findsNothing);
        expect(stateStore.current.dismissedIds, isNot(contains(202)));
        expect(find.text('SQLite Download Title 202'), findsNothing);

        // Tapping hidden work row 201 navigates to ComicInfoScreen preview.
        await tester.tap(find.byKey(preferenceInsightsHiddenItemKey(201)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byType(ComicInfoScreen), findsOneWidget);
        final pushed = tester.widget<ComicInfoScreen>(
          find.byType(ComicInfoScreen),
        );
        expect(pushed.comicSimple.id, 201);
        expect(pushed.comicSimple.title, 'SQLite ViewLog Title 201');
        expect(pushed.comicSimple.cover, 'https://www.wnacg.buzz/cover201.jpg');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(seconds: 11));
      },
    );

    testWidgets(
      'ComicInfoScreen._recordDiscoverDetailMetadata records title into discoverFilterMetadata',
      (tester) async {
        const origin = 'https://www.wnacg.buzz';
        host_config.host = origin;
        discoverFilterMetadata.setBridgedNeedsMetadata(true);

        const detailHtml = '''
<!doctype html><html><body>
  <div class="uwconn">
    <label>分類：同人誌</label>
    <label>頁數：42P</label>
    <a class="tagshow" href="/albums-index-tag-%E7%BA%AF%E7%88%B1.html">纯爱</a>
    <p>簡介：測試作品</p>
  </div>
  <div class="uwuinfo"><p>AuthorX</p></div>
</body></html>''';
        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path.contains('photos-index-aid-910')) {
              return http.Response(
                detailHtml,
                200,
                headers: const <String, String>{
                  'content-type': 'text/html; charset=utf-8',
                },
              );
            }
            return http.Response(
              '<html><body></body></html>',
              200,
              headers: const <String, String>{
                'content-type': 'text/html; charset=utf-8',
              },
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ComicInfoScreen(
              _comic(910, title: 'Recorded Detail Title 910'),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => discoverFilterMetadata.forOriginAndId(origin, 910) != null,
        );

        final indexed = discoverFilterMetadata.forOriginAndId(origin, 910)!;
        expect(indexed.title, 'Recorded Detail Title 910');
        expect(indexed.tags, contains('纯爱'));
        expect(indexed.totalPages, 42);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
      },
    );
  });

  group('Solution 3: Per-consumer metadata demand tracking & isolation', () {
    test(
      'FeedExclusionController with opt-in OFF and loadForFiltering() does not wipe DiscoverScreen rules, ranking demand, or cached entries',
      () async {
        const origin = 'https://www.wnacg.buzz';
        final index = DiscoverFilterMetadataIndex();

        // DiscoverScreen registers subscribe tag rule + ranking-weight bridged demand.
        index.setRules(
          DiscoverSource.updates,
          DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'sub_tag',
              kind: DiscoverRuleKind.subscribe,
              keyword: '纯爱',
              target: DiscoverRuleTarget.tag,
            ),
          ]),
        );
        index.setBridgedNeedsMetadata(true);
        index.recordFetchedDetail(
          enabled: true,
          origin: origin,
          comicId: 301,
          metadata: const DiscoverDetailMetadata(
            title: 'Cached 301',
            tags: <String>['纯爱'],
          ),
        );
        expect(index.needsMetadata, isTrue);
        expect(index.length, 1);

        // FeedExclusionController loads with discoverFeedExclusionsOptIn = false
        // and loadForFiltering() returning no excluded tags (needsTagMetadata = false).
        final feedController = FeedExclusionController(
          source: DiscoverSource.updates,
          sources: DiscoverSource.values,
          discoverFeedExclusionsEnabledReader: () => false,
          loadSourceRules: (_) async => DiscoverRuleSet.empty,
          loadBridgedPreferences: () async => BridgedRecommendPreferences.empty,
          ensureMatcherLoaded: () async => DiscoverMatcherProvider().current,
          metadataIndex: index,
        );
        await feedController.preparePage(
          origin: origin,
          scopeKey: 'home',
          comics: <ComicSimple>[_comic(301, title: 'Cached 301')],
        );
        feedController.dispose();

        // DiscoverScreen's rules, ranking demand, and cached entries survive.
        expect(index.needsMetadata, isTrue);
        expect(index.length, 1);
        expect(index.forOriginAndId(origin, 301)?.title, 'Cached 301');

        // Turning off DiscoverScreen's source rule still keeps ranking demand alive.
        index.setRules(DiscoverSource.updates, DiscoverRuleSet.empty);
        expect(index.needsMetadata, isTrue);
        expect(index.length, 1);

        // Turning off ranking demand now flips needsMetadata to false and clears _entries.
        index.setBridgedNeedsMetadata(false);
        expect(index.needsMetadata, isFalse);
        expect(index.length, 0);
      },
    );

    test(
      'DiscoverExclusionBridge.load() with subscribe-only rules does not wipe DiscoverScreen source rules or cached entries',
      () async {
        const origin = 'https://www.wnacg.buzz';
        final index = DiscoverFilterMetadataIndex();

        final subscribeOnly = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'sub_uploader',
            kind: DiscoverRuleKind.subscribe,
            keyword: 'FavoriteArtist',
            target: DiscoverRuleTarget.uploader,
          ),
        ]);
        final kv = <String, String>{};
        final repo = DiscoverRuleRepository(
          readProperty: (k) async => kv[k] ?? '',
          writeProperty: (k, v) async => kv[k] = v,
        );
        await repo.save(DiscoverSource.updates, subscribeOnly);
        await repo.save(DiscoverSource.rank, DiscoverRuleSet.empty);

        // DiscoverScreen registers its subscribe rule and caches a detail.
        index.setRules(DiscoverSource.updates, subscribeOnly);
        index.recordFetchedDetail(
          enabled: true,
          origin: origin,
          comicId: 401,
          metadata: const DiscoverDetailMetadata(
            title: 'Cached 401',
            uploaderName: 'FavoriteArtist',
          ),
        );
        expect(index.needsMetadata, isTrue);
        expect(index.length, 1);

        // DiscoverExclusionBridge loads and sees zero exclude rules -> clears only its own slot.
        final bridge = DiscoverExclusionBridge(
          ruleRepository: repo,
          discoverEnabledReader: () => true,
          ensureDiscoverEnabledLoaded: () async {},
          accountScopeReader: () => 'guest',
          originReader: () => origin,
          matcherProvider: DiscoverMatcherProvider()..resetForTest(),
          metadataIndex: index,
        );
        final loaded = await bridge.load();
        bridge.dispose();

        expect(loaded.hasExclusions, isFalse);
        expect(index.needsMetadata, isTrue);
        expect(index.length, 1);
        expect(index.forOriginAndId(origin, 401)?.title, 'Cached 401');

        // Clearing DiscoverScreen's rule now flips needsMetadata to false and clears _entries.
        index.setRules(DiscoverSource.updates, DiscoverRuleSet.empty);
        expect(index.needsMetadata, isFalse);
        expect(index.length, 0);
      },
    );
  });
}
