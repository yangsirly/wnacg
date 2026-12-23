import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';

ComicSimple _comic(int id) => ComicSimple(
  id: id,
  cover: '',
  title: 'Synthetic work $id',
  favouriteId: 0,
  favouriteRecordId: 0,
);

TagPreferenceProfile _profile(Map<String, double> scores) {
  final affinities = <String, TagAffinity>{};
  final orderedTags = <String>[];
  for (final entry in scores.entries) {
    final key = defaultCanonicalizeTag(entry.key);
    affinities[key] = TagAffinity(
      canonicalTag: key,
      displayTag: entry.key,
      score: entry.value,
      explicitContribution: entry.value,
      folderContribution: 0,
      importedContribution: 0,
      implicitContribution: 0,
    );
    orderedTags.add(key);
  }
  return TagPreferenceProfile(
    tagAffinities: affinities,
    orderedTags: orderedTags,
    excludedTags: <String>{defaultCanonicalizeTag('blocked theme')},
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
      explicitReliability: 1,
      folderReliability: 0,
      implicitReliability: 0,
    ),
    referenceTime: DateTime.utc(2026, 12, 20),
  );
}

void main() {
  group('automatic detail rerank tag exposure', () {
    test(
      'diversifies a recurring secondary theme within the first 18 picks',
      () async {
        const recurringTheme = 'synthetic recurring theme';
        final profile = _profile(<String, double>{
          recurringTheme: 0.65,
          for (var i = 1; i <= 24; i++) 'synthetic source $i': 1.0,
        });
        final picks = <DiscoveryPick>[
          for (var i = 1; i <= 24; i++)
            DiscoveryPick(
              comic: _comic(i),
              // The recurring theme is positive but secondary to each distinct source.
              matchedTags: i <= 12
                  ? <String>['synthetic source $i', recurringTheme]
                  : <String>['synthetic source $i'],
              score: 1,
            ),
        ];

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: picks,
          siteOrigin: 'https://synthetic.invalid',
          isCurrent: () => true,
          maxUncachedRequests: 24,
          maxBudget: 24,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyTagRarity: false,
          tagLoader: (id) async => id <= 12
              ? <String>['synthetic source $id', recurringTheme]
              : <String>['synthetic source $id'],
        );

        final firstEighteen = result.picks.take(18).toList();
        final recurringThemeCount = firstEighteen
            .where((pick) => pick.matchedTags.contains(recurringTheme))
            .length;
        expect(result.picks, hasLength(24));
        expect(firstEighteen, hasLength(18));
        expect(recurringThemeCount, lessThanOrEqualTo(6));
        expect(
          firstEighteen.map((pick) => pick.comic.id).toSet(),
          hasLength(18),
        );
      },
    );

    test(
      'sparse positives stay ahead of weak negatives and blocked tags stay excluded',
      () async {
        final profile = _profile(<String, double>{
          'synthetic preferred': 1.0,
          'synthetic weak negative': -0.25,
        });
        final picks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['synthetic preferred'],
            score: 1,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['synthetic preferred'],
            score: 1,
          ),
          DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['synthetic weak negative'],
            score: 0,
          ),
          DiscoveryPick(
            comic: _comic(4),
            matchedTags: const <String>['synthetic blocked candidate'],
            score: 1,
          ),
        ];

        final details = <int, List<String>>{
          1: <String>['synthetic preferred'],
          2: <String>['synthetic preferred', 'synthetic weak negative'],
          3: <String>['synthetic weak negative'],
          4: <String>['synthetic preferred', 'blocked theme'],
        };
        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: picks,
          siteOrigin: 'https://synthetic.invalid',
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyTagRarity: false,
          filterLowScore: false,
          tagLoader: (id) async => details[id]!,
        );

        final ids = result.picks.map((pick) => pick.comic.id).toList();
        expect(result.excludedIds, contains(4));
        expect(ids, isNot(contains(4)));
        expect(ids.take(2).toSet(), <int>{1, 2});
        expect(result.picks.first.score, greaterThan(result.picks.last.score));
        expect(result.picks.last.score, lessThan(0));
      },
    );
  });
}
