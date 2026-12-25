import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart'
    show buildImportedOrderedTagWeights;
import 'package:wnacg/lab/recommend/tag_engine.dart';

ComicSimple _discoveryComic(int id) {
  return ComicSimple(
    id: id,
    cover: 'https://example.invalid/discovery/$id.jpg',
    title: 'Discovery Work $id',
    favouriteId: 0,
  );
}

void main() {
  const engine = TagRecommendationEngine();
  final baseTime = DateTime.utc(2026, 12, 17, 12);

  group('explicit work-level dislike ranking', () {
    test(
      'moves a disliked work behind positive and neutral works even with shared popular tags and keeps it for undo',
      () {
        final feedback = <TagFeedbackRecord>[
          for (var i = 0; i < 7; i++)
            TagFeedbackRecord(
              workId: 1 + i,
              vote: TagFeedbackVote.like,
              tags: const <String>['popular'],
              timestamp: baseTime,
            ),
          TagFeedbackRecord(
            workId: 10,
            vote: TagFeedbackVote.dislike,
            tags: const <String>['popular', 'minor'],
            timestamp: baseTime,
          ),
        ];
        const candidates = <TagWorkCandidate>[
          TagWorkCandidate(workId: 10, tags: <String>['popular', 'minor']),
          TagWorkCandidate(workId: 20, tags: <String>['popular']),
          TagWorkCandidate(workId: 21, tags: <String>['unknown']),
          TagWorkCandidate(workId: 22, tags: <String>[]),
        ];

        final result = engine.recommend(
          feedback: feedback,
          candidates: candidates,
          referenceTime: baseTime,
        );

        expect(result.profile.dislikedWorkIds, contains(10));
        expect(result.excludedWorkIds, isNot(contains(10)));
        expect(result.items.length, 4);

        final disliked = result.items.firstWhere((item) => item.workId == 10);
        expect(disliked.isExplicitlyDisliked, isTrue);
        // Shared popular tags still produce a positive raw tag score for this
        // work; work-level demotion, not tag exclusion, moves it down.
        expect(disliked.score, greaterThan(0.0));
        expect(disliked.explanation, contains('explicitly disliked'));

        final ids = result.items.map((item) => item.workId).toList();
        expect(ids.last, 10);
        final positive = result.items.firstWhere((item) => item.workId == 20);
        expect(positive.score, greaterThan(0.0));
        expect(positive.isExplicitlyDisliked, isFalse);
        final neutral = result.items.firstWhere((item) => item.workId == 21);
        expect(neutral.status, TagCandidateStatus.neutral);
        expect(neutral.score, 0.0);
        final untagged = result.items.firstWhere((item) => item.workId == 22);
        expect(untagged.status, TagCandidateStatus.untagged);

        // Retracting the dislike via a later neutral vote restores normal
        // ranking and the work remains present throughout.
        final undoTime = baseTime.add(const Duration(minutes: 1));
        final undone = engine.recommend(
          feedback: <TagFeedbackRecord>[
            ...feedback,
            TagFeedbackRecord(
              workId: 10,
              vote: TagFeedbackVote.neutral,
              tags: const <String>[],
              timestamp: undoTime,
            ),
          ],
          candidates: candidates,
          referenceTime: undoTime,
        );

        expect(undone.profile.dislikedWorkIds, isEmpty);
        expect(undone.items.map((item) => item.workId), contains(10));
        final restored = undone.items.firstWhere((item) => item.workId == 10);
        expect(restored.isExplicitlyDisliked, isFalse);
        expect(restored.score, greaterThan(0.0));
      },
    );

    test(
      'does not demote a work whose latest explicit vote changed to like',
      () {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 30,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['alpha'],
              timestamp: baseTime.subtract(const Duration(minutes: 5)),
            ),
            TagFeedbackRecord(
              workId: 30,
              vote: TagFeedbackVote.like,
              tags: const <String>['alpha'],
              timestamp: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        expect(profile.dislikedWorkIds, isEmpty);
        final result = engine.rankCandidates(
          profile: profile,
          candidates: const <TagWorkCandidate>[
            TagWorkCandidate(workId: 30, tags: <String>['alpha']),
            TagWorkCandidate(workId: 31, tags: <String>['other']),
          ],
        );
        expect(result.items.first.workId, 30);
        expect(result.items.first.isExplicitlyDisliked, isFalse);
      },
    );
  });

  group('weak imported prior vs net-downvoted tags', () {
    test(
      'does not resurrect fresh 3-6 tag net-downvoted signals in default suggestions',
      () {
        for (var tagCount = 3; tagCount <= 6; tagCount++) {
          final tags = <String>[for (var i = 0; i < tagCount; i++) 'tag_$i'];
          final profile = engine.buildProfile(
            feedback: <TagFeedbackRecord>[
              TagFeedbackRecord(
                workId: 100,
                vote: TagFeedbackVote.dislike,
                tags: tags,
                timestamp: baseTime,
              ),
            ],
            importedTagWeights: buildImportedOrderedTagWeights(tags),
            referenceTime: baseTime,
          );

          for (final tag in tags) {
            final affinity = profile.tagAffinities[tag]!;
            expect(
              affinity.explicitContribution,
              lessThan(0.0),
              reason: 'tagCount=$tagCount tag=$tag',
            );
            expect(
              affinity.importedContribution,
              0.0,
              reason: 'tagCount=$tagCount tag=$tag',
            );
            expect(
              affinity.score,
              lessThan(0.0),
              reason: 'tagCount=$tagCount tag=$tag',
            );
          }
          expect(
            suggestedDiscoveryTags(profile, limit: 10),
            isEmpty,
            reason: 'tagCount=$tagCount',
          );
        }
      },
    );

    test(
      'demotes but never globally blocks unrelated works carrying a single disliked tag',
      () {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['shared', 'extra_a', 'extra_b'],
              timestamp: baseTime,
            ),
          ],
          importedTagWeights: buildImportedOrderedTagWeights(const <String>[
            'shared',
            'other_imported',
          ]),
          referenceTime: baseTime,
        );

        final picks = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'shared': <ComicSimple>[_discoveryComic(200)],
          },
          excludedIds: const <int>{},
        );
        expect(picks.map((pick) => pick.comic.id).toList(), <int>[200]);
        expect(picks.single.score, lessThan(0.0));

        final local = engine.rankCandidates(
          profile: profile,
          candidates: const <TagWorkCandidate>[
            TagWorkCandidate(workId: 200, tags: <String>['shared']),
            TagWorkCandidate(workId: 201, tags: <String>['unrelated']),
          ],
        );
        expect(local.excludedWorkIds, isEmpty);
        expect(
          local.items.map((item) => item.workId),
          containsAll(<int>[200, 201]),
        );
        expect(local.items.first.workId, 201);
        final unrelated = local.items.firstWhere((item) => item.workId == 200);
        expect(unrelated.score, lessThan(0.0));
      },
    );

    test(
      'respects stronger genuine folder or explicit positive preferences over a single dislike',
      () {
        final folderBacked = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['shared', 'extra_a', 'extra_b'],
              timestamp: baseTime,
            ),
          ],
          folderItems: <TagFolderRecord>[
            for (var i = 0; i < 5; i++)
              TagFolderRecord(
                workId: 10 + i,
                tags: const <String>['shared'],
                capturedAt: baseTime,
              ),
          ],
          importedTagWeights: buildImportedOrderedTagWeights(const <String>[
            'shared',
          ]),
          referenceTime: baseTime,
        );

        final folderAffinity = folderBacked.tagAffinities['shared']!;
        expect(folderAffinity.explicitContribution, lessThan(0.0));
        expect(folderAffinity.folderContribution, greaterThan(0.0));
        expect(folderAffinity.score, greaterThan(0.0));
        expect(
          suggestedDiscoveryTags(folderBacked, limit: 3),
          contains('shared'),
        );

        final explicitBacked = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['shared', 'extra_a', 'extra_b'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 2,
              vote: TagFeedbackVote.like,
              tags: const <String>['shared'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 3,
              vote: TagFeedbackVote.like,
              tags: const <String>['shared'],
              timestamp: baseTime,
            ),
          ],
          importedTagWeights: buildImportedOrderedTagWeights(const <String>[
            'shared',
          ]),
          referenceTime: baseTime,
        );

        final explicitAffinity = explicitBacked.tagAffinities['shared']!;
        expect(explicitAffinity.explicitContribution, greaterThan(0.0));
        // Positive imported support is preserved when explicit feedback is not
        // net-downvoted.
        expect(explicitAffinity.importedContribution, greaterThan(0.0));
        expect(
          explicitAffinity.score,
          greaterThan(explicitAffinity.explicitContribution),
        );
        expect(
          suggestedDiscoveryTags(explicitBacked, limit: 3),
          contains('shared'),
        );
      },
    );

    test('preserves ordinary positive imported priority tags unchanged', () {
      final profile = engine.buildProfile(
        importedTagWeights: buildImportedOrderedTagWeights(const <String>[
          'fresh',
          'second',
        ]),
        referenceTime: baseTime,
      );

      expect(profile.affinityOf('fresh'), closeTo(0.06, 1e-9));
      expect(profile.affinityOf('second'), greaterThan(0.0));
      expect(suggestedDiscoveryTags(profile, limit: 3), <String>[
        'fresh',
        'second',
      ]);
    });
  });
}
