import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/wide_discovery_plan.dart';

FetchComicResult _result({
  required int page,
  required int maxPage,
  int idBase = 1000,
}) {
  return FetchComicResult(
    comics: <ComicSimple>[
      ComicSimple(
        id: idBase + page,
        cover: 'https://example.invalid/c/$idBase-$page.jpg',
        title: 'Work $idBase-$page',
        favouriteId: 0,
      ),
    ],
    currentPage: page,
    maxPage: maxPage,
  );
}

void main() {
  group('WideDiscoveryPlan', () {
    test('empty tag list performs no loads and cannot load more', () async {
      final plan = WideDiscoveryPlan(const <String>[]);
      final calls = <({String tag, int page})>[];

      final outcomes = await plan.next((tag, page) async {
        calls.add((tag: tag, page: page));
        return _result(page: page, maxPage: 3);
      }, isCurrent: () => true);

      expect(calls, isEmpty);
      expect(outcomes, isEmpty);
      expect(plan.failedCount, 0);
      expect(plan.canLoadMore, isFalse);
    });

    test(
      'cold first click requests three distinct tags when at least three exist',
      () async {
        final plan = WideDiscoveryPlan(const <String>['a', 'b', 'c', 'd']);
        final calls = <({String tag, int page})>[];

        final outcomes = await plan.next((tag, page) async {
          calls.add((tag: tag, page: page));
          return _result(page: page, maxPage: 3);
        }, isCurrent: () => true);

        expect(calls.length, 3);
        expect(calls.map((c) => c.tag).toList(), <String>['a', 'b', 'c']);
        expect(calls.every((c) => c.page == 1), isTrue);
        expect(outcomes.where((o) => o.succeeded).length, calls.length);
      },
    );

    test(
      'cold first click falls back to deeper page when only two usable tags exist',
      () async {
        final plan = WideDiscoveryPlan(const <String>['a', 'b']);
        final calls = <({String tag, int page})>[];

        final outcomes = await plan.next((tag, page) async {
          calls.add((tag: tag, page: page));
          return _result(page: page, maxPage: 3);
        }, isCurrent: () => true);

        final firstTwoTags = plan.tags.take(2).toSet();
        expect(calls.length, 3);
        expect(calls.take(2).map((c) => c.tag).toSet(), firstTwoTags);
        expect(calls.take(2).every((c) => c.page == 1), isTrue);
        final third = calls[2];
        expect(firstTwoTags.contains(third.tag), isTrue);
        expect(third.page, greaterThan(1));
        expect(third.page, lessThanOrEqualTo(3));
        expect(outcomes.where((o) => o.succeeded).length, calls.length);
      },
    );

    test(
      'cold first click uses one fresh tag when no deeper page exists',
      () async {
        final plan = WideDiscoveryPlan(const <String>['a', 'b', 'c', 'd']);
        final calls = <({String tag, int page})>[];

        await plan.next((tag, page) async {
          calls.add((tag: tag, page: page));
          return _result(page: page, maxPage: 1);
        }, isCurrent: () => true);

        final firstTwoTags = plan.tags.take(2).toSet();
        expect(calls.length, 3);
        expect(calls.take(2).map((c) => c.tag).toSet(), firstTwoTags);
        expect(calls.take(2).every((c) => c.page == 1), isTrue);
        final third = calls[2];
        expect(third.page, 1);
        expect(firstTwoTags.contains(third.tag), isFalse);
        expect(plan.tags.contains(third.tag), isTrue);
        expect(calls.every((c) => c.page == 1), isTrue);
      },
    );

    test(
      'later batches mix fresh labels with deeper pages beyond three labels',
      () async {
        final plan = WideDiscoveryPlan(const <String>[
          't1',
          't2',
          't3',
          't4',
          't5',
          't6',
        ]);
        final calls = <({String tag, int page})>[];
        final seenBeforeRound = <String>{};
        var mixedRound = false;
        var queried = 0;

        for (var round = 0; round < 8 && plan.canLoadMore; round++) {
          final start = calls.length;
          await plan.next((tag, page) async {
            calls.add((tag: tag, page: page));
            return _result(page: page, maxPage: 3);
          }, isCurrent: () => true);
          final roundCalls = calls.sublist(start);
          expect(roundCalls.length, lessThanOrEqualTo(3));
          expect(roundCalls, isNotEmpty);

          if (round > 0) {
            final hasNew = roundCalls.any(
              (c) => !seenBeforeRound.contains(c.tag),
            );
            final hasDeeper = roundCalls.any((c) => c.page > 1);
            if (hasNew && hasDeeper) {
              mixedRound = true;
            }
          }
          for (final call in roundCalls) {
            seenBeforeRound.add(call.tag);
            queried++;
          }
        }

        expect(seenBeforeRound.length, greaterThan(3));
        expect(mixedRound, isTrue);
        final keys = calls.map((c) => '${c.tag}:${c.page}').toList();
        expect(keys.toSet().length, keys.length);
        expect(calls.every((c) => c.page >= 1 && c.page <= 3), isTrue);
        expect(queried, calls.length);
      },
    );

    test('never requests pages beyond the observed maxPage', () async {
      final plan = WideDiscoveryPlan(const <String>['a', 'b', 'c']);
      final calls = <({String tag, int page})>[];

      for (var round = 0; round < 20 && plan.canLoadMore; round++) {
        await plan.next((tag, page) async {
          calls.add((tag: tag, page: page));
          return _result(page: page, maxPage: 2);
        }, isCurrent: () => true);
      }

      expect(plan.canLoadMore, isFalse);
      expect(calls, isNotEmpty);
      expect(calls.every((c) => c.page >= 1 && c.page <= 2), isTrue);
      final keys = calls.map((c) => '${c.tag}:${c.page}').toList();
      expect(keys.toSet().length, keys.length);
      for (final tag in plan.tags) {
        final pages = calls
            .where((c) => c.tag == tag)
            .map((c) => c.page)
            .toSet();
        expect(pages.length, lessThanOrEqualTo(5));
      }
    });

    test('caps pages per tag at five and then stops', () async {
      final plan = WideDiscoveryPlan(const <String>['p', 'q', 'r']);
      final calls = <({String tag, int page})>[];

      for (var round = 0; round < 20 && plan.canLoadMore; round++) {
        await plan.next((tag, page) async {
          calls.add((tag: tag, page: page));
          return _result(page: page, maxPage: 99);
        }, isCurrent: () => true);
      }

      expect(plan.canLoadMore, isFalse);
      final keys = calls.map((c) => '${c.tag}:${c.page}').toList();
      expect(keys.toSet().length, keys.length);
      for (final tag in plan.tags) {
        final tagCalls = calls.where((c) => c.tag == tag).toList();
        expect(tagCalls.length, lessThanOrEqualTo(5));
        expect(
          tagCalls.map((c) => c.page).toSet().length,
          lessThanOrEqualTo(5),
        );
      }
      final finalCount = calls.length;
      final extra = await plan.next((tag, page) async {
        calls.add((tag: tag, page: page));
        return _result(page: page, maxPage: 99);
      }, isCurrent: () => true);
      expect(extra, isEmpty);
      expect(calls.length, finalCount);
    });

    test('single tag exhausts cleanly without repeating pages', () async {
      final plan = WideDiscoveryPlan(const <String>['solo']);
      final calls = <({String tag, int page})>[];

      await plan.next((tag, page) async {
        calls.add((tag: tag, page: page));
        return _result(page: page, maxPage: 2);
      }, isCurrent: () => true);

      expect(calls.length, lessThanOrEqualTo(3));
      expect(calls.map((c) => c.page).toSet(), <int>{1, 2});
      expect(calls.length, 2);
      expect(plan.canLoadMore, isFalse);

      final before = calls.length;
      final extra = await plan.next((tag, page) async {
        calls.add((tag: tag, page: page));
        return _result(page: page, maxPage: 2);
      }, isCurrent: () => true);
      expect(extra, isEmpty);
      expect(calls.length, before);
    });

    test(
      'reports precise retryable failure and retryOnly retries only it',
      () async {
        final plan = WideDiscoveryPlan(const <String>['a', 'b']);
        final calls = <({String tag, int page})>[];
        var failA = true;

        Future<FetchComicResult> loader(String tag, int page) async {
          calls.add((tag: tag, page: page));
          if (tag == 'a' && failA) {
            throw StateError('boom');
          }
          return _result(page: page, maxPage: 1);
        }

        final first = await plan.next(loader, isCurrent: () => true);

        expect(calls.length, lessThanOrEqualTo(3));
        final failure = first.where((o) => o.tag == 'a' && o.page == 1);
        expect(failure, isNotEmpty);
        expect(failure.every((o) => !o.succeeded && o.error != null), isTrue);
        expect(failure.first.error, isA<StateError>());
        expect(plan.failedCount, greaterThan(0));

        failA = false;
        calls.clear();
        final retry = await plan.next(
          loader,
          isCurrent: () => true,
          retryOnly: true,
        );

        expect(calls.length, lessThanOrEqualTo(3));
        expect(calls, contains((tag: 'a', page: 1)));
        expect(calls.any((c) => c.tag == 'b'), isFalse);
        expect(
          retry.any((o) => o.tag == 'a' && o.page == 1 && o.succeeded),
          isTrue,
        );
        expect(plan.failedCount, 0);
        expect(plan.canLoadMore, isFalse);
      },
    );

    test('stops at the label cap instead of unbounded fanout', () async {
      final tags = List<String>.generate(60, (i) => 'tag$i');
      final plan = WideDiscoveryPlan(tags);
      final calls = <({String tag, int page})>[];
      var exhausted = false;

      for (var round = 0; round < 40; round++) {
        if (!plan.canLoadMore) {
          exhausted = true;
          break;
        }
        final start = calls.length;
        await plan.next((tag, page) async {
          calls.add((tag: tag, page: page));
          return _result(page: page, maxPage: 1);
        }, isCurrent: () => true);
        expect(calls.length - start, lessThanOrEqualTo(3));
      }

      expect(exhausted, isTrue);
      expect(plan.canLoadMore, isFalse);
      final keys = calls.map((c) => '${c.tag}:${c.page}').toList();
      expect(keys.toSet().length, keys.length);
      expect(calls.map((c) => c.tag).toSet().length, lessThanOrEqualTo(50));
    });

    test('always-failing loader terminates within bounded attempts', () async {
      final plan = WideDiscoveryPlan(const <String>['x']);
      final calls = <({String tag, int page})>[];
      var rounds = 0;
      var sawFailure = false;

      for (; rounds < 30; rounds++) {
        if (!plan.canLoadMore) {
          break;
        }
        final outcomes = await plan.next((tag, page) async {
          calls.add((tag: tag, page: page));
          throw StateError('offline');
        }, isCurrent: () => true);
        if (outcomes.any((o) => !o.succeeded && o.error != null)) {
          sawFailure = true;
        }
      }

      expect(rounds, lessThan(30));
      expect(plan.canLoadMore, isFalse);
      expect(sawFailure, isTrue);
      expect(calls.every((c) => c.tag == 'x' && c.page == 1), isTrue);
      expect(calls.length, lessThanOrEqualTo(20));
    });

    test(
      'stale before load skips requests and stale after await discards',
      () async {
        final plan = WideDiscoveryPlan(const <String>['a', 'b']);

        final skipped = <({String tag, int page})>[];
        final staleBefore = await plan.next((tag, page) async {
          skipped.add((tag: tag, page: page));
          return _result(page: page, maxPage: 1);
        }, isCurrent: () => false);
        expect(skipped, isEmpty);
        expect(staleBefore, isEmpty);

        var current = true;
        final gate = Completer<void>();
        final staleCalls = <({String tag, int page})>[];
        final future = plan.next((tag, page) async {
          staleCalls.add((tag: tag, page: page));
          await gate.future;
          return _result(page: page, maxPage: 1);
        }, isCurrent: () => current);

        await Future<void>.delayed(Duration.zero);
        current = false;
        gate.complete();
        final staleAfter = await future;
        expect(staleAfter, isEmpty);

        final freshCalls = <({String tag, int page})>[];
        final fresh = await plan.next((tag, page) async {
          freshCalls.add((tag: tag, page: page));
          return _result(page: page, maxPage: 1);
        }, isCurrent: () => true);

        expect(freshCalls.length, lessThanOrEqualTo(3));
        expect(freshCalls, isNotEmpty);
        // A stale aborted request rolls back its attempt so "a" page 1 can be fetched on a later tap.
        expect(freshCalls, contains((tag: 'a', page: 1)));
        expect(freshCalls, contains((tag: 'b', page: 1)));
        expect(fresh.where((o) => o.succeeded), isNotEmpty);
        expect(plan.canLoadMore, isFalse);
      },
    );

    test(
      'circuit-open first load keeps cold-start unlatched and retries tag index 0 after cooldown',
      () async {
        var fakeNow = DateTime.utc(2026, 12, 26, 0, 0, 0);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 30),
          now: () => fakeNow,
          sleep: (_) async {},
        );
        const origin = 'https://cold-circuit.example';
        governor.recordError(
          origin,
          const site.SiteHttpException('Too Many Requests', statusCode: 429),
        );

        final plan = WideDiscoveryPlan(const <String>['a', 'b', 'c', 'd']);
        final calls = <({String tag, int page})>[];

        final blockedOutcomes = await plan.next(
          (tag, page) async {
            calls.add((tag: tag, page: page));
            return _result(page: page, maxPage: 2);
          },
          isCurrent: () => true,
          governor: governor,
          siteOrigin: origin,
        );

        expect(calls, isEmpty);
        expect(blockedOutcomes, hasLength(1));
        expect(blockedOutcomes.first.tag, 'a');
        expect(
          blockedOutcomes.first.error,
          isA<RecommendGovernorCircuitOpenException>(),
        );
        expect(plan.failedCount, 0);
        expect(plan.canLoadMore, isTrue);

        // After cooldown expires, cold-start must still run from tag index 0.
        fakeNow = fakeNow.add(const Duration(seconds: 31));
        final recoveredOutcomes = await plan.next(
          (tag, page) async {
            calls.add((tag: tag, page: page));
            return _result(page: page, maxPage: 2);
          },
          isCurrent: () => true,
          governor: governor,
          siteOrigin: origin,
        );

        expect(calls.map((c) => c.tag).toList(), <String>['a', 'b', 'c']);
        expect(calls.every((c) => c.page == 1), isTrue);
        expect(recoveredOutcomes.every((o) => o.succeeded), isTrue);
      },
    );

    test(
      'partial cold-start hitting circuit open on tag index 1 preserves tag 0 and resumes at tag 1',
      () async {
        var fakeNow = DateTime.utc(2026, 12, 26, 1, 0, 0);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 20),
          now: () => fakeNow,
          sleep: (_) async {},
        );
        const origin = 'https://partial-cold.example';
        final plan = WideDiscoveryPlan(const <String>['a', 'b', 'c', 'd']);
        final calls = <({String tag, int page})>[];

        final firstOutcomes = await plan.next(
          (tag, page) async {
            calls.add((tag: tag, page: page));
            if (tag == 'a') {
              // Simulate another flow tripping the origin circuit right after
              // tag 0 succeeds.
              governor.recordError(
                origin,
                const site.SiteHttpException('429', statusCode: 429),
              );
            }
            return _result(page: page, maxPage: 1);
          },
          isCurrent: () => true,
          governor: governor,
          siteOrigin: origin,
        );

        expect(calls, <({String tag, int page})>[(tag: 'a', page: 1)]);
        expect(firstOutcomes, hasLength(2));
        expect(firstOutcomes[0].tag, 'a');
        expect(firstOutcomes[0].succeeded, isTrue);
        expect(firstOutcomes[1].tag, 'b');
        expect(
          firstOutcomes[1].error,
          isA<RecommendGovernorCircuitOpenException>(),
        );
        expect(plan.failedCount, 0);

        // After cooldown expires, tag 0 must not be duplicated and tag 1 must
        // be queried next.
        fakeNow = fakeNow.add(const Duration(seconds: 25));
        final nextCalls = <({String tag, int page})>[];
        final secondOutcomes = await plan.next(
          (tag, page) async {
            nextCalls.add((tag: tag, page: page));
            return _result(page: page, maxPage: 1);
          },
          isCurrent: () => true,
          governor: governor,
          siteOrigin: origin,
        );

        expect(secondOutcomes.every((o) => o.succeeded), isTrue);
        expect(nextCalls.map((c) => c.tag).toList(), <String>['b', 'c', 'd']);
      },
    );

    test(
      'regular and retry batches stop immediately on circuit-open outcome',
      () async {
        var fakeNow = DateTime.utc(2026, 12, 26, 2, 0, 0);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 20),
          now: () => fakeNow,
          sleep: (_) async {},
        );
        const origin = 'https://regular-retry.example';
        final plan = WideDiscoveryPlan(const <String>[
          'a',
          'b',
          'c',
          'd',
          'e',
          'f',
        ]);

        // Cold batch: 'a' and 'b' fail with retryable errors, 'c' succeeds.
        await plan.next(
          (tag, page) async {
            if (tag == 'a' || tag == 'b') {
              throw StateError('transient parse glitch');
            }
            return _result(page: page, maxPage: 1);
          },
          isCurrent: () => true,
          governor: governor,
          siteOrigin: origin,
        );
        expect(plan.failedCount, 2);

        // Trip circuit before running regular batch and retry batch.
        governor.recordError(
          origin,
          const site.SiteChallengeException('challenge'),
        );

        final regularCalls = <String>[];
        final regularOutcomes = await plan.next(
          (tag, page) async {
            regularCalls.add(tag);
            return _result(page: page, maxPage: 1);
          },
          isCurrent: () => true,
          governor: governor,
          siteOrigin: origin,
        );
        expect(regularCalls, isEmpty);
        expect(regularOutcomes, hasLength(1));
        expect(
          regularOutcomes.first.error,
          isA<RecommendGovernorCircuitOpenException>(),
        );

        final retryCalls = <String>[];
        final retryOutcomes = await plan.next(
          (tag, page) async {
            retryCalls.add(tag);
            return _result(page: page, maxPage: 1);
          },
          isCurrent: () => true,
          retryOnly: true,
          governor: governor,
          siteOrigin: origin,
        );
        expect(retryCalls, isEmpty);
        expect(retryOutcomes, hasLength(1));
        expect(
          retryOutcomes.first.error,
          isA<RecommendGovernorCircuitOpenException>(),
        );
        expect(plan.failedCount, 2);
      },
    );

    test(
      'triggering 429 and third transient failure stop batch immediately and roll back without queuing retries',
      () async {
        var fakeNow = DateTime.utc(2026, 12, 27, 1, 0, 0);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 20),
          now: () => fakeNow,
          sleep: (_) async {},
        );
        const origin429 = 'https://plan-trigger-429.example';
        final plan429 = WideDiscoveryPlan(const <String>['a', 'b', 'c', 'd']);
        final calls429 = <String>[];

        final out429 = await plan429.next(
          (tag, page) async {
            calls429.add(tag);
            if (tag == 'b') {
              throw const site.SiteHttpException(
                'Too Many Requests',
                statusCode: 429,
              );
            }
            return _result(page: page, maxPage: 1);
          },
          isCurrent: () => true,
          governor: governor,
          siteOrigin: origin429,
        );

        expect(calls429, <String>['a', 'b']);
        expect(out429, hasLength(2));
        expect(out429[0].succeeded, isTrue);
        expect(
          out429[1].error,
          isA<RecommendGovernorCircuitOpenException>()
              .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
              .having((e) => e.cause, 'cause', isA<site.SiteHttpException>()),
        );
        expect(plan429.failedCount, 0);

        // After cooldown, 'b' is fetched fresh (not skipped or duplicated).
        fakeNow = fakeNow.add(const Duration(seconds: 25));
        final afterCalls = <String>[];
        final recovered = await plan429.next(
          (tag, page) async {
            afterCalls.add(tag);
            return _result(page: page, maxPage: 1);
          },
          isCurrent: () => true,
          governor: governor,
          siteOrigin: origin429,
        );
        expect(recovered.every((o) => o.succeeded), isTrue);
        expect(afterCalls, <String>['b', 'c', 'd']);

        // 3rd consecutive transient failure in a batch trips circuit and rolls back.
        const originTransient = 'https://plan-trigger-transient.example';
        final planTransient = WideDiscoveryPlan(const <String>[
          't1',
          't2',
          't3',
          't4',
        ]);
        final outTransient = await planTransient.next(
          (tag, page) async {
            throw const site.SiteHttpException('Bad Gateway', statusCode: 502);
          },
          isCurrent: () => true,
          governor: governor,
          siteOrigin: originTransient,
        );

        expect(outTransient, hasLength(3));
        expect(outTransient[0].error, isA<site.SiteHttpException>());
        expect(outTransient[1].error, isA<site.SiteHttpException>());
        expect(
          outTransient[2].error,
          isA<RecommendGovernorCircuitOpenException>()
              .having((e) => e.isTransientFailure, 'isTransientFailure', isTrue)
              .having((e) => e.cause, 'cause', isA<site.SiteHttpException>()),
        );
        // Only the 2 non-tripping failures are queued; 't3' was rolled back.
        expect(planTransient.failedCount, 2);
      },
    );
  });
}
