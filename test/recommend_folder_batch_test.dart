import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _FakeRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int readCalls = 0;
  int writeCalls = 0;
  Future<void> Function(String key, String value)? onWrite;

  @override
  Future<String> read(String key) async {
    readCalls++;
    return values[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    final hook = onWrite;
    if (hook != null) {
      await hook(key, value);
    }
    values[key] = value;
  }
}

class _FakeLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;
  final Future<void> Function()? onLoad;
  int loadCalls = 0;

  _FakeLocalDataSource(this.dataset, {this.onLoad});

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    loadCalls++;
    if (onLoad != null) {
      await onLoad!();
    }
    return dataset;
  }
}

class _FakeOfficialFolderSource implements OfficialFolderSource {
  @override
  bool isLoggedIn;

  @override
  String sessionScopeKey;

  final Future<FetchComicResult> Function(int folderId, int page) onFetchPage;

  int listCalls = 0;
  int activeFetches = 0;
  int maxConcurrentFetches = 0;
  final List<(int folderId, int page)> fetchCalls = <(int, int)>[];

  _FakeOfficialFolderSource({
    this.isLoggedIn = true,
    this.sessionScopeKey = 'https://example.invalid|success|synthetic_user',
    required this.onFetchPage,
  });

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async {
    listCalls++;
    return const <FavoritesPartitionDto>[];
  }

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    fetchCalls.add((folderId, page));
    activeFetches++;
    if (activeFetches > maxConcurrentFetches) {
      maxConcurrentFetches = activeFetches;
    }
    try {
      return await onFetchPage(folderId, page);
    } finally {
      activeFetches--;
    }
  }
}

ShelfItem _makeShelfItem({
  required int id,
  required String title,
  List<String> tags = const <String>[],
}) {
  final cls = classifyShelfSignals(history: null, download: null);
  return ShelfItem(
    comicId: id,
    title: title,
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: null,
    download: null,
    marker: tags.isEmpty
        ? ShelfMarker.empty
        : ShelfMarker(tags: tags, updatedAt: 1000),
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
}

ComicSimple _comic(int id, {String title = ''}) {
  return ComicSimple(
    id: id,
    cover: '',
    title: title.isEmpty ? '作品$id' : title,
    favouriteId: id > 0 ? id : 0,
  );
}

RecommendLocalDataset _buildDataset(Map<int, List<String>> taggedById) {
  return buildRecommendLocalDataset(<ShelfItem>[
    for (final entry in taggedById.entries)
      _makeShelfItem(
        id: entry.key,
        title: '本地作品${entry.key}',
        tags: entry.value,
      ),
  ]);
}

void main() {
  HttpOverrides? previousHttpOverrides;

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
  });

  tearDown(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  group('Preconditions, opt-in guard, and single-page compatibility', () {
    test(
      'rejects batch capture when opt-in is OFF with zero local or folder calls',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            101: const <String>['纯爱'],
          }),
        );
        final folder = _FakeOfficialFolderSource(
          isLoggedIn: true,
          onFetchPage: (_, page) async => FetchComicResult(
            comics: <ComicSimple>[_comic(101)],
            currentPage: page,
            maxPage: 1,
          ),
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700001000000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700001000000),
        );

        await expectLater(
          () => controller.captureOfficialFolderBatch(
            folderId: 42,
            folderName: '收藏夹',
            startPage: 1,
            appendToExisting: false,
          ),
          throwsStateError,
        );
        expect(local.loadCalls, 0);
        expect(folder.fetchCalls, isEmpty);
        expect(kv.writeCalls, 0);
      },
    );

    test(
      'rejects batch capture when logged out or with invalid page bounds',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            101: const <String>['纯爱'],
          }),
        );
        final folder = _FakeOfficialFolderSource(
          isLoggedIn: false,
          onFetchPage: (_, page) async => FetchComicResult(
            comics: <ComicSimple>[_comic(101)],
            currentPage: page,
            maxPage: 1,
          ),
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700001000000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700001000000),
        );
        await controller.setEnabled(true);
        final writesAfterEnable = kv.writeCalls;

        await expectLater(
          () => controller.captureOfficialFolderBatch(
            folderId: 42,
            folderName: '收藏夹',
            startPage: 0,
            appendToExisting: false,
          ),
          throwsArgumentError,
        );
        await expectLater(
          () => controller.captureOfficialFolderBatch(
            folderId: 42,
            folderName: '收藏夹',
            startPage: 1,
            appendToExisting: false,
            maxPages: 0,
          ),
          throwsArgumentError,
        );
        await expectLater(
          () => controller.captureOfficialFolderBatch(
            folderId: 42,
            folderName: '收藏夹',
            startPage: 1,
            appendToExisting: false,
          ),
          throwsA(isA<RecommendFolderNotLoggedInException>()),
        );

        expect(folder.fetchCalls, isEmpty);
        expect(kv.writeCalls, writesAfterEnable);
      },
    );

    test(
      'preserves single-page captureOfficialFolderBatch(maxPages: 1) behavior',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            201: const <String>['纯爱'],
            202: const <String>['奇幻'],
          }),
        );
        final folder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async {
            if (page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[_comic(201), _comic(9001)],
                currentPage: 1,
                maxPage: 3,
              );
            }
            return FetchComicResult(
              comics: <ComicSimple>[_comic(202), _comic(9002)],
              currentPage: page,
              maxPage: 3,
            );
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700001100000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700001100000),
        );
        await controller.setEnabled(true);

        final first = await controller.captureOfficialFolderBatch(
          folderId: 42,
          folderName: '单页目录',
          startPage: 1,
          appendToExisting: false,
          maxPages: 1,
        );
        expect(folder.fetchCalls, equals(const <(int, int)>[(42, 1)]));
        expect(first.taggedWorkIds, equals(const <int>[201]));
        expect(first.missingTagCount, 1);
        expect(first.fetchedPages, 1);
        expect(first.maxPage, 3);

        final second = await controller.captureOfficialFolderBatch(
          folderId: 42,
          folderName: '单页目录',
          startPage: 2,
          appendToExisting: true,
          maxPages: 1,
        );
        expect(folder.fetchCalls, equals(const <(int, int)>[(42, 1), (42, 2)]));
        expect(second.taggedWorkIds, equals(const <int>[201, 202]));
        expect(second.missingTagCount, 2);
        expect(second.fetchedPages, 2);
      },
    );
  });

  group('Sequential batch completion, page cap, and append', () {
    test(
      'fetches sequentially up to known end, persists atomically once, boosts tags, and leaks zero account/untagged data',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            301: const <String>['纯爱'],
            302: const <String>['奇幻'],
            303: const <String>['奇幻', '冒险'],
          }),
        );
        final folder = _FakeOfficialFolderSource(
          sessionScopeKey: 'https://secret.host|success|PRIVATE_USER',
          onFetchPage: (_, page) async {
            await Future<void>.delayed(Duration.zero);
            switch (page) {
              case 1:
                return FetchComicResult(
                  comics: <ComicSimple>[
                    _comic(9901, title: '无标签私密标题A'),
                    _comic(0),
                    _comic(-3),
                  ],
                  currentPage: 1,
                  maxPage: 3,
                );
              case 2:
                return FetchComicResult(
                  comics: <ComicSimple>[
                    _comic(302),
                    _comic(9902, title: '无标签私密标题B'),
                  ],
                  currentPage: 2,
                  maxPage: 3,
                );
              case 3:
                return FetchComicResult(
                  comics: <ComicSimple>[
                    _comic(303),
                    _comic(9903, title: '无标签私密标题C'),
                  ],
                  currentPage: 3,
                  maxPage: 3,
                );
              default:
                throw StateError('Unexpected page $page');
            }
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700002000000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700002000000),
        );
        await controller.setEnabled(true);
        final writesBefore = kv.writeCalls;
        var notifyCount = 0;
        controller.addListener(() => notifyCount++);

        final progress = <(int, int)>[];
        final snap = await controller.captureOfficialFolderBatch(
          folderId: 42,
          folderName: '精选目录',
          startPage: 1,
          appendToExisting: false,
          maxPages: 5,
          onProgress: (current, max) => progress.add((current, max)),
        );

        expect(folder.maxConcurrentFetches, 1);
        expect(
          folder.fetchCalls,
          equals(const <(int, int)>[(42, 1), (42, 2), (42, 3)]),
        );
        expect(progress, equals(const <(int, int)>[(1, 3), (2, 3), (3, 3)]));
        expect(kv.writeCalls - writesBefore, 1);
        expect(notifyCount, 1);

        expect(snap.folderId, 42);
        expect(snap.taggedWorkIds, equals(const <int>[302, 303]));
        expect(snap.missingTagCount, 3);
        expect(snap.fetchedPages, 3);
        expect(snap.maxPage, 3);
        expect(snap.hasMorePages, isFalse);

        // Tagged works discovered on pages 2-3 boost '奇幻' above '纯爱'.
        expect(controller.snapshot.activeFolderMatchedCount, 2);
        expect(controller.snapshot.totalFolderMissingTagCount, 3);
        expect(controller.snapshot.rankedItems.last.workId, 301);

        // Zero leakage of account, host, or titles into KV; untagged IDs stored as IDs only.
        final rawKv = kv.values[labTagRecommendPropertyKey] ?? '';
        expect(rawKv, isNot(contains('PRIVATE_USER')));
        expect(rawKv, isNot(contains('secret.host')));
        expect(snap.untaggedWorkIds, equals(const <int>[9901, 9902, 9903]));
        expect(rawKv, isNot(contains('无标签私密标题')));
      },
    );

    test(
      'clamps maxPages above 5 to at most 5 sequential pages and supports multi-batch append across restart',
      () async {
        final kv = _FakeRecommendKv();
        final tagged = <int, List<String>>{
          for (var p = 1; p <= 8; p++) p * 10: <String>['标签$p'],
        };
        final local = _FakeLocalDataSource(_buildDataset(tagged));
        final folder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async => FetchComicResult(
            comics: <ComicSimple>[
              _comic(page * 10),
              _comic(9000 + page),
              if (page == 6) _comic(50), // overlap with page 5 tagged
              if (page == 6) _comic(9005), // overlap with page 5 untagged
            ],
            currentPage: page,
            maxPage: 8,
          ),
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700002100000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700002100000),
        );
        await controller.setEnabled(true);

        // Batch 1: oversized maxPages=12 still capped at 5.
        final batch1 = await controller.captureOfficialFolderBatch(
          folderId: 7,
          folderName: '长目录',
          startPage: 1,
          appendToExisting: false,
          maxPages: 12,
        );
        expect(maxRecommendFolderBatchPages, 5);
        expect(folder.fetchCalls.length, 5);
        expect(batch1.fetchedPages, 5);
        expect(batch1.maxPage, 8);
        expect(batch1.hasMorePages, isTrue);
        expect(batch1.taggedWorkIds, equals(const <int>[10, 20, 30, 40, 50]));
        expect(batch1.missingTagCount, 5);

        // Batch 2 (same session): append pages 6..7, deduplicating 50 & 9005.
        final batch2 = await controller.captureOfficialFolderBatch(
          folderId: 7,
          folderName: '长目录',
          startPage: 6,
          appendToExisting: true,
          maxPages: 2,
        );
        expect(
          folder.fetchCalls.sublist(5),
          equals(const <(int, int)>[(7, 6), (7, 7)]),
        );
        expect(batch2.fetchedPages, 7);
        expect(batch2.maxPage, 8);
        expect(
          batch2.taggedWorkIds,
          equals(const <int>[10, 20, 30, 40, 50, 60, 70]),
        );
        expect(batch2.missingTagCount, 7);

        // Simulate restart with fresh controller (empty in-memory untagged set),
        // then append final page 8 -> preserves prior missingTagCount!
        final restarted = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700002200000),
          localDataSource: _FakeLocalDataSource(_buildDataset(tagged)),
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700002200000),
        );
        final batch3 = await restarted.captureOfficialFolderBatch(
          folderId: 7,
          folderName: '长目录',
          startPage: 8,
          appendToExisting: true,
          maxPages: 5,
        );
        expect(folder.fetchCalls.last, equals((7, 8)));
        expect(batch3.fetchedPages, 8);
        expect(batch3.maxPage, 8);
        expect(batch3.hasMorePages, isFalse);
        expect(
          batch3.taggedWorkIds,
          equals(const <int>[10, 20, 30, 40, 50, 60, 70, 80]),
        );
        expect(batch3.missingTagCount, 8);
      },
    );

    test(
      'handles append to different folder cleanly and handles shrunk past-end page',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            101: const <String>['纯爱'],
            201: const <String>['奇幻'],
          }),
        );
        final folder = _FakeOfficialFolderSource(
          onFetchPage: (fid, page) async {
            if (fid == 1 && page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[_comic(101), _comic(8001)],
                currentPage: 1,
                maxPage: 4,
              );
            }
            if (fid == 1 && page == 2) {
              // Folder shrunk to maxPage 1 on server -> empty past-end response.
              return const FetchComicResult(
                comics: <ComicSimple>[],
                currentPage: 2,
                maxPage: 1,
              );
            }
            return FetchComicResult(
              comics: <ComicSimple>[_comic(201)],
              currentPage: page,
              maxPage: 1,
            );
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700002300000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700002300000),
        );
        await controller.setEnabled(true);

        await controller.captureOfficialFolderBatch(
          folderId: 1,
          folderName: '目录一',
          startPage: 1,
          appendToExisting: false,
          maxPages: 1,
        );

        final shrunk = await controller.captureOfficialFolderBatch(
          folderId: 1,
          folderName: '目录一',
          startPage: 2,
          appendToExisting: true,
          maxPages: 5,
        );
        expect(shrunk.folderId, 1);
        expect(shrunk.taggedWorkIds, equals(const <int>[101]));
        expect(shrunk.missingTagCount, 1);
        expect(shrunk.fetchedPages, 1);
        expect(shrunk.maxPage, 1);
        expect(shrunk.hasMorePages, isFalse);

        // Appending with a different folderId starts fresh without mixing IDs.
        final switched = await controller.captureOfficialFolderBatch(
          folderId: 2,
          folderName: '目录二',
          startPage: 1,
          appendToExisting: true,
        );
        expect(switched.folderId, 2);
        expect(switched.taggedWorkIds, equals(const <int>[201]));
        expect(switched.missingTagCount, 0);
      },
    );
  });

  group('Capacity cap, cross-page dedup, duplicate & malformed page guards', () {
    test(
      'stops immediately when reaching tagged capacity (500) and skips network on append at capacity',
      () async {
        final kv = _FakeRecommendKv();
        final tagged = <int, List<String>>{
          for (var i = 1; i <= maxRecommendFolderWorkIds + 20; i++)
            i: const <String>['纯爱'],
        };
        final local = _FakeLocalDataSource(_buildDataset(tagged));
        final folder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async {
            if (page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[
                  for (var i = 1; i <= maxRecommendFolderWorkIds - 1; i++)
                    _comic(i),
                ],
                currentPage: 1,
                maxPage: 5,
              );
            }
            if (page == 2) {
              return FetchComicResult(
                comics: <ComicSimple>[
                  _comic(maxRecommendFolderWorkIds),
                  // Exceeds 500 cap but IS locally tagged -> not counted as missing!
                  _comic(maxRecommendFolderWorkIds + 1),
                  _comic(990001), // untagged -> counted as missing
                ],
                currentPage: 2,
                maxPage: 5,
              );
            }
            throw StateError('Should stop at capacity before page $page');
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700003000000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700003000000),
        );
        await controller.setEnabled(true);

        final snap = await controller.captureOfficialFolderBatch(
          folderId: 5,
          folderName: '满容目录',
          startPage: 1,
          appendToExisting: false,
          maxPages: 5,
        );
        expect(folder.fetchCalls, equals(const <(int, int)>[(5, 1), (5, 2)]));
        expect(snap.taggedWorkIds.length, maxRecommendFolderWorkIds);
        expect(snap.missingTagCount, 1);
        expect(snap.fetchedPages, 2);

        // Appending again while already at capacity makes zero fetches and zero writes.
        final writesBefore = kv.writeCalls;
        final again = await controller.captureOfficialFolderBatch(
          folderId: 5,
          folderName: '满容目录',
          startPage: 3,
          appendToExisting: true,
          maxPages: 5,
        );
        expect(folder.fetchCalls.length, 2);
        expect(kv.writeCalls, writesBefore);
        expect(again, equals(snap));
      },
    );

    test(
      'deduplicates within-page and cross-page IDs and stops early on duplicate or empty trailing pages',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            401: const <String>['纯爱'],
            402: const <String>['校园'],
          }),
        );

        // 1. Duplicate content page 2 stops batch before pages 3..5.
        final dupFolder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async {
            if (page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[
                  _comic(401),
                  _comic(401), // intra-page dup
                  _comic(9101),
                  _comic(9101), // intra-page dup
                ],
                currentPage: 1,
                maxPage: 5,
              );
            }
            if (page == 2) {
              return FetchComicResult(
                comics: <ComicSimple>[
                  _comic(401),
                  _comic(9101),
                ], // exact duplicate
                currentPage: 2,
                maxPage: 5,
              );
            }
            throw StateError('Should stop on duplicate page before page $page');
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700003100000),
          localDataSource: local,
          folderSource: dupFolder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700003100000),
        );
        await controller.setEnabled(true);

        final dupSnap = await controller.captureOfficialFolderBatch(
          folderId: 11,
          folderName: '重复页目录',
          startPage: 1,
          appendToExisting: false,
          maxPages: 5,
        );
        expect(
          dupFolder.fetchCalls,
          equals(const <(int, int)>[(11, 1), (11, 2)]),
        );
        expect(dupSnap.taggedWorkIds, equals(const <int>[401]));
        expect(dupSnap.missingTagCount, 1);

        // 2. Empty trailing page 2 stops batch cleanly without fetching pages 3..5.
        final emptyTrailFolder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async {
            if (page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[_comic(402)],
                currentPage: 1,
                maxPage: 5,
              );
            }
            if (page == 2) {
              return const FetchComicResult(
                comics: <ComicSimple>[],
                currentPage: 2,
                maxPage: 5,
              );
            }
            throw StateError('Should stop on empty page before page $page');
          },
        );
        final controller2 = TagRecommendController(
          store: RecommendStore(
            kv: _FakeRecommendKv(),
            nowMs: () => 1700003100000,
          ),
          localDataSource: local,
          folderSource: emptyTrailFolder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700003100000),
        );
        await controller2.setEnabled(true);

        final emptySnap = await controller2.captureOfficialFolderBatch(
          folderId: 12,
          folderName: '尾空目录',
          startPage: 1,
          appendToExisting: false,
          maxPages: 5,
        );
        expect(
          emptyTrailFolder.fetchCalls,
          equals(const <(int, int)>[(12, 1), (12, 2)]),
        );
        expect(emptySnap.taggedWorkIds, equals(const <int>[402]));
        expect(emptySnap.hasMorePages, isFalse);
      },
    );

    test(
      'rejects malformed or out-of-sequence pages atomically with zero partial mutations',
      () async {
        final malformedCases = <String, FetchComicResult>{
          'zero currentPage': FetchComicResult(
            comics: <ComicSimple>[_comic(502)],
            currentPage: 0,
            maxPage: 3,
          ),
          'zero maxPage': FetchComicResult(
            comics: <ComicSimple>[_comic(502)],
            currentPage: 2,
            maxPage: 0,
          ),
          'regressed currentPage': FetchComicResult(
            comics: <ComicSimple>[_comic(501)],
            currentPage: 1,
            maxPage: 3,
          ),
          'jumped currentPage': FetchComicResult(
            comics: <ComicSimple>[_comic(502)],
            currentPage: 4,
            maxPage: 5,
          ),
          'maxPage below currentPage with comics': FetchComicResult(
            comics: <ComicSimple>[_comic(502)],
            currentPage: 2,
            maxPage: 1,
          ),
        };

        for (final entry in malformedCases.entries) {
          final kv = _FakeRecommendKv();
          final local = _FakeLocalDataSource(
            _buildDataset(<int, List<String>>{
              501: const <String>['纯爱'],
              502: const <String>['奇幻'],
            }),
          );
          final folder = _FakeOfficialFolderSource(
            onFetchPage: (_, page) async {
              if (page == 1) {
                return FetchComicResult(
                  comics: <ComicSimple>[_comic(501), _comic(9501)],
                  currentPage: 1,
                  maxPage: 3,
                );
              }
              return entry.value;
            },
          );
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv, nowMs: () => 1700003200000),
            localDataSource: local,
            folderSource: folder,
            now: () => DateTime.fromMillisecondsSinceEpoch(1700003200000),
          );
          await controller.setEnabled(true);
          final writesBefore = kv.writeCalls;

          await expectLater(
            () => controller.captureOfficialFolderBatch(
              folderId: 20,
              folderName: '异常目录',
              startPage: 1,
              appendToExisting: false,
              maxPages: 3,
            ),
            throwsA(isA<FormatException>()),
            reason:
                'Malformed case "${entry.key}" should fail with FormatException',
          );
          expect(kv.writeCalls, writesBefore, reason: entry.key);
          expect(
            controller.snapshot.stored.folderSnapshot,
            isNull,
            reason: entry.key,
          );
        }

        // Fresh capture starting strictly past maxPage also rejects atomically.
        final pastEndKv = _FakeRecommendKv();
        final pastEndController = TagRecommendController(
          store: RecommendStore(kv: pastEndKv, nowMs: () => 1700003200000),
          localDataSource: _FakeLocalDataSource(
            _buildDataset(<int, List<String>>{
              501: const <String>['纯爱'],
            }),
          ),
          folderSource: _FakeOfficialFolderSource(
            onFetchPage: (_, page) async => FetchComicResult(
              comics: const <ComicSimple>[],
              currentPage: page,
              maxPage: 2,
            ),
          ),
          now: () => DateTime.fromMillisecondsSinceEpoch(1700003200000),
        );
        await pastEndController.setEnabled(true);
        final pastWritesBefore = pastEndKv.writeCalls;
        await expectLater(
          () => pastEndController.captureOfficialFolderBatch(
            folderId: 21,
            folderName: '越界起始页',
            startPage: 4,
            appendToExisting: false,
          ),
          throwsA(isA<FormatException>()),
        );
        expect(pastEndKv.writeCalls, pastWritesBefore);
        expect(pastEndController.snapshot.stored.folderSnapshot, isNull);
      },
    );
  });

  group('Failures and atomic persistence (no partial mutations)', () {
    test(
      'leaves existing snapshot and KV untouched when a later page fetch throws',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            601: const <String>['纯爱'],
            602: const <String>['奇幻'],
            603: const <String>['日常'],
          }),
        );
        var failPage3 = false;
        final folder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async {
            if (page == 3 && failPage3) {
              throw const SocketException('synthetic mid-batch failure');
            }
            return FetchComicResult(
              comics: <ComicSimple>[_comic(600 + page), _comic(9600 + page)],
              currentPage: page,
              maxPage: 4,
            );
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700004000000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700004000000),
        );
        await controller.setEnabled(true);

        final initial = await controller.captureOfficialFolderBatch(
          folderId: 30,
          folderName: '稳定目录',
          startPage: 1,
          appendToExisting: false,
          maxPages: 1,
        );
        final kvBefore = kv.values[labTagRecommendPropertyKey];
        final writesBefore = kv.writeCalls;

        failPage3 = true;
        await expectLater(
          () => controller.captureOfficialFolderBatch(
            folderId: 30,
            folderName: '稳定目录',
            startPage: 2,
            appendToExisting: true,
            maxPages: 3,
          ),
          throwsA(isA<SocketException>()),
        );

        expect(kv.writeCalls, writesBefore);
        expect(kv.values[labTagRecommendPropertyKey], equals(kvBefore));
        expect(controller.snapshot.stored.folderSnapshot, equals(initial));
        expect(controller.snapshot.totalFolderMissingTagCount, 1);
      },
    );

    test(
      'surfaces RecommendStorageException without mutating in-memory snapshot when KV is corrupted',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            611: const <String>['纯爱'],
          }),
        );
        final folder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async => FetchComicResult(
            comics: <ComicSimple>[_comic(611)],
            currentPage: page,
            maxPage: 1,
          ),
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700004100000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700004100000),
        );
        await controller.setEnabled(true);
        // Corrupt KV payload before atomic save.
        kv.values[labTagRecommendPropertyKey] = '{not valid json';

        await expectLater(
          () => controller.captureOfficialFolderBatch(
            folderId: 31,
            folderName: '损坏测试',
            startPage: 1,
            appendToExisting: false,
          ),
          throwsA(isA<RecommendStorageException>()),
        );
        expect(controller.storageIssue, isNotNull);
        expect(controller.snapshot.stored.folderSnapshot, isNull);
      },
    );
  });

  group('Session, epoch, clear, disable, concurrency, and storage rebinding guards', () {
    test(
      'aborts on mid-flight sessionScopeKey change or logout with zero writes',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            701: const <String>['纯爱'],
            702: const <String>['奇幻'],
          }),
        );
        late _FakeOfficialFolderSource folder;
        folder = _FakeOfficialFolderSource(
          isLoggedIn: true,
          sessionScopeKey: 'https://host-a.invalid|success|userA',
          onFetchPage: (_, page) async {
            if (page == 2) {
              folder.sessionScopeKey = 'https://host-a.invalid|success|userB';
            }
            return FetchComicResult(
              comics: <ComicSimple>[_comic(700 + page)],
              currentPage: page,
              maxPage: 3,
            );
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700005000000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700005000000),
        );
        await controller.setEnabled(true);
        final writesBefore = kv.writeCalls;

        await expectLater(
          () => controller.captureOfficialFolderBatch(
            folderId: 40,
            folderName: '会话切换',
            startPage: 1,
            appendToExisting: false,
            maxPages: 3,
          ),
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(folder.fetchCalls, equals(const <(int, int)>[(40, 1), (40, 2)]));
        expect(kv.writeCalls, writesBefore);
        expect(controller.snapshot.stored.folderSnapshot, isNull);

        // Logout mid-flight also aborts cleanly.
        final logoutFolder = _FakeOfficialFolderSource(
          isLoggedIn: true,
          sessionScopeKey: 'https://host-a.invalid|success|userB',
          onFetchPage: (_, page) async {
            if (page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[_comic(701)],
                currentPage: 1,
                maxPage: 2,
              );
            }
            throw StateError('unreachable');
          },
        );
        final controller2 = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700005000000),
          localDataSource: local,
          folderSource: logoutFolder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700005000000),
        );
        await controller2.setEnabled(true);
        final writesBeforeLogout = kv.writeCalls;

        await expectLater(
          () => controller2.captureOfficialFolderBatch(
            folderId: 40,
            folderName: '登出中断',
            startPage: 1,
            appendToExisting: false,
            maxPages: 2,
            onProgress: (_, _) {
              logoutFolder.isLoggedIn = false;
            },
          ),
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(logoutFolder.fetchCalls, equals(const <(int, int)>[(40, 1)]));
        expect(kv.writeCalls, writesBeforeLogout);
        expect(controller2.snapshot.stored.folderSnapshot, isNull);
      },
    );

    test(
      'aborts when clearFolderSnapshot, setEnabled(false), clearAndDisable, or resetForTest runs mid-flight',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            711: const <String>['纯爱'],
            712: const <String>['奇幻'],
          }),
        );
        final page2Completer = Completer<FetchComicResult>();
        final folder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async {
            if (page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[_comic(711)],
                currentPage: 1,
                maxPage: 3,
              );
            }
            return page2Completer.future;
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700005100000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700005100000),
        );
        await controller.setEnabled(true);

        // Seed an existing snapshot, then start append batch and clear mid-flight.
        await controller.captureOfficialFolderBatch(
          folderId: 41,
          folderName: '清除测试',
          startPage: 1,
          appendToExisting: false,
          maxPages: 1,
        );
        expect(controller.snapshot.stored.folderSnapshot, isNotNull);

        final pendingClear = controller.captureOfficialFolderBatch(
          folderId: 41,
          folderName: '清除测试',
          startPage: 2,
          appendToExisting: true,
          maxPages: 2,
        );
        await Future<void>.delayed(Duration.zero);
        await controller.clearFolderSnapshot();
        page2Completer.complete(
          FetchComicResult(
            comics: <ComicSimple>[_comic(712)],
            currentPage: 2,
            maxPage: 3,
          ),
        );

        await expectLater(
          pendingClear,
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(controller.snapshot.stored.folderSnapshot, isNull);

        // Mid-flight clearAndDisable during delayed KV write does not resurrect state.
        final writeGate = Completer<void>();
        final kv2 = _FakeRecommendKv();
        final controller2 = TagRecommendController(
          store: RecommendStore(kv: kv2, nowMs: () => 1700005200000),
          localDataSource: local,
          folderSource: _FakeOfficialFolderSource(
            onFetchPage: (_, page) async => FetchComicResult(
              comics: <ComicSimple>[_comic(711)],
              currentPage: page,
              maxPage: 1,
            ),
          ),
          now: () => DateTime.fromMillisecondsSinceEpoch(1700005200000),
        );
        await controller2.setEnabled(true);
        kv2.onWrite = (_, _) async {
          kv2.onWrite = null;
          await writeGate.future;
        };
        final pendingWrite = controller2.captureOfficialFolderBatch(
          folderId: 42,
          folderName: '写中清空',
          startPage: 1,
          appendToExisting: false,
        );
        await Future<void>.delayed(Duration.zero);
        final clearFuture = controller2.clearAndDisable();
        writeGate.complete();

        await expectLater(
          pendingWrite,
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        await clearFuture;
        expect(controller2.isEnabled, isFalse);
        expect(controller2.snapshot.stored.folderSnapshot, isNull);
        expect(kv2.values[labTagRecommendPropertyKey], isEmpty);

        // Mid-flight setEnabled(false) and storage/dependency rebinding via resetForTest.
        final disableGate = Completer<FetchComicResult>();
        final kv3 = _FakeRecommendKv();
        final controller3 = TagRecommendController(
          store: RecommendStore(kv: kv3, nowMs: () => 1700005300000),
          localDataSource: local,
          folderSource: _FakeOfficialFolderSource(
            onFetchPage: (_, _) => disableGate.future,
          ),
          now: () => DateTime.fromMillisecondsSinceEpoch(1700005300000),
        );
        await controller3.setEnabled(true);
        final pendingDisable = controller3.captureOfficialFolderBatch(
          folderId: 43,
          folderName: '停用中断',
          startPage: 1,
          appendToExisting: false,
        );
        await Future<void>.delayed(Duration.zero);
        await controller3.setEnabled(false);
        disableGate.complete(
          FetchComicResult(
            comics: <ComicSimple>[_comic(711)],
            currentPage: 1,
            maxPage: 1,
          ),
        );
        await expectLater(
          pendingDisable,
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(controller3.isEnabled, isFalse);
        expect(controller3.snapshot.stored.folderSnapshot, isNull);

        // Dependency/storage rebinding via resetForTest invalidates in-flight batch.
        final rebindGate = Completer<FetchComicResult>();
        final kv4Old = _FakeRecommendKv();
        final kv4New = _FakeRecommendKv();
        final controller4 = TagRecommendController(
          store: RecommendStore(kv: kv4Old, nowMs: () => 1700005400000),
          localDataSource: local,
          folderSource: _FakeOfficialFolderSource(
            onFetchPage: (_, _) => rebindGate.future,
          ),
          now: () => DateTime.fromMillisecondsSinceEpoch(1700005400000),
        );
        await controller4.setEnabled(true);
        final oldWritesBefore = kv4Old.writeCalls;
        final pendingRebind = controller4.captureOfficialFolderBatch(
          folderId: 44,
          folderName: '重绑中断',
          startPage: 1,
          appendToExisting: false,
        );
        await Future<void>.delayed(Duration.zero);
        controller4.resetForTest(
          store: RecommendStore(kv: kv4New, nowMs: () => 1700005400000),
          localDataSource: local,
        );
        rebindGate.complete(
          FetchComicResult(
            comics: <ComicSimple>[_comic(711)],
            currentPage: 1,
            maxPage: 1,
          ),
        );
        await expectLater(
          pendingRebind,
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(kv4Old.writeCalls, oldWritesBefore);
        expect(kv4New.writeCalls, 0);
      },
    );

    test(
      'newer batch capture supersedes stale in-flight batch without race overwrite',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            721: const <String>['纯爱'],
            722: const <String>['奇幻'],
          }),
        );
        final firstGate = Completer<FetchComicResult>();
        final folder = _FakeOfficialFolderSource(
          onFetchPage: (fid, page) async {
            if (fid == 1) {
              return firstGate.future;
            }
            return FetchComicResult(
              comics: <ComicSimple>[_comic(722)],
              currentPage: page,
              maxPage: 1,
            );
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700005500000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700005500000),
        );
        await controller.setEnabled(true);

        final firstPending = controller.captureOfficialFolderBatch(
          folderId: 1,
          folderName: '旧目录',
          startPage: 1,
          appendToExisting: false,
        );
        await Future<void>.delayed(Duration.zero);

        final secondResult = await controller.captureOfficialFolderBatch(
          folderId: 2,
          folderName: '新目录',
          startPage: 1,
          appendToExisting: false,
        );
        firstGate.complete(
          FetchComicResult(
            comics: <ComicSimple>[_comic(721)],
            currentPage: 1,
            maxPage: 1,
          ),
        );

        await expectLater(
          firstPending,
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(secondResult.folderId, 2);
        expect(controller.snapshot.stored.folderSnapshot?.folderId, 2);
        expect(
          controller.snapshot.stored.folderSnapshot?.taggedWorkIds,
          equals(const <int>[722]),
        );
      },
    );
  });

  group('Cancellation handling', () {
    test(
      'aborts before start or during local dataset load with zero folder fetches and zero writes',
      () async {
        final kv = _FakeRecommendKv();
        await RecommendStore(
          kv: kv,
          nowMs: () => 1700006000000,
        ).setEnabled(true);
        final writesBefore = kv.writeCalls;

        var isCancelled = true;
        final localGate = Completer<void>();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            801: const <String>['纯爱'],
          }),
          onLoad: () => localGate.future,
        );
        final folder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async => FetchComicResult(
            comics: <ComicSimple>[_comic(801)],
            currentPage: page,
            maxPage: 2,
          ),
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700006000000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700006000000),
        );

        // 1. Pre-cancelled: zero local loads, zero folder calls, zero writes.
        await expectLater(
          () => controller.captureOfficialFolderBatch(
            folderId: 50,
            folderName: '取消测试',
            startPage: 1,
            appendToExisting: false,
            cancelled: () => isCancelled,
          ),
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(local.loadCalls, 0);
        expect(folder.fetchCalls, isEmpty);
        expect(kv.writeCalls, writesBefore);

        // 2. Cancelled while awaiting localDataSource.loadTaggedLocalData().
        isCancelled = false;
        final pendingLoad = controller.captureOfficialFolderBatch(
          folderId: 50,
          folderName: '取消测试',
          startPage: 1,
          appendToExisting: false,
          cancelled: () => isCancelled,
        );
        await Future<void>.delayed(Duration.zero);
        isCancelled = true;
        localGate.complete();

        await expectLater(
          pendingLoad,
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(local.loadCalls, 1);
        expect(folder.fetchCalls, isEmpty);
        expect(kv.writeCalls, writesBefore);
      },
    );

    test(
      'aborts mid-flight during page fetch or inside onProgress without partial mutations',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            811: const <String>['纯爱'],
            812: const <String>['奇幻'],
            813: const <String>['日常'],
          }),
        );
        final page2Gate = Completer<FetchComicResult>();
        final folder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async {
            if (page == 1) {
              return FetchComicResult(
                comics: <ComicSimple>[_comic(811)],
                currentPage: 1,
                maxPage: 4,
              );
            }
            if (page == 2) {
              return page2Gate.future;
            }
            throw StateError('Should not fetch page $page after cancellation');
          },
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700006100000),
          localDataSource: local,
          folderSource: folder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700006100000),
        );
        await controller.setEnabled(true);
        final writesBefore = kv.writeCalls;

        // 1. Cancelled while page 2 is in flight.
        var isCancelled = false;
        final progress = <(int, int)>[];
        final pending = controller.captureOfficialFolderBatch(
          folderId: 51,
          folderName: '中段取消',
          startPage: 1,
          appendToExisting: false,
          maxPages: 4,
          cancelled: () => isCancelled,
          onProgress: (current, max) => progress.add((current, max)),
        );
        await Future<void>.delayed(Duration.zero);
        isCancelled = true;
        page2Gate.complete(
          FetchComicResult(
            comics: <ComicSimple>[_comic(812)],
            currentPage: 2,
            maxPage: 4,
          ),
        );

        await expectLater(
          pending,
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(folder.fetchCalls, equals(const <(int, int)>[(51, 1), (51, 2)]));
        expect(progress, equals(const <(int, int)>[(1, 4)]));
        expect(kv.writeCalls, writesBefore);
        expect(controller.snapshot.stored.folderSnapshot, isNull);

        // 2. Cancelled inside onProgress on page 1 -> never fetches page 2, zero writes.
        var cancelOnProgress = false;
        final progressFolder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async => FetchComicResult(
            comics: <ComicSimple>[_comic(810 + page)],
            currentPage: page,
            maxPage: 3,
          ),
        );
        final controller2 = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700006200000),
          localDataSource: local,
          folderSource: progressFolder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700006200000),
        );
        await controller2.setEnabled(true);
        final writesBefore2 = kv.writeCalls;

        await expectLater(
          () => controller2.captureOfficialFolderBatch(
            folderId: 52,
            folderName: '进度取消',
            startPage: 1,
            appendToExisting: false,
            maxPages: 3,
            cancelled: () => cancelOnProgress,
            onProgress: (current, _) {
              if (current == 1) {
                cancelOnProgress = true;
              }
            },
          ),
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(progressFolder.fetchCalls, equals(const <(int, int)>[(52, 1)]));
        expect(kv.writeCalls, writesBefore2);
        expect(controller2.snapshot.stored.folderSnapshot, isNull);

        // 3. Cancelled inside onProgress on the final page -> zero writes!
        var cancelOnLast = false;
        final lastPageFolder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async => FetchComicResult(
            comics: <ComicSimple>[_comic(811)],
            currentPage: page,
            maxPage: 1,
          ),
        );
        final controller3 = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700006300000),
          localDataSource: local,
          folderSource: lastPageFolder,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700006300000),
        );
        await controller3.setEnabled(true);
        final writesBefore3 = kv.writeCalls;

        await expectLater(
          () => controller3.captureOfficialFolderBatch(
            folderId: 53,
            folderName: '末页取消',
            startPage: 1,
            appendToExisting: false,
            maxPages: 5,
            cancelled: () => cancelOnLast,
            onProgress: (_, _) {
              cancelOnLast = true;
            },
          ),
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(lastPageFolder.fetchCalls, equals(const <(int, int)>[(53, 1)]));
        expect(kv.writeCalls, writesBefore3);
        expect(controller3.snapshot.stored.folderSnapshot, isNull);
      },
    );
  });

  group('Cold folder batch canonicalizer loading and resetForTest isolation', () {
    String foldPureLove(String raw) =>
        defaultCanonicalizeTag(raw).replaceAll('純愛', '纯爱');

    test(
      'loads tag canonicalizer only when needed on enabled cold folder batch before first recompute',
      () async {
        final kv = _FakeRecommendKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            901: const <String>['純愛'],
            902: const <String>['纯爱'],
            903: const <String>['日常'],
          }),
        );
        var failFetch = false;
        final folder = _FakeOfficialFolderSource(
          onFetchPage: (_, page) async {
            if (failFetch) {
              throw const SocketException('synthetic cold fetch failure');
            }
            return FetchComicResult(
              comics: <ComicSimple>[_comic(901)],
              currentPage: page,
              maxPage: 1,
            );
          },
        );
        var loaderCalls = 0;
        Future<TagCanonicalizer> loadCanon() async {
          loaderCalls++;
          return foldPureLove;
        }

        // Disabled controller rejects without loading local data, folder, or canonicalizer.
        final disabledController = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700007000000),
          localDataSource: local,
          folderSource: folder,
          tagCanonicalizerLoader: loadCanon,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700007000000),
        );
        await expectLater(
          () => disabledController.captureOfficialFolderBatch(
            folderId: 60,
            folderName: '冷启动目录',
            startPage: 1,
            appendToExisting: false,
          ),
          throwsStateError,
        );
        expect(loaderCalls, 0);
        expect(local.loadCalls, 0);
        expect(folder.fetchCalls, isEmpty);
        expect(kv.writeCalls, 0);

        // Persist enabled=true, then start a fresh cold controller.
        await RecommendStore(
          kv: kv,
          nowMs: () => 1700007000000,
        ).setEnabled(true);
        final writesAfterEnable = kv.writeCalls;

        final coldController = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700007000000),
          localDataSource: local,
          folderSource: folder,
          tagCanonicalizerLoader: loadCanon,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700007000000),
        );

        // Failed fetch does not trigger canonicalizer load or KV writes.
        failFetch = true;
        await expectLater(
          () => coldController.captureOfficialFolderBatch(
            folderId: 60,
            folderName: '冷启动目录',
            startPage: 1,
            appendToExisting: false,
          ),
          throwsA(isA<SocketException>()),
        );
        expect(loaderCalls, 0);
        expect(kv.writeCalls, writesAfterEnable);

        // Successful cold batch loads canonicalizer once before first recompute.
        failFetch = false;
        await coldController.captureOfficialFolderBatch(
          folderId: 60,
          folderName: '冷启动目录',
          startPage: 1,
          appendToExisting: false,
        );
        expect(loaderCalls, 1);
        final profile = coldController.snapshot.ranking?.profile;
        expect(profile, isNotNull);
        expect(profile!.tagKey('純愛'), '纯爱');
        expect(profile.affinityOf('純愛'), greaterThan(0.0));
        expect(profile.affinityOf('纯爱'), equals(profile.affinityOf('純愛')));
        expect(coldController.snapshot.rankedItems.last.workId, 903);

        // Subsequent warm batch reuses cached canonicalizer without reloading.
        await coldController.captureOfficialFolderBatch(
          folderId: 60,
          folderName: '冷启动目录',
          startPage: 1,
          appendToExisting: false,
        );
        expect(loaderCalls, 1);
      },
    );

    test(
      'aborts cold batch on cancellation or session change during canonicalizer load with zero writes',
      () async {
        // 1. Cancelled while awaiting canonicalizer load.
        final kv = _FakeRecommendKv();
        await RecommendStore(
          kv: kv,
          nowMs: () => 1700007100000,
        ).setEnabled(true);
        final writesBefore = kv.writeCalls;
        final canonGate = Completer<TagCanonicalizer>();
        var loaderCalls = 0;
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700007100000),
          localDataSource: _FakeLocalDataSource(
            _buildDataset(<int, List<String>>{
              911: const <String>['純愛'],
            }),
          ),
          folderSource: _FakeOfficialFolderSource(
            onFetchPage: (_, page) async => FetchComicResult(
              comics: <ComicSimple>[_comic(911)],
              currentPage: page,
              maxPage: 1,
            ),
          ),
          tagCanonicalizerLoader: () {
            loaderCalls++;
            return canonGate.future;
          },
          now: () => DateTime.fromMillisecondsSinceEpoch(1700007100000),
        );

        var isCancelled = false;
        final pendingCancel = controller.captureOfficialFolderBatch(
          folderId: 61,
          folderName: '词典取消目录',
          startPage: 1,
          appendToExisting: false,
          cancelled: () => isCancelled,
        );
        await Future<void>.delayed(Duration.zero);
        expect(loaderCalls, 1);
        isCancelled = true;
        canonGate.complete(foldPureLove);

        await expectLater(
          pendingCancel,
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(kv.writeCalls, writesBefore);
        expect(controller.snapshot.stored.folderSnapshot, isNull);

        // 2. Session scope changes while awaiting canonicalizer load.
        final kv2 = _FakeRecommendKv();
        await RecommendStore(
          kv: kv2,
          nowMs: () => 1700007100000,
        ).setEnabled(true);
        final writesBefore2 = kv2.writeCalls;
        final canonGate2 = Completer<TagCanonicalizer>();
        final folder2 = _FakeOfficialFolderSource(
          sessionScopeKey: 'https://host-a.invalid|success|userA',
          onFetchPage: (_, page) async => FetchComicResult(
            comics: <ComicSimple>[_comic(911)],
            currentPage: page,
            maxPage: 1,
          ),
        );
        final controller2 = TagRecommendController(
          store: RecommendStore(kv: kv2, nowMs: () => 1700007100000),
          localDataSource: _FakeLocalDataSource(
            _buildDataset(<int, List<String>>{
              911: const <String>['純愛'],
            }),
          ),
          folderSource: folder2,
          tagCanonicalizerLoader: () => canonGate2.future,
          now: () => DateTime.fromMillisecondsSinceEpoch(1700007100000),
        );

        final pendingSession = controller2.captureOfficialFolderBatch(
          folderId: 62,
          folderName: '词典切换目录',
          startPage: 1,
          appendToExisting: false,
        );
        await Future<void>.delayed(Duration.zero);
        folder2.sessionScopeKey = 'https://host-a.invalid|success|userB';
        canonGate2.complete(foldPureLove);

        await expectLater(
          pendingSession,
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(kv2.writeCalls, writesBefore2);
        expect(controller2.snapshot.stored.folderSnapshot, isNull);
      },
    );

    test(
      'resetForTest clears cached canonicalizer load while preserving injected engine',
      () async {
        final kv = _FakeRecommendKv();
        await RecommendStore(
          kv: kv,
          nowMs: () => 1700007200000,
        ).setEnabled(true);
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            921: const <String>['純愛'],
          }),
        );
        var loaderCalls = 0;
        final staleGate = Completer<TagCanonicalizer>();
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700007200000),
          localDataSource: local,
          folderSource: _FakeOfficialFolderSource(
            onFetchPage: (_, page) async => FetchComicResult(
              comics: const <ComicSimple>[],
              currentPage: page,
              maxPage: page,
            ),
          ),
          tagCanonicalizerLoader: () {
            loaderCalls++;
            if (loaderCalls == 1) {
              return staleGate.future;
            }
            return Future<TagCanonicalizer>.value(foldPureLove);
          },
          now: () => DateTime.fromMillisecondsSinceEpoch(1700007200000),
        );

        final pending = controller.loadView();
        await Future<void>.delayed(Duration.zero);
        expect(loaderCalls, 1);

        controller.resetForTest();
        await controller.setEnabled(true);
        expect(loaderCalls, 2);

        // Late completion from pre-reset loader must not overwrite the engine.
        staleGate.complete((raw) => 'stale_${defaultCanonicalizeTag(raw)}');
        await pending;
        await controller.loadView(forceReloadLocal: true);
        expect(controller.snapshot.ranking?.profile.tagKey('純愛'), '纯爱');

        // An injected custom engine survives resetForTest intact.
        final injectedController = TagRecommendController(
          store: RecommendStore(
            kv: _FakeRecommendKv(),
            nowMs: () => 1700007200000,
          ),
          localDataSource: _FakeLocalDataSource(RecommendLocalDataset.empty),
          folderSource: _FakeOfficialFolderSource(
            onFetchPage: (_, page) async => FetchComicResult(
              comics: const <ComicSimple>[],
              currentPage: page,
              maxPage: page,
            ),
          ),
          engine: TagRecommendationEngine(
            config: const TagEngineConfig(importedWeight: 0.0),
            canonicalizer: foldPureLove,
          ),
          now: () => DateTime.fromMillisecondsSinceEpoch(1700007200000),
        );
        await injectedController.setEnabled(true);
        injectedController.resetForTest();
        await injectedController.setEnabled(true);
        await injectedController.applyImportedTags(
          orderedTags: const <String>['純愛'],
          excludedTags: const <String>[],
        );
        expect(injectedController.snapshot.ranking?.profile.tagKey('純愛'), '纯爱');
        expect(
          injectedController.snapshot.ranking?.profile.affinityOf('純愛'),
          0.0,
        );
      },
    );
  });
}
