import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' show ClientException;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';

ComicSimple _comic(int id, {String? title}) => ComicSimple(
  id: id,
  cover: 'https://example.invalid/c/$id.jpg',
  title: title ?? 'Work $id',
  favouriteId: 0,
);

FetchComicResult _page({
  required int page,
  required int maxPage,
  required List<ComicSimple> comics,
}) => FetchComicResult(comics: comics, currentPage: page, maxPage: maxPage);

void main() {
  const engine = TagRecommendationEngine();
  final baseTime = DateTime.utc(2026, 12, 16, 12);

  TagPreferenceProfile positiveProfile({int count = 8}) {
    return engine.buildProfile(
      feedback: <TagFeedbackRecord>[
        for (var i = 0; i < count; i++)
          TagFeedbackRecord(
            workId: i + 1,
            vote: TagFeedbackVote.like,
            tags: <String>['tag$i'],
            timestamp: baseTime,
          ),
      ],
      referenceTime: baseTime,
    );
  }

  group('WideDiscoverySession', () {
    test(
      'construction performs no IO and exposes a positive pool of 8+ tags',
      () async {
        final profile = positiveProfile();
        final session = WideDiscoverySession(profile: profile, seed: 7);

        expect(session.tags.length, greaterThanOrEqualTo(8));
        expect(session.tags.toSet().length, session.tags.length);
        for (final tag in session.tags) {
          expect(tag.trim(), isNotEmpty);
          expect(profile.isExcluded(tag), isFalse);
          expect(profile.affinityOf(tag), greaterThan(0));
        }
        expect(session.picks, isEmpty);
        expect(session.failedCount, 0);
        expect(session.deeperIds.length, 0);
        expect(session.deeperIds, isEmpty);
        expect(session.hasMore, isTrue);
      },
    );

    test('explicit clicks broaden past three tags within budget and surface '
        'deeper unseen works', () async {
      final profile = positiveProfile();
      final session = WideDiscoverySession(profile: profile, seed: 3);
      final calls = <({String tag, int page})>[];
      final observed = <int, Set<String>>{};
      final lowDeepIds = <int>{};

      Future<FetchComicResult> loader(String tag, int page) async {
        calls.add((tag: tag, page: page));
        final idx = session.tags.indexOf(tag);
        final base = 10000 + idx * 100000;
        final comics = <ComicSimple>[
          for (var i = 0; i < 8; i++) _comic(base + (page - 1) * 100 + i + 1),
        ];
        if (tag == session.tags.first && page == 1) {
          comics.add(_comic(999999, title: 'not a tag hint'));
        }
        if (page > 1) {
          final deepId = 50 + idx * 10 + page;
          lowDeepIds.add(deepId);
          comics.add(_comic(deepId));
        }
        for (final comic in comics) {
          observed.putIfAbsent(comic.id, () => <String>{}).add(tag);
        }
        return _page(page: page, maxPage: 3, comics: comics);
      }

      expect(calls, isEmpty);
      for (var click = 0; click < 6; click++) {
        final callsBefore = calls.length;
        final picksBefore = session.picks.length;
        await session.load(
          loader,
          excludedIds: const <int>{},
          isCurrent: () => true,
        );
        expect(calls.length - callsBefore, lessThanOrEqualTo(3));
        final added = session.picks.length - picksBefore;
        expect(added, inInclusiveRange(0, 18));
        expect(session.picks.length, lessThanOrEqualTo(150));
      }

      final loadedTags = calls.map((c) => c.tag).toSet();
      expect(loadedTags.length, greaterThan(3));
      expect(loadedTags.difference(session.tags.toSet()), isEmpty);
      expect(session.picks, isNotEmpty);
      final pickTagKeys = <String>{
        for (final pick in session.picks)
          for (final tag in pick.matchedTags) profile.tagKey(tag),
      };
      expect(pickTagKeys.length, greaterThan(3));
      expect(session.deeperIds.intersection(lowDeepIds), isNotEmpty);
      expect(session.deeperIds.contains(999999), isFalse);
      expect(
        session.picks.any((p) => session.deeperIds.contains(p.comic.id)),
        isTrue,
      );
      expect(calls.every((c) => c.page >= 1 && c.page <= 3), isTrue);
      final keys = calls.map((c) => '${c.tag}:${c.page}').toList();
      expect(keys.toSet().length, keys.length);
      for (final tag in loadedTags) {
        final pages = calls
            .where((c) => c.tag == tag)
            .map((c) => c.page)
            .toSet();
        expect(pages.length, lessThanOrEqualTo(5));
      }
      for (final pick in session.picks) {
        expect(pick.matchedTags, isNotEmpty);
        final actual = observed[pick.comic.id] ?? const <String>{};
        expect(actual, isNotEmpty);
        for (final matched in pick.matchedTags) {
          expect(
            actual.any((t) => profile.tagKey(t) == profile.tagKey(matched)),
            isTrue,
            reason: 'pick ${pick.comic.id} matched unobserved tag $matched',
          );
        }
      }
    });

    test(
      'match reasons come from actual tag intersections, not titles',
      () async {
        final profile = positiveProfile();
        final session = WideDiscoverySession(profile: profile, seed: 1);
        final t0 = session.tags[0];
        final t1 = session.tags[1];
        final calls = <({String tag, int page})>[];

        Future<FetchComicResult> loader(String tag, int page) async {
          calls.add((tag: tag, page: page));
          if (page == 1 && tag == t0) {
            return _page(
              page: 1,
              maxPage: 1,
              comics: [
                _comic(5000, title: 'about $t1'),
                _comic(5001, title: '$t1 $t1'),
              ],
            );
          }
          if (page == 1 && tag == t1) {
            return _page(
              page: 1,
              maxPage: 1,
              comics: [
                _comic(5000, title: 'no tags here'),
                _comic(5002),
              ],
            );
          }
          return _page(
            page: page,
            maxPage: 1,
            comics: [_comic(5100 + session.tags.indexOf(tag))],
          );
        }

        await session.load(
          loader,
          excludedIds: const <int>{},
          isCurrent: () => true,
        );
        expect(calls.length, 3);
        final shared = session.picks.firstWhere((p) => p.comic.id == 5000);
        expect(shared.matchedTags.map(profile.tagKey).toSet(), <String>{
          profile.tagKey(t0),
          profile.tagKey(t1),
        });
        final reason = formatDiscoveryMatchReason(
          shared.matchedTags,
          profile: profile,
        );
        expect(reason, contains(t0));
        expect(reason, contains(t1));
        final single = session.picks.firstWhere((p) => p.comic.id == 5001);
        expect(single.matchedTags.map(profile.tagKey).toList(), <String>[
          profile.tagKey(t0),
        ]);
        expect(
          single.matchedTags.any(
            (m) => profile.tagKey(m) == profile.tagKey(t1),
          ),
          isFalse,
        );
        for (final pick in session.picks) {
          if (pick.comic.id != 5000) {
            expect(pick.matchedTags.length, 1);
          }
        }
      },
    );

    test('strictly filters known, excluded, duplicate, and invalid IDs and '
        'honors hideKnown', () async {
      final profile = positiveProfile();
      final session = WideDiscoverySession(profile: profile, seed: 2);
      final t0 = session.tags[0];
      final t1 = session.tags[1];
      final sharedId = 600;
      final toHide = 601;
      final excludedId = 777;
      var afterFirstLoad = false;
      final calls = <({String tag, int page})>[];

      Future<FetchComicResult> loader(String tag, int page) async {
        calls.add((tag: tag, page: page));
        if (page == 1 && tag == t0) {
          return _page(
            page: 1,
            maxPage: 1,
            comics: [
              _comic(1),
              _comic(0),
              _comic(-3),
              _comic(excludedId),
              _comic(sharedId),
              _comic(sharedId),
              _comic(toHide),
            ],
          );
        }
        if (page == 1 && tag == t1) {
          return _page(
            page: 1,
            maxPage: 1,
            comics: [_comic(sharedId), _comic(602)],
          );
        }
        if (!afterFirstLoad) {
          return _page(page: 1, maxPage: 1, comics: [_comic(700)]);
        }
        return _page(
          page: 1,
          maxPage: 1,
          comics: [_comic(700), _comic(sharedId), _comic(toHide)],
        );
      }

      await session.load(
        loader,
        excludedIds: <int>{excludedId},
        isCurrent: () => true,
      );
      afterFirstLoad = true;
      final firstIds = session.picks.map((p) => p.comic.id).toList();
      expect(firstIds.toSet().length, firstIds.length);
      expect(firstIds, isNot(contains(excludedId)));
      expect(firstIds, isNot(contains(1)));
      expect(firstIds.every((id) => id > 0), isTrue);
      expect(firstIds, containsAll(<int>[sharedId, toHide, 602, 700]));
      final shared = session.picks.firstWhere((p) => p.comic.id == sharedId);
      expect(shared.matchedTags.map(profile.tagKey).toSet(), <String>{
        profile.tagKey(t0),
        profile.tagKey(t1),
      });

      session.hideKnown(<int>{toHide, sharedId});
      expect(session.picks.any((p) => p.comic.id == toHide), isFalse);
      expect(session.picks.any((p) => p.comic.id == sharedId), isFalse);

      final callsBefore = calls.length;
      await session.load(
        loader,
        excludedIds: <int>{excludedId, 602},
        isCurrent: () => true,
      );
      expect(calls.length - callsBefore, lessThanOrEqualTo(3));
      final finalIds = session.picks.map((p) => p.comic.id).toList();
      expect(finalIds.toSet().length, finalIds.length);
      expect(finalIds, <int>[700]);
      for (final banned in <int>[1, 0, -3, excludedId, 602, sharedId, toHide]) {
        expect(finalIds, isNot(contains(banned)));
      }
    });

    test(
      'hideKnown removes buffered unseen candidates from later reveals',
      () async {
        final profile = positiveProfile();
        final session = WideDiscoverySession(profile: profile, seed: 4);
        final generated = <int>[];
        var fetchIndex = 0;

        Future<FetchComicResult> loader(String tag, int page) async {
          if (fetchIndex >= 3) {
            return _page(page: page, maxPage: 1, comics: const <ComicSimple>[]);
          }
          final base = 30000 + (fetchIndex++) * 100;
          final comics = <ComicSimple>[
            for (var i = 0; i < 30; i++) _comic(base + i),
          ];
          generated.addAll(comics.map((c) => c.id));
          return _page(page: page, maxPage: 1, comics: comics);
        }

        await session.load(
          loader,
          excludedIds: const <int>{},
          isCurrent: () => true,
        );
        final displayed = session.picks.map((p) => p.comic.id).toSet();
        expect(displayed.length, 18);
        expect(generated.length, 90);
        final buffered = generated.firstWhere((id) => !displayed.contains(id));
        session.hideKnown(<int>{buffered});

        var rounds = 0;
        while (session.hasMore && rounds < 10) {
          await session.load(
            loader,
            excludedIds: const <int>{},
            isCurrent: () => true,
          );
          rounds++;
        }
        expect(session.hasMore, isFalse);
        final ids = session.picks.map((p) => p.comic.id).toList();
        expect(ids.length, 89);
        expect(ids.toSet().length, ids.length);
        expect(ids, isNot(contains(buffered)));
        expect(ids.length + 1, generated.toSet().length);
      },
    );

    test('caps reveals at 18 per click and stops at 150 displayed', () async {
      final profile = positiveProfile();
      final session = WideDiscoverySession(profile: profile, seed: 5);
      final calls = <({String tag, int page})>[];

      Future<FetchComicResult> loader(String tag, int page) async {
        calls.add((tag: tag, page: page));
        final idx = session.tags.indexOf(tag);
        final base = 40000 + idx * 100000;
        final comics = <ComicSimple>[
          for (var i = 0; i < 40; i++) _comic(base + (page - 1) * 100 + i + 1),
          _comic(1),
        ];
        return _page(page: page, maxPage: 20, comics: comics);
      }

      var loads = 0;
      while (session.hasMore && loads < 20) {
        final callsBefore = calls.length;
        final picksBefore = session.picks.length;
        await session.load(
          loader,
          excludedIds: const <int>{},
          isCurrent: () => true,
        );
        loads++;
        expect(calls.length - callsBefore, lessThanOrEqualTo(3));
        final added = session.picks.length - picksBefore;
        expect(added, inInclusiveRange(0, 18));
        expect(session.picks.length, lessThanOrEqualTo(150));
      }
      expect(session.picks.length, 150);
      expect(session.hasMore, isFalse);
      final ids = session.picks.map((p) => p.comic.id).toList();
      expect(ids.toSet().length, ids.length);
      expect(ids.every((id) => id > 1), isTrue);
      final keys = calls.map((c) => '${c.tag}:${c.page}').toList();
      expect(keys.toSet().length, keys.length);
      expect(calls.every((c) => c.page >= 1 && c.page <= 20), isTrue);
      for (final tag in session.tags) {
        final tagCalls = calls.where((c) => c.tag == tag).toList();
        expect(tagCalls.length, lessThanOrEqualTo(5));
        expect(tagCalls.map((c) => c.page).toSet().length, tagCalls.length);
      }

      final callsAtCap = calls.length;
      await session.load(
        loader,
        excludedIds: const <int>{},
        isCurrent: () => true,
      );
      expect(calls.length, callsAtCap);
      expect(session.picks.length, 150);
    });

    test(
      'same seed replays identical requests, pages, and pick order',
      () async {
        final profile = positiveProfile();

        Future<({List<String> calls, List<int> ids, List<List<String>> tags})>
        run() async {
          final session = WideDiscoverySession(profile: profile, seed: 42);
          final calls = <String>[];

          Future<FetchComicResult> loader(String tag, int page) async {
            calls.add('$tag:$page');
            final idx = session.tags.indexOf(tag);
            final base = 50000 + idx * 100000;
            return _page(
              page: page,
              maxPage: 9,
              comics: <ComicSimple>[
                for (var i = 0; i < 12; i++)
                  _comic(base + (page - 1) * 100 + i + 1),
              ],
            );
          }

          for (var i = 0; i < 4; i++) {
            await session.load(
              loader,
              excludedIds: const <int>{},
              isCurrent: () => true,
            );
          }
          return (
            calls: calls,
            ids: session.picks.map((p) => p.comic.id).toList(),
            tags: session.picks.map((p) => p.matchedTags.toList()).toList(),
          );
        }

        final first = await run();
        final second = await run();
        expect(first.calls, isNotEmpty);
        expect(second.calls, first.calls);
        expect(second.ids, first.ids);
        expect(second.ids.toSet().length, first.ids.length);
        expect(second.tags, first.tags);
      },
    );

    test('partial failures keep successes and retryOnly retries only the '
        'failed page', () async {
      final profile = positiveProfile();
      final session = WideDiscoverySession(profile: profile, seed: 6);
      final t0 = session.tags[0];
      final t1 = session.tags[1];
      var failFirst = true;
      final calls = <({String tag, int page})>[];

      Future<FetchComicResult> loader(String tag, int page) async {
        calls.add((tag: tag, page: page));
        if (tag == t0 && page == 1 && failFirst) {
          throw StateError('failing $tag page $page');
        }
        final idx = session.tags.indexOf(tag);
        final base = 60000 + idx * 100000;
        return _page(
          page: page,
          maxPage: 1,
          comics: <ComicSimple>[
            for (var i = 0; i < 6; i++) _comic(base + (page - 1) * 100 + i + 1),
          ],
        );
      }

      await session.load(
        loader,
        excludedIds: const <int>{},
        isCurrent: () => true,
      );
      expect(calls.length, 3);
      expect(calls.take(2).map((c) => c.tag).toSet(), <String>{t0, t1});
      expect(calls.take(2).every((c) => c.page == 1), isTrue);
      expect(calls[2].page, 1);
      expect(calls.take(2).map((c) => c.tag).contains(calls[2].tag), isFalse);
      expect(session.failedCount, 1);
      expect(session.hasMore, isTrue);
      expect(session.picks, isNotEmpty);
      expect(
        session.picks.any(
          (p) =>
              p.matchedTags.any((m) => profile.tagKey(m) == profile.tagKey(t0)),
        ),
        isFalse,
      );

      failFirst = false;
      calls.clear();
      final beforePicks = session.picks.length;
      await session.load(
        loader,
        excludedIds: const <int>{},
        isCurrent: () => true,
        retryOnly: true,
      );
      expect(calls.length, 1);
      expect(calls.single.tag, t0);
      expect(calls.single.page, 1);
      expect(session.failedCount, 0);
      expect(session.picks.length, greaterThan(beforePicks));
      expect(
        session.picks.any(
          (p) =>
              p.matchedTags.any((m) => profile.tagKey(m) == profile.tagKey(t0)),
        ),
        isTrue,
      );

      calls.clear();
      final afterRetry = session.picks.map((p) => p.comic.id).toList();
      await session.load(
        loader,
        excludedIds: const <int>{},
        isCurrent: () => true,
        retryOnly: true,
      );
      expect(calls, isEmpty);
      expect(session.picks.map((p) => p.comic.id).toList(), afterRetry);
    });

    test(
      'all-failed batches report retryable failures and terminate bounded',
      () async {
        final profile = positiveProfile();
        final session = WideDiscoverySession(profile: profile, seed: 8);
        final calls = <({String tag, int page})>[];

        Future<FetchComicResult> loader(String tag, int page) async {
          calls.add((tag: tag, page: page));
          throw StateError('offline');
        }

        var rounds = 0;
        var sawFailure = false;
        for (; rounds < 10 && session.hasMore; rounds++) {
          final before = calls.length;
          await session.load(
            loader,
            excludedIds: const <int>{},
            isCurrent: () => true,
          );
          expect(calls.length - before, lessThanOrEqualTo(3));
          if (session.failedCount > 0) {
            sawFailure = true;
          }
          expect(session.picks, isEmpty);
        }
        expect(rounds, lessThan(10));
        expect(session.hasMore, isFalse);
        expect(sawFailure, isTrue);
        expect(session.failedCount, 0);
        expect(session.picks, isEmpty);
        expect(calls.length, lessThanOrEqualTo(24));
        expect(calls.every((c) => c.page == 1), isTrue);
        expect(calls.map((c) => c.tag).toSet().length, lessThanOrEqualTo(8));
        for (final tag in calls.map((c) => c.tag).toSet()) {
          expect(calls.where((c) => c.tag == tag).length, lessThanOrEqualTo(3));
        }
      },
    );

    test('stale isCurrent skips loads, discards in-flight results, and blocks '
        'reentrancy', () async {
      final profile = positiveProfile();
      final session = WideDiscoverySession(profile: profile, seed: 9);
      final calls = <({String tag, int page})>[];

      Future<FetchComicResult> loader(String tag, int page) async {
        calls.add((tag: tag, page: page));
        final idx = session.tags.indexOf(tag);
        final base = 70000 + idx * 100000;
        return _page(
          page: page,
          maxPage: 2,
          comics: <ComicSimple>[
            for (var i = 0; i < 6; i++) _comic(base + (page - 1) * 100 + i + 1),
          ],
        );
      }

      await session.load(
        loader,
        excludedIds: const <int>{},
        isCurrent: () => false,
      );
      expect(calls, isEmpty);
      expect(session.picks, isEmpty);
      expect(session.deeperIds, isEmpty);

      await session.load(
        loader,
        excludedIds: const <int>{},
        isCurrent: () => true,
      );
      final snapshot = session.picks.map((p) => p.comic.id).toList();
      final deeperSnapshot = Set<int>.of(session.deeperIds);
      expect(snapshot, isNotEmpty);

      var current = true;
      final started = Completer<void>();
      final gate = Completer<void>();
      final staleCalls = <({String tag, int page})>[];

      Future<FetchComicResult> slowLoader(String tag, int page) async {
        staleCalls.add((tag: tag, page: page));
        if (!started.isCompleted) {
          started.complete();
        }
        await gate.future;
        final idx = session.tags.indexOf(tag);
        return _page(page: page, maxPage: 1, comics: [_comic(80000 + idx)]);
      }

      final future = session.load(
        slowLoader,
        excludedIds: const <int>{},
        isCurrent: () => current,
      );
      await started.future;
      var reentrantCalls = 0;
      await session.load(
        (tag, page) async {
          reentrantCalls++;
          return _page(page: page, maxPage: 1, comics: const <ComicSimple>[]);
        },
        excludedIds: const <int>{},
        isCurrent: () => true,
      );
      expect(reentrantCalls, 0);
      current = false;
      gate.complete();
      await future;
      expect(session.picks.map((p) => p.comic.id).toList(), snapshot);
      expect(session.deeperIds, deeperSnapshot);
      expect(staleCalls, isNotEmpty);

      calls.clear();
      await session.load(
        loader,
        excludedIds: const <int>{},
        isCurrent: () => true,
      );
      expect(calls, isNotEmpty);
      expect(calls.length, lessThanOrEqualTo(3));
      expect(session.picks.length, greaterThanOrEqualTo(snapshot.length));
    });
  });

  group('rankWidePicks', () {
    test('is deterministic, respects exclusions, and never infers tags from '
        'titles', () {
      final profile = positiveProfile();
      const t0 = 'tag0';
      const t1 = 'tag1';
      final byTag = <String, List<ComicSimple>>{
        t0: <ComicSimple>[
          for (var i = 0; i < 20; i++)
            _comic(900 + i, title: 'title mentions $t1 only'),
        ],
        t1: <ComicSimple>[_comic(950, title: 'title mentions $t0')],
      };
      const excluded = <int>{905};
      const seen = <int>{906};
      const deeper = <int>{950};

      final picks = rankWidePicks(
        profile: profile,
        byTag: byTag,
        excludedIds: excluded,
        seenIds: seen,
        deeperIds: deeper,
        limit: 10,
      );
      final again = rankWidePicks(
        profile: profile,
        byTag: byTag,
        excludedIds: excluded,
        seenIds: seen,
        deeperIds: deeper,
        limit: 10,
      );

      expect(picks, isNotEmpty);
      expect(picks.length, lessThanOrEqualTo(10));
      expect(
        picks.map((p) => p.comic.id).toList(),
        again.map((p) => p.comic.id).toList(),
      );
      final ids = picks.map((p) => p.comic.id).toList();
      expect(ids.toSet().length, ids.length);
      expect(ids, isNot(contains(905)));
      expect(ids, isNot(contains(906)));
      expect(ids, contains(950));
      final deepPick = picks.firstWhere((p) => p.comic.id == 950);
      expect(deepPick.matchedTags, <String>[t1]);
      final tag0Picks = picks.where((p) => p.comic.id != 950).toList();
      expect(tag0Picks, isNotEmpty);
      for (final pick in picks) {
        for (final matched in pick.matchedTags) {
          expect(<String>[t0, t1].contains(matched), isTrue);
        }
      }
      for (final pick in tag0Picks) {
        expect(pick.matchedTags, <String>[t0]);
        expect(pick.matchedTags.any((m) => m == t1), isFalse);
      }
    });

    test('reports the actual intersection of observed tags', () {
      final profile = positiveProfile();
      const t0 = 'tag0';
      const t1 = 'tag1';
      final picks = rankWidePicks(
        profile: profile,
        byTag: <String, List<ComicSimple>>{
          t0: <ComicSimple>[_comic(950, title: 'x')],
          t1: <ComicSimple>[_comic(950, title: 'x')],
        },
        excludedIds: const <int>{},
        seenIds: const <int>{},
        deeperIds: const <int>{},
        limit: 5,
      );
      expect(picks, hasLength(1));
      expect(picks.single.matchedTags.map(profile.tagKey).toSet(), <String>{
        t0,
        t1,
      });
      final reason = formatDiscoveryMatchReason(
        picks.single.matchedTags,
        profile: profile,
      );
      expect(reason, contains(t0));
      expect(reason, contains(t1));
    });

    test(
      'runBudgetedScan probes older stratum before initial reveal and surfaces older picks in slots 0..17',
      () async {
        final profile = positiveProfile(count: 3);
        final session = WideDiscoverySession(profile: profile, seed: 5);
        final now = DateTime.now().toUtc();
        final calls = <({String tag, int page})>[];
        var nextId = 100;

        final progress = await session.runBudgetedScan(
          (tag, page) async {
            calls.add((tag: tag, page: page));
            final isOlderPage = page >= 2;
            return _page(
              page: page,
              maxPage: 12,
              comics: <ComicSimple>[
                for (var i = 0; i < 8; i++)
                  ComicSimple(
                    id: nextId++,
                    cover: 'https://example.invalid/c/$nextId.jpg',
                    title: 'Work $nextId',
                    favouriteId: 0,
                    listedDate: isOlderPage
                        ? now.subtract(const Duration(days: 500))
                        : now.subtract(const Duration(days: 2)),
                    pageCount: 24,
                  ),
              ],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 4,
          requestDelay: Duration.zero,
        );

        expect(progress.requestsUsed, 4);
        expect(calls.length, 4);
        expect(calls.last.page, greaterThanOrEqualTo(2));
        expect(session.picks.length, 18);
        final firstBatchOlder = session.picks
            .take(18)
            .where(
              (p) =>
                  p.comic.listedDate != null &&
                  now.difference(p.comic.listedDate!.toUtc()).inDays >= 90,
            );
        expect(firstBatchOlder, isNotEmpty);
      },
    );

    test(
      '_hasOlderStratumCandidate ignores older pool items failing strict gate or relevance floor',
      () async {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['strongA'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 2,
              vote: TagFeedbackVote.like,
              tags: const <String>['strongA'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 3,
              vote: TagFeedbackVote.like,
              tags: const <String>['strongA'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 4,
              vote: TagFeedbackVote.like,
              tags: const <String>['strongB'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 5,
              vote: TagFeedbackVote.like,
              tags: const <String>['weakC'],
              timestamp: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );
        final session = WideDiscoverySession(profile: profile, seed: 9);
        final now = DateTime.now().toUtc();
        final calls = <({String tag, int page})>[];

        await session.runBudgetedScan(
          (tag, page) async {
            calls.add((tag: tag, page: page));
            if (page == 1) {
              return _page(
                page: 1,
                maxPage: 10,
                comics: <ComicSimple>[
                  // Fresh valid item
                  ComicSimple(
                    id: 1000 + calls.length * 10,
                    cover: 'https://example.invalid/c/1.jpg',
                    title: 'Fresh $tag',
                    favouriteId: 0,
                    listedDate: now.subtract(const Duration(days: 1)),
                    pageCount: 24,
                  ),
                  // Two older items that fail strict gate (pageCount < 4)
                  ComicSimple(
                    id: 2000 + calls.length * 10 + 1,
                    cover: 'https://example.invalid/c/2.jpg',
                    title: 'Short old 1 $tag',
                    favouriteId: 0,
                    listedDate: now.subtract(const Duration(days: 400)),
                    pageCount: 2,
                  ),
                  ComicSimple(
                    id: 2000 + calls.length * 10 + 2,
                    cover: 'https://example.invalid/c/3.jpg',
                    title: 'Short old 2 $tag',
                    favouriteId: 0,
                    listedDate: now.subtract(const Duration(days: 420)),
                    pageCount: 3,
                  ),
                ],
              );
            }
            return _page(
              page: page,
              maxPage: 10,
              comics: <ComicSimple>[
                ComicSimple(
                  id: 3000 + calls.length,
                  cover: 'https://example.invalid/c/old.jpg',
                  title: 'Qualified old $tag',
                  favouriteId: 0,
                  listedDate: now.subtract(const Duration(days: 500)),
                  pageCount: 28,
                ),
              ],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 4,
          requestDelay: Duration.zero,
        );

        // The 2 short older items must NOT suppress the older-stratum probe.
        expect(calls.any((c) => c.page >= 2), isTrue);
      },
    );

    test(
      'WideDiscoverySession._reveal enables applyTagRarity to boost rare tags over high-page-count tags',
      () async {
        final profile = engine.buildProfile(
          feedback: <TagFeedbackRecord>[
            TagFeedbackRecord(
              workId: 1,
              vote: TagFeedbackVote.like,
              tags: const <String>['commonTag'],
              timestamp: baseTime,
            ),
            TagFeedbackRecord(
              workId: 2,
              vote: TagFeedbackVote.like,
              tags: const <String>['rareTag'],
              timestamp: baseTime,
            ),
          ],
          referenceTime: baseTime,
        );
        final session = WideDiscoverySession(profile: profile, seed: 1);
        await session.load(
          (tag, page) async {
            if (tag == 'commonTag') {
              return _page(
                page: 1,
                maxPage: 1000,
                comics: <ComicSimple>[_comic(101)],
              );
            }
            return _page(
              page: 1,
              maxPage: 5,
              comics: <ComicSimple>[_comic(202)],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: false,
        );

        expect(session.picks, hasLength(2));
        expect(session.picks.first.comic.id, 202);
        expect(
          session.picks.first.score,
          greaterThan(session.picks.last.score),
        );
      },
    );

    test(
      'runBudgetedScan respects shared tapBudget and preserves 500ms governor minInterval',
      () async {
        final profile = positiveProfile(count: 6);
        final session = WideDiscoverySession(profile: profile, seed: 2);
        var now = DateTime.utc(2026, 12, 23, 12);
        final sleeps = <Duration>[];
        final governor = RecommendRequestGovernor(
          minInterval: defaultRecommendGovernorMinInterval,
          now: () => now,
          sleep: (d) async {
            sleeps.add(d);
            now = now.add(d);
          },
        );
        final tapBudget = RecommendTapBudget(limit: 2);
        var loaderCalls = 0;

        final progress = await session.runBudgetedScan(
          (tag, page) async {
            loaderCalls++;
            return _page(
              page: page,
              maxPage: 5,
              comics: <ComicSimple>[_comic(500 + loaderCalls)],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 12,
          requestDelay: defaultWideQualityScanRequestDelay,
          governor: governor,
          tapBudget: tapBudget,
          siteOrigin: 'https://www.wnacg.buzz',
          ensureOlderStratum: false,
        );

        expect(loaderCalls, 2);
        expect(tapBudget.used, 2);
        expect(progress.requestsUsed, 2);
        expect(progress.budgetExhausted, isTrue);
        expect(
          progress.stopReason,
          WideDiscoveryScanStopReason.budgetExhausted,
        );
        expect(sleeps, isNotEmpty);
        for (final s in sleeps) {
          expect(s, greaterThanOrEqualTo(defaultRecommendGovernorMinInterval));
        }
      },
    );

    test(
      'RecommendRequestGovernor trips transientFailure circuit after 3 consecutive 5xx/timeout/network errors, resets on success, and expires after shorter cooldown',
      () async {
        var fakeNow = DateTime.utc(2026, 12, 26, 3, 0, 0);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          now: () => fakeNow,
          sleep: (_) async {},
        );
        const origin = 'https://mirror-outage.example';

        // Non-transient errors (404, 410, parse) must never trip the circuit.
        for (final err in <Object>[
          const site.SiteHttpException('Not Found', statusCode: 404),
          const site.SiteHttpException('Gone', statusCode: 410),
          const site.SiteParseException('bad html'),
          const FormatException('bad format'),
        ]) {
          await expectLater(
            governor.run(origin: origin, action: () async => throw err),
            throwsA(anything),
          );
        }
        expect(governor.isCircuitOpen(origin), isFalse);

        // Two transient errors followed by a success reset the streak to zero.
        for (final err in <Object>[
          const site.SiteHttpException('Bad Gateway', statusCode: 502),
          TimeoutException('timed out'),
        ]) {
          await expectLater(
            governor.run(origin: origin, action: () async => throw err),
            throwsA(anything),
          );
        }
        expect(governor.isCircuitOpen(origin), isFalse);

        final okVal = await governor.run(
          origin: origin,
          action: () async => 42,
        );
        expect(okVal, 42);
        expect(governor.isCircuitOpen(origin), isFalse);

        // Two more transient errors still do not trip because the streak reset.
        await expectLater(
          governor.run(
            origin: origin,
            action: () async => throw const SocketException('reset'),
          ),
          throwsA(isA<SocketException>()),
        );
        await expectLater(
          governor.run(
            origin: origin,
            action: () async => throw ClientException('closed'),
          ),
          throwsA(isA<ClientException>()),
        );
        expect(governor.isCircuitOpen(origin), isFalse);

        // Third consecutive transient error opens the transientFailure circuit
        // and throws RecommendGovernorCircuitOpenException with cause.
        await expectLater(
          governor.run(
            origin: origin,
            action: () async => throw const site.SiteHttpException(
              'Service Unavailable',
              statusCode: 503,
            ),
          ),
          throwsA(
            isA<RecommendGovernorCircuitOpenException>()
                .having(
                  (e) => e.isTransientFailure,
                  'isTransientFailure',
                  isTrue,
                )
                .having((e) => e.cause, 'cause', isA<site.SiteHttpException>()),
          ),
        );
        expect(governor.isCircuitOpen(origin), isTrue);
        expect(
          governor.circuitTripReason(origin),
          RecommendCircuitTripReason.transientFailure,
        );
        final rem = governor.remainingCooldown(origin);
        expect(rem, isNotNull);
        expect(rem!, lessThan(defaultRecommendGovernorCircuitCooldown));

        // Next call is rejected immediately without invoking action.
        var invoked = false;
        await expectLater(
          governor.run(
            origin: origin,
            action: () async {
              invoked = true;
              return 1;
            },
          ),
          throwsA(
            isA<RecommendGovernorCircuitOpenException>()
                .having(
                  (e) => e.isTransientFailure,
                  'isTransientFailure',
                  isTrue,
                )
                .having((e) => e.cause, 'cause', isNull),
          ),
        );
        expect(invoked, isFalse);

        // After transient cooldown expires, requests succeed again.
        fakeNow = fakeNow.add(
          defaultRecommendGovernorTransientCooldown +
              const Duration(seconds: 1),
        );
        expect(governor.isCircuitOpen(origin), isFalse);
        expect(await governor.run(origin: origin, action: () async => 99), 99);

        // HTTP 503 WITH Retry-After must still trip rateLimited immediately
        // and honor the 45s Retry-After shorter than the 60s defaultCooldown.
        const retryOrigin = 'https://retry-503.example';
        await expectLater(
          governor.run(
            origin: retryOrigin,
            action: () async => throw const site.SiteHttpException(
              'Service Unavailable',
              statusCode: 503,
              retryAfter: Duration(seconds: 45),
            ),
          ),
          throwsA(
            isA<RecommendGovernorCircuitOpenException>()
                .having((e) => e.isRateLimited, 'isRateLimited', isTrue)
                .having(
                  (e) => e.retryAfter,
                  'retryAfter',
                  const Duration(seconds: 45),
                )
                .having((e) => e.cause, 'cause', isA<site.SiteHttpException>()),
          ),
        );
        expect(
          governor.circuitTripReason(retryOrigin),
          RecommendCircuitTripReason.rateLimited,
        );
        expect(
          governor.remainingCooldown(retryOrigin),
          const Duration(seconds: 45),
        );
      },
    );

    test(
      'enrichAndRerankDiscoveryPicks stops once transientFailure circuit opens and preserves fetched tags',
      () async {
        final profile = positiveProfile(count: 4);
        final coarsePicks = <DiscoveryPick>[
          for (var i = 1; i <= 8; i++)
            DiscoveryPick(
              comic: _comic(1000 + i),
              score: 1.0,
              matchedTags: const <String>['tag0'],
            ),
        ];
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          now: () => DateTime.utc(2026, 12, 26, 4, 0, 0),
          sleep: (_) async {},
        );
        const origin = 'https://enrich-outage.example';
        var loaderCalls = 0;

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          siteOrigin: origin,
          tagLoader: (workId) async {
            loaderCalls++;
            if (loaderCalls == 1) {
              return const <String>['tag0', 'tag1'];
            }
            throw const site.SiteHttpException('Bad Gateway', statusCode: 502);
          },
          isCurrent: () => true,
          maxUncachedRequests: 8,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          governor: governor,
        );

        // 1 success + 3 consecutive 502s trip the circuit; remaining 4 targets
        // are not probed.
        expect(loaderCalls, 4);
        expect(result.fetchedCount, 1);
        expect(result.failedCount, 3);
        expect(result.stopReason, DetailEnrichStopReason.transientFailure);
        expect(result.picks, isNotEmpty);
        expect(result.resolvedTagsById[1001], const <String>['tag0', 'tag1']);
        expect(governor.isCircuitOpen(origin), isTrue);
      },
    );

    test(
      'runBudgetedScan stops once transientFailure circuit opens and preserves already collected picks',
      () async {
        final profile = positiveProfile(count: 8);
        final session = WideDiscoverySession(profile: profile, seed: 1);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          now: () => DateTime.utc(2026, 12, 26, 5, 0, 0),
          sleep: (_) async {},
        );
        const origin = 'https://scan-outage.example';
        var loaderCalls = 0;

        final progress = await session.runBudgetedScan(
          (tag, page) async {
            loaderCalls++;
            if (loaderCalls == 1) {
              return _page(
                page: page,
                maxPage: 2,
                comics: <ComicSimple>[_comic(8001), _comic(8002)],
              );
            }
            throw TimeoutException('mirror timeout');
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 12,
          requestDelay: Duration.zero,
          governor: governor,
          siteOrigin: origin,
          ensureOlderStratum: false,
        );

        // 1 success + 3 consecutive timeouts trip the shared circuit; scan
        // stops immediately without draining the 12-request budget.
        expect(loaderCalls, 4);
        expect(progress.requestsUsed, 4);
        expect(
          progress.stopReason,
          WideDiscoveryScanStopReason.transientFailure,
        );
        expect(session.picks.map((p) => p.comic.id), containsAll([8001, 8002]));
        expect(governor.isCircuitOpen(origin), isTrue);
      },
    );

    test(
      'WideDiscoverySession.load records lastCircuitOpenError and prevents loadOlderStratum probing',
      () async {
        final profile = positiveProfile(count: 6);
        final session = WideDiscoverySession(profile: profile, seed: 2);
        var fakeNow = DateTime.utc(2026, 12, 26, 6, 0, 0);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 30),
          now: () => fakeNow,
          sleep: (_) async {},
        );
        const origin = 'https://session-circuit.example';

        // Case 1: Circuit already open on first load -> zero loader calls,
        // lastCircuitOpenError populated, cold-start preserved.
        governor.recordError(
          origin,
          const site.SiteHttpException(
            'Too Many Requests',
            statusCode: 429,
            retryAfter: Duration(seconds: 25),
          ),
        );
        var calls = 0;
        await session.load(
          (tag, page) async {
            calls++;
            return _page(
              page: page,
              maxPage: 10,
              comics: <ComicSimple>[_comic(9000 + calls)],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          governor: governor,
          siteOrigin: origin,
        );
        expect(calls, 0);
        expect(session.lastCircuitOpenError, isNotNull);
        expect(session.lastCircuitOpenError!.isRateLimited, isTrue);
        expect(session.failedCount, 0);

        // Case 2: After cooldown, tag 0 succeeds with maxPage=10 (eligible for
        // older-stratum probing) and trips circuit right after; tag 1 hits open
        // circuit and loadOlderStratum must NOT be called.
        fakeNow = fakeNow.add(const Duration(seconds: 35));
        final calledPages = <({String tag, int page})>[];
        await session.load(
          (tag, page) async {
            calledPages.add((tag: tag, page: page));
            if (calledPages.length == 1) {
              governor.recordError(
                origin,
                const site.SiteChallengeException('challenge'),
              );
            }
            return _page(
              page: page,
              maxPage: 10,
              comics: <ComicSimple>[_comic(9100 + calledPages.length)],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          olderStratumDelay: Duration.zero,
          governor: governor,
          siteOrigin: origin,
        );
        expect(calledPages, <({String tag, int page})>[
          (tag: session.tags.first, page: 1),
        ]);
        expect(session.lastCircuitOpenError, isNotNull);
        expect(session.lastCircuitOpenError!.isSiteBlocked, isTrue);
        expect(session.picks, isNotEmpty);
      },
    );

    test(
      'fetchDiscoveryTagBatch stops immediately after first RecommendGovernorCircuitOpenException',
      () async {
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 60),
          now: () => DateTime.utc(2026, 12, 26, 7, 0, 0),
          sleep: (_) async {},
        );
        const origin = 'https://manual-circuit.example';
        governor.recordError(
          origin,
          const site.SiteHttpException('429', statusCode: 429),
        );

        var loaderCalls = 0;
        final outcomes = await fetchDiscoveryTagBatch(
          const <({String tag, int page})>[
            (tag: 'TagA', page: 1),
            (tag: 'TagB', page: 1),
            (tag: 'TagC', page: 1),
          ],
          (tag, page) async {
            loaderCalls++;
            return _page(
              page: page,
              maxPage: 1,
              comics: <ComicSimple>[_comic(9500 + loaderCalls)],
            );
          },
          governor: governor,
          origin: origin,
        );

        expect(loaderCalls, 0);
        expect(outcomes, hasLength(1));
        expect(outcomes.first.tag, 'TagA');
        expect(
          outcomes.first.error,
          isA<RecommendGovernorCircuitOpenException>(),
        );
      },
    );

    test(
      'WideDiscoverySession.load surfaces final-slot 429 pause notice and blocks older-stratum probing on transient-failure trip',
      () async {
        final profile = positiveProfile(count: 6);
        final fakeNow = DateTime.utc(2026, 12, 27, 2, 0, 0);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 30),
          now: () => fakeNow,
          sleep: (_) async {},
        );

        // Case 1: Final batch slot (slot 3) trips 429 -> lastCircuitOpenError
        // is populated and ensureOlderStratum does not probe deeper pages.
        const finalSlotOrigin = 'https://final-slot-429.example';
        final session1 = WideDiscoverySession(profile: profile, seed: 3);
        final pages1 = <({String tag, int page})>[];
        await session1.load(
          (tag, page) async {
            pages1.add((tag: tag, page: page));
            if (pages1.length == 3) {
              throw const site.SiteHttpException(
                'Too Many Requests',
                statusCode: 429,
                retryAfter: Duration(seconds: 15),
              );
            }
            return _page(
              page: page,
              maxPage: 10,
              comics: <ComicSimple>[_comic(9600 + pages1.length)],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          olderStratumDelay: Duration.zero,
          governor: governor,
          siteOrigin: finalSlotOrigin,
        );
        expect(pages1, hasLength(3));
        expect(pages1.every((p) => p.page == 1), isTrue);
        expect(session1.lastCircuitOpenError, isNotNull);
        expect(session1.lastCircuitOpenError!.isRateLimited, isTrue);
        expect(
          session1.lastCircuitOpenError!.retryAfter,
          const Duration(seconds: 15),
        );
        expect(
          session1.lastCircuitOpenError!.cause,
          isA<site.SiteHttpException>(),
        );
        expect(session1.picks, hasLength(2));

        // Case 2: 3rd consecutive transient failure on final slot ->
        // lastCircuitOpenError is transientFailure and ensureOlderStratum is skipped.
        const transientOrigin = 'https://transient-slot.example';
        final session2 = WideDiscoverySession(profile: profile, seed: 4);
        // Prime 1 prior transient failure on the same origin before load, so
        // slot 1 succeeds (resetting streak), or prime 2 after slot 1.
        // Instead, use a governor with transientFailureThreshold = 2:
        // slot 1 succeeds (maxPage: 10), slot 2 & 3 throw 502 -> trips on slot 3!
        final governor2 = RecommendRequestGovernor(
          minInterval: Duration.zero,
          transientFailureThreshold: 2,
          now: () => fakeNow,
          sleep: (_) async {},
        );
        final pages2 = <({String tag, int page})>[];
        await session2.load(
          (tag, page) async {
            pages2.add((tag: tag, page: page));
            if (pages2.length >= 2) {
              throw const site.SiteHttpException(
                'Bad Gateway',
                statusCode: 502,
              );
            }
            return _page(
              page: page,
              maxPage: 10,
              comics: <ComicSimple>[_comic(9700 + pages2.length)],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          olderStratumDelay: Duration.zero,
          governor: governor2,
          siteOrigin: transientOrigin,
        );
        expect(pages2, hasLength(3));
        expect(pages2.every((p) => p.page == 1), isTrue);
        expect(session2.lastCircuitOpenError, isNotNull);
        expect(session2.lastCircuitOpenError!.isTransientFailure, isTrue);
        expect(session2.picks, hasLength(1));
      },
    );

    test(
      'runBudgetedScan keeps requestsUsed counted when a dispatched request trips governor 429',
      () async {
        final profile = positiveProfile(count: 6);
        final session = WideDiscoverySession(profile: profile, seed: 5);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          defaultCooldown: const Duration(seconds: 60),
          now: () => DateTime.utc(2026, 12, 27, 3, 0, 0),
          sleep: (_) async {},
        );
        const origin = 'https://scan-429-dispatched.example';
        var dispatched = 0;

        final progress = await session.runBudgetedScan(
          (tag, page) async {
            dispatched++;
            if (dispatched == 2) {
              throw const site.SiteHttpException(
                'Too Many Requests',
                statusCode: 429,
                retryAfter: Duration(seconds: 10),
              );
            }
            return _page(
              page: page,
              maxPage: 2,
              comics: <ComicSimple>[_comic(9800 + dispatched)],
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 6,
          requestDelay: Duration.zero,
          governor: governor,
          siteOrigin: origin,
          ensureOlderStratum: false,
        );

        expect(dispatched, 2);
        expect(progress.requestsUsed, 2);
        expect(progress.stopReason, WideDiscoveryScanStopReason.rateLimited);
        expect(progress.rateLimited, isTrue);
        expect(session.picks.map((p) => p.comic.id), contains(9801));
      },
    );
  });
}
