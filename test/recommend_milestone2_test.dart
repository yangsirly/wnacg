import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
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

class _MemoryKvStore implements RecommendKvStore {
  final Map<String, String> data = <String, String>{};
  int writeCount = 0;

  @override
  Future<String> read(String key) async => data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    writeCount++;
    data[key] = value;
  }
}

void main() {
  group('local tag rarity (IDF-like) adjustment', () {
    test('returns uniform 1.0 for small pools, single tag, or balanced tags', () {
      expect(computeLocalTagRarityFactors({'a': 2, 'b': 1}, 3), {
        'a': 1.0,
        'b': 1.0,
      });
      expect(computeLocalTagRarityFactors({'a': 10}, 10), {'a': 1.0});
      expect(computeLocalTagRarityFactors({'a': 10, 'b': 10}, 20), {
        'a': 1.0,
        'b': 1.0,
      });
    });

    test('dampens generic dominant tag while keeping rare and multi-tag matches strong', () {
      final profile = _profileWith(<String, double>{
        'generic': 0.50,
        'niche': 0.45,
        'bad': -0.40,
      });
      final byTag = <String, List<ComicSimple>>{
        'generic': <ComicSimple>[for (var i = 1; i <= 18; i++) _comic(i)],
        'niche': <ComicSimple>[_comic(1), _comic(19)],
        'bad': <ComicSimple>[_comic(19), _comic(20)],
      };

      final adjusted = mixDiscovery(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        limit: 20,
        applyTagRarity: true,
      );
      final byId = <int, DiscoveryPick>{
        for (final pick in adjusted) pick.comic.id: pick,
      };
      // Work 1 matches both generic and niche -> highest positive score.
      expect(byId[1]!.score, greaterThan(byId[2]!.score));
      // Negative weight is never weakened by rarity adjustment.
      expect(byId[20]!.score, closeTo(-0.40, 1e-9));

      // Default applyTagRarity: false preserves raw scores.
      final raw = mixDiscovery(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        limit: 20,
      );
      final rawById = <int, DiscoveryPick>{
        for (final pick in raw) pick.comic.id: pick,
      };
      expect(rawById[2]!.score, closeTo(0.50, 1e-9));
      expect(byId[2]!.score, lessThan(rawById[2]!.score));
    });

    test('orders matchedTags and primaryTag using rarity-adjusted weights', () {
      final profile = _profileWith(<String, double>{
        'generic': 0.50,
        'niche': 0.45,
      });
      final byTag = <String, List<ComicSimple>>{
        'generic': <ComicSimple>[for (var i = 1; i <= 18; i++) _comic(i)],
        'niche': <ComicSimple>[_comic(1), _comic(19)],
      };

      final adjusted = mixDiscovery(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{},
        limit: 20,
        applyTagRarity: true,
      );
      final work1 = adjusted.firstWhere((pick) => pick.comic.id == 1);
      // After rarity dampening, niche (0.45 * 1.0 = 0.45) outranks generic
      // (0.50 * dampened < 0.45), so niche becomes the primary matched tag.
      expect(work1.matchedTags.first, 'niche');
    });
  });

  group('DiscoveryStateStore', () {
    test('persists bounded deduped seen/dismissed IDs and supports undismiss', () async {
      final kv = _MemoryKvStore();
      final store = DiscoveryStateStore(kv: kv);

      final s1 = await store.recordSeen([1, 2, 0, -5, 1, 3]);
      expect(s1.seenOrder, [2, 1, 3]);

      final s2 = await store.dismiss([10, 20]);
      expect(s2.dismissedIds, {10, 20});

      final s3 = await store.undismiss([10]);
      expect(s3.dismissedIds, {20});

      final reloaded = await DiscoveryStateStore(kv: kv).load();
      expect(reloaded.seenOrder, [2, 1, 3]);
      expect(reloaded.dismissedIds, {20});
    });

    test('protects corrupt or unsupported payload from silent overwrite', () async {
      final kv = _MemoryKvStore();
      kv.data[labDiscoveryStatePropertyKey] = '{not valid json';
      final store = DiscoveryStateStore(kv: kv);

      final loaded = await store.load();
      expect(loaded.isEmpty, isTrue);
      expect(store.hasCorruption, isTrue);

      await store.dismiss([42]);
      expect(kv.writeCount, 0);
      expect(kv.data[labDiscoveryStatePropertyKey], '{not valid json');
    });

    test('rejects schema mismatch, non-list fields, and mixed invalid elements', () async {
      final payloads = <String>[
        '{"v":2,"seen":[1],"dismissed":[]}',
        '{"v":1,"seen":"bad","dismissed":[]}',
        '{"v":1,"seen":[1],"dismissed":{}}',
        '{"v":1,"seen":["bad",5],"dismissed":[]}',
        '{"v":1,"seen":[-1,5],"dismissed":[]}',
        '{"v":1,"seen":[],"dismissed":[0,9]}',
      ];
      for (final raw in payloads) {
        final kv = _MemoryKvStore();
        kv.data[labDiscoveryStatePropertyKey] = raw;
        final store = DiscoveryStateStore(kv: kv);

        final loaded = await store.load();
        expect(loaded.isEmpty, isTrue, reason: raw);
        expect(store.hasCorruption, isTrue, reason: raw);

        await store.recordSeen([7]);
        expect(kv.writeCount, 0, reason: raw);
        expect(kv.data[labDiscoveryStatePropertyKey], raw);
      }
    });

    test('enforces FIFO eviction caps for seen (1000) and dismissed (500)', () async {
      final kv = _MemoryKvStore();
      final store = DiscoveryStateStore(kv: kv);

      final seenState = await store.recordSeen([
        for (var i = 1; i <= maxDiscoverySeenIds + 10; i++) i,
      ]);
      expect(seenState.seenOrder.length, maxDiscoverySeenIds);
      expect(seenState.seenOrder.first, 11);
      expect(seenState.seenOrder.last, maxDiscoverySeenIds + 10);

      final dismissedState = await store.dismiss([
        for (var i = 1; i <= maxDiscoveryDismissedIds + 5; i++) i,
      ]);
      expect(dismissedState.dismissedOrder.length, maxDiscoveryDismissedIds);
      expect(dismissedState.dismissedOrder.first, 6);
      expect(dismissedState.dismissedOrder.last, maxDiscoveryDismissedIds + 5);
    });
  });

  group('unseen preference and explicit selection protection', () {
    test('rankWidePicks prefers unseen works and never hides explicitlySelectedIds', () {
      final profile = _profileWith(<String, double>{'a': 0.80, 'b': 0.20});
      final byTag = <String, List<ComicSimple>>{
        'a': <ComicSimple>[_comic(1), _comic(2)],
        'b': <ComicSimple>[_comic(3), _comic(4)],
      };

      final picks = rankWidePicks(
        profile: profile,
        byTag: byTag,
        excludedIds: const <int>{2},
        seenIds: const <int>{},
        deeperIds: const <int>{},
        priorSeenIds: const <int>{1},
        explicitlySelectedIds: const <int>{2},
        limit: 4,
      );
      final ids = picks.map((p) => p.comic.id).toList();
      // 2 is explicitly selected so it stays visible and ahead of priorSeenIds {1}.
      expect(ids, contains(2));
      expect(ids.indexOf(2), lessThan(ids.indexOf(1)));
      expect(ids.indexOf(3), lessThan(ids.indexOf(1)));
      expect(ids.indexOf(4), lessThan(ids.indexOf(1)));
    });
  });

  group('WideDiscoverySession Retry-After and non-silent failure', () {
    test('stops on HTTP 429, caps Retry-After, preserves partial results, and reports error', () async {
      final profile = _profileWith(<String, double>{
        't1': 0.90,
        't2': 0.80,
        't3': 0.70,
      });
      final session = WideDiscoverySession(profile: profile, seed: 1);

      var calls = 0;
      final progress = await session.runBudgetedScan(
        (tag, page) async {
          calls++;
          if (calls == 1) {
            return _page(page: 1, maxPage: 3, comics: [_comic(101), _comic(102)]);
          }
          throw const site.SiteHttpException(
            'Too Many Requests',
            statusCode: 429,
            retryAfter: Duration(seconds: 60),
          );
        },
        excludedIds: const <int>{},
        isCurrent: () => true,
        maxRequests: 6,
        retryAfterCap: const Duration(milliseconds: 10),
      );

      expect(calls, 2);
      expect(progress.rateLimited, isTrue);
      expect(progress.stopReason, WideDiscoveryScanStopReason.rateLimited);
      expect(progress.retryAfterApplied, const Duration(milliseconds: 10));
      expect(progress.lastErrorMessage, contains('HTTP 429'));
      expect(session.picks.map((p) => p.comic.id), containsAll([101, 102]));
    });

    test('reports allFailed cleanly without silent swallow', () async {
      final profile = _profileWith(<String, double>{'t1': 0.90});
      final session = WideDiscoverySession(profile: profile, seed: 1);

      final progress = await session.runBudgetedScan(
        (tag, page) async => throw const site.SiteHttpException(
          'Service Unavailable',
          statusCode: 503,
        ),
        excludedIds: const <int>{},
        isCurrent: () => true,
        maxRequests: 3,
      );

      expect(progress.stopReason, WideDiscoveryScanStopReason.allFailed);
      expect(progress.lastErrorMessage, contains('HTTP 503'));
      expect(session.picks, isEmpty);
    });

    test('preserves allFailed when the only budgeted request fails', () async {
      final profile = _profileWith(<String, double>{'t1': 0.90});
      final session = WideDiscoverySession(profile: profile, seed: 1);

      final progress = await session.runBudgetedScan(
        (tag, page) async => throw const site.SiteHttpException(
          'Service Unavailable',
          statusCode: 503,
        ),
        excludedIds: const <int>{},
        isCurrent: () => true,
        maxRequests: 1,
      );

      expect(progress.requestsUsed, 1);
      expect(progress.budgetExhausted, isTrue);
      expect(progress.stopReason, WideDiscoveryScanStopReason.allFailed);
    });

    test('does not sleep on Retry-After when stopping immediately and sanitizes message', () async {
      final profile = _profileWith(<String, double>{'t1': 0.90});
      final session = WideDiscoverySession(profile: profile, seed: 1);

      final sw = Stopwatch()..start();
      final progress = await session.runBudgetedScan(
        (tag, page) async => throw const site.SiteHttpException(
          'Too Many Requests',
          statusCode: 429,
          retryAfter: Duration(seconds: 60),
        ),
        excludedIds: const <int>{},
        isCurrent: () => true,
        maxRequests: 3,
        retryAfterCap: const Duration(seconds: 8),
      );
      sw.stop();

      expect(sw.elapsedMilliseconds, lessThan(1500));
      expect(progress.stopReason, WideDiscoveryScanStopReason.rateLimited);
      expect(progress.retryAfterApplied, const Duration(seconds: 8));
      expect(progress.lastErrorMessage, contains('8 秒'));
      expect(progress.lastErrorMessage, isNot(contains('60')));
    });

    test('formats sub-second and non-429 Retry-After messages safely', () async {
      final profile = _profileWith(<String, double>{'t1': 0.90});
      final sessionSub = WideDiscoverySession(profile: profile, seed: 1);
      final sub = await sessionSub.runBudgetedScan(
        (tag, page) async => throw const site.SiteHttpException(
          'Too Many Requests',
          statusCode: 429,
          retryAfter: Duration(milliseconds: 500),
        ),
        excludedIds: const <int>{},
        isCurrent: () => true,
        maxRequests: 2,
      );
      expect(sub.lastErrorMessage, contains('不足 1 秒'));
      expect(sub.lastErrorMessage, isNot(contains('0 秒')));

      final session503 = WideDiscoverySession(profile: profile, seed: 1);
      final non429 = await session503.runBudgetedScan(
        (tag, page) async => throw const site.SiteHttpException(
          'Service Unavailable',
          statusCode: 503,
          retryAfter: Duration(seconds: 45),
        ),
        excludedIds: const <int>{},
        isCurrent: () => true,
        maxRequests: 2,
      );
      expect(non429.rateLimited, isTrue);
      expect(non429.retryAfterApplied, const Duration(seconds: 8));
      expect(non429.lastErrorMessage, contains('HTTP 503'));
      expect(non429.lastErrorMessage, contains('8 秒'));
      expect(non429.lastErrorMessage, isNot(contains('45')));
    });
  });
}
