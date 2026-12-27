import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/creator_watch.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_plan.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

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

ComicSimple _comic(int id, {DateTime? listedDate, int? pageCount}) =>
    ComicSimple(
      id: id,
      cover: '',
      title: 'Work $id',
      favouriteId: 0,
      listedDate: listedDate,
      pageCount: pageCount,
    );

void main() {
  final baseUri = Uri.parse('https://www.wnacg.buzz');

  group('HTML parsing for pageCount and favoriteCount', () {
    test('parses list page pageCount from .info_col and degrades safely', () {
      const html = '''
      <html><body>
        <ul class="cc">
          <li class="li gallary_item">
            <div class="pic_box"><a href="/photos-index-aid-101.html"><img src="https://img.example.com/101.jpg" alt="A"/></a></div>
            <div class="info">
              <div class="title"><a href="/photos-index-aid-101.html">Work A</a></div>
              <div class="info_col">528張圖片， 創建於2026-12-20 公開漫畫</div>
            </div>
          </li>
          <li class="li gallary_item">
            <div class="pic_box"><a href="/photos-index-aid-102.html"><img src="https://img.example.com/102.jpg" alt="B"/></a></div>
            <div class="info">
              <div class="title"><a href="/photos-index-aid-102.html">Work B</a></div>
              <div class="info_col">40张图片， 創建於2026-12-19</div>
            </div>
          </li>
          <li class="li gallary_item">
            <div class="pic_box"><a href="/photos-index-aid-103.html"><img src="https://img.example.com/103.jpg" alt="C"/></a></div>
            <div class="info">
              <div class="title"><a href="/photos-index-aid-103.html">Work C</a></div>
              <div class="info_col">創建於2026-12-18</div>
            </div>
          </li>
        </ul>
      </body></html>
      ''';
      final result = site.parseComicListHtml(
        html,
        baseUri: baseUri,
        pageNumber: 1,
        includeListedDate: true,
      );
      expect(result.comics.length, 3);
      expect(result.comics[0].pageCount, 528);
      expect(result.comics[1].pageCount, 40);
      expect(result.comics[2].pageCount, isNull);
    });

    test(
      'parses detail pageCount and favoriteCount and ignores action labels',
      () {
        const htmlWithFav = '''
      <html><body>
        <div class="asTBcell uwconn">
          <label>分類：同人誌／漢化</label>
          <label>頁數：40P</label>
          <label title="收藏這部作品的會員人數">收藏：1,234</label>
          <label>加入收藏</label>
          <label>編號：wnacg415073</label>
          <div class="addtags">
            <a class="tagshow" href="/albums-index-tag-foo.html">foo</a>
          </div>
        </div>
      </body></html>
      ''';
        final info = site.parseComicInfoHtml(htmlWithFav, baseUri: baseUri);
        expect(info.comicInfo.pageCount, 40);
        expect(info.comicInfo.favoriteCount, 1234);

        const htmlNoFav = '''
      <html><body>
        <div class="asTBcell uwconn">
          <label>分類：同人誌／漢化</label>
          <label>頁數：68P</label>
          <label>加入收藏</label>
          <div class="addtags">
            <a class="tagshow" href="/albums-index-tag-bar.html">bar</a>
          </div>
        </div>
      </body></html>
      ''';
        final infoNoFav = site.parseComicInfoHtml(htmlNoFav, baseUri: baseUri);
        expect(infoNoFav.comicInfo.pageCount, 68);
        expect(infoNoFav.comicInfo.favoriteCount, isNull);
      },
    );
  });

  group('Age-adjusted favorite quality curve', () {
    final now = DateTime.utc(2026, 12, 20);

    test('missing favoriteCount degrades neutrally to 1.0', () {
      final f = computeAgeAdjustedFavoriteQualityFactor(
        favoriteCount: null,
        listedDate: now,
        nowUtc: now,
      );
      expect(f, 1.0);
    });

    test('fresh work needs fewer favorites than old work', () {
      final fresh = computeAgeAdjustedFavoriteQualityFactor(
        favoriteCount: 45,
        listedDate: DateTime.utc(2026, 12, 19),
        nowUtc: now,
      );
      final old = computeAgeAdjustedFavoriteQualityFactor(
        favoriteCount: 45,
        listedDate: DateTime.utc(2024, 12, 19),
        nowUtc: now,
      );
      expect(fresh, greaterThan(1.0));
      expect(old, lessThan(1.0));
      expect(fresh, greaterThan(old));
    });

    test('high-favorite old work is bounded and cannot dominate', () {
      final viralOld = computeAgeAdjustedFavoriteQualityFactor(
        favoriteCount: 50000,
        listedDate: DateTime.utc(2023, 1, 1),
        nowUtc: now,
      );
      expect(viralOld, lessThanOrEqualTo(1.45));
      expect(viralOld, greaterThan(1.25));
    });
  });

  group('Age-stratified recall', () {
    test(
      'loadOlderStratum requests older band page when maxPage >= 4',
      () async {
        final plan = WideDiscoveryPlan(const <String>['a', 'b', 'c'], seed: 7);
        final calls = <({String tag, int page})>[];

        Future<FetchComicResult> loader(String tag, int page) async {
          calls.add((tag: tag, page: page));
          return FetchComicResult(
            comics: <ComicSimple>[_comic(page * 10)],
            currentPage: page,
            maxPage: 100,
          );
        }

        await plan.next(loader, isCurrent: () => true);
        expect(calls.length, 3);
        expect(calls.every((c) => c.page == 1), isTrue);

        final older = await plan.loadOlderStratum(
          loader,
          isCurrent: () => true,
        );
        expect(older, isNotNull);
        expect(older!.succeeded, isTrue);
        expect(older.page, inInclusiveRange(45, 85));
      },
    );

    test(
      'session ensureOlderStratum fetches deep pages up to ceiling until >=2 unseen older works exist',
      () async {
        final profile = _profile(
          scores: const <String, double>{'a': 1, 'b': 1, 'c': 1},
        );
        final session = WideDiscoverySession(profile: profile, seed: 3);
        final calls = <({String tag, int page})>[];
        final now = DateTime.now().toUtc();

        await session.load(
          (tag, page) async {
            calls.add((tag: tag, page: page));
            return FetchComicResult(
              comics: <ComicSimple>[
                _comic(
                  calls.length * 100,
                  listedDate: page == 1
                      ? now
                      : now.subtract(const Duration(days: 150)),
                ),
              ],
              currentPage: page,
              maxPage: 60,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => true,
          ensureOlderStratum: true,
          olderStratumDelay: Duration.zero,
        );

        // 3 initial page-1 calls + 2 older-stratum calls (1 older comic per page,
        // stops at minCount=2 / maxOlderStratumRequestsCeiling=2).
        expect(calls.length, 5);
        expect(calls[3].page, greaterThan(1));
        expect(calls[4].page, greaterThan(1));
      },
    );
  });

  group('Cache metadata backward compatibility & low-score filtering', () {
    test(
      'reads legacy v1 {t, a} entries and persists optional p/f metadata',
      () async {
        final kv = _MemoryKv();
        kv.values[labComicTagsCachePropertyKey] = jsonEncode(<String, Object?>{
          'v': 1,
          'origins': <String, Object?>{
            'https://www.wnacg.buzz': <String, Object?>{
              '1': <String, Object?>{
                't': <String>['alpha'],
                'a': 1000,
              },
            },
          },
        });
        final cache = ComicTagCache(kv: kv);
        await cache.load();
        expect(cache.hasCorruption, isFalse);
        final legacy = cache.lookupEntry(
          'https://www.wnacg.buzz',
          1,
          nowMs: 1001,
        );
        expect(legacy?.tags, <String>['alpha']);
        expect(legacy?.pageCount, isNull);
        expect(legacy?.favoriteCount, isNull);

        await cache.putMetadataBatch(
          'https://www.wnacg.buzz',
          <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
            2: (
              tags: const <String>['beta'],
              pageCount: 88,
              favoriteCount: 250,
            ),
          },
          nowMs: 2000,
        );
        final cache2 = ComicTagCache(kv: kv);
        await cache2.load();
        final entry2 = cache2.lookupEntry(
          'https://www.wnacg.buzz',
          2,
          nowMs: 2001,
        );
        expect(entry2?.tags, <String>['beta']);
        expect(entry2?.pageCount, 88);
        expect(entry2?.favoriteCount, 250);
      },
    );

    test(
      'filterLowWeightDiscoveryPicks removes negative and bottom-tail enriched works only',
      () {
        final picks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['a'],
            score: 10.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['a'],
            score: 8.0,
          ),
          DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['a'],
            score: 5.0,
          ),
          DiscoveryPick(
            comic: _comic(4),
            matchedTags: const <String>['a'],
            score: 0.5,
          ),
          DiscoveryPick(
            comic: _comic(5),
            matchedTags: const <String>['b'],
            score: -2.0,
          ),
          DiscoveryPick(
            comic: _comic(6),
            matchedTags: const <String>['c'],
            score: 0.2,
          ), // unenriched fallback
        ];
        final res = filterLowWeightDiscoveryPicks(
          picks: picks,
          enrichedIds: const <int>{1, 2, 3, 4, 5},
        );
        expect(res.kept.map((p) => p.comic.id).toList(), <int>[1, 2, 3, 6]);
        expect(res.filteredCount, 2);
        expect(res.filteredIds, <int>{4, 5});
      },
    );

    test(
      'enrichAndRerankDiscoveryPicks records filteredLowScoreIds separately from excludedIds',
      () async {
        final profile = _profile(
          scores: const <String, double>{'a': 10.0, 'b': 1.0, 'neg': -5.0},
        );
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['a'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['a'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['a'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(4),
            matchedTags: const <String>['b'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(5),
            matchedTags: const <String>['neg'],
            score: 1.0,
          ),
        ];
        final res = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (id) async {
            if (id <= 3) return const <String>['a'];
            if (id == 4) return const <String>['b'];
            return const <String>['neg'];
          },
          isCurrent: () => true,
          maxUncachedRequests: 6,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          filterLowScore: true,
          applyFavoriteQuality: false,
        );
        expect(res.filteredLowScoreIds, <int>{4, 5});
        expect(res.filteredLowScoreCount, 2);
        expect(res.excludedIds, isEmpty);
        expect(res.picks.map((p) => p.comic.id).toSet(), <int>{1, 2, 3});
      },
    );

    test(
      'ensureOlderStratum stops when batch outcomes contain 429, Retry-After, challenge, or cross-origin',
      () async {
        final errors = <Object>[
          const site.SiteHttpException('too many', statusCode: 429),
          const site.SiteHttpException(
            'slow down',
            statusCode: 503,
            retryAfter: Duration(seconds: 2),
          ),
          const site.SiteChallengeException('challenge'),
          site.SiteCrossOriginException(
            'cross origin',
            targetUri: Uri.parse('https://evil.example/test'),
          ),
        ];
        for (final err in errors) {
          final session = WideDiscoverySession(
            profile: _profile(
              scores: const <String, double>{'a': 1.0, 'b': 1.0, 'c': 1.0},
            ),
            seed: 1,
          );
          final calls = <(String, int)>[];
          await session.load(
            (tag, page) async {
              calls.add((tag, page));
              if (tag == 'b') {
                throw err;
              }
              return FetchComicResult(
                comics: <ComicSimple>[_comic(tag == 'a' ? 10 : 30)],
                currentPage: page,
                maxPage: 10,
              );
            },
            excludedIds: const <int>{},
            isCurrent: () => true,
            ensureOlderStratum: true,
            olderStratumDelay: Duration.zero,
          );
          expect(
            calls.length,
            3,
            reason: 'should not request older stratum after $err',
          );
          expect(
            session.picks,
            isNotEmpty,
            reason: 'successful picks in batch should be kept for $err',
          );
        }
      },
    );

    test(
      'ensureOlderStratum cancels promptly during olderStratumDelay',
      () async {
        final session = WideDiscoverySession(
          profile: _profile(
            scores: const <String, double>{'a': 1.0, 'b': 1.0, 'c': 1.0},
          ),
          seed: 1,
        );
        var current = true;
        final calls = <(String, int)>[];
        final sw = Stopwatch()..start();
        final future = session.load(
          (tag, page) async {
            calls.add((tag, page));
            return FetchComicResult(
              comics: <ComicSimple>[_comic(tag.codeUnitAt(0))],
              currentPage: page,
              maxPage: 10,
            );
          },
          excludedIds: const <int>{},
          isCurrent: () => current,
          ensureOlderStratum: true,
          olderStratumDelay: const Duration(seconds: 5),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
        current = false;
        await future;
        sw.stop();
        expect(calls.length, 3);
        expect(sw.elapsedMilliseconds, lessThan(1000));
      },
    );

    test(
      'auto enrichment respects lightweight budget, metadata, and 429 stop',
      () async {
        final profile = _profile(
          scores: const <String, double>{'a': 1.0, 'b': 0.5},
        );
        final now = DateTime.utc(2026, 12, 20);
        final coarse = <DiscoveryPick>[
          for (var i = 1; i <= 8; i++)
            DiscoveryPick(
              comic: _comic(
                i,
                listedDate: now.subtract(Duration(days: i == 1 ? 1 : 400)),
              ),
              matchedTags: const <String>['a'],
              score: 1.0,
            ),
        ];
        var calls = 0;
        final res = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (_) async => const <String>[],
          metadataLoader: (id) async {
            calls++;
            if (id == 4) {
              throw const site.SiteHttpException('too many', statusCode: 429);
            }
            return ComicDetailMetadata(
              tags: const <String>['a'],
              pageCount: 30 + id,
              favoriteCount: id == 1 ? 45 : 40,
            );
          },
          isCurrent: () => true,
          maxUncachedRequests: defaultAutoFirstStageEnrichBudget,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          filterLowScore: true,
          nowMs: now.millisecondsSinceEpoch,
        );
        expect(calls, 4);
        expect(res.stopReason, DetailEnrichStopReason.rateLimited);
        expect(res.rateLimited, isTrue);
        expect(res.resolvedPageCountById[1], 31);
        expect(res.resolvedFavoriteCountById[1], 45);
        expect(res.picks.length, 8);
      },
    );

    test(
      'Stage-2 enrichment preserves watched-artist marker (+0.35) and title (+0.20) boosts for positive picks only',
      () async {
        final profile = _profile(
          scores: const <String, double>{'a': 1.0, 'neg': -1.0},
          excludedTags: const <String>{'blocked'},
        );
        final now = DateTime.utc(2026, 12, 20);
        final watched = <WatchedArtist>[WatchedArtist(name: 'Kuro')];
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: ComicSimple(
              id: 1,
              cover: '',
              title: 'Ordinary Work',
              favouriteId: 0,
              listedDate: now,
              pageCount: 20,
            ),
            matchedTags: const <String>['a'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: ComicSimple(
              id: 2,
              cover: '',
              title: '[Circle (Kuro)] Marker Match',
              favouriteId: 0,
              listedDate: now,
              pageCount: 20,
            ),
            matchedTags: const <String>['a'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: ComicSimple(
              id: 3,
              cover: '',
              title: 'Artbook by Kuro Special',
              favouriteId: 0,
              listedDate: now,
              pageCount: 20,
            ),
            matchedTags: const <String>['a'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: ComicSimple(
              id: 4,
              cover: '',
              title: '[Circle (Kuro)] Negative Work',
              favouriteId: 0,
              listedDate: now,
              pageCount: 20,
            ),
            matchedTags: const <String>['neg'],
            score: -1.0,
          ),
          DiscoveryPick(
            comic: ComicSimple(
              id: 5,
              cover: '',
              title: '[Circle (Kuro)] Excluded Work',
              favouriteId: 0,
              listedDate: now,
              pageCount: 20,
            ),
            matchedTags: const <String>['a'],
            score: 1.0,
          ),
        ];

        final res = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (id) async {
            if (id == 4) return const <String>['neg'];
            if (id == 5) return const <String>['a', 'blocked'];
            return const <String>['a'];
          },
          isCurrent: () => true,
          maxUncachedRequests: 5,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          filterLowScore: false,
          watchedArtists: watched,
          nowMs: now.millisecondsSinceEpoch,
        );

        final byId = <int, DiscoveryPick>{
          for (final p in res.picks) p.comic.id: p,
        };
        expect(res.excludedIds, contains(5));
        expect(byId.containsKey(5), isFalse);
        // DiscoveryPick.score stays unboosted in Stage-2 (matching Stage-1);
        // creator boosts apply only to ordering priority and matchedCreators.
        expect(byId[1]!.score, closeTo(1.0, 1e-6));
        expect(byId[2]!.score, closeTo(1.0, 1e-6));
        expect(byId[3]!.score, closeTo(1.0, 1e-6));
        expect(byId[4]!.score, lessThan(0.0));
        expect(byId[1]!.matchedCreators, isEmpty);
        expect(byId[2]!.matchedCreators, equals(const <String>['Kuro']));
        expect(byId[3]!.matchedCreators, equals(const <String>['Kuro']));
        expect(byId[4]!.matchedCreators, isEmpty);
        expect(
          res.picks.map((p) => p.comic.id).toList(),
          equals(const <int>[2, 3, 1, 4]),
        );
      },
    );

    test(
      'Stage-2 mixed batch ranks stronger verified multi-tag works ahead of weaker unenriched picks while keeping unenriched picks and interleaving via route-exposure decay',
      () async {
        final profile = _profile(
          scores: const <String, double>{
            't1': 1.2,
            't2': 1.1,
            't3': 1.0,
            'u1': 0.85,
            'u2': 0.80,
          },
        );
        final now = DateTime.utc(2026, 12, 20);
        final coarse = <DiscoveryPick>[
          for (var i = 1; i <= 8; i++)
            DiscoveryPick(
              comic: _comic(i, listedDate: now),
              matchedTags: const <String>['t1'],
              score: 1.2,
            ),
          for (var i = 9; i <= 18; i++)
            DiscoveryPick(
              comic: _comic(i, listedDate: now),
              matchedTags: <String>[i.isEven ? 'u1' : 'u2'],
              score: i.isEven ? 0.85 : 0.80,
            ),
        ];

        final res = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (_) async => const <String>[],
          metadataLoader: (id) async => const ComicDetailMetadata(
            tags: <String>['t1', 't2', 't3'],
            pageCount: 30,
            favoriteCount: 900,
          ),
          isCurrent: () => true,
          maxUncachedRequests: 8,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: true,
          applyTagRarity: false,
          filterLowScore: true,
          nowMs: now.millisecondsSinceEpoch,
        );

        expect(res.enrichedIds.length, 8);
        expect(res.picks.length, 18);
        // Under unified raw scoring, all 8 verified 3-tag high-favorite works
        // (~5.5) stay ahead of weaker 1-tag unenriched picks (0.85), while
        // valid unenriched picks remain preserved in the batch.
        expect(
          res.picks.take(8).every((p) => res.enrichedIds.contains(p.comic.id)),
          isTrue,
        );

        // When enriched works share a single route and accumulate exposure,
        // route-exposure decay still surfaces distinct-route unenriched picks
        // within the top 8 slots.
        final decayRes = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (_) async => const <String>['t1'],
          isCurrent: () => true,
          maxUncachedRequests: 8,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          filterLowScore: true,
          nowMs: now.millisecondsSinceEpoch,
        );
        final top8Unenriched = decayRes.picks
            .take(8)
            .where((p) => !decayRes.enrichedIds.contains(p.comic.id))
            .toList();
        expect(top8Unenriched, isNotEmpty);
      },
    );

    test(
      'Stage-2 priorPicks seeds tagExposure across batches and reserves periodic older slots beyond slot 11',
      () async {
        final profile = _profile(
          scores: const <String, double>{'alpha': 1.0, 'beta': 1.0},
        );
        final now = DateTime.utc(2026, 12, 20);
        final priorPicks = <DiscoveryPick>[
          for (var i = 1; i <= 4; i++)
            DiscoveryPick(
              comic: _comic(i, listedDate: now),
              matchedTags: const <String>['alpha'],
              score: 1.0,
            ),
        ];
        final batch2 = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(101, listedDate: now),
            matchedTags: const <String>['alpha'],
            score: 1.0,
          ),
          DiscoveryPick(
            comic: _comic(102, listedDate: now),
            matchedTags: const <String>['beta'],
            score: 1.0,
          ),
        ];

        final rerankedBatch2 = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: batch2,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (_) async => const <String>[],
          isCurrent: () => true,
          maxUncachedRequests: 0,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          filterLowScore: false,
          priorPicks: priorPicks,
          nowMs: now.millisecondsSinceEpoch,
        );
        // 'alpha' was already exposed 4 times in priorPicks, so 'beta' leads.
        expect(rerankedBatch2.picks.first.comic.id, 102);

        // 36-pick feed where fresh works score higher than older works on the
        // same tag: periodic older slots must reserve slots 5, 11, 17, 23, 29, 35.
        final feedProfile = _profile(
          scores: const <String, double>{'freshTag': 1.0, 'olderTag': 0.6},
        );
        final feed36 = <DiscoveryPick>[
          for (var i = 1; i <= 30; i++)
            DiscoveryPick(
              comic: _comic(
                i,
                listedDate: now.subtract(const Duration(days: 2)),
              ),
              matchedTags: const <String>['freshTag'],
              score: 1.0,
            ),
          for (var i = 31; i <= 36; i++)
            DiscoveryPick(
              comic: _comic(
                i,
                listedDate: now.subtract(const Duration(days: 400)),
              ),
              matchedTags: const <String>['olderTag'],
              score: 0.6,
            ),
        ];
        final feedRes = await enrichAndRerankDiscoveryPicks(
          profile: feedProfile,
          coarsePicks: feed36,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (_) async => const <String>[],
          isCurrent: () => true,
          maxUncachedRequests: 0,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          applyFavoriteQuality: false,
          applyTagRarity: false,
          filterLowScore: false,
          nowMs: now.millisecondsSinceEpoch,
        );
        final olderIndices = <int>[];
        for (var idx = 0; idx < feedRes.picks.length; idx++) {
          if (feedRes.picks[idx].comic.id >= 31) {
            olderIndices.add(idx);
          }
        }
        expect(olderIndices.where((idx) => idx > 11), isNotEmpty);
        expect(olderIndices.length, 6);
      },
    );

    test(
      'enrichAndRerankDiscoveryPicks preserves 500ms governor minInterval instead of lowering to 300ms',
      () async {
        final profile = _profile(scores: const <String, double>{'a': 1.0});
        final now0 = DateTime.utc(2026, 12, 23, 12);
        var clock = now0;
        final sleeps = <Duration>[];
        final governor = RecommendRequestGovernor(
          minInterval: defaultRecommendGovernorMinInterval,
          now: () => clock,
          sleep: (d) async {
            sleeps.add(d);
            clock = clock.add(d);
          },
        );
        final coarse = <DiscoveryPick>[
          for (var i = 1; i <= 3; i++)
            DiscoveryPick(
              comic: _comic(i, listedDate: now0),
              matchedTags: const <String>['a'],
              score: 1.0,
            ),
        ];

        await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: 'https://www.wnacg.buzz',
          tagLoader: (_) async => const <String>['a'],
          isCurrent: () => true,
          maxUncachedRequests: 3,
          requestDelay: defaultDetailEnrichDelay,
          governor: governor,
          nowMs: now0.millisecondsSinceEpoch,
        );

        expect(sleeps, hasLength(2));
        for (final s in sleeps) {
          expect(s, greaterThanOrEqualTo(defaultRecommendGovernorMinInterval));
        }
      },
    );
  });
}
