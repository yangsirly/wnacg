import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';

ComicSimple _comic(int id) => ComicSimple(
      id: id,
      cover: 'https://example.invalid/$id.jpg',
      title: 'Synthetic work $id',
      favouriteId: 0,
    );

TagPreferenceProfile _profile(Map<String, double> scores) {
  return TagPreferenceProfile(
    tagAffinities: <String, TagAffinity>{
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
    },
    excludedTags: const <String>{},
    orderedTags: scores.keys.toList(growable: false),
    resolvedWorkSources: const <int, TagSignalSource>{},
    channelStats: const TagChannelStats(
      explicitWorkCount: 48,
      folderWorkCount: 0,
      implicitWorkCount: 0,
      importedTagCount: 4,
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
  group('tag exposure diversity', () {
    final profile = _profile(<String, double>{
      'dominant': 0.98,
      'route-a': 0.74,
      'route-b': 0.71,
      'route-c': 0.68,
    });

    final byTag = <String, List<ComicSimple>>{
      // The dominant label is present on only one quarter of the pool, but
      // overlaps every route so source-only counting would hide exposure.
      'dominant': <ComicSimple>[for (var id = 1; id <= 12; id++) _comic(id)],
      'route-a': <ComicSimple>[
        for (var id = 1; id <= 4; id++) _comic(id),
        for (var id = 13; id <= 24; id++) _comic(id),
      ],
      'route-b': <ComicSimple>[
        for (var id = 5; id <= 8; id++) _comic(id),
        for (var id = 25; id <= 36; id++) _comic(id),
      ],
      'route-c': <ComicSimple>[
        for (var id = 9; id <= 12; id++) _comic(id),
        for (var id = 37; id <= 48; id++) _comic(id),
      ],
    };

    test('mixDiscovery limits repeated dominant exposure across all matched tags', () {
      final picks = mixDiscovery(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        limit: 18,
        maxPerTag: 6,
      );

      expect(picks, hasLength(18));
      expect(picks.map((pick) => pick.comic.id).toSet(), hasLength(18));
      final dominantExposure = picks
          .where((pick) => pick.matchedTags.contains('dominant'))
          .length;
      expect(dominantExposure, lessThanOrEqualTo(6));
      for (final route in <String>['route-a', 'route-b', 'route-c']) {
        expect(
          picks.where((pick) => pick.matchedTags.contains(route)).length,
          greaterThanOrEqualTo(3),
        );
      }
    });

    test('wide ranking keeps alternatives and honors prior batch exposure', () {
      final prior = <DiscoveryPick>[
        for (var id = 1; id <= 4; id++)
          DiscoveryPick(
            comic: _comic(id),
            matchedTags: const <String>['dominant', 'route-a'],
            score: 0.9,
          ),
      ];
      final picks = rankWidePicks(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{},
        priorSeenIds: const <int>{1, 2, 3, 4},
        priorPicks: prior,
        limit: 12,
        maxPerTag: 8,
      );

      expect(picks, hasLength(12));
      expect(picks.map((pick) => pick.comic.id).toSet(), hasLength(12));
      expect(
        picks.map((pick) => pick.comic.id),
        everyElement(isNot(isIn(const <int>{1, 2, 3, 4}))),
      );
      expect(
        picks.where((pick) => pick.matchedTags.contains('dominant')).length,
        lessThanOrEqualTo(4),
      );
      expect(
        picks.any((pick) => pick.matchedTags.contains('route-a')),
        isTrue,
      );
      expect(
        picks.any((pick) => pick.matchedTags.contains('route-b')),
        isTrue,
      );
      expect(
        picks.any((pick) => pick.matchedTags.contains('route-c')),
        isTrue,
      );
    });
  });
}
