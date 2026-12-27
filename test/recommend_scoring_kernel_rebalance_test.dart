import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/scoring_kernel.dart';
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

  group('Part 1: Monotonic log-damped profile weighting & shared scoring kernel', () {
    test(
      'buildProfile assigns higher normalized folder contribution to a core frequent tag than an incidental tag with sublinear log dampening',
      () {
        final folderItems = <TagFolderRecord>[
          for (var i = 1; i <= 4; i++)
            TagFolderRecord(
              workId: i,
              tags: const <String>['core_genre', 'incidental_tag'],
              capturedAt: baseTime,
            ),
          for (var i = 5; i <= 10; i++)
            TagFolderRecord(
              workId: i,
              tags: <String>['core_genre', 'misc_$i'],
              capturedAt: baseTime,
            ),
        ];

        final profile = engine.buildProfile(
          folderItems: folderItems,
          referenceTime: baseTime,
        );

        final core = profile.tagAffinities['core_genre']!;
        final incidental = profile.tagAffinities['incidental_tag']!;
        expect(
          core.folderContribution,
          greaterThan(incidental.folderContribution),
        );
        // Sublinear log-damping keeps the 40% tag above its raw linear 0.40x ratio.
        expect(
          incidental.folderContribution / core.folderContribution,
          greaterThan(0.40),
        );
        expect(core.score, greaterThan(incidental.score));
        expect(suggestedDiscoveryTags(profile, limit: 2).first, 'core_genre');
      },
    );

    test(
      '20-work and 100-work positive profiles strictly rank 70%-100% core tags above 25%-50% incidental tags',
      () {
        // 20-work themed folder: core_100 (20/20), core_90 (18/20),
        // mid_50 (10/20), mid_25 (5/20), singleton (1/20).
        final folder20 = <TagFolderRecord>[
          for (var i = 1; i <= 20; i++)
            TagFolderRecord(
              workId: i,
              tags: <String>[
                'core_100',
                if (i <= 18) 'core_90',
                if (i <= 10) 'mid_50',
                if (i <= 5) 'mid_25',
                'unique_$i',
              ],
              capturedAt: baseTime,
            ),
        ];
        final profile20 = engine.buildProfile(
          folderItems: folder20,
          referenceTime: baseTime,
        );
        expect(
          profile20.affinityOf('core_100'),
          greaterThan(profile20.affinityOf('core_90')),
        );
        expect(
          profile20.affinityOf('core_90'),
          greaterThan(profile20.affinityOf('mid_50')),
        );
        expect(
          profile20.affinityOf('mid_50'),
          greaterThan(profile20.affinityOf('mid_25')),
        );
        expect(
          suggestedDiscoveryTags(profile20, limit: 2),
          equals(<String>['core_100', 'core_90']),
        );

        // 100-work explicit likes: core_70 (70/100) vs mid_50 (50/100) vs mid_35 (35/100).
        final likes100 = <TagFeedbackRecord>[
          for (var i = 1; i <= 100; i++)
            TagFeedbackRecord(
              workId: i,
              vote: TagFeedbackVote.like,
              tags: <String>[
                if (i <= 70) 'core_70',
                if (i > 30 && i <= 80) 'mid_50',
                if (i > 65) 'mid_35',
                'extra_$i',
              ],
              timestamp: baseTime,
            ),
        ];
        final profile100 = engine.buildProfile(
          feedback: likes100,
          referenceTime: baseTime,
        );
        expect(
          profile100.affinityOf('core_70'),
          greaterThan(profile100.affinityOf('mid_50')),
        );
        expect(
          profile100.affinityOf('mid_50'),
          greaterThan(profile100.affinityOf('mid_35')),
        );
        expect(suggestedDiscoveryTags(profile100, limit: 1).first, 'core_70');
      },
    );

    test(
      'computeEffectiveTagWeight and scoreCandidateTagWeights never stack generality and rarity below recommendGeneralityFactorFloor',
      () {
        const rawPositive = 0.80;
        final broadGenerality = computeTagGeneralityFactor(50000);
        expect(broadGenerality, closeTo(recommendGeneralityFactorFloor, 1e-9));

        // Passing both generalityFactor and rarityFactor must not multiply them
        // below recommendGeneralityFactorFloor.
        final combined = computeEffectiveTagWeight(
          rawPositive,
          generalityFactor: broadGenerality,
          rarityFactor: recommendRarityFactorFloor,
        );
        final generalityOnly = computeEffectiveTagWeight(
          rawPositive,
          generalityFactor: broadGenerality,
        );
        expect(combined, closeTo(generalityOnly, 1e-9));
        expect(
          combined,
          greaterThanOrEqualTo(
            rawPositive * recommendGeneralityFactorFloor - 1e-9,
          ),
        );

        // Negative weights remain completely untouched.
        expect(
          computeEffectiveTagWeight(
            -0.50,
            generalityFactor: broadGenerality,
            rarityFactor: recommendRarityFactorFloor,
          ),
          closeTo(-0.50, 1e-9),
        );

        // Candidate scoring with both maps applies the single bounded floor.
        final scored = scoreCandidateTagWeights(
          const <({String canonicalTag, double rawWeight})>[
            (canonicalTag: 'broad_core', rawWeight: rawPositive),
          ],
          generalityFactors: <String, double>{'broad_core': broadGenerality},
          rarityFactors: const <String, double>{
            'broad_core': recommendRarityFactorFloor,
          },
        );
        expect(scored.score, closeTo(generalityOnly, 1e-9));
        expect(
          scored.score,
          greaterThanOrEqualTo(
            rawPositive * recommendGeneralityFactorFloor - 1e-9,
          ),
        );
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
            byTag
                .putIfAbsent(tag, () => <ComicSimple>[])
                .add(_comic(entry.key));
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
        expect(
          again.map((p) => p.score).toList(),
          picks.map((p) => p.score).toList(),
        );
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

        // With 90-day implicit half-life, 0.20 floor, and smooth asymptotic
        // saturation (maxImplicit * rawI / (1 + rawI)), a 90d read retains
        // >= 50% of its weight and a 365d read hits the 0.20 floor (~0.2727x).
        expect(aged90Score / freshScore, greaterThanOrEqualTo(0.50));
        expect(aged365Score / freshScore, closeTo(3 / 11, 1e-6));
        expect(aged90Score, lessThan(explicit90Score));
      },
    );

    test(
      'rankWidePicks deep promotion ranks unified 3m+ older stratum strictly by relevance and blocks bestDeep fallback below relevance floor',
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

        // Both 4m (0.55) and 15m (0.54) are >= 3 months old and compete in one
        // unified older stratum ranked by relevance, so 4m (id 21) beats 15m
        // (id 22), while both outrank 1m recent deep work (id 20).
        final tieredPicks = rankWidePicks(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            't0': <ComicSimple>[
              _comic(101, listedDate: DateTime.utc(2026, 12, 1)),
            ],
            't1': <ComicSimple>[
              _comic(102, listedDate: DateTime.utc(2026, 12, 2)),
            ],
            't2': <ComicSimple>[
              _comic(103, listedDate: DateTime.utc(2026, 11, 3)),
            ],
            't3': <ComicSimple>[
              _comic(104, listedDate: DateTime.utc(2026, 10, 4)),
            ],
            't4': <ComicSimple>[
              _comic(105, listedDate: DateTime.utc(2026, 9, 5)),
            ],
            't5': <ComicSimple>[
              _comic(106, listedDate: DateTime.utc(2026, 8, 6)),
            ],
            'deep_recent': <ComicSimple>[
              _comic(20, listedDate: DateTime.utc(2026, 11, 1)),
            ],
            'deep_4m': <ComicSimple>[
              _comic(21, listedDate: DateTime.utc(2026, 8, 1)),
            ],
            'deep_15m': <ComicSimple>[
              _comic(22, listedDate: DateTime.utc(2025, 9, 1)),
            ],
          },
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{20, 21, 22},
          applyTagRarity: false,
          limit: 10,
        );
        expect(tieredPicks[5].comic.id, 21);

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
            't0': <ComicSimple>[
              _comic(101, listedDate: DateTime.utc(2026, 12, 1)),
            ],
            't1': <ComicSimple>[
              _comic(102, listedDate: DateTime.utc(2026, 12, 2)),
            ],
            't2': <ComicSimple>[
              _comic(103, listedDate: DateTime.utc(2026, 11, 3)),
            ],
            't3': <ComicSimple>[
              _comic(104, listedDate: DateTime.utc(2026, 10, 4)),
            ],
            't4': <ComicSimple>[
              _comic(105, listedDate: DateTime.utc(2026, 9, 5)),
            ],
            't5': <ComicSimple>[
              _comic(106, listedDate: DateTime.utc(2026, 8, 6)),
            ],
            'weak_deep': <ComicSimple>[
              _comic(999, listedDate: DateTime.utc(2020, 1, 1)),
            ],
          },
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{999},
          applyTagRarity: false,
          limit: 7,
        );
        expect(
          blockedPicks.take(6).map((p) => p.comic.id),
          isNot(contains(999)),
        );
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
                  _comic(
                    nextId++,
                    listedDate: now.subtract(const Duration(days: 180)),
                  ),
                  _comic(
                    nextId++,
                    listedDate: now.subtract(const Duration(days: 220)),
                  ),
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
      'computeAgeAdjustedFavoriteQualityFactor plateaus at 730 days, lifts high-favorite older works up to 1.45, and keeps 0.90 floor and 1.0 null fallback',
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
        expect(lowFav, closeTo(0.90, 1e-9));
      },
    );
  });

  group('Part 3: Stage-1 rarity, Stage-2 older-work slots, and budgeted scan', () {
    test(
      'rankWidePicks disables local pool rarity by default so extra deep pages for #1 tag do not penalize its weight, while tagMaxPages generality still applies',
      () {
        final profile = _profileWith(const <String, double>{
          'top_tag': 0.80,
          'second_tag': 0.65,
        });
        // Simulate extra deep pages fetched for top_tag (24 comics) vs page 1
        // for second_tag (6 comics).
        final byTag = <String, List<ComicSimple>>{
          'top_tag': <ComicSimple>[for (var i = 1; i <= 24; i++) _comic(i)],
          'second_tag': <ComicSimple>[
            for (var i = 101; i <= 106; i++) _comic(i),
          ],
        };

        final picks = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: <int>{for (var i = 13; i <= 24; i++) i},
          limit: 12,
        );
        final topPick = picks.firstWhere((p) => p.comic.id <= 24);
        final secondPick = picks.firstWhere((p) => p.comic.id >= 101);
        expect(topPick.score, closeTo(0.80, 1e-9));
        expect(secondPick.score, closeTo(0.65, 1e-9));
        expect(topPick.score, greaterThan(secondPick.score));

        // Observed tagMaxPages generality dampening still applies.
        final dampened = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: <int>{for (var i = 13; i <= 24; i++) i},
          tagMaxPages: const <String, int>{'top_tag': 5000, 'second_tag': 3},
          limit: 12,
        );
        final dampenedTop = dampened.firstWhere((p) => p.comic.id <= 24);
        expect(dampenedTop.score, lessThan(topPick.score));
      },
    );

    test(
      'rankWidePicks _selectDeepToPromote promotes strong single-tag deep work even when page-1 works have multi-tag match bonuses, while blocking weak deep works',
      () {
        final profile = _profileWith(const <String, double>{
          't0': 0.80,
          't1': 0.75,
          't2': 0.70,
          't3': 0.65,
          't4': 0.60,
          't5': 0.55,
          'weak': 0.15,
        });
        // Page-1 works match 2-3 tags (~1.6..2.5 with multi-match bonus).
        // Single-tag deep work 500 matches t0 (0.80), which would fail 0.5*2.5
        // under raw multi-tag comparison, but passes single-tag baseline.
        final byTag = <String, List<ComicSimple>>{
          't0': <ComicSimple>[
            _comic(1, listedDate: DateTime.utc(2026, 12, 1)),
            _comic(2, listedDate: DateTime.utc(2026, 12, 2)),
            _comic(500, listedDate: DateTime.utc(2024, 6, 1)),
          ],
          't1': <ComicSimple>[
            _comic(1, listedDate: DateTime.utc(2026, 12, 1)),
            _comic(2, listedDate: DateTime.utc(2026, 12, 2)),
            _comic(3, listedDate: DateTime.utc(2026, 12, 3)),
          ],
          't2': <ComicSimple>[
            _comic(1, listedDate: DateTime.utc(2026, 12, 1)),
            _comic(3, listedDate: DateTime.utc(2026, 12, 3)),
            _comic(4, listedDate: DateTime.utc(2026, 12, 4)),
          ],
          't3': <ComicSimple>[
            _comic(4, listedDate: DateTime.utc(2026, 12, 4)),
            _comic(5, listedDate: DateTime.utc(2026, 12, 5)),
          ],
          't4': <ComicSimple>[
            _comic(5, listedDate: DateTime.utc(2026, 12, 5)),
            _comic(6, listedDate: DateTime.utc(2026, 12, 6)),
          ],
          't5': <ComicSimple>[_comic(6, listedDate: DateTime.utc(2026, 12, 6))],
        };

        final picks = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{500},
          limit: 8,
        );
        expect(picks.take(6).map((p) => p.comic.id), contains(500));

        // Weak single-tag deep work (0.15) still stays blocked.
        final weakByTag = <String, List<ComicSimple>>{
          ...byTag,
          't0': <ComicSimple>[
            _comic(1, listedDate: DateTime.utc(2026, 12, 1)),
            _comic(2, listedDate: DateTime.utc(2026, 12, 2)),
          ],
          'weak': <ComicSimple>[
            _comic(999, listedDate: DateTime.utc(2020, 1, 1)),
          ],
        };
        final weakPicks = rankWidePicks(
          profile: profile,
          byTag: weakByTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{999},
          limit: 8,
        );
        expect(weakPicks.take(6).map((p) => p.comic.id), isNot(contains(999)));
      },
    );

    test(
      'Stage-2 enrichAndRerankDiscoveryPicks preserves up to 2 relevance-gated older works in slots 0..5 and 0..11 while never promoting weak older works',
      () async {
        final now = DateTime.now().toUtc();
        final recentDate = now.subtract(const Duration(days: 5));
        final olderDate = now.subtract(const Duration(days: 400));

        final profile = _profileWith(<String, double>{
          for (var i = 0; i < 12; i++) 'recent_$i': 0.90 - i * 0.01,
          'older_strong_1': 0.72,
          'older_strong_2': 0.70,
          'older_weak': 0.10,
        });

        final coarse = <DiscoveryPick>[
          for (var i = 0; i < 12; i++)
            DiscoveryPick(
              comic: _comic(100 + i, listedDate: recentDate),
              matchedTags: <String>['recent_$i'],
              score: 0.90 - i * 0.01,
            ),
          DiscoveryPick(
            comic: _comic(201, listedDate: olderDate),
            matchedTags: const <String>['older_strong_1'],
            score: 0.72,
          ),
          DiscoveryPick(
            comic: _comic(202, listedDate: olderDate),
            matchedTags: const <String>['older_strong_2'],
            score: 0.70,
          ),
          DiscoveryPick(
            comic: _comic(203, listedDate: olderDate),
            matchedTags: const <String>['older_weak'],
            score: 0.10,
          ),
        ];

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (id) async {
            if (id == 201) return const <String>['older_strong_1'];
            if (id == 202) return const <String>['older_strong_2'];
            if (id == 203) return const <String>['older_weak'];
            return <String>['recent_${id - 100}'];
          },
          isCurrent: () => true,
          maxUncachedRequests: 20,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          filterLowScore: false,
        );

        final ids = result.picks.map((p) => p.comic.id).toList();
        expect(ids.take(6), contains(201));
        expect(ids.take(12), containsAll(<int>[201, 202]));
        expect(ids.take(12), isNot(contains(203)));
      },
    );

    test(
      'filterLowWeightDiscoveryPicks keeps valid unenriched fallbacks in place and demotes weak unenriched picks behind stronger enriched/older picks',
      () {
        final picks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(90),
            matchedTags: const <String>['u'],
            score: 0.2,
          ), // weak unenriched
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['a'],
            score: 10.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['a'],
            score: 8.0,
          ),
          DiscoveryPick(
            comic: _comic(91),
            matchedTags: const <String>['u'],
            score: 6.0,
          ), // valid unenriched
          DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['a'],
            score: 5.0,
          ),
          DiscoveryPick(
            comic: _comic(4),
            matchedTags: const <String>['a'],
            score: 0.5,
          ),
          DiscoveryPick(
            comic: _comic(5),
            matchedTags: const <String>['b'],
            score: -2.0,
          ),
        ];
        final res = filterLowWeightDiscoveryPicks(
          picks: picks,
          enrichedIds: const <int>{1, 2, 3, 4, 5},
        );
        // Valid unenriched pick 91 stays in place; weak unenriched pick 90 is
        // retained as fallback at the tail without displacing enriched picks.
        expect(res.kept.map((p) => p.comic.id).toList(), <int>[
          1,
          2,
          91,
          3,
          90,
        ]);
        expect(res.filteredCount, 2);
        expect(res.filteredIds, <int>{4, 5});
      },
    );

    test(
      'WideDiscoverySession.runBudgetedScan probes older stratum within budget and stops on HTTP 429',
      () async {
        final profile = _profileWith(const <String, double>{
          'alpha': 0.9,
          'beta': 0.8,
          'gamma': 0.7,
        });
        final now = DateTime.now().toUtc();
        final calls = <({String tag, int page})>[];
        var nextId = 1;

        final session = WideDiscoverySession(profile: profile, seed: 7);
        final progress = await session.runBudgetedScan(
          (tag, page) async {
            calls.add((tag: tag, page: page));
            final isDeep = page >= 2;
            return FetchComicResult(
              comics: <ComicSimple>[
                _comic(
                  nextId++,
                  listedDate: isDeep
                      ? now.subtract(const Duration(days: 300))
                      : now.subtract(const Duration(days: 2)),
                ),
              ],
              currentPage: page,
              maxPage: 10,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 4,
          requestDelay: Duration.zero,
        );

        expect(progress.requestsUsed, 4);
        // First 3 requests are page-1 tags; 4th request is an older-stratum deep probe.
        expect(calls.length, 4);
        expect(calls.last.page, greaterThanOrEqualTo(2));
        expect(
          session.picks.any(
            (p) =>
                p.comic.listedDate != null &&
                now.difference(p.comic.listedDate!.toUtc()).inDays >= 90,
          ),
          isTrue,
        );

        // Verify immediate stop on HTTP 429 during older-stratum probe.
        final session429 = WideDiscoverySession(profile: profile, seed: 7);
        var calls429 = 0;
        final progress429 = await session429.runBudgetedScan(
          (tag, page) async {
            calls429++;
            if (page >= 2) {
              throw const site.SiteHttpException(
                'HTTP 429 Too Many Requests',
                statusCode: 429,
                retryAfter: Duration(seconds: 30),
              );
            }
            return FetchComicResult(
              comics: <ComicSimple>[_comic(1000 + calls429, listedDate: now)],
              currentPage: page,
              maxPage: 10,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 8,
          requestDelay: Duration.zero,
        );
        expect(progress429.rateLimited, isTrue);
        expect(progress429.stopReason, WideDiscoveryScanStopReason.rateLimited);
        expect(calls429, 4);
      },
    );
  });

  group(
    'Part 4: buildProfile monotonic likes, symmetric dislikes, decay floor, and folder saturation',
    () {
      test(
        'explicit likes scale monotonically with frequency and 1 dislike cannot negate 5 equal-recency likes on a core tag',
        () {
          final likedFeedback = <TagFeedbackRecord>[
            for (var i = 1; i <= 4; i++)
              TagFeedbackRecord(
                workId: i,
                vote: TagFeedbackVote.like,
                tags: const <String>['core_theme', 'secondary_theme'],
                timestamp: baseTime,
              ),
            for (var i = 5; i <= 10; i++)
              TagFeedbackRecord(
                workId: i,
                vote: TagFeedbackVote.like,
                tags: <String>['core_theme', 'other_$i'],
                timestamp: baseTime,
              ),
          ];

          final likedProfile = engine.buildProfile(
            feedback: likedFeedback,
            referenceTime: baseTime,
          );
          final core = likedProfile.tagAffinities['core_theme']!;
          final secondary = likedProfile.tagAffinities['secondary_theme']!;
          expect(
            core.explicitContribution,
            greaterThan(secondary.explicitContribution),
          );
          expect(secondary.explicitContribution, greaterThan(0.0));

          // 5 equal-recency likes + 1 dislike sharing a core tag across 1-, 2-,
          // and 4-tag works keeps the core tag clearly positive while the
          // dislike-only tag scores negative.
          for (final extraTagCount in const <int>[0, 1, 3]) {
            final feedback = <TagFeedbackRecord>[
              for (var i = 1; i <= 5; i++)
                TagFeedbackRecord(
                  workId: i,
                  vote: TagFeedbackVote.like,
                  tags: <String>[
                    'core_fav',
                    for (var t = 0; t < extraTagCount; t++) 'like_${i}_$t',
                  ],
                  timestamp: baseTime,
                ),
              TagFeedbackRecord(
                workId: 6,
                vote: TagFeedbackVote.dislike,
                tags: <String>[
                  'core_fav',
                  'unwanted_tag',
                  for (var t = 1; t < extraTagCount; t++) 'dislike_$t',
                ],
                timestamp: baseTime,
              ),
            ];
            final profile = engine.buildProfile(
              feedback: feedback,
              referenceTime: baseTime,
            );
            expect(
              profile.affinityOf('core_fav'),
              greaterThan(0.0),
              reason:
                  'core_fav must stay positive for extraTagCount=$extraTagCount',
            );
            expect(
              profile.affinityOf('unwanted_tag'),
              lessThan(0.0),
              reason:
                  'unwanted_tag must stay negative for extraTagCount=$extraTagCount',
            );
          }

          // Disliking a common tag stays undampened by user-local frequency.
          final dislikeWithCommon = engine.buildProfile(
            feedback: <TagFeedbackRecord>[
              TagFeedbackRecord(
                workId: 100,
                vote: TagFeedbackVote.dislike,
                tags: const <String>['bad_common'],
                timestamp: baseTime,
              ),
            ],
            folderItems: <TagFolderRecord>[
              for (var i = 1; i <= 8; i++)
                TagFolderRecord(
                  workId: i,
                  tags: <String>['bad_common', 'f_$i'],
                  capturedAt: baseTime,
                ),
            ],
            referenceTime: baseTime,
          );
          final dislikeSolo = engine.buildProfile(
            feedback: <TagFeedbackRecord>[
              TagFeedbackRecord(
                workId: 100,
                vote: TagFeedbackVote.dislike,
                tags: const <String>['bad_common'],
                timestamp: baseTime,
              ),
            ],
            referenceTime: baseTime,
          );
          expect(
            dislikeWithCommon.tagAffinities['bad_common']!.explicitContribution,
            closeTo(
              dislikeSolo.tagAffinities['bad_common']!.explicitContribution,
              1e-9,
            ),
          );
        },
      );

      test(
        'explicit likes and dislikes aged 365d and 730d retain explicitDecayFloor (0.25) above implicitDecayFloor (0.15)',
        () {
          const cfg = TagEngineConfig();
          expect(
            cfg.explicitDecayFloor,
            greaterThanOrEqualTo(cfg.implicitDecayFloor),
          );

          TagPreferenceProfile buildAgedExplicit(
            int days,
            TagFeedbackVote vote,
          ) => engine.buildProfile(
            feedback: <TagFeedbackRecord>[
              TagFeedbackRecord(
                workId: 1,
                vote: vote,
                tags: const <String>['t_exp'],
                timestamp: baseTime.subtract(Duration(days: days)),
              ),
            ],
            referenceTime: baseTime,
          );

          final like365 = buildAgedExplicit(365, TagFeedbackVote.like);
          final like730 = buildAgedExplicit(730, TagFeedbackVote.like);
          final dislike365 = buildAgedExplicit(365, TagFeedbackVote.dislike);
          final dislike730 = buildAgedExplicit(730, TagFeedbackVote.dislike);

          // At 365d and 730d, raw decay hits explicitDecayFloor (0.25):
          // like: 0.40 * (1/3) * (0.25 / 1.25) = 0.026666667
          // dislike: 0.40 * (1/3) * (-0.50 / 1.50) = -0.044444444
          expect(
            like730.tagAffinities['t_exp']!.explicitContribution,
            closeTo(like365.tagAffinities['t_exp']!.explicitContribution, 1e-9),
          );
          expect(
            dislike730.tagAffinities['t_exp']!.explicitContribution,
            closeTo(
              dislike365.tagAffinities['t_exp']!.explicitContribution,
              1e-9,
            ),
          );

          final read730 = engine.buildProfile(
            readingHistory: <TagReadingRecord>[
              TagReadingRecord(
                workId: 2,
                tags: const <String>['t_imp'],
                lastPage: 20,
                totalPages: 20,
                isFinished: true,
                viewedAt: baseTime.subtract(const Duration(days: 730)),
              ),
            ],
            referenceTime: baseTime,
          );
          expect(
            like730.affinityOf('t_exp'),
            greaterThan(read730.affinityOf('t_imp')),
          );
        },
      );

      test(
        '50-work favorite folder spanning 40 tags gives 30%-frequency tag a folderContribution that outranks casual reads and respects 0.25 folderWeight',
        () {
          final folderItems = <TagFolderRecord>[
            for (var i = 1; i <= 50; i++)
              TagFolderRecord(
                workId: i,
                tags: <String>[
                  if (i <= 15) 'fav_core',
                  'tag_${i % 40}',
                  'tag_${(i + 7) % 40}',
                  'tag_${(i + 19) % 40}',
                ],
                capturedAt: baseTime,
              ),
          ];
          final readingHistory = <TagReadingRecord>[
            for (var i = 101; i <= 103; i++)
              TagReadingRecord(
                workId: i,
                tags: const <String>['casual_read'],
                lastPage: 20,
                totalPages: 20,
                isFinished: true,
                viewedAt: baseTime,
              ),
          ];

          final profile = engine.buildProfile(
            folderItems: folderItems,
            readingHistory: readingHistory,
            referenceTime: baseTime,
          );

          final favCore = profile.tagAffinities['fav_core']!;
          final casual = profile.tagAffinities['casual_read']!;
          expect(
            favCore.folderContribution,
            greaterThan(casual.implicitContribution),
          );
          expect(favCore.score, greaterThan(casual.score));
          expect(favCore.folderContribution, lessThanOrEqualTo(0.25));
        },
      );
    },
  );
}
