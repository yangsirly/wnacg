// End-to-end local personalization scenarios combining the existing JM tag
// import parser, tag preference engine, and discovery mixer.
//
// All works, tags, timestamps and IDs are neutral synthetic data. These tests
// are pure Dart computations: no files, network, storage or platform access.

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/tag_import.dart';

TagPreferenceProfile _profileFromImport({
  required TagImport imported,
  required TagRecommendationEngine engine,
  required DateTime referenceTime,
  Iterable<TagFeedbackRecord> feedback = const <TagFeedbackRecord>[],
  Iterable<TagFolderRecord> folderItems = const <TagFolderRecord>[],
  Iterable<TagReadingRecord> readingHistory = const <TagReadingRecord>[],
}) {
  return engine.buildProfile(
    feedback: feedback,
    folderItems: folderItems,
    readingHistory: readingHistory,
    importedTagWeights: buildImportedOrderedTagWeights(
      imported.orderedTags,
      excludedTags: imported.excludedTags,
    ),
    excludedTags: imported.excludedTags,
    orderedTags: imported.orderedTags,
    referenceTime: referenceTime,
  );
}

ComicSimple _comic(int id, {String title = ''}) {
  return ComicSimple(
    id: id,
    cover: 'https://example.invalid/cover/$id.jpg',
    title: title.isEmpty ? 'Synthetic Work $id' : title,
    favouriteId: 0,
  );
}

void main() {
  const engine = TagRecommendationEngine();
  final baseTime = DateTime.utc(2026, 12, 16, 12);

  group('recommend personalization scenarios', () {
    test('preferred imported interest beats weak title coincidence', () {
      final imported = parseTagImport(
        '{"orderedTags":["科幻","奇幻"],"excludedTags":["猎奇"]}',
      );
      final profile = _profileFromImport(
        imported: imported,
        engine: engine,
        referenceTime: baseTime,
      );

      final ranked = engine.rankCandidates(
        profile: profile,
        candidates: const <TagWorkCandidate>[
          TagWorkCandidate(workId: 101, tags: <String>['日常']),
          TagWorkCandidate(workId: 102, tags: <String>['科幻']),
          TagWorkCandidate(workId: 103, tags: <String>[]),
        ],
      );

      expect(ranked.items.first.workId, 102);
      expect(ranked.items.first.score, greaterThan(0.0));
      final unrelatedTitleOrTag = ranked.items.firstWhere(
        (item) => item.workId == 101,
      );
      expect(unrelatedTitleOrTag.score, 0.0);
      expect(
        ranked.items.firstWhere((item) => item.workId == 103).status,
        TagCandidateStatus.untagged,
      );

      expect(suggestedDiscoveryTags(profile, limit: 2), <String>['科幻', '奇幻']);

      final picks = mixDiscovery(
        profile: profile,
        byTag: <String, List<ComicSimple>>{
          '科幻': <ComicSimple>[_comic(201, title: '日常短篇')],
          '日常': <ComicSimple>[_comic(202, title: '科幻 奇幻 冒险')],
        },
        excludedIds: const <int>{},
      );

      expect(picks.length, 2);
      expect(picks.first.comic.id, 201);
      expect(picks.first.matchedTags, <String>['科幻']);
      expect(picks.first.score, greaterThan(0.0));
      expect(picks.last.comic.id, 202);
      expect(picks.last.matchedTags, <String>['日常']);
      expect(picks.last.score, 0.0);
    });

    test('fresh deep reading outranks fresh shallow and old shallow reads', () {
      final imported = parseTagImport('{"orderedTags":["主线"]}');
      final profile = _profileFromImport(
        imported: imported,
        engine: engine,
        referenceTime: baseTime,
        readingHistory: <TagReadingRecord>[
          TagReadingRecord(
            workId: 1,
            tags: const <String>['深度新读'],
            lastPage: 40,
            totalPages: 40,
            isFinished: true,
            viewedAt: baseTime,
          ),
          TagReadingRecord(
            workId: 2,
            tags: const <String>['浅尝新读'],
            lastPage: 1,
            totalPages: 40,
            viewedAt: baseTime,
          ),
          TagReadingRecord(
            workId: 3,
            tags: const <String>['旧浅读'],
            lastPage: 1,
            totalPages: 40,
            viewedAt: baseTime.subtract(const Duration(days: 56)),
          ),
        ],
      );

      expect(suggestedDiscoveryTags(profile, limit: 4), <String>[
        '主线',
        '深度新读',
        '浅尝新读',
        '旧浅读',
      ]);
      expect(
        profile.affinityOf('深度新读'),
        greaterThan(profile.affinityOf('浅尝新读')),
      );
      expect(
        profile.affinityOf('浅尝新读'),
        greaterThan(profile.affinityOf('旧浅读')),
      );

      final picks = mixDiscovery(
        profile: profile,
        byTag: <String, List<ComicSimple>>{
          '深度新读': <ComicSimple>[_comic(301)],
          '旧浅读': <ComicSimple>[_comic(401)],
        },
        excludedIds: const <int>{},
      );

      expect(picks.map((pick) => pick.comic.id).toList(), <int>[301, 401]);
      expect(picks.first.score, greaterThan(picks.last.score));
      expect(picks.last.score, greaterThan(0.0));
    });

    test('explicit dislike overrides a conflicting folder snapshot signal', () {
      final imported = parseTagImport('{"orderedTags":["治愈"]}');
      final profile = _profileFromImport(
        imported: imported,
        engine: engine,
        referenceTime: baseTime,
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 701,
            vote: TagFeedbackVote.dislike,
            tags: const <String>['密集'],
            timestamp: baseTime,
          ),
          TagFeedbackRecord(
            workId: 703,
            vote: TagFeedbackVote.like,
            tags: const <String>['细腻'],
            timestamp: baseTime,
          ),
        ],
        folderItems: <TagFolderRecord>[
          TagFolderRecord(
            workId: 701,
            tags: const <String>['密集'],
            capturedAt: baseTime,
          ),
          TagFolderRecord(
            workId: 702,
            tags: const <String>['密集'],
            capturedAt: baseTime,
          ),
          TagFolderRecord(
            workId: 704,
            tags: const <String>['细腻', '治愈'],
            capturedAt: baseTime,
          ),
        ],
        readingHistory: <TagReadingRecord>[
          TagReadingRecord(
            workId: 701,
            tags: const <String>['密集'],
            lastPage: 20,
            totalPages: 20,
            isFinished: true,
            viewedAt: baseTime,
          ),
        ],
      );

      expect(
        profile.resolvedWorkSources[701],
        TagSignalSource.explicitFeedback,
      );
      expect(profile.channelStats.supersededFolderWorkCount, 1);
      expect(profile.channelStats.supersededImplicitWorkCount, 1);
      expect(profile.affinityOf('密集'), lessThan(0.0));
      expect(suggestedDiscoveryTags(profile, limit: 5), <String>['细腻', '治愈']);

      final picks = mixDiscovery(
        profile: profile,
        byTag: <String, List<ComicSimple>>{
          '密集': <ComicSimple>[_comic(801), _comic(702), _comic(802)],
          '治愈': <ComicSimple>[_comic(803)],
          '细腻': <ComicSimple>[_comic(804)],
        },
        excludedIds: const <int>{},
      );

      expect(
        picks
            .where((pick) => pick.score > 0.0)
            .map((pick) => pick.comic.id)
            .toSet(),
        <int>{803, 804},
      );
      expect(
        picks
            .where((pick) => pick.score < 0.0)
            .map((pick) => pick.comic.id)
            .toSet(),
        <int>{801, 802},
      );
      expect(picks.take(2).every((pick) => pick.score > 0.0), isTrue);
      expect(picks.skip(2).every((pick) => pick.score < 0.0), isTrue);
      expect(picks.map((pick) => pick.comic.id), isNot(contains(702)));
    });

    test(
      'excluded tags stay out while repeated batches diversify new works',
      () {
        final imported = parseTagImport(
          '{"orderedTags":["科幻","奇幻","日常"],"excludedTags":["恐怖","科幻"]}',
        );
        expect(imported.orderedTags, <String>['奇幻', '日常']);
        expect(imported.excludedTags, <String>['恐怖', '科幻']);
        expect(imported.conflictDroppedOrderedTags, <String>['科幻']);

        final profile = _profileFromImport(
          imported: imported,
          engine: engine,
          referenceTime: baseTime,
        );
        expect(suggestedDiscoveryTags(profile, limit: 5), <String>['奇幻', '日常']);

        final byTag = <String, List<ComicSimple>>{
          '奇幻': <ComicSimple>[for (var id = 901; id <= 906; id++) _comic(id)],
          '日常': <ComicSimple>[for (var id = 911; id <= 916; id++) _comic(id)],
          '恐怖': <ComicSimple>[_comic(920), _comic(904)],
          '科幻': <ComicSimple>[_comic(930)],
        };

        final batch1 = mixDiscovery(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{906},
          limit: 6,
        );
        final batch1Ids = batch1.map((pick) => pick.comic.id).toList();
        expect(batch1.length, 6);
        expect(batch1Ids.toSet().length, 6);
        expect(
          batch1.take(3).map((pick) => pick.matchedTags.single).toSet(),
          <String>{'奇幻', '日常'},
        );
        for (final excludedId in <int>[904, 906, 920, 930]) {
          expect(batch1Ids, isNot(contains(excludedId)));
        }

        final seenAfterBatch1 = batch1Ids.toSet();
        final batch2 = mixDiscovery(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{906},
          seenIds: seenAfterBatch1,
          limit: 6,
        );
        // Two preferred pages supply 6 + 6 works. Only 904 (also on the
        // excluded 恐怖 page) and 906 (excludedIds) are removed from them.
        // 905 remains eligible: 10 works total leave 4 after the first batch.
        const eligibleIds = <int>{
          901,
          902,
          903,
          905,
          911,
          912,
          913,
          914,
          915,
          916,
        };
        final batch2Ids = batch2.map((pick) => pick.comic.id).toSet();
        expect(batch2.length, 4);
        expect(batch2Ids.length, 4);
        expect(batch2Ids, eligibleIds.difference(seenAfterBatch1));
        expect(batch2Ids.intersection(seenAfterBatch1), isEmpty);
        expect(<int>{...seenAfterBatch1, ...batch2Ids}, eligibleIds);
      },
    );

    test(
      'missing tags are ignored for signals but unknown pages stay neutral',
      () {
        final imported = parseTagImport('{"orderedTags":["推理"]}');
        final profile = _profileFromImport(
          imported: imported,
          engine: engine,
          referenceTime: baseTime,
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1001,
              vote: TagFeedbackVote.like,
              tags: const <String>[],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 1004,
              vote: TagFeedbackVote.like,
              tags: const <String>['推理'],
              timestamp: baseTime,
            ),
          ],
          folderItems: <TagFolderRecord>[
            TagFolderRecord(
              workId: 1002,
              tags: const <String>['   '],
              capturedAt: baseTime,
            ),
            TagFolderRecord(
              workId: 1005,
              tags: const <String>['推理'],
              capturedAt: baseTime,
            ),
          ],
          readingHistory: <TagReadingRecord>[
            TagReadingRecord(
              workId: 1003,
              tags: const <String>[],
              lastPage: 10,
              totalPages: 20,
              viewedAt: baseTime,
            ),
          ],
        );

        expect(profile.channelStats.ignoredUntaggedWorkCount, 3);
        expect(profile.channelStats.explicitWorkCount, 1);
        expect(profile.channelStats.folderWorkCount, 1);
        expect(profile.channelStats.implicitWorkCount, 0);
        expect(suggestedDiscoveryTags(profile, limit: 3), <String>['推理']);

        final ranked = engine.rankCandidates(
          profile: profile,
          candidates: const <TagWorkCandidate>[
            TagWorkCandidate(workId: 1010, tags: <String>[]),
            TagWorkCandidate(workId: 1012, tags: <String>['未知']),
            TagWorkCandidate(workId: 1013, tags: <String>['推理']),
          ],
        );
        expect(ranked.items.first.workId, 1013);
        expect(ranked.items.first.status, TagCandidateStatus.scored);
        expect(ranked.untaggedCount, 1);
        final untagged = ranked.items.firstWhere((item) => item.workId == 1010);
        expect(untagged.isUntagged, isTrue);
        expect(untagged.score, 0.0);
        expect(untagged.contributions, isEmpty);
        final neutral = ranked.items.firstWhere((item) => item.workId == 1012);
        expect(neutral.status, TagCandidateStatus.neutral);
        expect(neutral.score, 0.0);

        final picks = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            '': <ComicSimple>[_comic(1101)],
            '  \t ': <ComicSimple>[_comic(1102)],
            '推理': <ComicSimple>[_comic(1103), _comic(1104)],
            '冷门': <ComicSimple>[_comic(1105, title: '推理 精选')],
          },
          excludedIds: const <int>{},
        );

        expect(picks.length, 3);
        expect(picks.map((pick) => pick.comic.id).toSet(), <int>{
          1103,
          1104,
          1105,
        });
        expect(picks.take(2).every((pick) => pick.score > 0.0), isTrue);
        expect(picks.last.comic.id, 1105);
        expect(picks.last.score, 0.0);
        expect(picks.last.matchedTags, <String>['冷门']);
      },
    );
  });
}
