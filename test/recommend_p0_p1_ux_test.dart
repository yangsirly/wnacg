import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/preference_insights.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  bool failNextWrite = false;

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('Simulated write failure');
    }
    values[key] = value;
  }
}

class _GatedKv implements RecommendKvStore {
  final _MemoryRecommendKv inner;
  final Future<void>? Function() gate;

  _GatedKv(this.inner, this.gate);

  @override
  Future<String> read(String key) => inner.read(key);

  @override
  Future<void> write(String key, String value) async {
    final pending = gate();
    if (pending != null) {
      await pending;
    }
    await inner.write(key, value);
  }
}

class _StaticLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;

  const _StaticLocalDataSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => dataset;
}

class _DummyFolderSource implements OfficialFolderSource {
  @override
  bool get isLoggedIn => false;

  @override
  String get sessionScopeKey => 'offline|none|';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async =>
      FetchComicResult(
        comics: const <ComicSimple>[],
        currentPage: page,
        maxPage: page,
      );
}

ComicSimple _comic(int id, {String title = '', DateTime? listedDate}) {
  return ComicSimple(
    id: id,
    title: title.isEmpty ? 'Comic $id' : title,
    cover: '',
    favouriteId: 0,
    listedDate: listedDate,
  );
}

FetchComicResult _page(int page, List<ComicSimple> comics, {int maxPage = 1}) {
  return FetchComicResult(comics: comics, currentPage: page, maxPage: maxPage);
}

TagPreferenceProfile _profileWith(
  Map<String, double> positiveTags, {
  Set<String> excludedTags = const <String>{},
}) {
  final affinities = <String, TagAffinity>{
    for (final entry in positiveTags.entries)
      entry.key: TagAffinity(
        canonicalTag: entry.key,
        displayTag: entry.key,
        score: entry.value,
        explicitContribution: entry.value * 0.6,
        folderContribution: entry.value * 0.4,
        importedContribution: 0.0,
        implicitContribution: 0.0,
      ),
  };
  return TagPreferenceProfile(
    tagAffinities: affinities,
    orderedTags: const <String>[],
    excludedTags: excludedTags,
    resolvedWorkSources: const <int, TagSignalSource>{},
    referenceTime: DateTime.utc(2026, 12, 23),
    channelStats: const TagChannelStats(
      explicitWorkCount: 1,
      folderWorkCount: 1,
      implicitWorkCount: 0,
      importedTagCount: 0,
      ignoredUntaggedWorkCount: 0,
      ignoredInvalidWorkCount: 0,
      ignoredFutureEventCount: 0,
      supersededFolderWorkCount: 0,
      supersededImplicitWorkCount: 0,
      explicitReliability: 1.0,
      folderReliability: 0.8,
      implicitReliability: 0.3,
    ),
  );
}

Future<TagRecommendController> _buildController({
  List<String> importedOrdered = const <String>[],
}) async {
  final fixedTime = DateTime(2026, 12, 23, 12);
  final store = RecommendStore(
    kv: _MemoryRecommendKv(),
    nowMs: () => fixedTime.millisecondsSinceEpoch,
  );
  final controller = TagRecommendController(
    store: store,
    localDataSource: _StaticLocalDataSource(
      RecommendLocalDataset(
        taggedWorks: const <RecommendLocalWork>[],
        untaggedLocalCount: 0,
        taggedHistoryCount: 0,
        untaggedHistoryCount: 0,
      ),
    ),
    folderSource: _DummyFolderSource(),
    now: () => fixedTime,
  );
  await controller.setEnabled(true);
  if (importedOrdered.isNotEmpty) {
    await controller.applyImportedTags(
      orderedTags: importedOrdered,
      excludedTags: const <String>[],
    );
  }
  return controller;
}

void main() {
  setUpAll(() {
    HttpOverrides.global = _RejectHttpOverrides();
  });

  group('P0 hard exclusion priority over detail-open click exemption', () {
    test('applyDiscoveryBatchOutcomes never resurrects hardExcludedIds', () {
      final profile = _profileWith(<String, double>{'alpha': 1.0});
      final state = applyDiscoveryBatchOutcomes(
        current: DiscoverySessionState.empty,
        profile: profile,
        excludedIds: const <int>{1, 2},
        requestedTags: const <String>['alpha'],
        outcomes: <DiscoveryTagFetchOutcome>[
          DiscoveryTagFetchOutcome(
            tag: 'alpha',
            page: 1,
            result: _page(1, <ComicSimple>[_comic(1), _comic(2), _comic(3)]),
          ),
        ],
        isFreshSearch: true,
        explicitlySelectedIds: const <int>{1, 2},
        hardExcludedIds: const <int>{2},
      );

      final ids = state.picks.map((p) => p.comic.id).toList();
      expect(ids, contains(1));
      expect(ids, contains(3));
      expect(ids, isNot(contains(2)));
    });

    test('rankWidePicks unconditionally excludes hardExcludedIds', () {
      final profile = _profileWith(<String, double>{'alpha': 1.0});
      final picks = rankWidePicks(
        profile: profile,
        byTag: <String, List<ComicSimple>>{
          'alpha': <ComicSimple>[_comic(10), _comic(20), _comic(30)],
        },
        excludedIds: const <int>{10, 20},
        seenIds: const <int>{},
        deeperIds: const <int>{},
        explicitlySelectedIds: const <int>{10, 20},
        hardExcludedIds: const <int>{20},
        limit: 5,
      );

      final ids = picks.map((p) => p.comic.id).toList();
      expect(ids, contains(10));
      expect(ids, contains(30));
      expect(ids, isNot(contains(20)));
    });

    test(
      'WideDiscoverySession keeps hardExcludedIds out of picks and undo',
      () async {
        final profile = _profileWith(<String, double>{'alpha': 1.0});
        final session = WideDiscoverySession(profile: profile);
        await session.load(
          (tag, page) async =>
              _page(page, <ComicSimple>[_comic(100), _comic(200), _comic(300)]),
          excludedIds: const <int>{100, 200},
          isCurrent: () => true,
          explicitlySelectedIds: const <int>{100, 200},
          hardExcludedIds: const <int>{200},
        );

        final ids = session.picks.map((p) => p.comic.id).toList();
        expect(ids, contains(100));
        expect(ids, contains(300));
        expect(ids, isNot(contains(200)));
        expect(
          session.unhideAndRestore(
            DiscoveryPick(
              comic: _comic(200),
              score: 1.0,
              matchedTags: const <String>['alpha'],
            ),
            0,
          ),
          isFalse,
        );
      },
    );
  });

  group('P0 dismiss undo in-place restore', () {
    test('DiscoverySessionState.restorePickAt restores at original index', () {
      final picks = <DiscoveryPick>[
        DiscoveryPick(
          comic: _comic(1),
          score: 1.0,
          matchedTags: const <String>['alpha'],
        ),
        DiscoveryPick(
          comic: _comic(2),
          score: 0.9,
          matchedTags: const <String>['alpha'],
        ),
        DiscoveryPick(
          comic: _comic(3),
          score: 0.8,
          matchedTags: const <String>['alpha'],
        ),
      ];
      final initial = DiscoverySessionState(
        activeTags: const <String>['alpha'],
        tagCursors: const <String, DiscoveryTagCursor>{},
        picks: picks,
        pendingPicks: const <DiscoveryPick>[],
        shownIds: const <int>{1, 2, 3},
        hasSearched: true,
        failedFreshTags: const <String>[],
      );

      final dismissed = initial.withoutExcludedIds(const <int>{2});
      expect(dismissed.picks.map((p) => p.comic.id).toList(), <int>[1, 3]);

      final restored = dismissed.restorePickAt(picks[1], 1);
      expect(restored.picks.map((p) => p.comic.id).toList(), <int>[1, 2, 3]);
    });

    testWidgets(
      'widget dismiss undo restores card in place and write failure rolls back',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final controller = await _buildController(
          importedOrdered: const <String>['alpha'],
        );
        final stateKv = _MemoryRecommendKv();
        final stateStore = DiscoveryStateStore(kv: stateKv);

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: stateStore,
              currentSiteOriginForTest: () => 'https://example.test',
              tagPageLoaderForTest: (tag, page) async =>
                  _page(page, <ComicSimple>[_comic(1), _comic(2), _comic(3)]),
              onOpenComicForTest: (_, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeManualChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(discoverySearchButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(2)), findsOneWidget);

        List<int> visibleOrder() {
          final entries = <({int id, double y})>[
            for (final id in const <int>[1, 2, 3])
              (
                id: id,
                y: tester.getTopLeft(find.byKey(discoveryItemKey(id))).dy,
              ),
          ]..sort((a, b) => a.y.compareTo(b.y));
          return entries.map((e) => e.id).toList();
        }

        final orderBefore = visibleOrder();

        await tester.tap(find.byKey(discoveryDismissKey(2)));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(2)), findsNothing);

        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(2)), findsOneWidget);
        expect(visibleOrder(), equals(orderBefore));

        stateKv.failNextWrite = true;
        await tester.tap(find.byKey(discoveryDismissKey(2)));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(2)), findsOneWidget);
        expect(visibleOrder(), equals(orderBefore));
        expect(find.text('忽略保存失败，已恢复该作品'), findsOneWidget);
      },
    );
  });

  group('P1 batched enrichment rerank and immediate exclusion', () {
    test(
      'emits progress-only snapshots between batches and excludes hit immediately',
      () async {
        final profile = _profileWith(
          <String, double>{'alpha': 1.0},
          excludedTags: const <String>{'blocked'},
        );
        final coarse = <DiscoveryPick>[
          for (var i = 1; i <= 5; i++)
            DiscoveryPick(
              comic: _comic(i),
              score: 1.0 - i * 0.05,
              matchedTags: const <String>['alpha'],
            ),
        ];
        final events = <DetailEnrichProgress>[];
        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://example.test',
          maxUncachedRequests: 5,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          rerankBatchSize: 4,
          isCurrent: () => true,
          tagLoader: (id) async {
            if (id == 3) {
              return const <String>['blocked'];
            }
            return const <String>['alpha'];
          },
          onProgress: events.add,
        );

        expect(events.length, 5);
        expect(events[0].isProgressOnly, isFalse);
        expect(events[1].isProgressOnly, isTrue);
        expect(events[2].isProgressOnly, isFalse);
        expect(events[2].excludedIds, contains(3));
        expect(events[3].isProgressOnly, isTrue);
        expect(result.excludedIds, contains(3));
        expect(result.picks.map((p) => p.comic.id), isNot(contains(3)));
      },
    );
  });

  group('P1 wide list retention, empty profile actions, and expandable reason', () {
    testWidgets(
      'wide list is retained on non-exclusion feedback update with rerank button',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final controller = await _buildController(
          importedOrdered: const <String>['alpha', 'beta'],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryRecommendKv()),
              currentSiteOriginForTest: () => 'https://example.test',
              autoFirstStageEnrichForTest: false,
              tagPageLoaderForTest: (tag, page) async => _page(
                page,
                tag == 'alpha'
                    ? <ComicSimple>[_comic(11), _comic(12)]
                    : <ComicSimple>[_comic(21), _comic(22)],
              ),
              onOpenComicForTest: (_, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(11)), findsOneWidget);

        await controller.setFeedback(
          workId: 11,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['alpha'],
        );
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(11)), findsNothing);
        expect(find.byKey(discoveryItemKey(12)), findsOneWidget);
        expect(find.byKey(wideDiscoveryStaleBannerKey), findsOneWidget);
        expect(find.byKey(wideDiscoveryRerankStaleButtonKey), findsOneWidget);

        await tester.tap(find.byKey(wideDiscoveryRerankStaleButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryStaleBannerKey), findsNothing);
        expect(find.byKey(discoveryItemKey(12)), findsNothing);
        expect(find.byKey(discoveryItemKey(21)), findsOneWidget);
      },
    );

    testWidgets(
      'empty profile routes direct-entry CTA and AppBar shortcut to RecommendScreen',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final emptyController = await _buildController();

        // Direct entry from a non-RecommendScreen route (e.g. Home/Updates/Ranking).
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => RecommendDiscoveryScreen(
                        controller: emptyController,
                        stateStoreForTest: DiscoveryStateStore(
                          kv: _MemoryRecommendKv(),
                        ),
                        currentSiteOriginForTest: () => 'https://example.test',
                      ),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        expect(find.byKey(discoveryEmptyProfileCardKey), findsOneWidget);
        expect(
          find.byKey(discoveryEmptyOpenPreferencesButtonKey),
          findsOneWidget,
        );
        expect(find.byKey(discoveryEmptyViewInsightsButtonKey), findsOneWidget);
        expect(
          find.byKey(discoveryAppBarOpenPreferencesButtonKey),
          findsOneWidget,
        );

        // Tapping empty-profile CTA pushes RecommendScreen instead of popping back to 'open'.
        await tester.tap(find.byKey(discoveryEmptyOpenPreferencesButtonKey));
        await tester.pumpAndSettle();
        expect(find.byType(RecommendScreen), findsOneWidget);
        expect(find.text('open'), findsNothing);

        // Navigating back returns to RecommendDiscoveryScreen.
        Navigator.of(tester.element(find.byType(RecommendScreen))).pop();
        await tester.pumpAndSettle();
        expect(find.byType(RecommendDiscoveryScreen), findsOneWidget);

        // Tapping AppBar '阅读偏好' shortcut also pushes RecommendScreen.
        await tester.tap(find.byKey(discoveryAppBarOpenPreferencesButtonKey));
        await tester.pumpAndSettle();
        expect(find.byType(RecommendScreen), findsOneWidget);

        Navigator.of(tester.element(find.byType(RecommendScreen))).pop();
        await tester.pumpAndSettle();

        // Tapping secondary '查看阅读偏好' opens PreferenceInsightsScreen with working '前往阅读偏好' CTA.
        await tester.tap(find.byKey(discoveryEmptyViewInsightsButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(preferenceInsightsEmptyTagsKey), findsOneWidget);
        expect(
          find.byKey(preferenceInsightsOpenPreferencesButtonKey),
          findsOneWidget,
        );
        expect(find.text('前往阅读偏好'), findsOneWidget);

        await tester.tap(
          find.byKey(preferenceInsightsOpenPreferencesButtonKey),
        );
        await tester.pumpAndSettle();
        expect(find.byType(RecommendScreen), findsOneWidget);
      },
    );

    testWidgets(
      'empty profile renders CTA even as root route (canPop == false) and pops back when openedFromRecommendScreen is true',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final emptyController = await _buildController();

        // 1) Root route (Navigator.canPop == false): button still renders and pushes RecommendScreen.
        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: emptyController,
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryRecommendKv()),
              currentSiteOriginForTest: () => 'https://example.test',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(discoveryEmptyOpenPreferencesButtonKey),
          findsOneWidget,
        );
        await tester.tap(find.byKey(discoveryEmptyOpenPreferencesButtonKey));
        await tester.pumpAndSettle();
        expect(find.byType(RecommendScreen), findsOneWidget);

        // 2) Opened from RecommendScreen (openedFromRecommendScreen: true):
        // both empty-profile CTA and AppBar shortcut pop back without stacking a duplicate RecommendScreen.
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('parent_recommend_app'),
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => RecommendDiscoveryScreen(
                        controller: emptyController,
                        openedFromRecommendScreen: true,
                        stateStoreForTest: DiscoveryStateStore(
                          kv: _MemoryRecommendKv(),
                        ),
                        currentSiteOriginForTest: () => 'https://example.test',
                      ),
                    ),
                  ),
                  child: const Text('parent_recommend_marker'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('parent_recommend_marker'));
        await tester.pumpAndSettle();
        expect(find.byType(RecommendDiscoveryScreen), findsOneWidget);

        await tester.tap(find.byKey(discoveryEmptyOpenPreferencesButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('parent_recommend_marker'), findsOneWidget);
        expect(find.byType(RecommendScreen), findsNothing);

        // Re-open and test AppBar shortcut pops back too.
        await tester.tap(find.text('parent_recommend_marker'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(discoveryAppBarOpenPreferencesButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('parent_recommend_marker'), findsOneWidget);
        expect(find.byType(RecommendScreen), findsNothing);
      },
    );

    testWidgets(
      'active discovery session exposes AppBar preferences shortcut to RecommendScreen',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final controller = await _buildController(
          importedOrdered: const <String>['alpha'],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryRecommendKv()),
              currentSiteOriginForTest: () => 'https://example.test',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(discoveryAppBarOpenPreferencesButtonKey),
          findsOneWidget,
        );
        await tester.tap(find.byKey(discoveryAppBarOpenPreferencesButtonKey));
        await tester.pumpAndSettle();
        expect(find.byType(RecommendScreen), findsOneWidget);
      },
    );

    testWidgets('recommendation reason expands inline without opening comic', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final controller = await _buildController(
        importedOrdered: const <String>['alpha'],
      );
      var opened = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: RecommendDiscoveryScreen(
            controller: controller,
            stateStoreForTest: DiscoveryStateStore(kv: _MemoryRecommendKv()),
            currentSiteOriginForTest: () => 'https://example.test',
            tagPageLoaderForTest: (tag, page) async =>
                _page(page, <ComicSimple>[_comic(42)]),
            onOpenComicForTest: (_, _) => opened++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(discoveryModeManualChipKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(discoverySearchButtonKey));
      await tester.pumpAndSettle();

      expect(find.byKey(discoveryReasonDetailKey(42)), findsNothing);
      await tester.tap(find.byKey(discoveryReasonKey(42)));
      await tester.pumpAndSettle();
      expect(find.byKey(discoveryReasonDetailKey(42)), findsOneWidget);
      expect(opened, 0);
    });
  });

  group('Codex blind-review regressions', () {
    testWidgets(
      'detail-excluded work does not reflow after feedback and rerank',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final fixedTime = DateTime(2026, 12, 23, 12);
        final store = RecommendStore(
          kv: _MemoryRecommendKv(),
          nowMs: () => fixedTime.millisecondsSinceEpoch,
        );
        final controller = TagRecommendController(
          store: store,
          localDataSource: _StaticLocalDataSource(
            RecommendLocalDataset(
              taggedWorks: const <RecommendLocalWork>[],
              untaggedLocalCount: 0,
              taggedHistoryCount: 0,
              untaggedHistoryCount: 0,
            ),
          ),
          folderSource: _DummyFolderSource(),
          now: () => fixedTime,
        );
        await controller.setEnabled(true);
        await controller.applyImportedTags(
          orderedTags: const <String>['alpha'],
          excludedTags: const <String>['blocked'],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryRecommendKv()),
              tagCacheForTest: ComicTagCache(kv: _MemoryRecommendKv()),
              currentSiteOriginForTest: () => 'https://example.test',
              autoFirstStageEnrichForTest: true,
              detailEnrichDelayForTest: Duration.zero,
              tagPageLoaderForTest: (tag, page) async =>
                  _page(page, <ComicSimple>[_comic(101), _comic(102)]),
              comicTagLoaderForTest: (id) async => id == 101
                  ? const <String>['blocked']
                  : const <String>['alpha'],
              onOpenComicForTest: (_, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();

        // Work 101 was only excluded via detail tags.
        expect(find.byKey(discoveryItemKey(101)), findsNothing);
        expect(find.byKey(discoveryItemKey(102)), findsOneWidget);

        // Ordinary feedback on unrelated work + tap rerank must NOT resurrect 101.
        await controller.setFeedback(
          workId: 999,
          vote: TagFeedbackVote.like,
          tags: const <String>['alpha'],
        );
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryRerankStaleButtonKey), findsOneWidget);

        await tester.tap(find.byKey(wideDiscoveryRerankStaleButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(101)), findsNothing);
        expect(find.byKey(discoveryItemKey(102)), findsOneWidget);
      },
    );

    testWidgets(
      'stale continuation keeps list and rerank switches to new profile pool',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final controller = await _buildController(
          importedOrdered: const <String>['oldTag'],
        );
        final requestedTags = <String>[];

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryRecommendKv()),
              currentSiteOriginForTest: () => 'https://example.test',
              autoFirstStageEnrichForTest: false,
              tagPageLoaderForTest: (tag, page) async {
                requestedTags.add(tag);
                return _page(page, <ComicSimple>[
                  _comic(tag == 'oldTag' ? page * 10 + 1 : 900 + page),
                ], maxPage: 3);
              },
              onOpenComicForTest: (_, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(11)), findsOneWidget);

        // Update profile without tapping rerank.
        await controller.applyImportedTags(
          orderedTags: const <String>['newTag'],
          excludedTags: const <String>[],
        );
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryStaleBannerKey), findsOneWidget);

        // Continuation load BEFORE rerank must keep existing list (item 11).
        await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(11)), findsOneWidget);

        // Tapping rerank rebuilds session with new profile pool ('newTag').
        await tester.tap(find.byKey(wideDiscoveryRerankStaleButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryStaleBannerKey), findsNothing);
        requestedTags.clear();

        await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
        await tester.pumpAndSettle();
        expect(requestedTags, contains('newTag'));
      },
    );

    testWidgets(
      'undo after fresh search does not insert old card into new list',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final controller = await _buildController(
          importedOrdered: const <String>['alpha'],
        );
        var searchRound = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryRecommendKv()),
              currentSiteOriginForTest: () => 'https://example.test',
              tagPageLoaderForTest: (tag, page) async {
                searchRound++;
                return searchRound == 1
                    ? _page(page, <ComicSimple>[_comic(1), _comic(2)])
                    : _page(page, <ComicSimple>[_comic(51), _comic(52)]);
              },
              onOpenComicForTest: (_, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeManualChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(discoverySearchButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(1)), findsOneWidget);

        await tester.tap(find.byKey(discoveryDismissKey(1)));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(1)), findsNothing);

        // Start a brand-new search while the undo SnackBar is still open.
        await tester.tap(find.byKey(discoverySearchButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(51)), findsOneWidget);

        // Tap 撤销 from the open SnackBar: card 1 must NOT enter the new list.
        final undoFinder = find.text('撤销');
        expect(undoFinder, findsOneWidget);
        await tester.tap(undoFinder);
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(1)), findsNothing);
        expect(find.byKey(discoveryItemKey(51)), findsOneWidget);
      },
    );

    testWidgets(
      'concurrent dismissals and delayed recordSeen do not clobber each other',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final controller = await _buildController(
          importedOrdered: const <String>['alpha'],
        );
        final gate1 = Completer<void>();
        final gate2 = Completer<void>();
        var writeIndex = 0;
        final kv = _MemoryRecommendKv();
        final stateStore = DiscoveryStateStore(kv: kv);

        // Delay first write (recordSeen) until after both dismissals have run.
        final gatedKv = _GatedKv(kv, () {
          writeIndex++;
          if (writeIndex == 1) return gate1.future;
          if (writeIndex == 2) return gate2.future;
          return null;
        });
        final gatedStore = DiscoveryStateStore(kv: gatedKv);

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: gatedStore,
              currentSiteOriginForTest: () => 'https://example.test',
              tagPageLoaderForTest: (tag, page) async =>
                  _page(page, <ComicSimple>[_comic(1), _comic(2), _comic(3)]),
              onOpenComicForTest: (_, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeManualChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(discoverySearchButtonKey));
        await tester.pump();

        // Optimistically dismiss 1 and 2 while recordSeen & dismiss 1 are in flight.
        await tester.tap(find.byKey(discoveryDismissKey(1)));
        await tester.pump();
        await tester.tap(find.byKey(discoveryDismissKey(2)));
        await tester.pump();

        gate2.complete();
        await tester.pump();
        gate1.complete();
        await tester.pumpAndSettle();

        expect(find.byKey(discoveryItemKey(1)), findsNothing);
        expect(find.byKey(discoveryItemKey(2)), findsNothing);
        expect(find.byKey(discoveryItemKey(3)), findsOneWidget);

        final persisted = await stateStore.load();
        expect(persisted.dismissedIds, contains(1));
        expect(persisted.dismissedIds, contains(2));
      },
    );

    testWidgets(
      'cross-mode detail exclusion hides work when switching back to manual',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final fixedTime = DateTime(2026, 12, 23, 12);
        final store = RecommendStore(
          kv: _MemoryRecommendKv(),
          nowMs: () => fixedTime.millisecondsSinceEpoch,
        );
        final controller = TagRecommendController(
          store: store,
          localDataSource: _StaticLocalDataSource(
            RecommendLocalDataset(
              taggedWorks: const <RecommendLocalWork>[],
              untaggedLocalCount: 0,
              taggedHistoryCount: 0,
              untaggedHistoryCount: 0,
            ),
          ),
          folderSource: _DummyFolderSource(),
          now: () => fixedTime,
        );
        await controller.setEnabled(true);
        await controller.applyImportedTags(
          orderedTags: const <String>['alpha'],
          excludedTags: const <String>['blocked'],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryRecommendKv()),
              tagCacheForTest: ComicTagCache(kv: _MemoryRecommendKv()),
              currentSiteOriginForTest: () => 'https://example.test',
              autoFirstStageEnrichForTest: true,
              detailEnrichDelayForTest: Duration.zero,
              tagPageLoaderForTest: (tag, page) async =>
                  _page(page, <ComicSimple>[_comic(101), _comic(102)]),
              comicTagLoaderForTest: (id) async => id == 101
                  ? const <String>['blocked']
                  : const <String>['alpha'],
              onOpenComicForTest: (_, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Manual mode displays both 101 and 102 initially.
        await tester.tap(find.byKey(discoveryModeManualChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(discoverySearchButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(101)), findsOneWidget);
        expect(find.byKey(discoveryItemKey(102)), findsOneWidget);

        // 2) Switch to wide mode; auto detail enrichment excludes 101.
        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(101)), findsNothing);
        expect(find.byKey(discoveryItemKey(102)), findsOneWidget);

        // 3) Switch back to manual mode: 101 must stay hidden!
        await tester.tap(find.byKey(discoveryModeManualChipKey));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryItemKey(101)), findsNothing);
        expect(find.byKey(discoveryItemKey(102)), findsOneWidget);
      },
    );

    testWidgets(
      'reason expanded state stays bound to comic ID after dismissing above card',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final controller = await _buildController(
          importedOrdered: const <String>['alpha'],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryRecommendKv()),
              currentSiteOriginForTest: () => 'https://example.test',
              tagPageLoaderForTest: (tag, page) async =>
                  _page(page, <ComicSimple>[_comic(1), _comic(2), _comic(3)]),
              onOpenComicForTest: (_, _) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeManualChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(discoverySearchButtonKey));
        await tester.pumpAndSettle();

        final entries = <({int id, double y})>[
          for (final id in const <int>[1, 2, 3])
            (id: id, y: tester.getTopLeft(find.byKey(discoveryItemKey(id))).dy),
        ]..sort((a, b) => a.y.compareTo(b.y));
        final firstId = entries[0].id;
        final secondId = entries[1].id;
        final thirdId = entries[2].id;

        await tester.tap(find.byKey(discoveryReasonKey(secondId)));
        await tester.pumpAndSettle();
        expect(find.byKey(discoveryReasonDetailKey(secondId)), findsOneWidget);
        expect(find.byKey(discoveryReasonDetailKey(thirdId)), findsNothing);

        await tester.tap(find.byKey(discoveryDismissKey(firstId)));
        await tester.pumpAndSettle();

        expect(find.byKey(discoveryReasonDetailKey(secondId)), findsOneWidget);
        expect(find.byKey(discoveryReasonDetailKey(thirdId)), findsNothing);
      },
    );
  });
}
