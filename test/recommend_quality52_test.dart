import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';

ComicSimple _comic(int id, {String title = '', DateTime? listedDate}) =>
    ComicSimple(
      id: id,
      title: title.isEmpty ? 'Synthetic $id' : title,
      cover: '',
      favouriteId: 0,
      listedDate: listedDate,
    );

void main() {
  final reference = DateTime.utc(2026, 12, 19);

  test(
    'default keys merge width variants without inventing script aliases',
    () {
      const engine = TagRecommendationEngine();
      final profile = engine.buildProfile(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 1,
            vote: TagFeedbackVote.like,
            tags: const <String>['Ａｌｐｈａ'],
            timestamp: reference,
          ),
        ],
        referenceTime: reference,
      );

      expect(profile.tagKey('alpha'), profile.tagKey('Ａｌｐｈａ'));
      expect(profile.affinityOf('alpha'), greaterThan(0.0));
      expect(profile.tagKey('旅行'), isNot(profile.tagKey('旅 行')));
      expect(profile.tagKey('圖鑑'), isNot(profile.tagKey('图鉴')));
    },
  );

  test('injected aliases compose with width across ranking and exclusions', () {
    // Tiny explicit test dictionary: production retains its existing lazy
    // script converter, with no new dictionary or synonym guesses here.
    final engine = TagRecommendationEngine(
      canonicalizer: (raw) =>
          raw == 'colour' ? 'color' : raw.replaceAll('圖鑑', '图鉴'),
    );
    final profile = engine.buildProfile(
      importedTagWeights: const <String, double>{'ＣＯＬＯＵＲ': 0.4, '图鉴': 0.5},
      excludedTags: const <String>['ＡＶＯＩＤ'],
      preferredTagLabels: const <String>['Colour', '圖鑑'],
      referenceTime: reference,
    );
    expect(profile.tagKey('ＣＯＬＯＵＲ'), profile.tagKey('color'));
    expect(profile.tagKey('圖鑑'), profile.tagKey('图鉴'));
    final byTag = <String, List<ComicSimple>>{
      'ＣＯＬＯＵＲ': <ComicSimple>[_comic(10)],
      'color': <ComicSimple>[_comic(10)],
      '圖鑑': <ComicSimple>[_comic(10), _comic(11)],
      '图鉴': <ComicSimple>[_comic(10), _comic(11)],
      'avoid': <ComicSimple>[_comic(30)],
    };
    final picks = mixDiscovery(
      profile: profile,
      byTag: byTag,
      excludedIds: const <int>{},
    );
    final reversed = mixDiscovery(
      profile: profile,
      byTag: Map<String, List<ComicSimple>>.fromEntries(
        byTag.entries.toList().reversed,
      ),
      excludedIds: const <int>{},
    );
    final baseline = mixDiscovery(
      profile: profile,
      byTag: <String, List<ComicSimple>>{
        'color': <ComicSimple>[_comic(10)],
        '图鉴': <ComicSimple>[_comic(10), _comic(11)],
      },
      excludedIds: const <int>{},
    );
    expect(picks, baseline);
    expect(reversed, picks);
    expect(picks.first.matchedTags, <String>['圖鑑', 'Colour']);
    expect(picks.first.score, greaterThan(picks.last.score));
    final local = engine.rankCandidates(
      profile: profile,
      candidates: const <TagWorkCandidate>[
        TagWorkCandidate(workId: 10, tags: <String>['ＣＯＬＯＵＲ', 'color']),
        TagWorkCandidate(workId: 30, tags: <String>['ＡＶＯＩＤ']),
      ],
    );
    expect(local.excludedWorkIds, <int>[30]);
    expect(local.items.single.canonicalTags, <String>['color']);
    expect(local.items.single.score, profile.affinityOf('color'));
  });

  test(
    'untagged rejection survives metadata absence and neutral retracts it',
    () {
      const engine = TagRecommendationEngine();
      final rejection = TagFeedbackRecord(
        workId: 10,
        vote: TagFeedbackVote.dislike,
        tags: const <String>[],
        timestamp: reference,
      );
      final profile = engine.buildProfile(
        feedback: <TagFeedbackRecord>[rejection],
        referenceTime: reference,
      );
      expect(profile.isColdStart, isTrue);
      expect(profile.channelStats.explicitWorkCount, 0);
      expect(profile.channelStats.ignoredUntaggedWorkCount, 1);
      expect(profile.resolvedWorkSources, isEmpty);
      expect(profile.dislikedWorkIds, <int>{10});
      final local = engine.rankCandidates(
        profile: profile,
        candidates: const <TagWorkCandidate>[
          TagWorkCandidate(workId: 10, tags: <String>[]),
          TagWorkCandidate(workId: 11, tags: <String>[]),
        ],
      );
      expect(local.items.map((work) => work.workId).toList(), <int>[11, 10]);
      final byTag = <String, List<ComicSimple>>{
        'observed': <ComicSimple>[_comic(10), _comic(11)],
      };
      expect(
        mixDiscovery(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
        ).map((pick) => pick.comic.id).toList(),
        <int>[11],
      );
      final restored = engine.buildProfile(
        feedback: <TagFeedbackRecord>[
          rejection,
          TagFeedbackRecord(
            workId: 10,
            vote: TagFeedbackVote.neutral,
            tags: const <String>[],
            timestamp: reference,
          ),
        ],
        referenceTime: reference,
      );
      expect(restored.dislikedWorkIds, isEmpty);
      expect(
        mixDiscovery(
          profile: restored,
          byTag: byTag,
          excludedIds: const <int>{},
        ).map((pick) => pick.comic.id).toList(),
        <int>[10, 11],
      );
    },
  );

  test('relevance and negatives keep sign tiers deterministic', () {
    const engine = TagRecommendationEngine();
    final profile = engine.buildProfile(
      feedback: <TagFeedbackRecord>[
        TagFeedbackRecord(
          workId: 1,
          vote: TagFeedbackVote.like,
          tags: const <String>['strong'],
          timestamp: reference,
        ),
        TagFeedbackRecord(
          workId: 2,
          vote: TagFeedbackVote.dislike,
          tags: const <String>['blocked'],
          timestamp: reference,
        ),
      ],
      importedTagWeights: const <String, double>{'weak': 0.2},
      referenceTime: reference,
    );

    final picks = mixDiscovery(
      profile: profile,
      byTag: <String, List<ComicSimple>>{
        'weak': <ComicSimple>[_comic(20)],
        'strong': <ComicSimple>[_comic(10)],
        'blocked': <ComicSimple>[_comic(30)],
      },
      excludedIds: const <int>{},
    );

    expect(picks.map((pick) => pick.comic.id).toList(), <int>[10, 20, 30]);
    expect(picks[0].score, greaterThan(picks[1].score));
    expect(picks[1].score, greaterThan(0.0));
    expect(picks[2].score, lessThan(0.0));
  });

  test(
    'wide ranking separates exact-title flooding while preserving order',
    () {
      const engine = TagRecommendationEngine();
      final profile = engine.buildProfile(
        importedTagWeights: const <String, double>{'matched': 1.0},
        referenceTime: reference,
      );
      final picks = rankWidePicks(
        profile: profile,
        byTag: <String, List<ComicSimple>>{
          'matched': <ComicSimple>[
            _comic(1, title: 'Same Work'),
            _comic(2, title: ' same   work '),
            _comic(3, title: 'Different Work'),
          ],
        },
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{},
        limit: 3,
      );

      expect(picks.map((pick) => pick.comic.id).toList(), <int>[1, 3, 2]);
    },
  );

  test('old matched unseen deep work gets bounded visibility promotion', () {
    const engine = TagRecommendationEngine();
    final profile = engine.buildProfile(
      importedTagWeights: const <String, double>{'matched': 1.0},
      referenceTime: reference,
    );
    final byTag = <String, List<ComicSimple>>{
      'matched': <ComicSimple>[
        for (var id = 1; id <= 6; id++)
          _comic(id, listedDate: DateTime.utc(2026, 11, id)),
        _comic(99, listedDate: DateTime.utc(2020, 1, 1)),
      ],
    };

    final picks = rankWidePicks(
      profile: profile,
      byTag: byTag,
      excludedIds: const <int>{},
      seenIds: const <int>{},
      deeperIds: const <int>{99},
      limit: 7,
    );

    expect(picks.map((pick) => pick.comic.id).toList(), <int>[
      1,
      2,
      3,
      4,
      5,
      99,
      6,
    ]);
  });
}
