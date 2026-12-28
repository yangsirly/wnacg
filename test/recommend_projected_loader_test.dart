import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wnacg/backend/downloads.dart' show downloadStatusSuccess;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_models.dart';
import 'package:wnacg/lab/recommend/recommend_repository.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/lab/recommend/recommend_store.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/download_info_screen.dart';

import 'support/shelf_fakes.dart';

class _RecordedQuery {
  final String table;
  final List<String>? columns;
  final String? where;
  final String? orderBy;
  final int? limit;

  const _RecordedQuery({
    required this.table,
    required this.columns,
    required this.where,
    required this.orderBy,
    required this.limit,
  });
}

/// Recording [Database] proxy capturing every `query` and `rawQuery` call so
/// tests can assert column projection, query count, and SQL query plans.
class _RecordingDatabase implements Database {
  final Database _inner;
  final List<_RecordedQuery> queries = <_RecordedQuery>[];
  final List<String> rawQueries = <String>[];

  _RecordingDatabase(this._inner);

  void reset() {
    queries.clear();
    rawQueries.clear();
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    queries.add(
      _RecordedQuery(
        table: table,
        columns: columns == null ? null : List<String>.unmodifiable(columns),
        where: where,
        orderBy: orderBy,
        limit: limit,
      ),
    );
    return _inner.query(
      table,
      distinct: distinct,
      columns: columns,
      where: where,
      whereArgs: whereArgs,
      groupBy: groupBy,
      having: having,
      orderBy: orderBy,
      limit: limit,
      offset: offset,
    );
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async {
    rawQueries.add(sql);
    return _inner.rawQuery(sql, arguments);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(
    'Unexpected Database call: ${invocation.memberName}',
  );
}

class _CountingShelfKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};
  int readCalls = 0;

  @override
  Future<String> read(String key) async {
    readCalls++;
    return data[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

class _FakeShelfRepository extends FakeShelfRepository {
  final ShelfSnapshot snapshot;
  int loadCalls = 0;

  _FakeShelfRepository(this.snapshot);

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    loadCalls++;
    return snapshot;
  }
}

class _FakeOfficialFolderSource implements OfficialFolderSource {
  @override
  bool get isLoggedIn => false;

  @override
  String get sessionScopeKey => '';

  @override
  Future<List<FavoritesPartitionDto>> listFolders() async =>
      const <FavoritesPartitionDto>[];

  @override
  Future<FetchComicResult> fetchFolderPage(int folderId, int page) async =>
      throw UnimplementedError();
}

class _ThrowingComicTagCache extends ComicTagCache {
  @override
  Future<Map<int, ComicTagCacheEntry>> lookupEntryBatchAsync(
    String origin,
    Iterable<int> workIds, {
    bool allowExpiredNonEmpty = false,
    int? nowMs,
    Duration? ttlOverride,
  }) async {
    throw StateError('simulated tag cache failure');
  }
}

Future<void> _seedDownload(
  Database db, {
  required int id,
  required String title,
  String host = 'https://example.invalid',
  String cover = 'https://img.example.invalid/cover.jpg',
  String coverPath = '/tmp/local_cover.jpg',
  bool coverDownload = true,
  int status = downloadStatusSuccess,
  bool fetchedInfo = true,
  bool fetchPage = true,
  int pageCount = 24,
  int pageDown = 24,
  List<String> labels = const <String>['同人誌'],
  List<String> tags = const <String>['纯爱', '校园'],
  int createdAt = 1700000000000,
  int updatedAt = 1700000005000,
}) async {
  await db.insert('downloads', <String, Object?>{
    'id': id,
    'host': host,
    'cover': cover,
    'title': title,
    'status': status,
    'cover_download': coverDownload ? 1 : 0,
    'fetched_info': fetchedInfo ? 1 : 0,
    'fetch_page': fetchPage ? 1 : 0,
    'page_count': pageCount,
    'page_down': pageDown,
    'deleting': 0,
    'cover_path': coverPath,
    'labels_json': jsonEncode(labels),
    'tags_json': jsonEncode(tags),
    'description': 'long description payload',
    'created_at': createdAt,
    'updated_at': updatedAt,
  });
}

Future<void> _seedViewLog(
  Database db, {
  required int comicId,
  required String title,
  String cover = 'https://img.example.invalid/history_cover.jpg',
  int lastPage = 5,
  int viewedAt = 1700000010000,
}) async {
  await db.insert('view_log', <String, Object?>{
    'comic_id': comicId,
    'title': title,
    'cover': cover,
    'favourite_id': 0,
    'last_page': lastPage,
    'viewed_at': viewedAt,
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  group('Projected parallel SQLite recommend loader', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'wnacg_recommend_projected_loader_',
      );
      await storage.closeStorage();
      await storage.initStorage(root: tempDir.path);
    });

    tearDown(() async {
      await storage.closeStorage();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'projects only scoring/display columns, drops downloads ORDER BY, avoids temp B-tree sort, and reuses cached markers',
      () async {
        final realDb = storage.db;
        await _seedDownload(
          realDb,
          id: 101,
          title: '下载本A',
          tags: const <String>['纯爱', '校园'],
          labels: const <String>['同人誌', '漢化'],
        );
        // Progress-only view_log for downloaded work 101 -> requires supplemental lookup.
        await _seedViewLog(
          realDb,
          comicId: 101,
          title: '',
          cover: '',
          lastPage: 10,
          viewedAt: 1700000020000,
        );
        // Online browsing history entry.
        await _seedViewLog(
          realDb,
          comicId: 202,
          title: '在线历史本B',
          cover: 'https://img.example.invalid/b.jpg',
          lastPage: 4,
          viewedAt: 1700000030000,
        );

        final kvStore = _CountingShelfKvStore();
        final laterController = ShelfLaterController(
          store: ShelfMarkerStore(kv: kvStore),
        );
        await laterController.setTags(202, const <String>['奇幻']);
        kvStore.readCalls = 0;

        final recordingDb = _RecordingDatabase(realDb);
        final shelfRepo = SqliteShelfRepository(
          controller: laterController,
          databaseProvider: () => recordingDb,
        );
        final dataSource = ShelfBackedRecommendLocalDataSource(
          shelfRepository: shelfRepo,
          siteOriginProvider: () => '',
        );

        // First load: markers are already cached by laterController -> 0 KV reads.
        final dataset = await dataSource.loadTaggedLocalData(historyLimit: 500);

        expect(kvStore.readCalls, 0);
        expect(dataset.taggedById.keys, containsAll(<int>[101, 202]));
        expect(dataset.knownWorkIds, containsAll(<int>[101, 202]));

        // Verify projected columns on downloads & view_log: no cover, cover_path,
        // host, cover_download, page_down, or labels_json.
        final downloadsQueries = recordingDb.queries
            .where((q) => q.table == 'downloads')
            .toList();
        expect(downloadsQueries, hasLength(1));
        final dlQuery = downloadsQueries.single;
        expect(dlQuery.orderBy, isNull);
        expect(
          dlQuery.columns,
          equals(const <String>[
            'id',
            'title',
            'status',
            'fetched_info',
            'fetch_page',
            'page_count',
            'tags_json',
            'created_at',
            'updated_at',
          ]),
        );
        for (final forbidden in const <String>[
          'host',
          'cover',
          'cover_path',
          'cover_download',
          'page_down',
          'labels_json',
        ]) {
          expect(dlQuery.columns, isNot(contains(forbidden)));
        }

        final viewLogQueries = recordingDb.queries
            .where((q) => q.table == 'view_log')
            .toList();
        expect(viewLogQueries, hasLength(1));
        expect(
          viewLogQueries.single.columns,
          equals(const <String>['comic_id', 'title', 'last_page', 'viewed_at']),
        );

        // Supplemental view_log rawQuery omits `cover`.
        final supplementalRaw = recordingDb.rawQueries
            .where((sql) => sql.contains('WHERE comic_id IN'))
            .toList();
        expect(supplementalRaw, hasLength(1));
        expect(supplementalRaw.single, isNot(contains('cover')));

        // EXPLAIN QUERY PLAN for the projected downloads query must not use a
        // temp B-tree for ORDER BY.
        final planRows = await realDb.rawQuery(
          'EXPLAIN QUERY PLAN '
          'SELECT id, title, status, fetched_info, fetch_page, page_count, '
          'tags_json, created_at, updated_at FROM downloads WHERE deleting = 0',
        );
        final planText = planRows.map((r) => r.values.join(' ')).join('\n');
        expect(planText.toUpperCase(), isNot(contains('USE TEMP B-TREE')));

        // Explicit forceReload: true triggers marker KV reload.
        recordingDb.reset();
        await dataSource.loadTaggedLocalData(
          historyLimit: 500,
          forceReload: true,
        );
        expect(kvStore.readCalls, 1);
      },
    );

    test(
      'produces identical dataset outputs to full SqliteShelfRepository.load',
      () async {
        final realDb = storage.db;
        await _seedDownload(
          realDb,
          id: 301,
          title: '下载本301',
          tags: const <String>['科幻', '机甲'],
          pageCount: 20,
          createdAt: 1700000001000,
          updatedAt: 1700000002000,
        );
        await _seedViewLog(
          realDb,
          comicId: 301,
          title: '',
          cover: '',
          lastPage: 19,
          viewedAt: 1700000009000,
        );
        await _seedViewLog(
          realDb,
          comicId: 302,
          title: '历史本302',
          cover: 'https://img.example.invalid/302.jpg',
          lastPage: 7,
          viewedAt: 1700000015000,
        );
        await _seedViewLog(
          realDb,
          comicId: 303,
          title: '未标注历史本303',
          cover: 'https://img.example.invalid/303.jpg',
          lastPage: 2,
          viewedAt: 1700000016000,
        );

        final kvStore = _CountingShelfKvStore();
        final laterController = ShelfLaterController(
          store: ShelfMarkerStore(kv: kvStore),
        );
        await laterController.setTags(302, const <String>['日常']);

        final shelfRepo = SqliteShelfRepository(controller: laterController);
        final fullSnapshot = await shelfRepo.load(historyLimit: 500);
        final allViewed = await shelfRepo.loadAllViewedComicIds();
        final baseline = buildRecommendLocalDataset(
          fullSnapshot.items,
          shelfStorageIssue: fullSnapshot.storageIssue,
          extraKnownWorkIds: allViewed,
        );

        final projected = await ShelfBackedRecommendLocalDataSource(
          shelfRepository: shelfRepo,
          siteOriginProvider: () => '',
        ).loadTaggedLocalData(historyLimit: 500);

        expect(projected.knownWorkIds, equals(baseline.knownWorkIds));
        expect(
          projected.untaggedLocalCount,
          equals(baseline.untaggedLocalCount),
        );
        expect(
          projected.taggedHistoryCount,
          equals(baseline.taggedHistoryCount),
        );
        expect(
          projected.untaggedHistoryCount,
          equals(baseline.untaggedHistoryCount),
        );
        expect(
          projected.taggedById.keys.toSet(),
          equals(baseline.taggedById.keys.toSet()),
        );
        for (final id in baseline.taggedById.keys) {
          final expectedWork = baseline.taggedById[id]!;
          final actualWork = projected.taggedById[id]!;
          expect(actualWork.displayTitle, equals(expectedWork.displayTitle));
          expect(actualWork.tags, equals(expectedWork.tags));
          expect(actualWork.isFinished, equals(expectedWork.isFinished));
          expect(actualWork.lastPage, equals(expectedWork.lastPage));
          expect(actualWork.totalPages, equals(expectedWork.totalPages));
          expect(actualWork.viewedAt, equals(expectedWork.viewedAt));
          final expectedRec = expectedWork.toEngineReadingRecord();
          final actualRec = actualWork.toEngineReadingRecord();
          expect(actualRec?.workId, equals(expectedRec?.workId));
          expect(actualRec?.tags, equals(expectedRec?.tags));
          expect(actualRec?.lastPage, equals(expectedRec?.lastPage));
          expect(actualRec?.totalPages, equals(expectedRec?.totalPages));
          expect(actualRec?.isFinished, equals(expectedRec?.isFinished));
          expect(actualRec?.viewedAt, equals(expectedRec?.viewedAt));
        }
      },
    );

    test(
      'falls back to ShelfRepository.load for non-SQLite fakes and degrades gracefully on viewedIds/tagCache failures',
      () async {
        final fakeItem = mergeShelfItems(
          histories: const <ShelfHistoryRecord>[
            ShelfHistoryRecord(
              comicId: 501,
              title: 'Fake Comic',
              cover: 'https://img.example.invalid/501.jpg',
              lastPage: 3,
              viewedAt: 1700000000000,
            ),
          ],
          downloads: const <ShelfDownloadRecord>[],
          markers: const <int, ShelfMarker>{
            501: ShelfMarker(tags: <String>['测试']),
          },
        );
        final fakeRepo = _FakeShelfRepository(
          ShelfSnapshot(
            histories: const <ShelfHistoryRecord>[],
            downloads: const <ShelfDownloadRecord>[],
            markers: const <int, ShelfMarker>{},
            items: fakeItem,
            hasMoreHistory: false,
            loadedHistoryLimit: 500,
          ),
        );

        final dataSource = ShelfBackedRecommendLocalDataSource(
          shelfRepository: fakeRepo,
          tagCache: _ThrowingComicTagCache(),
          siteOriginProvider: () => 'https://example.invalid',
          allViewedIdsLoader: () async => throw StateError('viewedIds error'),
        );

        final dataset = await dataSource.loadTaggedLocalData();
        expect(fakeRepo.loadCalls, 1);
        expect(dataset.taggedById.keys, equals(<int>[501]));
        expect(dataset.knownWorkIds, equals(<int>{501}));
      },
    );
  });

  group('On-tap detail hydration', () {
    test(
      'SqliteShelfRepository hydrates full download and history fields by primary key',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'wnacg_recommend_hydrate_unit_',
        );
        await storage.closeStorage();
        await storage.initStorage(root: tempDir.path);
        try {
          final realDb = storage.db;
          await _seedDownload(
            realDb,
            id: 701,
            title: '离线下载本701',
            host: 'https://mirror.example.invalid',
            cover: 'https://img.example.invalid/701.jpg',
            coverPath: '/local/701/cover.jpg',
            coverDownload: true,
            pageCount: 30,
            pageDown: 30,
            labels: const <String>['單行本'],
            tags: const <String>['纯爱'],
          );
          await _seedViewLog(
            realDb,
            comicId: 702,
            title: '在线历史本702',
            cover: 'https://img.example.invalid/702.jpg',
            lastPage: 8,
            viewedAt: 1700000050000,
          );

          final kvStore = _CountingShelfKvStore();
          final laterController = ShelfLaterController(
            store: ShelfMarkerStore(kv: kvStore),
          );
          await laterController.setTags(702, const <String>['奇幻']);

          final repo = SqliteShelfRepository(controller: laterController);
          final core = await repo.loadProjectedCore(historyLimit: 500);
          final projectedItems = mergeShelfItems(
            histories: core.recentHistories,
            downloads: core.downloads,
            markers: core.markers,
          );
          final projectedById = <int, ShelfItem>{
            for (final item in projectedItems) item.comicId: item,
          };

          // Projected items omit cover/host/coverPath/labels.
          final dlProjected = projectedById[701]!;
          expect(dlProjected.download!.host, isEmpty);
          expect(dlProjected.download!.cover, isEmpty);
          expect(dlProjected.download!.coverPath, isEmpty);
          expect(dlProjected.download!.labels, isEmpty);
          expect(dlProjected.coverUrl, isEmpty);

          final onlineProjected = projectedById[702]!;
          expect(onlineProjected.coverUrl, isEmpty);
          expect(onlineProjected.history!.cover, isEmpty);

          // Hydrate download item on demand.
          final dlHydrated = await repo.hydrateItemForDetail(dlProjected);
          expect(dlHydrated.download!.host, 'https://mirror.example.invalid');
          expect(
            dlHydrated.download!.cover,
            'https://img.example.invalid/701.jpg',
          );
          expect(dlHydrated.download!.coverPath, '/local/701/cover.jpg');
          expect(dlHydrated.download!.coverDownload, isTrue);
          expect(dlHydrated.download!.pageDown, 30);
          expect(dlHydrated.download!.labels, equals(const <String>['單行本']));
          expect(dlHydrated.coverUrl, 'https://img.example.invalid/701.jpg');
          expect(dlHydrated.hasLocalCover, isTrue);

          // Hydrate online history item on demand.
          final onlineHydrated = await repo.hydrateItemForDetail(
            onlineProjected,
          );
          expect(
            onlineHydrated.coverUrl,
            'https://img.example.invalid/702.jpg',
          );
          expect(
            onlineHydrated.history!.cover,
            'https://img.example.invalid/702.jpg',
          );
          expect(
            onlineHydrated.toComicSimple().cover,
            'https://img.example.invalid/702.jpg',
          );
        } finally {
          await storage.closeStorage();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    testWidgets(
      'RecommendScreen._openItem hydrates projected download and online items before pushing detail screen',
      (tester) async {
        late Directory tempDir;
        late TagRecommendController controller;

        await tester.runAsync(() async {
          host_config.host = 'https://example.invalid';
          tempDir = await Directory.systemTemp.createTemp(
            'wnacg_recommend_hydrate_widget_',
          );
          await storage.closeStorage();
          await storage.initStorage(root: tempDir.path);
          final realDb = storage.db;
          await _seedDownload(
            realDb,
            id: 801,
            title: '可离线打开本801',
            host: 'https://offline.example.invalid',
            cover: 'https://img.example.invalid/801.jpg',
            coverPath: '/local/801/cover.jpg',
            coverDownload: true,
            pageCount: 18,
            pageDown: 18,
            tags: const <String>['纯爱'],
          );
          await _seedViewLog(
            realDb,
            comicId: 802,
            title: '在线详情本802',
            cover: 'https://img.example.invalid/802.jpg',
            lastPage: 6,
            viewedAt: 1700000090000,
          );

          final kvStore = _CountingShelfKvStore();
          final laterController = ShelfLaterController(
            store: ShelfMarkerStore(kv: kvStore),
          );
          await laterController.setTags(802, const <String>['纯爱']);

          final shelfRepo = SqliteShelfRepository(controller: laterController);
          final localSource = ShelfBackedRecommendLocalDataSource(
            shelfRepository: shelfRepo,
            siteOriginProvider: () => '',
          );
          final store = RecommendStore(nowMs: () => 1700000100000);
          await store.setEnabled(true);

          controller = TagRecommendController(
            store: store,
            localDataSource: localSource,
            folderSource: _FakeOfficialFolderSource(),
            now: () => DateTime.fromMillisecondsSinceEpoch(1700000100000),
          );
        });

        try {
          await tester.pumpWidget(
            MaterialApp(home: RecommendScreen(controllerForTest: controller)),
          );

          // Wait for real SQLite FFI load to populate ranked items.
          for (var i = 0; i < 40; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump();
            if (controller.snapshot.rankedItems.length >= 2) {
              break;
            }
          }
          expect(controller.snapshot.rankedItems.length, 2);

          // Confirm the in-memory ranked items are projected (omitting cover/host).
          final ranked801 = controller.snapshot.rankedItems.firstWhere(
            (e) => e.workId == 801,
          );
          expect(ranked801.localWork.shelfItem.download!.host, isEmpty);
          expect(ranked801.localWork.shelfItem.download!.coverPath, isEmpty);

          // Scroll to and tap downloaded work 801 -> opens DownloadInfoScreen with hydrated DTO.
          await tester.scrollUntilVisible(
            find.text('可离线打开本801'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('可离线打开本801'));
          for (var i = 0; i < 40; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump();
            if (find.byType(DownloadInfoScreen).evaluate().isNotEmpty) {
              break;
            }
          }
          final dlScreen = tester.widget<DownloadInfoScreen>(
            find.byType(DownloadInfoScreen),
          );
          expect(dlScreen.e.id, 801);
          expect(dlScreen.e.host, 'https://offline.example.invalid');
          expect(dlScreen.e.cover, 'https://img.example.invalid/801.jpg');
          expect(dlScreen.e.coverPath, '/local/801/cover.jpg');
          expect(dlScreen.e.pageDown, 18);

          // Pop back to RecommendScreen without pumpAndSettle (avoiding spinner hangs).
          Navigator.of(tester.element(find.byType(DownloadInfoScreen))).pop();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));

          // Scroll to and tap online work 802 -> opens ComicInfoScreen with hydrated cover.
          await tester.scrollUntilVisible(
            find.text('在线详情本802'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('在线详情本802'));
          for (var i = 0; i < 40; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 20)),
            );
            await tester.pump();
            if (find.byType(ComicInfoScreen).evaluate().isNotEmpty) {
              break;
            }
          }
          final comicScreen = tester.widget<ComicInfoScreen>(
            find.byType(ComicInfoScreen),
          );
          expect(comicScreen.comicSimple.id, 802);
          expect(
            comicScreen.comicSimple.cover,
            'https://img.example.invalid/802.jpg',
          );
          expect(comicScreen.comicSimple.title, '在线详情本802');

          // Unmount screens before closing SQLite.
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        } finally {
          await tester.runAsync(() async {
            await storage.closeStorage();
            if (await tempDir.exists()) {
              await tempDir.delete(recursive: true);
            }
          });
        }
      },
    );
  });
}
