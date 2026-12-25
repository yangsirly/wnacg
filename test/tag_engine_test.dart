import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';

void main() {
  const engine = TagRecommendationEngine();
  final baseTime = DateTime.utc(2026, 6, 15, 12);

  group('TagRecommendationEngine untagged handling', () {
    test('ignores untagged evidence for stats without counting channels', () {
      final profile = engine.buildProfile(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 101,
            vote: TagFeedbackVote.like,
            tags: const <String>[],
            timestamp: baseTime,
          ),
        ],
        folderItems: <TagFolderRecord>[
          TagFolderRecord(
            workId: 102,
            tags: const <String>['   ', '\t'],
            capturedAt: baseTime,
          ),
        ],
        readingHistory: <TagReadingRecord>[
          TagReadingRecord(
            workId: 103,
            tags: const <String>[],
            lastPage: 20,
            totalPages: 20,
            isFinished: true,
            viewedAt: baseTime,
          ),
        ],
        referenceTime: baseTime,
      );

      expect(profile.isColdStart, isTrue);
      expect(profile.tagAffinities, isEmpty);
      expect(profile.resolvedWorkSources, isEmpty);
      expect(profile.channelStats.explicitWorkCount, 0);
      expect(profile.channelStats.folderWorkCount, 0);
      expect(profile.channelStats.implicitWorkCount, 0);
      expect(profile.channelStats.ignoredUntaggedWorkCount, 3);
    });

    test('retains untagged candidates in feed above disliked works', () {
      final result = engine.recommend(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 1,
            vote: TagFeedbackVote.like,
            tags: const <String>['alpha'],
            timestamp: baseTime,
          ),
          TagFeedbackRecord(
            workId: 2,
            vote: TagFeedbackVote.dislike,
            tags: const <String>['beta'],
            timestamp: baseTime,
          ),
        ],
        candidates: const <TagWorkCandidate>[
          TagWorkCandidate(workId: 10, tags: <String>['beta']),
          TagWorkCandidate(workId: 11, tags: <String>[]),
          TagWorkCandidate(workId: 12, tags: <String>['   ']),
          TagWorkCandidate(workId: 13, tags: <String>['alpha']),
        ],
        referenceTime: baseTime,
      );

      expect(result.items.map((item) => item.workId).toList(), <int>[
        13,
        11,
        12,
        10,
      ]);
      expect(result.untaggedCount, 2);

      final untaggedFirst = result.items[1];
      expect(untaggedFirst.status, TagCandidateStatus.untagged);
      expect(untaggedFirst.isUntagged, isTrue);
      expect(untaggedFirst.score, 0.0);
      expect(untaggedFirst.contributions, isEmpty);
      expect(untaggedFirst.explanation, contains('untagged'));

      expect(result.items.first.score, greaterThan(0.0));
      expect(result.items.last.score, lessThan(0.0));
    });
  });

  group('TagRecommendationEngine dedup & precedence', () {
    test(
      'deduplicates explicit feedback per workId using latest timestamp',
      () {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 50,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['alpha'],
              timestamp: baseTime,
            ),
            // Earlier timestamp appears later in input list; must not override.
            TagFeedbackRecord(
              workId: 50,
              vote: TagFeedbackVote.like,
              tags: const <String>['alpha'],
              timestamp: baseTime.subtract(const Duration(days: 3)),
            ),
          ],
          referenceTime: baseTime,
        );

        expect(profile.channelStats.explicitWorkCount, 1);
        expect(
          profile.resolvedWorkSources[50],
          TagSignalSource.explicitFeedback,
        );
        expect(profile.affinityOf('alpha'), closeTo(-0.088888889, 1e-9));
      },
    );

    test(
      'uses only winning same-channel metadata for explicit and implicit events',
      () {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 52,
              vote: TagFeedbackVote.like,
              tags: const <String>['obsolete-explicit'],
              timestamp: baseTime.subtract(const Duration(days: 2)),
            ),
            TagFeedbackRecord(
              workId: 52,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['current-explicit'],
              timestamp: baseTime,
            ),
          ],
          readingHistory: <TagReadingRecord>[
            TagReadingRecord(
              workId: 53,
              tags: const <String>['strongest-implicit'],
              lastPage: 20,
              totalPages: 20,
              isFinished: true,
              viewedAt: baseTime.subtract(const Duration(days: 2)),
            ),
            TagReadingRecord(
              workId: 53,
              tags: const <String>['obsolete-implicit'],
              lastPage: 1,
              totalPages: 20,
              viewedAt: baseTime,
            ),
            TagReadingRecord(
              workId: 54,
              tags: const <String>['older-tie'],
              lastPage: 20,
              totalPages: 20,
              isFinished: true,
              viewedAt: baseTime.subtract(const Duration(days: 1)),
            ),
            TagReadingRecord(
              workId: 54,
              tags: const <String>['newer-tie'],
              lastPage: 20,
              totalPages: 20,
              isFinished: true,
              viewedAt: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        expect(profile.tagAffinities.containsKey('obsolete-explicit'), isFalse);
        expect(profile.affinityOf('current-explicit'), lessThan(0.0));
        expect(profile.tagAffinities.containsKey('obsolete-implicit'), isFalse);
        expect(profile.affinityOf('strongest-implicit'), greaterThan(0.0));
        expect(profile.tagAffinities.containsKey('older-tie'), isFalse);
        expect(profile.affinityOf('newer-tie'), greaterThan(0.0));
      },
    );

    test('preserves cross-source and duplicate-folder metadata union', () {
      final profile = engine.buildProfile(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 55,
            vote: TagFeedbackVote.like,
            tags: const <String>['obsolete-explicit'],
            timestamp: baseTime.subtract(const Duration(days: 1)),
          ),
          TagFeedbackRecord(
            workId: 55,
            vote: TagFeedbackVote.like,
            tags: const <String>['current-explicit'],
            timestamp: baseTime,
          ),
        ],
        folderItems: <TagFolderRecord>[
          TagFolderRecord(
            workId: 55,
            tags: const <String>['folder-a'],
            capturedAt: baseTime,
          ),
          TagFolderRecord(
            workId: 55,
            tags: const <String>['folder-b'],
            capturedAt: baseTime,
          ),
        ],
        readingHistory: <TagReadingRecord>[
          TagReadingRecord(
            workId: 55,
            tags: const <String>['implicit-current'],
            lastPage: 20,
            totalPages: 20,
            isFinished: true,
            viewedAt: baseTime,
          ),
        ],
        referenceTime: baseTime,
      );

      expect(profile.tagAffinities.containsKey('obsolete-explicit'), isFalse);
      for (final tag in const <String>[
        'current-explicit',
        'folder-a',
        'folder-b',
        'implicit-current',
      ]) {
        expect(
          profile.tagAffinities[tag]!.explicitContribution,
          greaterThan(0),
        );
      }
      expect(profile.channelStats.supersededFolderWorkCount, 1);
      expect(profile.channelStats.supersededImplicitWorkCount, 1);
    });

    test('tie-breaks equal-timestamp explicit votes by later input order', () {
      final profile = engine.buildProfile(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 51,
            vote: TagFeedbackVote.dislike,
            tags: const <String>['alpha'],
            timestamp: baseTime,
          ),
          TagFeedbackRecord(
            workId: 51,
            vote: TagFeedbackVote.like,
            tags: const <String>['alpha'],
            timestamp: baseTime,
          ),
        ],
        referenceTime: baseTime,
      );

      expect(profile.channelStats.explicitWorkCount, 1);
      expect(profile.affinityOf('alpha'), closeTo(0.066666667, 1e-9));
    });

    test('enforces per-work precedence: explicit > folder > implicit', () {
      final profile = engine.buildProfile(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 201,
            vote: TagFeedbackVote.dislike,
            tags: const <String>['alpha'],
            timestamp: baseTime,
          ),
        ],
        folderItems: <TagFolderRecord>[
          TagFolderRecord(
            workId: 201,
            tags: const <String>['alpha'],
            capturedAt: baseTime,
          ),
          TagFolderRecord(
            workId: 202,
            tags: const <String>['beta'],
            capturedAt: baseTime,
          ),
        ],
        readingHistory: <TagReadingRecord>[
          TagReadingRecord(
            workId: 201,
            tags: const <String>['alpha'],
            lastPage: 30,
            totalPages: 30,
            isFinished: true,
            viewedAt: baseTime,
          ),
          TagReadingRecord(
            workId: 202,
            tags: const <String>['beta'],
            lastPage: 25,
            totalPages: 25,
            isFinished: true,
            viewedAt: baseTime,
          ),
          TagReadingRecord(
            workId: 203,
            tags: const <String>['gamma'],
            lastPage: 20,
            totalPages: 20,
            isFinished: true,
            viewedAt: baseTime,
          ),
        ],
        referenceTime: baseTime,
      );

      expect(profile.resolvedWorkSources, <int, TagSignalSource>{
        201: TagSignalSource.explicitFeedback,
        202: TagSignalSource.folderSnapshot,
        203: TagSignalSource.implicitReading,
      });
      expect(profile.channelStats.explicitWorkCount, 1);
      expect(profile.channelStats.folderWorkCount, 1);
      expect(profile.channelStats.implicitWorkCount, 1);
      expect(profile.channelStats.supersededFolderWorkCount, 1);
      expect(profile.channelStats.supersededImplicitWorkCount, 2);

      // Work 201 must only reflect explicit dislike, not folder/reading boost.
      expect(profile.affinityOf('alpha'), lessThan(0.0));
      expect(profile.tagAffinities['alpha']!.folderContribution, 0.0);
      expect(profile.tagAffinities['alpha']!.implicitContribution, 0.0);

      // Work 202 must only reflect folder, not implicit reading.
      expect(profile.tagAffinities['beta']!.folderContribution, greaterThan(0));
      expect(profile.tagAffinities['beta']!.implicitContribution, 0.0);
    });

    test(
      'neutral explicit vote retracts feedback and falls back to folder',
      () {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 210,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['alpha'],
              timestamp: baseTime.subtract(const Duration(days: 2)),
            ),
            TagFeedbackRecord(
              workId: 210,
              vote: TagFeedbackVote.neutral,
              tags: const <String>[],
              timestamp: baseTime,
            ),
          ],
          folderItems: <TagFolderRecord>[
            TagFolderRecord(
              workId: 210,
              tags: const <String>['alpha'],
              capturedAt: baseTime.subtract(const Duration(days: 5)),
            ),
          ],
          referenceTime: baseTime,
        );

        expect(profile.channelStats.explicitWorkCount, 0);
        expect(profile.channelStats.folderWorkCount, 1);
        expect(
          profile.resolvedWorkSources[210],
          TagSignalSource.folderSnapshot,
        );
        expect(profile.affinityOf('alpha'), closeTo(0.040872087, 1e-9));
      },
    );

    test(
      'neutral explicit vote after dislike falls back to implicit reading or retracts cleanly',
      () {
        final fallbackProfile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 211,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['alpha'],
              timestamp: baseTime.subtract(const Duration(days: 2)),
            ),
            TagFeedbackRecord(
              workId: 211,
              vote: TagFeedbackVote.neutral,
              tags: const <String>[],
              timestamp: baseTime,
            ),
          ],
          readingHistory: <TagReadingRecord>[
            TagReadingRecord(
              workId: 211,
              tags: const <String>['alpha'],
              lastPage: 20,
              totalPages: 20,
              isFinished: true,
              viewedAt: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        expect(fallbackProfile.channelStats.explicitWorkCount, 0);
        expect(fallbackProfile.channelStats.folderWorkCount, 0);
        expect(fallbackProfile.channelStats.implicitWorkCount, 1);
        expect(fallbackProfile.channelStats.supersededImplicitWorkCount, 0);
        expect(
          fallbackProfile.resolvedWorkSources[211],
          TagSignalSource.implicitReading,
        );
        expect(fallbackProfile.affinityOf('alpha'), closeTo(0.005, 1e-9));
        expect(
          fallbackProfile.tagAffinities['alpha']!.explicitContribution,
          0.0,
        );
        expect(
          fallbackProfile.tagAffinities['alpha']!.implicitContribution,
          closeTo(0.005, 1e-9),
        );

        final retractedOnly = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 212,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['alpha'],
              timestamp: baseTime.subtract(const Duration(days: 2)),
            ),
            TagFeedbackRecord(
              workId: 212,
              vote: TagFeedbackVote.neutral,
              tags: const <String>[],
              timestamp: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        expect(retractedOnly.isColdStart, isTrue);
        expect(retractedOnly.channelStats.explicitWorkCount, 0);
        expect(retractedOnly.channelStats.ignoredUntaggedWorkCount, 0);
        expect(retractedOnly.resolvedWorkSources, isEmpty);
        expect(retractedOnly.tagAffinities, isEmpty);
        expect(retractedOnly.affinityOf('alpha'), 0.0);
      },
    );

    test('orders single-work channels: explicit like > folder > implicit', () {
      final profile = engine.buildProfile(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 1,
            vote: TagFeedbackVote.like,
            tags: const <String>['t_explicit'],
            timestamp: baseTime,
          ),
        ],
        folderItems: <TagFolderRecord>[
          TagFolderRecord(
            workId: 2,
            tags: const <String>['t_folder'],
            capturedAt: baseTime,
          ),
        ],
        readingHistory: <TagReadingRecord>[
          TagReadingRecord(
            workId: 3,
            tags: const <String>['t_implicit'],
            lastPage: 24,
            totalPages: 24,
            isFinished: true,
            viewedAt: baseTime,
          ),
        ],
        referenceTime: baseTime,
      );

      final scoreExplicit = profile.affinityOf('t_explicit');
      final scoreFolder = profile.affinityOf('t_folder');
      final scoreImplicit = profile.affinityOf('t_implicit');

      expect(scoreExplicit, closeTo(0.066666667, 1e-9));
      expect(scoreFolder, closeTo(0.041666667, 1e-9));
      expect(scoreImplicit, closeTo(0.005, 1e-9));
      expect(scoreExplicit, greaterThan(scoreFolder));
      expect(scoreFolder, greaterThan(scoreImplicit));
      expect(scoreImplicit, greaterThan(0.0));
    });

    test('applies 2:1 explicit negative asymmetry and multi-tag dilution', () {
      final conflict = engine.buildProfile(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 1,
            vote: TagFeedbackVote.like,
            tags: const <String>['alpha'],
            timestamp: baseTime,
          ),
          TagFeedbackRecord(
            workId: 2,
            vote: TagFeedbackVote.dislike,
            tags: const <String>['alpha'],
            timestamp: baseTime,
          ),
        ],
        referenceTime: baseTime,
      );
      expect(conflict.affinityOf('alpha'), lessThan(0.0));

      final diluted = engine.buildProfile(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 10,
            vote: TagFeedbackVote.like,
            tags: const <String>['solo'],
            timestamp: baseTime,
          ),
          TagFeedbackRecord(
            workId: 11,
            vote: TagFeedbackVote.like,
            tags: const <String>['pair_a', 'pair_b'],
            timestamp: baseTime,
          ),
        ],
        referenceTime: baseTime,
      );
      expect(
        diluted.affinityOf('solo'),
        greaterThan(diluted.affinityOf('pair_a')),
      );
      expect(diluted.affinityOf('pair_a'), diluted.affinityOf('pair_b'));
    });
  });

  group('TagRecommendationEngine bounded implicit reading progress', () {
    test(
      'scales monotonically with progress and bounds extreme page counts',
      () {
        final profile = engine.buildProfile(
          readingHistory: <TagReadingRecord>[
            TagReadingRecord(
              workId: 1,
              tags: const <String>['t_neg_page'],
              lastPage: -5,
              totalPages: 20,
              viewedAt: baseTime,
            ),
            TagReadingRecord(
              workId: 2,
              tags: const <String>['t_opened'],
              lastPage: 0,
              totalPages: 20,
              viewedAt: baseTime,
            ),
            TagReadingRecord(
              workId: 3,
              tags: const <String>['t_partial'],
              lastPage: 4,
              totalPages: 20,
              viewedAt: baseTime,
            ),
            TagReadingRecord(
              workId: 4,
              tags: const <String>['t_unknown_huge'],
              lastPage: 999999,
              totalPages: null,
              viewedAt: baseTime,
            ),
            TagReadingRecord(
              workId: 5,
              tags: const <String>['t_half'],
              lastPage: 10,
              totalPages: 20,
              viewedAt: baseTime,
            ),
            TagReadingRecord(
              workId: 6,
              tags: const <String>['t_finished'],
              lastPage: 20,
              totalPages: 20,
              viewedAt: baseTime,
            ),
            TagReadingRecord(
              workId: 7,
              tags: const <String>['t_over_total'],
              lastPage: 500,
              totalPages: 20,
              viewedAt: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        expect(
          profile.affinityOf('t_neg_page'),
          profile.affinityOf('t_opened'),
        );
        expect(
          profile.affinityOf('t_partial'),
          greaterThan(profile.affinityOf('t_opened')),
        );
        expect(
          profile.affinityOf('t_half'),
          greaterThan(profile.affinityOf('t_partial')),
        );
        expect(
          profile.affinityOf('t_unknown_huge'),
          lessThan(profile.affinityOf('t_half')),
        );
        expect(
          profile.affinityOf('t_finished'),
          greaterThan(profile.affinityOf('t_half')),
        );
        expect(
          profile.affinityOf('t_over_total'),
          profile.affinityOf('t_finished'),
        );
      },
    );

    test(
      'dedups repeated opens per workId and caps mass implicit reading below one dislike',
      () {
        final repeatedSingle = engine.buildProfile(
          readingHistory: <TagReadingRecord>[
            for (var i = 0; i < 10; i++)
              TagReadingRecord(
                workId: 300,
                tags: const <String>['alpha'],
                lastPage: i == 3 ? 20 : 1,
                totalPages: 20,
                viewedAt: baseTime,
              ),
          ],
          referenceTime: baseTime,
        );
        expect(repeatedSingle.channelStats.implicitWorkCount, 1);
        expect(repeatedSingle.affinityOf('alpha'), closeTo(0.005, 1e-9));

        final massImplicitVsOneDislike = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 9999,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['spam_tag'],
              timestamp: baseTime,
            ),
          ],
          readingHistory: <TagReadingRecord>[
            for (var id = 1; id <= 60; id++)
              TagReadingRecord(
                workId: id,
                tags: const <String>['spam_tag'],
                lastPage: 40,
                totalPages: 40,
                isFinished: true,
                viewedAt: baseTime,
              ),
          ],
          referenceTime: baseTime,
        );

        final affinity = massImplicitVsOneDislike.tagAffinities['spam_tag']!;
        expect(affinity.implicitContribution, lessThanOrEqualTo(0.075));
        expect(affinity.score, lessThan(0.0));
      },
    );
  });

  group('TagRecommendationEngine imported weights & exclusions', () {
    test('supports bounded imported +/- tags and ignores invalid values', () {
      final result = engine.recommend(
        importedTagWeights: <String, double>{
          'Sci-Fi': 0.5,
          '  sci-fi  ': 0.3,
          'Horror': -0.6,
          'Overflow': 50.0,
          'Underflow': -50.0,
          'InvalidNan': double.nan,
          'InvalidInf': double.infinity,
          'NeutralZero': 0.0,
        },
        candidates: const <TagWorkCandidate>[
          TagWorkCandidate(workId: 1, tags: <String>['horror']),
          TagWorkCandidate(workId: 2, tags: <String>[]),
          TagWorkCandidate(workId: 3, tags: <String>['sci-fi']),
          TagWorkCandidate(workId: 4, tags: <String>['overflow']),
          TagWorkCandidate(workId: 5, tags: <String>['underflow']),
        ],
      );

      expect(result.profile.affinityOf('sci-fi'), closeTo(0.16, 1e-9));
      expect(result.profile.affinityOf('horror'), closeTo(-0.12, 1e-9));
      expect(result.profile.affinityOf('overflow'), closeTo(0.20, 1e-9));
      expect(result.profile.affinityOf('underflow'), closeTo(-0.20, 1e-9));
      expect(result.profile.tagAffinities.containsKey('invalidnan'), isFalse);
      expect(result.profile.tagAffinities.containsKey('invalidinf'), isFalse);
      expect(result.profile.tagAffinities.containsKey('neutralzero'), isFalse);

      // Negative imported tags demote below untagged without deleting.
      expect(result.items.map((item) => item.workId).toList(), <int>[
        4,
        3,
        2,
        1,
        5,
      ]);
      expect(result.excludedCount, 0);
    });

    test('hard-excludes tags before stats and removes excluded candidates', () {
      final result = engine.recommend(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 1,
            vote: TagFeedbackVote.like,
            tags: const <String>['Blocked', 'Good'],
            timestamp: baseTime,
          ),
        ],
        importedTagWeights: const <String, double>{'blocked': 1.0},
        excludedTags: const <String>['  BLOCKED '],
        orderedTags: const <String>['blocked', 'good'],
        candidates: const <TagWorkCandidate>[
          TagWorkCandidate(workId: 10, tags: <String>['good']),
          TagWorkCandidate(workId: 11, tags: <String>['good', 'blocked']),
          // Duplicate candidate workId 12 adds an excluded tag on second entry.
          TagWorkCandidate(workId: 12, tags: <String>['good']),
          TagWorkCandidate(workId: 12, tags: <String>['BLOCKED']),
          TagWorkCandidate(workId: 13, tags: <String>[]),
        ],
        referenceTime: baseTime,
      );

      // 'blocked' stripped before 1/|T_i|, so 'good' receives full share 1.0.
      expect(result.profile.isExcluded('blocked'), isTrue);
      expect(result.profile.affinityOf('blocked'), 0.0);
      expect(result.profile.tagAffinities.containsKey('blocked'), isFalse);
      expect(result.profile.orderedTags, <String>['good']);
      expect(result.profile.affinityOf('good'), closeTo(0.066666667, 1e-9));

      expect(result.excludedCount, 2);
      expect(result.excludedWorkIds, <int>[11, 12]);
      expect(result.deduplicatedCandidateCount, 1);
      expect(result.items.map((item) => item.workId).toList(), <int>[10, 13]);
    });
  });

  group('TagRecommendationEngine explainable stable ranking & boundaries', () {
    test('does not infer or split multi-word tags into sub-keywords', () {
      final result = engine.recommend(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 1,
            vote: TagFeedbackVote.like,
            tags: const <String>['sci-fi fantasy'],
            timestamp: baseTime,
          ),
        ],
        candidates: const <TagWorkCandidate>[
          TagWorkCandidate(workId: 10, tags: <String>['sci-fi']),
          TagWorkCandidate(workId: 11, tags: <String>['fantasy']),
          TagWorkCandidate(workId: 12, tags: <String>['Sci-Fi   Fantasy']),
        ],
        referenceTime: baseTime,
      );

      expect(result.items.map((item) => item.workId).toList(), <int>[
        12,
        10,
        11,
      ]);
      expect(result.items[0].status, TagCandidateStatus.scored);
      expect(result.items[1].status, TagCandidateStatus.neutral);
      expect(result.items[1].score, 0.0);
      expect(result.items[2].status, TagCandidateStatus.neutral);
      expect(result.items[2].score, 0.0);
    });

    test(
      'uses orderedTags only for cold-start / tie-break and stays deterministic',
      () {
        const candidates = <TagWorkCandidate>[
          TagWorkCandidate(workId: 30, tags: <String>['other']),
          TagWorkCandidate(workId: 31, tags: <String>['second']),
          TagWorkCandidate(workId: 32, tags: <String>['first']),
          TagWorkCandidate(workId: 33, tags: <String>[]),
          TagWorkCandidate(workId: 34, tags: <String>['first']),
        ];

        final firstRun = engine.recommend(
          orderedTags: const <String>['first', 'second'],
          candidates: candidates,
        );
        final secondRun = engine.recommend(
          orderedTags: const <String>['first', 'second'],
          candidates: candidates,
        );

        expect(firstRun.profile.isColdStart, isTrue);
        expect(firstRun.items.map((item) => item.workId).toList(), <int>[
          32,
          34,
          31,
          30,
          33,
        ]);
        expect(
          secondRun.items.map((item) => item.workId).toList(),
          firstRun.items.map((item) => item.workId).toList(),
        );
        // orderedTags never adds numeric score.
        for (final item in firstRun.items) {
          expect(item.score, 0.0);
        }
        expect(firstRun.items.first.bestOrderedTagRank, 0);
        expect(firstRun.items.first.explanation, contains('first'));
      },
    );

    test(
      'merges duplicate candidates, preserves unidentified items, respects limits',
      () {
        final result = engine.recommend(
          importedTagWeights: const <String, double>{'alpha': 0.5, 'beta': 0.4},
          candidates: const <TagWorkCandidate>[
            TagWorkCandidate(workId: 100, tags: <String>['alpha']),
            TagWorkCandidate(workId: 0, tags: <String>['beta']),
            TagWorkCandidate(workId: 0, tags: <String>['alpha']),
            TagWorkCandidate(workId: 100, tags: <String>['beta', 'alpha']),
          ],
        );

        expect(result.deduplicatedCandidateCount, 1);
        expect(result.items.length, 3);
        // Merged workId 100 combines alpha (0.10) + beta (0.08) = 0.18 with the
        // shared 15% multi-match bonus (1 + 0.15 * (1 - 1/2) = 1.075) => 0.1935.
        expect(result.items[0].workId, 100);
        expect(result.items[0].score, closeTo(0.1935, 1e-9));
        expect(result.items[0].contributions.length, 2);
        expect(result.items[0].contributions.first.canonicalTag, 'alpha');

        // Both unidentified (workId == 0) items remain distinct.
        expect(result.items[1].workId, 0);
        expect(result.items[1].score, closeTo(0.10, 1e-9));
        expect(result.items[2].workId, 0);
        expect(result.items[2].score, closeTo(0.08, 1e-9));

        final limited = engine.rankCandidates(
          profile: result.profile,
          candidates: const <TagWorkCandidate>[
            TagWorkCandidate(workId: 100, tags: <String>['alpha']),
            TagWorkCandidate(workId: 101, tags: <String>['beta']),
          ],
          limit: 1,
        );
        expect(limited.items.length, 1);
        expect(limited.items.single.workId, 100);

        final zeroLimit = engine.rankCandidates(
          profile: result.profile,
          candidates: const <TagWorkCandidate>[
            TagWorkCandidate(workId: 100, tags: <String>['alpha']),
          ],
          limit: 0,
        );
        expect(zeroLimit.items, isEmpty);
      },
    );

    test(
      'applies time decay, ignores future events and invalid workIds, caps folder',
      () {
        const cappedEngine = TagRecommendationEngine(
          config: TagEngineConfig(maxFolderWorks: 2),
        );

        final profile = cappedEngine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 0,
              vote: TagFeedbackVote.like,
              tags: const <String>['invalid_id'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['future_tag'],
              timestamp: baseTime.add(const Duration(days: 1)),
            ),
          ],
          folderItems: <TagFolderRecord>[
            TagFolderRecord(
              workId: 10,
              tags: const <String>['folder_a'],
              capturedAt: baseTime,
            ),
            TagFolderRecord(
              workId: 11,
              tags: const <String>['folder_b'],
              capturedAt: baseTime,
            ),
            TagFolderRecord(
              workId: 12,
              tags: const <String>['folder_overflow'],
              capturedAt: baseTime,
            ),
          ],
          readingHistory: <TagReadingRecord>[
            TagReadingRecord(
              workId: 20,
              tags: const <String>['fresh_read'],
              lastPage: 20,
              totalPages: 20,
              isFinished: true,
              viewedAt: baseTime,
            ),
            TagReadingRecord(
              workId: 21,
              tags: const <String>['stale_read'],
              lastPage: 20,
              totalPages: 20,
              isFinished: true,
              viewedAt: baseTime.subtract(const Duration(days: 60)),
            ),
          ],
          referenceTime: baseTime,
        );

        expect(profile.channelStats.ignoredInvalidWorkCount, 1);
        expect(profile.channelStats.ignoredFutureEventCount, 1);
        expect(profile.channelStats.folderWorkCount, 2);
        expect(profile.affinityOf('invalid_id'), 0.0);
        expect(profile.affinityOf('future_tag'), 0.0);
        expect(profile.affinityOf('folder_overflow'), 0.0);
        expect(profile.affinityOf('fresh_read'), closeTo(0.008333333, 1e-9));
        expect(profile.affinityOf('stale_read'), closeTo(0.005988308, 1e-9));
        expect(
          profile.affinityOf('fresh_read'),
          greaterThan(profile.affinityOf('stale_read')),
        );
      },
    );

    test(
      'smooth implicit saturation strictly separates 20 reads from 5 reads and stays <= 0.075',
      () {
        final profile = engine.buildProfile(
          readingHistory: <TagReadingRecord>[
            for (var i = 1; i <= 20; i++)
              TagReadingRecord(
                workId: i,
                tags: const <String>[
                  'deep_tag',
                  'filler_1',
                  'filler_2',
                  'filler_3',
                  'filler_4',
                ],
                lastPage: 30,
                totalPages: 30,
                isFinished: true,
                viewedAt: baseTime,
              ),
            for (var i = 21; i <= 25; i++)
              TagReadingRecord(
                workId: i,
                tags: const <String>[
                  'light_tag',
                  'other_1',
                  'other_2',
                  'other_3',
                  'other_4',
                ],
                lastPage: 30,
                totalPages: 30,
                isFinished: true,
                viewedAt: baseTime,
              ),
          ],
          referenceTime: baseTime,
        );

        final deep = profile.tagAffinities['deep_tag']!;
        final light = profile.tagAffinities['light_tag']!;
        expect(
          deep.implicitContribution,
          greaterThan(light.implicitContribution),
        );
        expect(deep.score, greaterThan(light.score));
        expect(deep.implicitContribution, lessThanOrEqualTo(0.075));
        expect(light.implicitContribution, lessThanOrEqualTo(0.075));
      },
    );

    test(
      '5 explicit dislikes on 20-tag works pull a 10-of-50 folder tag net negative',
      () {
        final folderItems = <TagFolderRecord>[
          for (var i = 1; i <= 50; i++)
            TagFolderRecord(
              workId: i,
              tags: <String>[
                'core_common',
                if (i <= 10) 'unwanted_tag',
                for (var t = 0; t < (i <= 10 ? 18 : 19); t++) 'f_${i}_$t',
              ],
              capturedAt: baseTime,
            ),
        ];
        final feedback = <TagFeedbackRecord>[
          for (var i = 1; i <= 5; i++)
            TagFeedbackRecord(
              workId: 1000 + i,
              vote: TagFeedbackVote.dislike,
              tags: <String>[
                'unwanted_tag',
                for (var t = 0; t < 19; t++) 'd_${i}_$t',
              ],
              timestamp: baseTime,
            ),
        ];

        final profile = engine.buildProfile(
          folderItems: folderItems,
          feedback: feedback,
          referenceTime: baseTime,
        );

        final affinity = profile.tagAffinities['unwanted_tag']!;
        expect(affinity.folderContribution, greaterThan(0.0));
        expect(affinity.explicitContribution, lessThan(0.0));
        expect(affinity.score, lessThan(0.0));
      },
    );

    test(
      'folder snapshot timestamps decay gradually toward folderDecayFloor while null retains 1.0',
      () {
        TagPreferenceProfile buildFolderAt(DateTime? capturedAt) =>
            engine.buildProfile(
              folderItems: <TagFolderRecord>[
                TagFolderRecord(
                  workId: 1,
                  tags: const <String>['folder_tag'],
                  capturedAt: capturedAt,
                ),
              ],
              referenceTime: baseTime,
            );

        final nullTime = buildFolderAt(null).affinityOf('folder_tag');
        final fresh = buildFolderAt(baseTime).affinityOf('folder_tag');
        final aged180 = buildFolderAt(
          baseTime.subtract(const Duration(days: 180)),
        ).affinityOf('folder_tag');
        final aged730 = buildFolderAt(
          baseTime.subtract(const Duration(days: 730)),
        ).affinityOf('folder_tag');

        expect(nullTime, closeTo(fresh, 1e-9));
        expect(aged180 / fresh, closeTo(0.50, 1e-6));
        expect(aged730 / fresh, closeTo(0.35, 1e-6));
      },
    );

    test(
      'supports custom canonicalizer hook without external dependencies',
      () {
        String syntheticFold(String raw) {
          final base = defaultCanonicalizeTag(raw);
          return base.replaceAll('trad_tag', 'simp_tag');
        }

        final customEngine = TagRecommendationEngine(
          canonicalizer: syntheticFold,
        );
        final result = customEngine.recommend(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['TRAD_TAG'],
              timestamp: baseTime,
            ),
          ],
          candidates: const <TagWorkCandidate>[
            TagWorkCandidate(workId: 2, tags: <String>['simp_tag']),
            TagWorkCandidate(workId: 3, tags: <String>['other']),
          ],
          referenceTime: baseTime,
        );

        expect(result.profile.affinityOf('TRAD_TAG'), greaterThan(0.0));
        expect(
          result.profile.affinityOf('simp_tag'),
          result.profile.affinityOf('TRAD_TAG'),
        );
        expect(result.items.first.workId, 2);
        expect(result.items.first.score, greaterThan(0.0));
      },
    );
  });
}
