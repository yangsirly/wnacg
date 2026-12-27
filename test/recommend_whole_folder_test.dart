import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_request_governor.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/whole_folder_scan.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in test');
  }
}

class _FakeKv implements RecommendKvStore {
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
  RecommendLocalDataset dataset;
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

class _FakeFolderSource implements OfficialFolderSource {
  @override
  bool isLoggedIn;

  @override
  String sessionScopeKey;

  Future<FetchComicResult> Function(int folderId, int page) onFetchPage;
  int activeFetches = 0;
  int maxConcurrentFetches = 0;
  final List<(int folderId, int page)> fetchCalls = <(int, int)>[];

  _FakeFolderSource({
    this.isLoggedIn = true,
    this.sessionScopeKey = 'https://example.invalid|success|synth_user',
    required this.onFetchPage,
  });

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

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

class _FakeTagLoader {
  final Future<List<String>> Function(int id) onLoad;
  final List<int> calls = <int>[];
  int active = 0;
  int maxConcurrent = 0;

  _FakeTagLoader(this.onLoad);

  Future<List<String>> call(int id) async {
    calls.add(id);
    active++;
    if (active > maxConcurrent) {
      maxConcurrent = active;
    }
    try {
      return await onLoad(id);
    } finally {
      active--;
    }
  }
}

ComicSimple _comic(int id, {String title = ''}) => ComicSimple(
  id: id,
  cover: '',
  title: title.isEmpty ? 'SYNTH_TITLE_$id' : title,
  favouriteId: id > 0 ? id : 0,
);

FetchComicResult _page(
  int currentPage,
  int maxPage,
  List<int> ids, {
  String titlePrefix = 'SYNTH_TITLE_',
}) => FetchComicResult(
  comics: <ComicSimple>[
    for (final id in ids) _comic(id, title: '$titlePrefix$id'),
  ],
  currentPage: currentPage,
  maxPage: maxPage,
);

ShelfItem _shelfItem(int id, List<String> tags) {
  final cls = classifyShelfSignals(history: null, download: null);
  return ShelfItem(
    comicId: id,
    title: 'SYNTH_LOCAL_$id',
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

RecommendLocalDataset _buildDataset(Map<int, List<String>> taggedById) =>
    buildRecommendLocalDataset(<ShelfItem>[
      for (final entry in taggedById.entries)
        _shelfItem(entry.key, entry.value),
    ]);

TagRecommendController _makeController({
  required _FakeKv kv,
  required _FakeLocalDataSource local,
  required _FakeFolderSource folder,
  Future<List<String>> Function(int id)? folderTagLoader,
  TagRecommendationEngine? engine,
  DateTime Function()? clock,
  int nowMs = 1700001000000,
}) => TagRecommendController(
  store: RecommendStore(kv: kv, nowMs: () => nowMs),
  localDataSource: local,
  folderSource: folder,
  folderTagLoader: folderTagLoader,
  engine: engine,
  tagCanonicalizerLoader: engine == null
      ? () async => defaultCanonicalizeTag
      : null,
  now: clock ?? () => DateTime.fromMillisecondsSinceEpoch(nowMs),
);

void main() {
  HttpOverrides? previousHttpOverrides;

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
  });

  tearDown(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  group('Model and store compatibility for wholeFolder and fetchedTags', () {
    test('constants preserve quick 500 cap and whole 100000 safety limit', () {
      expect(maxRecommendFolderWorkIds, 500);
      expect(maxWholeFolderWorks, 100000);
    });

    test('legacy quick snapshot JSON loads with defaults and 500 ID cap', () {
      final legacyIds = List<int>.generate(540, (i) => i + 1);
      final parsed = RecommendFolderSnapshot.fromJson(<String, Object?>{
        'fid': 7,
        'name': '旧快照',
        'ids': legacyIds,
        'miss': 12,
        'fp': 5,
        'mp': 9,
        'at': 12345,
      });

      expect(parsed.wholeFolder, isFalse);
      expect(parsed.fetchedTags, isEmpty);
      expect(parsed.taggedWorkIds.length, 500);
      expect(parsed.missingTagCount, 12);
      final encoded = parsed.toJson();
      expect(encoded.containsKey('whole'), isFalse);
      expect(encoded.containsKey('ftags'), isFalse);
    });

    test(
      'whole-folder snapshot persists >500 sorted IDs and sanitized ftags',
      () async {
        final kv = _FakeKv();
        final store = RecommendStore(kv: kv, nowMs: () => 1700001000000);
        await store.setEnabled(true);

        final ids = List<int>.generate(620, (i) => i + 1);
        final snap = RecommendFolderSnapshot(
          folderId: 42,
          folderName: '完整收藏夹',
          taggedWorkIds: ids,
          missingTagCount: 3,
          fetchedPages: 7,
          maxPage: 7,
          capturedAtMs: 1700001000000,
          wholeFolder: true,
          fetchedTags: <int, List<String>>{
            620: const <String>['  远端\t标签  ', '远端 标签', '   '],
            99001: const <String>['无关作品标签'],
            550: const <String>['', '\n'],
          },
        );

        final saved = await store.saveFolderSnapshot(snap);
        expect(saved.folderSnapshot?.wholeFolder, isTrue);
        expect(saved.folderSnapshot?.taggedWorkIds.length, 620);
        expect(saved.folderSnapshot?.fetchedTags, <int, List<String>>{
          620: const <String>['远端 标签'],
        });

        final raw = kv.values[labTagRecommendPropertyKey]!;
        expect(raw.contains('99001'), isFalse);
        expect(raw.contains('无关作品标签'), isFalse);

        final reloaded = (await RecommendStore(
          kv: kv,
          nowMs: () => 1700001000000,
        ).inspectState()).state;
        expect(reloaded.folderSnapshot?.wholeFolder, isTrue);
        expect(reloaded.folderSnapshot?.taggedWorkIds, ids);
        expect(reloaded.folderSnapshot?.missingTagCount, 3);
        expect(reloaded.folderSnapshot?.fetchedTags, <int, List<String>>{
          620: const <String>['远端 标签'],
        });
      },
    );

    test(
      'rejects malformed and oversized whole-folder snapshots without write',
      () async {
        expect(
          () => RecommendFolderSnapshot.fromJson(<String, Object?>{
            'fid': 1,
            'name': 'x',
            'ids': <int>[1],
            'miss': 0,
            'whole': 'yes',
          }),
          throwsFormatException,
        );
        expect(
          () => RecommendFolderSnapshot.fromJson(<String, Object?>{
            'fid': 1,
            'name': 'x',
            'ids': <int>[1],
            'miss': 0,
            'whole': true,
            'ftags': <String, Object?>{
              'bad': <String>['a'],
            },
          }),
          throwsFormatException,
        );
        expect(
          () => RecommendFolderSnapshot.fromJson(<String, Object?>{
            'fid': 1,
            'name': 'x',
            'ids': List<int>.generate(maxWholeFolderWorks + 1, (i) => i + 1),
            'miss': 0,
            'whole': true,
          }),
          throwsFormatException,
        );
        expect(
          () => RecommendFolderSnapshot.fromJson(<String, Object?>{
            'fid': 1,
            'name': 'x',
            'ids': <int>[1, 2],
            'miss': maxWholeFolderWorks - 1,
            'whole': true,
          }),
          throwsFormatException,
        );

        final kv = _FakeKv();
        final store = RecommendStore(kv: kv, nowMs: () => 1700001000000);
        await store.setEnabled(true);
        final writesBefore = kv.writeCalls;
        await expectLater(
          () => store.saveFolderSnapshot(
            RecommendFolderSnapshot(
              folderId: 1,
              folderName: '超限',
              taggedWorkIds: const <int>[1, 2],
              missingTagCount: maxWholeFolderWorks,
              wholeFolder: true,
            ),
          ),
          throwsArgumentError,
        );
        expect(kv.writeCalls, writesBefore);
      },
    );

    test('corrupt whole-folder ftags in KV stays rejected safely', () async {
      final kv = _FakeKv();
      kv.values[labTagRecommendPropertyKey] = jsonEncode(<String, Object?>{
        'v': 1,
        'enabled': true,
        'folder': <String, Object?>{
          'fid': 1,
          'name': '坏数据',
          'ids': <int>[1],
          'miss': 0,
          'fp': 1,
          'mp': 1,
          'whole': true,
          'ftags': <String, Object?>{'1': 123},
        },
      });
      final inspection = await RecommendStore(kv: kv).inspectState();
      expect(inspection.isHealthy, isFalse);
      expect(inspection.issue, isA<RecommendStorageException>());
    });
  });

  group('scanWholeFolder pure helper', () {
    test(
      'scans >5 pages and >500 unique works with dedup and progress',
      () async {
        final localIds = <int>{for (var i = 1; i <= 620; i++) i};
        final pages = <int, FetchComicResult>{
          1: _page(1, 7, <int>[for (var i = 1; i <= 100; i++) i, 99001]),
          2: _page(2, 7, <int>[
            for (var i = 101; i <= 200; i++) i,
            99001,
            99002,
          ]),
          3: _page(3, 7, <int>[for (var i = 201; i <= 300; i++) i, 1, 2]),
          4: _page(4, 7, <int>[for (var i = 301; i <= 400; i++) i]),
          5: _page(5, 7, <int>[for (var i = 401; i <= 500; i++) i]),
          6: _page(6, 7, <int>[for (var i = 501; i <= 600; i++) i, 99002]),
          7: _page(7, 7, <int>[for (var i = 601; i <= 620; i++) i, 99003]),
        };
        final progress = <(int, int)>[];
        final snap = await scanWholeFolder(
          folderId: 9,
          folderName: '七页测试夹',
          readPage: (page) async => pages[page]!,
          localTaggedIds: localIds,
          checkActive: () {},
          onProgress: (page, maxPage) => progress.add((page, maxPage)),
        );

        expect(snap.wholeFolder, isTrue);
        expect(snap.folderId, 9);
        expect(snap.fetchedPages, 7);
        expect(snap.maxPage, 7);
        expect(snap.taggedWorkIds, <int>[for (var i = 1; i <= 620; i++) i]);
        expect(snap.missingTagCount, 3);
        expect(snap.fetchedTags, isEmpty);
        expect(progress, <(int, int)>[for (var p = 1; p <= 7; p++) (p, 7)]);
      },
    );

    test('handles legitimate empty page 1 of 1', () async {
      final progress = <(int, int)>[];
      final snap = await scanWholeFolder(
        folderId: 0,
        folderName: '',
        readPage: (_) async => _page(1, 1, const <int>[]),
        localTaggedIds: const <int>{},
        checkActive: () {},
        onProgress: (p, m) => progress.add((p, m)),
      );

      expect(snap.wholeFolder, isTrue);
      expect(snap.taggedWorkIds, isEmpty);
      expect(snap.missingTagCount, 0);
      expect(snap.fetchedPages, 1);
      expect(snap.maxPage, 1);
      expect(progress, <(int, int)>[(1, 1)]);
    });

    test(
      'rejects invalid folderId, malformed pages, loops, and read errors',
      () async {
        await expectLater(
          () => scanWholeFolder(
            folderId: -1,
            folderName: 'bad',
            readPage: (_) async => _page(1, 1, const <int>[1]),
            localTaggedIds: const <int>{1},
            checkActive: () {},
          ),
          throwsArgumentError,
        );

        await expectLater(
          () => scanWholeFolder(
            folderId: 1,
            folderName: 'mismatch',
            readPage: (_) async => _page(2, 3, const <int>[1]),
            localTaggedIds: const <int>{1},
            checkActive: () {},
          ),
          throwsFormatException,
        );

        await expectLater(
          () => scanWholeFolder(
            folderId: 1,
            folderName: 'badMax',
            readPage: (_) async =>
                _page(1, maxWholeFolderWorks + 1, const <int>[1]),
            localTaggedIds: const <int>{1},
            checkActive: () {},
          ),
          throwsFormatException,
        );

        await expectLater(
          () => scanWholeFolder(
            folderId: 1,
            folderName: 'emptyPage2',
            readPage: (p) async => p == 1
                ? _page(1, 2, const <int>[1])
                : _page(2, 2, const <int>[]),
            localTaggedIds: const <int>{1},
            checkActive: () {},
          ),
          throwsFormatException,
        );

        await expectLater(
          () => scanWholeFolder(
            folderId: 1,
            folderName: 'noValidIds',
            readPage: (_) async => _page(1, 1, const <int>[0, -1]),
            localTaggedIds: const <int>{},
            checkActive: () {},
          ),
          throwsFormatException,
        );

        await expectLater(
          () => scanWholeFolder(
            folderId: 1,
            folderName: 'mixedInvalidId',
            readPage: (_) async => _page(1, 1, const <int>[1, 0]),
            localTaggedIds: const <int>{1},
            checkActive: () {},
          ),
          throwsFormatException,
        );

        await expectLater(
          () => scanWholeFolder(
            folderId: 1,
            folderName: 'repeatLoop',
            readPage: (p) async => _page(p, 2, const <int>[10, 11]),
            localTaggedIds: const <int>{10},
            checkActive: () {},
          ),
          throwsFormatException,
        );

        await expectLater(
          () => scanWholeFolder(
            folderId: 1,
            folderName: 'boom',
            readPage: (_) async => throw StateError('page failure'),
            localTaggedIds: const <int>{},
            checkActive: () {},
          ),
          throwsStateError,
        );
      },
    );

    test(
      'rejects folder exceeding maxWholeFolderWorks instead of truncating',
      () async {
        const chunk = 10000;
        await expectLater(
          () => scanWholeFolder(
            folderId: 1,
            folderName: 'oversized',
            readPage: (p) async {
              final start = (p - 1) * chunk + 1;
              final count = p == 11 ? 1 : chunk;
              return _page(p, 11, List<int>.generate(count, (i) => start + i));
            },
            localTaggedIds: const <int>{},
            checkActive: () {},
          ),
          throwsStateError,
        );
      },
    );
  });

  group('scanWholeFolder cachedTags, readTags, and checkActive', () {
    test(
      'prefers localTaggedIds over cachedTags, fetches only unmatched once',
      () async {
        final tagLoader = _FakeTagLoader((id) async {
          await Future<void>.microtask(() {});
          if (id == 30) return const <String>['  远端A  ', '远端A'];
          if (id == 40) return const <String>['   ', ''];
          return const <String>['远端B'];
        });
        final tagProgress = <(int, int)>[];

        final snap = await scanWholeFolder(
          folderId: 3,
          folderName: '标签补全',
          readPage: (p) async => p == 1
              ? _page(1, 2, const <int>[10, 20, 30, 40])
              : _page(2, 2, const <int>[30, 40, 50, 20]),
          localTaggedIds: const <int>{10},
          cachedTags: const <int, List<String>>{
            10: <String>['应被忽略'],
            20: <String>['  缓存\t标签  ', '缓存 标签'],
            30: <String>['   '],
          },
          readTags: tagLoader.call,
          checkActive: () {},
          onTagProgress: (done, total) => tagProgress.add((done, total)),
        );

        expect(tagLoader.calls, <int>[30, 40, 50]);
        expect(tagLoader.maxConcurrent, 1);
        expect(tagProgress, <(int, int)>[(1, 3), (2, 3), (3, 3)]);
        expect(snap.taggedWorkIds, <int>[10, 20, 30, 50]);
        expect(snap.missingTagCount, 1);
        expect(snap.fetchedTags, <int, List<String>>{
          20: const <String>['缓存 标签'],
          30: const <String>['远端A'],
          50: const <String>['远端B'],
        });
        expect(snap.fetchedTags.containsKey(10), isFalse);
        expect(snap.fetchedTags.containsKey(40), isFalse);
      },
    );

    test('readTags failure and checkActive abort immediately', () async {
      await expectLater(
        () => scanWholeFolder(
          folderId: 4,
          folderName: 'detailFail',
          readPage: (_) async => _page(1, 1, const <int>[1, 2]),
          localTaggedIds: const <int>{},
          readTags: (id) async =>
              id == 2 ? throw StateError('detail boom') : const <String>['a'],
          checkActive: () {},
        ),
        throwsStateError,
      );

      var active = true;
      var readCount = 0;
      await expectLater(
        () => scanWholeFolder(
          folderId: 5,
          folderName: 'stalePage',
          readPage: (p) async {
            readCount++;
            return _page(p, 3, <int>[p]);
          },
          localTaggedIds: const <int>{1, 2, 3},
          onProgress: (p, _) {
            if (p == 1) active = false;
          },
          checkActive: () {
            if (!active) throw const RecommendFolderSessionChangedException();
          },
        ),
        throwsA(isA<RecommendFolderSessionChangedException>()),
      );
      expect(readCount, 1);

      var tagActive = true;
      final tagLoader = _FakeTagLoader((id) async {
        if (id == 100) tagActive = false;
        return const <String>['x'];
      });
      await expectLater(
        () => scanWholeFolder(
          folderId: 6,
          folderName: 'staleTag',
          readPage: (_) async => _page(1, 1, const <int>[100, 101]),
          localTaggedIds: const <int>{},
          readTags: tagLoader.call,
          checkActive: () {
            if (!tagActive) {
              throw const RecommendFolderSessionChangedException();
            }
          },
        ),
        throwsA(isA<RecommendFolderSessionChangedException>()),
      );
      expect(tagLoader.calls, <int>[100]);
    });
  });

  group('large missing-tag confirmation', () {
    test(
      'deduplicates local and cached IDs, then true reads every remaining ID',
      () async {
        final tagLoader = _FakeTagLoader((id) async => <String>['远端$id']);
        final prompts = <int>[];
        final allIds = List<int>.generate(140, (index) => index + 1);
        final snapshot = await scanWholeFolder(
          folderId: 70,
          folderName: '大补全',
          readPage: (page) async => page == 1
              ? _page(1, 2, allIds.take(80).toList())
              : _page(2, 2, <int>[...allIds.skip(60), ...allIds.take(20)]),
          localTaggedIds: <int>{for (var id = 1; id <= 10; id++) id},
          cachedTags: <int, List<String>>{
            for (var id = 11; id <= 20; id++) id: <String>['缓存$id'],
          },
          checkActive: () {},
          readTags: tagLoader.call,
          confirmLargeTagLookup: (missingCount) async {
            prompts.add(missingCount);
            return true;
          },
        );

        expect(prompts, <int>[120]);
        expect(tagLoader.calls, <int>[for (var id = 21; id <= 140; id++) id]);
        expect(tagLoader.calls.toSet(), hasLength(120));

        // Cached tags remain persisted with their exact sanitized values.
        for (var id = 11; id <= 20; id++) {
          expect(snapshot.fetchedTags[id], <String>['缓存$id']);
        }
        // Local tags are already represented by taggedWorkIds and must not be
        // redundantly persisted in fetchedTags.
        for (var id = 1; id <= 10; id++) {
          expect(snapshot.fetchedTags.containsKey(id), isFalse);
        }

        expect(snapshot.taggedWorkIds, allIds);
        expect(snapshot.taggedWorkIds, hasLength(140));
        expect(snapshot.missingTagCount, 0);
        expect(snapshot.fetchedTags.length, 130);
      },
    );

    test('false skips detail reads and small scans never prompt', () async {
      final largeReadCalls = <int>[];
      final largePrompts = <int>[];
      final largeSnapshot = await scanWholeFolder(
        folderId: 71,
        folderName: '拒绝补全',
        readPage: (_) async =>
            _page(1, 1, List<int>.generate(100, (index) => index + 1)),
        localTaggedIds: const <int>{},
        checkActive: () {},
        readTags: (id) async {
          largeReadCalls.add(id);
          return const <String>['不会读取'];
        },
        confirmLargeTagLookup: (missingCount) async {
          largePrompts.add(missingCount);
          return false;
        },
      );
      expect(largePrompts, <int>[100]);
      expect(largeReadCalls, isEmpty);
      expect(largeSnapshot.missingTagCount, 100);

      final smallPrompts = <int>[];
      final smallLoader = _FakeTagLoader((_) async => const <String>['小量']);
      await scanWholeFolder(
        folderId: 72,
        folderName: '小补全',
        readPage: (_) async =>
            _page(1, 1, List<int>.generate(99, (index) => index + 1)),
        localTaggedIds: const <int>{},
        checkActive: () {},
        readTags: smallLoader.call,
        confirmLargeTagLookup: (missingCount) async {
          smallPrompts.add(missingCount);
          return true;
        },
      );
      expect(smallPrompts, isEmpty);
      expect(smallLoader.calls.length, 99);
    });
  });

  group('Controller captureEntireOfficialFolder end-to-end', () {
    test('rejects when opt-in OFF, logged out, or already cancelled', () async {
      final kv = _FakeKv();
      final local = _FakeLocalDataSource(
        _buildDataset(<int, List<String>>{
          1: const <String>['纯爱'],
        }),
      );
      final tagLoader = _FakeTagLoader((_) async => const <String>['x']);
      final folder = _FakeFolderSource(
        isLoggedIn: false,
        onFetchPage: (_, p) async => _page(p, 1, const <int>[1, 2]),
      );
      final controller = _makeController(
        kv: kv,
        local: local,
        folder: folder,
        folderTagLoader: tagLoader.call,
      );

      await expectLater(
        () => controller.captureEntireOfficialFolder(
          folderId: 10,
          folderName: '夹',
          fetchMissingTags: true,
        ),
        throwsStateError,
      );
      expect(local.loadCalls, 0);
      expect(folder.fetchCalls, isEmpty);
      expect(tagLoader.calls, isEmpty);
      expect(kv.writeCalls, 0);

      await controller.setEnabled(true);
      await expectLater(
        () => controller.captureEntireOfficialFolder(
          folderId: 10,
          folderName: '夹',
        ),
        throwsA(isA<RecommendFolderNotLoggedInException>()),
      );

      folder.isLoggedIn = true;
      await expectLater(
        () => controller.captureEntireOfficialFolder(
          folderId: 10,
          folderName: '夹',
          cancelled: () => true,
        ),
        throwsA(isA<RecommendFolderSessionChangedException>()),
      );
      expect(folder.fetchCalls, isEmpty);
    });

    test(
      'prompt cancellation makes no detail requests and keeps prior snapshot',
      () async {
        final kv = _FakeKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            101: const <String>['本地标签'],
          }),
        );
        final folder = _FakeFolderSource(
          onFetchPage: (_, _) async => _page(1, 1, const <int>[101, 202]),
        );
        final tagLoader = _FakeTagLoader((_) async => const <String>['既有标签']);
        final controller = _makeController(
          kv: kv,
          local: local,
          folder: folder,
          folderTagLoader: tagLoader.call,
        );
        await controller.setEnabled(true);
        final prior = await controller.captureEntireOfficialFolder(
          folderId: 73,
          folderName: '原有快照',
          fetchMissingTags: true,
        );
        final writesBefore = kv.writeCalls;
        final rawBefore = kv.values[labTagRecommendPropertyKey];
        tagLoader.calls.clear();
        var promptedWith = 0;
        folder.onFetchPage = (_, _) async =>
            _page(1, 1, List<int>.generate(100, (index) => index + 1000));

        await expectLater(
          () => controller.captureEntireOfficialFolder(
            folderId: 73,
            folderName: '取消补全',
            fetchMissingTags: true,
            confirmLargeTagLookup: (missingCount) async {
              promptedWith = missingCount;
              return null;
            },
          ),
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );

        expect(promptedWith, 100);
        expect(tagLoader.calls, isEmpty);
        expect(kv.writeCalls, writesBefore);
        expect(kv.values[labTagRecommendPropertyKey], rawBefore);
        expect(controller.snapshot.stored.folderSnapshot, prior);
      },
    );

    test(
      'scans >5 pages and >500 works, affects prefs vs 500 cap, reloads and isolates style',
      () async {
        final tagged = <int, List<String>>{
          for (var i = 1; i <= 500; i++) i: const <String>['早期标签'],
          for (var i = 501; i <= 620; i++) i: const <String>['后段标签'],
          // Neutral candidate outside folder to verify ranking boost.
          700: const <String>['中性标签'],
        };
        final pages = <int, FetchComicResult>{
          for (var p = 1; p <= 6; p++)
            p: _page(p, 7, <int>[
              for (var i = (p - 1) * 100 + 1; i <= p * 100; i++) i,
              if (p == 1) 99001,
              if (p == 6) 99001,
            ]),
          7: _page(7, 7, <int>[for (var i = 601; i <= 620; i++) i, 99002]),
        };

        final kv = _FakeKv();
        final local = _FakeLocalDataSource(_buildDataset(tagged));
        final tagLoader = _FakeTagLoader((_) async => const <String>['不应调用']);
        final folder = _FakeFolderSource(
          onFetchPage: (_, p) async => pages[p]!,
        );
        final controller = _makeController(
          kv: kv,
          local: local,
          folder: folder,
          folderTagLoader: tagLoader.call,
        );
        await controller.setEnabled(true);
        final writesBefore = kv.writeCalls;
        final pageProgress = <(int, int)>[];

        final saved = await controller.captureEntireOfficialFolder(
          folderId: 50,
          folderName: '大收藏夹',
          fetchMissingTags: false,
          onProgress: (p, m) => pageProgress.add((p, m)),
        );

        expect(saved.wholeFolder, isTrue);
        expect(saved.fetchedPages, 7);
        expect(saved.maxPage, 7);
        expect(saved.taggedWorkIds.length, 620);
        expect(saved.missingTagCount, 2);
        expect(saved.fetchedTags, isEmpty);
        expect(tagLoader.calls, isEmpty);
        expect(kv.writeCalls, writesBefore + 1);
        expect(pageProgress.length, 7);
        expect(folder.fetchCalls.length, 7);

        final rawKv = kv.values[labTagRecommendPropertyKey]!;
        expect(saved.untaggedWorkIds, equals(const <int>[99001, 99002]));
        expect(rawKv.contains('SYNTH_TITLE_'), isFalse);
        expect(rawKv.contains('example.invalid'), isFalse);

        final snapshotProfile = controller.snapshot.ranking?.profile;
        final lateAffinity = snapshotProfile == null
            ? null
            : snapshotProfile.tagAffinities[snapshotProfile.tagKey('后段标签')];
        expect(lateAffinity, isNotNull);
        expect(lateAffinity!.folderContribution, greaterThan(0));
        final rankedIds = controller.snapshot.rankedItems
            .map((e) => e.workId)
            .toList();
        expect(rankedIds.indexOf(620), lessThan(rankedIds.indexOf(700)));

        // Injected engine with 500 cap honors the cap (late tag ignored).
        final cappedController = _makeController(
          kv: kv,
          local: _FakeLocalDataSource(_buildDataset(tagged)),
          folder: folder,
          engine: const TagRecommendationEngine(
            config: TagEngineConfig(maxFolderWorks: 500),
          ),
        );
        final cappedView = await cappedController.loadView();
        final cappedProfile = cappedView.ranking?.profile;
        final cappedLate = cappedProfile == null
            ? null
            : cappedProfile.tagAffinities[cappedProfile.tagKey('后段标签')];
        expect(cappedLate?.folderContribution ?? 0.0, 0.0);

        // Fresh default controller reload preserves >500 snapshot and affinity.
        final reloaded = _makeController(
          kv: kv,
          local: _FakeLocalDataSource(_buildDataset(tagged)),
          folder: folder,
        );
        final reloadedView = await reloaded.loadView();
        expect(reloadedView.stored.folderSnapshot?.wholeFolder, isTrue);
        expect(reloadedView.stored.folderSnapshot?.taggedWorkIds.length, 620);
        expect(reloadedView.activeFolderMatchedCount, 620);
        expect(reloadedView.totalFolderMissingTagCount, 2);
        final reloadedProfile = reloadedView.ranking?.profile;
        expect(
          reloadedProfile == null
              ? null
              : reloadedProfile
                    .tagAffinities[reloadedProfile.tagKey('后段标签')]
                    ?.folderContribution,
          greaterThan(0),
        );

        // Style isolation: new style has no snapshot or folder contribution.
        await reloaded.createStyle('分支风格');
        expect(reloaded.snapshot.stored.folderSnapshot, isNull);
        final branchProfile = reloaded.snapshot.ranking?.profile;
        expect(
          (branchProfile == null
                  ? null
                  : branchProfile
                        .tagAffinities[branchProfile.tagKey('后段标签')]
                        ?.folderContribution) ??
              0.0,
          0.0,
        );
        await reloaded.switchStyle(recommendDefaultStyleId);
        expect(
          reloaded.snapshot.stored.folderSnapshot?.taggedWorkIds.length,
          620,
        );
        final switchedBackProfile = reloaded.snapshot.ranking?.profile;
        expect(
          switchedBackProfile == null
              ? null
              : switchedBackProfile
                    .tagAffinities[switchedBackProfile.tagKey('后段标签')]
                    ?.folderContribution,
          greaterThan(0),
        );
      },
    );

    test(
      'fetchMissingTags is opt-in, sequential, deduped, reused safely, and reflected in insights',
      () async {
        final kv = _FakeKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            101: const <String>['本地标签'],
          }),
        );
        final tagLoader = _FakeTagLoader((id) async {
          await Future<void>.microtask(() {});
          if (id == 901) return const <String>['远端独有'];
          if (id == 902) return const <String>['   ', ''];
          return const <String>['远端次要'];
        });
        final folder = _FakeFolderSource(
          onFetchPage: (fid, p) async {
            if (fid == 20) {
              return p == 1
                  ? _page(1, 2, const <int>[101, 801, 901, 902])
                  : _page(2, 2, const <int>[901, 902, 903, 801]);
            }
            return _page(1, 1, const <int>[101, 901]);
          },
        );
        final controller = _makeController(
          kv: kv,
          local: local,
          folder: folder,
          folderTagLoader: tagLoader.call,
        );
        await controller.setEnabled(true);
        // Active explicit feedback on a work NOT in local dataset counts as known.
        await controller.setFeedback(
          workId: 801,
          vote: TagFeedbackVote.like,
          tags: const <String>['反馈已知'],
        );

        final optOutSnap = await controller.captureEntireOfficialFolder(
          folderId: 20,
          folderName: '默认不拉取',
          fetchMissingTags: false,
        );
        expect(tagLoader.calls, isEmpty);
        expect(optOutSnap.taggedWorkIds, <int>[101, 801]);
        expect(optOutSnap.fetchedTags, isEmpty);
        expect(optOutSnap.fetchedTags.containsKey(801), isFalse);
        expect(optOutSnap.fetchedTags.containsKey(901), isFalse);
        expect(optOutSnap.fetchedTags.containsKey(902), isFalse);
        expect(optOutSnap.fetchedTags.containsKey(903), isFalse);
        expect(optOutSnap.missingTagCount, 3);
        final optOutProfile = controller.snapshot.ranking?.profile;
        expect(
          optOutProfile == null
              ? null
              : optOutProfile
                    .tagAffinities[optOutProfile.tagKey('反馈已知')]
                    ?.explicitContribution,
          greaterThan(0),
        );

        final tagProgress = <(int, int)>[];
        final fetchedSnap = await controller.captureEntireOfficialFolder(
          folderId: 20,
          folderName: '启用补全',
          fetchMissingTags: true,
          onTagProgress: (done, total) => tagProgress.add((done, total)),
        );
        expect(tagLoader.calls, <int>[901, 902, 903]);
        expect(tagLoader.maxConcurrent, 1);
        expect(tagProgress, <(int, int)>[(1, 3), (2, 3), (3, 3)]);
        expect(fetchedSnap.missingTagCount, 1);
        expect(fetchedSnap.fetchedTags.containsKey(801), isFalse);
        expect(fetchedSnap.fetchedTags.containsKey(901), isTrue);
        expect(fetchedSnap.fetchedTags.containsKey(902), isFalse);
        expect(fetchedSnap.fetchedTags[901], const <String>['远端独有']);
        expect(fetchedSnap.fetchedTags[903], const <String>['远端次要']);
        final fetchedProfile = controller.snapshot.ranking?.profile;
        expect(
          fetchedProfile == null
              ? null
              : fetchedProfile
                    .tagAffinities[fetchedProfile.tagKey('反馈已知')]
                    ?.explicitContribution,
          greaterThan(0),
        );
        expect(
          fetchedProfile == null
              ? null
              : fetchedProfile
                    .tagAffinities[fetchedProfile.tagKey('远端独有')]
                    ?.folderContribution,
          greaterThan(0),
        );
        expect(controller.snapshot.totalFolderMissingTagCount, 1);

        // Re-analysis of SAME folder in SAME style reuses fetchedTags.
        tagLoader.calls.clear();
        await controller.captureEntireOfficialFolder(
          folderId: 20,
          folderName: '启用补全',
          fetchMissingTags: true,
        );
        expect(tagLoader.calls, <int>[902]);

        // DIFFERENT folder in SAME style must not reuse folder 20's fetchedTags.
        tagLoader.calls.clear();
        await controller.captureEntireOfficialFolder(
          folderId: 21,
          folderName: '另一夹',
          fetchMissingTags: true,
        );
        expect(tagLoader.calls, <int>[901]);

        // DIFFERENT style scanning folder 20 must not reuse default style tags.
        await controller.createStyle('新风格');
        tagLoader.calls.clear();
        await controller.captureEntireOfficialFolder(
          folderId: 20,
          folderName: '新风格夹',
          fetchMissingTags: true,
        );
        expect(tagLoader.calls, <int>[801, 901, 902, 903]);

        // Reload retains fetchedTags affinity on default style.
        final reloaded = _makeController(
          kv: kv,
          local: _FakeLocalDataSource(
            _buildDataset(<int, List<String>>{
              101: const <String>['本地标签'],
            }),
          ),
          folder: folder,
        );
        await reloaded.loadView();
        await reloaded.switchStyle(recommendDefaultStyleId);
        expect(
          reloaded.snapshot.stored.folderSnapshot?.fetchedTags[901],
          const <String>['远端独有'],
        );
        final reloadedProfile = reloaded.snapshot.ranking?.profile;
        expect(
          reloadedProfile == null
              ? null
              : reloadedProfile
                    .tagAffinities[reloadedProfile.tagKey('远端独有')]
                    ?.folderContribution,
          greaterThan(0),
        );
      },
    );

    test(
      'failed page, repeat loop, failed detail, cancel, and session change keep prior snapshot',
      () async {
        final kv = _FakeKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            101: const <String>['本地标签'],
          }),
        );
        final folder = _FakeFolderSource(
          onFetchPage: (_, p) async => _page(p, 1, const <int>[101, 202]),
        );
        var tagLoaderImpl = (int id) async => const <String>['既有标签'];
        // Advance beyond the page resume TTL between independent failures.
        var clock = DateTime.fromMillisecondsSinceEpoch(1700001000000);
        final controller = _makeController(
          clock: () => clock,
          kv: kv,
          local: local,
          folder: folder,
          folderTagLoader: (id) => tagLoaderImpl(id),
        );
        await controller.setEnabled(true);

        final prior = await controller.captureEntireOfficialFolder(
          folderId: 10,
          folderName: '原始快照',
          fetchMissingTags: true,
        );
        expect(prior.taggedWorkIds, <int>[101, 202]);
        expect(prior.fetchedTags, <int, List<String>>{
          202: const <String>['既有标签'],
        });
        final writesAfterPrior = kv.writeCalls;
        final rawAfterPrior = kv.values[labTagRecommendPropertyKey];

        // 1) Page 2 throws.
        folder.onFetchPage = (_, p) async => p == 1
            ? _page(1, 2, const <int>[101, 303])
            : throw StateError('page error');
        await expectLater(
          () => controller.captureEntireOfficialFolder(
            folderId: 10,
            folderName: '失败页',
          ),
          throwsStateError,
        );

        clock = clock.add(const Duration(hours: 1));
        // 2) Repeated page loop.
        folder.onFetchPage = (_, p) async => _page(p, 2, const <int>[101, 303]);
        await expectLater(
          () => controller.captureEntireOfficialFolder(
            folderId: 10,
            folderName: '重复页',
          ),
          throwsFormatException,
        );

        clock = clock.add(const Duration(hours: 1));
        // 3) Detail loader network failure aborts and preserves prior snapshot.
        folder.onFetchPage = (_, p) async => _page(p, 1, const <int>[101, 404]);
        tagLoaderImpl = (_) async =>
            throw const SocketException('detail network error');
        await expectLater(
          () => controller.captureEntireOfficialFolder(
            folderId: 10,
            folderName: '详情失败',
            fetchMissingTags: true,
          ),
          throwsA(isA<SocketException>()),
        );

        clock = clock.add(const Duration(hours: 1));
        // 4) Cancelled mid-scan.
        var cancelNow = false;
        folder.onFetchPage = (_, p) async => p == 1
            ? _page(1, 2, const <int>[101])
            : _page(2, 2, const <int>[505]);
        await expectLater(
          () => controller.captureEntireOfficialFolder(
            folderId: 10,
            folderName: '取消扫描',
            cancelled: () => cancelNow,
            onProgress: (p, _) {
              if (p == 1) cancelNow = true;
            },
          ),
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );

        clock = clock.add(const Duration(hours: 1));
        // 5) Cancelled during tag fetch.
        var cancelTag = false;
        folder.onFetchPage = (_, p) async => _page(p, 1, const <int>[101, 404]);
        tagLoaderImpl = (_) async {
          cancelTag = true;
          return const <String>['新标签'];
        };
        await expectLater(
          () => controller.captureEntireOfficialFolder(
            folderId: 10,
            folderName: '取消补全',
            fetchMissingTags: true,
            cancelled: () => cancelTag,
          ),
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );

        clock = clock.add(const Duration(hours: 1));
        // 6) Session scope changes mid-scan.
        folder.onFetchPage = (_, p) async {
          folder.sessionScopeKey = 'https://example.invalid|success|other_user';
          return _page(p, 1, const <int>[101, 606]);
        };
        await expectLater(
          () => controller.captureEntireOfficialFolder(
            folderId: 10,
            folderName: '会话切换',
          ),
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );

        // Prior snapshot must remain completely untouched.
        expect(kv.writeCalls, writesAfterPrior);
        expect(kv.values[labTagRecommendPropertyKey], rawAfterPrior);
        expect(controller.snapshot.stored.folderSnapshot, prior);
      },
    );

    test(
      'style switch while in flight aborts capture without mutating either style',
      () async {
        final kv = _FakeKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            101: const <String>['本地标签'],
          }),
        );
        final gate = Completer<FetchComicResult>();
        final started = Completer<void>();
        final folder = _FakeFolderSource(
          onFetchPage: (_, _) {
            if (!started.isCompleted) started.complete();
            return gate.future;
          },
        );
        final controller = _makeController(
          kv: kv,
          local: local,
          folder: folder,
        );
        await controller.setEnabled(true);

        final pending = controller.captureEntireOfficialFolder(
          folderId: 15,
          folderName: '在途扫描',
        );
        await started.future;
        await controller.createStyle('切换后风格');
        final activeAfterSwitch = controller.activeStyleId;
        gate.complete(_page(1, 1, const <int>[101]));

        await expectLater(
          pending,
          throwsA(isA<RecommendFolderSessionChangedException>()),
        );
        expect(controller.activeStyleId, activeAfterSwitch);
        expect(controller.snapshot.stored.folderSnapshot, isNull);
        await controller.switchStyle(recommendDefaultStyleId);
        expect(controller.snapshot.stored.folderSnapshot, isNull);
      },
    );

    test(
      'feedback tags never persist in fetchedTags and stop applying once retracted',
      () async {
        final kv = _FakeKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            101: const <String>['本地标签'],
          }),
        );
        final tagLoader = _FakeTagLoader((id) async {
          if (id == 801) return const <String>['站点标签801'];
          return const <String>['远端独有'];
        });
        final folder = _FakeFolderSource(
          onFetchPage: (_, p) async => _page(1, 1, const <int>[101, 801, 901]),
        );
        final controller = _makeController(
          kv: kv,
          local: local,
          folder: folder,
          folderTagLoader: tagLoader.call,
        );
        await controller.setEnabled(true);
        await controller.setFeedback(
          workId: 801,
          vote: TagFeedbackVote.like,
          tags: const <String>['反馈已知'],
        );

        final optOutSnap = await controller.captureEntireOfficialFolder(
          folderId: 20,
          folderName: '反馈隔离',
          fetchMissingTags: false,
        );
        expect(optOutSnap.taggedWorkIds, <int>[101, 801]);
        expect(optOutSnap.fetchedTags, isEmpty);
        expect(
          kv.values[labTagRecommendPropertyKey]!.contains('ftags'),
          isFalse,
        );
        final beforeRetractProfile = controller.snapshot.ranking?.profile;
        expect(
          beforeRetractProfile == null
              ? null
              : beforeRetractProfile
                    .tagAffinities[beforeRetractProfile.tagKey('反馈已知')]
                    ?.explicitContribution,
          greaterThan(0),
        );

        final optInSnap = await controller.captureEntireOfficialFolder(
          folderId: 20,
          folderName: '反馈隔离',
          fetchMissingTags: true,
        );
        expect(tagLoader.calls, <int>[901]);
        expect(optInSnap.fetchedTags.containsKey(801), isFalse);
        expect(optInSnap.fetchedTags[901], const <String>['远端独有']);

        // Retracting feedback immediately stops live folder contribution and
        // makes 801 eligible for explicit tag fetch on the next opt-in scan.
        await controller.setFeedback(
          workId: 801,
          vote: TagFeedbackVote.neutral,
          tags: const <String>['反馈已知'],
        );
        expect(
          controller.snapshot.stored.folderSnapshot?.fetchedTags.containsKey(
            801,
          ),
          isFalse,
        );
        final afterRetractProfile = controller.snapshot.ranking?.profile;
        expect(
          (afterRetractProfile == null
                  ? null
                  : afterRetractProfile
                        .tagAffinities[afterRetractProfile.tagKey('反馈已知')]
                        ?.folderContribution) ??
              0.0,
          0.0,
        );
        expect(controller.snapshot.totalFolderMissingTagCount, 1);

        tagLoader.calls.clear();
        final afterRetractSnap = await controller.captureEntireOfficialFolder(
          folderId: 20,
          folderName: '反馈隔离',
          fetchMissingTags: true,
        );
        expect(tagLoader.calls, <int>[801]);
        expect(afterRetractSnap.fetchedTags[801], const <String>['站点标签801']);
        expect(afterRetractSnap.fetchedTags[901], const <String>['远端独有']);
      },
    );

    test(
      'does not reuse fetchedTags on cold start, unknown scope, or after account change',
      () async {
        final kv = _FakeKv();
        final local = _FakeLocalDataSource(
          _buildDataset(<int, List<String>>{
            101: const <String>['本地标签'],
          }),
        );
        final tagLoader = _FakeTagLoader((_) async => const <String>['远端独有']);
        final folder = _FakeFolderSource(
          sessionScopeKey: 'https://example.invalid|success|user_a',
          onFetchPage: (_, _) async => _page(1, 1, const <int>[101, 901]),
        );
        final controller = _makeController(
          kv: kv,
          local: local,
          folder: folder,
          folderTagLoader: tagLoader.call,
        );
        await controller.setEnabled(true);
        await controller.captureEntireOfficialFolder(
          folderId: 20,
          folderName: '作用域测试',
          fetchMissingTags: true,
        );
        expect(tagLoader.calls, <int>[901]);

        // Cold start with persisted snapshot must fail closed and re-fetch.
        final restarted = _makeController(
          kv: kv,
          local: local,
          folder: folder,
          folderTagLoader: tagLoader.call,
        );
        tagLoader.calls.clear();
        await restarted.captureEntireOfficialFolder(
          folderId: 20,
          folderName: '作用域测试',
          fetchMissingTags: true,
        );
        expect(tagLoader.calls, <int>[901]);

        // Account/scope change on the same controller must not reuse prior tags.
        folder.sessionScopeKey = 'https://example.invalid|success|user_b';
        tagLoader.calls.clear();
        await restarted.captureEntireOfficialFolder(
          folderId: 20,
          folderName: '作用域测试',
          fetchMissingTags: true,
        );
        expect(tagLoader.calls, <int>[901]);

        // Unknown (empty) scope must never record or reuse cached tags.
        folder.sessionScopeKey = '';
        tagLoader.calls.clear();
        await restarted.captureEntireOfficialFolder(
          folderId: 20,
          folderName: '作用域测试',
          fetchMissingTags: true,
        );
        expect(tagLoader.calls, <int>[901]);
        tagLoader.calls.clear();
        await restarted.captureEntireOfficialFolder(
          folderId: 20,
          folderName: '作用域测试',
          fetchMissingTags: true,
        );
        expect(tagLoader.calls, <int>[901]);
      },
    );

    test(
      'legacy quick captureOfficialFolderBatch keeps 5-page and 500-ID cap',
      () async {
        final tagged = <int, List<String>>{
          for (var i = 1; i <= 620; i++) i: const <String>['标签'],
        };
        final kv = _FakeKv();
        final local = _FakeLocalDataSource(_buildDataset(tagged));
        final folder = _FakeFolderSource(
          onFetchPage: (_, p) async => _page(p, 7, <int>[
            for (var i = (p - 1) * 100 + 1; i <= p * 100; i++) i,
          ]),
        );
        final controller = _makeController(
          kv: kv,
          local: local,
          folder: folder,
        );
        await controller.setEnabled(true);

        final quick = await controller.captureOfficialFolderBatch(
          folderId: 50,
          folderName: '快速快照',
          startPage: 1,
          appendToExisting: false,
          maxPages: 10,
        );
        expect(quick.wholeFolder, isFalse);
        expect(quick.fetchedPages, 5);
        expect(quick.taggedWorkIds.length, 500);
        expect(folder.fetchCalls.length, 5);
      },
    );

    test(
      '_buildWholeFolderTagReader stops retrying immediately when governor circuit opens',
      () async {
        var tagFetchCalls = 0;
        final source = _CircuitTestAccountFolderSource(
          onFetchPage: (_, p) async => _page(p, 1, const <int>[701]),
          onFetchComicTags: (id) async {
            tagFetchCalls++;
            throw const site.SiteHttpException(
              'HTTP 429 Too Many Requests',
              statusCode: 429,
            );
          },
        );
        var clock = DateTime.utc(2026, 12, 23, 12);
        final governor = RecommendRequestGovernor(
          minInterval: Duration.zero,
          now: () => clock,
          sleep: (d) async {
            clock = clock.add(d);
          },
        );
        final kv = _FakeKv();
        final local = _FakeLocalDataSource(
          _buildDataset(const <int, List<String>>{}),
        );
        final controller = TagRecommendController(
          store: RecommendStore(
            kv: kv,
            nowMs: () => clock.millisecondsSinceEpoch,
          ),
          localDataSource: local,
          folderSource: source,
          requestGovernor: governor,
          sleep: (_) async {},
          tagCanonicalizerLoader: () async => defaultCanonicalizeTag,
          now: () => clock,
        );
        await controller.setEnabled(true);

        await expectLater(
          () => controller.captureEntireOfficialFolder(
            folderId: 88,
            folderName: '熔断测试',
            fetchMissingTags: true,
          ),
          throwsA(isA<site.SiteHttpException>()),
        );

        // Must stop immediately after the first 429 opens the circuit (zero retries).
        expect(tagFetchCalls, 1);
      },
    );
  });
}

class _CircuitTestAccountFolderSource extends AccountOfficialFolderSource {
  final Future<FetchComicResult> Function(int folderId, int page) onFetchPage;
  final Future<List<String>> Function(int id) onFetchComicTags;

  _CircuitTestAccountFolderSource({
    required this.onFetchPage,
    required this.onFetchComicTags,
  });

  @override
  bool get isLoggedIn => true;

  @override
  String get sessionScopeKey => 'https://example.invalid|success|circuit_test';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) =>
      onFetchPage(folderId, page);

  @override
  Future<FetchComicResult> Function(int page) favoritePageReader(
    int folderId, {
    bool Function()? cancelled,
  }) =>
      (int page) => onFetchPage(folderId, page);

  @override
  Future<OfficialFolderComicMetadata> fetchComicMetadata(int id) async {
    final tags = await onFetchComicTags(id);
    return (
      tags: tags,
      pageCount: null,
      favoriteCount: null,
      confirmedEmpty: tags.isEmpty,
    );
  }
}
