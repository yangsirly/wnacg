import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/discovery_session.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _MemoryRecommendKv implements RecommendKvStore {
  final Map<String, String> values = <String, String>{};
  int readCalls = 0;
  int writeCalls = 0;

  @override
  Future<String> read(String key) async {
    readCalls++;
    return values[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    values[key] = value;
  }
}

class _FakeLocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;
  int loadCalls = 0;

  _FakeLocalDataSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async {
    loadCalls++;
    return dataset;
  }
}

class _FakeOfficialFolderSource implements OfficialFolderSource {
  @override
  bool isLoggedIn = true;

  @override
  String sessionScopeKey = 'https://example.invalid|success|synthetic_user';

  final Future<FetchComicResult> Function(int folderId, int page) onFetchPage;
  final List<(int folderId, int page)> fetchCalls = <(int, int)>[];

  _FakeOfficialFolderSource({required this.onFetchPage});

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async {
    return const <FavoritesPartitionDto>[];
  }

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) {
    fetchCalls.add((folderId, page));
    return onFetchPage(folderId, page);
  }
}

ShelfItem _shelfItem({
  required int id,
  List<String> tags = const <String>[],
  List<String> downloadTags = const <String>[],
  bool readLater = false,
  int? viewedAt,
}) {
  final history = viewedAt == null
      ? null
      : ShelfHistoryRecord(
          comicId: id,
          title: '本地作品$id',
          cover: '',
          lastPage: 5,
          viewedAt: viewedAt,
        );
  final download = downloadTags.isEmpty
      ? null
      : ShelfDownloadRecord(
          id: id,
          host: 'https://example.invalid',
          cover: '',
          title: '本地作品$id',
          status: downloads.downloadStatusSuccess,
          coverDownload: false,
          fetchedInfo: true,
          fetchPage: true,
          pageCount: 20,
          pageDown: 20,
          deleting: false,
          coverPath: '',
          tags: downloadTags,
        );
  final cls = classifyShelfSignals(history: history, download: download);
  return ShelfItem(
    comicId: id,
    title: '本地作品$id',
    coverUrl: '',
    localCoverPath: '',
    hasLocalCover: false,
    history: history,
    download: download,
    marker: ShelfMarker(
      readLater: readLater,
      tags: tags,
      updatedAt: 1000,
      laterAddedAt: readLater ? 1000 : 0,
    ),
    readingState: cls.readingState,
    downloadState: cls.downloadState,
    classificationBasis: cls.basis,
  );
}

ComicSimple _comic(int id) {
  return ComicSimple(
    id: id,
    cover: '',
    title: '作品$id',
    favouriteId: id > 0 ? id : 0,
  );
}

void main() {
  group('knownWorkIds in-memory preservation', () {
    test(
      'buildRecommendLocalDataset keeps all positive local IDs including untagged while untagged never become tagged works',
      () {
        final dataset = buildRecommendLocalDataset(<ShelfItem>[
          _shelfItem(id: 101, tags: const <String>['纯爱'], viewedAt: 1000),
          _shelfItem(id: 102, viewedAt: 2000),
          _shelfItem(id: 103, readLater: true),
          _shelfItem(id: 104, downloadTags: const <String>['奇幻']),
          _shelfItem(id: 0, tags: const <String>['忽略']),
          _shelfItem(id: -7, tags: const <String>['忽略']),
        ]);

        expect(dataset.knownWorkIds, equals(<int>{101, 102, 103, 104}));
        expect(dataset.taggedById.keys.toSet(), equals(<int>{101, 104}));
        expect(
          dataset.taggedWorks.map((work) => work.workId),
          unorderedEquals(<int>[101, 104]),
        );
        expect(dataset.untaggedLocalCount, 2);
        expect(dataset.taggedHistoryCount, 1);
        expect(dataset.untaggedHistoryCount, 1);
        expect(dataset.taggedWorks.every((work) => work.hasTags), isTrue);
        expect(() => dataset.knownWorkIds.add(999), throwsUnsupportedError);
      },
    );

    test(
      'RecommendLocalDataset defaults knownWorkIds to empty and filters non-positive IDs',
      () {
        final baseline = RecommendLocalDataset(
          taggedWorks: const <RecommendLocalWork>[],
          untaggedLocalCount: 0,
          taggedHistoryCount: 0,
          untaggedHistoryCount: 0,
        );
        expect(baseline.knownWorkIds, isEmpty);
        expect(RecommendLocalDataset.empty.knownWorkIds, isEmpty);

        final mixed = RecommendLocalDataset(
          taggedWorks: <RecommendLocalWork>[
            RecommendLocalWork(
              workId: 55,
              shelfItem: _shelfItem(id: 55, tags: const <String>['纯爱']),
              tags: const <String>['纯爱'],
            ),
          ],
          untaggedLocalCount: 1,
          taggedHistoryCount: 0,
          untaggedHistoryCount: 0,
          knownWorkIds: const <int>{0, -1, 77},
        );
        expect(mixed.knownWorkIds, equals(<int>{55, 77}));
      },
    );

    test(
      'controller snapshot exposes knownWorkIds without scoring or persisting untagged IDs',
      () async {
        final kv = _MemoryRecommendKv();
        final dataset = buildRecommendLocalDataset(<ShelfItem>[
          _shelfItem(id: 201, tags: const <String>['纯爱'], viewedAt: 1000),
          _shelfItem(id: 202, viewedAt: 2000),
          _shelfItem(id: 203, readLater: true),
        ]);
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700007000000),
          localDataSource: _FakeLocalDataSource(dataset),
          folderSource: _FakeOfficialFolderSource(
            onFetchPage: (_, page) async => FetchComicResult(
              comics: const <ComicSimple>[],
              currentPage: page,
              maxPage: 1,
            ),
          ),
          now: () => DateTime.fromMillisecondsSinceEpoch(1700007000000),
        );

        await controller.setEnabled(true);
        final snapshot = controller.snapshot;

        expect(snapshot.dataset!.knownWorkIds, equals(<int>{201, 202, 203}));
        expect(
          snapshot.rankedItems.map((entry) => entry.workId),
          equals(<int>[201]),
        );
        expect(
          snapshot.ranking!.items.map((item) => item.workId),
          equals(<int>[201]),
        );

        final raw = kv.values[labTagRecommendPropertyKey] ?? '';
        expect(raw, isNot(contains('202')));
        expect(raw, isNot(contains('203')));
      },
    );
  });

  group('controller ordered-tag retention and discovery selection bounds', () {
    test('pure default TagRecommendationEngine keeps maxOrderedTags at 5', () {
      expect(const TagEngineConfig().maxOrderedTags, 5);
      expect(const TagRecommendationEngine().config.maxOrderedTags, 5);
    });

    test(
      'controller default engine retains up to maxRecommendOrderedTags while discovery selects at most three',
      () async {
        final kv = _MemoryRecommendKv();
        final ordered = List<String>.generate(
          maxRecommendOrderedTags,
          (index) => 'topic-$index',
        );
        final controller = TagRecommendController(
          store: RecommendStore(kv: kv, nowMs: () => 1700007100000),
          localDataSource: _FakeLocalDataSource(
            buildRecommendLocalDataset(<ShelfItem>[
              _shelfItem(
                id: 301,
                tags: <String>[ordered.first],
                viewedAt: 1000,
              ),
            ]),
          ),
          folderSource: _FakeOfficialFolderSource(
            onFetchPage: (_, page) async => FetchComicResult(
              comics: const <ComicSimple>[],
              currentPage: page,
              maxPage: 1,
            ),
          ),
          now: () => DateTime.fromMillisecondsSinceEpoch(1700007100000),
        );

        await controller.setEnabled(true);
        await controller.applyImportedTags(
          orderedTags: ordered,
          excludedTags: const <String>[],
        );

        final profile = controller.snapshot.ranking!.profile;
        expect(profile.orderedTags.length, maxRecommendOrderedTags);

        final candidates = buildDiscoveryCandidateTags(profile);
        expect(candidates, isNotEmpty);
        expect(candidates.length, lessThanOrEqualTo(maxDiscoveryCandidateTags));
        final selected = initialSelectedDiscoveryTags(profile, candidates);
        expect(maxDiscoverySelectedTags, 3);
        expect(selected.length, lessThanOrEqualTo(maxDiscoverySelectedTags));
        expect(selected.length, 3);
      },
    );

    test('explicitly injected engine configuration is preserved', () async {
      final kv = _MemoryRecommendKv();
      final controller = TagRecommendController(
        store: RecommendStore(kv: kv, nowMs: () => 1700007200000),
        localDataSource: _FakeLocalDataSource(
          buildRecommendLocalDataset(<ShelfItem>[
            _shelfItem(id: 311, tags: const <String>['纯爱'], viewedAt: 1000),
          ]),
        ),
        folderSource: _FakeOfficialFolderSource(
          onFetchPage: (_, page) async => FetchComicResult(
            comics: const <ComicSimple>[],
            currentPage: page,
            maxPage: 1,
          ),
        ),
        engine: const TagRecommendationEngine(
          config: TagEngineConfig(maxOrderedTags: 2),
        ),
        now: () => DateTime.fromMillisecondsSinceEpoch(1700007200000),
      );

      await controller.setEnabled(true);
      await controller.applyImportedTags(
        orderedTags: const <String>['alpha', 'beta', 'gamma'],
        excludedTags: const <String>[],
      );

      expect(controller.snapshot.ranking!.profile.orderedTags, hasLength(2));
    });
  });

  group(
    'single-page folder reads through captureOfficialFolderBatch(maxPages: 1)',
    () {
      test(
        'fetches only one page, intersects tagged IDs, and appends safely',
        () async {
          final kv = _MemoryRecommendKv();
          final local = _FakeLocalDataSource(
            buildRecommendLocalDataset(<ShelfItem>[
              _shelfItem(id: 201, tags: const <String>['纯爱']),
              _shelfItem(id: 202, tags: const <String>['奇幻']),
            ]),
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
            store: RecommendStore(kv: kv, nowMs: () => 1700007300000),
            localDataSource: local,
            folderSource: folder,
            now: () => DateTime.fromMillisecondsSinceEpoch(1700007300000),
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
          expect(
            folder.fetchCalls,
            equals(const <(int, int)>[(42, 1), (42, 2)]),
          );
          expect(second.taggedWorkIds, equals(const <int>[201, 202]));
          expect(second.missingTagCount, 2);
          expect(second.fetchedPages, 2);
        },
      );

      test(
        'rejects mismatched or malformed page metadata without writes',
        () async {
          final kv = _MemoryRecommendKv();
          final local = _FakeLocalDataSource(
            buildRecommendLocalDataset(<ShelfItem>[
              _shelfItem(id: 201, tags: const <String>['纯爱']),
            ]),
          );
          var pageResult = FetchComicResult(
            comics: <ComicSimple>[_comic(201)],
            currentPage: 1,
            maxPage: 3,
          );
          final folder = _FakeOfficialFolderSource(
            onFetchPage: (_, _) async => pageResult,
          );
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv, nowMs: () => 1700007400000),
            localDataSource: local,
            folderSource: folder,
            now: () => DateTime.fromMillisecondsSinceEpoch(1700007400000),
          );
          await controller.setEnabled(true);
          final writesBefore = kv.writeCalls;

          final badPages = <FetchComicResult>[
            FetchComicResult(
              comics: <ComicSimple>[_comic(201)],
              currentPage: 2,
              maxPage: 3,
            ),
            FetchComicResult(
              comics: <ComicSimple>[_comic(201)],
              currentPage: 0,
              maxPage: 3,
            ),
            FetchComicResult(
              comics: <ComicSimple>[_comic(201)],
              currentPage: 1,
              maxPage: 0,
            ),
            FetchComicResult(
              comics: <ComicSimple>[_comic(201)],
              currentPage: 2,
              maxPage: 1,
            ),
          ];
          for (final bad in badPages) {
            pageResult = bad;
            await expectLater(
              controller.captureOfficialFolderBatch(
                folderId: 42,
                folderName: '异常目录',
                startPage: 1,
                appendToExisting: false,
                maxPages: 1,
              ),
              throwsFormatException,
            );
          }

          pageResult = FetchComicResult(
            comics: <ComicSimple>[_comic(201)],
            currentPage: 2,
            maxPage: 3,
          );
          await expectLater(
            controller.captureOfficialFolderBatch(
              folderId: 42,
              folderName: '异常目录',
              startPage: 1,
              appendToExisting: false,
              maxPages: 1,
            ),
            throwsFormatException,
          );

          expect(kv.writeCalls, writesBefore);
          expect(controller.snapshot.stored.folderSnapshot, isNull);
        },
      );

      test(
        'honors cancellation before fetch, during fetch, and inside onProgress with zero writes',
        () async {
          final kv = _MemoryRecommendKv();
          final local = _FakeLocalDataSource(
            buildRecommendLocalDataset(<ShelfItem>[
              _shelfItem(id: 201, tags: const <String>['纯爱']),
            ]),
          );
          final fetchGate = Completer<FetchComicResult>();
          final fetchStarted = Completer<void>();
          final folder = _FakeOfficialFolderSource(
            onFetchPage: (_, page) {
              if (!fetchStarted.isCompleted) {
                fetchStarted.complete();
              }
              return fetchGate.future;
            },
          );
          final controller = TagRecommendController(
            store: RecommendStore(kv: kv, nowMs: () => 1700007500000),
            localDataSource: local,
            folderSource: folder,
            now: () => DateTime.fromMillisecondsSinceEpoch(1700007500000),
          );
          await controller.setEnabled(true);
          final writesBefore = kv.writeCalls;

          var cancelled = true;
          await expectLater(
            controller.captureOfficialFolderBatch(
              folderId: 42,
              folderName: '取消目录',
              startPage: 1,
              appendToExisting: false,
              maxPages: 1,
              cancelled: () => cancelled,
            ),
            throwsA(isA<RecommendFolderSessionChangedException>()),
          );
          expect(folder.fetchCalls, isEmpty);
          expect(kv.writeCalls, writesBefore);

          cancelled = false;
          final pending = controller.captureOfficialFolderBatch(
            folderId: 42,
            folderName: '取消目录',
            startPage: 1,
            appendToExisting: false,
            maxPages: 1,
            cancelled: () => cancelled,
          );
          await fetchStarted.future;
          expect(folder.fetchCalls, equals(const <(int, int)>[(42, 1)]));
          cancelled = true;
          fetchGate.complete(
            FetchComicResult(
              comics: <ComicSimple>[_comic(201)],
              currentPage: 1,
              maxPage: 1,
            ),
          );
          await expectLater(
            pending,
            throwsA(isA<RecommendFolderSessionChangedException>()),
          );
          expect(kv.writeCalls, writesBefore);
          expect(controller.snapshot.stored.folderSnapshot, isNull);

          final kv2 = _MemoryRecommendKv();
          final progressFolder = _FakeOfficialFolderSource(
            onFetchPage: (_, page) async => FetchComicResult(
              comics: <ComicSimple>[_comic(201)],
              currentPage: page,
              maxPage: 1,
            ),
          );
          final controller2 = TagRecommendController(
            store: RecommendStore(kv: kv2, nowMs: () => 1700007600000),
            localDataSource: local,
            folderSource: progressFolder,
            now: () => DateTime.fromMillisecondsSinceEpoch(1700007600000),
          );
          await controller2.setEnabled(true);
          final writesBefore2 = kv2.writeCalls;

          var cancelOnProgress = false;
          await expectLater(
            controller2.captureOfficialFolderBatch(
              folderId: 43,
              folderName: '进度取消',
              startPage: 1,
              appendToExisting: false,
              maxPages: 1,
              cancelled: () => cancelOnProgress,
              onProgress: (_, _) {
                cancelOnProgress = true;
              },
            ),
            throwsA(isA<RecommendFolderSessionChangedException>()),
          );
          expect(
            progressFolder.fetchCalls,
            equals(const <(int, int)>[(43, 1)]),
          );
          expect(kv2.writeCalls, writesBefore2);
          expect(controller2.snapshot.stored.folderSnapshot, isNull);
        },
      );
    },
  );
}
