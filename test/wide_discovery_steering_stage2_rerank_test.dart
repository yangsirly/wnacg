import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/discover/creator_watch.dart' show WatchedArtist;
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discover_exclusion_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_session_controller.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_plan.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

ComicSimple _comic(
  int id, {
  String title = '',
  int pageCount = 24,
  String? listedDate,
}) {
  return ComicSimple(
    id: id,
    cover: 'https://img.example/$id.jpg',
    title: title.isEmpty ? 'Work #$id' : title,
    favouriteId: 0,
    listedDate: listedDate == null ? null : DateTime.parse(listedDate),
    pageCount: pageCount,
  );
}

TagPreferenceProfile _profileWithScores(
  Map<String, double> scores, {
  TagCanonicalizer canonicalizer = defaultCanonicalizeTag,
}) {
  final engine = TagRecommendationEngine(canonicalizer: canonicalizer);
  return engine.buildProfile(
    importedTagWeights: scores,
    orderedTags: scores.keys.toList(growable: false),
    referenceTime: DateTime.utc(2026, 6, 1),
  );
}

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

RecommendLocalWork _makeLocalWork({
  required int id,
  required String title,
  required List<String> tags,
}) {
  final history = ShelfHistoryRecord(
    comicId: id,
    title: title,
    cover: '',
    lastPage: 10,
    viewedAt: 1700000000000,
  );
  final marker = ShelfMarker(tags: tags, updatedAt: 1000);
  final cls = classifyShelfSignals(history: history, download: null);
  final shelfItem = ShelfItem(
    comicId: id,
    title: title,
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: null,
    marker: marker,
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
  return RecommendLocalWork(workId: id, shelfItem: shelfItem, tags: tags);
}

void main() {
  group('Solution 1: Session steering in planner, probe gate, and thirdWindow', () {
    test(
      'WideDiscoveryPlan skips muted tags in cold, regular, retry, and loadOlderStratum and resumes cleanly when unmuted',
      () async {
        final plan = WideDiscoveryPlan(
          const <String>['alpha', 'beta', 'gamma'],
          seed: 7,
          sessionConfig: WideDiscoverySessionConfig(
            mutedTagKeys: const <String>{'alpha'},
          ),
        );

        final requested = <(String, int)>[];
        Future<FetchComicResult> loader(String tag, int page) async {
          requested.add((tag, page));
          if (tag == 'beta' && page == 1 && requested.length == 1) {
            throw StateError('transient failure');
          }
          return FetchComicResult(
            comics: <ComicSimple>[_comic(page * 100 + tag.hashCode.abs() % 50)],
            currentPage: page,
            maxPage: 6,
          );
        }

        // Cold batch skips muted 'alpha' and fetches 'beta' (fails) + 'gamma'.
        final cold = await plan.next(loader, isCurrent: () => true);
        expect(cold.every((o) => o.tag != 'alpha'), isTrue);
        expect(requested.any((r) => r.$1 == 'alpha'), isFalse);
        expect(plan.failedCount, 1);

        // Muting 'beta' hides its pending retry from failedCount and retryOnly.
        plan.updateSessionConfig(
          WideDiscoverySessionConfig(
            mutedTagKeys: const <String>{'alpha', 'beta'},
          ),
        );
        expect(plan.failedCount, 0);
        final retryWhileMuted = await plan.next(
          loader,
          isCurrent: () => true,
          retryOnly: true,
        );
        expect(retryWhileMuted, isEmpty);

        // Muting all tags yields canLoadMore == false and empty outcomes.
        plan.updateSessionConfig(
          WideDiscoverySessionConfig(
            mutedTagKeys: const <String>{'alpha', 'beta', 'gamma'},
          ),
        );
        expect(plan.canLoadMore, isFalse);
        expect(plan.failedCount, 0);
        expect(await plan.next(loader, isCurrent: () => true), isEmpty);
        expect(
          await plan.loadOlderStratum(loader, isCurrent: () => true),
          isNull,
        );

        // Unmuting 'beta' restores its pending retry without losing state.
        plan.updateSessionConfig(
          WideDiscoverySessionConfig(
            mutedTagKeys: const <String>{'alpha', 'gamma'},
          ),
        );
        expect(plan.canLoadMore, isTrue);
        expect(plan.failedCount, 1);
        final retried = await plan.next(
          loader,
          isCurrent: () => true,
          retryOnly: true,
        );
        expect(retried, hasLength(1));
        expect(retried.single.tag, 'beta');
        expect(retried.single.page, 1);
        expect(retried.single.error, isNull);
        expect(retried.single.result, isNotNull);

        // loadOlderStratum skips muted tags and probes unmuted 'beta'.
        final older = await plan.loadOlderStratum(
          loader,
          isCurrent: () => true,
        );
        expect(older, isNotNull);
        expect(older!.tag, 'beta');
        expect(older.page, greaterThan(1));

        // Unmuting 'alpha' lets regular batch fetch page 1 of 'alpha'.
        plan.updateSessionConfig(WideDiscoverySessionConfig.defaults);
        requested.clear();
        await plan.next(loader, isCurrent: () => true, maxRequests: 1);
        expect(requested.single.$1, 'alpha');
        expect(requested.single.$2, 1);
      },
    );

    test(
      'WideDiscoveryPlan prioritizes boosted tags ahead of normal tags in cold, regular, deeper, and loadOlderStratum batches',
      () async {
        final plan = WideDiscoveryPlan(
          const <String>['alpha', 'beta', 'gamma', 'delta'],
          seed: 11,
          sessionConfig: WideDiscoverySessionConfig(
            boostedTagKeys: const <String>{'delta'},
          ),
        );

        final requested = <(String, int)>[];
        Future<FetchComicResult> loader(String tag, int page) async {
          requested.add((tag, page));
          return FetchComicResult(
            comics: <ComicSimple>[_comic(page * 10 + requested.length)],
            currentPage: page,
            maxPage: 8,
          );
        }

        // Cold batch fetches boosted 'delta' first.
        await plan.next(loader, isCurrent: () => true, maxRequests: 2);
        expect(requested.first.$1, 'delta');
        expect(requested.first.$2, 1);
        expect(requested[1].$1, 'alpha');

        // Boost 'gamma' (unqueried) -> regular batch fetches 'gamma' page 1
        // and deeper page of 'gamma' / boosted before normal tags.
        plan.updateSessionConfig(
          WideDiscoverySessionConfig(
            boostedTagKeys: const <String>{'gamma', 'delta'},
          ),
        );
        requested.clear();
        await plan.next(loader, isCurrent: () => true, maxRequests: 2);
        expect(requested[0], ('gamma', 1));
        expect(requested[1].$1, anyOf('delta', 'gamma'));
        expect(requested[1].$2, greaterThan(1));

        // loadOlderStratum picks boosted tag ahead of normal 'alpha'.
        plan.updateSessionConfig(
          WideDiscoverySessionConfig(boostedTagKeys: const <String>{'delta'}),
        );
        requested.clear();
        final older = await plan.loadOlderStratum(
          loader,
          isCurrent: () => true,
        );
        expect(older, isNotNull);
        expect(older!.tag, 'delta');
      },
    );

    test(
      'WideDiscoverySession hasOlderStratumCandidateForTest ignores muted older works (triggering loadOlderStratum) and boosts boosted older works',
      () async {
        final profile = _profileWithScores(const <String, double>{
          'alpha': 10.0,
          'beta': 5.0,
          'gamma': 3.5,
        });
        final session = WideDiscoverySession(profile: profile, seed: 3);

        final requested = <(String, int)>[];
        await session.load(
          (tag, page) async {
            requested.add((tag, page));
            if (tag == 'alpha' && page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 1; i <= 18; i++)
                    _comic(100 + i, listedDate: '2026-05-25'),
                  // Two older works in the buffer (not yet revealed) on 'alpha'.
                  _comic(201, listedDate: '2025-01-10'),
                  _comic(202, listedDate: '2025-01-11'),
                ],
                currentPage: 1,
                maxPage: 6,
              );
            }
            if (tag == 'beta' && page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[_comic(301, listedDate: '2026-05-26')],
                currentPage: 1,
                maxPage: 6,
              );
            }
            if (tag == 'gamma' && page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[
                  // Older works on low-weight 'gamma' (3.5 vs 10.0 floor).
                  _comic(401, listedDate: '2025-02-01'),
                  _comic(402, listedDate: '2025-02-02'),
                ],
                currentPage: 1,
                maxPage: 6,
              );
            }
            return FetchComicResult(
              comics: <ComicSimple>[
                _comic(900 + page, listedDate: '2024-06-01'),
              ],
              currentPage: page,
              maxPage: 6,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
        );

        // Before muting 'alpha', the 2 buffered older works on 'alpha' qualify.
        expect(session.hasOlderStratumCandidateForTest(), isTrue);

        // Mute 'alpha' -> the buffered older 'alpha' works must not count.
        session.applySessionConfig(
          WideDiscoverySessionConfig(mutedTagKeys: const <String>{'alpha'}),
        );
        // Only 'gamma' older works (score 3.5) remain; anchor is 'beta' (5.0).
        // Let's also test with both 'alpha' and 'gamma' muted -> strictly false.
        session.applySessionConfig(
          WideDiscoverySessionConfig(
            mutedTagKeys: const <String>{'alpha', 'gamma'},
          ),
        );
        expect(session.hasOlderStratumCandidateForTest(), isFalse);

        // Calling load(ensureOlderStratum: true) now triggers loadOlderStratum
        // on unmuted 'beta', never requesting muted 'alpha' or 'gamma'.
        requested.clear();
        await session.load(
          (tag, page) async {
            requested.add((tag, page));
            return FetchComicResult(
              comics: <ComicSimple>[
                _comic(1000 + requested.length, listedDate: '2026-05-28'),
              ],
              currentPage: page,
              maxPage: 6,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          olderStratumDelay: Duration.zero,
        );
        expect(requested.every((r) => r.$1 == 'beta'), isTrue);
        expect(requested.any((r) => r.$2 > 1), isTrue);

        // Verify boosted older works cross relevance floor in _hasOlderStratumCandidate.
        final now = DateTime.now().toUtc();
        final recentIso = now
            .subtract(const Duration(days: 5))
            .toIso8601String()
            .substring(0, 10);
        final olderIso = now
            .subtract(const Duration(days: 400))
            .toIso8601String()
            .substring(0, 10);
        final boostProfile = TagPreferenceProfile(
          tagAffinities: const <String, TagAffinity>{
            'top': TagAffinity(
              canonicalTag: 'top',
              displayTag: 'top',
              score: 2.0,
              explicitContribution: 2.0,
              folderContribution: 0.0,
              importedContribution: 0.0,
              implicitContribution: 0.0,
            ),
            'mid': TagAffinity(
              canonicalTag: 'mid',
              displayTag: 'mid',
              score: 1.9,
              explicitContribution: 1.9,
              folderContribution: 0.0,
              importedContribution: 0.0,
              implicitContribution: 0.0,
            ),
            'niche': TagAffinity(
              canonicalTag: 'niche',
              displayTag: 'niche',
              score: 0.8,
              explicitContribution: 0.8,
              folderContribution: 0.0,
              importedContribution: 0.0,
              implicitContribution: 0.0,
            ),
          },
          orderedTags: const <String>['top', 'mid', 'niche'],
          excludedTags: const <String>{},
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
          referenceTime: now,
        );
        final boostSession = WideDiscoverySession(
          profile: boostProfile,
          seed: 5,
        );
        await boostSession.load(
          (tag, page) async {
            if (tag == 'top' && page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 1; i <= 15; i++)
                    _comic(2000 + i, listedDate: recentIso),
                ],
                currentPage: 1,
                maxPage: 1,
              );
            }
            if (tag == 'mid' && page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 1; i <= 15; i++)
                    _comic(2050 + i, listedDate: recentIso),
                ],
                currentPage: 1,
                maxPage: 1,
              );
            }
            if (tag == 'niche' && page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 1; i <= 15; i++)
                    _comic(2100 + i, listedDate: olderIso),
                ],
                currentPage: 1,
                maxPage: 1,
              );
            }
            return FetchComicResult(
              comics: const <ComicSimple>[],
              currentPage: page,
              maxPage: 1,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
        );
        // Without boost, niche (0.4) is below older relevance floor of top (1.0 * 0.5 = 0.5).
        expect(boostSession.hasOlderStratumCandidateForTest(), isFalse);
        // With boost on 'niche' (0.4 * 1.35 = 0.54 >= 0.5), older works now qualify!
        boostSession.applySessionConfig(
          WideDiscoverySessionConfig(boostedTagKeys: const <String>{'niche'}),
        );
        expect(boostSession.hasOlderStratumCandidateForTest(), isTrue);
      },
    );

    test(
      'rankWidePicks in moreClassics never re-selects or marks promotedAsDeep=true on an organic older-tier work in slots 0..11',
      () {
        final profile = _profileWithScores(const <String, double>{
          'tagA': 1.0,
          'tagB': 0.9,
        });
        // Build 17 candidates:
        // - 501 is a high-scoring organic older-tier deep work (matches tagA+tagB)
        //   that lands organically in slots 0..11.
        // - 601..614 are fresh works on tagA+tagB that fill slots 1..11+.
        // - 502 and 503 are single-tag (tagA) older-tier deep works that fall
        //   outside slots 0..11 organically and must be promoted without
        //   re-selecting or mislabeling 501.
        final byTag = <String, List<ComicSimple>>{
          'tagA': <ComicSimple>[
            _comic(501, listedDate: '2024-06-01'),
            for (var i = 1; i <= 14; i++)
              _comic(600 + i, listedDate: '2026-05-${10 + i}'),
            _comic(502, listedDate: '2024-07-01'),
            _comic(503, listedDate: '2024-08-01'),
          ],
          'tagB': <ComicSimple>[
            _comic(501, listedDate: '2024-06-01'),
            for (var i = 1; i <= 14; i++)
              _comic(600 + i, listedDate: '2026-05-${10 + i}'),
          ],
        };

        final ranked = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{501, 502, 503},
          sessionConfig: WideDiscoverySessionConfig(
            eraPreset: WideDiscoveryEraPreset.moreClassics,
          ),
          nowUtc: DateTime.utc(2026, 6, 1),
          limit: 16,
        );

        final organicPick = ranked.firstWhere((p) => p.comic.id == 501);
        final organicIndex = ranked.indexOf(organicPick);
        expect(organicIndex, lessThan(12));
        expect(organicPick.rankingMetadata?.promotedAsDeep ?? false, isFalse);

        // Distinct older works are promoted into the remaining slots without duplicating 501.
        final ids = ranked.map((p) => p.comic.id).toList();
        expect(ids.toSet().length, ids.length);
        final promotedOlder = ranked
            .where((p) => p.rankingMetadata?.promotedAsDeep == true)
            .toList();
        expect(promotedOlder, isNotEmpty);
        expect(promotedOlder.every((p) => p.comic.id != 501), isTrue);
      },
    );
  });

  group('Solution 2: Stage-2 cadence, quota, and boost deduplication', () {
    test(
      'WideDiscoverySessionConfig exposes era-driven cadence and quota getters',
      () {
        const balanced = WideDiscoverySessionConfig.defaults;
        expect(balanced.olderSlotCadence, 6);
        expect(balanced.maxPeriodicOlderSlot, 150);
        expect(balanced.olderEnrichQuotaRatio, 0.35);

        final moreClassics = WideDiscoverySessionConfig(
          eraPreset: WideDiscoveryEraPreset.moreClassics,
        );
        expect(moreClassics.olderSlotCadence, 4);
        expect(moreClassics.maxPeriodicOlderSlot, 150);
        expect(moreClassics.olderEnrichQuotaRatio, 0.55);

        final recentFirst = WideDiscoverySessionConfig(
          eraPreset: WideDiscoveryEraPreset.recentFirst,
        );
        expect(recentFirst.olderSlotCadence, 0);
        expect(recentFirst.maxPeriodicOlderSlot, 0);
        expect(recentFirst.olderEnrichQuotaRatio, 0.10);
      },
    );

    test(
      '_diversifyTier honors olderSlotCadence for recentFirst (0), balanced (6), and moreClassics (4)',
      () {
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
              for (var i = 0; i < 12; i++)
                (
                  pick: DiscoveryPick(
                    comic: _comic(100 + i, listedDate: '2026-05-20'),
                    matchedTags: <String>['fresh_$i'],
                    score: 10.0,
                  ),
                  primaryKey: 'fresh_$i',
                  positiveKeys: <String>{'fresh_$i'},
                  positiveMatchCount: 1,
                  negativeMatchCount: 0,
                  coarseIndex: i,
                  isEnriched: true,
                  isOlderTier: false,
                ),
              for (var i = 0; i < 3; i++)
                (
                  pick: DiscoveryPick(
                    comic: _comic(500 + i, listedDate: '2024-01-10'),
                    matchedTags: <String>['classic_$i'],
                    score: 6.0,
                  ),
                  primaryKey: 'classic_$i',
                  positiveKeys: <String>{'classic_$i'},
                  positiveMatchCount: 1,
                  negativeMatchCount: 0,
                  coarseIndex: 12 + i,
                  isEnriched: true,
                  isOlderTier: true,
                ),
            ];

        // recentFirst: no periodic older-slot reservation; all 12 fresh come first.
        final recentOrdered = diversifyTierForTest(
          entries,
          sessionConfig: WideDiscoverySessionConfig(
            eraPreset: WideDiscoveryEraPreset.recentFirst,
          ),
        );
        expect(recentOrdered.take(12).every((p) => p.comic.id < 500), isTrue);

        // balanced: older work reserved at 6th (index 5) and 12th (index 11) slots.
        final balancedOrdered = diversifyTierForTest(
          entries,
          sessionConfig: WideDiscoverySessionConfig.defaults,
        );
        expect(balancedOrdered[5].comic.id, greaterThanOrEqualTo(500));
        expect(balancedOrdered[11].comic.id, greaterThanOrEqualTo(500));
        expect(balancedOrdered[3].comic.id, lessThan(500));

        // moreClassics: older work reserved at 4th (index 3), 8th (index 7), 12th (index 11) slots.
        final classicsOrdered = diversifyTierForTest(
          entries,
          sessionConfig: WideDiscoverySessionConfig(
            eraPreset: WideDiscoveryEraPreset.moreClassics,
          ),
        );
        expect(classicsOrdered[3].comic.id, greaterThanOrEqualTo(500));
        expect(classicsOrdered[7].comic.id, greaterThanOrEqualTo(500));
        expect(classicsOrdered[11].comic.id, greaterThanOrEqualTo(500));
      },
    );

    test(
      'selectEnrichTargets allocates older quota per eraPreset and allows 0 when olderQuotaRatio <= 0',
      () {
        final nowUtc = DateTime.utc(2026, 6, 1);
        final targets = <DiscoveryPick>[
          for (var i = 0; i < 20; i++)
            DiscoveryPick(
              comic: _comic(100 + i, listedDate: '2026-05-20'),
              matchedTags: const <String>['alpha'],
              score: 10.0 - i * 0.1,
            ),
          for (var i = 0; i < 20; i++)
            DiscoveryPick(
              comic: _comic(500 + i, listedDate: '2024-01-10'),
              matchedTags: const <String>['alpha'],
              score: 8.0 - i * 0.1,
            ),
        ];

        int countOlder(List<DiscoveryPick> list) =>
            list.where((p) => p.comic.id >= 500).length;

        final recentTargets = selectEnrichTargets(
          uncachedTargets: targets,
          budget: 20,
          nowUtc: nowUtc,
          olderQuotaRatio: WideDiscoverySessionConfig(
            eraPreset: WideDiscoveryEraPreset.recentFirst,
          ).olderEnrichQuotaRatio,
        );
        expect(countOlder(recentTargets), 2); // 10% of 20

        final balancedTargets = selectEnrichTargets(
          uncachedTargets: targets,
          budget: 20,
          nowUtc: nowUtc,
          olderQuotaRatio:
              WideDiscoverySessionConfig.defaults.olderEnrichQuotaRatio,
        );
        expect(countOlder(balancedTargets), 7); // 35% of 20

        final classicsTargets = selectEnrichTargets(
          uncachedTargets: targets,
          budget: 20,
          nowUtc: nowUtc,
          olderQuotaRatio: WideDiscoverySessionConfig(
            eraPreset: WideDiscoveryEraPreset.moreClassics,
          ).olderEnrichQuotaRatio,
        );
        expect(countOlder(classicsTargets), 11); // 55% of 20

        final zeroQuotaTargets = selectEnrichTargets(
          uncachedTargets: targets,
          budget: 10,
          nowUtc: nowUtc,
          olderQuotaRatio: 0.0,
        );
        expect(countOlder(zeroQuotaTargets), 0);
      },
    );

    test(
      'sessionBoostFactor and Stage-2 rerank deduplicate canonical tag aliases so boost applies once per unique tag',
      () {
        final cfg = WideDiscoverySessionConfig(
          boostedTagKeys: const <String>{'纯爱'},
        );
        // Repeated canonical key must apply 1.35x once, not 1.35^2 = 1.8225x.
        expect(
          cfg.sessionBoostFactor(const <String>['纯爱', '纯爱', '纯爱']),
          closeTo(1.35, 1e-9),
        );

        // Script/spacing canonicalizer folding Traditional & Simplified variants
        // into the same canonical key '纯爱'.
        String aliasCanonicalizer(String raw) {
          final cleaned = raw.trim().replaceAll(RegExp(r'\s+'), '');
          if (cleaned == '純愛' || cleaned == '纯爱') {
            return '纯爱';
          }
          return defaultCanonicalizeTag(raw);
        }

        final profile = _profileWithScores(const <String, double>{
          '纯爱': 1.0,
        }, canonicalizer: aliasCanonicalizer);
        final singlePick = DiscoveryPick(
          comic: _comic(1, listedDate: '2026-05-20'),
          matchedTags: const <String>['纯爱'],
          score: 0.2,
        );
        final aliasPick = DiscoveryPick(
          comic: _comic(2, listedDate: '2026-05-20'),
          matchedTags: const <String>['纯爱'],
          score: 0.2,
        );
        final baseProgress = DetailEnrichProgress(
          cacheHits: 2,
          fetchedCount: 0,
          fetchAttempted: 0,
          budget: 0,
          failedCount: 0,
          excludedCount: 0,
          rateLimited: false,
          cancelled: false,
          stopReason: DetailEnrichStopReason.completed,
          picks: <DiscoveryPick>[singlePick, aliasPick],
          enrichedIds: const <int>{1, 2},
          excludedIds: const <int>{},
          resolvedTagsById: const <int, List<String>>{
            1: <String>['纯爱'],
            2: <String>['纯爱', '純愛', ' 纯 爱 '],
          },
        );

        final reranked = rerankWideDetailEnrichmentLocally(
          previousResult: baseProgress,
          profile: profile,
          coarsePicks: <DiscoveryPick>[singlePick, aliasPick],
          sessionConfig: cfg,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          nowUtc: DateTime.utc(2026, 6, 1),
        );

        final score1 = reranked.picks.firstWhere((p) => p.comic.id == 1).score;
        final score2 = reranked.picks.firstWhere((p) => p.comic.id == 2).score;
        expect(score2, closeTo(score1, 1e-6));
        expect(score2, closeTo(0.2 * 1.35, 0.005));
      },
    );
  });

  group('Solution 3: Preserve Stage-2 enrichment during local preset reranks', () {
    test(
      'DetailEnrichProgress.copyWith preserves all progress and telemetry fields',
      () {
        const original = DetailEnrichProgress(
          cacheHits: 4,
          fetchedCount: 3,
          emptyTagCount: 1,
          fetchAttempted: 5,
          budget: 10,
          totalTargets: 12,
          olderCandidateCount: 6,
          olderEnrichedCount: 2,
          failedCount: 1,
          excludedCount: 2,
          filteredLowScoreCount: 3,
          rateLimited: true,
          cancelled: true,
          cacheCorrupted: true,
          cacheErrorMessage: 'corrupt',
          retryAfterApplied: Duration(seconds: 7),
          retryCountdownSeconds: 5,
          retryAttempt: 2,
          maxRetryAttempts: 3,
          analyzeAll: true,
          lastErrorMessage: 'rate limit',
          phase: DetailEnrichPhase.waitingRateLimit,
          stopReason: DetailEnrichStopReason.rateLimited,
          isProgressOnly: true,
          picks: <DiscoveryPick>[],
          enrichedIds: <int>{10, 20},
          excludedIds: <int>{30},
          filteredLowScoreIds: <int>{40, 50, 60},
          resolvedTagsById: <int, List<String>>{
            10: <String>['纯爱'],
          },
          resolvedPageCountById: <int, int>{10: 42},
          resolvedFavoriteCountById: <int, int>{10: 300},
        );

        final copied = original.copyWith(picks: const <DiscoveryPick>[]);
        expect(copied.cacheHits, original.cacheHits);
        expect(copied.fetchedCount, original.fetchedCount);
        expect(copied.emptyTagCount, original.emptyTagCount);
        expect(copied.fetchAttempted, original.fetchAttempted);
        expect(copied.budget, original.budget);
        expect(copied.totalTargets, original.totalTargets);
        expect(copied.olderCandidateCount, original.olderCandidateCount);
        expect(copied.olderEnrichedCount, original.olderEnrichedCount);
        expect(copied.failedCount, original.failedCount);
        expect(copied.excludedCount, original.excludedCount);
        expect(copied.filteredLowScoreCount, original.filteredLowScoreCount);
        expect(copied.rateLimited, original.rateLimited);
        expect(copied.cancelled, original.cancelled);
        expect(copied.cacheCorrupted, original.cacheCorrupted);
        expect(copied.cacheErrorMessage, original.cacheErrorMessage);
        expect(copied.retryAfterApplied, original.retryAfterApplied);
        expect(copied.retryCountdownSeconds, original.retryCountdownSeconds);
        expect(copied.retryAttempt, original.retryAttempt);
        expect(copied.maxRetryAttempts, original.maxRetryAttempts);
        expect(copied.analyzeAll, original.analyzeAll);
        expect(copied.lastErrorMessage, original.lastErrorMessage);
        expect(copied.phase, original.phase);
        expect(copied.stopReason, original.stopReason);
        expect(copied.isProgressOnly, original.isProgressOnly);
        expect(copied.enrichedIds, original.enrichedIds);
        expect(copied.excludedIds, original.excludedIds);
        expect(copied.filteredLowScoreIds, original.filteredLowScoreIds);
        expect(copied.resolvedTagsById, original.resolvedTagsById);
        expect(copied.resolvedPageCountById, original.resolvedPageCountById);
        expect(
          copied.resolvedFavoriteCountById,
          original.resolvedFavoriteCountById,
        );
      },
    );

    test(
      'WideDiscoverySession.fromRerankedPicks populates _allCandidates so subsequent applySessionConfig reranks carried-over picks',
      () {
        final profile = _profileWithScores(const <String, double>{
          'alpha': 6.0,
          'beta': 5.0,
        });
        final previousPicks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1, pageCount: 16, listedDate: '2026-05-20'),
            matchedTags: const <String>['alpha'],
            score: 6.0,
          ),
          DiscoveryPick(
            comic: _comic(2, pageCount: 60, listedDate: '2026-05-20'),
            matchedTags: const <String>['beta'],
            score: 5.0,
          ),
        ];

        final session = WideDiscoverySession.fromRerankedPicks(
          profile: profile,
          previousPicks: previousPicks,
          excludedIds: const <int>{},
          hardExcludedIds: const <int>{},
          displayedDeeperIds: const <int>{2},
        );
        expect(session.picks.map((p) => p.comic.id), containsAll(<int>[1, 2]));
        expect(session.deeperIds, contains(2));

        // Toggling minPagePreset=pages50Plus immediately reranks carried-over picks.
        session.applySessionConfig(
          WideDiscoverySessionConfig(
            minPagePreset: WideDiscoveryMinPagePreset.pages50Plus,
          ),
        );
        expect(session.picks.map((p) => p.comic.id), <int>[2]);
        expect(session.deeperIds, contains(2));

        // Resetting back restores both picks.
        session.applySessionConfig(WideDiscoverySessionConfig.defaults);
        expect(session.picks.map((p) => p.comic.id), containsAll(<int>[1, 2]));
      },
    );

    test(
      'hideKnown followed by unhideAndRestore preserves restored pick and isDeeper across applySessionConfig',
      () async {
        final profile = _profileWithScores(const <String, double>{
          'alpha': 6.0,
        });
        final session = WideDiscoverySession(profile: profile, seed: 1);
        await session.load(
          (tag, page) async => FetchComicResult(
            comics: <ComicSimple>[
              _comic(10, pageCount: 24, listedDate: '2026-05-20'),
              _comic(20, pageCount: 60, listedDate: '2026-05-20'),
            ],
            currentPage: page,
            maxPage: 1,
          ),
          excludedIds: const <int>{},
          isCurrent: () => true,
        );
        final dismissed = session.picks.firstWhere((p) => p.comic.id == 20);
        session.hideKnown(const <int>{20});
        expect(session.picks.any((p) => p.comic.id == 20), isFalse);

        expect(session.unhideAndRestore(dismissed, 0, isDeeper: true), isTrue);
        expect(session.picks.any((p) => p.comic.id == 20), isTrue);
        expect(session.deeperIds, contains(20));

        // Toggling a session preset must keep the restored pick and its deeper flag.
        session.applySessionConfig(
          WideDiscoverySessionConfig(
            minPagePreset: WideDiscoveryMinPagePreset.pages50Plus,
          ),
        );
        expect(session.picks.map((p) => p.comic.id), <int>[20]);
        expect(session.deeperIds, contains(20));
      },
    );

    test(
      'loading more than 360 distinct candidates never evicts displayed picks from _allCandidates',
      () async {
        final profile = _profileWithScores(<String, double>{
          'tag0': 1.0,
          'tag1': 0.95,
          'tag2': 0.9,
          for (var i = 3; i < 10; i++) 'tag$i': 0.25,
        });
        final session = WideDiscoverySession(profile: profile, seed: 2);
        var nextId = 1;
        Future<FetchComicResult> loader(String tag, int page) async {
          final isColdTag =
              (tag == 'tag0' || tag == 'tag1' || tag == 'tag2') && page == 1;
          final count = isColdTag ? 6 : 70;
          final batch = <ComicSimple>[
            for (var i = 0; i < count; i++)
              _comic(nextId++, pageCount: 60, listedDate: '2026-05-20'),
          ];
          return FetchComicResult(
            comics: batch,
            currentPage: page,
            maxPage: isColdTag ? 1 : 5,
          );
        }

        // First load reveals initial displayed picks (including all 18 high-scoring tag0 picks).
        await session.load(
          loader,
          excludedIds: const <int>{},
          isCurrent: () => true,
        );
        final firstDisplayedIds = session.picks.map((p) => p.comic.id).toSet();
        expect(firstDisplayedIds, hasLength(18));

        // Load enough batches to push well over 360 distinct candidates into the pool.
        for (var step = 0; step < 3; step++) {
          await session.load(
            loader,
            excludedIds: const <int>{},
            isCurrent: () => true,
          );
        }
        expect(nextId, greaterThan(450));

        // Applying a session config rebuilds from _allCandidates; every early
        // displayed pick must still be present (not evicted).
        session.applySessionConfig(
          WideDiscoverySessionConfig(
            minPagePreset: WideDiscoveryMinPagePreset.pages20Plus,
          ),
        );
        final afterIds = session.picks.map((p) => p.comic.id).toSet();
        expect(afterIds.containsAll(firstDisplayedIds), isTrue);
      },
    );

    testWidgets(
      'DiscoveryScreen preset/steering toggle preserves Stage-2 detail tags, bumps wideEnrichEpoch to ignore stale in-flight enrichment, and clears deferred rerank',
      (tester) async {
        host_config.host = 'https://stage2-preserve.example';
        final kv = _MemKv();
        final stateStore = DiscoveryStateStore(
          kv: kv,
          scopeProvider: () => null,
        );
        final modeStore = DiscoveryModePreferenceStore(
          kv: kv,
          scopeProvider: () => null,
        );
        await modeStore.save(true);
        final readingListStore = ReadingListStore(
          read: kv.read,
          write: kv.write,
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv),
          localDataSource: _FakeLocalSource(<RecommendLocalWork>[
            _makeLocalWork(
              id: 1,
              title: 'Seed 1',
              tags: const <String>['纯爱', '校园'],
            ),
          ]),
          folderSource: _FakeFolderSource(),
          discoveryStateStore: stateStore,
        );
        await controller.setEnabled(true);

        final sessionController = RecommendDiscoverySessionController();
        var tagLoaderCalls = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              stateStoreForTest: stateStore,
              modePreferenceStoreForTest: modeStore,
              readingListStoreForTest: readingListStore,
              tagCacheForTest: ComicTagCache(kv: _MemKv()),
              autoFirstStageEnrichForTest: true,
              comicTagLoaderForTest: (comicId) async {
                if (comicId == 701) {
                  // Detail tag adds '校园' (not in Stage-1 matchedTags)
                  return const <String>['纯爱', '校园'];
                }
                return const <String>['纯爱'];
              },
              tagPageLoaderForTest: (tag, page) async {
                tagLoaderCalls++;
                if (page == 1 && tag == '纯爱') {
                  return FetchComicResult(
                    comics: <ComicSimple>[
                      _comic(
                        701,
                        title: 'Pure Campus 701',
                        pageCount: 30,
                        listedDate: '2026-05-20',
                      ),
                      _comic(
                        702,
                        title: 'Pure Only 702',
                        pageCount: 60,
                        listedDate: '2026-05-20',
                      ),
                    ],
                    currentPage: 1,
                    maxPage: 2,
                  );
                }
                return FetchComicResult(
                  comics: const <ComicSimple>[],
                  currentPage: page,
                  maxPage: 1,
                );
              },
              currentSiteOriginForTest: () => 'https://stage2-preserve.example',
              sessionControllerForTest: sessionController,
              watchedArtistsForTest: () => const <WatchedArtist>[],
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();

        final scopeKey = recommendAccountScopeId(null);
        final stored = sessionController.existingStateForScope(scopeKey);
        expect(stored, isNotNull);
        expect(stored!.wideEnrichResult, isNotNull);
        // Simulate a pending deferred rerank + in-flight enrichment under old config.
        final epochBefore = stored.wideEnrichEpoch;
        final inFlightCompleter = Completer<List<String>>();
        stored.widePendingRerankResult = stored.wideEnrichResult;
        stored.wideHasDeferredRerank = true;

        final inFlightFuture = sessionController.runWideDetailEnrichment(
          scopeKey: scopeKey,
          profile: controller.snapshot.ranking!.profile,
          coarsePicks: stored.wideSession!.picks,
          siteOrigin: 'https://stage2-preserve.example',
          tagLoader: (comicId) => inFlightCompleter.future,
          cache: ComicTagCache(kv: _MemKv()),
          isContextStillValid: () => true,
          isScrolledAway: () => false,
          effectiveBudget: 2,
          effectiveMaxBudget: 2,
          enrichAllCandidates: false,
          retryOnRateLimit: false,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tagMaxPages: null,
          priorSeenIds: const <int>{},
          priorPicks: const <DiscoveryPick>[],
          watchedArtists: const <WatchedArtist>[],
          discoverExclusions: BridgedDiscoverExclusions.empty,
          discoverMetadataLookup: (_) => null,
          sessionConfig: WideDiscoverySessionConfig.defaults,
        );
        // Let the enrichment start and increment epoch once.
        await tester.pump();
        final epochAfterStart = stored.wideEnrichEpoch;
        expect(epochAfterStart, greaterThan(epochBefore));

        final callsBeforeToggle = tagLoaderCalls;
        // Toggle eraPreset -> moreClassics; must preserve Stage-2 detail tags,
        // bump wideEnrichEpoch, and clear pending deferred rerank.
        await tester.ensureVisible(
          find.byKey(
            wideDiscoveryEraPresetKey(WideDiscoveryEraPreset.moreClassics),
          ),
        );
        await tester.tap(
          find.byKey(
            wideDiscoveryEraPresetKey(WideDiscoveryEraPreset.moreClassics),
          ),
        );
        await tester.pumpAndSettle();

        expect(tagLoaderCalls, callsBeforeToggle);
        expect(stored.wideEnrichEpoch, greaterThan(epochAfterStart));
        expect(stored.widePendingRerankResult, isNull);
        expect(stored.wideHasDeferredRerank, isFalse);

        // Stage-2 detail tag '校园' on work 701 is preserved after preset toggle.
        final pick701 = stored.wideEnrichResult!.picks.firstWhere(
          (p) => p.comic.id == 701,
        );
        expect(pick701.matchedTags, contains('校园'));
        expect(stored.wideEnrichResult!.totalTargets, greaterThanOrEqualTo(0));

        // Completing the stale in-flight enrichment must NOT overwrite the updated result.
        final resultBeforeStaleCompletes = stored.wideEnrichResult;
        inFlightCompleter.complete(const <String>['stale_tag']);
        await inFlightFuture;
        await tester.pumpAndSettle();
        expect(
          identical(stored.wideEnrichResult, resultBeforeStaleCompletes),
          isTrue,
        );
      },
    );
  });
}
