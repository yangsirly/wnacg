import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discover_exclusion_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/discovery_session_controller.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_plan.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';

class _MemKv implements RecommendKvStore {
  final Map<String, String> _data = <String, String>{};

  @override
  Future<String> read(String key) async => _data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    if (value.isEmpty) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
  }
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

Future<TagRecommendController> _buildTestRecommendController({
  List<String> orderedTags = const <String>['niche_a', 'niche_b'],
}) async {
  final fixedTime = DateTime.utc(2026, 12, 21, 12);
  final controller = TagRecommendController(
    store: RecommendStore(
      kv: _MemKv(),
      nowMs: () => fixedTime.millisecondsSinceEpoch,
    ),
    localDataSource: const _FakeLocalSource(<RecommendLocalWork>[]),
    folderSource: _DummyFolderSource(),
    engine: const TagRecommendationEngine(
      config: TagEngineConfig(maxOrderedTags: 20),
    ),
    now: () => fixedTime,
  );
  await controller.setEnabled(true);
  await controller.applyImportedTags(
    orderedTags: orderedTags,
    excludedTags: const <String>[],
  );
  return controller;
}

class _FakeLocalSource implements RecommendLocalDataSource {
  final List<RecommendLocalWork> works;

  const _FakeLocalSource(this.works);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = 200,
  }) async {
    return RecommendLocalDataset(
      taggedWorks: works,
      untaggedLocalCount: 0,
      taggedHistoryCount: 0,
      untaggedHistoryCount: 0,
    );
  }
}

ComicSimple _comic(
  int id, {
  String? title,
  DateTime? listedDate,
  int? pageCount,
}) {
  return ComicSimple(
    id: id,
    cover: '',
    title: title ?? 'Work $id',
    favouriteId: 0,
    listedDate: listedDate,
    pageCount: pageCount,
  );
}

DetailEnrichProgress _dummyProgress({
  required List<DiscoveryPick> picks,
  int fetchedCount = 1,
}) {
  return DetailEnrichProgress(
    cacheHits: 0,
    fetchedCount: fetchedCount,
    emptyTagCount: 0,
    fetchAttempted: fetchedCount,
    budget: picks.length,
    totalTargets: picks.length,
    failedCount: 0,
    excludedCount: 0,
    rateLimited: false,
    cancelled: false,
    stopReason: DetailEnrichStopReason.completed,
    picks: picks,
    enrichedIds: <int>{for (final p in picks) p.comic.id},
    excludedIds: const <int>{},
    resolvedTagsById: const <int, List<String>>{},
  );
}

typedef _TestTierEntry = ({
  DiscoveryPick pick,
  String primaryKey,
  Set<String> positiveKeys,
  int positiveMatchCount,
  int negativeMatchCount,
  int coarseIndex,
  bool isEnriched,
  bool isOlderTier,
});

/// Reference quadratic implementation matching the exact anchored-cohort and
/// mean-exposure semantics for differential testing against the indexed lazy
/// max-heap implementation in `_diversifyTier`.
List<DiscoveryPick> _referenceQuadraticDiversifyTier(
  List<_TestTierEntry> entries, {
  Map<String, int> initialTagExposure = const <String, int>{},
}) {
  if (entries.length <= 1) {
    return <DiscoveryPick>[for (final e in entries) e.pick];
  }
  final remaining = List<_TestTierEntry>.of(entries);
  final selected = <DiscoveryPick>[];
  final tagExposure = <String, int>{};
  final ubiquitousTags = <String>{};
  if (entries.length >= 4) {
    final counts = <String, int>{};
    for (final entry in entries) {
      for (final key in entry.positiveKeys) {
        counts[key] = (counts[key] ?? 0) + 1;
      }
    }
    for (final entry in counts.entries) {
      if (entry.value * 5 >= entries.length * 4) {
        ubiquitousTags.add(entry.key);
      }
    }
  }
  if (initialTagExposure.isNotEmpty) {
    for (final entry in initialTagExposure.entries) {
      if (entry.value > 0 && !ubiquitousTags.contains(entry.key)) {
        tagExposure[entry.key] = entry.value;
      }
    }
  }
  final routesByEntry = <_TestTierEntry, List<String>>{};
  for (final entry in entries) {
    if (entry.pick.score <= 0.0) {
      routesByEntry[entry] = const <String>[];
      continue;
    }
    final positive = entry.positiveKeys.toList()..sort();
    final specific = <String>[
      for (final k in positive)
        if (!ubiquitousTags.contains(k)) k,
    ];
    routesByEntry[entry] = specific.isNotEmpty
        ? specific
        : (positive.isNotEmpty ? <String>[positive.first] : const <String>[]);
  }
  final activeFeedSize = math.min(entries.length, 150);
  final routeExposureLimit = math.max(1, (activeFeedSize / 3).ceil());

  var maxEnrichedPositive = 0.0;
  var maxEnrichedSingleTag = 0.0;
  var maxUnenrichedPositive = 0.0;
  for (final entry in entries) {
    final score = entry.pick.score;
    if (score <= 0.0) continue;
    if (entry.isEnriched) {
      if (score > maxEnrichedPositive) maxEnrichedPositive = score;
      final tagCount = entry.positiveMatchCount > 1
          ? entry.positiveMatchCount
          : 1;
      final singleTagEquiv = score / tagCount;
      if (singleTagEquiv > maxEnrichedSingleTag) {
        maxEnrichedSingleTag = singleTagEquiv;
      }
    } else {
      if (score > maxUnenrichedPositive) maxUnenrichedPositive = score;
    }
  }
  final normalizeCohorts =
      maxEnrichedPositive > 0.0 && maxUnenrichedPositive > 0.0;
  final cohortAnchor = math.max(maxEnrichedSingleTag, maxUnenrichedPositive);

  double comparisonScore(_TestTierEntry entry) {
    final score = entry.pick.score;
    if (!normalizeCohorts || score <= 0.0) return score;
    if (entry.isEnriched) {
      return maxEnrichedPositive > 0.0 ? score / maxEnrichedPositive : score;
    }
    final anchored = cohortAnchor > 0.0 ? score / cohortAnchor : score;
    return anchored > 0.85 ? 0.85 : anchored;
  }

  var strongestPositiveScore = 0.0;
  var strongestSingleTagScore = 0.0;
  for (final entry in entries) {
    final score = comparisonScore(entry);
    if (score <= 0.0) continue;
    if (score > strongestPositiveScore) strongestPositiveScore = score;
    final tagCount = entry.positiveMatchCount > 1
        ? entry.positiveMatchCount
        : 1;
    final singleEquiv = normalizeCohorts ? score : (score / tagCount);
    if (singleEquiv > strongestSingleTagScore) {
      strongestSingleTagScore = singleEquiv;
    }
  }
  final multiTagOlderFloor = strongestPositiveScore * 0.5;
  final singleTagOlderFloor = strongestSingleTagScore * 0.5;

  bool qualifiesForOlderSlot(_TestTierEntry entry) {
    if (!entry.isOlderTier || entry.pick.score <= 0.0) return false;
    final floor = entry.positiveMatchCount <= 1
        ? singleTagOlderFloor
        : multiTagOlderFloor;
    return comparisonScore(entry) >= floor;
  }

  bool hasSaturated(List<String> routes) {
    for (final r in routes) {
      if ((tagExposure[r] ?? 0) >= routeExposureLimit) return true;
    }
    return false;
  }

  double effScore(_TestTierEntry entry, List<String> routes) {
    final score = comparisonScore(entry);
    if (score <= 0.0 || routes.isEmpty) return score;
    var sum = 0;
    for (final r in routes) {
      sum += tagExposure[r] ?? 0;
    }
    return score / (1.0 + 0.50 * (sum / routes.length));
  }

  bool isBetter(
    _TestTierEntry cand,
    double candEff,
    _TestTierEntry best,
    double bestEff,
    String lastPrimaryKey,
    bool? lastWasOlderTier,
  ) {
    final byEff = candEff.compareTo(bestEff);
    if (byEff != 0) return byEff > 0;
    if (normalizeCohorts) {
      final byNorm = comparisonScore(cand).compareTo(comparisonScore(best));
      if (byNorm != 0) return byNorm > 0;
      if (cand.isEnriched != best.isEnriched) return cand.isEnriched;
    } else {
      final byRaw = cand.pick.score.compareTo(best.pick.score);
      if (byRaw != 0) return byRaw > 0;
    }
    final byPos = cand.positiveMatchCount.compareTo(best.positiveMatchCount);
    if (byPos != 0) return byPos > 0;
    final byNeg = cand.negativeMatchCount.compareTo(best.negativeMatchCount);
    if (byNeg != 0) return byNeg < 0;
    if (lastPrimaryKey.isNotEmpty && cand.primaryKey != best.primaryKey) {
      final candRepeats = cand.primaryKey == lastPrimaryKey;
      final bestRepeats = best.primaryKey == lastPrimaryKey;
      if (candRepeats != bestRepeats) return !candRepeats;
    }
    if (lastWasOlderTier != null && cand.isOlderTier != best.isOlderTier) {
      return cand.isOlderTier != lastWasOlderTier;
    }
    if (cand.isEnriched != best.isEnriched) return cand.isEnriched;
    final byCoarse = cand.coarseIndex.compareTo(best.coarseIndex);
    if (byCoarse != 0) return byCoarse < 0;
    return cand.pick.comic.id.compareTo(best.pick.comic.id) < 0;
  }

  String lastPrimaryKey = '';
  bool? lastWasOlderTier;
  var olderSelectedCount = 0;

  while (remaining.isNotEmpty) {
    final slotIndex = selected.length;
    final isOlderCadenceSlot = slotIndex < 150 && (slotIndex + 1) % 6 == 0;
    final expectedOlderCount = (slotIndex + 1) ~/ 6;
    final reserveOlderSlot =
        isOlderCadenceSlot && olderSelectedCount < expectedOlderCount;
    var bestIdx = -1;
    var bestEff = double.negativeInfinity;
    if (reserveOlderSlot) {
      for (var i = 0; i < remaining.length; i++) {
        final cand = remaining[i];
        if (!qualifiesForOlderSlot(cand)) continue;
        final eff = effScore(cand, routesByEntry[cand]!);
        if (bestIdx < 0 ||
            isBetter(
              cand,
              eff,
              remaining[bestIdx],
              bestEff,
              lastPrimaryKey,
              lastWasOlderTier,
            )) {
          bestIdx = i;
          bestEff = eff;
        }
      }
    }
    if (bestIdx < 0) {
      bestIdx = 0;
      bestEff = effScore(remaining[0], routesByEntry[remaining[0]]!);
      for (var i = 1; i < remaining.length; i++) {
        final cand = remaining[i];
        final eff = effScore(cand, routesByEntry[cand]!);
        if (isBetter(
          cand,
          eff,
          remaining[bestIdx],
          bestEff,
          lastPrimaryKey,
          lastWasOlderTier,
        )) {
          bestIdx = i;
          bestEff = eff;
        }
      }
      final currentBest = remaining[bestIdx];
      if (currentBest.pick.score > 0.0 &&
          hasSaturated(routesByEntry[currentBest]!)) {
        final qualityFloor = comparisonScore(currentBest) * 0.80;
        var altIdx = -1;
        var altEff = double.negativeInfinity;
        for (var i = 0; i < remaining.length; i++) {
          final cand = remaining[i];
          final routes = routesByEntry[cand]!;
          if (comparisonScore(cand) < qualityFloor || hasSaturated(routes)) {
            continue;
          }
          final eff = effScore(cand, routes);
          if (altIdx < 0 ||
              isBetter(
                cand,
                eff,
                remaining[altIdx],
                altEff,
                lastPrimaryKey,
                lastWasOlderTier,
              )) {
            altIdx = i;
            altEff = eff;
          }
        }
        if (altIdx >= 0) bestIdx = altIdx;
      }
    }
    final picked = remaining.removeAt(bestIdx);
    selected.add(picked.pick);
    if (picked.isOlderTier && picked.pick.score > 0.0) olderSelectedCount++;
    for (final r in routesByEntry[picked]!) {
      tagExposure[r] = (tagExposure[r] ?? 0) + 1;
    }
    lastPrimaryKey = picked.primaryKey.isNotEmpty ? picked.primaryKey : '';
    lastWasOlderTier = picked.isOlderTier;
  }
  return selected;
}

void main() {
  final baseTime = DateTime.utc(2026, 6, 1);

  group('Solution 1: Controller-owned rerank state & lifecycle guards', () {
    test(
      'applyDeferredWideRerank and recordWideUnenrichedAppended persist in controller and isolate scope revisions',
      () {
        final controller = RecommendDiscoverySessionController(
          subscribeToLoginEvents: false,
        );
        addTearDown(controller.dispose);

        final scopeA = controller.stateForScope('scope_a');
        final p1 = _dummyProgress(
          picks: <DiscoveryPick>[
            DiscoveryPick(
              comic: _comic(1),
              matchedTags: const <String>['alpha'],
              score: 0.5,
            ),
          ],
        );
        final p2 = _dummyProgress(
          picks: <DiscoveryPick>[
            DiscoveryPick(
              comic: _comic(2),
              matchedTags: const <String>['beta'],
              score: 0.9,
            ),
          ],
        );
        scopeA.wideEnrichResult = p2;
        scopeA.wideDisplayedEnrichResult = p1;
        scopeA.widePendingRerankResult = p2;
        scopeA.wideHasDeferredRerank = true;

        final revBBefore = controller.revisionForScope('scope_b');
        final applied = controller.applyDeferredWideRerank('scope_a');
        expect(applied, isTrue);
        expect(scopeA.wideDisplayedEnrichResult, same(p2));
        expect(scopeA.widePendingRerankResult, isNull);
        expect(scopeA.wideHasDeferredRerank, isFalse);
        expect(controller.revisionForScope('scope_b'), equals(revBBefore));

        controller.recordWideUnenrichedAppended('scope_a', 5);
        expect(scopeA.wideUnenrichedAppendedCount, 5);
        controller.clearAndResetScope('scope_b');
        expect(scopeA.wideUnenrichedAppendedCount, 5);
      },
    );

    test(
      'validateOrResetContext clears stale work on mirror or style mismatch even when hasAnyWork is true',
      () {
        final controller = RecommendDiscoverySessionController(
          subscribeToLoginEvents: false,
        );
        addTearDown(controller.dispose);

        final state = controller.stateForScope('scope_a');
        state.siteOrigin = 'https://mirror-a.example';
        state.activeStyleId = 'style_1';
        state.activeStyleEpoch = 1;
        state.wideAttempted = true;
        state.wideEnriching = true;
        state.wideHasDeferredRerank = true;
        state.wideUnenrichedAppendedCount = 4;
        expect(state.hasAnyWork, isTrue);

        // Mirror changed while away -> must reset and report false.
        final valid = controller.validateOrResetContext(
          scopeKey: 'scope_a',
          siteOrigin: 'https://mirror-b.example',
          activeStyleId: 'style_1',
          activeStyleEpoch: 1,
        );
        expect(valid, isFalse);
        expect(state.hasAnyWork, isFalse);
        expect(state.wideEnriching, isFalse);
        expect(state.wideHasDeferredRerank, isFalse);
        expect(state.wideUnenrichedAppendedCount, 0);
        expect(state.siteOrigin, 'https://mirror-b.example');
      },
    );

    test(
      'onActiveAccountScopeChanged cancels background enrichment for prior account scopes',
      () {
        final controller = RecommendDiscoverySessionController(
          subscribeToLoginEvents: false,
        );
        addTearDown(controller.dispose);

        final stateA = controller.stateForScope('acct_a');
        stateA.wideEnriching = true;
        final epochBefore = stateA.wideEnrichEpoch;

        controller.onActiveAccountScopeChanged('acct_b');
        expect(stateA.wideEnriching, isFalse);
        expect(stateA.wideEnrichEpoch, greaterThan(epochBefore));

        // Logout cancels all active scopes.
        final stateB = controller.stateForScope('acct_b');
        stateB.wideEnriching = true;
        controller.onActiveAccountScopeChanged('guest', loggedOut: true);
        expect(stateB.wideEnriching, isFalse);
      },
    );

    testWidgets(
      'RecommendDiscoveryScreen persists deferred rerank dismissal across re-entry and cancels prior-account enrichment after dispose',
      (tester) async {
        final recommendController = await _buildTestRecommendController(
          orderedTags: const <String>['niche_a', 'niche_b'],
        );
        final stateKv = _MemKv();
        final modeKv = _MemKv();

        var activeScope = 'acct_a';
        var currentOrigin = 'https://mirror-a.example';
        final sessionController = RecommendDiscoverySessionController(
          activeAccountScopeProvider: () => activeScope,
          subscribeToLoginEvents: false,
        );
        addTearDown(sessionController.dispose);

        final firstTagCompleter = Completer<List<String>>();
        var fetchedIds = <int>[];

        Widget buildScreen() {
          return MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: recommendController,
              sessionControllerForTest: sessionController,
              accountScopeForTest: () => activeScope,
              currentSiteOriginForTest: () => currentOrigin,
              autoFirstStageEnrichForTest: false,
              stateStoreForTest: DiscoveryStateStore(kv: stateKv),
              modePreferenceStoreForTest: DiscoveryModePreferenceStore(
                kv: modeKv,
              ),
              tagCacheForTest: ComicTagCache(kv: _MemKv()),
              tagPageLoaderForTest: (tag, page) async {
                return FetchComicResult(
                  currentPage: page,
                  maxPage: 2,
                  comics: <ComicSimple>[_comic(5001), _comic(5002)],
                );
              },
              comicTagLoaderForTest: (id) async {
                fetchedIds.add(id);
                if (id == 5001) {
                  return firstTagCompleter.future;
                }
                return const <String>['niche_a'];
              },
            ),
          );
        }

        await tester.pumpWidget(buildScreen());
        await tester.pumpAndSettle();

        // Seed deferred rerank banner in controller and verify tapping applies
        // and stays dismissed after controller notification + screen re-entry.
        final scopeState = sessionController.stateForScope(
          recommendAccountScopeId(activeScope),
        );
        final p1 = _dummyProgress(
          picks: <DiscoveryPick>[
            DiscoveryPick(
              comic: _comic(5001),
              matchedTags: const <String>['niche_a'],
              score: 0.4,
            ),
          ],
        );
        final p2 = _dummyProgress(
          picks: <DiscoveryPick>[
            DiscoveryPick(
              comic: _comic(5002),
              matchedTags: const <String>['niche_a'],
              score: 0.8,
            ),
          ],
        );
        scopeState.wideMode = true;
        scopeState.wideAttempted = true;
        scopeState.wideEnrichResult = p2;
        scopeState.wideDisplayedEnrichResult = p1;
        scopeState.widePendingRerankResult = p2;
        scopeState.wideHasDeferredRerank = true;
        scopeState.siteOrigin = currentOrigin;
        scopeState.activeStyleId = recommendController.activeStyleId;
        scopeState.activeStyleEpoch = recommendController.styleEpoch;

        // Re-mount screen to restore state with deferred banner visible.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(buildScreen());
        await tester.pumpAndSettle();

        expect(find.byKey(wideDiscoveryApplyRerankBannerKey), findsOneWidget);
        await tester.tap(find.byKey(wideDiscoveryApplyRerankButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryApplyRerankBannerKey), findsNothing);

        // Controller notification must not restore the dismissed banner.
        sessionController.recordWideUnenrichedAppended(
          recommendAccountScopeId(activeScope),
          1,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryApplyRerankBannerKey), findsNothing);

        // Pop and re-enter under same context -> banner stays dismissed.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(buildScreen());
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryApplyRerankBannerKey), findsNothing);

        // Change mirror while away -> stale session must be reset.
        await tester.pumpWidget(const SizedBox.shrink());
        currentOrigin = 'https://mirror-b.example';
        await tester.pumpWidget(buildScreen());
        await tester.pumpAndSettle();
        expect(scopeState.hasAnyWork, isFalse);

        // Start enrichment, pop screen, switch account -> enrichment stops
        // before fetching second work.
        final stateAfter = sessionController.stateForScope(
          recommendAccountScopeId(activeScope),
        );
        final runFuture = sessionController.runWideDetailEnrichment(
          scopeKey: recommendAccountScopeId(activeScope),
          profile: recommendController.snapshot.ranking!.profile,
          coarsePicks: <DiscoveryPick>[
            DiscoveryPick(
              comic: _comic(5001),
              matchedTags: const <String>['niche_a'],
              score: 0.4,
            ),
            DiscoveryPick(
              comic: _comic(5002),
              matchedTags: const <String>['niche_a'],
              score: 0.3,
            ),
          ],
          siteOrigin: currentOrigin,
          tagLoader: (id) async {
            fetchedIds.add(id);
            if (id == 5001) return firstTagCompleter.future;
            return const <String>['niche_a'];
          },
          cache: ComicTagCache(kv: _MemKv()),
          isContextStillValid: () =>
              recommendAccountScopeId(activeScope) ==
              recommendAccountScopeId('acct_a'),
          isScrolledAway: () => false,
          effectiveBudget: 2,
          effectiveMaxBudget: 2,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tagMaxPages: null,
          priorSeenIds: const <int>{},
          priorPicks: const <DiscoveryPick>[],
          watchedArtists: const [],
          discoverExclusions: BridgedDiscoverExclusions.empty,
          discoverMetadataLookup: (_) => null,
        );
        await tester.pump();
        // Pop screen while enrichment is in flight, then switch account.
        await tester.pumpWidget(const SizedBox.shrink());
        activeScope = 'acct_b';
        sessionController.onActiveAccountScopeChanged(
          recommendAccountScopeId(activeScope),
        );
        firstTagCompleter.complete(const <String>['niche_a']);
        await runFuture;
        expect(stateAfter.wideEnriching, isFalse);
        expect(fetchedIds, equals(<int>[5001]));
      },
    );
  });

  group(
    'Solution 2: Indexed lazy max-heap _diversifyTier equivalence & speed',
    () {
      List<_TestTierEntry> buildRandomEntries(int count, int seed) {
        final rng = math.Random(seed);
        final tagPool = <String>[
          'ubiq',
          'alpha',
          'beta',
          'gamma',
          'delta',
          'epsilon',
          'zeta',
          'eta',
        ];
        return List<_TestTierEntry>.generate(count, (i) {
          final isEnriched = rng.nextBool();
          final isOlder = rng.nextInt(4) == 0;
          final keys = <String>{};
          if (rng.nextInt(10) < 9) {
            keys.add('ubiq'); // ~90% ubiquitous tag
          }
          final specificCount = 1 + rng.nextInt(3);
          for (var j = 0; j < specificCount; j++) {
            keys.add(tagPool[1 + rng.nextInt(tagPool.length - 1)]);
          }
          final sortedKeys = keys.toList()..sort();
          // Include intentional score ties via quantized buckets.
          final bucketScore = (1 + rng.nextInt(6)) * 0.15;
          return (
            pick: DiscoveryPick(
              comic: _comic(1000 + i),
              matchedTags: sortedKeys,
              score: bucketScore,
            ),
            primaryKey: sortedKeys.first,
            positiveKeys: keys,
            positiveMatchCount: keys.length,
            negativeMatchCount: rng.nextInt(2),
            coarseIndex: i,
            isEnriched: isEnriched,
            isOlderTier: isOlder,
          );
        });
      }

      test(
        'matches reference quadratic algorithm bit-for-bit across randomized pools, ties, ubiquitous tags, saturated routes, older slots, and non-positive tiers',
        () {
          for (final seed in <int>[7, 42, 99, 1337, 2026]) {
            final entries = buildRandomEntries(48, seed);
            final initialExposure = <String, int>{'alpha': 2, 'beta': 1};
            final actual = diversifyTierForTest(
              entries,
              initialTagExposure: initialExposure,
            );
            final expected = _referenceQuadraticDiversifyTier(
              entries,
              initialTagExposure: initialExposure,
            );
            expect(
              actual.map((p) => p.comic.id).toList(),
              equals(expected.map((p) => p.comic.id).toList()),
              reason: 'Mismatch on positive randomized seed $seed',
            );
          }

          // Non-positive tier (neutrals / negatives / disliked) fast path.
          final nonPositive = List<_TestTierEntry>.generate(30, (i) {
            final score = -(i % 3) * 0.2;
            return (
              pick: DiscoveryPick(
                comic: _comic(2000 + i),
                matchedTags: const <String>[],
                score: score,
              ),
              primaryKey: i.isEven ? 'p_a' : 'p_b',
              positiveKeys: const <String>{},
              positiveMatchCount: 0,
              negativeMatchCount: i % 2,
              coarseIndex: i,
              isEnriched: i % 3 == 0,
              isOlderTier: i % 4 == 0,
            );
          });
          expect(
            diversifyTierForTest(nonPositive).map((p) => p.comic.id).toList(),
            equals(
              _referenceQuadraticDiversifyTier(
                nonPositive,
              ).map((p) => p.comic.id).toList(),
            ),
          );
        },
      );

      test(
        'scales sub-quadratically on 150-candidate and 500-candidate tiers',
        () {
          final entries150 = buildRandomEntries(150, 101);
          final entries500 = buildRandomEntries(500, 202);

          // Warm up JIT.
          diversifyTierForTest(entries150);

          final swHeap150 = Stopwatch()..start();
          for (var i = 0; i < 10; i++) {
            diversifyTierForTest(entries150);
          }
          swHeap150.stop();

          final swHeap500 = Stopwatch()..start();
          for (var i = 0; i < 10; i++) {
            diversifyTierForTest(entries500);
          }
          swHeap500.stop();

          final swQuad500 = Stopwatch()..start();
          for (var i = 0; i < 3; i++) {
            _referenceQuadraticDiversifyTier(entries500);
          }
          swQuad500.stop();

          // Heap 500-candidate single pass should stay very fast (< 50ms) and
          // clearly beat quadratic scaling.
          final avgHeap500Us = swHeap500.elapsedMicroseconds / 10.0;
          final avgQuad500Us = swQuad500.elapsedMicroseconds / 3.0;
          expect(avgHeap500Us, lessThan(50000));
          expect(avgHeap500Us, lessThan(avgQuad500Us));
        },
      );
    },
  );

  group('Solution 3: Older archive band rotation & cross-cohort anchoring', () {
    test(
      'WideDiscoveryPlan.loadOlderStratum alternates between 45%-85% and 75%-100% bands across consecutive probes',
      () async {
        final plan = WideDiscoveryPlan(const <String>['alpha'], seed: 42);
        final requestedPages = <int>[];
        Future<FetchComicResult> loader(String tag, int page) async {
          requestedPages.add(page);
          return FetchComicResult(
            currentPage: page,
            maxPage: 20,
            comics: <ComicSimple>[_comic(page * 100 + 1)],
          );
        }

        // Initial cold batch observes maxPage = 20.
        await plan.next(loader, isCurrent: () => true, maxRequests: 1);
        expect(requestedPages, equals(<int>[1]));

        // Probe 1 -> band 0 (45%-85% of 20 => [9, 17]).
        final probe1 = await plan.loadOlderStratum(
          loader,
          isCurrent: () => true,
        );
        expect(probe1, isNotNull);
        expect(probe1!.page, inInclusiveRange(9, 17));

        // Probe 2 -> band 1 (75%-100% of 20 => [15, 20]).
        final probe2 = await plan.loadOlderStratum(
          loader,
          isCurrent: () => true,
        );
        expect(probe2, isNotNull);
        expect(probe2!.page, inInclusiveRange(15, 20));
        expect(probe2.page, isNot(equals(probe1.page)));
      },
    );

    test(
      'WideDiscoverySession does not let Discover-excluded older pool entries suppress loadOlderStratum probes',
      () async {
        const engine = TagRecommendationEngine();
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['alpha'],
              timestamp: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        final oldDate = DateTime.now().toUtc().subtract(
          const Duration(days: 180),
        );
        final freshDate = DateTime.now().toUtc().subtract(
          const Duration(days: 2),
        );

        final exclusions = BridgedDiscoverExclusions(
          rules: const <DiscoverRule>[
            DiscoverRule(
              id: 'r1',
              kind: DiscoverRuleKind.exclude,
              target: DiscoverRuleTarget.title,
              keyword: 'Forbidden',
            ),
          ],
        );

        final session = WideDiscoverySession(
          profile: profile,
          seed: 1,
          discoverExclusions: exclusions,
        );

        final requestedPages = <int>[];
        await session.load(
          (tag, page) async {
            requestedPages.add(page);
            if (page == 1) {
              return FetchComicResult(
                currentPage: 1,
                maxPage: 20,
                comics: <ComicSimple>[
                  _comic(10, title: 'Fresh Work', listedDate: freshDate),
                  _comic(11, title: 'Forbidden Old 1', listedDate: oldDate),
                  _comic(12, title: 'Forbidden Old 2', listedDate: oldDate),
                ],
              );
            }
            return FetchComicResult(
              currentPage: page,
              maxPage: 20,
              comics: <ComicSimple>[
                _comic(
                  200 + page,
                  title: 'Visible Old $page',
                  listedDate: oldDate,
                ),
              ],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          olderStratumDelay: Duration.zero,
        );

        // Because works 11 & 12 are excluded by Discover rules, session must
        // trigger loadOlderStratum deeper page probes (> page 1).
        expect(requestedPages.any((p) => p > 1), isTrue);
      },
    );

    test(
      'anchored cross-cohort _diversifyTier keeps weak unenriched single-tag pick below verified multi-tag enriched work',
      () {
        final verifiedMulti = (
          pick: DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['a', 'b'],
            score: 0.90,
          ),
          primaryKey: 'a',
          positiveKeys: const <String>{'a', 'b'},
          positiveMatchCount: 2,
          negativeMatchCount: 0,
          coarseIndex: 1,
          isEnriched: true,
          isOlderTier: false,
        );
        final verifiedMid = (
          pick: DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['c'],
            score: 0.50,
          ),
          primaryKey: 'c',
          positiveKeys: const <String>{'c'},
          positiveMatchCount: 1,
          negativeMatchCount: 0,
          coarseIndex: 2,
          isEnriched: true,
          isOlderTier: false,
        );
        final weakUnenriched = (
          pick: DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['d'],
            score: 0.20,
          ),
          primaryKey: 'd',
          positiveKeys: const <String>{'d'},
          positiveMatchCount: 1,
          negativeMatchCount: 0,
          coarseIndex: 0,
          isEnriched: false,
          isOlderTier: false,
        );

        final ordered = diversifyTierForTest(<_TestTierEntry>[
          weakUnenriched,
          verifiedMid,
          verifiedMulti,
        ]);
        // Weak unenriched (0.20) must NOT inflate to 1.0 or outrank verified picks.
        expect(ordered.first.comic.id, 1);
        expect(ordered[1].comic.id, 2);
        expect(ordered.last.comic.id, 3);
      },
    );

    test(
      '_effectiveTierScore uses mean positive-route exposure instead of worst-case max exposure',
      () {
        final pick = DiscoveryPick(
          comic: _comic(1),
          matchedTags: const <String>['a', 'b'],
          score: 1.0,
        );
        final multiTagScore = effectiveTierScoreForTest(
          pick: pick,
          tagExposure: const <String, int>{'a': 4, 'b': 0},
          routes: const <String>['a', 'b'],
        );
        final singleTagScore = effectiveTierScoreForTest(
          pick: pick,
          tagExposure: const <String, int>{'c': 2},
          routes: const <String>['c'],
        );
        // Both have mean exposure 2.0 => identical effective score (0.5).
        expect(multiTagScore, closeTo(singleTagScore, 1e-9));
        expect(multiTagScore, closeTo(0.5, 1e-9));
      },
    );

    test(
      'filterLowWeightDiscoveryPicks drops deferred low-weight unenriched picks when verified picks fill feedTargetCount',
      () {
        final picks = <DiscoveryPick>[
          for (var i = 1; i <= 5; i++)
            DiscoveryPick(
              comic: _comic(i),
              matchedTags: const <String>['a'],
              score: 10.0 - i,
            ),
          DiscoveryPick(
            comic: _comic(90),
            matchedTags: const <String>['u'],
            score: 0.1,
          ),
          DiscoveryPick(
            comic: _comic(91),
            matchedTags: const <String>['u'],
            score: 4.0,
          ),
        ];
        final res = filterLowWeightDiscoveryPicks(
          picks: picks,
          enrichedIds: const <int>{1, 2, 3, 4, 5},
          feedTargetCount: 5,
        );
        expect(res.kept.map((p) => p.comic.id), isNot(contains(90)));
        expect(res.filteredIds, contains(90));
      },
    );
  });

  group('Solution 4: Profile coverage dampening in seed selection', () {
    test(
      '20-work library with 3 ubiquitous (90%) and 4 niche (25%) tags puts >=2 niche tags in top 3 without altering TagAffinity.score',
      () {
        const engine = TagRecommendationEngine();
        final folderItems = <TagFolderRecord>[
          for (var i = 1; i <= 20; i++)
            TagFolderRecord(
              workId: i,
              tags: <String>[
                if (i <= 18) 'lang_zh',
                if (i <= 18) 'format_cg',
                if (i <= 18) 'uncensored',
                if (i >= 1 && i <= 5) 'niche_mecha',
                if (i >= 6 && i <= 10) 'niche_scifi',
                if (i >= 11 && i <= 15) 'niche_fantasy',
                if (i >= 16 && i <= 20) 'niche_mystery',
              ],
              capturedAt: baseTime,
            ),
        ];
        final profile = engine.buildProfile(
          folderItems: folderItems,
          referenceTime: baseTime,
        );

        expect(profile.taggedWorkCount, 20);
        expect(profile.tagWorkCounts['lang_zh'], 18);
        expect(profile.tagWorkCounts['niche_mecha'], 5);
        // Raw TagAffinity.score remains higher for ubiquitous tags.
        expect(
          profile.affinityOf('lang_zh'),
          greaterThan(profile.affinityOf('niche_mecha')),
        );

        final top3 = suggestedDiscoveryTags(profile, limit: 3);
        final nicheSet = <String>{
          'niche_mecha',
          'niche_scifi',
          'niche_fantasy',
          'niche_mystery',
        };
        final nicheInTop3 = top3.where(nicheSet.contains).length;
        expect(nicheInTop3, greaterThanOrEqualTo(2));

        // Ubiquitous tags are never dropped from larger candidate pools.
        final all7 = suggestedDiscoveryTags(profile, limit: 7);
        expect(
          all7,
          containsAll(<String>['lang_zh', 'format_cg', 'uncensored']),
        );

        // Downstream consumers reflect updated seed order.
        final candidates = buildDiscoveryCandidateTags(profile, limit: 7);
        final initialSelected = initialSelectedDiscoveryTags(
          profile,
          candidates,
        );
        expect(initialSelected, equals(top3));

        final wideSession = WideDiscoverySession(profile: profile);
        expect(wideSession.tags.take(3).toList(), equals(top3));
      },
    );

    test(
      'backfills ubiquitous positive tags when fewer than 3 specific tags exist and skips dampening on <4 works',
      () {
        const engine = TagRecommendationEngine();
        // 10 works: 3 ubiquitous (90%), only 1 niche (30%).
        final sparseNiche = engine.buildProfile(
          folderItems: <TagFolderRecord>[
            for (var i = 1; i <= 10; i++)
              TagFolderRecord(
                workId: i,
                tags: <String>[
                  if (i <= 9) 'ubiq_a',
                  if (i <= 9) 'ubiq_b',
                  if (i <= 9) 'ubiq_c',
                  if (i <= 3) 'only_niche',
                ],
                capturedAt: baseTime,
              ),
          ],
          orderedTags: const <String>['fallback_ordered'],
          referenceTime: baseTime,
        );
        final top3 = suggestedDiscoveryTags(sparseNiche, limit: 3);
        expect(top3.length, 3);
        expect(top3, contains('only_niche'));
        expect(top3, isNot(contains('fallback_ordered')));

        // Small profile (< 4 works): skips coverage dampening cleanly.
        final smallProfile = engine.buildProfile(
          folderItems: <TagFolderRecord>[
            for (var i = 1; i <= 3; i++)
              TagFolderRecord(
                workId: i,
                tags: <String>['common_a', 'common_b', if (i == 1) 'rare_c'],
                capturedAt: baseTime,
              ),
          ],
          referenceTime: baseTime,
        );
        final smallTop3 = suggestedDiscoveryTags(smallProfile, limit: 3);
        expect(smallTop3, equals(<String>['common_a', 'common_b', 'rare_c']));
      },
    );
  });

  group('Solution 5: Deep Scan budget split, bounded full rerank & governor fixes', () {
    test(
      'RecommendRequestGovernor.run does not consume tapBudget on cancellation or circuit trip during pacing sleep',
      () async {
        var now = DateTime.utc(2026, 6, 1, 0, 0, 0);
        var current = true;
        late RecommendRequestGovernor governor;
        governor = RecommendRequestGovernor(
          minInterval: const Duration(milliseconds: 500),
          now: () => now,
          sleep: (d) async {
            now = now.add(d);
            // Cancel during pacing sleep for call 2.
            current = false;
          },
        );

        final budget = RecommendTapBudget(limit: 5);
        await governor.run(
          origin: 'https://mirror.example',
          tapBudget: budget,
          action: () async => 'ok',
        );
        expect(budget.used, 1);

        await expectLater(
          () => governor.run(
            origin: 'https://mirror.example',
            tapBudget: budget,
            isCurrent: () => current,
            action: () async => 'should-not-run',
          ),
          throwsA(isA<RecommendGovernorCancelledException>()),
        );
        expect(budget.used, 1);

        // Circuit trip during pacing sleep also must not consume tapBudget.
        var tripDuringSleep = true;
        final governor2 = RecommendRequestGovernor(
          minInterval: const Duration(milliseconds: 500),
          now: () => now,
          sleep: (d) async {
            now = now.add(d);
          },
        );
        final budget2 = RecommendTapBudget(limit: 5);
        await governor2.run(
          origin: 'https://mirror.example',
          tapBudget: budget2,
          action: () async => 'ok',
        );
        expect(budget2.used, 1);
        final governor3 = RecommendRequestGovernor(
          minInterval: const Duration(milliseconds: 500),
          now: () => now,
          sleep: (d) async {
            if (tripDuringSleep) {
              tripDuringSleep = false;
              governor2.recordError(
                'https://mirror.example',
                const site.SiteHttpException('429', statusCode: 429),
              );
            }
            now = now.add(d);
          },
        );
        // Verify circuit open error via same governor instance.
        var shouldTrip = false;
        late RecommendRequestGovernor govSame;
        govSame = RecommendRequestGovernor(
          minInterval: const Duration(milliseconds: 500),
          now: () => now,
          sleep: (d) async {
            if (shouldTrip) {
              govSame.recordError(
                'https://mirror.example',
                const site.SiteHttpException('429', statusCode: 429),
              );
            }
            now = now.add(d);
          },
        );
        final budget3 = RecommendTapBudget(limit: 5);
        await govSame.run(
          origin: 'https://mirror.example',
          tapBudget: budget3,
          action: () async => 'first',
        );
        expect(budget3.used, 1);
        shouldTrip = true;
        await expectLater(
          () => govSame.run(
            origin: 'https://mirror.example',
            tapBudget: budget3,
            action: () async => 'blocked',
          ),
          throwsA(isA<RecommendGovernorCircuitOpenException>()),
        );
        expect(budget3.used, 1);
        expect(governor3.isCircuitOpen('https://mirror.example'), isFalse);
      },
    );

    test(
      'mid-run tapBudget exhaustion reports DetailEnrichStopReason.budgetExhausted even when uncachedTargets <= effectiveBudget',
      () async {
        const engine = TagRecommendationEngine();
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['alpha'],
              timestamp: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );
        final picks = <DiscoveryPick>[
          for (var i = 10; i < 14; i++)
            DiscoveryPick(
              comic: _comic(i),
              matchedTags: const <String>['alpha'],
              score: 0.5,
            ),
        ];
        final tapBudget = RecommendTapBudget(limit: 2);
        final res = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: picks,
          siteOrigin: 'https://mirror.example',
          tagLoader: (id) async => const <String>['alpha'],
          isCurrent: () => true,
          maxUncachedRequests: 8,
          maxBudget: 8,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tapBudget: tapBudget,
        );
        expect(res.fetchedCount, 2);
        expect(res.stopReason, DetailEnrichStopReason.budgetExhausted);
      },
    );

    test(
      'HTTP 429 retry stops immediately when Retry-After exceeds retry wait cap and retries cleanly when cooldown fits within cap',
      () async {
        const engine = TagRecommendationEngine();
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['alpha'],
              timestamp: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );
        final picks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(100),
            matchedTags: const <String>['alpha'],
            score: 0.5,
          ),
        ];

        // Case 1: Retry-After (120s) > maxRateLimitBackoff (1s) -> stops immediately.
        final govLong = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 60),
        );
        final sw = Stopwatch()..start();
        final longRes = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: picks,
          siteOrigin: 'https://long-429.example',
          tagLoader: (_) async {
            throw const site.SiteHttpException(
              'Too Many Requests',
              statusCode: 429,
              retryAfter: Duration(seconds: 120),
            );
          },
          isCurrent: () => true,
          retryOnRateLimit: true,
          maxRateLimitBackoff: const Duration(seconds: 1),
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          governor: govLong,
        );
        sw.stop();
        expect(longRes.stopReason, DetailEnrichStopReason.rateLimited);
        expect(sw.elapsedMilliseconds, lessThan(500));

        // Case 2: Cooldown (150ms) <= maxRateLimitBackoff (500ms) -> waits until
        // circuit closes and retries cleanly.
        var attempts = 0;
        final govShort = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(milliseconds: 150),
        );
        final shortRes = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: picks,
          siteOrigin: 'https://short-429.example',
          tagLoader: (_) async {
            attempts++;
            if (attempts == 1) {
              throw const site.SiteHttpException(
                'Too Many Requests',
                statusCode: 429,
              );
            }
            return const <String>['alpha', 'beta'];
          },
          isCurrent: () => true,
          retryOnRateLimit: true,
          maxRateLimitBackoff: const Duration(milliseconds: 500),
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          governor: govShort,
        );
        expect(attempts, 2);
        expect(shortRes.stopReason, DetailEnrichStopReason.completed);
        expect(shortRes.fetchedCount, 1);
      },
    );

    testWidgets(
      'Deep Scan reserves Stage-2 tokens for auto enrichment and full-candidate rerank bounds per-tap requests with cache continuation',
      (tester) async {
        final recommendController = await _buildTestRecommendController(
          orderedTags: const <String>['alpha', 'beta', 'gamma'],
        );

        final tagCache = ComicTagCache(kv: _MemKv());
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 60),
        );
        final sessionController = RecommendDiscoverySessionController(
          subscribeToLoginEvents: false,
        );
        addTearDown(sessionController.dispose);

        var pageFetches = 0;
        final enrichedIds = <int>[];
        var nextComicId = 1000;

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: recommendController,
              sessionControllerForTest: sessionController,
              requestGovernorForTest: governor,
              autoFirstStageEnrichForTest: true,
              stateStoreForTest: DiscoveryStateStore(kv: _MemKv()),
              modePreferenceStoreForTest: DiscoveryModePreferenceStore(
                kv: _MemKv(),
              ),
              tagCacheForTest: tagCache,
              currentSiteOriginForTest: () => 'https://mirror.example',
              tagPageLoaderForTest: (tag, page) async {
                pageFetches++;
                final comics = <ComicSimple>[
                  for (var i = 0; i < 6; i++) _comic(nextComicId++),
                ];
                return FetchComicResult(
                  currentPage: page,
                  maxPage: 20,
                  comics: comics,
                );
              },
              comicTagLoaderForTest: (id) async {
                enrichedIds.add(id);
                return const <String>['alpha'];
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Trigger Deep Scan directly.
        await tester.tap(find.byKey(wideDiscoveryQualityScanButtonKey));
        await tester.pumpAndSettle();

        // Stage-1 capped below 12 (8 steps), leaving >=4 tokens for Stage-2 auto enrichment.
        expect(pageFetches, lessThanOrEqualTo(8));
        expect(enrichedIds, isNotEmpty);
        expect(pageFetches + enrichedIds.length, lessThanOrEqualTo(12));

        // Now verify bounded per-tap full-candidate rerank on 60 uncached picks.
        final largePicks = <DiscoveryPick>[
          for (var i = 5000; i < 5060; i++)
            DiscoveryPick(
              comic: _comic(i),
              matchedTags: const <String>['alpha'],
              score: 0.5,
            ),
        ];
        final tap1Fetched = <int>[];
        final tap1Budget = RecommendTapBudget.manual(
          limit: defaultManualFullRerankTapBudget,
        );
        final tap1 = await enrichAndRerankDiscoveryPicks(
          profile: recommendController.snapshot.ranking!.profile,
          coarsePicks: largePicks,
          siteOrigin: 'https://mirror.example',
          tagLoader: (id) async {
            tap1Fetched.add(id);
            return const <String>['alpha'];
          },
          cache: tagCache,
          isCurrent: () => true,
          maxUncachedRequests: tap1Budget.limit,
          maxBudget: tap1Budget.limit,
          enrichAllCandidates: true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tapBudget: tap1Budget,
        );
        expect(tap1Fetched.length, defaultManualFullRerankTapBudget);
        expect(tap1.stopReason, DetailEnrichStopReason.budgetExhausted);
        expect(tap1.formatStatusSummary(), contains('全量分析'));

        // Second tap reuses cached results and enriches the next slice.
        final tap2Fetched = <int>[];
        final tap2Budget = RecommendTapBudget.manual(
          limit: defaultManualFullRerankTapBudget,
        );
        final tap2 = await enrichAndRerankDiscoveryPicks(
          profile: recommendController.snapshot.ranking!.profile,
          coarsePicks: largePicks,
          siteOrigin: 'https://mirror.example',
          tagLoader: (id) async {
            tap2Fetched.add(id);
            return const <String>['alpha'];
          },
          cache: tagCache,
          isCurrent: () => true,
          maxUncachedRequests: tap2Budget.limit,
          maxBudget: tap2Budget.limit,
          enrichAllCandidates: true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tapBudget: tap2Budget,
        );
        expect(tap2.cacheHits, defaultManualFullRerankTapBudget);
        expect(tap2Fetched.length, defaultManualFullRerankTapBudget);
        expect(tap2Fetched.toSet().intersection(tap1Fetched.toSet()), isEmpty);
      },
    );
  });
}
