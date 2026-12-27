import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/creator_watch.dart';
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

TagPreferenceProfile _coldOrderedProfile({
  required List<String> orderedTags,
  Set<String> excludedTags = const <String>{},
  Map<String, TagAffinity> tagAffinities = const <String, TagAffinity>{},
}) {
  return TagPreferenceProfile(
    tagAffinities: tagAffinities,
    excludedTags: excludedTags,
    orderedTags: orderedTags,
    resolvedWorkSources: const <int, TagSignalSource>{},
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
      explicitReliability: 0.0,
      folderReliability: 0.0,
      implicitReliability: 0.0,
    ),
    referenceTime: DateTime.utc(2026, 12, 27),
  );
}

TagPreferenceProfile _profileWith(Map<String, double> scores) {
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
    excludedTags: const <String>{},
    orderedTags: scores.keys.toList(growable: false),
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
    referenceTime: DateTime.utc(2026, 12, 27),
  );
}

void main() {
  group('Solution 1: Unified ordered-tag fallback scoring', () {
    test(
      'computeOrderedTagFallbackWeight stays below 1 opened read and returns 0.0 for excluded or explicitly disliked tags',
      () {
        final rank0 = computeOrderedTagFallbackWeight(0);
        final rank1 = computeOrderedTagFallbackWeight(1);
        final rank4 = computeOrderedTagFallbackWeight(4);
        expect(rank0, closeTo(0.002, 1e-9));
        expect(rank0, lessThan(0.003));
        expect(rank1, lessThan(rank0));
        expect(rank4, lessThan(rank1));
        expect(computeOrderedTagFallbackWeight(null), 0.0);
        expect(computeOrderedTagFallbackWeight(-1), 0.0);
        expect(computeOrderedTagFallbackWeight(0, isExcluded: true), 0.0);
        expect(
          computeOrderedTagFallbackWeight(0, explicitContribution: -0.05),
          0.0,
        );
      },
    );

    test(
      'cold-start orderedTags profile produces matching Stage-1 and Stage-2 base scores, retains picks with filterLowScore, and receives favorite/creator boosts',
      () async {
        final now = DateTime.utc(2026, 12, 27);
        final profile = _coldOrderedProfile(
          orderedTags: const <String>['alpha', 'beta', 'disliked_zero', 'ban'],
          excludedTags: const <String>{'ban'},
          tagAffinities: const <String, TagAffinity>{
            'disliked_zero': TagAffinity(
              canonicalTag: 'disliked_zero',
              displayTag: 'disliked_zero',
              score: 0.0,
              explicitContribution: -0.10,
              folderContribution: 0.10,
              importedContribution: 0.0,
              implicitContribution: 0.0,
            ),
          },
        );
        const tagMaxPages = <String, int>{'alpha': 200, 'beta': 10};
        final workTags = <int, List<String>>{
          101: const <String>['alpha'],
          102: const <String>['alpha', 'beta'],
          103: const <String>['beta'],
          104: const <String>['disliked_zero'],
          105: const <String>['alpha', 'ban'],
        };

        final byTag = <String, List<ComicSimple>>{};
        for (final entry in workTags.entries) {
          for (final tag in entry.value) {
            byTag
                .putIfAbsent(tag, () => <ComicSimple>[])
                .add(
                  _comic(
                    entry.key,
                    listedDate: now.subtract(const Duration(days: 120)),
                    title: entry.key == 103
                        ? '[WatchedArtist] Work 103'
                        : 'Work ${entry.key}',
                  ),
                );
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
        // Excluded work 105 is omitted; disliked_zero work 104 scores 0.0.
        expect(stage1Scores.containsKey(105), isFalse);
        expect(stage1Scores[104], 0.0);
        expect(stage1Scores[101]!, greaterThan(0.0));
        expect(stage1Scores[102]!, greaterThan(stage1Scores[101]!));
        expect(stage1Scores[103]!, greaterThan(0.0));

        // Stage-2 without favorite scaling: exact base-score parity and
        // filterLowScore: true retains all 3 positive cold-start picks while
        // gating out 104 (0.0) and excluding 105.
        final stage2Plain = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: stage1,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (id) async => workTags[id] ?? const <String>[],
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          filterLowScore: true,
          tagMaxPages: tagMaxPages,
        );
        expect(
          stage2Plain.picks.map((p) => p.comic.id).toSet(),
          equals(<int>{101, 102, 103}),
        );
        for (final pick in stage2Plain.picks) {
          expect(pick.score, closeTo(stage1Scores[pick.comic.id]!, 1e-12));
        }

        // Stage-2 with favorite scaling + creator boost applies both to
        // positive cold-start picks.
        final stage2Enhanced = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: stage1,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (id) async => workTags[id] ?? const <String>[],
          metadataLoader: (id) async => ComicDetailMetadata(
            tags: workTags[id] ?? const <String>[],
            favoriteCount: id == 101 ? 3000 : 100,
          ),
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: true,
          applyTagRarity: false,
          filterLowScore: true,
          tagMaxPages: tagMaxPages,
          watchedArtists: <WatchedArtist>[WatchedArtist(name: 'WatchedArtist')],
        );
        final pick101 = stage2Enhanced.picks.firstWhere(
          (p) => p.comic.id == 101,
        );
        final pick103 = stage2Enhanced.picks.firstWhere(
          (p) => p.comic.id == 103,
        );
        expect(pick101.score, greaterThan(stage1Scores[101]!));
        expect(pick103.matchedCreators, contains('WatchedArtist'));
        expect(stage2Enhanced.picks.first.comic.id, 103);
      },
    );

    test(
      'WideDiscoverySession skips older-stratum probes when >=2 unseen older works match profile.orderedTags',
      () async {
        final now = DateTime.now().toUtc();
        final olderDate = now.subtract(const Duration(days: 200));
        final profile = _coldOrderedProfile(
          orderedTags: const <String>['alpha', 'beta', 'gamma'],
        );
        final session = WideDiscoverySession(profile: profile, seed: 5);
        final calls = <({String tag, int page})>[];

        await session.load(
          (tag, page) async {
            calls.add((tag: tag, page: page));
            final baseId = tag == 'alpha' ? 100 : (tag == 'beta' ? 200 : 300);
            return FetchComicResult(
              comics: <ComicSimple>[
                _comic(
                  baseId + 1,
                  listedDate: now.subtract(const Duration(days: 1)),
                ),
                _comic(baseId + 2, listedDate: olderDate),
              ],
              currentPage: page,
              maxPage: 50,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          olderStratumDelay: Duration.zero,
        );

        // Only the 3 initial page-1 tag requests should run; zero older-stratum
        // probe requests are needed because unseen older works already match
        // profile.orderedTags.
        expect(calls.length, 3);
        expect(calls.every((c) => c.page == 1), isTrue);
      },
    );
  });

  group('Solution 2: Unified older stratum & score-ordered enrich targets', () {
    test(
      '10-month watched-artist pick and 18-month multi-tag classic beat a lower-scoring 25-month single-tag work for promoted slots 5 and 11',
      () {
        final profile = _profileWith(<String, double>{
          for (var i = 0; i < 12; i++) 'fresh_$i': 0.95 - i * 0.01,
          'classic_a': 0.36,
          'classic_b': 0.34,
          'weak_25m':
              0.50, // >= 0.95 * 0.5 = 0.475 floor, but lower than 10m/18m
        });
        final byTag = <String, List<ComicSimple>>{
          for (var i = 0; i < 12; i++)
            'fresh_$i': <ComicSimple>[
              _comic(100 + i, listedDate: DateTime.utc(2026, 12, 20 - i)),
            ],
          // 10-month watched-artist work (0.36 + 0.35 creator boost = 0.71)
          // and 18-month multi-tag work ((0.36 + 0.34) * 1.075 = 0.7525)
          'classic_a': <ComicSimple>[
            _comic(
              201,
              listedDate: DateTime.utc(2026, 2, 10),
              title: '[FavArtist] Ten Month Gem',
            ),
            _comic(202, listedDate: DateTime.utc(2025, 6, 10)),
          ],
          'classic_b': <ComicSimple>[
            _comic(202, listedDate: DateTime.utc(2025, 6, 10)),
          ],
          // 25-month single-tag work (score 0.50)
          'weak_25m': <ComicSimple>[
            _comic(203, listedDate: DateTime.utc(2024, 11, 1)),
          ],
        };

        final picks = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{201, 202, 203},
          watchedArtists: <WatchedArtist>[WatchedArtist(name: 'FavArtist')],
          limit: 12,
        );

        final ids = picks.map((p) => p.comic.id).toList();
        // 18-month multi-tag (0.7525) wins slot 5 over 25-month weak (0.50).
        expect(ids[5], 202);
        expect(ids, isNot(contains(203)));

        // When only 10-month watched-artist (0.71) and 25-month weak (0.50)
        // compete, the 10-month watched-artist work wins slot 5.
        final picksWatchedVs25m = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{202},
          seenIds: const <int>{},
          deeperIds: const <int>{201, 203},
          watchedArtists: <WatchedArtist>[WatchedArtist(name: 'FavArtist')],
          limit: 12,
        );
        expect(picksWatchedVs25m[5].comic.id, 201);

        // When slot 0 already contains a recent deep work (tier 0), slot 11
        // promotes the highest-scoring older work (202), not weak 25-month 203.
        final picksSlot11 = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{100, 201, 202, 203},
          watchedArtists: <WatchedArtist>[WatchedArtist(name: 'FavArtist')],
          limit: 12,
        );
        expect(picksSlot11[11].comic.id, 202);
      },
    );

    test(
      'selectEnrichTargets queues highest-scoring older uncached candidates first and breaks ties by coarse order',
      () {
        final now = DateTime.utc(2026, 12, 27);
        final targets = <DiscoveryPick>[
          for (var i = 1; i <= 4; i++)
            DiscoveryPick(
              comic: _comic(i, listedDate: now.subtract(Duration(days: i))),
              matchedTags: const <String>['fresh'],
              score: 1.0,
            ),
          // Older candidates in ascending score order in coarsePicks:
          DiscoveryPick(
            comic: _comic(
              11,
              listedDate: now.subtract(const Duration(days: 800)),
            ),
            matchedTags: const <String>['old'],
            score: 0.25,
          ),
          DiscoveryPick(
            comic: _comic(
              12,
              listedDate: now.subtract(const Duration(days: 500)),
            ),
            matchedTags: const <String>['old'],
            score: 0.80,
          ),
          DiscoveryPick(
            comic: _comic(
              13,
              listedDate: now.subtract(const Duration(days: 300)),
            ),
            matchedTags: const <String>['old'],
            score: 0.80,
          ),
          DiscoveryPick(
            comic: _comic(
              14,
              listedDate: now.subtract(const Duration(days: 150)),
            ),
            matchedTags: const <String>['old'],
            score: 0.95,
          ),
        ];

        final selected = selectEnrichTargets(
          uncachedTargets: targets,
          budget: 6,
          nowUtc: now,
        );
        // Budget 6 with 0.35 older ratio -> floor(2.1) = 2 older targets:
        // must pick 14 (0.95) and 12 (0.80, earlier coarse index than 13).
        final selectedOlderIds = selected
            .where((p) => p.comic.id >= 10)
            .map((p) => p.comic.id)
            .toList();
        expect(selectedOlderIds, equals(<int>[14, 12]));
      },
    );
  });

  group('Solution 3: Asymmetric favorite lift & base-score older floors', () {
    test(
      'asymmetric favorite curve dampens day-0 boost, keeps 730d/150-fav near-neutral and 29m/111-fav >= 0.90x, and preserves standout lift',
      () {
        final now = DateTime.utc(2026, 12, 27);
        final day0Fav50 = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: 50,
          listedDate: now,
          nowUtc: now,
        );
        final old730Fav150 = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: 150,
          listedDate: now.subtract(const Duration(days: 730)),
          nowUtc: now,
        );
        final old29mFav111 = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: 111,
          listedDate: now.subtract(const Duration(days: 891)),
          nowUtc: now,
        );
        final standoutOld = computeAgeAdjustedFavoriteQualityFactor(
          favoriteCount: 1500,
          listedDate: now.subtract(const Duration(days: 891)),
          nowUtc: now,
        );

        // Day-0 with 50 fav gets only a modest dampened boost, well below the
        // old 1.44x relative advantage over 730d/150-fav.
        expect(day0Fav50, greaterThan(1.0));
        expect(day0Fav50, lessThan(1.06));
        expect(old730Fav150, greaterThanOrEqualTo(0.98));
        expect(day0Fav50 / old730Fav150, lessThan(1.10));

        // 29-month work with 111 favorites stays well above the 0.90x floor.
        expect(old29mFav111, greaterThanOrEqualTo(0.95));

        // Standout older classic still earns a clear bounded upward lift.
        expect(standoutOld, greaterThan(1.25));
        expect(standoutOld, lessThanOrEqualTo(1.45));
      },
    );

    test(
      'Stage-1 and Stage-2 older-stratum floor eligibility is invariant to favorite-boosted day-0 uploads and favorite-penalized older works',
      () async {
        final now = DateTime.now().toUtc();
        // Base scores: strongest single-tag = 1.00 -> base older floor = 0.50.
        // Older niche work has base score 0.52 (>= 0.50 floor).
        // With favorite scaling:
        // - day-0 fresh work with 5000 fav gets boosted (> 1.10x -> adjusted > 1.10).
        //   Under the old favorite-adjusted floor, floor would rise to > 0.55.
        // - 730d older niche work with 10 fav gets 0.90x -> adjusted 0.468 (< 0.50).
        // With base-score older floors, 0.52 >= 0.50 still qualifies in both
        // Stage-1 and Stage-2!
        final profile = _profileWith(<String, double>{
          't0': 1.00,
          't1': 0.95,
          't2': 0.90,
          't3': 0.85,
          't4': 0.80,
          't5': 0.75,
          'older_niche': 0.52,
        });
        final byTag = <String, List<ComicSimple>>{
          't0': <ComicSimple>[_comic(101, listedDate: now)],
          't1': <ComicSimple>[
            _comic(102, listedDate: now.subtract(const Duration(days: 1))),
          ],
          't2': <ComicSimple>[
            _comic(103, listedDate: now.subtract(const Duration(days: 2))),
          ],
          't3': <ComicSimple>[
            _comic(104, listedDate: now.subtract(const Duration(days: 3))),
          ],
          't4': <ComicSimple>[
            _comic(105, listedDate: now.subtract(const Duration(days: 4))),
          ],
          't5': <ComicSimple>[
            _comic(106, listedDate: now.subtract(const Duration(days: 5))),
          ],
          'older_niche': <ComicSimple>[
            _comic(900, listedDate: now.subtract(const Duration(days: 730))),
          ],
        };
        const favCounts = <int, int>{101: 5000, 900: 10};

        // Stage-1: rankWidePicks promotes 900 into slot 5.
        final stage1 = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{900},
          resolvedFavoriteCountById: favCounts,
          nowUtc: now,
          limit: 7,
        );
        expect(stage1[5].comic.id, 900);

        // Stage-2: enrichAndRerankDiscoveryPicks also qualifies 900 for the
        // periodic older-stratum slot (slot 5) despite favorite scaling.
        final coarse = <DiscoveryPick>[
          for (var i = 0; i < 6; i++)
            DiscoveryPick(
              comic: byTag['t$i']!.single,
              matchedTags: <String>['t$i'],
              score: 1.00 - i * 0.05,
            ),
          DiscoveryPick(
            comic: byTag['older_niche']!.single,
            matchedTags: const <String>['older_niche'],
            score: 0.52,
          ),
        ];
        final stage2 = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (id) async => id == 900
              ? const <String>['older_niche']
              : <String>['t${id - 101}'],
          metadataLoader: (id) async => ComicDetailMetadata(
            tags: id == 900
                ? const <String>['older_niche']
                : <String>['t${id - 101}'],
            favoriteCount: favCounts[id],
          ),
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: true,
          applyTagRarity: false,
          filterLowScore: false,
        );
        expect(stage2.picks.take(6).map((p) => p.comic.id), contains(900));
      },
    );
  });
}
