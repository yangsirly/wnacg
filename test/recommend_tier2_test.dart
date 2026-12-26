import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_screen.dart';
import 'package:wnacg/lab/recommend/discovery_state_store.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';

class _DummyLocalSource implements RecommendLocalDataSource {
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    return RecommendLocalDataset(
      taggedWorks: const <RecommendLocalWork>[],
      untaggedLocalCount: 0,
      taggedHistoryCount: 0,
      untaggedHistoryCount: 0,
    );
  }
}

class _DummyFolderSource implements OfficialFolderSource {
  @override
  bool get isLoggedIn => false;

  @override
  String get sessionScopeKey => 'offline-test';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async =>
      const FetchComicResult(
        comics: <ComicSimple>[],
        currentPage: 1,
        maxPage: 1,
      );
}

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int writeCount = 0;
  bool failWrite = false;

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    if (failWrite) {
      throw StateError('simulated kv write failure');
    }
    writeCount++;
    values[key] = value;
  }
}

ComicSimple _comic(int id, {String title = '', DateTime? listedDate}) =>
    ComicSimple(
      id: id,
      cover: '',
      title: title.isEmpty ? 'Work $id' : title,
      favouriteId: 0,
      favouriteRecordId: 0,
      listedDate: listedDate,
    );

TagPreferenceProfile _profile({
  Map<String, double> scores = const <String, double>{},
  Set<String> excludedTags = const <String>{},
}) {
  final affinities = <String, TagAffinity>{};
  final ordered = <String>[];
  for (final entry in scores.entries) {
    final key = defaultCanonicalizeTag(entry.key);
    affinities[key] = TagAffinity(
      canonicalTag: key,
      displayTag: entry.key,
      score: entry.value,
      explicitContribution: entry.value,
      folderContribution: 0.0,
      importedContribution: 0.0,
      implicitContribution: 0.0,
    );
    ordered.add(key);
  }
  return TagPreferenceProfile(
    tagAffinities: affinities,
    orderedTags: ordered,
    excludedTags: excludedTags.map(defaultCanonicalizeTag).toSet(),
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

void main() {
  group('ComicTagCache', () {
    test('origin-scoped persistence, LRU eviction, and TTL expiry', () async {
      final kv = _MemoryKv();
      final cache = ComicTagCache(
        kv: kv,
        maxEntries: 2,
        ttl: const Duration(days: 7),
      );
      const t0 = 1700000000000;

      await cache.putMetadataBatch(
        'https://www.WNACG.com/path',
        <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          1: (
            tags: <String>['alpha', 'beta'],
            pageCount: null,
            favoriteCount: null,
          ),
          2: (tags: <String>['gamma'], pageCount: null, favoriteCount: null),
        },
        nowMs: t0,
      );

      // Origin normalization hit vs cross-origin miss.
      expect(
        cache.lookup('https://www.wnacg.com', 1, nowMs: t0 + 1000),
        equals(<String>['alpha', 'beta']),
      );
      expect(
        cache.lookup('https://mirror.example', 1, nowMs: t0 + 1000),
        isNull,
      );

      // Work 1 was just touched, so adding work 3 evicts work 2 (LRU).
      await cache.putMetadataBatch(
        'https://www.wnacg.com',
        <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
          3: (tags: <String>['delta'], pageCount: null, favoriteCount: null),
        },
        nowMs: t0 + 2000,
      );
      expect(
        cache.lookup('https://www.wnacg.com', 1, nowMs: t0 + 3000),
        isNotNull,
      );
      expect(
        cache.lookup('https://www.wnacg.com', 2, nowMs: t0 + 3000),
        isNull,
      );
      expect(
        cache.lookup('https://www.wnacg.com', 3, nowMs: t0 + 3000),
        isNotNull,
      );

      // Reload from KV preserves entries.
      final reloaded = ComicTagCache(
        kv: kv,
        maxEntries: 2,
        ttl: const Duration(days: 7),
      );
      await reloaded.load();
      expect(
        reloaded.lookup('https://www.wnacg.com', 1, nowMs: t0 + 3000),
        equals(<String>['alpha', 'beta']),
      );

      // Expired after TTL.
      final expiredAt = t0 + const Duration(days: 8).inMilliseconds;
      expect(
        reloaded.lookup('https://www.wnacg.com', 1, nowMs: expiredAt),
        isNull,
      );
    });

    test(
      'corrupt payload recovers cleanly and allows subsequent writes',
      () async {
        final kv = _MemoryKv();
        const corrupt = '{"v": 99, "origins": "bad"}';
        kv.values[labComicTagsCachePropertyKey] = corrupt;

        final cache = ComicTagCache(kv: kv);
        await cache.load();
        expect(cache.hasCorruption, isFalse);
        expect(kv.values[labComicTagsCachePropertyKey], isEmpty);

        await cache.putMetadataBatch(
          'https://www.wnacg.com',
          <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
            10: (tags: <String>['alpha'], pageCount: null, favoriteCount: null),
          },
          nowMs: 1700000000000,
        );
        expect(kv.values[labComicTagsCachePropertyKey], isNot(equals(corrupt)));
        expect(kv.writeCount, greaterThan(0));
        final reloaded = ComicTagCache(kv: kv);
        await reloaded.load();
        expect(
          reloaded.lookup('https://www.wnacg.com', 10, nowMs: 1700000001000),
          equals(<String>['alpha']),
        );
      },
    );

    test(
      'empty-tag entries persist with shorter TTL than regular entries',
      () async {
        final kv = _MemoryKv();
        const t0 = 1700000000000;
        final cache = ComicTagCache(
          kv: kv,
          ttl: const Duration(days: 14),
          emptyTtl: const Duration(hours: 24),
        );
        await cache.putMetadataBatch(
          'https://www.wnacg.com',
          <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
            1: (tags: <String>['alpha'], pageCount: null, favoriteCount: null),
            2: (tags: const <String>[], pageCount: null, favoriteCount: null),
          },
          nowMs: t0,
        );

        final reloaded = ComicTagCache(
          kv: kv,
          ttl: const Duration(days: 14),
          emptyTtl: const Duration(hours: 24),
        );
        await reloaded.load();
        expect(
          reloaded.lookup(
            'https://www.wnacg.com',
            2,
            nowMs: t0 + const Duration(hours: 12).inMilliseconds,
          ),
          equals(const <String>[]),
        );
        // After 25h, empty-tag entry expires while regular entry remains fresh.
        final after25h = t0 + const Duration(hours: 25).inMilliseconds;
        expect(
          reloaded.lookup('https://www.wnacg.com', 2, nowMs: after25h),
          isNull,
        );
        expect(
          reloaded.lookup('https://www.wnacg.com', 1, nowMs: after25h),
          equals(<String>['alpha']),
        );
      },
    );

    test(
      'expired cleanup avoids writes on lookup and persists safely on putMetadataBatch',
      () async {
        final kv = _MemoryKv();
        const t0 = 1700000000000;
        final cache = ComicTagCache(
          kv: kv,
          ttl: const Duration(days: 7),
          emptyTtl: const Duration(hours: 12),
        );
        await cache.putMetadataBatch(
          'https://www.wnacg.com',
          <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
            1: (tags: <String>['alpha'], pageCount: null, favoriteCount: null),
            2: (tags: const <String>[], pageCount: null, favoriteCount: null),
          },
          nowMs: t0,
        );
        final writesAfterSeed = kv.writeCount;

        final after13h = t0 + const Duration(hours: 13).inMilliseconds;
        // Lookup removes expired entry in memory without writing to KV.
        expect(
          cache.lookup('https://www.wnacg.com', 2, nowMs: after13h),
          isNull,
        );
        expect(kv.writeCount, equals(writesAfterSeed));

        // Opportunistic prune inside putMetadataBatch persists the dirty removal cleanly.
        await cache.putMetadataBatch(
          'https://www.wnacg.com',
          <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
            4: (tags: <String>['gamma'], pageCount: null, favoriteCount: null),
          },
          nowMs: after13h,
        );
        expect(kv.writeCount, equals(writesAfterSeed + 1));
        final reloaded = ComicTagCache(
          kv: kv,
          ttl: const Duration(days: 7),
          emptyTtl: const Duration(hours: 12),
        );
        await reloaded.load();
        expect(reloaded.length, equals(2));
        expect(
          reloaded.lookup('https://www.wnacg.com', 2, nowMs: after13h),
          isNull,
        );
        expect(
          reloaded.lookup('https://www.wnacg.com', 1, nowMs: after13h),
          equals(<String>['alpha']),
        );
        expect(
          reloaded.lookup('https://www.wnacg.com', 4, nowMs: after13h),
          equals(<String>['gamma']),
        );

        // Opportunistic prune inside putMetadataBatch drops expired works 1 & 4 in the same single write.
        final writesBeforeBatch = kv.writeCount;
        final after8d = t0 + const Duration(days: 8).inMilliseconds;
        await reloaded.putMetadataBatch(
          'https://www.wnacg.com',
          <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
            3: (tags: <String>['beta'], pageCount: null, favoriteCount: null),
          },
          nowMs: after8d,
        );
        expect(kv.writeCount, equals(writesBeforeBatch + 1));
        expect(reloaded.length, equals(1));
        expect(
          reloaded.lookup('https://www.wnacg.com', 1, nowMs: after8d),
          isNull,
        );
        expect(
          reloaded.lookup('https://www.wnacg.com', 3, nowMs: after8d),
          equals(<String>['beta']),
        );
      },
    );
  });

  group('enrichAndRerankDiscoveryPicks', () {
    test('defaults enforce >=300ms spacing and 8-12 request budget', () {
      expect(
        defaultDetailEnrichDelay >= const Duration(milliseconds: 300),
        isTrue,
      );
      expect(
        defaultDetailEnrichBudget >= 8 && defaultDetailEnrichBudget <= 12,
        isTrue,
      );
      expect(maxDetailEnrichBudget, equals(12));
    });

    test(
      'cache hits skip loader and uncached obey sequential budget',
      () async {
        final kv = _MemoryKv();
        final cache = ComicTagCache(kv: kv);
        await cache.putMetadataBatch(
          'https://www.wnacg.com',
          <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
            1: (
              tags: <String>['alpha', 'beta'],
              pageCount: null,
              favoriteCount: null,
            ),
            3: (tags: <String>['alpha'], pageCount: null, favoriteCount: null),
          },
          nowMs: 1700000000000,
        );

        final coarse = <DiscoveryPick>[
          for (var id = 1; id <= 14; id++)
            DiscoveryPick(
              comic: _comic(id),
              matchedTags: const <String>['alpha'],
              score: 1.0,
            ),
        ];
        final profile = _profile(
          scores: <String, double>{'alpha': 1.0, 'beta': 2.0},
        );

        final requested = <int>[];
        var inFlight = 0;
        var maxInFlight = 0;

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          cache: cache,
          isCurrent: () => true,
          maxUncachedRequests: 8,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          nowMs: 1700000001000,
          tagLoader: (workId) async {
            inFlight++;
            if (inFlight > maxInFlight) maxInFlight = inFlight;
            requested.add(workId);
            await Future<void>.delayed(Duration.zero);
            inFlight--;
            return <String>['alpha'];
          },
        );

        expect(maxInFlight, equals(1));
        expect(result.cacheHits, equals(2));
        expect(result.fetchedCount, equals(8));
        expect(
          result.stopReason,
          equals(DetailEnrichStopReason.budgetExhausted),
        );
        expect(requested, equals(<int>[2, 4, 5, 6, 7, 8, 9, 10]));
        expect(result.picks.first.comic.id, equals(1));
        expect(result.picks.length, equals(14));
      },
    );

    test(
      'reranks with TagRecommendationEngine for multi-tag, negative, excluded, and tie diversity',
      () async {
        final profile = _profile(
          scores: <String, double>{
            'tagA': 1.0,
            'tagB': 1.2,
            'tagC': 1.0,
            'bad': -3.0,
          },
          excludedTags: const <String>{'blocked'},
        );
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['tagA'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['tagA'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['tagA'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(4),
            matchedTags: const <String>['tagC'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(5),
            matchedTags: const <String>['tagA'],
            score: 1.0,
          ),
        ];

        final details = <int, List<String>>{
          1: <String>['tagA', 'blocked'], // hidden excluded -> hard drop
          2: <String>['tagA', 'bad'], // hidden negative -> demoted
          3: <String>['tagA', 'tagB'], // true multi-tag overlap -> top
          4: <String>['tagC'], // same score as 5, different primary tag
          5: <String>['tagA'],
        };

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          filterLowScore: false,
          tagLoader: (id) async => details[id]!,
        );

        expect(result.excludedIds, equals(<int>{1}));
        expect(result.excludedCount, equals(1));
        expect(
          result.picks.map((p) => p.comic.id).toList(),
          equals(<int>[3, 4, 5, 2]),
        );
        expect(
          result.picks.first.matchedTags,
          containsAll(<String>['tagA', 'tagB']),
        );
        expect(result.picks.last.score, lessThan(0));
      },
    );

    test(
      'stops immediately on HTTP 429 Retry-After and keeps partial results',
      () async {
        final profile = _profile(
          scores: <String, double>{'alpha': 1.0, 'beta': 2.0},
        );
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];
        final calls = <int>[];
        final stopwatch = Stopwatch()..start();

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tagLoader: (id) async {
            calls.add(id);
            if (id == 1) return <String>['alpha', 'beta'];
            if (id == 2) {
              throw site.SiteHttpException(
                'Too Many Requests',
                statusCode: 429,
                uri: Uri.parse('https://www.wnacg.com/photos-index-aid-2.html'),
                retryAfter: const Duration(seconds: 30),
              );
            }
            return <String>['beta'];
          },
        );
        stopwatch.stop();

        expect(calls, equals(<int>[1, 2]));
        expect(result.rateLimited, isTrue);
        expect(result.stopReason, equals(DetailEnrichStopReason.rateLimited));
        expect(result.retryAfterApplied, equals(maxDetailEnrichRetryAfter));
        expect(result.lastErrorMessage, contains('429'));
        expect(result.fetchedCount, equals(1));
        expect(result.picks.length, equals(3));
        expect(result.picks.first.comic.id, equals(1));
        expect(stopwatch.elapsedMilliseconds, lessThan(500));
      },
    );

    test(
      'cancellation stops subsequent requests and preserves fetched results',
      () async {
        final profile = _profile(
          scores: <String, double>{'alpha': 1.0, 'beta': 2.0},
        );
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];
        var active = true;
        final calls = <int>[];
        final kv = _MemoryKv();
        final cache = ComicTagCache(kv: kv);

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          cache: cache,
          isCurrent: () => active,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tagLoader: (id) async {
            calls.add(id);
            if (id == 1) {
              return <String>['alpha', 'beta'];
            }
            active = false;
            return <String>['alpha'];
          },
        );

        expect(calls, equals(<int>[1, 2]));
        expect(result.cancelled, isTrue);
        expect(result.stopReason, equals(DetailEnrichStopReason.cancelled));
        expect(result.fetchedCount, equals(1));
        expect(result.picks.length, equals(3));
        expect(
          cache.lookup('https://www.wnacg.com', 1),
          equals(<String>['alpha', 'beta']),
        );
      },
    );

    test(
      'non-429 failures keep coarse picks and report explicit status',
      () async {
        final profile = _profile(scores: <String, double>{'alpha': 1.0});
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];
        final kv = _MemoryKv();
        final cache = ComicTagCache(kv: kv);

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          cache: cache,
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tagLoader: (id) async {
            throw site.SiteHttpException(
              'Not Found',
              statusCode: 404,
              uri: Uri.parse('https://www.wnacg.com/photos-index-aid-$id.html'),
            );
          },
        );

        expect(result.stopReason, equals(DetailEnrichStopReason.allFailed));
        expect(result.failedCount, equals(2));
        expect(
          result.picks.map((p) => p.comic.id).toList(),
          equals(<int>[1, 2]),
        );
        expect(result.lastErrorMessage, contains('HTTP 404'));
        expect(result.formatStatusSummary(), contains('未能获取作品标签'));
        expect(result.formatStatusSummary(), isNot(contains('HTTP 404')));
        expect(cache.length, equals(0));
      },
    );

    test(
      'stops immediately on SiteChallengeException and keeps partial results',
      () async {
        final profile = _profile(
          scores: <String, double>{'alpha': 1.0, 'beta': 2.0},
        );
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];
        final calls = <int>[];
        final kv = _MemoryKv();
        final cache = ComicTagCache(kv: kv);

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          cache: cache,
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tagLoader: (id) async {
            calls.add(id);
            if (id == 1) return <String>['alpha', 'beta'];
            if (id == 2) {
              throw site.SiteChallengeException(
                'challenge',
                uri: Uri.parse('https://www.wnacg.com/photos-index-aid-2.html'),
              );
            }
            return <String>['beta'];
          },
        );

        expect(calls, equals(<int>[1, 2]));
        expect(result.stopReason, equals(DetailEnrichStopReason.siteBlocked));
        expect(result.fetchedCount, equals(1));
        expect(result.failedCount, equals(1));
        expect(result.lastErrorMessage, contains('验证'));
        expect(result.formatStatusSummary(), contains('已停止详情补全'));
        expect(result.picks.length, equals(3));
        expect(result.picks.first.comic.id, equals(1));
        expect(
          cache.lookup('https://www.wnacg.com', 1),
          equals(<String>['alpha', 'beta']),
        );
      },
    );

    test(
      'stops immediately on SiteCrossOriginException and keeps partial results',
      () async {
        final profile = _profile(
          scores: <String, double>{'alpha': 1.0, 'beta': 2.0},
        );
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];
        final calls = <int>[];
        final kv = _MemoryKv();
        final cache = ComicTagCache(kv: kv);

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          cache: cache,
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tagLoader: (id) async {
            calls.add(id);
            if (id == 1) return <String>['alpha', 'beta'];
            if (id == 2) {
              throw site.SiteCrossOriginException(
                'cross origin',
                targetUri: Uri.parse('https://other.example/login'),
              );
            }
            return <String>['beta'];
          },
        );

        expect(calls, equals(<int>[1, 2]));
        expect(result.stopReason, equals(DetailEnrichStopReason.siteBlocked));
        expect(result.fetchedCount, equals(1));
        expect(result.failedCount, equals(1));
        expect(result.lastErrorMessage, contains('跨站'));
        expect(result.formatStatusSummary(), contains('已停止详情补全'));
        expect(result.picks.length, equals(3));
        expect(result.picks.first.comic.id, equals(1));
        expect(
          cache.lookup('https://www.wnacg.com', 1),
          equals(<String>['alpha', 'beta']),
        );
      },
    );

    test(
      'reports cache putMetadataBatch failure even when all detail requests succeed',
      () async {
        final profile = _profile(
          scores: <String, double>{'alpha': 1.0, 'beta': 2.0},
        );
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];
        final kv = _MemoryKv()..failWrite = true;
        final cache = ComicTagCache(kv: kv);

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          cache: cache,
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tagLoader: (id) async =>
              id == 2 ? <String>['alpha', 'beta'] : <String>['alpha'],
        );

        expect(result.stopReason, equals(DetailEnrichStopReason.completed));
        expect(result.failedCount, equals(0));
        expect(result.fetchedCount, equals(2));
        expect(result.picks.first.comic.id, equals(2));
        expect(result.cacheErrorMessage, isNotNull);
        expect(result.formatStatusSummary(), contains('缓存写入失败'));
      },
    );

    test(
      'recovers from corrupt cache payload and persists fresh tags',
      () async {
        final profile = _profile(
          scores: <String, double>{'alpha': 1.0, 'beta': 2.0},
        );
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];
        const corrupt = '{"v": 999, "origins": "broken"}';
        final kv = _MemoryKv()..values[labComicTagsCachePropertyKey] = corrupt;
        final cache = ComicTagCache(kv: kv);

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          cache: cache,
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tagLoader: (_) async => <String>['alpha', 'beta'],
        );

        expect(result.cacheCorrupted, isFalse);
        expect(kv.values[labComicTagsCachePropertyKey], isNot(equals(corrupt)));
        expect(kv.writeCount, greaterThan(0));
        expect(result.picks.first.comic.id, equals(1));
      },
    );

    test(
      'empty tags after HTTP error do not overwrite specific error message',
      () async {
        final profile = _profile(scores: <String, double>{'alpha': 1.0});
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tagLoader: (id) async {
            if (id == 1) {
              throw site.SiteHttpException(
                'Not Found',
                statusCode: 404,
                uri: Uri.parse('https://www.wnacg.com/photos-index-aid-1.html'),
              );
            }
            if (id == 2) {
              return const <String>[];
            }
            return <String>['alpha'];
          },
        );

        expect(result.stopReason, equals(DetailEnrichStopReason.completed));
        expect(result.fetchedCount, equals(1));
        expect(result.emptyTagCount, equals(1));
        expect(result.failedCount, equals(1));
        expect(result.lastErrorMessage, contains('HTTP 404'));
        expect(result.formatStatusSummary(), isNot(contains('HTTP 404')));
        expect(result.formatStatusSummary(), isNot(contains('确认无标签')));
        expect(result.formatStatusSummary(), contains('另有 1 本暂未获取到标签，已保留原结果'));
      },
    );

    test(
      'enforces >=300ms spacing for non-UI callers even when shorter delay is passed',
      () async {
        final profile = _profile(scores: <String, double>{'alpha': 1.0});
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];
        final calls = <int>[];
        final stopwatch = Stopwatch()..start();

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          isCurrent: () => true,
          requestDelay: Duration.zero,
          tagLoader: (id) async {
            calls.add(id);
            return <String>['alpha'];
          },
        );
        stopwatch.stop();

        expect(calls, equals(<int>[1, 2]));
        expect(result.stopReason, equals(DetailEnrichStopReason.completed));
        expect(stopwatch.elapsedMilliseconds, greaterThanOrEqualTo(280));
      },
    );

    test(
      'confirmed empty tags are cached while HTTP failures are not mis-cached',
      () async {
        final profile = _profile(scores: <String, double>{'alpha': 1.0});
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];
        final kv = _MemoryKv();
        final cache = ComicTagCache(
          kv: kv,
          emptyTtl: const Duration(hours: 24),
        );
        const t0 = 1700000000000;
        final firstCalls = <int>[];

        final first = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          cache: cache,
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          nowMs: t0,
          tagLoader: (id) async {
            firstCalls.add(id);
            if (id == 1) return const <String>[];
            throw site.SiteHttpException(
              'Server Error',
              statusCode: 500,
              uri: Uri.parse('https://www.wnacg.com/photos-index-aid-2.html'),
            );
          },
        );

        expect(firstCalls, equals(<int>[1, 2]));
        expect(first.emptyTagCount, equals(1));
        expect(first.failedCount, equals(1));
        expect(first.stopReason, equals(DetailEnrichStopReason.completed));
        expect(
          cache.lookup('https://www.wnacg.com', 1, nowMs: t0 + 1000),
          equals(const <String>[]),
        );
        expect(
          cache.lookup('https://www.wnacg.com', 2, nowMs: t0 + 1000),
          isNull,
        );

        // Second run hits cache for confirmed empty work 1 and only retries failed work 2.
        final secondCalls = <int>[];
        final second = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          cache: cache,
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          nowMs: t0 + 2000,
          tagLoader: (id) async {
            secondCalls.add(id);
            return <String>['alpha'];
          },
        );

        expect(secondCalls, equals(<int>[2]));
        expect(second.cacheHits, equals(1));
        expect(second.fetchedCount, equals(1));
        expect(second.failedCount, equals(0));
      },
    );

    test(
      'budget zero returns budgetZero with clear status and zero requests',
      () async {
        final profile = _profile(
          scores: <String, double>{'alpha': 1.0, 'beta': 2.0},
        );
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
        ];
        var calls = 0;

        final noCache = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          isCurrent: () => true,
          maxUncachedRequests: 0,
          tagLoader: (_) async {
            calls++;
            return <String>['alpha'];
          },
        );

        expect(calls, equals(0));
        expect(noCache.stopReason, equals(DetailEnrichStopReason.budgetZero));
        expect(noCache.formatStatusSummary(), contains('未开启标签补充'));
        expect(noCache.formatStatusSummary(), contains('已保留现有结果'));
        expect(
          noCache.picks.map((p) => p.comic.id).toList(),
          equals(<int>[1, 2]),
        );

        final cache = ComicTagCache(kv: _MemoryKv());
        await cache.putMetadataBatch(
          'https://www.wnacg.com',
          <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
            2: (
              tags: <String>['alpha', 'beta'],
              pageCount: null,
              favoriteCount: null,
            ),
          },
          nowMs: 1700000000000,
        );
        final withCache = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.com',
          cache: cache,
          isCurrent: () => true,
          maxUncachedRequests: 0,
          nowMs: 1700000001000,
          tagLoader: (_) async {
            calls++;
            return <String>['alpha'];
          },
        );

        expect(calls, equals(0));
        expect(withCache.stopReason, equals(DetailEnrichStopReason.budgetZero));
        expect(withCache.cacheHits, equals(1));
        expect(withCache.picks.first.comic.id, equals(2));
        expect(withCache.formatStatusSummary(), contains('已使用已有标签重排'));
        expect(withCache.formatStatusSummary(), isNot(contains('命中缓存')));
      },
    );
  });

  group('RecommendDiscoveryScreen Tier 2 integration', () {
    testWidgets(
      'wide enrichment is opt-in, excludes hidden tag, and shows status',
      (tester) async {
        final kv = _MemoryKv();
        final fixedTime = DateTime(2026, 12, 20, 12);
        final controller = TagRecommendController(
          store: RecommendStore(
            kv: kv,
            nowMs: () => fixedTime.millisecondsSinceEpoch,
          ),
          localDataSource: _DummyLocalSource(),
          folderSource: _DummyFolderSource(),
          now: () => fixedTime,
        );
        await controller.setEnabled(true);
        await controller.applyImportedTags(
          orderedTags: const <String>['tagA', 'tagB'],
          excludedTags: const <String>['blocked'],
        );
        await controller.loadView();

        var detailCalls = 0;
        final cache = ComicTagCache(kv: _MemoryKv());
        final stateStore = DiscoveryStateStore(kv: _MemoryKv());

        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              currentSiteOriginForTest: () => 'https://www.wnacg.com',
              stateStoreForTest: stateStore,
              tagCacheForTest: cache,
              tagPageLoaderForTest: (tag, page) async => FetchComicResult(
                comics: tag == 'tagA'
                    ? <ComicSimple>[_comic(101), _comic(102)]
                    : <ComicSimple>[_comic(103)],
                currentPage: page,
                maxPage: 1,
              ),
              comicTagLoaderForTest: (id) async {
                detailCalls++;
                if (id == 101) return <String>['tagA', 'blocked'];
                if (id == 102) return <String>['tagA', 'tagB'];
                return <String>['tagB'];
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();

        // Default coarse search triggers zero detail requests.
        expect(detailCalls, equals(0));
        expect(find.byKey(discoveryItemKey(101)), findsOneWidget);
        expect(find.byKey(wideDiscoveryEnrichButtonKey), findsOneWidget);

        await tester.tap(find.byKey(wideDiscoveryEnrichButtonKey));
        await tester.pumpAndSettle();

        expect(detailCalls, equals(3));
        expect(find.byKey(wideDiscoveryEnrichStatusKey), findsOneWidget);
        expect(find.byKey(discoveryItemKey(101)), findsNothing);
        expect(find.byKey(discoveryItemKey(102)), findsOneWidget);
      },
    );

    testWidgets('wide search and scan stay guarded while enrichment is active', (
      tester,
    ) async {
      final kv = _MemoryKv();
      final fixedTime = DateTime(2026, 12, 20, 12);
      final controller = TagRecommendController(
        store: RecommendStore(
          kv: kv,
          nowMs: () => fixedTime.millisecondsSinceEpoch,
        ),
        localDataSource: _DummyLocalSource(),
        folderSource: _DummyFolderSource(),
        now: () => fixedTime,
      );
      await controller.setEnabled(true);
      await controller.applyImportedTags(
        orderedTags: const <String>['tagA'],
        excludedTags: const <String>[],
      );
      await controller.loadView();

      var pageCalls = 0;
      final enrichCompleter = Completer<List<String>>();

      await tester.pumpWidget(
        MaterialApp(
          home: RecommendDiscoveryScreen(
            controller: controller,
            currentSiteOriginForTest: () => 'https://www.wnacg.com',
            stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
            tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
            manualEnrichBudgetForTest: defaultDetailEnrichBudget,
            tagPageLoaderForTest: (tag, page) async {
              pageCalls++;
              return FetchComicResult(
                comics: <ComicSimple>[_comic(201)],
                currentPage: page,
                maxPage: 5,
              );
            },
            comicTagLoaderForTest: (_) => enrichCompleter.future,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(discoveryModeWideChipKey));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
      await tester.pumpAndSettle();
      final callsBeforeEnrich = pageCalls;
      expect(callsBeforeEnrich, greaterThan(0));

      await tester.tap(find.byKey(wideDiscoveryMoreActionsButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(wideDiscoveryEnrichButtonKey));
      await tester.pump();
      await tester.pump();

      // While enriching, stop button appears and search/scan controls cannot fire.
      expect(find.byKey(wideDiscoveryStopEnrichButtonKey), findsOneWidget);
      final nextBtn = tester.widget<FilledButton>(
        find.byKey(wideDiscoveryNextButtonKey),
      );
      expect(nextBtn.onPressed, isNull);
      final moreBtn = tester.widget<PopupMenuButton<dynamic>>(
        find.byKey(wideDiscoveryMoreActionsButtonKey),
      );
      expect(moreBtn.enabled, isFalse);
      expect(pageCalls, equals(callsBeforeEnrich));

      enrichCompleter.complete(const <String>['tagA']);
      await tester.pumpAndSettle();
      expect(pageCalls, equals(callsBeforeEnrich));
      expect(find.byKey(wideDiscoveryEnrichStatusKey), findsOneWidget);
    });

    testWidgets(
      'appending next batch marks enrich status stale until reranked again',
      (tester) async {
        final kv = _MemoryKv();
        final fixedTime = DateTime(2026, 12, 20, 12);
        final controller = TagRecommendController(
          store: RecommendStore(
            kv: kv,
            nowMs: () => fixedTime.millisecondsSinceEpoch,
          ),
          localDataSource: _DummyLocalSource(),
          folderSource: _DummyFolderSource(),
          now: () => fixedTime,
        );
        await controller.setEnabled(true);
        await controller.applyImportedTags(
          orderedTags: const <String>['tagA'],
          excludedTags: const <String>[],
        );
        await controller.loadView();

        final detailCalls = <int>[];
        await tester.pumpWidget(
          MaterialApp(
            home: RecommendDiscoveryScreen(
              controller: controller,
              currentSiteOriginForTest: () => 'https://www.wnacg.com',
              stateStoreForTest: DiscoveryStateStore(kv: _MemoryKv()),
              tagCacheForTest: ComicTagCache(kv: _MemoryKv()),
              manualEnrichBudgetForTest: defaultDetailEnrichBudget,
              tagPageLoaderForTest: (tag, page) async => FetchComicResult(
                comics: page == 1
                    ? <ComicSimple>[
                        for (var i = 0; i < 18; i++) _comic(301 + i),
                      ]
                    : <ComicSimple>[_comic(401)],
                currentPage: page,
                maxPage: 2,
              ),
              comicTagLoaderForTest: (id) async {
                detailCalls.add(id);
                return <String>['tagA'];
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(discoveryModeWideChipKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoverySearchButtonKey));
        await tester.pumpAndSettle();

        // First precise rerank covers the first 10 works (default budget).
        await tester.tap(find.byKey(wideDiscoveryMoreActionsButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(wideDiscoveryEnrichButtonKey));
        await tester.pumpAndSettle();
        expect(detailCalls.length, equals(defaultDetailEnrichBudget));
        expect(find.textContaining('尚未精准重排'), findsNothing);

        // Appending next batch adds work 401 and marks banner stale.
        await tester.tap(find.byKey(wideDiscoveryNextButtonKey));
        await tester.pumpAndSettle();
        expect(find.textContaining('已追加 1 本新作品（尚未精准重排）'), findsOneWidget);

        // Re-running precise rerank hits cache for previous 10, fetches remaining 9, clears stale notice.
        final previousDetailCount = detailCalls.length;
        await tester.tap(find.byKey(wideDiscoveryEnrichButtonKey));
        await tester.pumpAndSettle();
        expect(detailCalls.length, equals(previousDetailCount + 9));
        expect(detailCalls, contains(401));
        expect(find.textContaining('尚未精准重排'), findsNothing);
      },
    );
  });
}
