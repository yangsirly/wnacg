import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart'
    show downloadStatusFailed, downloadStatusPending, downloadStatusSuccess;
import 'package:wnacg/backend/history.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/discover/discover_filter.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/discovery_mixer.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/wide_detail_enrichment.dart';
import 'package:wnacg/lab/recommend/wide_discovery_rank.dart';
import 'package:wnacg/lab/recommend/wide_discovery_session.dart';
import 'package:wnacg/lab/recommend/wide_feed_gate.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';

const String _testOrigin = 'https://example.test';

class _MemoryKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String> read(String key) async => values[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}

class _FakeLocalDataSource implements RecommendLocalDataSource {
  _FakeLocalDataSource(this.dataset);

  RecommendLocalDataset dataset;

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = 500,
    int downloadLimit = 500,
  }) async => dataset;
}

ComicSimple _comic(int id, {String title = ''}) => ComicSimple(
  id: id,
  title: title.isEmpty ? 'Comic #$id' : title,
  cover: '',
  favouriteId: 0,
);

TagPreferenceProfile _profile({
  Map<String, double> scores = const <String, double>{},
  Set<String> excludedTags = const <String>{},
}) {
  return const TagRecommendationEngine().buildProfile(
    importedTagWeights: scores,
    excludedTags: excludedTags,
  );
}

ShelfItem _shelfItem({
  required int id,
  List<String> downloadTags = const <String>[],
  int? lastPage,
  int? viewedAtMs,
  ShelfDownloadState downloadState = ShelfDownloadState.none,
  int pageCount = 0,
  int downloadUpdatedAtMs = 0,
}) {
  final history = (lastPage != null || viewedAtMs != null)
      ? ShelfHistoryRecord(
          comicId: id,
          title: 'Work $id',
          cover: '',
          lastPage: lastPage ?? 0,
          viewedAt: viewedAtMs ?? 1700000000000,
        )
      : null;
  final download = downloadState != ShelfDownloadState.none
      ? ShelfDownloadRecord(
          id: id,
          host: _testOrigin,
          cover: '',
          title: 'Work $id',
          status: downloadState == ShelfDownloadState.completed
              ? downloadStatusSuccess
              : downloadState == ShelfDownloadState.failed
              ? downloadStatusFailed
              : downloadStatusPending,
          coverDownload: true,
          fetchedInfo: true,
          fetchPage: pageCount > 0,
          pageCount: pageCount,
          pageDown: downloadState == ShelfDownloadState.completed
              ? pageCount
              : 0,
          deleting: false,
          coverPath: '',
          tags: downloadTags,
          createdAt: downloadUpdatedAtMs,
          updatedAt: downloadUpdatedAtMs,
        )
      : null;
  final classification = classifyShelfSignals(
    history: history,
    download: download,
  );
  return ShelfItem(
    comicId: id,
    title: 'Work $id',
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: download,
    marker: ShelfMarker.empty,
    readingState: classification.readingState,
    downloadState: classification.downloadState,
    classificationBasis: classification.basis,
  );
}

RecommendLocalDataset _emptyDataset() => RecommendLocalDataset(
  taggedWorks: const <RecommendLocalWork>[],
  untaggedLocalCount: 0,
  taggedHistoryCount: 0,
  untaggedHistoryCount: 0,
);

void main() {
  group('Passive ComicTagCache capture, backfill, and clear', () {
    test(
      'preserves pageCount & favoriteCount, backfills pageCount, and removes/clears cleanly',
      () async {
        final kv = _MemoryKv();
        const nowMs = 1700000000000;
        final cache = ComicTagCache(kv: kv);
        await cache.load();

        await cache.putMetadataBatch(_testOrigin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          101: (tags: <String>['纯爱', '全彩'], pageCount: 24, favoriteCount: 320),
        }, nowMs: nowMs);
        final hit101 = cache.lookupEntry(_testOrigin, 101, nowMs: nowMs);
        expect(hit101?.tags, equals(const <String>['纯爱', '全彩']));
        expect(hit101?.pageCount, 24);
        expect(hit101?.favoriteCount, 320);

        // Tag-only update preserves previously captured pageCount & favoriteCount.
        await cache.putMetadataBatch(_testOrigin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          101: (
            tags: <String>['纯爱', '汉化'],
            pageCount: null,
            favoriteCount: null,
          ),
        }, nowMs: nowMs + 100);
        final updated101 = cache.lookupEntry(
          _testOrigin,
          101,
          nowMs: nowMs + 100,
        );
        expect(updated101?.tags, equals(const <String>['纯爱', '汉化']));
        expect(updated101?.pageCount, 24);
        expect(updated101?.favoriteCount, 320);

        // Backfill pageCount on an uncached work (e.g. opened directly in reader).
        await cache.backfillPageCount(_testOrigin, 202, 40, nowMs: nowMs + 200);
        final hit202 = cache.lookupEntry(_testOrigin, 202, nowMs: nowMs + 200);
        expect(hit202?.pageCount, 40);
        expect(hit202?.tags, isEmpty);

        // Reload from KV in a fresh cache instance (cold restart simulation).
        final reloaded = ComicTagCache(kv: kv);
        await reloaded.load();
        final r101 = reloaded.lookupEntry(
          _testOrigin,
          101,
          nowMs: nowMs + 1000,
        );
        final r202 = reloaded.lookupEntry(
          _testOrigin,
          202,
          nowMs: nowMs + 1000,
        );
        expect(r101?.tags, equals(const <String>['纯爱', '汉化']));
        expect(r101?.pageCount, 24);
        expect(r202?.pageCount, 40);

        // Single-work removal and full clear.
        await reloaded.removeWork(101);
        expect(
          reloaded.lookupEntry(_testOrigin, 101, nowMs: nowMs + 1000),
          isNull,
        );
        expect(
          reloaded
              .lookupEntry(_testOrigin, 202, nowMs: nowMs + 1000)
              ?.pageCount,
          40,
        );

        await reloaded.clear();
        expect(reloaded.length, 0);
        final afterClear = ComicTagCache(kv: kv);
        await afterClear.load();
        expect(afterClear.length, 0);
      },
    );
  });

  group('Implicit signals from online reads & completed unread downloads', () {
    test(
      'joins ComicTagCache for online reads and emits half-read & finished strengths',
      () {
        const nowMs = 1700000000000;
        final now = DateTime.fromMillisecondsSinceEpoch(nowMs);
        final items = <ShelfItem>[
          // Online read at 50% (10/20), no local download tags.
          _shelfItem(id: 501, lastPage: 10, viewedAtMs: nowMs),
          // Online read at 95% (19/20), no local download tags.
          _shelfItem(id: 502, lastPage: 19, viewedAtMs: nowMs),
          // Online read with no cached tags.
          _shelfItem(id: 503, lastPage: 5, viewedAtMs: nowMs),
        ];

        final withoutCache = buildRecommendLocalDataset(items);
        expect(withoutCache.taggedHistoryCount, 0);
        expect(withoutCache.untaggedHistoryCount, 3);

        final withCache = buildRecommendLocalDataset(
          items,
          cachedMetadataById: <int, ComicTagCacheEntry>{
            501: ComicTagCacheEntry(
              tags: const <String>['halfTag'],
              fetchedAtMs: nowMs,
              pageCount: 20,
            ),
            502: ComicTagCacheEntry(
              tags: const <String>['doneTag'],
              fetchedAtMs: nowMs,
              pageCount: 20,
            ),
          },
        );
        expect(withCache.taggedHistoryCount, 2);
        expect(withCache.untaggedHistoryCount, 1);

        final records = <TagReadingRecord>[
          ...withCache.taggedWorks
              .map((w) => w.toEngineReadingRecord())
              .whereType<TagReadingRecord>(),
          TagReadingRecord(
            workId: 599,
            tags: const <String>['openTag'],
            lastPage: 0,
            totalPages: null,
            isFinished: false,
            viewedAt: now,
          ),
        ];
        const engine = TagRecommendationEngine();
        final profile = engine.buildProfile(
          readingHistory: records,
          referenceTime: now,
        );

        final openedScore =
            profile.tagAffinities[profile.tagKey('opentag')]?.score ?? 0.0;
        final halfScore =
            profile.tagAffinities[profile.tagKey('halftag')]?.score ?? 0.0;
        final doneScore =
            profile.tagAffinities[profile.tagKey('donetag')]?.score ?? 0.0;
        expect(openedScore, greaterThan(0.0));
        expect(halfScore, greaterThan(openedScore));
        expect(doneScore, greaterThan(halfScore));
        double sat(double raw) => raw / (1.0 + raw);
        expect(
          halfScore / openedScore,
          closeTo(
            sat(engine.config.implicitHalfReadStrength) /
                sat(engine.config.implicitOpenedStrength),
            1e-6,
          ),
        );
        expect(
          doneScore / openedScore,
          closeTo(
            sat(engine.config.implicitFinishedStrength) /
                sat(engine.config.implicitOpenedStrength),
            1e-6,
          ),
        );
      },
    );

    test(
      'completed unread download emits bounded positive signal <= implicitHalfReadStrength without fabricating lastPage',
      () {
        const nowMs = 1700000000000;
        final now = DateTime.fromMillisecondsSinceEpoch(nowMs);
        final items = <ShelfItem>[
          _shelfItem(
            id: 601,
            downloadTags: const <String>['dlTag'],
            downloadState: ShelfDownloadState.completed,
            pageCount: 30,
            downloadUpdatedAtMs: nowMs,
          ),
          // Incomplete download must NOT emit an implicit record.
          _shelfItem(
            id: 602,
            downloadTags: const <String>['failedTag'],
            downloadState: ShelfDownloadState.failed,
            pageCount: 30,
            downloadUpdatedAtMs: nowMs,
          ),
        ];

        final dataset = buildRecommendLocalDataset(items);
        final records = dataset.taggedWorks
            .map((w) => w.toEngineReadingRecord())
            .whereType<TagReadingRecord>()
            .toList();
        expect(records.length, 1);
        final record = records.first;
        expect(record.workId, 601);
        expect(record.lastPage, 0);
        expect(record.isFinished, isFalse);

        const engine = TagRecommendationEngine();
        final profile = engine.buildProfile(
          readingHistory: records,
          referenceTime: now,
        );
        final dlScore =
            profile.tagAffinities[profile.tagKey('dltag')]?.score ?? 0.0;
        expect(dlScore, greaterThan(0.0));
        expect(
          dlScore,
          lessThanOrEqualTo(engine.config.implicitHalfReadStrength),
        );
        expect(profile.tagAffinities[profile.tagKey('failedtag')], isNull);
      },
    );

    test(
      'per-style includeImplicitHistory defaults true for default, false for named styles, persists, and clearAndDisable clears ComicTagCache',
      () async {
        final kv = _MemoryKv();
        const nowMs = 1700000000000;
        final tagCache = ComicTagCache(kv: kv);
        await tagCache.load();
        await tagCache.putMetadataBatch(_testOrigin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          701: (
            tags: <String>['implicitOnly'],
            pageCount: 20,
            favoriteCount: null,
          ),
        }, nowMs: nowMs);

        final dataset = buildRecommendLocalDataset(
          <ShelfItem>[_shelfItem(id: 701, lastPage: 18, viewedAtMs: nowMs)],
          cachedMetadataById: <int, ComicTagCacheEntry>{
            701: ComicTagCacheEntry(
              tags: const <String>['implicitOnly'],
              fetchedAtMs: nowMs,
              pageCount: 20,
            ),
          },
        );

        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => nowMs),
          localDataSource: _FakeLocalDataSource(dataset),
          tagCache: tagCache,
          now: () => DateTime.fromMillisecondsSinceEpoch(nowMs),
        );

        await controller.setEnabled(true);
        // Default style includes implicit history by default.
        expect(controller.snapshot.stored.includeImplicitHistory, isTrue);
        final defaultProfile = controller.snapshot.ranking?.profile;
        expect(
          (defaultProfile == null
                  ? null
                  : defaultProfile
                        .tagAffinities[defaultProfile.tagKey('implicitonly')]
                        ?.score) ??
              0.0,
          greaterThan(0.0),
        );

        // Named style defaults includeImplicitHistory to false.
        await controller.createStyle('NamedStyle');
        expect(controller.snapshot.stored.includeImplicitHistory, isFalse);
        final namedProfile = controller.snapshot.ranking?.profile;
        expect(
          namedProfile == null
              ? null
              : namedProfile.tagAffinities[namedProfile.tagKey('implicitonly')],
          isNull,
        );

        // Opting in on named style feeds implicit records and persists across reload.
        await controller.setIncludeImplicitHistory(true);
        expect(controller.snapshot.stored.includeImplicitHistory, isTrue);
        final optedInProfile = controller.snapshot.ranking?.profile;
        expect(
          (optedInProfile == null
                  ? null
                  : optedInProfile
                        .tagAffinities[optedInProfile.tagKey('implicitonly')]
                        ?.score) ??
              0.0,
          greaterThan(0.0),
        );

        final reloadedStore = RecommendStore(kv: kv, nowMs: () => nowMs + 100);
        final reloaded = (await reloadedStore.inspectState()).state;
        expect(reloaded.activeStyleId, isNot(recommendDefaultStyleId));
        expect(reloaded.includeImplicitHistory, isTrue);

        // clearAndDisable clears ComicTagCache entries as well.
        await controller.clearAndDisable();
        expect(tagCache.length, 0);
      },
    );
  });

  group('SQLite unbounded view_log exclusion & history clear cache cleanup', () {
    final tempDirs = <Directory>[];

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

    test(
      'excludes >500 viewed works via lightweight ID-only view_log query without 500-item cap',
      () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_rec_excl_');
        tempDirs.add(dir);
        await initStorage(root: dir.path);

        final batch = db.batch();
        const totalViewed = 620;
        for (var i = 1; i <= totalViewed; i++) {
          batch.insert('view_log', <String, Object?>{
            'comic_id': i,
            'title': 'Comic $i',
            'cover': '',
            'last_page': 1,
            'viewed_at': 1700000000000 + i,
          });
        }
        // Row with viewed_at == 0 should not be treated as viewed.
        batch.insert('view_log', <String, Object?>{
          'comic_id': 99999,
          'title': 'Unviewed',
          'cover': '',
          'last_page': 0,
          'viewed_at': 0,
        });
        await batch.commit(noResult: true);

        final repo = SqliteShelfRepository();
        final allViewed = await repo.loadAllViewedComicIds();
        expect(allViewed.length, totalViewed);
        expect(allViewed, contains(1)); // oldest row beyond 500 cap
        expect(allViewed, contains(620));
        expect(allViewed, isNot(contains(99999)));

        final dataSource = ShelfBackedRecommendLocalDataSource(
          shelfRepository: repo,
          tagCache: ComicTagCache(kv: _MemoryKv()),
          siteOriginProvider: () => _testOrigin,
        );
        final dataset = await dataSource.loadTaggedLocalData(historyLimit: 500);
        // Even though historyLimit is 500, knownWorkIds contains all 620 viewed IDs.
        expect(dataset.knownWorkIds.length, greaterThanOrEqualTo(totalViewed));
        expect(dataset.knownWorkIds, contains(1));
        expect(dataset.knownWorkIds, contains(620));

        final excluded = collectKnownExcludedWorkIds(
          RecommendViewSnapshot(
            stored: const RecommendStoredState(enabled: true),
            dataset: dataset,
            ranking: null,
            rankedItems: const <RecommendRankedEntry>[],
            activeFolderMatchedCount: 0,
            totalFolderMissingTagCount: 0,
            storageIssue: null,
          ),
        );
        expect(excluded, contains(1));
        expect(excluded, contains(620));
      },
    );

    test(
      'clearHistoryById and clearHistory remove view_log rows while preserving warm ComicTagCache entries',
      () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_rec_hist_');
        tempDirs.add(dir);
        await initStorage(root: dir.path);
        const nowMs = 1700000000000;

        await saveViewInfo(_comic(801, title: 'A'), initialRank: 5);
        await saveViewInfo(_comic(802, title: 'B'), initialRank: 10);

        await sharedComicTagCache.load(force: true);
        await sharedComicTagCache.putMetadataBatch(_testOrigin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          801: (tags: <String>['a'], pageCount: 10, favoriteCount: null),
          802: (tags: <String>['b'], pageCount: 20, favoriteCount: null),
        }, nowMs: nowMs);
        expect(
          sharedComicTagCache.lookup(_testOrigin, 801, nowMs: nowMs),
          equals(const <String>['a']),
        );
        expect(
          sharedComicTagCache.lookup(_testOrigin, 802, nowMs: nowMs),
          equals(const <String>['b']),
        );

        await clearHistoryById(801);
        expect(await hasViewLog(801), isFalse);
        expect(await hasViewLog(802), isTrue);
        expect(
          sharedComicTagCache.lookup(_testOrigin, 801, nowMs: nowMs),
          equals(const <String>['a']),
        );
        expect(
          sharedComicTagCache.lookup(_testOrigin, 802, nowMs: nowMs),
          equals(const <String>['b']),
        );

        await clearHistory();
        expect(await hasViewLog(802), isFalse);
        expect(
          sharedComicTagCache.lookup(_testOrigin, 801, nowMs: nowMs),
          equals(const <String>['a']),
        );
        expect(
          sharedComicTagCache.lookup(_testOrigin, 802, nowMs: nowMs),
          equals(const <String>['b']),
        );
      },
    );
  });

  group('Persisted untagged online favorites (untaggedWorkIds / uids)', () {
    test(
      'persists bounded positive IDs only, excludes across restarts, clears on reset, and rejects corrupt uids',
      () async {
        final kv = _MemoryKv();
        const nowMs = 1700000000000;
        final store = RecommendStore(kv: kv, nowMs: () => nowMs);
        await store.setEnabled(true);
        await store.saveFolderSnapshot(
          const RecommendFolderSnapshot(
            folderId: 7,
            folderName: '我的收藏',
            taggedWorkIds: <int>[100],
            untaggedWorkIds: <int>[9003, 9001, 9002, 9001],
            missingTagCount: 3,
            fetchedPages: 1,
            maxPage: 1,
            capturedAtMs: nowMs,
          ),
        );

        final raw = kv.values[labTagRecommendPropertyKey]!;
        final decoded = jsonDecode(raw) as Map<String, Object?>;
        final folderJson = decoded['folder']! as Map<String, Object?>;
        expect(folderJson['uids'], equals(const <int>[9001, 9002, 9003]));

        // Survives reload and is excluded by collectKnownExcludedWorkIds.
        final reloaded = (await RecommendStore(
          kv: kv,
          nowMs: () => nowMs,
        ).inspectState()).state;
        expect(
          reloaded.folderSnapshot?.untaggedWorkIds,
          equals(const <int>[9001, 9002, 9003]),
        );
        final excluded = collectKnownExcludedWorkIds(
          RecommendViewSnapshot(
            stored: reloaded,
            dataset: _emptyDataset(),
            ranking: null,
            rankedItems: const <RecommendRankedEntry>[],
            activeFolderMatchedCount: 0,
            totalFolderMissingTagCount: 0,
            storageIssue: null,
          ),
        );
        expect(excluded, containsAll(const <int>[100, 9001, 9002, 9003]));

        // Clearing folder snapshot clears untaggedWorkIds.
        await store.clearFolderSnapshot();
        final afterClear = (await store.inspectState()).state;
        expect(afterClear.folderSnapshot, isNull);

        // Corrupt uids payload is rejected without overwriting KV.
        const corruptRaw =
            '{"v":1,"enabled":true,"folder":{"fid":7,"name":"x","ids":[100],"uids":["bad"],"miss":1,"fp":1,"mp":1,"at":1700000000000},"at":1700000000000}';
        kv.values[labTagRecommendPropertyKey] = corruptRaw;
        final corruptStore = RecommendStore(kv: kv, nowMs: () => nowMs);
        final inspection = await corruptStore.inspectState();
        expect(inspection.issue, isA<RecommendStorageException>());
        await expectLater(
          () => corruptStore.setEnabled(true),
          throwsA(isA<RecommendStorageException>()),
        );
        expect(kv.values[labTagRecommendPropertyKey], corruptRaw);
      },
    );
  });

  group('Shared strict local feed gate across rank, session, and enrichment', () {
    test(
      'rankWidePicks rejects neutral, negative, excluded, and sub-threshold pageCount works without backfill',
      () {
        final profile = _profile(
          scores: const <String, double>{'good': 1.5, 'bad': -2.0},
          excludedTags: const <String>{'blocked'},
        );
        final picks = rankWidePicks(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'good': <ComicSimple>[
              _comic(1), // good, 12 pages -> KEEP
              _comic(2), // good, 2 pages -> DROP (< 4)
              _comic(3), // excluded ID -> DROP
            ],
            'bad': <ComicSimple>[_comic(4)], // negative score -> DROP
            'neutral': <ComicSimple>[_comic(5)], // score 0.0 -> DROP
            'blocked': <ComicSimple>[_comic(6)], // excluded tag -> DROP
          },
          excludedIds: const <int>{3},
          seenIds: const <int>{},
          deeperIds: const <int>{},
          resolvedPageCountById: const <int, int>{1: 12, 2: 2},
          minPageCount: defaultWideMinPageCount,
          limit: 10,
        );
        expect(picks.map((p) => p.comic.id).toList(), equals(const <int>[1]));

        // Clean empty state when all candidates fail gate.
        final empty = rankWidePicks(
          profile: profile,
          byTag: <String, List<ComicSimple>>{
            'bad': <ComicSimple>[_comic(4)],
            'neutral': <ComicSimple>[_comic(5)],
          },
          excludedIds: const <int>{},
          seenIds: const <int>{},
          deeperIds: const <int>{},
          limit: 10,
        );
        expect(empty, isEmpty);
      },
    );

    test(
      'WideDiscoverySession.fromRerankedPicks drops excluded tags & low-page works without re-appending',
      () async {
        final profile = _profile(
          scores: const <String, double>{'alpha': 1.2, 'beta': 1.0},
        );
        final session = WideDiscoverySession(profile: profile, seed: 7);
        await session.load(
          (tag, page) async => FetchComicResult(
            comics: tag == 'alpha'
                ? <ComicSimple>[_comic(11), _comic(12)]
                : <ComicSimple>[_comic(21)],
            currentPage: page,
            maxPage: 1,
          ),
          excludedIds: const <int>{},
          isCurrent: () => true,
        );
        expect(
          session.picks.map((p) => p.comic.id),
          containsAll(<int>[11, 12, 21]),
        );

        // Exclude 'alpha' in updated profile via fromRerankedPicks: 11 & 12 must NOT be re-appended.
        final updatedProfile = _profile(
          scores: const <String, double>{'beta': 1.0},
          excludedTags: const <String>{'alpha'},
        );
        final rerankedSession = WideDiscoverySession.fromRerankedPicks(
          profile: updatedProfile,
          previousPicks: session.picks,
          excludedIds: const <int>{},
          hardExcludedIds: const <int>{},
          resolvedPageCountById: const <int, int>{21: 16},
        );
        expect(
          rerankedSession.picks.map((p) => p.comic.id).toList(),
          equals(<int>[21]),
        );

        // fromRerankedPicks drops sub-threshold page count work (21 has 3 pages < 4).
        final filtered = WideDiscoverySession.fromRerankedPicks(
          profile: updatedProfile,
          previousPicks: rerankedSession.picks,
          excludedIds: const <int>{},
          hardExcludedIds: const <int>{},
          resolvedPageCountById: const <int, int>{21: 3},
        );
        expect(filtered.picks, isEmpty);
      },
    );

    test(
      'enrichAndRerankDiscoveryPicks enables filterLowScore by default and drops neutral, negative, and short works cleanly',
      () async {
        final profile = _profile(
          scores: const <String, double>{'good': 1.5, 'bad': -2.5},
          excludedTags: const <String>{'blocked'},
        );
        final coarse = <DiscoveryPick>[
          DiscoveryPick(
            comic: _comic(1),
            matchedTags: const <String>['good'],
            score: 1.5,
          ),
          DiscoveryPick(
            comic: _comic(2),
            matchedTags: const <String>['good'],
            score: 1.5,
          ),
          DiscoveryPick(
            comic: _comic(3),
            matchedTags: const <String>['good'],
            score: 1.5,
          ),
          DiscoveryPick(
            comic: _comic(4),
            matchedTags: const <String>['good'],
            score: 1.5,
          ),
          DiscoveryPick(
            comic: _comic(5),
            matchedTags: const <String>['good'],
            score: 1.5,
          ),
        ];
        final metadata = <int, ComicDetailMetadata>{
          1: const ComicDetailMetadata(tags: <String>['good'], pageCount: 20),
          2: const ComicDetailMetadata(
            tags: <String>['good'],
            pageCount: 2,
          ), // too short
          3: const ComicDetailMetadata(
            tags: <String>['good', 'bad'],
            pageCount: 20,
          ), // negative
          4: const ComicDetailMetadata(
            tags: <String>['unknown'],
            pageCount: 20,
          ), // neutral 0.0
          5: const ComicDetailMetadata(
            tags: <String>['good', 'blocked'],
            pageCount: 20,
          ), // excluded
        };

        final result = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: coarse,
          siteOrigin: _testOrigin,
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tagLoader: (id) async => metadata[id]!.tags,
          metadataLoader: (id) async => metadata[id]!,
        );

        expect(
          result.picks.map((p) => p.comic.id).toList(),
          equals(const <int>[1]),
        );
        expect(result.excludedIds, equals(const <int>{5}));
        expect(result.filteredLowScoreCount, greaterThanOrEqualTo(3));

        // Clean empty state when no candidates pass.
        final emptyResult = await enrichAndRerankDiscoveryPicks(
          profile: profile,
          coarsePicks: <DiscoveryPick>[coarse[2], coarse[3]],
          siteOrigin: _testOrigin,
          isCurrent: () => true,
          requestDelay: Duration.zero,
          allowShortDelayForTest: true,
          tagLoader: (id) async => metadata[id]!.tags,
          metadataLoader: (id) async => metadata[id]!,
        );
        expect(emptyResult.picks, isEmpty);
      },
    );
  });

  group('Discover completed filter persists across restarts via ComicTagCache', () {
    test(
      'loadDiscoverFilterMetadata falls back to ComicTagCache pageCount with zero network calls',
      () async {
        final kv = _MemoryKv();
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final cache = ComicTagCache(kv: kv);
        await cache.load();
        await cache.putMetadataBatch(_testOrigin, const <
          int,
          ({List<String> tags, int? pageCount, int? favoriteCount})
        >{
          901: (tags: <String>['a'], pageCount: 20, favoriteCount: null),
          902: (tags: <String>['b'], pageCount: 20, favoriteCount: null),
        }, nowMs: nowMs);

        // Simulate cold restart: fresh cache loaded from KV, empty in-memory detail index.
        final restartedCache = ComicTagCache(kv: kv);
        final freshIndex = DiscoverFilterMetadataIndex();
        final item901 = DiscoverLoadedItem(
          origin: _testOrigin,
          source: DiscoverSource.updates,
          channelKey: 'updates',
          channelLabel: '更新',
          page: 1,
          comic: _comic(901, title: 'Finished Online'),
        );
        final item902 = DiscoverLoadedItem(
          origin: _testOrigin,
          source: DiscoverSource.updates,
          channelKey: 'updates',
          channelLabel: '更新',
          page: 1,
          comic: _comic(902, title: 'Unfinished Online'),
        );
        final rules = DiscoverRuleSet(const <DiscoverRule>[
          DiscoverRule(
            id: 'r1',
            kind: DiscoverRuleKind.exclude,
            keyword: '已完结',
            target: DiscoverRuleTarget.completed,
          ),
        ]);

        final metadata = await loadDiscoverFilterMetadata(
          enabled: true,
          origin: _testOrigin,
          items: <DiscoverLoadedItem>[item901, item902],
          rules: rules,
          index: freshIndex,
          tagCache: restartedCache,
          readHistory: (_, _) async => const <int, DiscoverReadingEvidence>{
            901: DiscoverReadingEvidence(
              19, // 0-indexed final page of 20-page comic (>= total - 1)
              title: 'Finished Online',
              totalPages: null, // no download row
            ),
            902: DiscoverReadingEvidence(
              10,
              title: 'Unfinished Online',
              totalPages: null,
            ),
          },
        );

        expect(metadata[item901.stableKey]?.totalPages, 20);
        expect(metadata[item901.stableKey]?.completed, isTrue);
        expect(metadata[item902.stableKey]?.totalPages, 20);
        expect(metadata[item902.stableKey]?.completed, isFalse);
      },
    );
  });
}
