import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';

ComicSimple _comic(int id, {DateTime? listedDate, String? title}) =>
    ComicSimple(
      id: id,
      cover: 'https://example.invalid/c/$id.jpg',
      title: title ?? 'Work $id',
      favouriteId: 0,
      listedDate: listedDate,
    );

TagPreferenceProfile _profileWith(
  Map<String, double> scores, {
  Set<int> dislikedWorkIds = const <int>{},
  Set<String> excludedTags = const <String>{},
}) {
  final affinities = <String, TagAffinity>{
    for (final entry in scores.entries)
      entry.key: TagAffinity(
        canonicalTag: entry.key,
        displayTag: entry.key,
        score: entry.value,
        explicitContribution: entry.value,
        folderContribution: 0.0,
        importedContribution: 0.0,
        implicitContribution: 0.0,
      ),
  };
  return TagPreferenceProfile(
    tagAffinities: affinities,
    excludedTags: excludedTags,
    orderedTags: scores.keys.toList(growable: false),
    resolvedWorkSources: const <int, TagSignalSource>{},
    dislikedWorkIds: dislikedWorkIds,
    channelStats: const TagChannelStats(
      explicitWorkCount: 0,
      folderWorkCount: 0,
      implicitWorkCount: 0,
      importedTagCount: 0,
      ignoredUntaggedWorkCount: 0,
      ignoredInvalidWorkCount: 0,
      ignoredFutureEventCount: 0,
      supersededFolderWorkCount: 0,
      supersededImplicitWorkCount: 0,
      explicitReliability: 1.0,
      folderReliability: 1.0,
      implicitReliability: 1.0,
    ),
    referenceTime: DateTime.utc(2026, 12, 23),
  );
}

void main() {
  const engine = TagRecommendationEngine();
  final baseTime = DateTime.utc(2026, 12, 23, 12);

  group('Part 1: Local profile IDF dampening & shared scoring kernel', () {
    test(
      'buildProfile assigns higher normalized folder contribution to a consistent niche tag than a ubiquitous generic tag while keeping a safe floor',
      () {
        final folderItems = <TagFolderRecord>[
          for (var i = 1; i <= 4; i++)
            TagFolderRecord(
              workId: i,
              tags: const <String>['generic_lang', 'niche_focus'],
              capturedAt: baseTime,
            ),
          for (var i = 5; i <= 10; i++)
            TagFolderRecord(
              workId: i,
              tags: <String>['generic_lang', 'misc_$i'],
              capturedAt: baseTime,
            ),
        ];

        final profile = engine.buildProfile(
          folderItems: folderItems,
          referenceTime: baseTime,
        );

        final niche = profile.tagAffinities['niche_focus']!;
        final generic = profile.tagAffinities['generic_lang']!;
        expect(niche.folderContribution, greaterThan(generic.folderContribution));
        // Generic tag retains positive signal above zero (safe IDF floor).
        expect(generic.folderContribution, greaterThan(0.0));
        expect(niche.score, greaterThan(generic.score));
      },
    );

    test(
      'buildProfile keeps broad favorite genres positive on small libraries and leaves negative penalties unaffected',
      () {
        final smallProfile = engine.buildProfile(
          folderItems: <TagFolderRecord>[
            TagFolderRecord(
              workId: 1,
              tags: const <String>['broad_fav', 'sub_a'],
              capturedAt: baseTime,
            ),
            TagFolderRecord(
              workId: 2,
              tags: const <String>['broad_fav', 'sub_b'],
              capturedAt: baseTime,
            ),
          ],
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 3,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['bad_tag'],
              timestamp: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        expect(smallProfile.affinityOf('broad_fav'), greaterThan(0.0));
        expect(smallProfile.affinityOf('bad_tag'), lessThan(0.0));
      },
    );

    test(
      'rankCandidates, mixDiscovery, and Stage-2 enrichAndRerankDiscoveryPicks produce identical scores for identical profile, tags, and tagMaxPages',
      () async {
        final profile = _profileWith(const <String, double>{
          'mega': 0.50,
          'niche_a': 0.40,
          'niche_b': 0.35,
          'dislike_tag': -0.20,
        });
        const tagMaxPages = <String, int>{
          'mega': 5000,
          'niche_a': 12,
          'niche_b': 8,
        };

        final workTags = <int, List<String>>{
          101: const <String>['mega', 'niche_a'],
          102: const <String>['niche_a', 'niche_b'],
          103: const <String>['mega'],
          104: const <String>['niche_b', 'dislike_tag'],
        };

        // 1. TagRecommendationEngine.rankCandidates
        final engineRanked = engine.rankCandidates(
          profile: profile,
          candidates: <TagWorkCandidate>[
            for (final entry in workTags.entries)
              TagWorkCandidate(workId: entry.key, tags: entry.value),
          ],
          tagMaxPages: tagMaxPages,
          applyTagRarity: false,
        );
        final engineScores = <int, double>{
          for (final item in engineRanked.items) item.workId: item.score,
        };

        // 2. Stage-1 mixDiscovery
        final byTag = <String, List<ComicSimple>>{};
        for (final entry in workTags.entries) {
          for (final tag in entry.value) {
            byTag.putIfAbsent(tag, () => <ComicSimple>[]).add(_comic(entry.key));
          }
        }
        final stage1 = mixDiscovery(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          tagMaxPages: tagMaxPages,
          applyTagRarity: false,
        );
        final stage1Scores = <int, double>{
          for (final pick in stage1) pick.comic.id: pick.score,
        };

        // 3. Stage-2 enrichAndRerankDiscoveryPicks
        final stage2 = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: stage1,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (id) async => workTags[id] ?? const <String>[],
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          filterLowScore: false,
          tagMaxPages: tagMaxPages,
        );
        final stage2Scores = <int, double>{
          for (final pick in stage2.picks) pick.comic.id: pick.score,
        };

        expect(stage1Scores, equals(engineScores));
        expect(stage2Scores, equals(engineScores));
        // Multi-match bonus verified on 102 (niche_a + niche_b).
        final singleA = engine
            .rankCandidates(
              profile: profile,
              candidates: const <TagWorkCandidate>[
                TagWorkCandidate(workId: 201, tags: <String>['niche_a']),
              ],
              tagMaxPages: tagMaxPages,
            )
            .items
            .single
            .score;
        final singleB = engine
            .rankCandidates(
              profile: profile,
              candidates: const <TagWorkCandidate>[
                TagWorkCandidate(workId: 202, tags: <String>['niche_b']),
              ],
              tagMaxPages: tagMaxPages,
            )
            .items
            .single
            .score;
        expect(engineScores[102]!, greaterThan(singleA + singleB));
      },
    );

    test(
      'Stage-2 reranking preserves 15% multi-match bonus and keeps priorSeenIds behind unseen positives',
      () async {
        final profile = _profileWith(const <String, double>{
          'alpha': 0.50,
          'beta': 0.45,
          'gamma': 0.30,
        });
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(10),
            matchedTags: const <String>['alpha'],
            score: 0.50,
          ),
          DiscoveryPick(
            comic: _comic(20),
            matchedTags: const <String>['gamma'],
            score: 0.30,
          ),
        ];

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (id) async => id == 10
              ? const <String>['alpha', 'beta']
              : const <String>['gamma'],
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          priorSeenIds: const <int>{10},
        );

        // Even though work 10 has a higher multi-tag score, it is in
        // priorSeenIds so unseen positive work 20 stays ahead of it.
        expect(result.picks.map((p) => p.comic.id).toList(), <int>[20, 10]);
        final seenPick = result.picks.firstWhere((p) => p.comic.id == 10);
        // (0.50 + 0.45) * (1 + 0.15 * 0.5) = 0.95 * 1.075 = 1.02125
        expect(seenPick.score, closeTo(1.02125, 1e-9));
      },
    );

    test(
      '_selectDiversifiedPositives skips prioritizeUnrepresented preemption when best unrepresented candidate falls below relevance floor',
      () {
        final profile = _profileWith(const <String, double>{
          'strong_a': 0.80,
          'strong_b': 0.75,
          'weak_unrep': 0.10,
        });
        final byTag = <String, List<ComicSimple>>{
          'strong_a': <ComicSimple>[
            _comic(1),
            _comic(2),
            _comic(3),
            _comic(4),
            _comic(5),
            _comic(6),
          ],
          'strong_b': <ComicSimple>[_comic(1), _comic(2), _comic(3)],
          'weak_unrep': <ComicSimple>[_comic(99)],
        };

        final picks = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{},
          applyTagRarity: false,
          limit: 6,
          maxPerTag: 6,
        );

        final ids = picks.map((p) => p.comic.id).toList();
        // Top 3 strong multi-tag works (1, 2, 3) must NOT be displaced by
        // weak single-tag unrepresented work 99.
        expect(ids.take(3).toSet(), <int>{1, 2, 3});
        expect(ids.indexOf(99), isNot(inInclusiveRange(0, 2)));

        // Determinism check across repeated runs.
        final again = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{},
          applyTagRarity: false,
          limit: 6,
          maxPerTag: 6,
        );
        expect(again.map((p) => p.comic.id).toList(), ids);
        expect(again.map((p) => p.score).toList(), picks.map((p) => p.score).toList());
      },
    );
  });

  group('Part 2: Rebalance decay, promotion, pool quota, and favorite curve', () {
    test(
      '90-day implicit reading record retains >=20% weight, respects floor on very old reads, and stays below explicit feedback',
      () {
        final freshProfile = engine.buildProfile(
          readingHistory: <TagReadingRecord>[
            TagReadingRecord(
              workId: 1,
              tags: const <String>['t_read'],
              lastPage: 20,
              totalPages: 20,
              isFinished: true,
              viewedAt: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        final aged90Profile = engine.buildProfile(
          readingHistory: <TagReadingRecord>[
            TagReadingRecord(
              workId: 1,
              tags: const <String>['t_read'],
              lastPage: 20,
              totalPages: 20,
              isFinished: true,
              viewedAt: baseTime.subtract(const Duration(days: 90)),
            ),
          ],
          referenceTime: baseTime,
        );

        final aged365Profile = engine.buildProfile(
          readingHistory: <TagReadingRecord>[
            TagReadingRecord(
              workId: 1,
              tags: const <String>['t_read'],
              lastPage: 20,
              totalPages: 20,
              isFinished: true,
              viewedAt: baseTime.subtract(const Duration(days: 365)),
            ),
          ],
          referenceTime: baseTime,
        );

        final explicit90Profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 2,
              vote: TagFeedbackVote.like,
              tags: const <String>['t_explicit'],
              timestamp: baseTime.subtract(const Duration(days: 90)),
            ),
          ],
          referenceTime: baseTime,
        );

        final freshScore = freshProfile.affinityOf('t_read');
        final aged90Score = aged90Profile.affinityOf('t_read');
        final aged365Score = aged365Profile.affinityOf('t_read');
        final explicit90Score = explicit90Profile.affinityOf('t_explicit');

        expect(aged90Score / freshScore, greaterThanOrEqualTo(0.20));
        expect(aged365Score / freshScore, closeTo(0.15, 1e-6));
        expect(aged90Score, lessThan(explicit90Score));
      },
    );

    test(
      'rankWidePicks deep promotion qualifies 3-23m works in tiers and blocks bestDeep fallback below relevance floor',
      () {
        final profile = _profileWith(const <String, double>{
          't0': 0.90,
          't1': 0.85,
          't2': 0.80,
          't3': 0.75,
          't4': 0.70,
          't5': 0.65,
          'deep_4m': 0.55,
          'deep_15m': 0.54,
          'deep_recent': 0.60,
        });

        // 15m (tier 2) outranks 4m (tier 1) which outranks 1m (tier 0).
        final tieredPicks = rankWidePicks(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            't0': <ComicSimple>[_comic(101, listedDate: DateTime.utc(2026, 12, 1))],
            't1': <ComicSimple>[_comic(102, listedDate: DateTime.utc(2026, 12, 2))],
            't2': <ComicSimple>[_comic(103, listedDate: DateTime.utc(2026, 11, 3))],
            't3': <ComicSimple>[_comic(104, listedDate: DateTime.utc(2026, 10, 4))],
            't4': <ComicSimple>[_comic(105, listedDate: DateTime.utc(2026, 9, 5))],
            't5': <ComicSimple>[_comic(106, listedDate: DateTime.utc(2026, 8, 6))],
            'deep_recent': <ComicSimple>[_comic(20, listedDate: DateTime.utc(2026, 11, 1))],
            'deep_4m': <ComicSimple>[_comic(21, listedDate: DateTime.utc(2026, 8, 1))],
            'deep_15m': <ComicSimple>[_comic(22, listedDate: DateTime.utc(2025, 9, 1))],
          },
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{20, 21, 22},
          applyTagRarity: false,
          limit: 10,
        );
        expect(tieredPicks[5].comic.id, 22);

        // Low-relevance deep work below 0.5 * strongestPositiveScore must NOT be
        // promoted even via the bestDeep fallback path.
        final lowDeepProfile = _profileWith(const <String, double>{
          't0': 0.90,
          't1': 0.85,
          't2': 0.80,
          't3': 0.75,
          't4': 0.70,
          't5': 0.65,
          'weak_deep': 0.30, // < 0.90 * 0.5 = 0.45
        });
        final blockedPicks = rankWidePicks(
          profile: lowDeepProfile,
          byTag: <String, List<ComicSimple>>{
            't0': <ComicSimple>[_comic(101, listedDate: DateTime.utc(2026, 12, 1))],
            't1': <ComicSimple>[_comic(102, listedDate: DateTime.utc(2026, 12, 2))],
            't2': <ComicSimple>[_comic(103, listedDate: DateTime.utc(2026, 11, 3))],
            't3': <ComicSimple>[_comic(104, listedDate: DateTime.utc(2026, 10, 4))],
            't4': <ComicSimple>[_comic(105, listedDate: DateTime.utc(2026, 9, 5))],
            't5': <ComicSimple>[_comic(106, listedDate: DateTime.utc(2026, 8, 6))],
            'weak_deep': <ComicSimple>[_comic(999, listedDate: DateTime.utc(2020, 1, 1))],
          },
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{999},
          applyTagRarity: false,
          limit: 7,
        );
        expect(blockedPicks.take(6).map((p) => p.comic.id), isNot(contains(999)));
      },
    );

    test(
      'WideDiscoverySession continues older-stratum fetches when _picks has older works but _pool lacks unseen older candidates, staying within ceiling',
      () async {
        final profile = _profileWith(const <String, double>{
          'a': 0.9,
          'b': 0.8,
          'c': 0.7,
        });
        final session = WideDiscoverySession(profile: profile, seed: 5);
        final now = DateTime.now().toUtc();
        var nextId = 1;
        final batch1Calls = <({String tag, int page})>[];
        final batch2Calls = <({String tag, int page})>[];
        final batch3Calls = <({String tag, int page})>[];
        var batch = 1;

        Future<FetchComicResult> loader(String tag, int page) async {
          final currentCalls = switch (batch) {
            1 => batch1Calls,
            2 => batch2Calls,
            _ => batch3Calls,
          };
          currentCalls.add((tag: tag, page: page));
          // In batches 1 and 2, the first 3 calls (plan.next) return recent
          // works; the 4th call (ensureOlderStratum) returns 2 older works.
          // In batch 3, all calls return recent works to verify ceiling = 2.
          final isOlderFetch = batch <= 2 && currentCalls.length > 3;
          final comics = isOlderFetch
              ? <ComicSimple>[
                  _comic(nextId++, listedDate: now.subtract(const Duration(days: 180))),
                  _comic(nextId++, listedDate: now.subtract(const Duration(days: 220))),
                ]
              : <ComicSimple>[_comic(nextId++, listedDate: now)];
          return FetchComicResult(
            comics: comics,
            currentPage: page,
            maxPage: 80,
          );
        }

        // Batch 1: 3 plan.next calls + 1 older-stratum call (yielding 2 older
        // works which are revealed into _picks, leaving _pool empty).
        await session.load(
          loader,
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          olderStratumDelay: Duration.zero,
        );
        expect(batch1Calls.length, 4);
        expect(
          session.picks.any(
            (p) =>
                p.comic.listedDate != null &&
                now.difference(p.comic.listedDate!).inDays >= 90,
          ),
          isTrue,
        );

        // Batch 2: even though _picks already contains older works, _pool has
        // zero unseen older candidates so ensureOlderStratum MUST still run.
        batch = 2;
        await session.load(
          loader,
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          olderStratumDelay: Duration.zero,
        );
        expect(batch2Calls.length, 4);

        // Batch 3: when older-stratum fetches yield no older works, attempts
        // stop at maxOlderStratumRequestsCeiling (2), so 3 + 2 = 5 total calls.
        batch = 3;
        await session.load(
          loader,
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          olderStratumDelay: Duration.zero,
        );
        expect(batch3Calls.length, 3 + maxOlderStratumRequestsCeiling);
      },
    );

    test(
      'computeAgeAdjustedFavoriteQualityFactor plateaus at 730 days, lifts high-favorite older works up to 1.45, and keeps 0.75 floor and 1.0 null fallback',
      () {
        final now = DateTime.utc(2026, 12, 23);

        expect(
          computeAgeAdjustedFavoriteQualityFactor(
            favoriteCount: null,
            listedDate: DateTime.utc(2020, 1, 1),
            nowUtc: now,
          ),
          1.0,
        );

        final at730 = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: 600,
          listedDate: now.subtract(const Duration(days: 730)),
          nowUtc: now,
        );
        final at1500 = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: 600,
          listedDate: now.subtract(const Duration(days: 1500)),
          nowUtc: now,
        );
        expect(at1500, closeTo(at730, 1e-12));

        final standout = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: 50000,
          listedDate: DateTime.utc(2020, 1, 1),
          nowUtc: now,
        );
        expect(standout, closeTo(1.45, 1e-9));

        final lowFav = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: 0,
          listedDate: DateTime.utc(2020, 1, 1),
          nowUtc: now,
        );
        expect(lowFav, closeTo(0.75, 1e-9));
      },
    );
  });
}
