import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_discovery_plan.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';

ComicSimple _comic(int id, {String? title, DateTime? listedDate}) =>
    ComicSimple(
      id: id,
      cover: 'https://example.invalid/c/$id.jpg',
      title: title ?? 'Work $id',
      favouriteId: 0,
      listedDate: listedDate,
    );

FetchComicResult _page({
  required int page,
  required int maxPage,
  required List<ComicSimple> comics,
}) => FetchComicResult(comics: comics, currentPage: page, maxPage: maxPage);

TagPreferenceProfile _profileWith(
  Map<String, double> scores, {
  Set<String> excludedTags = const <String>{},
  Set<int> dislikedWorkIds = const <int>{},
}) {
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
    excludedTags: excludedTags,
    orderedTags: scores.keys.toList(growable: false),
    resolvedWorkSources: const <int, TagSignalSource>{},
    dislikedWorkIds: dislikedWorkIds,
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
    referenceTime: DateTime.utc(2026, 12, 20),
  );
}

void main() {
  group('normalized display score presentation', () {
    test(
      'scales tiny raw affinities into [-100, 100] without altering raw score',
      () {
        const engine = TagRecommendationEngine();
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: <String>[for (var i = 0; i < 10; i++) 'tag$i'],
              timestamp: DateTime.utc(2026, 12, 20),
            ),
          ],
          referenceTime: DateTime.utc(2026, 12, 20),
        );

        final top = profile.topPositiveTags(limit: 1).first;
        expect(top.score, closeTo(0.0320, 0.001));
        expect(profile.maxAbsAffinity, top.score);
        expect(
          normalizeAffinityDisplayScore(
            profile.affinityOf(top.canonicalTag),
            referenceMaxAbs: profile.maxAbsAffinity,
          ),
          closeTo(100.0, 1e-9),
        );
        expect(
          normalizeAffinityDisplayScore(
            -top.score / 2,
            referenceMaxAbs: top.score,
          ),
          closeTo(-50.0, 1e-9),
        );
        expect(
          normalizeAffinityDisplayScore(0.0, referenceMaxAbs: top.score),
          0.0,
        );
        expect(normalizeAffinityDisplayScore(0.01, referenceMaxAbs: 0.0), 0.0);
        expect(
          normalizeAffinityDisplayScore(double.nan, referenceMaxAbs: 0.01),
          0.0,
        );
      },
    );
  });

  group('dominant-tag suppression and lower-rank exploration', () {
    test(
      'mixDiscovery honors maxPerTag while alternatives exist and relaxes when needed',
      () {
        final profile = _profileWith(<String, double>{
          'dominant': 0.90,
          'secondary': 0.15,
        });
        final byTag = <String, List<ComicSimple>>{
          'dominant': <ComicSimple>[for (var i = 1; i <= 10; i++) _comic(i)],
          'secondary': <ComicSimple>[
            for (var i = 101; i <= 103; i++) _comic(i),
          ],
        };

        final capped = mixDiscovery(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          limit: 8,
          maxPerTag: 3,
        );
        expect(capped.length, 8);
        final secondaryCount = capped
            .where((p) => p.matchedTags.contains('secondary'))
            .length;
        expect(secondaryCount, 3);
        // After all 3 secondary works are taken, dominant relaxes past 3 to fill 8.
        final dominantCount = capped
            .where((p) => p.matchedTags.contains('dominant'))
            .length;
        expect(dominantCount, 5);
      },
    );

    test(
      'rankWidePicks caps dominant tag and explores lower-ranked positive tags',
      () {
        final profile = _profileWith(<String, double>{
          'dominant': 0.95,
          'second': 0.12,
          'third': 0.08,
          'fourth': 0.04,
        });
        final byTag = <String, List<ComicSimple>>{
          'dominant': <ComicSimple>[for (var i = 1; i <= 18; i++) _comic(i)],
          'second': <ComicSimple>[for (var i = 101; i <= 106; i++) _comic(i)],
          'third': <ComicSimple>[for (var i = 201; i <= 206; i++) _comic(i)],
          'fourth': <ComicSimple>[for (var i = 301; i <= 306; i++) _comic(i)],
        };

        final picks = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{},
          limit: 12,
        );

        expect(picks.length, 12);
        final dominantCount = picks
            .where((p) => p.matchedTags.first == 'dominant')
            .length;
        expect(dominantCount, lessThanOrEqualTo(defaultWideMaxPerTag(12)));
        final representedTags = picks.map((p) => p.matchedTags.first).toSet();
        expect(
          representedTags,
          containsAll(<String>['dominant', 'second', 'third', 'fourth']),
        );
      },
    );

    test('rankWidePicks preserves determinism across shuffled byTag order', () {
      final profile = _profileWith(<String, double>{
        'a': 0.8,
        'b': 0.4,
        'c': 0.2,
        'd': 0.1,
      });
      final first = <String, List<ComicSimple>>{
        'a': <ComicSimple>[for (var i = 1; i <= 8; i++) _comic(i)],
        'b': <ComicSimple>[for (var i = 11; i <= 18; i++) _comic(i)],
        'c': <ComicSimple>[for (var i = 21; i <= 28; i++) _comic(i)],
        'd': <ComicSimple>[for (var i = 31; i <= 38; i++) _comic(i)],
      };
      final reversed = <String, List<ComicSimple>>{
        'd': first['d']!,
        'c': first['c']!,
        'b': first['b']!,
        'a': first['a']!,
      };

      final r1 = rankWidePicks(
        profile: profile,
        byTag: first,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{25, 35},
        limit: 14,
      );
      final r2 = rankWidePicks(
        profile: profile,
        byTag: reversed,
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{25, 35},
        limit: 14,
      );
      expect(
        r1.map((p) => p.comic.id).toList(),
        r2.map((p) => p.comic.id).toList(),
      );
    });
  });

  group('older and deeper candidate inclusion', () {
    test(
      'surfaces up to two distinct positive deep/older works when limit >= 12',
      () {
        final profile = _profileWith(<String, double>{
          for (var i = 0; i < 14; i++) 't$i': 0.90 - i * 0.02,
        });
        final byTag = <String, List<ComicSimple>>{
          for (var i = 0; i < 12; i++)
            't$i': <ComicSimple>[
              _comic(100 + i, listedDate: DateTime.utc(2026, 12, 1)),
            ],
          't12': <ComicSimple>[
            _comic(901, listedDate: DateTime.utc(2020, 5, 1)),
          ],
          't13': <ComicSimple>[
            _comic(902, listedDate: DateTime.utc(2021, 3, 1)),
          ],
        };

        final picks = rankWidePicks(
          profile: profile,
          byTag: byTag,
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{901, 902},
          limit: 12,
        );

        final ids = picks.map((p) => p.comic.id).toList();
        expect(ids, containsAll(<int>[901, 902]));
        expect(ids.indexOf(901), lessThan(6));
        expect(ids.indexOf(902), lessThan(12));
      },
    );

    test('never promotes excluded or disliked deep works', () {
      final profile = _profileWith(
        <String, double>{'a': 0.9, 'b': 0.8, 'c': 0.7},
        dislikedWorkIds: const <int>{901},
      );
      final byTag = <String, List<ComicSimple>>{
        'a': <ComicSimple>[_comic(1)],
        'b': <ComicSimple>[_comic(2)],
        'c': <ComicSimple>[_comic(901), _comic(902)],
      };

      final picks = rankWidePicks(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{902},
        seenIds: const <int>{},
        deeperIds: const <int>{901, 902},
        limit: 5,
      );

      final ids = picks.map((p) => p.comic.id).toSet();
      expect(ids, isNot(contains(901)));
      expect(ids, isNot(contains(902)));
    });
  });

  group('WideDiscoverySession budgeted sequential scan', () {
    test(
      'enforces exact request budget, sequential execution, and streams progress',
      () async {
        final profile = _profileWith(<String, double>{
          for (var i = 0; i < 8; i++) 'tag$i': 0.9 - i * 0.05,
        });
        final session = WideDiscoverySession(profile: profile, seed: 3);
        var inFlight = 0;
        var maxConcurrent = 0;
        final calls = <String>[];
        final progressEvents = <WideDiscoveryScanProgress>[];

        final finalProgress = await session.runBudgetedScan(
          (tag, page) async {
            inFlight++;
            if (inFlight > maxConcurrent) maxConcurrent = inFlight;
            calls.add('$tag:$page');
            await Future<void>.delayed(Duration.zero);
            inFlight--;
            return _page(
              page: page,
              maxPage: 4,
              comics: <ComicSimple>[
                _comic(calls.length * 10 + 1),
                _comic(calls.length * 10 + 2),
              ],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 5,
          onProgress: progressEvents.add,
        );

        expect(maxConcurrent, 1);
        expect(calls.length, 5);
        expect(finalProgress.requestsUsed, 5);
        expect(finalProgress.budgetExhausted, isTrue);
        expect(finalProgress.cancelled, isFalse);
        expect(finalProgress.failedCount, 0);
        expect(progressEvents, isNotEmpty);
        expect(session.picks, isNotEmpty);
      },
    );

    test(
      'cancellation stops subsequent requests and preserves partial results',
      () async {
        final profile = _profileWith(<String, double>{
          for (var i = 0; i < 8; i++) 'tag$i': 0.9 - i * 0.05,
        });
        final session = WideDiscoverySession(profile: profile, seed: 2);
        var current = true;
        var calls = 0;

        final progress = await session.runBudgetedScan(
          (tag, page) async {
            calls++;
            return _page(
              page: page,
              maxPage: 4,
              comics: <ComicSimple>[_comic(calls * 100 + 1)],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => current,
          maxRequests: 12,
          onProgress: (p) {
            if (p.batchCount >= 1) {
              current = false;
            }
          },
        );

        // Batch 1 combines initial tag fetches with up to
        // defaultMaxOlderStratumRequests older-stratum probes before revealing
        // and firing onProgress; cancelling in onProgress must stop all later
        // batches immediately.
        expect(
          calls,
          maxDiscoveryWideRequestsPerBatch + defaultMaxOlderStratumRequests,
        );
        expect(calls, lessThan(12));
        expect(progress.cancelled, isTrue);
        expect(session.picks, isNotEmpty);
      },
    );

    test(
      'preserves partial results when later batch fails completely',
      () async {
        final profile = _profileWith(<String, double>{
          for (var i = 0; i < 6; i++) 'tag$i': 0.9 - i * 0.05,
        });
        final session = WideDiscoverySession(profile: profile, seed: 1);
        var calls = 0;

        final progress = await session.runBudgetedScan(
          (tag, page) async {
            calls++;
            if (calls > maxDiscoveryWideRequestsPerBatch) {
              throw StateError('Simulated network failure');
            }
            return _page(
              page: page,
              maxPage: 3,
              comics: <ComicSimple>[_comic(calls * 100 + 1)],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 9,
        );

        expect(session.picks, isNotEmpty);
        expect(progress.failedCount, greaterThan(0));
        expect(calls, maxDiscoveryWideRequestsPerBatch * 2);
      },
    );
  });
}
