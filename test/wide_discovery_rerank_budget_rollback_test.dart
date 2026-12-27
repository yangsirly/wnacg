import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discover_exclusion_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session_controller.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_plan.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';

class _MemKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _LocalSource implements RecommendLocalDataSource {
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => RecommendLocalDataset(
    taggedWorks: const <RecommendLocalWork>[],
    untaggedLocalCount: 0,
    taggedHistoryCount: 0,
    untaggedHistoryCount: 0,
  );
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

ComicSimple _comic(
  int id, {
  String? title,
  int pageCount = 24,
  DateTime? listedDate,
}) {
  return ComicSimple(
    id: id,
    title: title ?? 'Work #$id',
    cover: '',
    favouriteId: 0,
    pageCount: pageCount,
    listedDate: listedDate,
  );
}

TagPreferenceProfile _profile({
  required Map<String, double> scores,
  Set<String> excludedTags = const <String>{},
}) {
  final affinities = <String, TagAffinity>{};
  final ordered = <String>[];
  for (final entry in scores.entries) {
    final key = defaultCanonicalizeTag(entry.key);
    affinities[key] = TagAffinity(
      canonicalTag: key,
      displayTag: entry.key,
      score: entry.value,
      explicitContribution: entry.value,
      folderContribution: 0.0,
      importedContribution: 0.0,
      implicitContribution: 0.0,
    );
    ordered.add(key);
  }
  return TagPreferenceProfile(
    tagAffinities: affinities,
    orderedTags: ordered,
    excludedTags: excludedTags.map(defaultCanonicalizeTag).toSet(),
    resolvedWorkSources: const <int, TagSignalSource>{},
    channelStats: const TagChannelStats(
      explicitWorkCount: 1,
      folderWorkCount: 0,
      implicitWorkCount: 0,
      importedTagCount: 0,
      ignoredUntaggedWorkCount: 0,
      ignoredInvalidWorkCount: 0,
      ignoredFutureEventCount: 0,
      supersededFolderWorkCount: 0,
      supersededImplicitWorkCount: 0,
      explicitReliability: 1.0,
      folderReliability: 0.0,
      implicitReliability: 0.0,
    ),
    referenceTime: DateTime.utc(2026, 12, 25),
  );
}

Future<TagRecommendController> _buildScreenController({
  required List<String> tags,
}) async {
  final fixedTime = DateTime(2026, 12, 25, 12);
  final store = RecommendStore(
    kv: _MemKv(),
    nowMs: () => fixedTime.millisecondsSinceEpoch,
  );
  final controller = TagRecommendController(
    store: store,
    localDataSource: _LocalSource(),
    folderSource: _DummyFolderSource(),
    engine: const TagRecommendationEngine(
      config: TagEngineConfig(maxOrderedTags: 20),
    ),
    now: () => fixedTime,
  );
  await controller.setEnabled(true);
  await controller.applyImportedTags(
    orderedTags: tags,
    excludedTags: const <String>[],
  );
  return controller;
}

Widget _wrapScreen(Widget child) => MaterialApp(home: Scaffold(body: child));

void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  final now = DateTime.utc(2026, 12, 25);

  group('Solution 1: Carry rarity, tag depths, and favorite quality through rerank', () {
    test(
      'fromRerankedPicks preserves observedTagMaxPages and satisfies maxPage >= 4 older-stratum guard on next load',
      () async {
        final profile = _profile(scores: const <String, double>{'alpha': 1.0});
        final previousPicks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(101, listedDate: now),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];

        final reranked = WideDiscoverySession.fromRerankedPicks(
          profile: profile,
          previousPicks: previousPicks,
          excludedIds: const <int>{},
          hardExcludedIds: const <int>{},
          initialTagMaxPages: const <String, int>{'alpha': 12},
        );

        expect(
          reranked.observedTagMaxPages,
          equals(<String, int>{'alpha': 12}),
        );

        final requestedPages = <int>[];
        await reranked.load(
          (tag, page) async {
            requestedPages.add(page);
            // Return maxPage=12 on every page, with fresh items on page 1
            // and an older item on deeper pages so older-stratum probe runs.
            final isDeep = page >= 2;
            return FetchComicResult(
              comics: <ComicSimple>[
                _comic(
                  200 + page,
                  listedDate: isDeep
                      ? now.subtract(const Duration(days: 400))
                      : now.subtract(const Duration(days: 1)),
                ),
              ],
              currentPage: page,
              maxPage: 12,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          olderStratumDelay: Duration.zero,
        );

        // Next load immediately satisfied older-stratum guard and probed deeper pages.
        expect(requestedPages.any((p) => p >= 2), isTrue);
      },
    );

    test(
      'fromRerankedPicks applies tag rarity down-weighting to broad tags relative to niche tags',
      () {
        final profile = _profile(
          scores: const <String, double>{'broad': 1.0, 'niche': 1.0},
        );
        final previousPicks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(101, listedDate: now),
            matchedTags: const <String>['broad'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(102, listedDate: now),
            matchedTags: const <String>['niche'],
            score: 1.0,
          ),
        ];

        final reranked = WideDiscoverySession.fromRerankedPicks(
          profile: profile,
          previousPicks: previousPicks,
          excludedIds: const <int>{},
          hardExcludedIds: const <int>{},
          initialTagMaxPages: const <String, int>{'broad': 600, 'niche': 2},
        );

        expect(reranked.picks.length, 2);
        expect(reranked.picks.first.comic.id, 102);
        expect(
          reranked.picks.first.score,
          greaterThan(reranked.picks.last.score),
        );
      },
    );

    test(
      'rankWidePicks and fromRerankedPicks apply computeAgeAdjustedFavoriteQualityFactor when resolvedFavoriteCountById is provided and remain unchanged when empty',
      () {
        final profile = _profile(scores: const <String, double>{'alpha': 1.0});
        final listed = now.subtract(const Duration(days: 180));
        final lowFavComic = _comic(101, listedDate: listed);
        final highFavComic = _comic(102, listedDate: listed);

        final byTag = <String, List<ComicSimple>>{
          'alpha': <ComicSimple>[lowFavComic, highFavComic],
        };

        // Without resolvedFavoriteCountById: scores are equal and base order holds.
        final baseline = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{},
          nowUtc: now,
        );
        expect(baseline.length, 2);
        expect(baseline[0].comic.id, 101);
        expect(baseline[0].score, equals(baseline[1].score));

        // With resolvedFavoriteCountById: high-favorite work gets quality lift and leads.
        final favMap = const <int, int>{101: 15, 102: 1200};
        final rankedWithFav = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{},
          resolvedFavoriteCountById: favMap,
          nowUtc: now,
        );
        expect(rankedWithFav.length, 2);
        expect(rankedWithFav.first.comic.id, 102);
        final expectedHighFactor = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: 1200,
          listedDate: listed,
          nowUtc: now,
        );
        final expectedLowFactor = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: 15,
          listedDate: listed,
          nowUtc: now,
        );
        expect(expectedHighFactor, greaterThan(1.0));
        expect(expectedLowFactor, lessThan(1.0));
        expect(
          rankedWithFav.first.score,
          greaterThan(rankedWithFav.last.score),
        );

        // Verify fromRerankedPicks forwards resolvedFavoriteCountById too.
        final rerankedSession = WideDiscoverySession.fromRerankedPicks(
          profile: profile,
          previousPicks: baseline,
          excludedIds: const <int>{},
          hardExcludedIds: const <int>{},
          resolvedFavoriteCountById: favMap,
          nowUtc: now,
        );
        expect(rerankedSession.picks.length, 2);
        expect(rerankedSession.picks.first.comic.id, 102);
        expect(
          rerankedSession.picks.first.score,
          greaterThan(rerankedSession.picks.last.score),
        );
      },
    );

    testWidgets(
      '_rerankWideForNewProfile forwards observedTagMaxPages and resolvedFavoriteCountById and retains enriched metadata across consecutive reranks',
      (tester) async {
        _useTallSurface(tester);
        final controller = await _buildScreenController(
          tags: const <String>['alpha', 'beta'],
        );
        final sessionController = RecommendDiscoverySessionController(
          subscribeToLoginEvents: false,
        );
        addTearDown(sessionController.dispose);

        final tagCache = ComicTagCache(kv: _MemKv());
        const origin = 'https://rerank-retain.example';
        // Pre-seed cache with tags, pageCount, and favoriteCount for works 101 and 102.
        await tagCache.putMetadataBatch(origin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          101: (tags: <String>['alpha'], pageCount: 28, favoriteCount: 15),
          102: (tags: <String>['alpha'], pageCount: 32, favoriteCount: 1500),
        }, nowMs: now.millisecondsSinceEpoch);

        var pageLoaderCalls = 0;
        var detailLoaderCalls = 0;
        await tester.pumpWidget(
          _wrapScreen(
            RecommendDiscoveryScreen(
              controller: controller,
              sessionControllerForTest: sessionController,
              accountScopeForTest: () => 'test-scope',
              currentSiteOriginForTest: () => origin,
              tagCacheForTest: tagCache,
              autoFirstStageEnrichForTest: true,
              detailEnrichDelayForTest: Duration.zero,
              tagPageLoaderForTest: (tag, page) async {
                pageLoaderCalls++;
                return FetchComicResult(
                  comics: <ComicSimple>[
                    _comic(
                      101,
                      title: 'Low Fav Work',
                      listedDate: now.subtract(const Duration(days: 180)),
                    ),
                    _comic(
                      102,
                      title: 'High Fav Work',
                      listedDate: now.subtract(const Duration(days: 180)),
                    ),
                  ],
                  currentPage: page,
                  maxPage: tag == 'alpha' ? 9 : 5,
                );
              },
              comicTagLoaderForTest: (id) async {
                detailLoaderCalls++;
                return const <String>['alpha'];
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();

        final initialPageCalls = pageLoaderCalls;
        final initialDetailCalls = detailLoaderCalls;
        expect(initialPageCalls, greaterThan(0));
        expect(initialDetailCalls, 0); // Served from pre-seeded tagCache.

        // First preference update -> triggers stale banner -> tap rerank.
        await controller.applyImportedTags(
          orderedTags: const <String>['alpha', 'beta', 'gamma'],
          excludedTags: const <String>[],
        );
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryRerankStaleButtonKey), findsOneWidget);
        await tester.tap(find.byKey(wideDiscoveryRerankStaleButtonKey));
        await tester.pumpAndSettle();

        // Zero network calls during rerank.
        expect(pageLoaderCalls, initialPageCalls);
        expect(detailLoaderCalls, initialDetailCalls);

        final scopeKey = recommendAccountScopeId('test-scope');
        final stateAfterFirst = sessionController.existingStateForScope(
          scopeKey,
        )!;
        expect(stateAfterFirst.wideSession, isNotNull);
        expect(
          stateAfterFirst.wideSession!.observedTagMaxPages['alpha'],
          greaterThanOrEqualTo(4),
        );
        expect(stateAfterFirst.wideSession!.picks.first.comic.id, 102);
        expect(stateAfterFirst.wideEnrichResult, isNotNull);
        expect(
          stateAfterFirst.wideEnrichResult!.resolvedFavoriteCountById,
          equals(const <int, int>{101: 15, 102: 1500}),
        );
        expect(
          stateAfterFirst.wideEnrichResult!.resolvedPageCountById,
          equals(const <int, int>{101: 28, 102: 32}),
        );
        expect(
          stateAfterFirst.wideEnrichResult!.enrichedIds,
          containsAll(<int>[101, 102]),
        );

        // Second consecutive preference update -> triggers stale banner -> tap rerank again.
        await controller.applyImportedTags(
          orderedTags: const <String>['alpha', 'gamma'],
          excludedTags: const <String>[],
        );
        await tester.pumpAndSettle();
        expect(find.byKey(wideDiscoveryRerankStaleButtonKey), findsOneWidget);
        await tester.tap(find.byKey(wideDiscoveryRerankStaleButtonKey));
        await tester.pumpAndSettle();

        // Still zero network calls, and cached metadata + favorite ordering survive!
        expect(pageLoaderCalls, initialPageCalls);
        expect(detailLoaderCalls, initialDetailCalls);
        final stateAfterSecond = sessionController.existingStateForScope(
          scopeKey,
        )!;
        expect(
          stateAfterSecond.wideSession!.observedTagMaxPages['alpha'],
          greaterThanOrEqualTo(4),
        );
        expect(stateAfterSecond.wideSession!.picks.first.comic.id, 102);
        expect(
          stateAfterSecond.wideEnrichResult!.resolvedFavoriteCountById,
          equals(const <int, int>{101: 15, 102: 1500}),
        );
        expect(
          stateAfterSecond.wideEnrichResult!.resolvedTagsById[102],
          equals(const <String>['alpha']),
        );
      },
    );
  });

  group('Solution 2: Typed stop rollback and aligned 429 retry budget accounting', () {
    test(
      'WideDiscoveryPlan.next rolls back attempts and aborts batch on RecommendGovernorCircuitOpenException, allowing fetch after cooldown',
      () async {
        var fakeNow = DateTime.utc(2026, 12, 25, 0, 0, 0);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 10),
          now: () => fakeNow,
          sleep: (_) async {},
        );
        const origin = 'https://plan-circuit.example';
        final plan = WideDiscoveryPlan(const <String>[
          'alpha',
          'beta',
          'gamma',
        ]);

        var loaderCalls = 0;
        final outcomes1 = await plan.next(
          (tag, page) async {
            loaderCalls++;
            if (tag == 'alpha') {
              throw const site.SiteHttpException(
                'Too Many Requests',
                statusCode: 429,
              );
            }
            return FetchComicResult(
              comics: <ComicSimple>[_comic(100 + loaderCalls)],
              currentPage: page,
              maxPage: 3,
            );
          },
          isCurrent: () => true,
          governor: governor,
          siteOrigin: origin,
        );

        // 'alpha' dispatched and tripped circuit: governor threw
        // RecommendGovernorCircuitOpenException directly, rolling back 'alpha'
        // and aborting the batch immediately before 'beta' and 'gamma'.
        expect(loaderCalls, 1);
        expect(outcomes1.length, 1);
        expect(outcomes1.first.tag, 'alpha');
        expect(
          outcomes1.first.error,
          isA<RecommendGovernorCircuitOpenException>()
              .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
              .having((e) => e.cause, 'cause', isA<site.SiteHttpException>()),
        );
        expect(plan.failedCount, 0);

        // Advance past cooldown and fetch again: 'alpha', 'beta', and 'gamma'
        // must all be fresh unattempted tags (never burned or queued).
        fakeNow = fakeNow.add(const Duration(seconds: 15));
        final fetchedTags = <String>[];
        final outcomes2 = await plan.next(
          (tag, page) async {
            fetchedTags.add('$tag:$page');
            return FetchComicResult(
              comics: <ComicSimple>[_comic(200 + fetchedTags.length)],
              currentPage: page,
              maxPage: 1,
            );
          },
          isCurrent: () => true,
          governor: governor,
          siteOrigin: origin,
        );

        expect(outcomes2.every((o) => o.succeeded), isTrue);
        expect(fetchedTags, <String>['alpha:1', 'beta:1', 'gamma:1']);
      },
    );

    test(
      'WideDiscoverySession.runBudgetedScan keeps exact requestsUsed parity across circuit-open, 429, site-block, cancel, and budget stops',
      () async {
        final profile = _profile(
          scores: const <String, double>{
            'alpha': 1.0,
            'beta': 0.9,
            'gamma': 0.8,
            'delta': 0.7,
          },
        );

        // 1. Pre-tripped circuit breaker -> 0 dispatched requests, requestsUsed == 0.
        final trippedGov = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 60),
        );
        trippedGov.recordError(
          'https://tripped.example',
          const site.SiteHttpException('429', statusCode: 429),
        );
        final session1 = WideDiscoverySession(profile: profile);
        var dispatched1 = 0;
        final progress1 = await session1.runBudgetedScan(
          (tag, page) async {
            dispatched1++;
            return FetchComicResult(
              comics: <ComicSimple>[_comic(1)],
              currentPage: page,
              maxPage: 1,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 6,
          requestDelay: Duration.zero,
          governor: trippedGov,
          siteOrigin: 'https://tripped.example',
        );
        expect(dispatched1, 0);
        expect(progress1.requestsUsed, 0);
        expect(progress1.stopReason, WideDiscoveryScanStopReason.rateLimited);
        expect(session1.failedCount, 0);

        // 2. Mid-batch HTTP 429 on 2nd request -> dispatched == 2, requestsUsed == 2,
        //    remaining tags in batch are NOT burned.
        final session2 = WideDiscoverySession(profile: profile);
        var dispatched2 = 0;
        final progress2 = await session2.runBudgetedScan(
          (tag, page) async {
            dispatched2++;
            if (dispatched2 == 2) {
              throw const site.SiteHttpException('429', statusCode: 429);
            }
            return FetchComicResult(
              comics: <ComicSimple>[_comic(10 + dispatched2)],
              currentPage: page,
              maxPage: 2,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 6,
          requestDelay: Duration.zero,
        );
        expect(dispatched2, 2);
        expect(progress2.requestsUsed, 2);
        expect(progress2.stopReason, WideDiscoveryScanStopReason.rateLimited);
        expect(session2.failedCount, 0);

        // 3. Mid-batch site challenge -> dispatched == 2, requestsUsed == 2.
        final session3 = WideDiscoverySession(profile: profile);
        var dispatched3 = 0;
        final progress3 = await session3.runBudgetedScan(
          (tag, page) async {
            dispatched3++;
            if (dispatched3 == 2) {
              throw const site.SiteChallengeException('challenge');
            }
            return FetchComicResult(
              comics: <ComicSimple>[_comic(20 + dispatched3)],
              currentPage: page,
              maxPage: 2,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 6,
          requestDelay: Duration.zero,
        );
        expect(dispatched3, 2);
        expect(progress3.requestsUsed, 2);
        expect(progress3.stopReason, WideDiscoveryScanStopReason.siteBlocked);

        // 4. Mid-batch cancellation -> dispatched == 1, requestsUsed == 1.
        final session4 = WideDiscoverySession(profile: profile);
        var dispatched4 = 0;
        var current4 = true;
        final progress4 = await session4.runBudgetedScan(
          (tag, page) async {
            dispatched4++;
            current4 = false;
            return FetchComicResult(
              comics: <ComicSimple>[_comic(30 + dispatched4)],
              currentPage: page,
              maxPage: 2,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => current4,
          maxRequests: 6,
          requestDelay: Duration.zero,
        );
        expect(dispatched4, 1);
        expect(progress4.requestsUsed, 1);
        expect(progress4.stopReason, WideDiscoveryScanStopReason.cancelled);

        // 5. tapBudget exhaustion -> dispatched == 2, requestsUsed == 2.
        final session5 = WideDiscoverySession(profile: profile);
        final tapBudget5 = RecommendTapBudget(limit: 2);
        var dispatched5 = 0;
        final progress5 = await session5.runBudgetedScan(
          (tag, page) async {
            dispatched5++;
            return FetchComicResult(
              comics: <ComicSimple>[_comic(40 + dispatched5)],
              currentPage: page,
              maxPage: 2,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 6,
          requestDelay: Duration.zero,
          tapBudget: tapBudget5,
        );
        expect(dispatched5, 2);
        expect(progress5.requestsUsed, 2);
        expect(tapBudget5.used, 2);
        expect(
          progress5.stopReason,
          WideDiscoveryScanStopReason.budgetExhausted,
        );
      },
    );

    test(
      'enrichAndRerankDiscoveryPicks stops immediately without sleeping when tapBudget is exhausted on 429, rolls back fetchAttempted on non-dispatched circuit open, and aligns fetchAttempted with tapBudget.used on 429 retries',
      () async {
        final profile = _profile(scores: const <String, double>{'alpha': 1.0});
        final picks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(301, listedDate: now),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(302, listedDate: now),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];

        // Case A: tapBudget exhausted after 1st 429 -> must NOT sleep.
        final budget1 = RecommendTapBudget.manual(limit: 1);
        final gov1 = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 20),
        );
        var waitingPhases = 0;
        final sw = Stopwatch()..start();
        final resA = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: picks,
          siteOrigin: 'https://exhaust-429.example',
          tagLoader: (_) async {
            throw const site.SiteHttpException(
              '429',
              statusCode: 429,
              retryAfter: Duration(seconds: 10),
            );
          },
          isCurrent: () => true,
          maxUncachedRequests: 2,
          enrichAllCandidates: true,
          retryOnRateLimit: true,
          maxRateLimitRetries: 3,
          maxRateLimitBackoff: const Duration(seconds: 30),
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          governor: gov1,
          tapBudget: budget1,
          onProgress: (p) {
            if (p.phase == DetailEnrichPhase.waitingRateLimit) {
              waitingPhases++;
            }
          },
        );
        sw.stop();
        expect(sw.elapsedMilliseconds, lessThan(500));
        expect(waitingPhases, 0);
        expect(budget1.used, 1);
        expect(resA.fetchAttempted, 1);
        expect(resA.stopReason, DetailEnrichStopReason.budgetExhausted);

        // Case B: Non-dispatched circuit open -> fetchAttempted rolled back to 0.
        final govOpen = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 60),
        );
        govOpen.recordError(
          'https://already-open.example',
          const site.SiteHttpException('429', statusCode: 429),
        );
        final budgetOpen = RecommendTapBudget.manual(limit: 5);
        final resB = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: picks,
          siteOrigin: 'https://already-open.example',
          tagLoader: (_) async => const <String>['alpha'],
          isCurrent: () => true,
          maxUncachedRequests: 2,
          retryOnRateLimit: false,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          governor: govOpen,
          tapBudget: budgetOpen,
        );
        expect(budgetOpen.used, 0);
        expect(resB.fetchAttempted, 0);
        expect(resB.failedCount, 0);
        expect(resB.stopReason, DetailEnrichStopReason.rateLimited);

        // Case C: Dispatched 429 retry that succeeds -> wireCalls & tapBudget.used
        // count both wire attempts (2), while fetchAttempted counts target attempts (1).
        final govRetry = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(milliseconds: 120),
        );
        final budgetRetry = RecommendTapBudget.manual(limit: 5);
        var wireCalls = 0;
        final resC = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: <DiscoveryPick>[picks.first],
          siteOrigin: 'https://retry-ok.example',
          tagLoader: (_) async {
            wireCalls++;
            if (wireCalls == 1) {
              throw const site.SiteHttpException(
                '429',
                statusCode: 429,
                retryAfter: Duration(milliseconds: 120),
              );
            }
            return const <String>['alpha'];
          },
          isCurrent: () => true,
          maxUncachedRequests: 5,
          retryOnRateLimit: true,
          maxRateLimitRetries: 2,
          maxRateLimitBackoff: const Duration(milliseconds: 300),
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          governor: govRetry,
          tapBudget: budgetRetry,
        );
        expect(wireCalls, 2);
        expect(budgetRetry.used, 2);
        expect(resC.fetchAttempted, 1);
        expect(resC.fetchedCount, 1);
        expect(resC.failedCount, 0);
        expect(resC.stopReason, DetailEnrichStopReason.completed);
      },
    );

    test(
      'enrichAndRerankDiscoveryPicks honors 5s initial backoff over 60s governor cooldown when Retry-After is absent and aborts when Retry-After exceeds 60s',
      () async {
        final profile = _profile(scores: const <String, double>{'alpha': 1.0});
        final picks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(401, listedDate: now),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];

        // Case 1: Absent Retry-After with default 60s governor cooldown ->
        // rateLimitCooldownOverride caps cooldown to 5s initial backoff.
        final gov60 = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: defaultRecommendGovernorCircuitCooldown,
        );
        const origin5s = 'https://enrich-5s-backoff.example';
        var current = true;
        int? firstCountdownSeconds;
        final res5s = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: picks,
          siteOrigin: origin5s,
          tagLoader: (_) async {
            throw const site.SiteHttpException(
              'Too Many Requests',
              statusCode: 429,
            );
          },
          isCurrent: () => current,
          maxUncachedRequests: 2,
          enrichAllCandidates: true,
          retryOnRateLimit: true,
          maxRateLimitRetries: 3,
          maxRateLimitBackoff: maxFullEnrichRetryBackoff,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          governor: gov60,
          onProgress: (p) {
            if (p.phase == DetailEnrichPhase.waitingRateLimit &&
                firstCountdownSeconds == null) {
              firstCountdownSeconds = p.retryCountdownSeconds;
              current = false;
            }
          },
        );
        expect(firstCountdownSeconds, 5);
        expect(
          gov60.remainingCooldown(origin5s),
          lessThanOrEqualTo(const Duration(seconds: 5)),
        );
        expect(res5s.stopReason, DetailEnrichStopReason.cancelled);
        expect(res5s.fetchAttempted, 1);

        // Case 2: Retry-After > maxFullEnrichRetryBackoff (60s) -> aborts
        // immediately without sleeping.
        final govLong = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: defaultRecommendGovernorCircuitCooldown,
        );
        var waitingPhases = 0;
        final sw = Stopwatch()..start();
        final resLong = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: picks,
          siteOrigin: 'https://enrich-90s-abort.example',
          tagLoader: (_) async {
            throw const site.SiteHttpException(
              'Too Many Requests',
              statusCode: 429,
              retryAfter: Duration(seconds: 90),
            );
          },
          isCurrent: () => true,
          maxUncachedRequests: 2,
          enrichAllCandidates: true,
          retryOnRateLimit: true,
          maxRateLimitRetries: 3,
          maxRateLimitBackoff: maxFullEnrichRetryBackoff,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          governor: govLong,
          onProgress: (p) {
            if (p.phase == DetailEnrichPhase.waitingRateLimit) {
              waitingPhases++;
            }
          },
        );
        sw.stop();
        expect(sw.elapsedMilliseconds, lessThan(500));
        expect(waitingPhases, 0);
        expect(resLong.stopReason, DetailEnrichStopReason.rateLimited);
        expect(resLong.fetchAttempted, 1);
        expect(resLong.failedCount, 1);
      },
    );

    test(
      'enrichAndRerankDiscoveryPicks keeps fetchAttempted == failedCount and returns allFailed after 429 retry fails terminally with or without governor',
      () async {
        final profile = _profile(scores: const <String, double>{'alpha': 1.0});
        final picks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(501, listedDate: now),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];

        // Case 1: With governor (on RecommendGovernorCircuitOpenException retry path).
        final gov = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(milliseconds: 80),
        );
        var govCalls = 0;
        final resGov = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: picks,
          siteOrigin: 'https://enrich-allfailed-gov.example',
          tagLoader: (_) async {
            govCalls++;
            if (govCalls == 1) {
              throw const site.SiteHttpException(
                'Too Many Requests',
                statusCode: 429,
                retryAfter: Duration(milliseconds: 80),
              );
            }
            throw const site.SiteHttpException(
              'Internal Error',
              statusCode: 500,
            );
          },
          isCurrent: () => true,
          maxUncachedRequests: 2,
          retryOnRateLimit: true,
          maxRateLimitRetries: 2,
          maxRateLimitBackoff: const Duration(milliseconds: 120),
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          governor: gov,
        );
        expect(govCalls, 2);
        expect(resGov.fetchAttempted, 1);
        expect(resGov.failedCount, 1);
        expect(resGov.stopReason, DetailEnrichStopReason.allFailed);

        // Case 2: Without governor (fallback catch retry path).
        var noGovCalls = 0;
        final resNoGov = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: picks,
          siteOrigin: 'https://enrich-allfailed-nogov.example',
          tagLoader: (_) async {
            noGovCalls++;
            if (noGovCalls == 1) {
              throw const site.SiteHttpException(
                'Too Many Requests',
                statusCode: 429,
                retryAfter: Duration(milliseconds: 80),
              );
            }
            throw const site.SiteHttpException(
              'Internal Error',
              statusCode: 500,
            );
          },
          isCurrent: () => true,
          maxUncachedRequests: 2,
          retryOnRateLimit: true,
          maxRateLimitRetries: 2,
          maxRateLimitBackoff: const Duration(milliseconds: 120),
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
        );
        expect(noGovCalls, 2);
        expect(resNoGov.fetchAttempted, 1);
        expect(resNoGov.failedCount, 1);
        expect(resNoGov.stopReason, DetailEnrichStopReason.allFailed);
      },
    );
  });

  group('Solution 3: Unify enrichment budgets and guard prior exposure', () {
    test(
      'selectEnrichTargets interleaves older candidates even when uncachedTargets.length <= budget',
      () {
        final targets = <DiscoveryPick>[
          for (var i = 1; i <= 6; i++)
            DiscoveryPick(
              comic: _comic(i, listedDate: now.subtract(Duration(days: i))),
              matchedTags: const <String>['alpha'],
              score: 1.0,
            ),
          for (var i = 7; i <= 10; i++)
            DiscoveryPick(
              comic: _comic(
                i,
                listedDate: now.subtract(Duration(days: 300 + i)),
              ),
              matchedTags: const <String>['alpha'],
              score: 0.9,
            ),
        ];

        final selected = selectEnrichTargets(
          uncachedTargets: targets,
          budget: 16,
          nowUtc: now,
        );

        expect(selected.length, 10);
        // Older candidates (ids 7..10) must be interleaved into the prefix, not all at the end.
        final first6Ids = selected.take(6).map((p) => p.comic.id).toList();
        expect(
          first6Ids.where((id) => id >= 7).length,
          greaterThanOrEqualTo(2),
        );
      },
    );

    test(
      'bounded full analysis clamps effectiveTargetBudget/displayBudget/totalTargets and allocates >=35% older candidates',
      () async {
        final profile = _profile(scores: const <String, double>{'alpha': 1.0});
        final coarse = <DiscoveryPick>[
          for (var i = 1; i <= 40; i++)
            DiscoveryPick(
              comic: _comic(
                i,
                listedDate: now.subtract(Duration(days: i % 10)),
              ),
              matchedTags: const <String>['alpha'],
              score: 1.0,
            ),
          for (var i = 41; i <= 60; i++)
            DiscoveryPick(
              comic: _comic(
                i,
                listedDate: now.subtract(Duration(days: 300 + i)),
              ),
              matchedTags: const <String>['alpha'],
              score: 0.8,
            ),
        ];

        final tapBudget = RecommendTapBudget.manual(
          limit: defaultManualFullRerankTapBudget,
        );
        // Pre-consume 4 tokens to verify remaining clamping (24 - 4 = 20).
        for (var i = 0; i < 4; i++) {
          tapBudget.tryConsume();
        }
        final fetchedIds = <int>[];
        final res = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://bounded-full.example',
          tagLoader: (id) async {
            fetchedIds.add(id);
            return const <String>['alpha'];
          },
          isCurrent: () => true,
          maxUncachedRequests: defaultManualFullRerankTapBudget,
          maxBudget: defaultManualFullRerankTapBudget,
          enrichAllCandidates: true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tapBudget: tapBudget,
          nowMs: now.millisecondsSinceEpoch,
        );

        expect(fetchedIds.length, 20);
        expect(res.budget, 20);
        expect(res.totalTargets, 20);
        expect(res.stopReason, DetailEnrichStopReason.budgetExhausted);
        final olderFetched = fetchedIds.where((id) => id >= 41).length;
        expect(olderFetched, greaterThanOrEqualTo((20 * 0.35).floor()));
      },
    );

    test(
      'RecommendDiscoverySessionController clamps initialTargetCount to bounded tap budget instead of full coarsePicks length',
      () async {
        final profile = _profile(scores: const <String, double>{'alpha': 1.0});
        final coarse = <DiscoveryPick>[
          for (var i = 1; i <= 60; i++)
            DiscoveryPick(
              comic: _comic(i, listedDate: now),
              matchedTags: const <String>['alpha'],
              score: 1.0,
            ),
        ];
        final controller = RecommendDiscoverySessionController(
          subscribeToLoginEvents: false,
        );
        addTearDown(controller.dispose);

        final firstCallGate = Completer<void>();
        final tapBudget = RecommendTapBudget.manual(
          limit: defaultManualFullRerankTapBudget,
        );

        final runFuture = controller.runWideDetailEnrichment(
          scopeKey: 'clamp-scope',
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://clamp.example',
          tagLoader: (id) async {
            if (!firstCallGate.isCompleted) {
              await firstCallGate.future;
            }
            return const <String>['alpha'];
          },
          metadataLoader: null,
          cache: ComicTagCache(kv: _MemKv()),
          isContextStillValid: () => true,
          isScrolledAway: () => false,
          effectiveBudget: defaultManualFullRerankTapBudget,
          effectiveMaxBudget: defaultManualFullRerankTapBudget,
          enrichAllCandidates: true,
          retryOnRateLimit: false,
          maxRateLimitRetries: 0,
          maxRateLimitBackoff: Duration.zero,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tapBudget: tapBudget,
          tagMaxPages: null,
          priorSeenIds: const <int>{},
          priorPicks: const <DiscoveryPick>[],
          watchedArtists: const [],
          discoverExclusions: BridgedDiscoverExclusions.empty,
          discoverMetadataLookup: (_) => null,
        );

        // Before first fetch completes, initialTargetCount must already be clamped to 24 (not 60).
        final state = controller.existingStateForScope('clamp-scope')!;
        expect(state.wideEnrichTargetCount, defaultManualFullRerankTapBudget);
        expect(
          state.wideDisplayedEnrichResult!.totalTargets,
          defaultManualFullRerankTapBudget,
        );
        expect(
          state.wideDisplayedEnrichResult!.budget,
          defaultManualFullRerankTapBudget,
        );

        firstCallGate.complete();
        await runFuture;
      },
    );

    test(
      'repeat full-feed rerank with overlapping priorPicks has zero duplicate tag-exposure penalty while disjoint cross-batch priorPicks still diversifies',
      () async {
        final profile = _profile(
          scores: const <String, double>{'alpha': 1.0, 'beta': 0.95},
        );
        final feed = <DiscoveryPick>[
          for (var i = 1; i <= 4; i++)
            DiscoveryPick(
              comic: _comic(i, listedDate: now),
              matchedTags: const <String>['alpha'],
              score: 1.0,
            ),
          DiscoveryPick(
            comic: _comic(5, listedDate: now),
            matchedTags: const <String>['beta'],
            score: 0.95,
          ),
        ];

        // Repeat full-feed rerank: passing the same picks as priorPicks must NOT
        // double-count 'alpha' exposure and demote it behind 'beta'.
        final repeatRes = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: feed,
          siteOrigin: 'https://repeat-prior.example',
          tagLoader: (_) async => const <String>[],
          isCurrent: () => true,
          maxUncachedRequests: 0,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          filterLowScore: false,
          priorPicks: feed,
          nowMs: now.millisecondsSinceEpoch,
        );
        expect(repeatRes.picks.first.comic.id, 1);

        // Disjoint cross-batch priorPicks: IDs 901..904 are NOT in batch2, so
        // 'alpha' exposure IS seeded and 'beta' leads batch2.
        final disjointPrior = <DiscoveryPick>[
          for (var i = 901; i <= 904; i++)
            DiscoveryPick(
              comic: _comic(i, listedDate: now),
              matchedTags: const <String>['alpha'],
              score: 1.0,
            ),
        ];
        final batch2 = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(101, listedDate: now),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(102, listedDate: now),
            matchedTags: const <String>['beta'],
            score: 0.95,
          ),
        ];
        final crossBatchRes = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: batch2,
          siteOrigin: 'https://repeat-prior.example',
          tagLoader: (_) async => const <String>[],
          isCurrent: () => true,
          maxUncachedRequests: 0,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          filterLowScore: false,
          priorPicks: disjointPrior,
          nowMs: now.millisecondsSinceEpoch,
        );
        expect(crossBatchRes.picks.first.comic.id, 102);
      },
    );

    testWidgets(
      'manual targeted rerank uses a strictly lower bounded tap budget than manual full analysis on RecommendDiscoveryScreen',
      (tester) async {
        expect(
          defaultAutoFirstStageEnrichBudget,
          lessThan(defaultManualTargetedRerankTapBudget),
        );
        expect(
          defaultManualTargetedRerankTapBudget,
          lessThan(defaultManualFullRerankTapBudget),
        );

        _useTallSurface(tester);
        final controller = await _buildScreenController(
          tags: const <String>['alpha', 'beta', 'gamma'],
        );

        final targetedFetched = <int>[];
        await tester.pumpWidget(
          _wrapScreen(
            RecommendDiscoveryScreen(
              controller: controller,
              currentSiteOriginForTest: () => 'https://mono-targeted.example',
              tagCacheForTest: ComicTagCache(kv: _MemKv()),
              autoFirstStageEnrichForTest: false,
              detailEnrichDelayForTest: Duration.zero,
              tagPageLoaderForTest: (tag, page) async => FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 1; i <= 18; i++)
                    _comic(tag.codeUnitAt(0) * 100 + page * 20 + i),
                ],
                currentPage: page,
                maxPage: 2,
              ),
              comicTagLoaderForTest: (id) async {
                targetedFetched.add(id);
                return const <String>['alpha'];
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();
        // Load a second batch so > 24 uncached picks are available.
        await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
        await tester.pumpAndSettle();

        // Trigger manual targeted rerank.
        await tester.tap(find.byKey(wideDiscoveryMoreActionsButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoveryEnrichButtonKey));
        await tester.pumpAndSettle();

        expect(targetedFetched.length, defaultManualTargetedRerankTapBudget);

        // Fresh screen with uncached picks for manual full analysis.
        final fullFetched = <int>[];
        await tester.pumpWidget(
          _wrapScreen(
            RecommendDiscoveryScreen(
              key: const ValueKey<String>('full-analysis-screen'),
              controller: controller,
              currentSiteOriginForTest: () => 'https://mono-full.example',
              tagCacheForTest: ComicTagCache(kv: _MemKv()),
              autoFirstStageEnrichForTest: false,
              detailEnrichDelayForTest: Duration.zero,
              tagPageLoaderForTest: (tag, page) async => FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 1; i <= 18; i++)
                    _comic(tag.codeUnitAt(0) * 100 + page * 20 + i),
                ],
                currentPage: page,
                maxPage: 2,
              ),
              comicTagLoaderForTest: (id) async {
                fullFetched.add(id);
                return const <String>['alpha'];
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
        await tester.pumpAndSettle();

        // Trigger manual full analysis.
        await tester.tap(find.byKey(wideDiscoveryMoreActionsButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoveryEnrichAllButtonKey));
        await tester.pumpAndSettle();

        expect(fullFetched.length, defaultManualFullRerankTapBudget);
        expect(targetedFetched.length, lessThan(fullFetched.length));
      },
    );

    test(
      'Stage-2 _diversifyTier keeps identical ordering for non-creator works whether or not a watched artist is boosted, and rerank refreshes matchedCreators',
      () async {
        final entries =
            <
              ({
                DiscoveryPick pick,
                String primaryKey,
                Set<String> positiveKeys,
                int positiveMatchCount,
                int negativeMatchCount,
                int coarseIndex,
                bool isEnriched,
                bool isOlderTier,
              })
            >[
              (
                pick: DiscoveryPick(
                  comic: _comic(1, title: '[Studio (StarAuthor)] Watched Pick'),
                  matchedTags: const <String>['alpha'],
                  score: 0.40,
                ),
                primaryKey: 'alpha',
                positiveKeys: const <String>{'alpha'},
                positiveMatchCount: 1,
                negativeMatchCount: 0,
                coarseIndex: 2,
                isEnriched: true,
                isOlderTier: false,
              ),
              (
                pick: DiscoveryPick(
                  comic: _comic(2, title: 'Unrelated Strong'),
                  matchedTags: const <String>['beta', 'gamma'],
                  score: 0.60,
                ),
                primaryKey: 'beta',
                positiveKeys: const <String>{'beta', 'gamma'},
                positiveMatchCount: 2,
                negativeMatchCount: 0,
                coarseIndex: 0,
                isEnriched: true,
                isOlderTier: false,
              ),
              (
                pick: DiscoveryPick(
                  comic: _comic(3, title: 'Unrelated Unenriched'),
                  matchedTags: const <String>['delta'],
                  score: 0.30,
                ),
                primaryKey: 'delta',
                positiveKeys: const <String>{'delta'},
                positiveMatchCount: 1,
                negativeMatchCount: 0,
                coarseIndex: 1,
                isEnriched: false,
                isOlderTier: false,
              ),
            ];

        final unboosted = diversifyTierForTest(entries);
        final boosted = diversifyTierForTest(
          entries,
          creatorBoostById: const <int, double>{1: creatorWatchMarkerBoost},
        );

        // With +0.35 boost, work 1 (0.40 + 0.35 = 0.75) leads, while relative
        // order of non-creator works 2 (0.60) and 3 (0.30) is untouched.
        expect(unboosted.map((p) => p.comic.id), equals(<int>[2, 1, 3]));
        expect(boosted.map((p) => p.comic.id), equals(<int>[1, 2, 3]));
        expect(
          boosted.where((p) => p.comic.id != 1).map((p) => p.comic.id).toList(),
          equals(
            unboosted
                .where((p) => p.comic.id != 1)
                .map((p) => p.comic.id)
                .toList(),
          ),
        );
      },
    );
  });
}
