import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/history.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _EmptyLocalDataSource implements RecommendLocalDataSource {
  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    return buildRecommendLocalDataset(const <ShelfItem>[]);
  }
}

class _FakeAccountFolderSource extends AccountOfficialFolderSource {
  final Map<int, FetchComicResult> pages;

  _FakeAccountFolderSource({
    required this.pages,
    required super.comicInfoLoader,
  });

  @override
  bool get isLoggedIn => true;

  @override
  String get sessionScopeKey => 'test-account-scope-v1';

  @override
  String? get verifiedFolderTagCheckpointScope => null;

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[
        FavoritesPartitionDto(id: 1, name: 'Default'),
      ];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    final result = pages[page];
    if (result == null) {
      throw StateError('unexpected page $page');
    }
    return result;
  }

  @override
  Future<FetchComicResult> Function(int page) favoritePageReader(
    int folderId, {
    bool Function()? cancelled,
  }) {
    return (int page) => fetchFolderPage(folderId, page);
  }
}

ComicSimple _comic(int id, {String title = ''}) => ComicSimple(
  id: id,
  title: title.isEmpty ? 'Work $id' : title,
  cover: '',
  favouriteId: 0,
);

TagPreferenceProfile _simpleProfile(String tag) {
  const engine = TagRecommendationEngine();
  return engine.buildProfile(
    readingHistory: <TagReadingRecord>[
      TagReadingRecord(
        workId: 1,
        tags: <String>[tag],
        lastPage: 20,
        totalPages: 20,
        isFinished: true,
        viewedAt: DateTime.utc(2026, 12, 20),
      ),
    ],
    referenceTime: DateTime.utc(2026, 12, 23),
  );
}

void main() {
  final tempDirs = <Directory>[];

  Future<Directory> createTempRoot(String prefix) async {
    final dir = await Directory.systemTemp.createTemp(
      'wnacg_tag_cache_$prefix',
    );
    tempDirs.add(dir);
    return dir;
  }

  tearDown(() async {
    await closeStorage();
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('Solution 1: Cross-mirror fallback and separate backfill state', () {
    test(
      'SQLite work_id fallback preserves tags and pageCount across mirrors, prefers fetched tags over backfill, and uses idx_recommend_tag_cache_work_id',
      () async {
        final root = await createTempRoot('mirror_fallback_');
        await initStorage(root: root.path);
        const mirrorBuzz = 'https://www.wnacg.buzz';
        const mirrorSite = 'https://www.wnacg.site';
        const mirrorOld = 'https://www.wnacg.org';
        final nowMs = DateTime.now().millisecondsSinceEpoch;

        // Verify EXPLAIN QUERY PLAN for work_id IN (...) uses idx_recommend_tag_cache_work_id.
        final planRows = await db.rawQuery(
          'EXPLAIN QUERY PLAN SELECT * FROM $recommendTagCacheTable WHERE work_id IN (?, ?)',
          const <Object?>[101, 102],
        );
        final planText = planRows
            .map((r) => r.values.map((v) => '$v').join(' '))
            .join('\n')
            .toUpperCase();
        expect(planText, contains('IDX_RECOMMEND_TAG_CACHE_WORK_ID'));
        expect(
          planText,
          isNot(contains('SCAN $recommendTagCacheTable'.toUpperCase())),
        );

        final writer = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        await writer.putMetadataBatch(mirrorBuzz, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          101: (tags: <String>['纯爱', '全彩'], pageCount: 32, favoriteCount: 88),
          102: (tags: <String>['新镜像标签'], pageCount: 24, favoriteCount: 10),
        }, nowMs: nowMs - 2000);
        await writer.putMetadataBatch(mirrorOld, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          102: (tags: <String>['旧镜像标签'], pageCount: 20, favoriteCount: 5),
          // Work 103 has fetched tags on mirrorOld and a newer page-count-only
          // backfill on mirrorBuzz -> fetched tags must win over backfill.
          103: (tags: <String>['已有标签'], pageCount: 18, favoriteCount: 12),
        }, nowMs: nowMs - 3000);
        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: mirrorBuzz,
              workId: 103,
              tagsJson: 'null',
              pageCount: 50,
              favoriteCount: null,
              fetchedAt: nowMs - 500,
              lastAccessAt: nowMs - 500,
              byteSize: 80,
            ),
          ],
          maxEntries: maxUnifiedComicTagCacheEntries,
          maxBytes: maxComicTagCacheBytes,
          forcePrune: true,
        );

        final coldCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        final hits = await coldCache.lookupEntryBatchAsync(
          mirrorSite,
          const <int>[101, 102, 103],
          nowMs: nowMs,
        );
        expect(hits[101]?.tags, equals(const <String>['纯爱', '全彩']));
        expect(hits[101]?.pageCount, 32);
        expect(hits[101]?.favoriteCount, 88);
        expect(hits[101]?.tagsFetched, isTrue);

        // Newest fetchedAtMs wins tie between mirrorBuzz and mirrorOld.
        expect(hits[102]?.tags, equals(const <String>['新镜像标签']));
        expect(hits[102]?.pageCount, 24);

        // Fetched-tag row wins over newer page-count-only backfill row.
        expect(hits[103]?.tags, equals(const <String>['已有标签']));
        expect(hits[103]?.tagsFetched, isTrue);

        // Record a real view_log history entry and verify ShelfBackedRecommendLocalDataSource
        // resolves cross-mirror tags and pageCount without dropping work 101 into untaggedHistoryCount.
        await saveViewInfo(
          _comic(101, title: 'Online Read 101'),
          initialRank: 15,
        );
        final localSource = ShelfBackedRecommendLocalDataSource(
          shelfRepository: SqliteShelfRepository(),
          tagCache: ComicTagCache(maxEntries: maxUnifiedComicTagCacheEntries),
          siteOriginProvider: () => mirrorSite,
        );
        final dataset = await localSource.loadTaggedLocalData();
        expect(dataset.untaggedHistoryCount, 0);
        expect(dataset.taggedHistoryCount, 1);
        expect(
          dataset.taggedById[101]?.tags,
          equals(const <String>['纯爱', '全彩']),
        );
        expect(dataset.taggedById[101]?.cachedTotalPages, 32);

        // Verify discover_filter.dart resolves cross-mirror tags and pageCount.
        final item101 = DiscoverLoadedItem(
          origin: mirrorSite,
          source: DiscoverSource.updates,
          channelKey: 'updates',
          channelLabel: '更新',
          page: 1,
          comic: _comic(101, title: 'Online Read 101'),
        );
        final filterMeta = await loadDiscoverFilterMetadata(
          enabled: true,
          origin: mirrorSite,
          items: <DiscoverLoadedItem>[item101],
          rules: DiscoverRuleSet(const <DiscoverRule>[
            DiscoverRule(
              id: 'r1',
              kind: DiscoverRuleKind.exclude,
              keyword: '纯爱',
              target: DiscoverRuleTarget.tag,
            ),
            DiscoverRule(
              id: 'r2',
              kind: DiscoverRuleKind.exclude,
              keyword: '已完结',
              target: DiscoverRuleTarget.completed,
            ),
          ]),
          index: DiscoverFilterMetadataIndex(),
          tagCache: ComicTagCache(maxEntries: maxUnifiedComicTagCacheEntries),
          readHistory: (_, _) async => const <int, DiscoverReadingEvidence>{
            101: DiscoverReadingEvidence(
              31,
              title: 'Online Read 101',
              totalPages: null,
            ),
          },
        );
        expect(
          filterMeta[item101.stableKey]?.tags,
          equals(const <String>['纯爱', '全彩']),
        );
        expect(filterMeta[item101.stableKey]?.totalPages, 32);
        expect(filterMeta[item101.stableKey]?.completed, isTrue);
      },
    );

    test(
      'backfillPageCount sets tagsFetched=false (tags_json=null), allows wide enrichment to fetch tags and merge pageCount, while confirmed empty skips for 24h',
      () async {
        final root = await createTempRoot('backfill_state_');
        await initStorage(root: root.path);
        const origin = 'https://www.wnacg.buzz';
        const mirrorSite = 'https://www.wnacg.site';
        const t0 = 1700000000000;

        final cache = ComicTagCache(maxEntries: maxUnifiedComicTagCacheEntries);
        // 1. Direct reader open backfills pageCount without fetching tags.
        await cache.backfillPageCount(origin, 201, 42, nowMs: t0);
        final rawRows = await readRecommendTagCacheRowsByOriginAndWorkIds(
          origin,
          const <int>[201],
        );
        expect(rawRows, hasLength(1));
        expect(rawRows.first.tagsJson, 'null');
        expect(rawRows.first.pageCount, 42);

        // 2. Confirmed empty-tag detail fetch sets tagsFetched=true, tags_json='[]'.
        await cache.putMetadataBatch(origin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          202: (tags: <String>[], pageCount: null, favoriteCount: null),
        }, nowMs: t0);
        final emptyRows = await readRecommendTagCacheRowsByOriginAndWorkIds(
          origin,
          const <int>[202],
        );
        expect(emptyRows, hasLength(1));
        expect(emptyRows.first.tagsJson, '[]');

        // Reload cold cache and run enrichAndRerankDiscoveryPicks on mirrorSite.
        final coldCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        final fetchedIds = <int>[];
        final profile = _simpleProfile('纯爱');
        final coarsePicks = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(201, title: 'Backfilled Reader Work'),
            score: 0.5,
            matchedTags: const <String>['纯爱'],
          ),
          DiscoveryPick(
            comic: _comic(202, title: 'Confirmed Tagless Work'),
            score: 0.5,
            matchedTags: const <String>['纯爱'],
          ),
        ];

        final progress = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarsePicks,
          siteOrigin: mirrorSite,
          cache: coldCache,
          nowMs: t0 + const Duration(hours: 2).inMilliseconds,
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          filterLowScore: false,
          tagLoader: (id) async {
            fetchedIds.add(id);
            return const <String>['纯爱', '单行本'];
          },
          metadataLoader: (id) async {
            fetchedIds.add(id);
            // Detail omits pageCount to verify merge with cross-mirror backfill.
            return const ComicDetailMetadata(
              tags: <String>['纯爱', '单行本'],
              pageCount: null,
              favoriteCount: 77,
            );
          },
        );

        // Work 201 (tagsFetched=false) was fetched; work 202 (confirmed empty) was skipped.
        expect(fetchedIds, equals(const <int>[201]));
        expect(progress.cacheHits, 1);
        expect(progress.fetchedCount, 1);
        expect(
          progress.resolvedTagsById[201],
          equals(const <String>['纯爱', '单行本']),
        );
        expect(progress.resolvedTagsById[202], isEmpty);

        // Merged entry on mirrorSite retains backfilled pageCount=42 + fetched tags & favCount.
        final merged201 = await ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        ).lookupEntryAsync(mirrorSite, 201, nowMs: t0 + 10000);
        expect(merged201?.tags, equals(const <String>['纯爱', '单行本']));
        expect(merged201?.tagsFetched, isTrue);
        expect(merged201?.pageCount, 42);
        expect(merged201?.favoriteCount, 77);

        // Cross-mirror backfillPageCount inherits unexpired tags from another mirror.
        await coldCache.putMetadataBatch(origin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          203: (tags: <String>['全彩'], pageCount: null, favoriteCount: 15),
        }, nowMs: t0);
        await ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        ).backfillPageCount(mirrorSite, 203, 28, nowMs: t0 + 5000);
        final merged203 = await ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        ).lookupEntryAsync(mirrorSite, 203, nowMs: t0 + 6000);
        expect(merged203?.tags, equals(const <String>['全彩']));
        expect(merged203?.tagsFetched, isTrue);
        expect(merged203?.pageCount, 28);
        expect(merged203?.favoriteCount, 15);
      },
    );

    test(
      'KV-backed ComicTagCache persists tagsFetched=false as tf:false and deleteExpiredRecommendTagCacheRows retains null+pageCount until 14d',
      () async {
        final kv = _MemoryKv();
        const t0 = 1700000000000;
        const origin = 'https://www.wnacg.buzz';
        final kvCache = ComicTagCache(kv: kv);
        await kvCache.load();
        await kvCache.backfillPageCount(origin, 301, 36, nowMs: t0);
        expect(kv.values[labComicTagsCachePropertyKey], contains('"tf":false'));

        final reloadedKv = ComicTagCache(kv: kv);
        await reloadedKv.load();
        final entry301 = reloadedKv.lookupEntry(origin, 301, nowMs: t0 + 1000);
        expect(entry301?.pageCount, 36);
        expect(entry301?.tags, isEmpty);
        expect(entry301?.tagsFetched, isFalse);

        // SQLite expiration check for tags_json='null' with positive page_count.
        final root = await createTempRoot('ttl_null_');
        await initStorage(root: root.path);
        final nowMs = DateTime.utc(2026, 12, 23, 12).millisecondsSinceEpoch;
        final twoDaysAgo = nowMs - const Duration(days: 2).inMilliseconds;
        final fifteenDaysAgo = nowMs - const Duration(days: 15).inMilliseconds;
        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: origin,
              workId: 1,
              tagsJson: 'null',
              pageCount: 28,
              fetchedAt: twoDaysAgo,
              lastAccessAt: twoDaysAgo,
              byteSize: 64,
            ),
            RecommendTagCacheRow(
              origin: origin,
              workId: 2,
              tagsJson: 'null',
              pageCount: 28,
              fetchedAt: fifteenDaysAgo,
              lastAccessAt: fifteenDaysAgo,
              byteSize: 64,
            ),
            RecommendTagCacheRow(
              origin: origin,
              workId: 3,
              tagsJson: '[]',
              pageCount: null,
              fetchedAt: twoDaysAgo,
              lastAccessAt: twoDaysAgo,
              byteSize: 64,
            ),
          ],
          maxEntries: 100,
          maxBytes: 100000,
          forcePrune: true,
        );
        final deleted = await deleteExpiredRecommendTagCacheRows(
          nonEmptyCutoffMs: nowMs - const Duration(days: 14).inMilliseconds,
          emptyCutoffMs: nowMs - const Duration(hours: 24).inMilliseconds,
        );
        expect(deleted, 2);
        final remaining = await readAllRecommendTagCacheRows();
        expect(remaining.map((r) => r.workId).toList(), equals(const <int>[1]));
      },
    );
  });

  group('Solution 2: Batch scan shared cache wiring, negative cache, and SQLite LRU', () {
    test(
      'batch scan reuses sharedComicTagCache and writes tags/pageCount/favoriteCount; whole-folder scan preserves metadata and negative-caches 404/410/empty while retrying transient errors',
      () async {
        final root = await createTempRoot('folder_shared_cache_');
        await initStorage(root: root.path);
        await host_config.initHost();
        final origin = normalizeComicTagCacheOrigin(host_config.host);
        expect(origin, isNotEmpty);

        var currentTime = DateTime.utc(2026, 12, 23, 12);
        final cache = ComicTagCache(maxEntries: maxUnifiedComicTagCacheEntries);
        await cache.putMetadataBatch(origin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          10: (tags: <String>['预缓存标签'], pageCount: 22, favoriteCount: 40),
        }, nowMs: currentTime.millisecondsSinceEpoch);

        final requestedIds = <int>[];
        var transientFailCount = 0;
        final source = _FakeAccountFolderSource(
          pages: <int, FetchComicResult>{
            1: FetchComicResult(
              comics: <ComicSimple>[
                _comic(10, title: 'Cached'),
                _comic(11, title: 'Fresh With Metadata'),
                _comic(12, title: 'Deleted 404'),
                _comic(13, title: 'Gone 410'),
                _comic(14, title: 'Confirmed Empty'),
                _comic(15, title: 'Transient Error'),
              ],
              currentPage: 1,
              maxPage: 1,
            ),
          },
          comicInfoLoader: (int workId) async {
            requestedIds.add(workId);
            if (workId == 11) {
              return const ComicInfoResult(
                comicInfo: ComicInfo(
                  labels: <String>[],
                  tags: <String>['纯爱', '全彩'],
                  description: '',
                  pageCount: 36,
                  favoriteCount: 512,
                ),
                uploader: Uploader(name: ''),
              );
            }
            if (workId == 12) {
              throw const site.SiteHttpException('not found', statusCode: 404);
            }
            if (workId == 13) {
              throw const site.SiteHttpException('gone', statusCode: 410);
            }
            if (workId == 14) {
              return const ComicInfoResult(
                comicInfo: ComicInfo(
                  labels: <String>[],
                  tags: <String>[],
                  description: '',
                ),
                uploader: Uploader(name: ''),
              );
            }
            if (workId == 15) {
              transientFailCount++;
              if (transientFailCount == 1) {
                throw const FormatException('temporary html glitch');
              }
              return const ComicInfoResult(
                comicInfo: ComicInfo(
                  labels: <String>[],
                  tags: <String>['恢复标签'],
                  description: '',
                  pageCount: 18,
                  favoriteCount: 9,
                ),
                uploader: Uploader(name: ''),
              );
            }
            throw StateError('unexpected workId $workId');
          },
        );

        final store = RecommendStore(kv: _MemoryKv());
        await store.setEnabled(true);
        final controller = TagRecommendController(
          store: store,
          localDataSource: _EmptyLocalDataSource(),
          folderSource: source,
          tagCache: cache,
          retryBaseDelay: Duration.zero,
          sleep: (_) async {},
          now: () => currentTime,
        );
        await controller.setEnabled(true);

        // 1. Run batch scan -> must skip work 10 (already in shared cache) and
        // persist full metadata for 11 and negative-cache 12, 13, 14 (not 15).
        final batchSnap = await controller.captureOfficialFolderBatch(
          folderId: 1,
          folderName: 'Default',
          startPage: 1,
          appendToExisting: false,
          maxPages: 1,
          fetchMissingTags: true,
        );
        expect(requestedIds, equals(const <int>[11, 12, 13, 14, 15]));
        expect(batchSnap.taggedWorkIds, equals(const <int>[10, 11]));
        expect(batchSnap.missingTagCount, 4);

        final cached11 = await cache.lookupEntryAsync(
          origin,
          11,
          nowMs: currentTime.millisecondsSinceEpoch,
        );
        expect(cached11?.tags, equals(const <String>['纯爱', '全彩']));
        expect(cached11?.pageCount, 36);
        expect(cached11?.favoriteCount, 512);
        expect(cached11?.tagsFetched, isTrue);

        // 12, 13, 14 are negative-cached; 15 (transient error) is NOT cached.
        for (final id in const <int>[12, 13, 14]) {
          final neg = await cache.lookupEntryAsync(
            origin,
            id,
            nowMs: currentTime.millisecondsSinceEpoch,
          );
          expect(neg, isNotNull, reason: 'work $id should be negative-cached');
          expect(neg!.tags, isEmpty);
          expect(neg.tagsFetched, isTrue);
        }
        expect(
          await cache.lookupEntryAsync(
            origin,
            15,
            nowMs: currentTime.millisecondsSinceEpoch,
          ),
          isNull,
        );

        // 2. Run whole-folder scan 1 hour later -> 10, 11, 12, 13, 14 are all
        // served from shared cache (0 network requests), only 15 is retried!
        requestedIds.clear();
        currentTime = currentTime.add(const Duration(hours: 1));
        final wholeSnap = await controller.captureEntireOfficialFolder(
          folderId: 1,
          folderName: 'Default',
        );
        expect(requestedIds, equals(const <int>[15]));
        expect(wholeSnap.taggedWorkIds, equals(const <int>[10, 11, 15]));
        expect(wholeSnap.untaggedWorkIds, equals(const <int>[12, 13, 14]));
        expect(wholeSnap.missingTagCount, 3);

        // Verify whole-folder scan persisted pageCount and favoriteCount for 15,
        // readable by wide discovery without extra detail fetches.
        final cached15 =
            await ComicTagCache(
              maxEntries: maxUnifiedComicTagCacheEntries,
            ).lookupEntryAsync(
              origin,
              15,
              nowMs: currentTime.millisecondsSinceEpoch,
            );
        expect(cached15?.pageCount, 18);
        expect(cached15?.favoriteCount, 9);
      },
    );

    test(
      'debounced SQLite last_access_at updates protect hot rows from LRU eviction',
      () async {
        final root = await createTempRoot('sqlite_lru_touch_');
        await initStorage(root: root.path);
        const origin = 'https://www.wnacg.buzz';
        const t0 = 1700000000000;

        final cache = ComicTagCache(
          maxEntries: 5,
          touchDebounce: const Duration(minutes: 15),
        );
        await cache.putMetadataBatch(
          origin,
          <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
            1: (tags: const <String>['Hot'], pageCount: 20, favoriteCount: 1),
            2: (tags: const <String>['Cold2'], pageCount: 20, favoriteCount: 1),
            3: (tags: const <String>['Cold3'], pageCount: 20, favoriteCount: 1),
            4: (tags: const <String>['Cold4'], pageCount: 20, favoriteCount: 1),
            5: (tags: const <String>['Cold5'], pageCount: 20, favoriteCount: 1),
          },
          nowMs: t0,
        );

        // Hit within 5 minutes (inside 15m debounce window) -> no SQLite touch.
        await cache.lookupEntryAsync(
          origin,
          1,
          nowMs: t0 + const Duration(minutes: 5).inMilliseconds,
        );
        await cache.load();
        var row1 = (await readRecommendTagCacheRowsByOriginAndWorkIds(
          origin,
          const <int>[1],
        )).first;
        expect(row1.lastAccessAt, t0);

        // Hit after 20 minutes (past 15m debounce window) -> updates last_access_at.
        final tTouch = t0 + const Duration(minutes: 20).inMilliseconds;
        await cache.lookupEntryAsync(origin, 1, nowMs: tTouch);
        await cache.load();
        row1 = (await readRecommendTagCacheRowsByOriginAndWorkIds(
          origin,
          const <int>[1],
        )).first;
        expect(row1.lastAccessAt, tTouch);

        // Insert 2 new works at t0 + 10m (older than tTouch) with forcePrune:
        // hot work 1 must survive while oldest cold works 2 and 3 are evicted.
        final tInsert = t0 + const Duration(minutes: 10).inMilliseconds;
        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: origin,
              workId: 6,
              tagsJson: jsonEncode(const <String>['New6']),
              fetchedAt: tInsert,
              lastAccessAt: tInsert,
              byteSize: 80,
            ),
            RecommendTagCacheRow(
              origin: origin,
              workId: 7,
              tagsJson: jsonEncode(const <String>['New7']),
              fetchedAt: tInsert,
              lastAccessAt: tInsert,
              byteSize: 80,
            ),
          ],
          maxEntries: 5,
          maxBytes: maxComicTagCacheBytes,
          forcePrune: true,
        );

        final remainingIds = (await readAllRecommendTagCacheRows())
            .map((r) => r.workId)
            .toSet();
        expect(remainingIds, contains(1));
        expect(remainingIds, hasLength(5));
        expect(remainingIds, isNot(contains(2)));
        expect(remainingIds, isNot(contains(3)));
      },
    );

    test(
      'scheduled SQLite expired prune deletes expired rows outside RAM cache even when all RAM entries are fresh',
      () async {
        final root = await createTempRoot('sqlite_scheduled_prune_');
        await initStorage(root: root.path);
        const origin = 'https://www.wnacg.buzz';
        const t0 = 1700000000000;

        // Seed an expired 24h empty row directly in SQLite (not in RAM _lru).
        final expiredTs = t0 - const Duration(hours: 30).inMilliseconds;
        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: origin,
              workId: 999,
              tagsJson: '[]',
              fetchedAt: expiredTs,
              lastAccessAt: expiredTs,
              byteSize: 64,
            ),
          ],
          maxEntries: maxUnifiedComicTagCacheEntries,
          maxBytes: maxComicTagCacheBytes,
          forcePrune: true,
        );

        final cache = ComicTagCache(maxEntries: maxUnifiedComicTagCacheEntries);
        // First write initializes _lastPruneMs at t0 and prunes expired SQLite row 999.
        await cache.putMetadataBatch(origin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          1: (tags: <String>['Fresh1'], pageCount: 20, favoriteCount: 1),
        }, nowMs: t0);
        expect(
          await readRecommendTagCacheRowsByOriginAndWorkIds(origin, const <int>[
            999,
          ]),
          isEmpty,
        );

        // Insert another expired row directly into SQLite (outside RAM _lru).
        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: origin,
              workId: 1000,
              tagsJson: '[]',
              fetchedAt: expiredTs,
              lastAccessAt: expiredTs,
              byteSize: 64,
            ),
          ],
          maxEntries: maxUnifiedComicTagCacheEntries,
          maxBytes: maxComicTagCacheBytes,
          forcePrune: false,
        );

        // Write 10 minutes later (before 1h _expiredPruneInterval) -> row 1000 remains.
        await cache.putMetadataBatch(origin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          2: (tags: <String>['Fresh2'], pageCount: 20, favoriteCount: 1),
        }, nowMs: t0 + const Duration(minutes: 10).inMilliseconds);
        expect(
          await readRecommendTagCacheRowsByOriginAndWorkIds(origin, const <int>[
            1000,
          ]),
          hasLength(1),
        );

        // Write 65 minutes later (past 1h _expiredPruneInterval), while all RAM
        // entries (1 and 2) are still completely fresh -> SQLite row 1000 MUST be pruned.
        await cache.putMetadataBatch(origin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          3: (tags: <String>['Fresh3'], pageCount: 20, favoriteCount: 1),
        }, nowMs: t0 + const Duration(minutes: 65).inMilliseconds);
        expect(
          await readRecommendTagCacheRowsByOriginAndWorkIds(origin, const <int>[
            1000,
          ]),
          isEmpty,
        );
      },
    );

    test(
      'single-row passive writes and backfillPageCount skip full-table prune between intervals while enforcing bounds when threshold triggers',
      () async {
        final root = await createTempRoot('prune_throttle_');
        await initStorage(root: root.path);
        const origin = 'https://www.wnacg.buzz';
        const t0 = 1700000000000;

        final cache = ComicTagCache(
          maxEntries: 40,
          maxBytes: maxComicTagCacheBytes,
        );

        // First write runs initial scheduled prune (count == 1).
        await cache.putMetadataBatch(origin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          1: (tags: <String>['Tag1'], pageCount: 20, favoriteCount: 1),
        }, nowMs: t0);
        expect(debugRecommendTagCachePruneCount, 1);

        // Next 10 passive detail views + 10 reader backfills within 1 hour
        // must NOT trigger _pruneRecommendTagCacheInTxn.
        for (var i = 2; i <= 11; i++) {
          await cache.putMetadataBatch(
            origin,
            <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              i: (tags: <String>['Tag$i'], pageCount: 20, favoriteCount: 1),
            },
            nowMs: t0 + i * 1000,
          );
        }
        for (var i = 12; i <= 21; i++) {
          await cache.backfillPageCount(origin, i, 24, nowMs: t0 + i * 1000);
        }
        expect(debugRecommendTagCachePruneCount, 1);

        // Continue writing past threshold (32) and past maxEntries (40):
        // prune triggers and enforces maxEntries == 40.
        for (var i = 22; i <= 65; i++) {
          await cache.putMetadataBatch(
            origin,
            <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
              i: (tags: <String>['Tag$i'], pageCount: 20, favoriteCount: 1),
            },
            nowMs: t0 + i * 1000,
          );
        }
        expect(debugRecommendTagCachePruneCount, greaterThan(1));
        final allRows = await readAllRecommendTagCacheRows();
        expect(allRows.length, lessThanOrEqualTo(40));
      },
    );

    test(
      'view_log works stay pinned past 14-day TTL and LRU pruning and load via allowExpiredNonEmpty',
      () async {
        final root = await createTempRoot('sqlite_view_log_pin_');
        await initStorage(root: root.path);
        const origin = 'https://www.wnacg.buzz';
        const t0 = 1700000000000;
        final tAfter30Days = t0 + const Duration(days: 30).inMilliseconds;

        // Record work 101 in view_log so it is pinned.
        await db.insert('view_log', <String, Object?>{
          'comic_id': 101,
          'title': 'Pinned History Comic',
          'cover': '',
          'favourite_id': 0,
          'last_page': 20,
          'viewed_at': t0,
        });

        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: origin,
              workId: 101,
              tagsJson: jsonEncode(const <String>['PinnedTag', 'LongTerm']),
              pageCount: 48,
              fetchedAt: t0,
              lastAccessAt: t0,
              byteSize: 120,
            ),
            RecommendTagCacheRow(
              origin: origin,
              workId: 102,
              tagsJson: jsonEncode(const <String>['UnpinnedTag']),
              pageCount: 24,
              fetchedAt: t0,
              lastAccessAt: t0,
              byteSize: 120,
            ),
          ],
          maxEntries: 10,
          maxBytes: 1024 * 1024,
          forcePrune: true,
        );

        // 1) TTL pruning past 14 days deletes unpinned 102 but keeps pinned 101.
        await deleteExpiredRecommendTagCacheRows(
          nonEmptyCutoffMs:
              tAfter30Days - defaultComicTagCacheTtl.inMilliseconds,
          emptyCutoffMs:
              tAfter30Days - defaultEmptyComicTagCacheTtl.inMilliseconds,
        );
        final afterTtl = await readAllRecommendTagCacheRows();
        expect(afterTtl.map((r) => r.workId).toSet(), <int>{101});

        // 2) LRU pruning above cap evicts unpinned rows while keeping pinned 101.
        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            for (var id = 200; id < 210; id++)
              RecommendTagCacheRow(
                origin: origin,
                workId: id,
                tagsJson: jsonEncode(<String>['Unpinned$id']),
                pageCount: 20,
                fetchedAt: tAfter30Days + id,
                lastAccessAt: tAfter30Days + id,
                byteSize: 100,
              ),
          ],
          maxEntries: 5,
          maxBytes: 1024 * 1024,
          forcePrune: true,
        );
        final afterPrune = await readAllRecommendTagCacheRows();
        // Unpinned rows have their own maxEntries=5 quota alongside pinned 101.
        expect(afterPrune.length, 6);
        expect(afterPrune.map((r) => r.workId), contains(101));

        // 3) Normal lookup rejects expired 101, while allowExpiredNonEmpty
        // returns pinned tags and pageCount.
        final cache = ComicTagCache(maxEntries: 50);
        final normalHits = await cache.lookupEntryBatchAsync(
          origin,
          const <int>[101],
          nowMs: tAfter30Days,
        );
        expect(normalHits[101], isNull);

        final pinnedHits = await cache.lookupEntryBatchAsync(
          origin,
          const <int>[101],
          nowMs: tAfter30Days,
          allowExpiredNonEmpty: true,
        );
        expect(pinnedHits[101]?.tags, const <String>['PinnedTag', 'LongTerm']);
        expect(pinnedHits[101]?.pageCount, 48);
      },
    );

    test(
      'backfillPageCount on a new mirror does not shadow cross-mirror tagsFetched=true row in lookupEntryBatchAsync',
      () async {
        final root = await createTempRoot('sqlite_backfill_shadow_');
        await initStorage(root: root.path);
        const mirrorA = 'https://mirror-a.example';
        const mirrorB = 'https://mirror-b.example';
        const t0 = 1700000000000;

        final cache = ComicTagCache(maxEntries: 100);
        await cache.putMetadataBatch(mirrorA, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          701: (
            tags: <String>['CrossMirrorA', 'CrossMirrorB'],
            pageCount: null,
            favoriteCount: 12,
          ),
        }, nowMs: t0);

        // Reader opens work 701 on mirrorB and backfills pageCount only
        // (tagsFetched: false).
        await cache.backfillPageCount(mirrorB, 701, 64, nowMs: t0 + 1000);

        final hits = await cache.lookupEntryBatchAsync(mirrorB, const <int>[
          701,
        ], nowMs: t0 + 2000);
        final merged = hits[701];
        expect(merged, isNotNull);
        expect(merged!.tagsFetched, isTrue);
        expect(merged.tags, const <String>['CrossMirrorA', 'CrossMirrorB']);
        expect(merged.pageCount, 64);
        expect(merged.favoriteCount, 12);
      },
    );

    test(
      'resuming folder scan with _FolderPageResumeCache hit hydrates SQLite tags beyond 512-entry LRU without redundant fetches',
      () async {
        final root = await createTempRoot('sqlite_resume_hydrate_');
        await initStorage(root: root.path);
        const origin = 'https://www.wnacg.buzz';
        final now = DateTime.utc(2026, 6, 1, 12);

        final cache = ComicTagCache(maxEntries: maxUnifiedComicTagCacheEntries);
        // Seed 600 works into SQLite so work 1 is evicted from the 512-entry
        // in-memory _lru while remaining in SQLite.
        await cache.putMetadataBatch(
          origin,
          <int, ({List<String> tags, int? pageCount, int? favoriteCount})>{
            for (var id = 1; id <= 600; id++)
              id: (tags: <String>['Tag_$id'], pageCount: 20, favoriteCount: 1),
          },
          nowMs: now.millisecondsSinceEpoch,
        );
        expect(
          cache.lookupEntry(origin, 1, nowMs: now.millisecondsSinceEpoch),
          isNull,
        );

        var metadataFetches = 0;
        var pageFetches = 0;
        var cancelFirstRun = false;
        var firstRunTriggeredCancel = false;
        final source = _ResumeCountingFolderSource(
          pages: <int, FetchComicResult>{
            1: FetchComicResult(
              comics: <ComicSimple>[
                ComicSimple(
                  id: 1,
                  cover: '',
                  title: 'CachedSQLite1',
                  favouriteId: 1,
                ),
                ComicSimple(
                  id: 999,
                  cover: '',
                  title: 'Uncached999',
                  favouriteId: 2,
                ),
              ],
              currentPage: 1,
              maxPage: 1,
            ),
          },
          onFetchPage: (_) => pageFetches++,
          comicInfoLoader: (id) async {
            metadataFetches++;
            if (id == 999 && !firstRunTriggeredCancel) {
              firstRunTriggeredCancel = true;
              cancelFirstRun = true;
              throw Exception('cancelled mid-scan');
            }
            return ComicInfoResult(
              comicInfo: ComicInfo(
                labels: const <String>[],
                tags: <String>['Fetched_$id'],
                description: '',
                pageCount: 16,
                favoriteCount: 3,
              ),
              uploader: const Uploader(name: ''),
            );
          },
        );

        host_config.host = origin;
        final store = RecommendStore(
          kv: _MemoryKv(),
          scopeProvider: () => 'resume-user',
          nowMs: () => now.millisecondsSinceEpoch,
        );
        final controller = TagRecommendController(
          store: store,
          localDataSource: _EmptyLocalDataSource(),
          folderSource: source,
          tagCache: cache,
          now: () => now,
        );
        await controller.setEnabled(true);

        // First scan populates _FolderPageResumeCache for page 1, then cancels
        // on uncached work 999 so the resume cache stays warm.
        await expectLater(
          controller.captureEntireOfficialFolder(
            folderId: 5,
            folderName: 'Resume Folder',
            fetchMissingTags: true,
            cancelled: () => cancelFirstRun,
          ),
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(pageFetches, 1);

        // Evict work 1 from in-memory _lru again before resuming.
        await cache.load(force: true);
        expect(
          cache.lookupEntry(origin, 1, nowMs: now.millisecondsSinceEpoch),
          isNull,
        );

        final fetchesBeforeResume = metadataFetches;
        await controller.captureEntireOfficialFolder(
          folderId: 5,
          folderName: 'Resume Folder',
          fetchMissingTags: true,
        );
        // Page 1 was served from _FolderPageResumeCache (still 1 page fetch),
        // and only uncached work 999 triggered a metadata fetch (work 1 was
        // hydrated from SQLite via lookupEntryBatchAsync).
        expect(pageFetches, 1);
        expect(metadataFetches - fetchesBeforeResume, 1);
      },
    );

    test(
      'backfillPageCountBatch preserves existing tags, favoriteCount, and positive pageCount, hydrates cold-LRU and cross-mirror rows, populates missing entries, and runs one upsert transaction per batch',
      () async {
        final root = await createTempRoot('backfill_batch_');
        await initStorage(root: root.path);
        const mirrorA = 'https://mirror-a.example';
        const mirrorB = 'https://mirror-b.example';
        const t0 = 1700000000000;

        final cache = ComicTagCache(maxEntries: maxUnifiedComicTagCacheEntries);
        // 801: active origin already has tags, favoriteCount, and positive pageCount=32.
        // 802: active origin has tags and favoriteCount=19, but pageCount=null.
        await cache.putMetadataBatch(mirrorB, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          801: (
            tags: <String>['Existing801'],
            pageCount: 32,
            favoriteCount: 55,
          ),
          802: (tags: <String>['Cold802'], pageCount: null, favoriteCount: 19),
        }, nowMs: t0);
        // 803: cross-mirror (mirrorA) has tags and favoriteCount=7, pageCount=null.
        await cache.putMetadataBatch(mirrorA, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          803: (
            tags: <String>['CrossMirror803'],
            pageCount: null,
            favoriteCount: 7,
          ),
        }, nowMs: t0);

        // Use a fresh cold-LRU cache instance so 801/802/803 must be read from SQLite.
        final coldCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        final upsertsBefore = debugRecommendTagCacheUpsertCount;
        await coldCache.backfillPageCountBatch(mirrorB, const <int, int>{
          801: 99, // Must keep existing 32.
          802: 40, // Must fill 40 while keeping Cold802 + favoriteCount=19.
          803: 28, // Must inherit CrossMirror803 + favoriteCount=7 and fill 28.
          804: 52, // Missing everywhere -> tagsFetched=false, pageCount=52.
          805: 0, // Non-positive pageCount -> ignored.
          -1: 12, // Non-positive workId -> ignored.
        }, nowMs: t0 + 1000);

        expect(debugRecommendTagCacheUpsertCount - upsertsBefore, 1);

        final verifier = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        final hits = await verifier.lookupEntryBatchAsync(mirrorB, const <int>[
          801,
          802,
          803,
          804,
          805,
        ], nowMs: t0 + 2000);
        expect(hits[801]?.tags, equals(const <String>['Existing801']));
        expect(hits[801]?.pageCount, 32);
        expect(hits[801]?.favoriteCount, 55);
        expect(hits[801]?.tagsFetched, isTrue);

        expect(hits[802]?.tags, equals(const <String>['Cold802']));
        expect(hits[802]?.pageCount, 40);
        expect(hits[802]?.favoriteCount, 19);
        expect(hits[802]?.tagsFetched, isTrue);

        expect(hits[803]?.tags, equals(const <String>['CrossMirror803']));
        expect(hits[803]?.pageCount, 28);
        expect(hits[803]?.favoriteCount, 7);
        expect(hits[803]?.tagsFetched, isTrue);

        expect(hits[804]?.tags, isEmpty);
        expect(hits[804]?.pageCount, 52);
        expect(hits[804]?.tagsFetched, isFalse);
        expect(hits[805], isNull);

        // Re-running backfillPageCountBatch when all active-origin entries
        // already have positive pageCount performs zero SQLite upserts.
        final upsertsBeforeNoop = debugRecommendTagCacheUpsertCount;
        await coldCache.backfillPageCountBatch(mirrorB, const <int, int>{
          801: 100,
          802: 100,
          803: 100,
          804: 100,
        }, nowMs: t0 + 3000);
        expect(debugRecommendTagCacheUpsertCount - upsertsBeforeNoop, 0);
      },
    );
  });

  group('Mirror write deduplication, fetched_at index, and single-query lookups', () {
    test(
      'putMetadataBatch and backfillPageCount delete superseded mirror rows leaving one row per work_id',
      () async {
        final root = await createTempRoot('mirror_write_dedup_');
        await initStorage(root: root.path);
        const mirrorA = 'https://www.wnacg.buzz';
        const mirrorB = 'https://www.wnacg.site';
        const t0 = 1700000000000;

        await saveViewInfo(_comic(501, title: 'Pinned 501'), initialRank: 1);
        await saveViewInfo(_comic(502, title: 'Pinned 502'), initialRank: 1);

        final cache = ComicTagCache(maxEntries: maxUnifiedComicTagCacheEntries);
        await cache.putMetadataBatch(mirrorA, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          501: (tags: <String>['纯爱'], pageCount: 24, favoriteCount: 10),
          502: (tags: <String>['全彩'], pageCount: null, favoriteCount: 5),
        }, nowMs: t0);

        // Switching to mirrorB and writing metadata must replace mirrorA's row.
        await cache.putMetadataBatch(mirrorB, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          501: (tags: <String>['纯爱', '单行本'], pageCount: 24, favoriteCount: 12),
        }, nowMs: t0 + 5000);

        // Backfilling pageCount on mirrorB must promote tags and replace mirrorA's row.
        await cache.backfillPageCount(mirrorB, 502, 36, nowMs: t0 + 6000);

        final rows501 = await readRecommendTagCacheRowsByWorkIds(const <int>[
          501,
        ]);
        expect(rows501, hasLength(1));
        expect(rows501.single.origin, mirrorB);
        expect(jsonDecode(rows501.single.tagsJson), const <String>[
          '纯爱',
          '单行本',
        ]);

        final rows502 = await readRecommendTagCacheRowsByWorkIds(const <int>[
          502,
        ]);
        expect(rows502, hasLength(1));
        expect(rows502.single.origin, mirrorB);
        expect(rows502.single.pageCount, 36);
        expect(jsonDecode(rows502.single.tagsJson), const <String>['全彩']);
      },
    );

    test(
      'pruning collapses pre-existing duplicate work_id rows to newest tagged copy before pinning caps',
      () async {
        final root = await createTempRoot('prune_dedup_collapse_');
        await initStorage(root: root.path);
        const mirrorA = 'https://www.wnacg.buzz';
        const mirrorB = 'https://www.wnacg.site';
        const mirrorC = 'https://www.wnacg.org';
        const t0 = 1700000000000;

        await saveViewInfo(_comic(601, title: 'Pinned 601'), initialRank: 1);
        await saveViewInfo(_comic(602, title: 'Pinned 602'), initialRank: 1);

        // Seed legacy pre-existing duplicate rows directly via raw SQL.
        await db.insert(recommendTagCacheTable, <String, Object?>{
          'origin': mirrorA,
          'work_id': 601,
          'tags_json': jsonEncode(const <String>['旧标签']),
          'page_count': 20,
          'favorite_count': 1,
          'fetched_at': t0 - 2000,
          'last_access_at': t0 - 2000,
          'byte_size': 80,
        });
        await db.insert(recommendTagCacheTable, <String, Object?>{
          'origin': mirrorB,
          'work_id': 601,
          'tags_json': jsonEncode(const <String>['新标签']),
          'page_count': 22,
          'favorite_count': 2,
          'fetched_at': t0 - 1000,
          'last_access_at': t0 - 1000,
          'byte_size': 80,
        });
        await db.insert(recommendTagCacheTable, <String, Object?>{
          'origin': mirrorC,
          'work_id': 601,
          'tags_json': 'null',
          'page_count': 30,
          'favorite_count': null,
          'fetched_at': t0,
          'last_access_at': t0,
          'byte_size': 60,
        });
        await db.insert(recommendTagCacheTable, <String, Object?>{
          'origin': mirrorA,
          'work_id': 602,
          'tags_json': jsonEncode(const <String>['保留标签']),
          'page_count': 18,
          'favorite_count': 3,
          'fetched_at': t0 - 3000,
          'last_access_at': t0 - 3000,
          'byte_size': 80,
        });
        await db.insert(recommendTagCacheTable, <String, Object?>{
          'origin': mirrorB,
          'work_id': 602,
          'tags_json': 'null',
          'page_count': 18,
          'favorite_count': null,
          'fetched_at': t0 - 500,
          'last_access_at': t0 - 500,
          'byte_size': 60,
        });

        // Trigger pruning with an unrelated work write so dedup collapses 601 & 602.
        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: mirrorB,
              workId: 603,
              tagsJson: jsonEncode(const <String>['未固定']),
              fetchedAt: t0 + 1000,
              lastAccessAt: t0 + 1000,
              byteSize: 80,
            ),
          ],
          maxEntries: 3,
          maxBytes: maxComicTagCacheBytes,
          forcePrune: true,
        );

        final allRows = await readAllRecommendTagCacheRows();
        // After collapsing 5 duplicate rows into 2 + 1 new row = 3 rows,
        // unpinned work 603 fits within maxEntries=3 without being crowded out.
        expect(allRows, hasLength(3));
        final byWorkId = <int, RecommendTagCacheRow>{
          for (final row in allRows) row.workId: row,
        };
        expect(byWorkId.keys, containsAll(const <int>[601, 602, 603]));
        expect(byWorkId[601]?.origin, mirrorB);
        expect(jsonDecode(byWorkId[601]!.tagsJson), const <String>['新标签']);
        expect(byWorkId[602]?.origin, mirrorA);
        expect(jsonDecode(byWorkId[602]!.tagsJson), const <String>['保留标签']);
      },
    );

    test(
      'deleteExpiredRecommendTagCacheRows uses idx_recommend_tag_cache_fetched_at and preserves pinned view_log rows',
      () async {
        final root = await createTempRoot('fetched_at_index_');
        await initStorage(root: root.path);
        const origin = 'https://www.wnacg.buzz';
        const t0 = 1700000000000;

        final planRows = await db.rawQuery(
          'EXPLAIN QUERY PLAN DELETE FROM $recommendTagCacheTable '
          "WHERE fetched_at <= ? AND ("
          "(tags_json IN ('[]', 'null') AND (page_count IS NULL OR page_count <= 0) AND fetched_at <= ?) OR "
          "((tags_json NOT IN ('[]', 'null') OR (page_count IS NOT NULL AND page_count > 0)) AND fetched_at <= ? "
          "AND NOT EXISTS (SELECT 1 FROM view_log WHERE view_log.comic_id = $recommendTagCacheTable.work_id)))",
          const <Object?>[t0, t0, t0 - 1000],
        );
        final planText = planRows
            .map((r) => r.values.map((v) => '$v').join(' '))
            .join('\n')
            .toUpperCase();
        expect(planText, contains('IDX_RECOMMEND_TAG_CACHE_FETCHED_AT'));
        expect(
          planText,
          isNot(contains('SCAN $recommendTagCacheTable'.toUpperCase())),
        );

        await saveViewInfo(_comic(701, title: 'Pinned 701'), initialRank: 1);
        await upsertRecommendTagCacheRows(
          <RecommendTagCacheRow>[
            RecommendTagCacheRow(
              origin: origin,
              workId: 701,
              tagsJson: jsonEncode(const <String>['Pinned']),
              pageCount: 20,
              fetchedAt: t0 - const Duration(days: 30).inMilliseconds,
              lastAccessAt: t0 - const Duration(days: 30).inMilliseconds,
              byteSize: 80,
            ),
            RecommendTagCacheRow(
              origin: origin,
              workId: 702,
              tagsJson: jsonEncode(const <String>['ExpiredUnpinned']),
              pageCount: 20,
              fetchedAt: t0 - const Duration(days: 30).inMilliseconds,
              lastAccessAt: t0 - const Duration(days: 30).inMilliseconds,
              byteSize: 80,
            ),
            RecommendTagCacheRow(
              origin: origin,
              workId: 703,
              tagsJson: '[]',
              fetchedAt: t0 - const Duration(hours: 30).inMilliseconds,
              lastAccessAt: t0 - const Duration(hours: 30).inMilliseconds,
              byteSize: 60,
            ),
            RecommendTagCacheRow(
              origin: origin,
              workId: 704,
              tagsJson: jsonEncode(const <String>['Fresh']),
              fetchedAt: t0 - const Duration(hours: 2).inMilliseconds,
              lastAccessAt: t0 - const Duration(hours: 2).inMilliseconds,
              byteSize: 80,
            ),
          ],
          maxEntries: maxUnifiedComicTagCacheEntries,
          maxBytes: maxComicTagCacheBytes,
          forcePrune: false,
        );

        final deleted = await deleteExpiredRecommendTagCacheRows(
          nonEmptyCutoffMs: t0 - defaultComicTagCacheTtl.inMilliseconds,
          emptyCutoffMs: t0 - defaultEmptyComicTagCacheTtl.inMilliseconds,
        );
        expect(deleted, 2);

        final remainingIds = (await readAllRecommendTagCacheRows())
            .map((r) => r.workId)
            .toSet();
        expect(remainingIds, const <int>{701, 704});
      },
    );

    test(
      'cold lookupEntryBatchAsync, putMetadataBatch, and backfillPageCount issue one SQLite query per batch and prefer active origin',
      () async {
        final root = await createTempRoot('single_query_batch_');
        await initStorage(root: root.path);
        const mirrorA = 'https://www.wnacg.buzz';
        const mirrorB = 'https://www.wnacg.site';
        const t0 = 1700000000000;

        // Seed both an active-origin row and a newer cross-mirror row for 801
        // directly in SQLite to verify active-origin preference in one query.
        await db.insert(recommendTagCacheTable, <String, Object?>{
          'origin': mirrorA,
          'work_id': 801,
          'tags_json': jsonEncode(const <String>['ActiveA']),
          'page_count': 24,
          'favorite_count': 7,
          'fetched_at': t0 - 2000,
          'last_access_at': t0 - 2000,
          'byte_size': 80,
        });
        await db.insert(recommendTagCacheTable, <String, Object?>{
          'origin': mirrorB,
          'work_id': 801,
          'tags_json': jsonEncode(const <String>['MirrorB']),
          'page_count': 28,
          'favorite_count': 9,
          'fetched_at': t0 - 1000,
          'last_access_at': t0 - 1000,
          'byte_size': 80,
        });
        await db.insert(recommendTagCacheTable, <String, Object?>{
          'origin': mirrorB,
          'work_id': 802,
          'tags_json': jsonEncode(const <String>['FallbackB']),
          'page_count': 32,
          'favorite_count': 11,
          'fetched_at': t0 - 1000,
          'last_access_at': t0 - 1000,
          'byte_size': 80,
        });

        final coldLookupCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        resetDebugRecommendTagCacheQueryCount();
        final hits = await coldLookupCache.lookupEntryBatchAsync(
          mirrorA,
          const <int>[801, 802, 803],
          nowMs: t0,
        );
        expect(debugRecommendTagCacheQueryCount, 1);
        expect(hits[801]?.tags, const <String>['ActiveA']);
        expect(hits[801]?.pageCount, 24);
        expect(hits[802]?.tags, const <String>['FallbackB']);
        expect(hits[802]?.pageCount, 32);
        expect(hits[803], isNull);

        // Cold putMetadataBatch omitting pageCount issues one SQLite query.
        final coldWriterCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        resetDebugRecommendTagCacheQueryCount();
        await coldWriterCache.putMetadataBatch(mirrorA, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          802: (
            tags: <String>['UpdatedOnA'],
            pageCount: null,
            favoriteCount: null,
          ),
        }, nowMs: t0 + 1000);
        expect(debugRecommendTagCacheQueryCount, 1);
        expect(
          coldWriterCache
              .lookupEntry(mirrorA, 802, nowMs: t0 + 1000)
              ?.pageCount,
          32,
        );

        // Cold backfillPageCount issues one SQLite query.
        final coldBackfillCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        resetDebugRecommendTagCacheQueryCount();
        await coldBackfillCache.backfillPageCount(
          mirrorA,
          804,
          40,
          nowMs: t0 + 2000,
        );
        expect(debugRecommendTagCacheQueryCount, 1);
        expect(
          coldBackfillCache
              .lookupEntry(mirrorA, 804, nowMs: t0 + 2000)
              ?.pageCount,
          40,
        );
      },
    );
  });

  group(
    'Partitioned eviction budgets, epoch-guarded hot reads, and negative fallback tracking',
    () {
      test(
        'pruning preserves all 100 unpinned discovery rows when 4500 pinned view_log rows exist and enforces hardMaxEntries cap',
        () async {
          final root = await createTempRoot('partitioned_eviction_');
          await initStorage(root: root.path);
          const origin = 'https://www.wnacg.buzz';
          const t0 = 1700000000000;

          // Insert 4,500 pinned view_log rows and their tag cache rows.
          await db.transaction((txn) async {
            final batch = txn.batch();
            for (var id = 1; id <= 4500; id++) {
              batch.insert('view_log', <String, Object?>{
                'comic_id': id,
                'title': 'Pinned $id',
                'cover': '',
                'favourite_id': 0,
                'last_page': 10,
                'viewed_at': t0 + id,
              });
              batch.insert(recommendTagCacheTable, <String, Object?>{
                'origin': origin,
                'work_id': id,
                'tags_json': '["Pinned"]',
                'page_count': 20,
                'favorite_count': 1,
                'fetched_at': t0 + id,
                'last_access_at': t0 + id,
                'byte_size': 64,
              });
            }
            await batch.commit(noResult: true);
          });

          // Insert 100 unpinned discovery rows and trigger pruning with the
          // shared 4,000-entry unpinned budget (hardMaxEntries = 16,000).
          final unpinnedRows = <RecommendTagCacheRow>[
            for (var id = 10001; id <= 10100; id++)
              RecommendTagCacheRow(
                origin: origin,
                workId: id,
                tagsJson: '["Discovery"]',
                pageCount: 24,
                favoriteCount: 5,
                fetchedAt: t0 + id,
                lastAccessAt: t0 + id,
                byteSize: 64,
              ),
          ];
          await upsertRecommendTagCacheRows(
            unpinnedRows,
            maxEntries: maxUnifiedComicTagCacheEntries,
            maxBytes: maxComicTagCacheBytes,
            forcePrune: true,
          );

          final remaining = await readAllRecommendTagCacheRows();
          final remainingIds = remaining.map((r) => r.workId).toSet();
          final remainingUnpinned = remainingIds
              .where((id) => id >= 10001 && id <= 10100)
              .length;
          final remainingPinned = remainingIds
              .where((id) => id >= 1 && id <= 4500)
              .length;
          expect(remainingUnpinned, 100);
          expect(remainingPinned, 4500);
          expect(
            remaining.length,
            lessThanOrEqualTo(maxUnifiedComicTagCacheEntries * 4),
          );

          // Also verify the second pass enforces hardMaxEntries (maxEntries * 4)
          // when total rows exceed 4x the budget.
          await upsertRecommendTagCacheRows(
            <RecommendTagCacheRow>[
              RecommendTagCacheRow(
                origin: origin,
                workId: 10101,
                tagsJson: '["NewestDiscovery"]',
                pageCount: 24,
                favoriteCount: 5,
                fetchedAt: t0 + 20000,
                lastAccessAt: t0 + 20000,
                byteSize: 64,
              ),
            ],
            maxEntries: 500,
            maxBytes: maxComicTagCacheBytes,
            forcePrune: true,
          );
          final afterHardCap = await readAllRecommendTagCacheRows();
          expect(afterHardCap.length, 2000); // hardMaxEntries = 500 * 4
          final afterHardCapIds = afterHardCap.map((r) => r.workId).toSet();
          expect(
            afterHardCapIds.where((id) => id >= 10001 && id <= 10101).length,
            101,
          );
        },
      );

      test(
        'epoch-guarded lookupEntryBatchAsync does not overwrite concurrent putMetadataBatch or resurrect removeWork and clear',
        () async {
          final root = await createTempRoot('epoch_guard_concurrency_');
          await initStorage(root: root.path);
          const origin = 'https://www.wnacg.buzz';
          const t0 = 1700000000000;

          final cache = ComicTagCache(
            maxEntries: maxUnifiedComicTagCacheEntries,
          );
          await cache.putMetadataBatch(origin, const <
            int,
            ({List<String> tags, int? pageCount, int? favoriteCount})
          >{
            101: (tags: <String>['Old101'], pageCount: 20, favoriteCount: 1),
            102: (tags: <String>['Old102'], pageCount: 22, favoriteCount: 2),
            103: (tags: <String>['Keep103'], pageCount: 24, favoriteCount: 3),
          }, nowMs: t0);

          // Evict in-memory _lru so lookupEntryBatchAsync must query SQLite.
          await cache.load(force: true);
          expect(cache.length, 0);

          // 1) Suspend lookup during SQLite read while putMetadataBatch(101)
          //    and removeWork(102) execute; untouched 103 should still fill.
          final readEntered = Completer<void>();
          final releaseRead = Completer<void>();
          debugOnAfterRecommendTagCacheRead = (_) async {
            if (!readEntered.isCompleted) {
              readEntered.complete();
            }
            await releaseRead.future;
          };

          final lookupFuture = cache.lookupEntryBatchAsync(origin, const <int>[
            101,
            102,
            103,
          ], nowMs: t0 + 1000);
          await readEntered.future;

          await cache.putMetadataBatch(origin, const <
            int,
            ({List<String> tags, int? pageCount, int? favoriteCount})
          >{
            101: (tags: <String>['Fresh101'], pageCount: 99, favoriteCount: 9),
          }, nowMs: t0 + 2000);
          await cache.removeWork(102);
          // Cross the mutation bookkeeping limit while the read is suspended.
          await cache.removeWorks(List<int>.generate(4097, (i) => 10000 + i));

          releaseRead.complete();
          final result = await lookupFuture;
          debugOnAfterRecommendTagCacheRead = null;

          // _lru must retain Fresh101, NOT resurrect 102, and hydrate 103.
          expect(
            cache.lookupEntry(origin, 101, nowMs: t0 + 2000)?.tags,
            equals(const <String>['Fresh101']),
          );
          expect(
            cache.lookupEntry(origin, 101, nowMs: t0 + 2000)?.pageCount,
            99,
          );
          expect(cache.lookupEntry(origin, 102, nowMs: t0 + 2000), isNull);
          expect(
            cache.lookupEntry(origin, 103, nowMs: t0 + 2000)?.tags,
            equals(const <String>['Keep103']),
          );
          expect(result[101]?.tags, equals(const <String>['Fresh101']));
          expect(result[102], isNull);
          expect(result[103]?.tags, equals(const <String>['Keep103']));

          // 2) Suspend lookup during SQLite read while clear() executes.
          await cache.load(force: true);
          final clearReadEntered = Completer<void>();
          final clearReleaseRead = Completer<void>();
          debugOnAfterRecommendTagCacheRead = (_) async {
            if (!clearReadEntered.isCompleted) {
              clearReadEntered.complete();
            }
            await clearReleaseRead.future;
          };

          final clearLookupFuture = cache.lookupEntryBatchAsync(
            origin,
            const <int>[101, 103],
            nowMs: t0 + 3000,
          );
          await clearReadEntered.future;
          await cache.clear();
          clearReleaseRead.complete();
          final clearResult = await clearLookupFuture;
          debugOnAfterRecommendTagCacheRead = null;

          expect(cache.length, 0);
          expect(cache.lookupEntry(origin, 101, nowMs: t0 + 3000), isNull);
          expect(cache.lookupEntry(origin, 103, nowMs: t0 + 3000), isNull);
          expect(clearResult, isEmpty);
        },
      );

      test(
        'hot backfillPageCount entries skip repeated SQLite queries after negative cross-mirror check and immediately return tags once written',
        () async {
          final root = await createTempRoot('negative_cross_mirror_check_');
          await initStorage(root: root.path);
          const mirrorA = 'https://www.wnacg.buzz';
          const mirrorB = 'https://www.wnacg.site';
          const t0 = 1700000000000;

          final cache = ComicTagCache(
            maxEntries: maxUnifiedComicTagCacheEntries,
          );
          await cache.backfillPageCount(mirrorA, 901, 32, nowMs: t0);
          await cache.backfillPageCount(mirrorA, 902, 48, nowMs: t0);

          // First lookup checks SQLite once for cross-mirror tagged fallbacks
          // and records negative check flags on both hot entries.
          resetDebugRecommendTagCacheQueryCount();
          final firstHits = await cache.lookupEntryBatchAsync(
            mirrorA,
            const <int>[901, 902],
            nowMs: t0 + 1000,
          );
          expect(debugRecommendTagCacheQueryCount, 1);
          expect(firstHits[901]?.pageCount, 32);
          expect(firstHits[901]?.tagsFetched, isFalse);
          expect(firstHits[902]?.pageCount, 48);
          expect(firstHits[902]?.tagsFetched, isFalse);

          // Second lookup for the same hot entries executes ZERO SQLite queries.
          resetDebugRecommendTagCacheQueryCount();
          final secondHits = await cache.lookupEntryBatchAsync(
            mirrorA,
            const <int>[901, 902],
            nowMs: t0 + 2000,
          );
          expect(debugRecommendTagCacheQueryCount, 0);
          expect(secondHits[901]?.pageCount, 32);
          expect(secondHits[901]?.tagsFetched, isFalse);
          expect(secondHits[902]?.pageCount, 48);
          expect(secondHits[902]?.tagsFetched, isFalse);

          // Writing tagged metadata on the same origin immediately returns the
          // new tags on subsequent lookups (preserving pageCount).
          await cache.putMetadataBatch(mirrorA, const <
            int,
            ({List<String> tags, int? pageCount, int? favoriteCount})
          >{
            901: (
              tags: <String>['纯爱', '单行本'],
              pageCount: null,
              favoriteCount: 12,
            ),
          }, nowMs: t0 + 3000);
          resetDebugRecommendTagCacheQueryCount();
          final afterSameOriginWrite = await cache.lookupEntryBatchAsync(
            mirrorA,
            const <int>[901, 902],
            nowMs: t0 + 4000,
          );
          expect(debugRecommendTagCacheQueryCount, 0);
          expect(
            afterSameOriginWrite[901]?.tags,
            equals(const <String>['纯爱', '单行本']),
          );
          expect(afterSameOriginWrite[901]?.tagsFetched, isTrue);
          expect(afterSameOriginWrite[901]?.pageCount, 32);
          expect(afterSameOriginWrite[902]?.tagsFetched, isFalse);

          // Writing tagged metadata on a DIFFERENT mirror clears the negative
          // check flag for work 902 so mirrorA immediately resolves the tags.
          await cache.putMetadataBatch(mirrorB, const <
            int,
            ({List<String> tags, int? pageCount, int? favoriteCount})
          >{
            902: (tags: <String>['全彩'], pageCount: null, favoriteCount: 7),
          }, nowMs: t0 + 5000);
          final afterCrossMirrorWrite = await cache.lookupEntryBatchAsync(
            mirrorA,
            const <int>[902],
            nowMs: t0 + 6000,
          );
          expect(
            afterCrossMirrorWrite[902]?.tags,
            equals(const <String>['全彩']),
          );
          expect(afterCrossMirrorWrite[902]?.tagsFetched, isTrue);
          expect(afterCrossMirrorWrite[902]?.pageCount, 48);
        },
      );
    },
  );

  group('Preserve expired non-empty entries in tag cache writes', () {
    test(
      'SQLite backfillPageCount, backfillPageCountBatch, and putMetadataBatch preserve expired non-empty metadata while expired empty rows still backfill',
      () async {
        final root = await createTempRoot('expired_non_empty_sqlite_');
        await initStorage(root: root.path);
        const mirrorA = 'https://www.wnacg.buzz';
        const mirrorB = 'https://www.wnacg.site';
        const t0 = 1700000000000;
        final tExpired = t0 + const Duration(days: 20).inMilliseconds;

        // Seed rows older than 14 days in SQLite.
        final writer = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        await writer.putMetadataBatch(mirrorA, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          // 1: expired tagged row with positive pageCount & favoriteCount
          1: (tags: <String>['纯爱', '全彩'], pageCount: 32, favoriteCount: 88),
          // 2: expired tagged row missing pageCount
          2: (tags: <String>['单行本'], pageCount: null, favoriteCount: 45),
          // 3: expired empty row (older than 24h emptyTtl)
          3: (tags: <String>[], pageCount: null, favoriteCount: null),
          // 4: expired tagged row for backfillPageCountBatch (has pageCount)
          4: (tags: <String>['校园'], pageCount: 24, favoriteCount: 19),
          // 5: expired tagged row for backfillPageCountBatch (missing pageCount)
          5: (tags: <String>['治愈'], pageCount: null, favoriteCount: 27),
          // 6: expired empty row for backfillPageCountBatch
          6: (tags: <String>[], pageCount: null, favoriteCount: null),
          // 7: expired tagged row for putMetadataBatch count preservation (cold)
          7: (tags: <String>['旧标签'], pageCount: 50, favoriteCount: 120),
          // 8: expired tagged row for putMetadataBatch count preservation (hot)
          8: (tags: <String>['热旧标签'], pageCount: 64, favoriteCount: 210),
        }, nowMs: t0);
        await writer.putMetadataBatch(mirrorB, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          // 9: cross-mirror expired row for backfillPageCount
          9: (tags: <String>['跨镜单条'], pageCount: null, favoriteCount: 33),
          // 10: cross-mirror expired row for backfillPageCountBatch
          10: (tags: <String>['跨镜批量'], pageCount: 40, favoriteCount: 55),
          // 11: cross-mirror expired row for putMetadataBatch
          11: (tags: <String>['跨镜刷新'], pageCount: 72, favoriteCount: 99),
        }, nowMs: t0);

        // 1) Cold SQLite backfillPageCount on expired rows.
        final coldCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        await coldCache.backfillPageCount(mirrorA, 1, 99, nowMs: tExpired);
        await coldCache.backfillPageCount(mirrorA, 2, 28, nowMs: tExpired);
        await coldCache.backfillPageCount(mirrorA, 3, 16, nowMs: tExpired);
        await coldCache.backfillPageCount(mirrorA, 9, 44, nowMs: tExpired);

        // Verify persisted SQLite rows directly.
        final row1 = (await readRecommendTagCacheRowsByOriginAndWorkIds(
          mirrorA,
          const <int>[1],
        )).single;
        expect(jsonDecode(row1.tagsJson), equals(const <String>['纯爱', '全彩']));
        expect(row1.pageCount, 32);
        expect(row1.favoriteCount, 88);
        expect(row1.fetchedAt, t0);

        final row2 = (await readRecommendTagCacheRowsByOriginAndWorkIds(
          mirrorA,
          const <int>[2],
        )).single;
        expect(jsonDecode(row2.tagsJson), equals(const <String>['单行本']));
        expect(row2.pageCount, 28);
        expect(row2.favoriteCount, 45);
        expect(row2.fetchedAt, t0);

        final row3 = (await readRecommendTagCacheRowsByOriginAndWorkIds(
          mirrorA,
          const <int>[3],
        )).single;
        expect(row3.tagsJson, 'null');
        expect(row3.pageCount, 16);
        expect(row3.fetchedAt, tExpired);

        final row9 = (await readRecommendTagCacheRowsByOriginAndWorkIds(
          mirrorA,
          const <int>[9],
        )).single;
        expect(jsonDecode(row9.tagsJson), equals(const <String>['跨镜单条']));
        expect(row9.pageCount, 44);
        expect(row9.favoriteCount, 33);
        expect(row9.fetchedAt, t0);

        // Also verify hot LRU backfillPageCount on expired row 1 does not erase it.
        await writer.backfillPageCount(mirrorA, 1, 101, nowMs: tExpired + 1000);
        final hot1 = writer.lookupEntry(
          mirrorA,
          1,
          nowMs: tExpired + 1000,
          allowExpiredNonEmpty: true,
        );
        expect(hot1?.tags, equals(const <String>['纯爱', '全彩']));
        expect(hot1?.pageCount, 32);
        expect(hot1?.favoriteCount, 88);
        expect(hot1?.fetchedAtMs, t0);

        // 2) Cold SQLite backfillPageCountBatch on expired rows.
        final batchCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        await batchCache.backfillPageCountBatch(mirrorA, const <int, int>{
          4: 99,
          5: 30,
          6: 18,
          10: 12,
        }, nowMs: tExpired);

        final batchRows = {
          for (final row in await readRecommendTagCacheRowsByOriginAndWorkIds(
            mirrorA,
            const <int>[4, 5, 6, 10],
          ))
            row.workId: row,
        };
        expect(
          jsonDecode(batchRows[4]!.tagsJson),
          equals(const <String>['校园']),
        );
        expect(batchRows[4]!.pageCount, 24);
        expect(batchRows[4]!.favoriteCount, 19);
        expect(batchRows[4]!.fetchedAt, t0);

        expect(
          jsonDecode(batchRows[5]!.tagsJson),
          equals(const <String>['治愈']),
        );
        expect(batchRows[5]!.pageCount, 30);
        expect(batchRows[5]!.favoriteCount, 27);
        expect(batchRows[5]!.fetchedAt, t0);

        expect(batchRows[6]!.tagsJson, 'null');
        expect(batchRows[6]!.pageCount, 18);
        expect(batchRows[6]!.fetchedAt, tExpired);

        expect(
          jsonDecode(batchRows[10]!.tagsJson),
          equals(const <String>['跨镜批量']),
        );
        expect(batchRows[10]!.pageCount, 40);
        expect(batchRows[10]!.favoriteCount, 55);
        expect(batchRows[10]!.fetchedAt, t0);

        // 3) putMetadataBatch omitting counts preserves counts from expired
        //    non-empty SQLite rows (same-origin and cross-mirror) and hot LRU.
        final refreshCache = ComicTagCache(
          maxEntries: maxUnifiedComicTagCacheEntries,
        );
        await refreshCache.putMetadataBatch(mirrorA, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          7: (tags: <String>['新标签7'], pageCount: null, favoriteCount: null),
          11: (tags: <String>['新标签11'], pageCount: null, favoriteCount: null),
        }, nowMs: tExpired);

        final refreshed7 = await refreshCache.lookupEntryAsync(
          mirrorA,
          7,
          nowMs: tExpired,
        );
        expect(refreshed7?.tags, equals(const <String>['新标签7']));
        expect(refreshed7?.pageCount, 50);
        expect(refreshed7?.favoriteCount, 120);
        expect(refreshed7?.fetchedAtMs, tExpired);

        final refreshed11 = await refreshCache.lookupEntryAsync(
          mirrorA,
          11,
          nowMs: tExpired,
        );
        expect(refreshed11?.tags, equals(const <String>['新标签11']));
        expect(refreshed11?.pageCount, 72);
        expect(refreshed11?.favoriteCount, 99);
        expect(refreshed11?.fetchedAtMs, tExpired);

        // Hot LRU putMetadataBatch (within prune interval so _lru retains 8).
        await writer.putMetadataBatch(mirrorA, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          8: (tags: <String>['新标签8'], pageCount: null, favoriteCount: null),
        }, nowMs: tExpired);
        final refreshed8 = writer.lookupEntry(mirrorA, 8, nowMs: tExpired);
        expect(refreshed8?.tags, equals(const <String>['新标签8']));
        expect(refreshed8?.pageCount, 64);
        expect(refreshed8?.favoriteCount, 210);
        expect(refreshed8?.fetchedAtMs, tExpired);
      },
    );

    test(
      'KV/LRU backfillPageCount, backfillPageCountBatch, and putMetadataBatch preserve expired non-empty entries and original fetchedAtMs',
      () async {
        final kv = _MemoryKv();
        const mirrorA = 'https://www.wnacg.buzz';
        const mirrorB = 'https://www.wnacg.site';
        const t0 = 1700000000000;
        final tExpired = t0 + const Duration(days: 20).inMilliseconds;

        final cache = ComicTagCache(kv: kv);
        await cache.load();
        await cache.putMetadataBatch(mirrorA, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          1: (tags: <String>['纯爱'], pageCount: 32, favoriteCount: 88),
          2: (tags: <String>['单行本'], pageCount: null, favoriteCount: 45),
          3: (tags: <String>[], pageCount: null, favoriteCount: null),
          4: (tags: <String>['校园'], pageCount: 24, favoriteCount: 19),
          5: (tags: <String>['治愈'], pageCount: null, favoriteCount: 27),
          6: (tags: <String>[], pageCount: null, favoriteCount: null),
          7: (tags: <String>['旧标签'], pageCount: 50, favoriteCount: 120),
        }, nowMs: t0);
        await cache.putMetadataBatch(mirrorB, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          9: (tags: <String>['跨镜单条'], pageCount: null, favoriteCount: 33),
          10: (tags: <String>['跨镜批量'], pageCount: 40, favoriteCount: 55),
          11: (tags: <String>['跨镜刷新'], pageCount: 72, favoriteCount: 99),
        }, nowMs: t0);

        // 1) backfillPageCount on expired LRU entries.
        await cache.backfillPageCount(mirrorA, 1, 99, nowMs: tExpired);
        await cache.backfillPageCount(mirrorA, 2, 28, nowMs: tExpired);
        await cache.backfillPageCount(mirrorA, 3, 16, nowMs: tExpired);
        await cache.backfillPageCount(mirrorA, 9, 44, nowMs: tExpired);

        final e1 = cache.lookupEntry(
          mirrorA,
          1,
          nowMs: tExpired,
          allowExpiredNonEmpty: true,
        );
        expect(e1?.tags, equals(const <String>['纯爱']));
        expect(e1?.pageCount, 32);
        expect(e1?.favoriteCount, 88);
        expect(e1?.fetchedAtMs, t0);
        expect(e1?.tagsFetched, isTrue);

        final e2 = cache.lookupEntry(
          mirrorA,
          2,
          nowMs: tExpired,
          allowExpiredNonEmpty: true,
        );
        expect(e2?.tags, equals(const <String>['单行本']));
        expect(e2?.pageCount, 28);
        expect(e2?.favoriteCount, 45);
        expect(e2?.fetchedAtMs, t0);
        expect(e2?.tagsFetched, isTrue);

        final e3 = cache.lookupEntry(mirrorA, 3, nowMs: tExpired);
        expect(e3?.tags, isEmpty);
        expect(e3?.pageCount, 16);
        expect(e3?.fetchedAtMs, tExpired);
        expect(e3?.tagsFetched, isFalse);

        final e9 = cache.lookupEntry(
          mirrorA,
          9,
          nowMs: tExpired,
          allowExpiredNonEmpty: true,
        );
        expect(e9?.tags, equals(const <String>['跨镜单条']));
        expect(e9?.pageCount, 44);
        expect(e9?.favoriteCount, 33);
        expect(e9?.fetchedAtMs, t0);
        expect(e9?.tagsFetched, isTrue);

        // 2) backfillPageCountBatch on expired LRU entries.
        await cache.backfillPageCountBatch(mirrorA, const <int, int>{
          4: 99,
          5: 30,
          6: 18,
          10: 12,
        }, nowMs: tExpired);

        final e4 = cache.lookupEntry(
          mirrorA,
          4,
          nowMs: tExpired,
          allowExpiredNonEmpty: true,
        );
        expect(e4?.tags, equals(const <String>['校园']));
        expect(e4?.pageCount, 24);
        expect(e4?.favoriteCount, 19);
        expect(e4?.fetchedAtMs, t0);

        final e5 = cache.lookupEntry(
          mirrorA,
          5,
          nowMs: tExpired,
          allowExpiredNonEmpty: true,
        );
        expect(e5?.tags, equals(const <String>['治愈']));
        expect(e5?.pageCount, 30);
        expect(e5?.favoriteCount, 27);
        expect(e5?.fetchedAtMs, t0);

        final e6 = cache.lookupEntry(mirrorA, 6, nowMs: tExpired);
        expect(e6?.tags, isEmpty);
        expect(e6?.pageCount, 18);
        expect(e6?.fetchedAtMs, tExpired);
        expect(e6?.tagsFetched, isFalse);

        final e10 = cache.lookupEntry(
          mirrorA,
          10,
          nowMs: tExpired,
          allowExpiredNonEmpty: true,
        );
        expect(e10?.tags, equals(const <String>['跨镜批量']));
        expect(e10?.pageCount, 40);
        expect(e10?.favoriteCount, 55);
        expect(e10?.fetchedAtMs, t0);

        // 3) putMetadataBatch omitting counts preserves counts from expired
        //    non-empty LRU entries (same-origin and cross-mirror) even when
        //    expiry pruning triggers on the write.
        await cache.putMetadataBatch(mirrorA, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          7: (tags: <String>['新标签7'], pageCount: null, favoriteCount: null),
          11: (tags: <String>['新标签11'], pageCount: null, favoriteCount: null),
        }, nowMs: tExpired);

        final e7 = cache.lookupEntry(mirrorA, 7, nowMs: tExpired);
        expect(e7?.tags, equals(const <String>['新标签7']));
        expect(e7?.pageCount, 50);
        expect(e7?.favoriteCount, 120);
        expect(e7?.fetchedAtMs, tExpired);

        final e11 = cache.lookupEntry(mirrorA, 11, nowMs: tExpired);
        expect(e11?.tags, equals(const <String>['新标签11']));
        expect(e11?.pageCount, 72);
        expect(e11?.favoriteCount, 99);
        expect(e11?.fetchedAtMs, tExpired);
      },
    );
  });
}

class _ResumeCountingFolderSource extends _FakeAccountFolderSource {
  final void Function(int page) onFetchPage;

  _ResumeCountingFolderSource({
    required super.pages,
    required super.comicInfoLoader,
    required this.onFetchPage,
  });

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    onFetchPage(page);
    return super.fetchFolderPage(folderId, page);
  }
}
