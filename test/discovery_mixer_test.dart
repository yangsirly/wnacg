import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart'
    show buildImportedOrderedTagWeights;
import 'package:wnacg/lab/recommend/tag_engine.dart';

ComicSimple _comic(
  int id, {
  String? title,
  String? cover,
  int favouriteId = 0,
}) {
  return ComicSimple(
    id: id,
    cover: cover ?? 'https://example.invalid/c/$id.jpg',
    title: title ?? 'Work $id',
    favouriteId: favouriteId,
  );
}

void main() {
  const engine = TagRecommendationEngine();
  final baseTime = DateTime.utc(2026, 12, 16, 12);

  group('suggestedDiscoveryTags', () {
    test('returns empty for cold-start profile and non-positive limits', () {
      final emptyProfile = engine.buildProfile(referenceTime: baseTime);

      expect(suggestedDiscoveryTags(emptyProfile), isEmpty);
      expect(suggestedDiscoveryTags(emptyProfile, limit: 0), isEmpty);
      expect(suggestedDiscoveryTags(emptyProfile, limit: -3), isEmpty);

      final likedProfile = engine.buildProfile(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 1,
            vote: TagFeedbackVote.like,
            tags: const <String>['Alpha'],
            timestamp: baseTime,
          ),
        ],
        referenceTime: baseTime,
      );
      expect(suggestedDiscoveryTags(likedProfile, limit: 0), isEmpty);
      expect(suggestedDiscoveryTags(likedProfile, limit: -1), isEmpty);
    });

    test('enforces signal priority explicit > folder > imported > reading', () {
      final profile = engine.buildProfile(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 1,
            vote: TagFeedbackVote.like,
            tags: const <String>['ExplicitTag'],
            timestamp: baseTime,
          ),
          TagFeedbackRecord(
            workId: 5,
            vote: TagFeedbackVote.like,
            tags: const <String>['ExplicitTag'],
            timestamp: baseTime,
          ),
        ],
        folderItems: <TagFolderRecord>[
          TagFolderRecord(
            workId: 2,
            tags: const <String>['FolderTag'],
            capturedAt: baseTime,
          ),
          TagFolderRecord(
            workId: 3,
            tags: const <String>['FolderTag'],
            capturedAt: baseTime,
          ),
        ],
        importedTagWeights: buildImportedOrderedTagWeights(const <String>[
          'ImportedTag',
        ]),
        readingHistory: <TagReadingRecord>[
          TagReadingRecord(
            workId: 4,
            tags: const <String>['ReadingTag'],
            lastPage: 24,
            totalPages: 24,
            isFinished: true,
            viewedAt: baseTime,
          ),
        ],
        referenceTime: baseTime,
      );

      expect(suggestedDiscoveryTags(profile, limit: 3), <String>[
        'ExplicitTag',
        'FolderTag',
        'ImportedTag',
      ]);
      expect(suggestedDiscoveryTags(profile, limit: 4), <String>[
        'ExplicitTag',
        'FolderTag',
        'ImportedTag',
        'ReadingTag',
      ]);
    });

    test('ranks fresher and deeper reading above shallow or decayed reads', () {
      final profile = engine.buildProfile(
        readingHistory: <TagReadingRecord>[
          TagReadingRecord(
            workId: 1,
            tags: const <String>['OpenedOnly'],
            lastPage: 1,
            totalPages: 40,
            viewedAt: baseTime,
          ),
          TagReadingRecord(
            workId: 2,
            tags: const <String>['FinishedStale'],
            lastPage: 40,
            totalPages: 40,
            isFinished: true,
            viewedAt: baseTime.subtract(const Duration(days: 28)),
          ),
          TagReadingRecord(
            workId: 3,
            tags: const <String>['FinishedFresh'],
            lastPage: 40,
            totalPages: 40,
            isFinished: true,
            viewedAt: baseTime,
          ),
        ],
        referenceTime: baseTime,
      );

      expect(suggestedDiscoveryTags(profile, limit: 3), <String>[
        'FinishedFresh',
        'FinishedStale',
        'OpenedOnly',
      ]);
    });

    test(
      'filters excluded and disliked tags even if present in orderedTags',
      () {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['Liked'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 2,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['Disliked'],
              timestamp: baseTime,
            ),
          ],
          excludedTags: const <String>['  BLOCKED  '],
          orderedTags: const <String>[
            'blocked',
            'disliked',
            'liked',
            'fallback',
          ],
          referenceTime: baseTime,
        );

        expect(suggestedDiscoveryTags(profile, limit: 5), <String>[
          'Liked',
          'fallback',
        ]);
      },
    );

    test(
      'backfills sparse and cold-start profiles from orderedTags deterministically',
      () {
        final coldStart = engine.buildProfile(
          orderedTags: const <String>['First', 'Second', 'Third', 'Fourth'],
          referenceTime: baseTime,
        );
        expect(suggestedDiscoveryTags(coldStart, limit: 3), <String>[
          'first',
          'second',
          'third',
        ]);

        final tiedPositive = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['Alpha'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 2,
              vote: TagFeedbackVote.like,
              tags: const <String>['Beta'],
              timestamp: baseTime,
            ),
          ],
          orderedTags: const <String>['beta', 'alpha', 'gamma'],
          referenceTime: baseTime,
        );
        expect(suggestedDiscoveryTags(tiedPositive, limit: 3), <String>[
          'Beta',
          'Alpha',
          'gamma',
        ]);
      },
    );

    test(
      'ignores non-finite affinities and hand-constructed excluded leaks',
      () {
        final manualProfile = TagPreferenceProfile(
          tagAffinities: const <String, TagAffinity>{
            'nan_tag': TagAffinity(
              canonicalTag: 'nan_tag',
              displayTag: 'NaNTag',
              score: double.nan,
              explicitContribution: 0.0,
              folderContribution: 0.0,
              importedContribution: 0.0,
              implicitContribution: 0.0,
            ),
            'inf_tag': TagAffinity(
              canonicalTag: 'inf_tag',
              displayTag: 'InfTag',
              score: double.infinity,
              explicitContribution: 0.0,
              folderContribution: 0.0,
              importedContribution: 0.0,
              implicitContribution: 0.0,
            ),
            'blocked': TagAffinity(
              canonicalTag: 'blocked',
              displayTag: 'Blocked',
              score: 0.9,
              explicitContribution: 0.9,
              folderContribution: 0.0,
              importedContribution: 0.0,
              implicitContribution: 0.0,
            ),
            'valid': TagAffinity(
              canonicalTag: 'valid',
              displayTag: 'ValidTag',
              score: 0.2,
              explicitContribution: 0.2,
              folderContribution: 0.0,
              importedContribution: 0.0,
              implicitContribution: 0.0,
            ),
          },
          excludedTags: const <String>{'blocked'},
          orderedTags: const <String>['blocked', 'valid'],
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
            explicitReliability: 0.5,
            folderReliability: 0.0,
            implicitReliability: 0.0,
          ),
          referenceTime: baseTime,
        );

        expect(suggestedDiscoveryTags(manualProfile, limit: 3), <String>[
          'ValidTag',
        ]);
      },
    );
  });

  group('mixDiscovery sparse, empty, invalid IDs, and exclusions', () {
    test(
      'returns empty for empty byTag, blank keys, empty lists, or limit <= 0',
      () {
        final profile = engine.buildProfile(
          importedTagWeights: const <String, double>{'alpha': 0.5},
          referenceTime: baseTime,
        );

        expect(
          mixDiscovery(
            profile: profile,
            byTag: const <String, List<ComicSimple>>{},
            excludedIds: const <int>{},
          ),
          isEmpty,
        );
        expect(
          mixDiscovery(
            profile: profile,
            byTag: <String, List<ComicSimple>>{
              '': <ComicSimple>[_comic(10)],
              '   \t\n  ': <ComicSimple>[_comic(11)],
              '\x00\x1F': <ComicSimple>[_comic(12)],
              'alpha': const <ComicSimple>[],
            },
            excludedIds: const <int>{},
          ),
          isEmpty,
        );
        expect(
          mixDiscovery(
            profile: profile,
            byTag: <String, List<ComicSimple>>{
              'alpha': <ComicSimple>[_comic(10)],
            },
            excludedIds: const <int>{},
            limit: 0,
          ),
          isEmpty,
        );
        expect(
          mixDiscovery(
            profile: profile,
            byTag: <String, List<ComicSimple>>{
              'alpha': <ComicSimple>[_comic(10)],
            },
            excludedIds: const <int>{},
            limit: -5,
          ),
          isEmpty,
        );
      },
    );

    test(
      'excludes invalid/zero IDs, excludedIds, seenIds, and profile history/folder/feedback IDs',
      () {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['alpha'],
              timestamp: baseTime,
            ),
          ],
          folderItems: <TagFolderRecord>[
            TagFolderRecord(
              workId: 2,
              tags: const <String>['alpha'],
              capturedAt: baseTime,
            ),
          ],
          readingHistory: <TagReadingRecord>[
            TagReadingRecord(
              workId: 3,
              tags: const <String>['alpha'],
              lastPage: 10,
              totalPages: 20,
              viewedAt: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        final picks = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'alpha': <ComicSimple>[
              _comic(0),
              _comic(-1),
              _comic(-999),
              _comic(1), // explicit feedback in profile
              _comic(2), // folder snapshot in profile
              _comic(3), // reading history in profile
              _comic(4), // caller excludedIds
              _comic(5), // caller seenIds
              _comic(100), // genuinely new
            ],
          },
          excludedIds: const <int>{4},
          seenIds: const <int>{5},
        );

        expect(picks.map((p) => p.comic.id).toList(), <int>[100]);
      },
    );

    test(
      'hard-excludes comics appearing under an excluded tag regardless of map key order',
      () {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['Good'],
              timestamp: baseTime,
            ),
          ],
          excludedTags: const <String>['blocked'],
          referenceTime: baseTime,
        );

        final forward = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'Good': <ComicSimple>[_comic(10), _comic(11)],
            '  BLOCKED  ': <ComicSimple>[_comic(11), _comic(12)],
          },
          excludedIds: const <int>{},
        );

        final reversed = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            '  BLOCKED  ': <ComicSimple>[_comic(11), _comic(12)],
            'Good': <ComicSimple>[_comic(10), _comic(11)],
          },
          excludedIds: const <int>{},
        );

        expect(forward.map((p) => p.comic.id).toList(), <int>[10]);
        expect(reversed, equals(forward));
      },
    );

    test('never infers tags from titles or penalizes unobserved tags', () {
      final profile = engine.buildProfile(
        feedback: <TagFeedbackRecord>[
          TagFeedbackRecord(
            workId: 1,
            vote: TagFeedbackVote.like,
            tags: const <String>['Good'],
            timestamp: baseTime,
          ),
          TagFeedbackRecord(
            workId: 2,
            vote: TagFeedbackVote.like,
            tags: const <String>['Other'],
            timestamp: baseTime,
          ),
        ],
        excludedTags: const <String>['blocked'],
        referenceTime: baseTime,
      );

      final titleHasBlockedWord = _comic(
        50,
        title: 'blocked other secret tag in title',
      );

      final singleTagResult = mixDiscovery(
        profile: profile,
        byTag: <String, List<ComicSimple>>{
          'Good': <ComicSimple>[titleHasBlockedWord],
        },
        excludedIds: const <int>{},
      );

      final twoTagResult = mixDiscovery(
        profile: profile,
        byTag: <String, List<ComicSimple>>{
          'Good': <ComicSimple>[titleHasBlockedWord],
          'Other': <ComicSimple>[_comic(51)],
        },
        excludedIds: const <int>{},
      );

      expect(singleTagResult.length, 1);
      expect(singleTagResult.single.comic.id, 50);
      expect(singleTagResult.single.matchedTags, <String>['Good']);

      final pick50InTwoTags = twoTagResult.firstWhere((p) => p.comic.id == 50);
      expect(pick50InTwoTags.matchedTags, <String>['Good']);
      expect(pick50InTwoTags.score, singleTagResult.single.score);
    });
  });

  group('mixDiscovery normalization, deduplication, and malicious inputs', () {
    test(
      'normalizes duplicate tag variants and comic repeats without inflating score',
      () {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['Sci-Fi'],
              timestamp: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        final baseline = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'Sci-Fi': <ComicSimple>[_comic(100)],
          },
          excludedIds: const <int>{},
        );

        final noisy = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'Sci-Fi': <ComicSimple>[_comic(100), _comic(100), _comic(100)],
            '  sci-fi  ': <ComicSimple>[_comic(100)],
            'SCI-FI\t\n\x07': <ComicSimple>[_comic(100)],
          },
          excludedIds: const <int>{},
        );

        expect(noisy.length, 1);
        expect(noisy.single.comic.id, 100);
        expect(noisy.single.matchedTags, <String>['Sci-Fi']);
        expect(noisy.single.score, baseline.single.score);
      },
    );

    test(
      'merges duplicate comic metadata deterministically independent of map key order',
      () {
        final profile = engine.buildProfile(
          importedTagWeights: const <String, double>{'alpha': 0.6, 'beta': 0.4},
          referenceTime: baseTime,
        );

        final sparse = _comic(200, title: '', cover: '');
        final complete = _comic(
          200,
          title: 'Complete Title',
          cover: 'https://example.invalid/full.jpg',
        );

        final orderA = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'alpha': <ComicSimple>[sparse, _comic(201)],
            'beta': <ComicSimple>[complete, _comic(202)],
          },
          excludedIds: const <int>{},
        );

        final orderB = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'beta': <ComicSimple>[complete, _comic(202)],
            'alpha': <ComicSimple>[sparse, _comic(201)],
          },
          excludedIds: const <int>{},
        );

        expect(orderA, equals(orderB));
        expect(orderA.first.comic, complete);
        expect(orderA.first.matchedTags, <String>['alpha', 'beta']);
      },
    );

    test('stays deterministic and bounded on large multi-tag inputs', () {
      final weights = <String, double>{
        for (var t = 0; t < 40; t++) 'tag_$t': 0.8 - (t * 0.015),
      };
      final profile = engine.buildProfile(
        importedTagWeights: weights,
        referenceTime: baseTime,
      );

      final byTag = <String, List<ComicSimple>>{
        for (var t = 0; t < 40; t++)
          'tag_$t': <ComicSimple>[
            for (var i = 0; i < 30; i++) _comic(1000 + t * 20 + i),
          ],
      };

      final run1 = mixDiscovery(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        limit: 30,
      );
      final run2 = mixDiscovery(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        limit: 30,
      );

      expect(run1.length, 30);
      expect(run2, equals(run1));
      expect(run1.map((p) => p.comic.id).toSet().length, 30);
      for (final pick in run1) {
        expect(pick.score.isFinite, isTrue);
        expect(pick.matchedTags, isNotEmpty);
      }
    });
  });

  group('mixDiscovery weights, multi-tag support, freshness, and signal priority', () {
    test(
      'rewards multi-tag corroboration while preserving explicit > imported > reading priority',
      () {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['Explicit'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 2,
              vote: TagFeedbackVote.like,
              tags: const <String>['Explicit'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 3,
              vote: TagFeedbackVote.like,
              tags: const <String>['Explicit'],
              timestamp: baseTime,
            ),
          ],
          importedTagWeights: buildImportedOrderedTagWeights(const <String>[
            'Imported',
          ]),
          readingHistory: <TagReadingRecord>[
            TagReadingRecord(
              workId: 4,
              tags: const <String>['ReadA'],
              lastPage: 20,
              totalPages: 20,
              isFinished: true,
              viewedAt: baseTime,
            ),
            TagReadingRecord(
              workId: 5,
              tags: const <String>['ReadB'],
              lastPage: 20,
              totalPages: 20,
              isFinished: true,
              viewedAt: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        final picks = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'Explicit': <ComicSimple>[_comic(10), _comic(11)],
            'Imported': <ComicSimple>[_comic(10), _comic(12)],
            'ReadA': <ComicSimple>[_comic(13), _comic(14)],
            'ReadB': <ComicSimple>[_comic(13)],
          },
          excludedIds: const <int>{},
        );

        expect(picks.map((p) => p.comic.id).toList(), <int>[
          10,
          11,
          12,
          13,
          14,
        ]);
        // Multi-tag Explicit+Imported beats single Explicit.
        expect(picks[0].matchedTags, <String>['Explicit', 'Imported']);
        expect(picks[0].score, greaterThan(picks[1].score));
        // Strong Explicit single-tag still beats weak ReadA+ReadB multi-tag.
        expect(picks[1].score, greaterThan(picks[3].score));
        // Weak ReadA+ReadB multi-tag still beats single ReadA.
        expect(picks[3].matchedTags, <String>['ReadA', 'ReadB']);
        expect(picks[3].score, greaterThan(picks[4].score));
      },
    );

    test(
      'preserves within-tag freshness order and reading recency/depth priority',
      () {
        final profile = engine.buildProfile(
          readingHistory: <TagReadingRecord>[
            TagReadingRecord(
              workId: 1,
              tags: const <String>['FreshTag'],
              lastPage: 30,
              totalPages: 30,
              isFinished: true,
              viewedAt: baseTime,
            ),
            TagReadingRecord(
              workId: 2,
              tags: const <String>['StaleTag'],
              lastPage: 30,
              totalPages: 30,
              isFinished: true,
              viewedAt: baseTime.subtract(const Duration(days: 28)),
            ),
          ],
          referenceTime: baseTime,
        );

        final picks = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'FreshTag': <ComicSimple>[_comic(301), _comic(302), _comic(303)],
            'StaleTag': <ComicSimple>[_comic(401), _comic(402)],
          },
          excludedIds: const <int>{},
        );

        final freshOrder = picks
            .where((p) => p.matchedTags.contains('FreshTag'))
            .map((p) => p.comic.id)
            .toList();
        final staleOrder = picks
            .where((p) => p.matchedTags.contains('StaleTag'))
            .map((p) => p.comic.id)
            .toList();

        expect(freshOrder, <int>[301, 302, 303]);
        expect(staleOrder, <int>[401, 402]);
        expect(picks.first.comic.id, 301);
        final freshPick = picks.firstWhere((p) => p.comic.id == 301);
        final stalePick = picks.firstWhere((p) => p.comic.id == 401);
        expect(freshPick.score, greaterThan(stalePick.score));
      },
    );

    test(
      'preserves positive > neutral > negative tiers without boosting disliked overlaps',
      () {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['Liked'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 2,
              vote: TagFeedbackVote.like,
              tags: const <String>['Liked'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 3,
              vote: TagFeedbackVote.like,
              tags: const <String>['Liked'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 4,
              vote: TagFeedbackVote.dislike,
              tags: const <String>['Disliked'],
              timestamp: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        final picks = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'Liked': <ComicSimple>[_comic(10), _comic(11)],
            'Disliked': <ComicSimple>[_comic(11), _comic(13)],
            'UnknownTag': <ComicSimple>[_comic(12)],
          },
          excludedIds: const <int>{},
        );

        expect(picks.map((p) => p.comic.id).toList(), <int>[10, 11, 12, 13]);
        expect(picks[0].score, greaterThan(picks[1].score));
        expect(picks[1].score, greaterThan(0.0));
        expect(picks[2].score, 0.0);
        expect(picks[3].score, lessThan(0.0));
      },
    );

    test(
      'supports cold-start orderedTags priority and empty-profile multi-tag overlap',
      () {
        final orderedOnly = engine.buildProfile(
          orderedTags: const <String>['first', 'second'],
          referenceTime: baseTime,
        );

        final orderedPicks = mixDiscovery(
          profile: orderedOnly,
          byTag: <String, List<ComicSimple>>{
            'first': <ComicSimple>[_comic(10), _comic(11)],
            'second': <ComicSimple>[_comic(10), _comic(12)],
            'unknown': <ComicSimple>[_comic(13)],
          },
          excludedIds: const <int>{},
        );

        expect(orderedPicks.map((p) => p.comic.id).toList(), <int>[
          10,
          11,
          12,
          13,
        ]);
        expect(orderedPicks[0].score, greaterThan(orderedPicks[1].score));
        expect(orderedPicks[1].score, greaterThan(orderedPicks[2].score));
        expect(orderedPicks[2].score, greaterThan(0.0));
        expect(orderedPicks[3].score, 0.0);

        final emptyProfile = engine.buildProfile(referenceTime: baseTime);
        final coldPicks = mixDiscovery(
          profile: emptyProfile,
          byTag: <String, List<ComicSimple>>{
            'tagA': <ComicSimple>[_comic(10), _comic(11), _comic(12)],
            'tagB': <ComicSimple>[_comic(10), _comic(21), _comic(22)],
          },
          excludedIds: const <int>{},
        );

        expect(coldPicks.map((p) => p.comic.id).toList(), <int>[
          10,
          11,
          21,
          12,
          22,
        ]);
        expect(coldPicks.first.matchedTags, <String>['tagA', 'tagB']);
        for (final pick in coldPicks) {
          expect(pick.score, 0.0);
        }
      },
    );
  });

  group('mixDiscovery repeated batches and non-repetitive diversity', () {
    test('avoids repeats across repeated discovery batches using seenIds', () {
      final profile = engine.buildProfile(
        importedTagWeights: const <String, double>{'t1': 0.5, 't2': 0.35},
        referenceTime: baseTime,
      );

      final page1 = <String, List<ComicSimple>>{
        't1': <ComicSimple>[for (var i = 100; i < 106; i++) _comic(i)],
        't2': <ComicSimple>[for (var i = 200; i < 206; i++) _comic(i)],
      };

      final batch1 = mixDiscovery(
        profile: profile,
        byTag: page1,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        limit: 6,
      );
      expect(batch1.length, 6);
      final seenAfterBatch1 = batch1.map((p) => p.comic.id).toSet();
      expect(seenAfterBatch1.length, 6);

      final page1And2 = <String, List<ComicSimple>>{
        't1': <ComicSimple>[for (var i = 100; i < 109; i++) _comic(i)],
        't2': <ComicSimple>[for (var i = 200; i < 209; i++) _comic(i)],
      };

      final batch2 = mixDiscovery(
        profile: profile,
        byTag: page1And2,
        excludedIds: const <int>{},
        seenIds: seenAfterBatch1,
        limit: 6,
      );
      expect(batch2.length, 6);
      final seenAfterBatch2 = <int>{
        ...seenAfterBatch1,
        for (final pick in batch2) pick.comic.id,
      };
      expect(seenAfterBatch2.length, 12);
      expect(
        batch2.map((p) => p.comic.id).toSet().intersection(seenAfterBatch1),
        isEmpty,
      );

      final allIds = <int>{
        for (var i = 100; i < 109; i++) i,
        for (var i = 200; i < 209; i++) i,
      };
      final exhausted = mixDiscovery(
        profile: profile,
        byTag: page1And2,
        excludedIds: const <int>{},
        seenIds: allIds,
        limit: 6,
      );
      expect(exhausted, isEmpty);
    });

    test(
      'gently diversifies across 3 tags without losing strong multi-tag matches',
      () {
        final profile = engine.buildProfile(
          importedTagWeights: const <String, double>{
            't1': 0.50,
            't2': 0.35,
            't3': 0.20,
          },
          referenceTime: baseTime,
        );

        final mAll = _comic(9001);
        final m12 = _comic(9002);
        final m13 = _comic(9003);

        final byTag = <String, List<ComicSimple>>{
          't1': <ComicSimple>[
            mAll,
            m12,
            m13,
            for (var i = 100; i < 115; i++) _comic(i),
          ],
          't2': <ComicSimple>[
            mAll,
            m12,
            for (var i = 200; i < 215; i++) _comic(i),
          ],
          't3': <ComicSimple>[
            mAll,
            m13,
            for (var i = 300; i < 315; i++) _comic(i),
          ],
        };

        final picks = mixDiscovery(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          limit: 30,
        );

        expect(picks.length, 30);
        // Strong multi-tag matches remain at the very top.
        expect(picks.take(3).map((p) => p.comic.id).toList(), <int>[
          9001,
          9002,
          9003,
        ]);
        expect(picks[0].matchedTags, <String>['t1', 't2', 't3']);

        // All 3 tags are represented within the top 10 picks.
        final singleTagsInTop10 = <String>{
          for (final pick in picks.take(10))
            if (pick.matchedTags.length == 1) pick.matchedTags.single,
        };
        expect(singleTagsInTop10, <String>{'t1', 't2', 't3'});

        // No monotonous single-tag streak longer than 3 consecutive items.
        String? lastSingle;
        var streak = 0;
        var maxStreak = 0;
        for (final pick in picks) {
          if (pick.matchedTags.length == 1) {
            final tag = pick.matchedTags.single;
            if (tag == lastSingle) {
              streak++;
            } else {
              lastSingle = tag;
              streak = 1;
            }
            if (streak > maxStreak) {
              maxStreak = streak;
            }
          } else {
            lastSingle = null;
            streak = 0;
          }
        }
        expect(maxStreak, lessThanOrEqualTo(3));
      },
    );

    test(
      'caps single-tag streaks under skewed weights while keeping strong tag dominant',
      () {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['Strong'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 2,
              vote: TagFeedbackVote.like,
              tags: const <String>['Strong'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 3,
              vote: TagFeedbackVote.like,
              tags: const <String>['Strong'],
              timestamp: baseTime,
            ),
          ],
          readingHistory: <TagReadingRecord>[
            TagReadingRecord(
              workId: 4,
              tags: const <String>['Light'],
              lastPage: 20,
              totalPages: 20,
              isFinished: true,
              viewedAt: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );

        final picks = mixDiscovery(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'Strong': <ComicSimple>[for (var i = 100; i < 115; i++) _comic(i)],
            'Light': <ComicSimple>[for (var i = 200; i < 215; i++) _comic(i)],
          },
          excludedIds: const <int>{},
          limit: 12,
        );

        expect(picks.length, 12);
        expect(picks.first.comic.id, 100);

        final strongCount = picks
            .where((p) => p.matchedTags.single == 'Strong')
            .length;
        final lightCount = picks
            .where((p) => p.matchedTags.single == 'Light')
            .length;
        expect(strongCount, greaterThan(lightCount));
        expect(lightCount, greaterThanOrEqualTo(2));

        String? lastTag;
        var streak = 0;
        var maxStreak = 0;
        for (final pick in picks) {
          final tag = pick.matchedTags.single;
          if (tag == lastTag) {
            streak++;
          } else {
            lastTag = tag;
            streak = 1;
          }
          if (streak > maxStreak) {
            maxStreak = streak;
          }
        }
        expect(maxStreak, lessThanOrEqualTo(3));
      },
    );
  });

  group('DiscoveryPick value semantics', () {
    test('exposes immutable matchedTags and value equality', () {
      final a = DiscoveryPick(
        comic: _comic(42),
        matchedTags: <String>['Alpha', 'Beta'],
        score: 0.25,
      );
      final b = DiscoveryPick(
        comic: _comic(42),
        matchedTags: <String>['Alpha', 'Beta'],
        score: 0.25,
      );

      expect(a, equals(b));
      expect(a.hashCode, b.hashCode);
      expect(a.toString(), contains('42'));
      expect(() => a.matchedTags.add('Gamma'), throwsUnsupportedError);
    });
  });
}
