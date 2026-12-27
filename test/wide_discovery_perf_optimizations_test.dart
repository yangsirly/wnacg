import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/convert.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/recommend/discover_exclusion_bridge.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/recommend_helpers.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';
import 'package:wnacg/lab/recommend/wide_feed_gate.dart';

class _CountingZhConverter implements ZhConverter {
  final ZhConverter _inner;
  final Map<String, int> callsByInput = <String, int>{};
  int totalCalls = 0;

  _CountingZhConverter(this._inner);

  @override
  int get cacheLimit => _inner.cacheLimit;

  @override
  int get cacheLength => _inner.cacheLength;

  @override
  void clearCache() => _inner.clearCache();

  @override
  String convert(String input) {
    totalCalls++;
    callsByInput.update(input, (count) => count + 1, ifAbsent: () => 1);
    return _inner.convert(input);
  }
}

ComicSimple _comic(
  int id, {
  String? title,
  int pageCount = 24,
  DateTime? listedDate,
}) => ComicSimple(
  id: id,
  cover: 'https://example.invalid/c/$id.jpg',
  title: title ?? 'Work $id',
  favouriteId: 0,
  pageCount: pageCount,
  listedDate: listedDate,
);

TagPreferenceProfile _profile({
  required Map<String, double> scores,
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
    referenceTime: DateTime.utc(2026, 12, 25),
  );
}

/// Reference baseline implementation of `_hasOlderStratumCandidate` that ranks,
/// gates, and OpenCC-matches every unseen pool entry without short-circuiting.
bool _referenceHasOlderStratumCandidate({
  required TagPreferenceProfile profile,
  required List<({ComicSimple comic, Set<String> tags})> unseenPool,
  required List<DiscoveryPick> displayedPicks,
  required List<WatchedArtist> watchedArtists,
  required Set<int> excludedIds,
  required Set<int> hardExcludedIds,
  Map<String, int>? observedTagMaxPages,
  BridgedDiscoverExclusions discoverExclusions =
      BridgedDiscoverExclusions.empty,
  DiscoverDetailMetadata? Function(int workId)? discoverMetadataLookup,
  int minDays = 90,
  int minCount = 2,
}) {
  if (unseenPool.isEmpty) {
    return false;
  }
  final requiredCount = minCount <= 0 ? 1 : minCount;
  final entryById = <int, ({ComicSimple comic, Set<String> tags})>{};
  final candidates = <TagWorkCandidate>[];
  for (final entry in unseenPool) {
    entryById[entry.comic.id] = entry;
    candidates.add(
      TagWorkCandidate(
        workId: entry.comic.id,
        tags: entry.tags.toList(growable: false),
      ),
    );
  }
  final ranking = const TagRecommendationEngine().rankCandidates(
    profile: profile,
    candidates: candidates,
    tagMaxPages: (observedTagMaxPages == null || observedTagMaxPages.isEmpty)
        ? null
        : observedTagMaxPages,
    applyTagRarity: true,
  );
  var newest = DateTime.now().toUtc();
  for (final pick in displayedPicks) {
    final d = pick.comic.listedDate?.toUtc();
    if (d != null && d.isAfter(newest)) {
      newest = d;
    }
  }
  final preparedCreatorMatcher = watchedArtists.isEmpty
      ? null
      : PreparedCreatorWatchMatcher(
          watchedArtists,
          zhConverter: discoverMatcherProvider.currentConverter,
        );
  final qualified =
      <({double score, double rankingScore, int tagCount, DateTime? date})>[];
  for (final ranked in ranking.items) {
    final entry = entryById[ranked.workId];
    if (entry == null) {
      continue;
    }
    final d = entry.comic.listedDate?.toUtc();
    if (d != null && d.isAfter(newest)) {
      newest = d;
    }
    if (!passesStrictWideFeedGate(
      workId: entry.comic.id,
      score: ranked.score,
      tags: entry.tags,
      profile: profile,
      excludedIds: excludedIds,
      hardExcludedIds: hardExcludedIds,
      pageCount: entry.comic.pageCount,
      title: entry.comic.title.trim(),
      discoverExclusions: discoverExclusions,
      discoverMetadata: discoverMetadataLookup?.call(entry.comic.id),
    )) {
      continue;
    }
    final tagCount = ranked.positiveMatchCount > 0
        ? ranked.positiveMatchCount
        : 1;
    final creatorBoost = preparedCreatorMatcher == null || ranked.score <= 0.0
        ? 0.0
        : preparedCreatorMatcher.scoreBoost(entry.comic.title.trim()).boost;
    final rankingScore = creatorBoost > 0.0
        ? quantizeRecommendScore(ranked.score + creatorBoost)
        : ranked.score;
    qualified.add((
      score: ranked.score,
      rankingScore: rankingScore,
      tagCount: tagCount,
      date: d,
    ));
  }
  final olderRelevanceFloor = computeOlderStratumRelevanceFloor(
    qualified.map((item) => (score: item.score, tagCount: item.tagCount)),
  );
  var unseenOlderCount = 0;
  for (final item in qualified) {
    final d = item.date;
    if (d == null || newest.difference(d).inDays < minDays) {
      continue;
    }
    if (!meetsOlderStratumRelevanceFloor(
      score: item.rankingScore,
      relevanceFloor: olderRelevanceFloor,
    )) {
      continue;
    }
    unseenOlderCount++;
    if (unseenOlderCount >= requiredCount) {
      return true;
    }
  }
  return false;
}

void main() {
  final now = DateTime.utc(2026, 12, 25);

  tearDown(() {
    discoverMatcherProvider.resetForTest();
  });

  group('Stage-2 enrichment rerank hoisting and coalescing', () {
    test(
      '150 coarsePicks with 40 watchedArtists and real OpenCC t2s builds matcher once and keeps OpenCC calls <= 730',
      () async {
        final phrasesText = File(t2sPhrasesAsset).readAsStringSync();
        final charactersText = File(t2sCharactersAsset).readAsStringSync();
        final realConverter = ZhConverter.fromDictionaries(
          phrasesText: phrasesText,
          charactersText: charactersText,
        );
        final counting = _CountingZhConverter(realConverter);
        discoverMatcherProvider.resetForTest(converter: counting);

        final profile = _profile(
          scores: const <String, double>{
            'tagA': 1.2,
            'tagB': 1.0,
            'tagC': 0.8,
            'tagD': 0.6,
          },
        );
        final watchedArtists = <WatchedArtist>[
          for (var i = 0; i < 40; i++)
            WatchedArtist(name: '畫師$i', aliases: <String>['別名$i']),
        ];
        final tags = const <String>['tagA', 'tagB', 'tagC', 'tagD'];
        final coarsePicks = <DiscoveryPick>[
          for (var i = 0; i < 150; i++)
            DiscoveryPick(
              comic: _comic(
                1000 + i,
                title: '[社團$i (${i < 10 ? '畫師$i' : '未知作者$i'})] 作品標題$i',
                listedDate: now.subtract(Duration(days: i % 3 == 0 ? 200 : 10)),
              ),
              matchedTags: <String>[tags[i % tags.length]],
              score: 1.0,
            ),
        ];

        final progressEvents = <DetailEnrichProgress>[];
        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          siteOrigin: 'https://example.invalid',
          tagLoader: (id) async => <String>[
            tags[id % tags.length],
            tags[(id + 1) % tags.length],
          ],
          isCurrent: () => true,
          enrichAllCandidates: true,
          maxUncachedRequests: 150,
          maxBudget: 150,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          rerankBatchSize: 4,
          watchedArtists: watchedArtists,
          nowMs: now.millisecondsSinceEpoch,
          onProgress: progressEvents.add,
        );

        expect(result.fetchedCount, 150);
        expect(result.stopReason, DetailEnrichStopReason.completed);
        expect(result.phase, DetailEnrichPhase.finished);
        // 40 watched artists * 2 terms folded once + 150 titles scored once:
        // stays well below the 730 OpenCC call ceiling (vs ~28,470 unhoisted).
        expect(counting.totalCalls, lessThanOrEqualTo(730));
        // Every artist alias was folded strictly once (proves matcher was built
        // at most once across all ~38 rerank batches).
        for (var i = 0; i < 40; i++) {
          expect(
            counting.callsByInput['別名$i'],
            1,
            reason: 'Watched artist alias 別名$i should be folded exactly once',
          );
        }
        // Unmatched titles were parsed/converted once per candidate, not once
        // per rerank batch.
        for (var i = 10; i < 150; i++) {
          expect(
            counting.callsByInput['未知作者$i'],
            1,
            reason: 'Candidate ${1000 + i} title should be scored exactly once',
          );
        }
      },
    );

    test(
      'excluded-tag hit removes work immediately via isProgressOnly snapshot without forcing out-of-band full rerank',
      () async {
        final counting = _CountingZhConverter(
          ZhConverter.fromDictionaries(
            phrasesText: '畫師\t画师\n',
            charactersText: '畫\t画\n師\t师\n',
          ),
        );
        discoverMatcherProvider.resetForTest(converter: counting);

        final profile = _profile(
          scores: const <String, double>{'alpha': 1.0, 'beta': 0.8},
          excludedTags: const <String>{'banned'},
        );
        final coarsePicks = <DiscoveryPick>[
          for (var i = 1; i <= 6; i++)
            DiscoveryPick(
              comic: _comic(
                i,
                title: '[社團$i (畫師$i)] 標題$i',
                listedDate: now.subtract(const Duration(days: 5)),
              ),
              matchedTags: const <String>['alpha'],
              score: 1.0,
            ),
        ];

        final snapshots = <DetailEnrichProgress>[];
        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          siteOrigin: 'https://example.invalid',
          tagLoader: (id) async {
            if (id == 2 || id == 3) {
              return const <String>['alpha', 'banned'];
            }
            return const <String>['alpha', 'beta'];
          },
          isCurrent: () => true,
          enrichAllCandidates: true,
          maxUncachedRequests: 6,
          maxBudget: 6,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          rerankBatchSize: 4,
          stratifyOlderCandidates: false,
          watchedArtists: <WatchedArtist>[WatchedArtist(name: '畫師1')],
          nowMs: now.millisecondsSinceEpoch,
          onProgress: snapshots.add,
        );

        expect(snapshots.length, 6);
        // Item 1: initial rerank (lastReranked == null).
        expect(snapshots[0].isProgressOnly, isFalse);
        // Item 2 (excluded tag hit): progress-only snapshot removes work 2 immediately!
        expect(snapshots[1].isProgressOnly, isTrue);
        expect(snapshots[1].picks.any((p) => p.comic.id == 2), isFalse);
        expect(snapshots[1].excludedIds, contains(2));
        // Item 3 (second excluded tag hit): still progress-only, removes work 3 immediately!
        expect(snapshots[2].isProgressOnly, isTrue);
        expect(snapshots[2].picks.any((p) => p.comic.id == 2), isFalse);
        expect(snapshots[2].picks.any((p) => p.comic.id == 3), isFalse);
        expect(snapshots[2].excludedIds, containsAll(<int>[2, 3]));
        // Item 4: still progress-only (itemsSinceLastRerank == 3 < 4).
        expect(snapshots[3].isProgressOnly, isTrue);
        // Item 5: batch boundary (itemsSinceLastRerank == 4) -> full rerank.
        expect(snapshots[4].isProgressOnly, isFalse);
        expect(snapshots[4].excludedIds, containsAll(<int>[2, 3]));
        // Item 6: progress-only (itemsSinceLastRerank == 1 < 4).
        expect(snapshots[5].isProgressOnly, isTrue);

        // Final snapshot has exact exclusions and remaining picks.
        expect(result.isProgressOnly, isFalse);
        expect(result.phase, DetailEnrichPhase.finished);
        expect(result.excludedIds, equals(<int>{2, 3}));
        expect(result.picks.map((p) => p.comic.id).toSet(), <int>{1, 4, 5, 6});
      },
    );

    test(
      'reuses lastReranked at loop exit when itemsSinceLastRerank == 0 and preserves final stopReason/phase/status',
      () async {
        final profile = _profile(
          scores: const <String, double>{'alpha': 1.0, 'beta': 0.9},
        );
        final coarsePicks = <DiscoveryPick>[
          for (var i = 1; i <= 5; i++)
            DiscoveryPick(
              comic: _comic(
                i,
                listedDate: now.subtract(const Duration(days: 5)),
              ),
              matchedTags: const <String>['alpha'],
              score: 1.0,
            ),
        ];

        // 5 items with rerankBatchSize=4: item 1 reranks, items 2..4 are
        // progress-only, item 5 reranks -> itemsSinceLastRerank == 0 at exit.
        var metadataLookups = 0;
        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          siteOrigin: 'https://example.invalid',
          tagLoader: (id) async => const <String>['alpha', 'beta'],
          isCurrent: () => true,
          enrichAllCandidates: true,
          maxUncachedRequests: 5,
          maxBudget: 5,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          rerankBatchSize: 4,
          stratifyOlderCandidates: false,
          discoverMetadataLookup: (workId) {
            metadataLookups++;
            return null;
          },
          nowMs: now.millisecondsSinceEpoch,
        );

        expect(result.stopReason, DetailEnrichStopReason.completed);
        expect(result.phase, DetailEnrichPhase.finished);
        expect(result.isProgressOnly, isFalse);
        // Exactly 2 full reranks (item 1 and item 5), NOT 3 (no duplicate final rerank).
        expect(metadataLookups, 2 * coarsePicks.length);

        // Now verify rate-limited break right after a batch boundary still
        // preserves rateLimited/failedCount/fetchAttempted/stopReason.
        var rateLimitLookups = 0;
        final rateLimitedResult = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          siteOrigin: 'https://example.invalid',
          tagLoader: (id) async {
            if (id == 2) {
              throw site.SiteHttpException(
                'HTTP 429',
                uri: Uri.parse(
                  'https://example.invalid/photos-index-aid-2.html',
                ),
                statusCode: 429,
                retryAfter: const Duration(seconds: 3),
              );
            }
            return const <String>['alpha', 'beta'];
          },
          isCurrent: () => true,
          enrichAllCandidates: true,
          maxUncachedRequests: 5,
          maxBudget: 5,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          rerankBatchSize: 4,
          stratifyOlderCandidates: false,
          discoverMetadataLookup: (workId) {
            rateLimitLookups++;
            return null;
          },
          nowMs: now.millisecondsSinceEpoch,
        );

        // Item 1 triggered initial rerank (itemsSinceLastRerank == 0), then
        // item 2 hit HTTP 429 and broke out of the loop before mutating tags.
        expect(
          rateLimitedResult.stopReason,
          DetailEnrichStopReason.rateLimited,
        );
        expect(rateLimitedResult.rateLimited, isTrue);
        expect(rateLimitedResult.phase, DetailEnrichPhase.finished);
        expect(rateLimitedResult.fetchedCount, 1);
        expect(rateLimitedResult.failedCount, 1);
        expect(rateLimitedResult.fetchAttempted, 2);
        expect(rateLimitedResult.retryAfterApplied, const Duration(seconds: 3));
        // Only 1 full rerank (item 1); loop exit reused lastReranked.
        expect(rateLimitLookups, coarsePicks.length);
      },
    );

    test(
      'rerankOnEachItem forces full rerank on every item and produces bit-for-bit identical final results to batched mode across normal, excluded-tag, rate-limited, and cancelled runs',
      () async {
        final profile = _profile(
          scores: const <String, double>{
            'alpha': 1.2,
            'beta': 0.9,
            'gamma': 0.4,
            'bad': -1.0,
          },
          excludedTags: const <String>{'banned'},
        );
        final watchedArtists = <WatchedArtist>[
          WatchedArtist(name: 'CreatorX'),
          WatchedArtist(name: 'CreatorY'),
        ];
        final priorPicks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(9001, listedDate: now),
            matchedTags: const <String>['alpha'],
            score: 1.2,
          ),
        ];
        final coarsePicks = <DiscoveryPick>[
          for (var i = 1; i <= 12; i++)
            DiscoveryPick(
              comic: _comic(
                i,
                title: i % 4 == 0 ? '[Circle (CreatorX)] Title $i' : 'Title $i',
                listedDate: now.subtract(Duration(days: i % 3 == 0 ? 180 : 12)),
              ),
              matchedTags: <String>[i.isEven ? 'alpha' : 'beta'],
              score: i.isEven ? 1.2 : 0.9,
            ),
        ];

        Future<List<String>> loaderFor(int id, {int? fail429At}) async {
          if (fail429At != null && id == fail429At) {
            throw site.SiteHttpException(
              'HTTP 429',
              uri: Uri.parse(
                'https://example.invalid/photos-index-aid-$id.html',
              ),
              statusCode: 429,
            );
          }
          if (id == 3 || id == 7) {
            return const <String>['alpha', 'banned'];
          }
          if (id == 5) {
            return const <String>['bad'];
          }
          if (id % 2 == 0) {
            return const <String>['alpha', 'beta'];
          }
          return const <String>['beta', 'gamma'];
        }

        void expectExactParity(
          DetailEnrichProgress batched,
          DetailEnrichProgress perItem,
        ) {
          expect(batched.stopReason, perItem.stopReason);
          expect(batched.phase, perItem.phase);
          expect(batched.excludedIds, equals(perItem.excludedIds));
          expect(
            batched.filteredLowScoreIds,
            equals(perItem.filteredLowScoreIds),
          );
          expect(
            batched.picks.map((p) => p.comic.id).toList(),
            equals(perItem.picks.map((p) => p.comic.id).toList()),
          );
          expect(
            batched.picks.map((p) => p.score).toList(),
            equals(perItem.picks.map((p) => p.score).toList()),
          );
          expect(
            batched.picks.map((p) => p.matchedCreators).toList(),
            equals(perItem.picks.map((p) => p.matchedCreators).toList()),
          );
        }

        // 1. Normal + excluded-tag run
        final perItemSnaps = <DetailEnrichProgress>[];
        final perItemNormal = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          priorPicks: priorPicks,
          watchedArtists: watchedArtists,
          siteOrigin: 'https://example.invalid',
          tagLoader: (id) => loaderFor(id),
          isCurrent: () => true,
          enrichAllCandidates: true,
          maxUncachedRequests: 12,
          maxBudget: 12,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          rerankOnEachItem: true,
          nowMs: now.millisecondsSinceEpoch,
          onProgress: perItemSnaps.add,
        );
        expect(perItemSnaps.every((s) => !s.isProgressOnly), isTrue);

        final batchedNormal = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          priorPicks: priorPicks,
          watchedArtists: watchedArtists,
          siteOrigin: 'https://example.invalid',
          tagLoader: (id) => loaderFor(id),
          isCurrent: () => true,
          enrichAllCandidates: true,
          maxUncachedRequests: 12,
          maxBudget: 12,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          rerankBatchSize: 4,
          nowMs: now.millisecondsSinceEpoch,
        );
        expectExactParity(batchedNormal, perItemNormal);

        // 2. Rate-limited run
        final perItem429 = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          priorPicks: priorPicks,
          watchedArtists: watchedArtists,
          siteOrigin: 'https://example.invalid',
          tagLoader: (id) => loaderFor(id, fail429At: 6),
          isCurrent: () => true,
          enrichAllCandidates: true,
          maxUncachedRequests: 12,
          maxBudget: 12,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          rerankOnEachItem: true,
          nowMs: now.millisecondsSinceEpoch,
        );
        final batched429 = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          priorPicks: priorPicks,
          watchedArtists: watchedArtists,
          siteOrigin: 'https://example.invalid',
          tagLoader: (id) => loaderFor(id, fail429At: 6),
          isCurrent: () => true,
          enrichAllCandidates: true,
          maxUncachedRequests: 12,
          maxBudget: 12,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          rerankBatchSize: 4,
          nowMs: now.millisecondsSinceEpoch,
        );
        expectExactParity(batched429, perItem429);

        // 3. Cancelled run (after 5 items)
        var callsA = 0;
        final perItemCancel = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          priorPicks: priorPicks,
          watchedArtists: watchedArtists,
          siteOrigin: 'https://example.invalid',
          tagLoader: (id) {
            callsA++;
            return loaderFor(id);
          },
          isCurrent: () => callsA < 5,
          enrichAllCandidates: true,
          maxUncachedRequests: 12,
          maxBudget: 12,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          rerankOnEachItem: true,
          nowMs: now.millisecondsSinceEpoch,
        );
        var callsB = 0;
        final batchedCancel = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          priorPicks: priorPicks,
          watchedArtists: watchedArtists,
          siteOrigin: 'https://example.invalid',
          tagLoader: (id) {
            callsB++;
            return loaderFor(id);
          },
          isCurrent: () => callsB < 5,
          enrichAllCandidates: true,
          maxUncachedRequests: 12,
          maxBudget: 12,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          rerankBatchSize: 4,
          nowMs: now.millisecondsSinceEpoch,
        );
        expectExactParity(batchedCancel, perItemCancel);
      },
    );
  });

  group('Stage-1 older-stratum date pre-check and lazy gating', () {
    test(
      'skips discoverMetadataLookup and OpenCC creator matching completely on 360-item pool when older-dated items are absent',
      () async {
        final counting = _CountingZhConverter(
          ZhConverter.fromDictionaries(
            phrasesText: '畫師\t画师\n',
            charactersText: '畫\t画\n師\t师\n',
          ),
        );
        discoverMatcherProvider.resetForTest(converter: counting);

        final profile = _profile(
          scores: const <String, double>{
            'tag0': 1.2,
            'tag1': 1.1,
            'tag2': 1.0,
            'tag3': 0.9,
          },
        );
        final watchedArtists = <WatchedArtist>[
          for (var i = 0; i < 40; i++)
            WatchedArtist(name: '畫師$i', aliases: <String>['別名$i']),
        ];

        var metadataLookups = 0;
        final session = WideDiscoverySession(
          profile: profile,
          seed: 7,
          watchedArtists: watchedArtists,
          discoverMetadataLookup: (workId) {
            metadataLookups++;
            return null;
          },
        );

        // Fill pool to 360 fresh items (listed within last 10 days), maxPage=12.
        await session.load(
          (tag, page) async {
            final tagIdx = session.tags.indexOf(tag);
            return FetchComicResult(
              comics: <ComicSimple>[
                for (var i = 0; i < 120; i++)
                  _comic(
                    10000 + tagIdx * 1000 + page * 200 + i,
                    title: '[社團$i (畫師${i % 40})] 標題$i',
                    listedDate: now.subtract(Duration(days: (i % 10) + 1)),
                  ),
              ],
              currentPage: page,
              maxPage: 12,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: false,
        );

        // Reset counters after initial _reveal so we isolate _hasOlderStratumCandidate.
        metadataLookups = 0;
        counting.totalCalls = 0;
        counting.callsByInput.clear();

        final hasOlder = session.hasOlderStratumCandidateForTest();
        expect(hasOlder, isFalse);
        expect(metadataLookups, 0);
        expect(counting.totalCalls, 0);
      },
    );

    test(
      'lazily gates only floor anchor and older-dated entries, skips scoreBoost when base score meets floor, and caches/invalidates matcher by currentConverter',
      () async {
        final baseDict = ZhConverter.fromDictionaries(
          phrasesText: '畫師\t画师\n',
          charactersText: '畫\t画\n師\t师\n',
        );
        final counting1 = _CountingZhConverter(baseDict);
        discoverMatcherProvider.resetForTest(converter: counting1);

        final profile = _profile(
          scores: const <String, double>{
            'strong': 2.0,
            'mid': 1.2,
            'weak': 0.7,
          },
        );
        final watchedArtists = <WatchedArtist>[
          for (var i = 0; i < 20; i++)
            WatchedArtist(name: '畫師$i', aliases: <String>['別名$i']),
        ];

        final lookedUpIds = <int>{};
        final session = WideDiscoverySession(
          profile: profile,
          seed: 1,
          watchedArtists: watchedArtists,
          discoverMetadataLookup: (workId) {
            lookedUpIds.add(workId);
            return null;
          },
        );

        // Load 300 items across 3 tags:
        // - 'strong' (score 2.0 -> floor = 1.0): all fresh
        // - 'mid' (score 1.2 >= 1.0): 1 older item (id 50001) already >= floor
        // - 'weak' (score 0.7 < 1.0): 1 older item (id 60001) matching 畫師0 (+0.35 -> 1.05 >= 1.0)
        await session.load(
          (tag, page) async {
            if (tag == 'strong') {
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 0; i < 100; i++)
                    _comic(
                      40000 + i,
                      title: '[社團$i (畫師${i % 20})] FreshStrong $i',
                      listedDate: now.subtract(const Duration(days: 2)),
                    ),
                ],
                currentPage: page,
                maxPage: 12,
              );
            }
            if (tag == 'mid') {
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 0; i < 99; i++)
                    _comic(
                      50100 + i,
                      title: 'FreshMid $i',
                      listedDate: now.subtract(const Duration(days: 3)),
                    ),
                  _comic(
                    50001,
                    title: '[社團OldMid (未知作者Mid)] OlderMid',
                    listedDate: now.subtract(const Duration(days: 150)),
                  ),
                ],
                currentPage: page,
                maxPage: 12,
              );
            }
            return FetchComicResult(
              comics: <ComicSimple>[
                for (var i = 0; i < 10; i++)
                  _comic(
                    60100 + i,
                    title: '[社團FreshWeak$i (畫師1)] FreshWeakBoosted $i',
                    listedDate: now.subtract(const Duration(days: 4)),
                  ),
                for (var i = 10; i < 99; i++)
                  _comic(
                    60100 + i,
                    title: 'FreshWeak $i',
                    listedDate: now.subtract(const Duration(days: 4)),
                  ),
                _comic(
                  60001,
                  title: '[社團OldWeak (畫師0)] OlderWeakBoosted',
                  listedDate: now.subtract(const Duration(days: 180)),
                ),
              ],
              currentPage: page,
              maxPage: 12,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: false,
        );

        lookedUpIds.clear();
        counting1.totalCalls = 0;
        counting1.callsByInput.clear();

        // First call:
        // - Floor anchor is one 'strong' item -> 1 lookup
        // - Older items are 50001 (mid, 1.2 >= 1.0 -> NO scoreBoost!) and
        //   60001 (weak, 0.7 < 1.0 -> invokes scoreBoost, boosted to 1.05 >= 1.0)
        expect(session.hasOlderStratumCandidateForTest(), isTrue);
        expect(lookedUpIds.length, lessThanOrEqualTo(3));
        expect(lookedUpIds, containsAll(<int>[50001, 60001]));
        // 50001 was NOT sent through OpenCC creator matching!
        expect(counting1.callsByInput.containsKey('未知作者Mid'), isFalse);
        // Matcher prepared 20 artists (alias 別名0..19 folded once).
        expect(counting1.callsByInput['別名0'], 1);

        // Second call with the SAME converter reuses the cached matcher
        // (aliases are NOT refolded).
        final aliasCallsBeforeSecond = counting1.callsByInput['別名0'] ?? 0;
        expect(session.hasOlderStratumCandidateForTest(), isTrue);
        expect(counting1.callsByInput['別名0'], aliasCallsBeforeSecond);

        // Swapping discoverMatcherProvider.currentConverter invalidates cache.
        final counting2 = _CountingZhConverter(baseDict);
        discoverMatcherProvider.resetForTest(converter: counting2);
        expect(session.hasOlderStratumCandidateForTest(), isTrue);
        expect(counting2.callsByInput['別名0'], 1);
      },
    );

    test(
      'matches reference _hasOlderStratumCandidate across 40 randomized pools with older items, watched artists, exclusions, and short pages',
      () async {
        final converter = ZhConverter.fromDictionaries(
          phrasesText: '畫師\t画师\n',
          charactersText: '畫\t画\n師\t师\n',
        );
        discoverMatcherProvider.resetForTest(converter: converter);

        final rng = math.Random(20261225);
        final tagNames = const <String>['t0', 't1', 't2', 't3', 't4'];

        for (var trial = 0; trial < 40; trial++) {
          final scores = <String, double>{
            for (final t in tagNames) t: 0.4 + rng.nextInt(16) * 0.1,
          };
          final profile = _profile(scores: scores);
          final useArtists = rng.nextBool();
          final watchedArtists = useArtists
              ? <WatchedArtist>[
                  WatchedArtist(name: '畫師Alpha'),
                  WatchedArtist(name: 'ArtistBeta'),
                ]
              : const <WatchedArtist>[];

          final session = WideDiscoverySession(
            profile: profile,
            seed: trial + 1,
            watchedArtists: watchedArtists,
          );
          final fetchedTags = session.tags.take(3).toList(growable: false);

          // Build a deterministic synthetic pool of 60 unseen comics across the
          // 3 tags that session.load will fetch.
          final comicsByTag = <String, List<ComicSimple>>{};
          final tagsById = <int, Set<String>>{};
          final comicById = <int, ComicSimple>{};
          final excludedIds = <int>{};
          final hardExcludedIds = <int>{};

          for (var i = 0; i < 60; i++) {
            final id = 20000 + trial * 100 + i;
            final isOlder = rng.nextDouble() < (trial % 4 == 0 ? 0.03 : 0.20);
            final ageDays = isOlder ? 90 + rng.nextInt(300) : rng.nextInt(80);
            final isShort = rng.nextDouble() < 0.25;
            final hasArtist = rng.nextDouble() < 0.30;
            final comic = _comic(
              id,
              title: hasArtist
                  ? '[Circle (畫師Alpha)] Trial $trial Work $i'
                  : 'Trial $trial Work $i',
              pageCount: isShort ? 2 : 24,
              listedDate: rng.nextDouble() < 0.1
                  ? null
                  : now.subtract(Duration(days: ageDays)),
            );
            comicById[id] = comic;
            if (rng.nextDouble() < 0.12) {
              excludedIds.add(id);
            }
            if (rng.nextDouble() < 0.08) {
              hardExcludedIds.add(id);
            }
            final assignedTagCount = 1 + rng.nextInt(2);
            for (var k = 0; k < assignedTagCount; k++) {
              final tag = fetchedTags[rng.nextInt(fetchedTags.length)];
              comicsByTag.putIfAbsent(tag, () => <ComicSimple>[]).add(comic);
              tagsById.putIfAbsent(id, () => <String>{}).add(tag);
            }
          }

          await session.load(
            (tag, page) async => FetchComicResult(
              comics: comicsByTag[tag] ?? const <ComicSimple>[],
              currentPage: page,
              maxPage: 10,
            ),
            excludedIds: excludedIds,
            hardExcludedIds: hardExcludedIds,
            isCurrent: () => true,
            ensureOlderStratum: false,
          );

          final displayedIds = session.picks.map((p) => p.comic.id).toSet();
          final unseenPool = <({ComicSimple comic, Set<String> tags})>[
            for (final entry in comicById.entries)
              if (!displayedIds.contains(entry.key) &&
                  !excludedIds.contains(entry.key) &&
                  !hardExcludedIds.contains(entry.key) &&
                  tagsById.containsKey(entry.key))
                (comic: entry.value, tags: tagsById[entry.key]!),
          ];

          final actual = session.hasOlderStratumCandidateForTest(
            excludedIds: excludedIds,
          );
          final expected = _referenceHasOlderStratumCandidate(
            profile: profile,
            unseenPool: unseenPool,
            displayedPicks: session.picks,
            watchedArtists: watchedArtists,
            excludedIds: excludedIds,
            hardExcludedIds: hardExcludedIds,
            observedTagMaxPages: session.observedTagMaxPages,
          );
          expect(
            actual,
            expected,
            reason: 'Mismatch on randomized trial $trial',
          );
        }
      },
    );

    test(
      'load() and runBudgetedScan() trigger older-stratum fetches when absent and skip them when boosted older items satisfy floor',
      () async {
        final profile = _profile(
          scores: const <String, double>{
            'strong': 2.0,
            'weak': 0.7,
            'extra': 0.6,
          },
        );
        final watchedArtists = <WatchedArtist>[
          WatchedArtist(name: 'BoostArtist'),
        ];

        // Case 1: 2 older items on 'weak' (0.7) boosted by BoostArtist (+0.35 -> 1.05 >= 1.0 floor).
        // Older-stratum probe should NOT fire!
        final sessionPresent = WideDiscoverySession(
          profile: profile,
          seed: 5,
          watchedArtists: watchedArtists,
        );
        final callsPresent = <({String tag, int page})>[];
        await sessionPresent.load(
          (tag, page) async {
            callsPresent.add((tag: tag, page: page));
            if (tag == 'strong') {
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 0; i < 15; i++)
                    _comic(
                      70000 + i,
                      listedDate: now.subtract(const Duration(days: 2)),
                    ),
                ],
                currentPage: page,
                maxPage: 12,
              );
            }
            if (tag == 'weak') {
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 0; i < 10; i++)
                    _comic(
                      71000 + i,
                      listedDate: now.subtract(const Duration(days: 3)),
                    ),
                  _comic(
                    71901,
                    title: '[Circle (BoostArtist)] Old 1',
                    listedDate: now.subtract(const Duration(days: 200)),
                  ),
                  _comic(
                    71902,
                    title: '[Circle (BoostArtist)] Old 2',
                    listedDate: now.subtract(const Duration(days: 220)),
                  ),
                ],
                currentPage: page,
                maxPage: 12,
              );
            }
            return FetchComicResult(
              comics: <ComicSimple>[
                for (var i = 0; i < 10; i++)
                  _comic(
                    72000 + i,
                    listedDate: now.subtract(const Duration(days: 5)),
                  ),
              ],
              currentPage: page,
              maxPage: 12,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          olderStratumDelay: Duration.zero,
        );
        // Only the 3 initial page-1 tag requests; no deeper older-stratum probes.
        expect(callsPresent.length, 3);
        expect(callsPresent.every((c) => c.page == 1), isTrue);

        // Case 2: Same pool WITHOUT watchedArtists -> weak older items (0.7 < 1.0)
        // fail relevance floor -> older-stratum probe MUST fire!
        final sessionAbsent = WideDiscoverySession(profile: profile, seed: 5);
        final callsAbsent = <({String tag, int page})>[];
        final progress = await sessionAbsent.runBudgetedScan(
          (tag, page) async {
            callsAbsent.add((tag: tag, page: page));
            if (page > 1) {
              return FetchComicResult(
                comics: <ComicSimple>[
                  _comic(
                    80000 + page * 10 + 1,
                    listedDate: now.subtract(const Duration(days: 300)),
                  ),
                  _comic(
                    80000 + page * 10 + 2,
                    listedDate: now.subtract(const Duration(days: 310)),
                  ),
                ],
                currentPage: page,
                maxPage: 12,
              );
            }
            return FetchComicResult(
              comics: <ComicSimple>[
                for (var i = 0; i < 10; i++)
                  _comic(
                    81000 + sessionAbsent.tags.indexOf(tag) * 100 + i,
                    listedDate: now.subtract(const Duration(days: 2)),
                  ),
              ],
              currentPage: page,
              maxPage: 12,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          maxRequests: 5,
          requestDelay: Duration.zero,
          ensureOlderStratum: true,
        );
        expect(callsAbsent.any((c) => c.page > 1), isTrue);
        expect(progress.requestsUsed, greaterThan(3));
      },
    );
  });
}
