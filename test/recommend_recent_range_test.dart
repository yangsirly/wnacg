import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/recommend/tag_engine.dart';
import 'package:wnacg/lab/recommend/whole_folder_scan.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';

class _MemoryKv implements RecommendKvStore {
  String value = '';

  @override
  Future<String> read(String key) async => value;

  @override
  Future<void> write(String key, String next) async {
    value = next;
  }
}

class _FolderSource implements OfficialFolderSource {
  final Map<int, FetchComicResult> pages;
  final List<int> calls = <int>[];

  _FolderSource(this.pages);

  @override
  bool get isLoggedIn => true;

  @override
  String get sessionScopeKey => 'offline-test-scope';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async {
    calls.add(page);
    return pages[page]!;
  }
}

ComicSimple _comic(int id) =>
    ComicSimple(id: id, cover: '', title: 'synthetic-$id', favouriteId: id);

FetchComicResult _page(int current, int max, List<int> ids) => FetchComicResult(
  comics: <ComicSimple>[for (final id in ids) _comic(id)],
  currentPage: current,
  maxPage: max,
);

void main() {
  test(
    'maxBooks keeps newest unique website order and stops before later items',
    () async {
      final pageCalls = <int>[];
      final tagCalls = <int>[];
      final snapshot = await scanWholeFolder(
        folderId: 1,
        folderName: '最近作品',
        maxBooks: 3,
        readPage: (page) async {
          pageCalls.add(page);
          return page == 1
              ? _page(1, 3, <int>[5, 5, 4])
              : _page(2, 3, <int>[3, 2, 1]);
        },
        localTaggedIds: const <int>{},
        cachedTags: const <int, List<String>>{
          1: <String>['must-not-be-read'],
        },
        readTags: (id) async {
          tagCalls.add(id);
          return <String>['remote-$id'];
        },
        checkActive: () {},
      );

      expect(pageCalls, <int>[1, 2]);
      expect(tagCalls, <int>[3, 4, 5]);
      expect(snapshot.taggedWorkIds, <int>[3, 4, 5]);
      expect(snapshot.missingTagCount, 0);
      expect(snapshot.fetchedPages, 2);
      expect(snapshot.maxBooks, 3);
      expect(snapshot.fetchedTags.keys, <int>{3, 4, 5});
    },
  );

  test(
    'cutoff at the final item of a page does not fetch the next page',
    () async {
      final pageCalls = <int>[];
      final snapshot = await scanWholeFolder(
        folderId: 2,
        folderName: '最近作品',
        maxBooks: 2,
        readPage: (page) async {
          pageCalls.add(page);
          return _page(page, 2, page == 1 ? <int>[10, 9] : <int>[8]);
        },
        localTaggedIds: const <int>{10, 9},
        checkActive: () {},
      );

      expect(pageCalls, <int>[1]);
      expect(snapshot.taggedWorkIds, <int>[9, 10]);
      expect(snapshot.fetchedPages, 1);
      expect(snapshot.maxBooks, 2);
    },
  );

  test('uncapped scan still reads the entire folder', () async {
    final pageCalls = <int>[];
    final snapshot = await scanWholeFolder(
      folderId: 3,
      folderName: '全部作品',
      readPage: (page) async {
        pageCalls.add(page);
        return page == 1 ? _page(1, 2, <int>[12, 11]) : _page(2, 2, <int>[10]);
      },
      localTaggedIds: const <int>{12, 11, 10},
      checkActive: () {},
    );

    expect(pageCalls, <int>[1, 2]);
    expect(snapshot.taggedWorkIds, <int>[10, 11, 12]);
    expect(snapshot.maxBooks, isNull);
    expect(snapshot.fetchedPages, 2);
  });

  test(
    'controller persists capped scope metadata and reloads it truthfully',
    () async {
      final kv = _MemoryKv();
      final folder = _FolderSource(<int, FetchComicResult>{
        1: _page(1, 3, <int>[10, 9, 9]),
        2: _page(2, 3, <int>[8, 7]),
      });
      final controller = TagRecommendController(
        store: RecommendStore(kv: kv, nowMs: () => 1700000000000),
        localDataSource: _LocalDataSource(_taggedDataset(<int>[9, 10])),
        folderSource: folder,
        engine: const TagRecommendationEngine(),
        now: () => DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );

      await controller.setEnabled(true);
      final saved = await controller.captureEntireOfficialFolder(
        folderId: 9,
        folderName: '最新两本',
        maxBooks: 2,
      );

      expect(folder.calls, <int>[1]);
      expect(saved.taggedWorkIds, <int>[9, 10]);
      expect(saved.maxBooks, 2);
      final raw = jsonDecode(kv.value) as Map<String, dynamic>;
      final folderJson = raw['folder'] as Map<String, dynamic>;
      expect(folderJson['lim'], 2);

      final reloaded = (await RecommendStore(kv: kv).inspectState()).state;
      expect(reloaded.folderSnapshot?.wholeFolder, isTrue);
      expect(reloaded.folderSnapshot?.maxBooks, 2);
      expect(reloaded.folderSnapshot?.taggedWorkIds, <int>[9, 10]);
    },
  );
}

class _LocalDataSource implements RecommendLocalDataSource {
  final RecommendLocalDataset dataset;

  _LocalDataSource(this.dataset);

  @override
  Future<RecommendLocalDataset> loadTaggedLocalData({
    int historyLimit = defaultRecommendHistoryLimit,
  }) async => dataset;
}

RecommendLocalDataset _taggedDataset(List<int> ids) =>
    buildRecommendLocalDataset(<ShelfItem>[
      for (final id in ids)
        ShelfItem(
          comicId: id,
          title: 'synthetic-local-$id',
          coverUrl: '',
          localCoverPath: '',
          hasLocalCover: false,
          history: null,
          download: null,
          marker: ShelfMarker(tags: <String>['synthetic-tag-$id']),
          readingState: classifyShelfSignals(
            history: null,
            download: null,
          ).readingState,
          downloadState: classifyShelfSignals(
            history: null,
            download: null,
          ).downloadState,
          classificationBasis: classifyShelfSignals(
            history: null,
            download: null,
          ).basis,
        ),
    ]);
