import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';

ComicSimple _comic(int id, {DateTime? listedDate}) => ComicSimple(
  id: id,
  cover: 'https://example.invalid/c/$id.jpg',
  title: 'Work $id',
  favouriteId: 0,
  listedDate: listedDate,
);

TagPreferenceProfile _profileWith(Map<String, double> scores) {
  final affinities = <String, TagAffinity>{};
  for (final entry in scores.entries) {
    affinities[entry.key] = TagAffinity(
      canonicalTag: entry.key,
      displayTag: entry.key,
      score: entry.value,
      explicitContribution: entry.value,
      folderContribution: 0.0,
      importedContribution: 0.0,
      implicitContribution: 0.0,
    );
  }
  return TagPreferenceProfile(
    tagAffinities: affinities,
    excludedTags: const <String>{},
    orderedTags: scores.keys.toList(growable: false),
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
      explicitReliability: 1.0,
      folderReliability: 1.0,
      implicitReliability: 1.0,
    ),
    referenceTime: DateTime.utc(2026, 12, 17),
  );
}

/// Six strong positive works (unique tags so diversity never reorders them)
/// with December 2026 listing labels, plus one newer deep work and one much
/// older deep work. The older deep work has the higher ID and slightly lower
/// score so promotion cannot be explained by ID or score ordering.
({
  TagPreferenceProfile profile,
  Map<String, List<ComicSimple>> byTag,
  Map<String, int> ids,
})
_fixture({
  DateTime? olderDeepDate,
  DateTime? newerDeepDate,
  double olderDeepScore = 0.55,
  double newerDeepScore = 0.60,
}) {
  final profile = _profileWith(<String, double>{
    't0': 0.90,
    't1': 0.85,
    't2': 0.80,
    't3': 0.75,
    't4': 0.70,
    't5': 0.65,
    't6': newerDeepScore,
    't7': olderDeepScore,
  });
  final byTag = <String, List<ComicSimple>>{
    't0': <ComicSimple>[_comic(101, listedDate: DateTime.utc(2026, 12, 1))],
    't1': <ComicSimple>[_comic(102, listedDate: DateTime.utc(2026, 12, 2))],
    't2': <ComicSimple>[_comic(103, listedDate: DateTime.utc(2026, 11, 3))],
    't3': <ComicSimple>[_comic(104, listedDate: DateTime.utc(2026, 10, 4))],
    't4': <ComicSimple>[_comic(105, listedDate: DateTime.utc(2026, 9, 5))],
    't5': <ComicSimple>[_comic(106, listedDate: DateTime.utc(2026, 8, 6))],
    't6': <ComicSimple>[_comic(20, listedDate: newerDeepDate)],
    't7': <ComicSimple>[_comic(900, listedDate: olderDeepDate)],
  };
  return (
    profile: profile,
    byTag: byTag,
    ids: <String, int>{'newerDeep': 20, 'olderDeep': 900},
  );
}

void main() {
  group('rankWidePicks listed-date deep promotion', () {
    test('prefers a genuinely older dated positive deep work, not by ID', () {
      final fixture = _fixture(
        olderDeepDate: DateTime.utc(2020, 1, 15),
        newerDeepDate: DateTime.utc(2026, 11, 1),
      );
      const deeperIds = <int>{20, 900};
      final picks = rankWidePicks(
        profile: fixture.profile,
        byTag: fixture.byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: deeperIds,
        limit: 10,
      );
      final again = rankWidePicks(
        profile: fixture.profile,
        byTag: fixture.byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: deeperIds,
        limit: 10,
      );

      expect(picks.length, lessThanOrEqualTo(10));
      final ids = picks.map((p) => p.comic.id).toList();
      expect(ids, again.map((p) => p.comic.id).toList());
      expect(ids.toSet().length, ids.length);
      expect(ids.take(5).toList(), <int>[101, 102, 103, 104, 105]);
      expect(ids[5], fixture.ids['olderDeep']);
      expect(ids[6], 106);
      expect(ids.indexOf(fixture.ids['newerDeep']!), greaterThan(6));
      expect(picks[5].comic.listedDate, DateTime.utc(2020, 1, 15));
    });

    test('uses tiered calendar months: 3m+ qualifies, <3m falls back', () {
      final classic = _fixture(
        olderDeepDate: DateTime.utc(2024, 12, 1),
        newerDeepDate: DateTime.utc(2026, 11, 1),
      );
      final classicPicks = rankWidePicks(
        profile: classic.profile,
        byTag: classic.byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{20, 900},
        limit: 10,
      );
      expect(classicPicks[5].comic.id, classic.ids['olderDeep']);

      // 23 months old now qualifies in the 12-23m tier over a 1-month deep work.
      final midTier = _fixture(
        olderDeepDate: DateTime.utc(2025, 1, 1),
        newerDeepDate: DateTime.utc(2026, 11, 1),
      );
      final midTierPicks = rankWidePicks(
        profile: midTier.profile,
        byTag: midTier.byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{20, 900},
        limit: 10,
      );
      expect(midTierPicks[5].comic.id, midTier.ids['olderDeep']);

      // Under 3 months (2 months) falls back to higher-scoring bestDeep.
      final tooRecent = _fixture(
        olderDeepDate: DateTime.utc(2026, 10, 1),
        newerDeepDate: DateTime.utc(2026, 11, 1),
      );
      final tooRecentPicks = rankWidePicks(
        profile: tooRecent.profile,
        byTag: tooRecent.byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{20, 900},
        limit: 10,
      );
      expect(tooRecentPicks[5].comic.id, tooRecent.ids['newerDeep']);
      expect(
        tooRecentPicks.indexOf(
          tooRecentPicks.firstWhere(
            (p) => p.comic.id == tooRecent.ids['olderDeep'],
          ),
        ),
        greaterThan(5),
      );
    });

    test('keeps previous fallback when dates are missing or unlabeled', () {
      final undated = _fixture();
      final undatedPicks = rankWidePicks(
        profile: undated.profile,
        byTag: undated.byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{20, 900},
        limit: 10,
      );
      expect(undatedPicks[5].comic.id, undated.ids['newerDeep']);

      final olderUnlabeled = _fixture(
        olderDeepDate: null,
        newerDeepDate: DateTime.utc(2026, 11, 1),
      );
      final unlabeledPicks = rankWidePicks(
        profile: olderUnlabeled.profile,
        byTag: olderUnlabeled.byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{20, 900},
        limit: 10,
      );
      expect(unlabeledPicks[5].comic.id, olderUnlabeled.ids['newerDeep']);

      final undatedPositives = _profileWith(<String, double>{
        't0': 0.90,
        't1': 0.85,
        't2': 0.80,
        't3': 0.75,
        't4': 0.70,
        't5': 0.65,
        't6': 0.60,
        't7': 0.55,
      });
      final noDatedPicks = rankWidePicks(
        profile: undatedPositives,
        byTag: <String, List<ComicSimple>>{
          't0': <ComicSimple>[_comic(101)],
          't1': <ComicSimple>[_comic(102)],
          't2': <ComicSimple>[_comic(103)],
          't3': <ComicSimple>[_comic(104)],
          't4': <ComicSimple>[_comic(105)],
          't5': <ComicSimple>[_comic(106)],
          't6': <ComicSimple>[_comic(20, listedDate: DateTime.utc(2012, 8, 1))],
          't7': <ComicSimple>[
            _comic(900, listedDate: DateTime.utc(2012, 7, 1)),
          ],
        },
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{20, 900},
        limit: 10,
      );
      expect(noDatedPicks[5].comic.id, 20);
    });

    test('relevance floor blocks marginal old matches from displacing strong '
        'results', () {
      final fixture = _fixture(
        olderDeepDate: DateTime.utc(2012, 7, 1),
        newerDeepDate: DateTime.utc(2026, 11, 1),
        olderDeepScore: 0.40,
      );
      final picks = rankWidePicks(
        profile: fixture.profile,
        byTag: fixture.byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{20, 900},
        limit: 10,
      );
      expect(picks[5].comic.id, fixture.ids['newerDeep']);
      expect(
        picks.indexOf(
          picks.firstWhere((p) => p.comic.id == fixture.ids['olderDeep']),
        ),
        greaterThan(5),
      );
    });

    test('never promotes weak, non-positive, excluded, or unknown works', () {
      final profile = _profileWith(<String, double>{
        't0': 0.90,
        't1': 0.85,
        't2': 0.80,
        't3': 0.75,
        't4': 0.70,
        't5': 0.65,
        't6': 0.60,
        't7': 0.55,
        'n0': -0.80,
      });
      final byTag = <String, List<ComicSimple>>{
        't0': <ComicSimple>[_comic(101, listedDate: DateTime.utc(2026, 12, 1))],
        't1': <ComicSimple>[_comic(102, listedDate: DateTime.utc(2026, 12, 2))],
        't2': <ComicSimple>[_comic(103, listedDate: DateTime.utc(2026, 11, 3))],
        't3': <ComicSimple>[_comic(104, listedDate: DateTime.utc(2026, 10, 4))],
        't4': <ComicSimple>[_comic(105, listedDate: DateTime.utc(2026, 9, 5))],
        't5': <ComicSimple>[_comic(106, listedDate: DateTime.utc(2026, 8, 6))],
        't6': <ComicSimple>[_comic(20, listedDate: DateTime.utc(2025, 12, 1))],
        't7': <ComicSimple>[_comic(900, listedDate: DateTime.utc(2012, 7, 1))],
        'n0': <ComicSimple>[_comic(600, listedDate: DateTime.utc(2010, 1, 1))],
        'unknown': <ComicSimple>[
          _comic(700, listedDate: DateTime.utc(2010, 1, 1)),
        ],
      };

      final excluded = rankWidePicks(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{900},
        seenIds: const <int>{},
        deeperIds: const <int>{20, 600, 700, 900},
        limit: 12,
      );
      final excludedIds = excluded.map((p) => p.comic.id).toList();
      expect(excludedIds, isNot(contains(900)));
      expect(excluded[5].comic.id, 20);
      expect(excludedIds.take(5).toList(), <int>[101, 102, 103, 104, 105]);
      expect(excludedIds, isNot(contains(600)));
      expect(excludedIds, isNot(contains(700)));

      // With no positive deep work at all, old non-positive deep labels must
      // still leave the general order untouched and remain filtered out.
      final noPositiveDeep = rankWidePicks(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{900},
        seenIds: const <int>{},
        deeperIds: const <int>{600, 700},
        limit: 12,
      );
      final ids = noPositiveDeep.map((p) => p.comic.id).toList();
      expect(ids.take(6).toList(), <int>[101, 102, 103, 104, 105, 106]);
      expect(ids, isNot(contains(600)));
      expect(ids, isNot(contains(700)));
    });

    test('does not overpromote when a positive deep work is already early', () {
      final fixture = _fixture(
        olderDeepDate: DateTime.utc(2014, 3, 1),
        newerDeepDate: DateTime.utc(2026, 11, 1),
      );
      final picks = rankWidePicks(
        profile: fixture.profile,
        byTag: fixture.byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        // 101 is the top-scored positive work and is already within the first
        // six by natural order.
        deeperIds: const <int>{101, 20, 900},
        limit: 10,
      );
      final ids = picks.map((p) => p.comic.id).toList();
      expect(ids.take(6).toList(), <int>[101, 102, 103, 104, 105, 106]);
      expect(ids.indexOf(fixture.ids['olderDeep']!), greaterThan(5));
    });

    test(
      '2 selected recent page-2 works with age tier 0 do not block a qualified 24-month classic',
      () {
        final profile = _profileWith(<String, double>{
          for (var i = 0; i < 14; i++) 't$i': 0.95 - i * 0.03,
        });
        final byTag = <String, List<ComicSimple>>{
          // Two recent page-2 works (age tier 0) naturally rank at slots 0 and 6.
          't0': <ComicSimple>[
            _comic(201, listedDate: DateTime.utc(2026, 12, 10)),
          ],
          't1': <ComicSimple>[
            _comic(101, listedDate: DateTime.utc(2026, 12, 9)),
          ],
          't2': <ComicSimple>[
            _comic(102, listedDate: DateTime.utc(2026, 12, 8)),
          ],
          't3': <ComicSimple>[
            _comic(103, listedDate: DateTime.utc(2026, 12, 7)),
          ],
          't4': <ComicSimple>[
            _comic(104, listedDate: DateTime.utc(2026, 12, 6)),
          ],
          't5': <ComicSimple>[
            _comic(105, listedDate: DateTime.utc(2026, 12, 5)),
          ],
          't6': <ComicSimple>[
            _comic(202, listedDate: DateTime.utc(2026, 12, 4)),
          ],
          't7': <ComicSimple>[
            _comic(106, listedDate: DateTime.utc(2026, 12, 3)),
          ],
          't8': <ComicSimple>[
            _comic(107, listedDate: DateTime.utc(2026, 12, 2)),
          ],
          't9': <ComicSimple>[
            _comic(108, listedDate: DateTime.utc(2026, 12, 1)),
          ],
          't10': <ComicSimple>[
            _comic(109, listedDate: DateTime.utc(2026, 11, 25)),
          ],
          't11': <ComicSimple>[
            _comic(110, listedDate: DateTime.utc(2026, 11, 20)),
          ],
          't12': <ComicSimple>[
            _comic(111, listedDate: DateTime.utc(2026, 11, 15)),
          ],
          // Qualified 24-month classic (score 0.56 >= 0.95 * 0.5 = 0.475)
          't13': <ComicSimple>[
            _comic(999, listedDate: DateTime.utc(2024, 6, 1)),
          ],
        };

        final picks = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{201, 202, 999},
          limit: 12,
        );

        final ids = picks.map((p) => p.comic.id).toList();
        expect(ids, hasLength(12));
        expect(ids, contains(201));
        expect(ids, contains(202));
        expect(ids, contains(999));
        expect(ids[11], 999);
      },
    );
  });
}
