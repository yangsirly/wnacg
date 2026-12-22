import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';

ComicSimple _comic(int id) => ComicSimple(
  id: id,
  cover: 'https://example.invalid/$id.jpg',
  title: 'Work $id',
  favouriteId: 0,
);

TagPreferenceProfile _profile(Map<String, double> scores) {
  final affinities = <String, TagAffinity>{
    for (final entry in scores.entries)
      entry.key: TagAffinity(
        canonicalTag: entry.key,
        displayTag: entry.key,
        score: entry.value,
        explicitContribution: entry.value,
        folderContribution: 0,
        importedContribution: 0,
        implicitContribution: 0,
      ),
  };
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
      explicitReliability: 1,
      folderReliability: 1,
      implicitReliability: 1,
    ),
    referenceTime: DateTime.utc(2026, 12, 22),
  );
}

void main() {
  group('positive-tag diversity under scarcity', () {
    test('alternative strong routes rescue shared multi-tag works from a dominant cap', () {
      final profile = _profile(<String, double>{
        'dominant': 0.95,
        'route-a': 0.70,
        'route-b': 0.66,
      });
      final byTag = <String, List<ComicSimple>>{
        'dominant': <ComicSimple>[
          for (var id = 1; id <= 12; id++) _comic(id),
          _comic(101),
          _comic(102),
          _comic(103),
          _comic(104),
        ],
        'route-a': <ComicSimple>[
          _comic(101), _comic(102), _comic(201), _comic(202), _comic(203),
        ],
        'route-b': <ComicSimple>[
          _comic(103), _comic(104), _comic(301), _comic(302), _comic(303),
        ],
      };

      final picks = rankWidePicks(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{},
        limit: 12,
        maxPerTag: 2,
      );
      final ids = picks.map((pick) => pick.comic.id).toList();
      expect(ids.length, 12);
      expect(ids.toSet().length, ids.length);
      expect(ids, containsAll(<int>[201, 202, 301, 302]));
      expect(picks.any((pick) => pick.matchedTags.length > 1), isTrue);

      final again = rankWidePicks(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{},
        limit: 12,
        maxPerTag: 2,
      );
      expect(again.map((pick) => pick.comic.id).toList(), ids);
    });

    test('a ubiquitous label is not treated as the only diversity route', () {
      final profile = _profile(<String, double>{
        'metadata': 0.98,
        'slice-a': 0.72,
        'slice-b': 0.68,
        'slice-c': 0.64,
      });
      final byTag = <String, List<ComicSimple>>{
        'metadata': <ComicSimple>[
          for (var id = 1; id <= 12; id++) _comic(id),
          _comic(101), _comic(102), _comic(201), _comic(202), _comic(301), _comic(302),
        ],
        'slice-a': <ComicSimple>[_comic(1), _comic(2), _comic(101), _comic(102)],
        'slice-b': <ComicSimple>[_comic(3), _comic(4), _comic(201), _comic(202)],
        'slice-c': <ComicSimple>[_comic(5), _comic(6), _comic(301), _comic(302)],
      };

      final picks = rankWidePicks(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{},
        limit: 9,
        maxPerTag: 2,
      );
      expect(picks, hasLength(9));
      expect(picks.map((pick) => pick.comic.id), containsAll(<int>[101, 201, 301]));
    });

    test('single-taste and sparse pools relax caps rather than truncating', () {
      final profile = _profile(const <String, double>{'one': 0.8});
      final picks = rankWidePicks(
        profile: profile,
        byTag: <String, List<ComicSimple>>{
          'one': <ComicSimple>[for (var id = 1; id <= 7; id++) _comic(id)],
        },
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{},
        limit: 7,
        maxPerTag: 2,
      );
      expect(picks.map((pick) => pick.comic.id), <int>[1, 2, 3, 4, 5, 6, 7]);
    });

    test('later batches account for already-visible route exposure', () {
      final profile = _profile(const <String, double>{
        'dominant': 0.9,
        'alternate': 0.65,
      });
      final prior = <DiscoveryPick>[
        for (var id = 1; id <= 4; id++)
          DiscoveryPick(
            comic: _comic(id),
            matchedTags: const <String>['dominant'],
            score: 0.9,
          ),
      ];
      final picks = rankWidePicks(
        profile: profile,
        byTag: <String, List<ComicSimple>>{
          'dominant': <ComicSimple>[_comic(10), _comic(11)],
          'alternate': <ComicSimple>[_comic(20), _comic(21)],
        },
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{},
        priorPicks: prior,
        limit: 4,
        maxPerTag: 2,
      );
      expect(picks.map((pick) => pick.comic.id).toList(), <int>[20, 21, 10, 11]);
    });
  });
}
