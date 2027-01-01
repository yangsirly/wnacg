import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart'
    show downloadStatusFailed, downloadStatusPending, downloadStatusSuccess;
import 'package:wnacg/backend/history.dart' as history;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';

import 'support/shelf_fakes.dart';

class _InMemoryShelfKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};
  int readCount = 0;
  int writeCount = 0;

  @override
  Future<String> read(String key) async {
    readCount++;
    return data[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    writeCount++;
    data[key] = value;
  }
}

class _FakeShelfRepository extends FakeShelfRepository {
  final List<ShelfHistoryRecord> histories;
  final List<ShelfDownloadRecord> downloads;
  final _InMemoryShelfKvStore _kv = _InMemoryShelfKvStore();
  late final ShelfMarkerStore _store;

  _FakeShelfRepository({
    this.histories = const <ShelfHistoryRecord>[],
    this.downloads = const <ShelfDownloadRecord>[],
    Map<int, ShelfMarker>? initialMarkers,
  }) {
    _store = ShelfMarkerStore(kv: _kv, nowMs: () => 1734160000000);
    if (initialMarkers != null && initialMarkers.isNotEmpty) {
      _initialMarkers = Map<int, ShelfMarker>.of(initialMarkers);
    }
  }

  Map<int, ShelfMarker>? _initialMarkers;
  bool _seeded = false;

  Future<void> _ensureSeeded() async {
    if (_seeded) return;
    _seeded = true;
    final seed = _initialMarkers;
    if (seed != null) {
      await seedShelfMarkers(_kv, seed);
    }
  }

  final List<bool> forceReloadMarkersCalls = <bool>[];

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    forceReloadMarkersCalls.add(forceReloadMarkers);
    await _ensureSeeded();
    final markers = (await _store.inspectMarkers()).markers;
    return ShelfSnapshot(
      histories: histories,
      downloads: downloads,
      markers: Map<int, ShelfMarker>.unmodifiable(markers),
      items: mergeShelfItems(
        histories: histories,
        downloads: downloads,
        markers: markers,
      ),
      hasMoreHistory: false,
      loadedHistoryLimit: historyLimit,
    );
  }

  @override
  Future<ShelfLaterMutationResult> setReadLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
  }) async {
    await _ensureSeeded();
    return _store.setReadLaterDetailed(
      comicId,
      readLater,
      titleSnapshot: titleSnapshot,
    );
  }

  @override
  Future<Map<int, ShelfMarker>> undoLaterMutation(
    ShelfLaterMutationResult mutation,
  ) async {
    await _ensureSeeded();
    return _store.undoLaterMutation(mutation);
  }

  @override
  Future<Map<int, ShelfMarker>> setTags(
    int comicId,
    Iterable<String> tags,
  ) async {
    await _ensureSeeded();
    return _store.setTags(comicId, tags);
  }

  @override
  Future<Map<int, ShelfMarker>> removeMarker(int comicId) async {
    await _ensureSeeded();
    return _store.removeMarker(comicId);
  }

  @override
  Future<Map<int, ShelfMarker>> clearAllReadLater() async {
    await _ensureSeeded();
    return _store.clearAllReadLater();
  }

  @override
  Future<Map<int, ShelfMarker>> clearAllMarkers() async {
    await _ensureSeeded();
    return _store.clearAllMarkers();
  }

  @override
  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
  }) async {
    await _ensureSeeded();
    return _store.setReadLaterBatch(
      comicIds,
      readLater,
      titleSnapshots: titleSnapshots,
    );
  }

  @override
  Future<Map<int, ShelfMarker>> undoBatchLaterMutation(
    ShelfBatchLaterMutationResult mutation,
  ) async {
    await _ensureSeeded();
    return _store.undoBatchLaterMutation(mutation);
  }

  @override
  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) async {
    await _ensureSeeded();
    return _store.updateTagsBatch(
      comicIds,
      addTags: addTags,
      removeTags: removeTags,
    );
  }

  @override
  Future<Map<int, ShelfMarker>> removeMarkersBatch(
    Iterable<int> comicIds,
  ) async {
    await _ensureSeeded();
    return _store.removeMarkersBatch(comicIds);
  }
}

ShelfDownloadRecord _download({
  required int id,
  required String title,
  int status = downloadStatusSuccess,
  bool fetchedInfo = true,
  bool fetchPage = true,
  int pageCount = 20,
  int pageDown = 20,
  bool deleting = false,
  List<String> tags = const <String>[],
  int createdAt = 1734100000000,
  int updatedAt = 1734100000000,
}) {
  return ShelfDownloadRecord(
    id: id,
    host: 'https://example.invalid',
    cover: 'https://example.invalid/c/$id.jpg',
    title: title,
    status: status,
    coverDownload: false,
    fetchedInfo: fetchedInfo,
    fetchPage: fetchPage,
    pageCount: pageCount,
    pageDown: pageDown,
    deleting: deleting,
    coverPath: '',
    tags: tags,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );
}

void main() {
  group('Objective signal classification', () {
    test('completed download without view log is strictly unread', () {
      final result = classifyShelfSignals(
        history: null,
        download: _download(id: 1, title: 'Downloaded Unread', pageCount: 24),
      );
      expect(result.readingState, ShelfReadingState.unread);
      expect(result.downloadState, ShelfDownloadState.completed);
      expect(result.basis, contains('无本地阅读记录'));
    });

    test('completed download reaching last page is finished', () {
      final result = classifyShelfSignals(
        history: const ShelfHistoryRecord(
          comicId: 2,
          title: '',
          cover: '',
          lastPage: 23,
          viewedAt: 1734150000000,
        ),
        download: _download(id: 2, title: 'Finished Comic', pageCount: 24),
      );
      expect(result.readingState, ShelfReadingState.finished);
      expect(result.basis, contains('24/24'));
    });

    test('history-only item with high last_page is reading, never guessed finished', () {
      final result = classifyShelfSignals(
        history: const ShelfHistoryRecord(
          comicId: 3,
          title: 'Online Only',
          cover: 'https://example.invalid/3.jpg',
          lastPage: 99,
          viewedAt: 1734150000000,
        ),
        download: null,
      );
      expect(result.readingState, ShelfReadingState.reading);
      expect(result.basis, contains('总页数未知'));
    });

    test('detail-only visit (last_page == 0) is unknown, never guessed unread or finished', () {
      final result = classifyShelfSignals(
        history: const ShelfHistoryRecord(
          comicId: 4,
          title: 'Visited Detail Only',
          cover: 'https://example.invalid/4.jpg',
          lastPage: 0,
          viewedAt: 1734150000000,
        ),
        download: _download(id: 4, title: 'Visited Detail Only', pageCount: 16),
      );
      expect(result.readingState, ShelfReadingState.unknown);
      expect(result.basis, contains('未记录翻页进度'));
    });

    test('pending or failed download without view log is unknown, not downloadedUnread', () {
      final pending = classifyShelfSignals(
        history: null,
        download: _download(
          id: 5,
          title: 'Pending',
          status: downloadStatusPending,
          pageCount: 20,
          pageDown: 5,
        ),
      );
      final failed = classifyShelfSignals(
        history: null,
        download: _download(
          id: 6,
          title: 'Failed',
          status: downloadStatusFailed,
          pageCount: 20,
          pageDown: 5,
        ),
      );
      expect(pending.readingState, ShelfReadingState.unknown);
      expect(failed.readingState, ShelfReadingState.unknown);
    });
  });

  group('Merge, filter, and KV marker store', () {
    test('merges progress-only rows onto downloads and drops chapter-only rows', () {
      final items = mergeShelfItems(
        histories: const <ShelfHistoryRecord>[
          // Progress-only row for offline download #10
          ShelfHistoryRecord(
            comicId: 10,
            title: '',
            cover: '',
            lastPage: 5,
            viewedAt: 1734150000000,
          ),
          // Unattached chapter progress row -> must be excluded
          ShelfHistoryRecord(
            comicId: 999,
            title: '',
            cover: '',
            lastPage: 3,
            viewedAt: 1734150000000,
          ),
        ],
        downloads: <ShelfDownloadRecord>[
          _download(id: 10, title: 'Offline Reading', pageCount: 20),
          _download(id: 11, title: 'Deleting Item', deleting: true),
        ],
        markers: const <int, ShelfMarker>{
          12: ShelfMarker(readLater: true, tags: <String>['收藏整理'], updatedAt: 100),
        },
      );

      expect(items.map((e) => e.comicId).toSet(), <int>{10, 12});
      final item10 = items.firstWhere((e) => e.comicId == 10);
      expect(item10.readingState, ShelfReadingState.reading);
      expect(item10.lastPage, 5);

      final item12 = items.firstWhere((e) => e.comicId == 12);
      expect(item12.hasViewRecord, isFalse);
      expect(item12.hasDownload, isFalse);
      expect(item12.hasLocalMarker, isTrue);
      expect(item12.readingState, ShelfReadingState.unknown);
      expect(item12.displayTitle, '漫画 #12');
    });

    test('KV marker store persists minimal non-sensitive JSON and handles corrupt payloads', () async {
      final kv = _InMemoryShelfKvStore();
      final store = ShelfMarkerStore(kv: kv, nowMs: () => 1734160000000);

      await store.setReadLater(42, true);
      await store.setTags(42, <String>['  短篇  ', '短篇', '黑白']);

      final raw = kv.data[labShelfMarkersPropertyKey]!;
      expect(raw, isNotEmpty);
      expect(raw, contains('"42"'));
      expect(raw, contains('"rl":true'));
      expect(raw, isNot(contains('cookie')));
      expect(raw, isNot(contains('http')));

      final loaded = (await store.inspectMarkers()).markers;
      expect(loaded[42]?.readLater, isTrue);
      expect(loaded[42]?.tags, <String>['短篇', '黑白']);

      // Clearing readLater + tags auto-prunes entry and clears KV payload.
      await store.setReadLater(42, false);
      await store.setTags(42, const <String>[]);
      expect((await store.inspectMarkers()).markers, isEmpty);
      expect(kv.data[labShelfMarkersPropertyKey], isEmpty);

      // Corrupt KV string degrades cleanly to empty map.
      kv.data[labShelfMarkersPropertyKey] = '{not-valid-json';
      expect((await store.inspectMarkers()).markers, isEmpty);
    });

    test(
      'setReadLaterBatch performs one KV write, assigns strictly increasing timestamps, and preserves existing timestamps',
      () async {
        final kv = _InMemoryShelfKvStore();
        const fixedNow = 1734160000000;
        final store = ShelfMarkerStore(kv: kv, nowMs: () => fixedNow);

        await seedShelfMarkers(kv, const <int, ShelfMarker>{
          10: ShelfMarker(
            readLater: true,
            laterAddedAt: fixedNow + 50,
            titleSnapshot: '已有作品',
            updatedAt: fixedNow,
          ),
          11: ShelfMarker(
            readLater: false,
            tags: <String>['保留标签'],
            updatedAt: fixedNow,
          ),
        });
        kv.writeCount = 0;

        final result = await store.setReadLaterBatch(
          const <int>[10, 11, 12, 13, 12],
          true,
          titleSnapshots: const <int, String>{
            11: '作品十一',
            12: '作品十二',
            13: '作品十三',
          },
        );

        expect(kv.writeCount, equals(1));
        expect(result.affectedCount, equals(3));

        final markers = result.markers;
        // Existing readLater comic preserves its original laterAddedAt.
        expect(markers[10]?.laterAddedAt, equals(fixedNow + 50));
        expect(markers[10]?.titleSnapshot, equals('已有作品'));

        // Newly marked comics get strictly increasing timestamps above the existing floor.
        final ts11 = markers[11]!.laterAddedAt;
        final ts12 = markers[12]!.laterAddedAt;
        final ts13 = markers[13]!.laterAddedAt;
        expect(ts11, equals(fixedNow + 51));
        expect(ts12, equals(fixedNow + 52));
        expect(ts13, equals(fixedNow + 53));
        expect(markers[11]?.tags, equals(const <String>['保留标签']));
        expect(markers[12]?.titleSnapshot, equals('作品十二'));
        expect(markers[13]?.titleSnapshot, equals('作品十三'));
      },
    );

    test('SqliteShelfRepository reads existing SQLite tables on demand without mutating history/downloads', () async {
      final tempDir = await Directory.systemTemp.createTemp('wnacg_lab_shelf_');
      try {
        await storage.initStorage(root: tempDir.path);

        // Seed existing view_log via existing history backend
        await history.saveViewInfo(
          const ComicSimple(
            id: 101,
            cover: 'https://example.invalid/101.jpg',
            title: '历史阅读中',
            favouriteId: 0,
          ),
        );
        await history.updateViewLog(101, 4);

        // Seed a completed download directly in existing downloads table + offline progress row
        await storage.db.insert('downloads', <String, Object?>{
          'id': 202,
          'host': 'https://example.invalid',
          'cover': 'https://example.invalid/202.jpg',
          'title': '离线已读完',
          'status': downloadStatusSuccess,
          'cover_download': 0,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 12,
          'page_down': 12,
          'deleting': 0,
          'cover_path': '',
          'labels_json': '["单行本"]',
          'tags_json': '["全彩"]',
          'description': 'desc',
          'created_at': 1734110000000,
          'updated_at': 1734110000000,
        });
        await history.updateViewLog(202, 11);

        // Seed a completed download with NO view log -> downloadedUnread
        await storage.db.insert('downloads', <String, Object?>{
          'id': 303,
          'host': 'https://example.invalid',
          'cover': 'https://example.invalid/303.jpg',
          'title': '已下载未读',
          'status': downloadStatusSuccess,
          'cover_download': 0,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 18,
          'page_down': 18,
          'deleting': 0,
          'cover_path': '',
          'labels_json': '[]',
          'tags_json': '["中文"]',
          'description': '',
          'created_at': 1734120000000,
          'updated_at': 1734120000000,
        });

        final repo = SqliteShelfRepository();
        await repo.setReadLater(303, true);
        await repo.setTags(101, <String>['追更']);

        final snapshot = await repo.load();
        expect(snapshot.items.length, 3);

        final item101 = snapshot.items.firstWhere((e) => e.comicId == 101);
        final item202 = snapshot.items.firstWhere((e) => e.comicId == 202);
        final item303 = snapshot.items.firstWhere((e) => e.comicId == 303);

        expect(item101.readingState, ShelfReadingState.reading);
        expect(item101.customTags, <String>['追更']);

        expect(item202.readingState, ShelfReadingState.finished);
        expect(item202.downloadTags, <String>['全彩']);

        expect(item303.readingState, ShelfReadingState.unread);
        expect(item303.isReadLater, isTrue);
        expect(item303.matchesFilter(ShelfFilter.downloadedUnread), isTrue);

        // Verify KV property stores no title/url
        final rawKv = await storage.readProperty(labShelfMarkersPropertyKey);
        expect(rawKv, isNot(contains('历史阅读中')));
        expect(rawKv, isNot(contains('example.invalid')));

        // Clearing all markers preserves view_log and downloads intact
        await repo.clearAllMarkers();
        final afterClear = await repo.load();
        expect(afterClear.markers, isEmpty);
        expect(afterClear.items.length, 3);
      } finally {
        await storage.closeStorage();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });

  group('ShelfScreen widget behavior', () {
    testWidgets('const ShelfScreen() exposes valid const constructor and renders understandable empty state', (tester) async {
      // Compile-time const check for required public API.
      const Widget screenConstCheck = ShelfScreen();
      expect(screenConstCheck, isA<ShelfScreen>());

      final repo = _FakeShelfRepository();
      await tester.pumpWidget(
        MaterialApp(
          home: ShelfScreen(repositoryForTest: repo),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(shelfEmptyStateKey), findsOneWidget);
      expect(find.text('暂无本地数据'), findsOneWidget);
      expect(find.textContaining('官网收藏'), findsWidgets);
    });

    testWidgets('supports filtering, read-later toggle, tag editing, item navigation, delete and clear markers', (tester) async {
      final opened = <({int id, bool forceOnline})>[];
      final repo = _FakeShelfRepository(
        histories: const <ShelfHistoryRecord>[
          ShelfHistoryRecord(
            comicId: 1,
            title: '历史阅读中作品',
            cover: 'https://example.invalid/1.jpg',
            lastPage: 5,
            viewedAt: 1734150000000,
          ),
          ShelfHistoryRecord(
            comicId: 2,
            title: '',
            cover: '',
            lastPage: 19,
            viewedAt: 1734140000000,
          ),
        ],
        downloads: <ShelfDownloadRecord>[
          _download(id: 2, title: '本地已读完作品', pageCount: 20),
          _download(
            id: 3,
            title: '本地已下载未读作品',
            pageCount: 16,
            tags: const <String>['短篇'],
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ShelfScreen(
            repositoryForTest: repo,
            onOpenItemForTest: (_, item, {bool forceOnline = false}) {
              opened.add((id: item.comicId, forceOnline: forceOnline));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // All 3 items visible initially
      expect(find.text('历史阅读中作品'), findsOneWidget);
      expect(find.text('本地已读完作品'), findsOneWidget);
      expect(find.text('本地已下载未读作品'), findsOneWidget);

      // Tap downloaded item -> triggers existing navigation hook
      await tester.tap(find.text('本地已读完作品'));
      await tester.pumpAndSettle();
      expect(opened.last, (id: 2, forceOnline: false));

      // Toggle read later on item #1
      await tester.tap(find.byKey(const ValueKey<String>('shelf_read_later_1')));
      await tester.pumpAndSettle();

      // Switch to Read Later filter
      await tester.tap(find.byKey(const ValueKey<String>('shelf_filter_readLater')));
      await tester.pumpAndSettle();
      expect(find.text('历史阅读中作品'), findsOneWidget);
      expect(find.text('本地已下载未读作品'), findsNothing);

      // Edit custom tags on item #1
      await tester.tap(find.byKey(const ValueKey<String>('shelf_edit_tags_1')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('LAB_SHELF_TAG_INPUT')),
        '精选, 晚点看',
      );
      await tester.tap(find.byKey(const Key('LAB_SHELF_TAG_SAVE_BUTTON')));
      await tester.pumpAndSettle();
      expect(find.text('#精选'), findsOneWidget);
      expect(find.text('#晚点看'), findsOneWidget);

      // Switch to Downloaded Unread filter
      await tester.tap(
        find.byKey(const ValueKey<String>('shelf_filter_downloadedUnread')),
      );
      await tester.pumpAndSettle();
      expect(find.text('本地已下载未读作品'), findsOneWidget);
      expect(find.text('历史阅读中作品'), findsNothing);

      // Switch to Unknown filter -> contextual empty state with reset button
      final filterScrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey<String>('shelf_filter_unknown')),
        150,
        scrollable: filterScrollable,
      );
      await tester.tap(find.byKey(const ValueKey<String>('shelf_filter_unknown')));
      await tester.pumpAndSettle();
      expect(find.byKey(shelfEmptyStateKey), findsOneWidget);
      expect(find.byKey(shelfResetFiltersButtonKey), findsOneWidget);

      await tester.tap(find.byKey(shelfResetFiltersButtonKey));
      await tester.pumpAndSettle();
      expect(find.text('历史阅读中作品'), findsOneWidget);

      // Delete single marker on item #1 via card menu
      await tester.tap(find.byKey(const ValueKey<String>('shelf_menu_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除本地标记'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除标记'));
      await tester.pumpAndSettle();
      expect(find.text('#精选'), findsNothing);

      // Mark item #3 as read later, then clear all markers from AppBar overflow menu
      await tester.tap(find.byKey(const ValueKey<String>('shelf_read_later_3')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(shelfMoreMenuButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(shelfClearAllMarkersMenuKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部清空'));
      await tester.pumpAndSettle();

      // Scroll filter bar back to Read Later -> now empty while local items remain intact
      final readLaterChip =
          find.byKey(const ValueKey<String>('shelf_filter_readLater'));
      await tester.scrollUntilVisible(
        readLaterChip,
        -150,
        scrollable: filterScrollable,
      );
      await tester.ensureVisible(readLaterChip);
      await tester.pumpAndSettle();
      await tester.tap(readLaterChip);
      await tester.pumpAndSettle();
      expect(find.byKey(shelfEmptyStateKey), findsOneWidget);
      expect(find.text('暂无「稍后再看」条目'), findsOneWidget);
    });

    testWidgets('renders cleanly in dark mode on 320px narrow screen with zero overflow', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final repo = _FakeShelfRepository(
        histories: const <ShelfHistoryRecord>[
          ShelfHistoryRecord(
            comicId: 77,
            title: '非常长非常长非常长非常长非常长非常长的中文标题测试窄屏换行与截断适配',
            cover: 'https://example.invalid/77.jpg',
            lastPage: 8,
            viewedAt: 1734150000000,
          ),
        ],
        downloads: <ShelfDownloadRecord>[
          _download(
            id: 77,
            title: '非常长非常长非常长非常长非常长非常长的中文标题测试窄屏换行与截断适配',
            pageCount: 30,
            tags: const <String>['长标签一', '长标签二', '长标签三', '长标签四'],
          ),
        ],
        initialMarkers: const <int, ShelfMarker>{
          77: ShelfMarker(
            readLater: true,
            tags: <String>['自定义标签甲', '自定义标签乙'],
            updatedAt: 1734160000000,
          ),
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: ShelfScreen(repositoryForTest: repo),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('本地数据'), findsOneWidget);
      expect(find.text('阅读中'), findsOneWidget);
    });

    testWidgets(
      'passes forceReloadMarkers=false on initial load and true on manual refresh',
      (tester) async {
        final repo = _FakeShelfRepository(
          histories: const <ShelfHistoryRecord>[
            ShelfHistoryRecord(
              comicId: 10,
              title: '手动刷新测试作品',
              cover: 'https://example.invalid/10.jpg',
              lastPage: 2,
              viewedAt: 1734150000000,
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(home: ShelfScreen(repositoryForTest: repo)),
        );
        await tester.pumpAndSettle();

        expect(repo.forceReloadMarkersCalls, <bool>[false]);

        await tester.tap(find.byKey(shelfRefreshButtonKey));
        await tester.pumpAndSettle();

        expect(repo.forceReloadMarkersCalls, <bool>[false, true]);
      },
    );
  });

  group('SqliteShelfRepository parallel & projected load regression', () {
    test(
      'warm load skips KV marker reads by default, reloads on forceReloadMarkers, projects columns, avoids temp B-tree, and hydrates detail fields',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'wnacg_shelf_proj_test_',
        );
        addTearDown(() async {
          await storage.closeStorage();
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });

        await storage.initStorage(root: tempDir.path);
        final kv = _InMemoryShelfKvStore();
        final store = ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000);
        await store.setReadLater(101, true, titleSnapshot: '下载作品');
        final controller = ShelfLaterController(store: store);
        final repo = SqliteShelfRepository(controller: controller);

        // Seed active download with host/cover/labels/cover_path/page_down.
        await storage.db.insert('downloads', <String, Object?>{
          'id': 101,
          'host': 'https://example.invalid',
          'cover': 'https://example.invalid/dl_101.jpg',
          'title': '离线作品101',
          'status': downloadStatusSuccess,
          'cover_download': 1,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 20,
          'page_down': 20,
          'deleting': 0,
          'cover_path': '/tmp/cover_101.jpg',
          'labels_json': '["标签A"]',
          'tags_json': '["汉化"]',
          'created_at': 1734100000000,
          'updated_at': 1734100000000,
        });

        // Seed titled history row (cover should be omitted on list load).
        await storage.db.insert('view_log', <String, Object?>{
          'comic_id': 202,
          'title': '历史作品202',
          'cover': 'https://example.invalid/h_202.jpg',
          'last_page': 5,
          'viewed_at': 1734150000000,
        });

        // Seed untitled history row with non-empty cover so hasBrowsingMetadata
        // must remain true via CASE projection.
        await storage.db.insert('view_log', <String, Object?>{
          'comic_id': 303,
          'title': '',
          'cover': 'https://example.invalid/h_303.jpg',
          'last_page': 1,
          'viewed_at': 1734120000000,
        });

        kv.readCount = 0;

        // First load populates controller cache (1 KV read).
        final snap1 = await repo.load();
        expect(kv.readCount, 1);

        // Second warm load uses cached markers (0 additional KV reads).
        final snap2 = await repo.load();
        expect(kv.readCount, 1);
        expect(
          snap2.items.map((e) => e.comicId).toList(),
          snap1.items.map((e) => e.comicId).toList(),
        );

        // External write + explicit forceReloadMarkers=true reloads markers.
        await seedShelfMarkers(kv, const <int, ShelfMarker>{
          101: ShelfMarker(
            readLater: true,
            tags: <String>['外部新增'],
            updatedAt: 1734200001000,
          ),
        });
        final snap3 = await repo.load(forceReloadMarkers: true);
        expect(kv.readCount, 2);
        expect(snap3.markers[101]?.tags, <String>['外部新增']);

        // Verify projected columns on list load (cover is included so shelf
        // cards can render online covers consistently with reading lists).
        final dlItem = snap3.items.firstWhere((e) => e.comicId == 101);
        expect(dlItem.download?.host, isEmpty);
        expect(dlItem.download?.cover, 'https://example.invalid/dl_101.jpg');
        expect(dlItem.download?.labels, isEmpty);
        expect(dlItem.download?.coverDownload, isTrue);
        expect(dlItem.download?.coverPath, '/tmp/cover_101.jpg');
        expect(dlItem.download?.pageDown, 20);
        expect(dlItem.hasLocalCover, isTrue);

        final titledHistory = snap3.items.firstWhere((e) => e.comicId == 202);
        expect(titledHistory.coverUrl, 'https://example.invalid/h_202.jpg');
        expect(titledHistory.history?.hasBrowsingMetadata, isTrue);

        final untitledHistory = snap3.items.firstWhere((e) => e.comicId == 303);
        expect(untitledHistory.coverUrl, 'https://example.invalid/h_303.jpg');
        expect(untitledHistory.history?.hasBrowsingMetadata, isTrue);

        // Verify EXPLAIN QUERY PLAN for active downloads has no temp B-tree.
        final planRows = await storage.db.rawQuery(
          'EXPLAIN QUERY PLAN '
          'SELECT id, title, status, cover_download, fetched_info, fetch_page, '
          'page_count, page_down, cover_path, tags_json, created_at, updated_at '
          'FROM downloads WHERE deleting = 0',
        );
        final planText = planRows
            .map((r) => r.values.join(' '))
            .join('\n')
            .toUpperCase();
        expect(planText, isNot(contains('TEMP B-TREE')));

        // Verify hydrateItemForDetail restores host & cover for offline & online.
        final hydratedDl = await repo.hydrateItemForDetail(dlItem);
        expect(hydratedDl.download?.host, 'https://example.invalid');
        expect(
          hydratedDl.download?.cover,
          'https://example.invalid/dl_101.jpg',
        );
        expect(hydratedDl.download?.labels, <String>['标签A']);
        expect(hydratedDl.coverUrl, 'https://example.invalid/dl_101.jpg');

        final hydratedOnline = await repo.hydrateItemForDetail(titledHistory);
        expect(hydratedOnline.coverUrl, 'https://example.invalid/h_202.jpg');
      },
    );
  });

  group('ShelfMarkerStore cache, invalidation, and compute offload', () {
    test(
      'caches parsed markers on unchanged raw KV string and invalidates on external KV edit',
      () async {
        final kv = _InMemoryShelfKvStore();
        await seedShelfMarkers(kv, const <int, ShelfMarker>{
          1: ShelfMarker(
            readLater: true,
            tags: <String>['精选'],
            note: '初始备注',
            updatedAt: 1734160000000,
            laterAddedAt: 1734160000000,
          ),
        });
        final store = ShelfMarkerStore(kv: kv, nowMs: () => 1734160005000);

        final first = await store.inspectMarkers();
        final second = await store.inspectMarkers();
        expect(first.isHealthy, isTrue);
        expect(second.isHealthy, isTrue);
        expect(identical(first.markers, second.markers), isTrue);
        expect(store.debugParseCount, 1);
        expect(kv.readCount, 2);

        // External write to KV must invalidate cache and re-parse.
        await seedShelfMarkers(kv, const <int, ShelfMarker>{
          1: ShelfMarker(
            readLater: true,
            tags: <String>['外部修改'],
            note: '更新备注',
            updatedAt: 1734160009000,
            laterAddedAt: 1734160000000,
          ),
        });
        final third = await store.inspectMarkers();
        expect(store.debugParseCount, 2);
        expect(third.markers[1]?.tags, <String>['外部修改']);
        expect(third.markers[1]?.note, '更新备注');

        // External corruption must invalidate cache and block writes.
        kv.data[labShelfMarkersPropertyKey] = '{"v":1,"items":{"1":{"rl":true';
        final corrupt = await store.inspectMarkers();
        expect(corrupt.issue?.kind, ShelfMarkerStorageErrorKind.corruptJson);
        expect(store.debugParseCount, 3);
        await expectLater(
          store.setNote(1, '禁止覆盖'),
          throwsA(isA<ShelfMarkerStorageException>()),
        );
      },
    );

    test(
      'invalidates cache when storage.db handle changes even with identical raw payload',
      () async {
        final dirA = await Directory.systemTemp.createTemp(
          'wnacg_marker_db_a_',
        );
        final dirB = await Directory.systemTemp.createTemp(
          'wnacg_marker_db_b_',
        );
        addTearDown(() async {
          await storage.closeStorage();
          if (dirA.existsSync()) await dirA.delete(recursive: true);
          if (dirB.existsSync()) await dirB.delete(recursive: true);
        });

        const rawPayload = '{"v":1,"items":{"42":{"rl":true,"at":1000}}}';
        final store = ShelfMarkerStore(nowMs: () => 1734160000000);

        await storage.initStorage(root: dirA.path);
        await storage.writeProperty(labShelfMarkersPropertyKey, rawPayload);
        final inspA1 = await store.inspectMarkers();
        final inspA2 = await store.inspectMarkers();
        expect(inspA1.markers[42]?.readLater, isTrue);
        expect(identical(inspA1.markers, inspA2.markers), isTrue);
        expect(store.debugParseCount, 1);

        // Swap to a second SQLite DB with the exact same raw payload string.
        await storage.closeStorage();
        await storage.initStorage(root: dirB.path);
        await storage.writeProperty(labShelfMarkersPropertyKey, rawPayload);
        final inspB = await store.inspectMarkers();
        expect(inspB.markers[42]?.readLater, isTrue);
        expect(store.debugParseCount, 2);
      },
    );

    test(
      'single-comic mutations produce byte-identical canonical JSON and keep cache warm',
      () async {
        final kv = _InMemoryShelfKvStore();
        var clock = 1734160000000;
        final store = ShelfMarkerStore(kv: kv, nowMs: () => ++clock);

        final laterRes = await store.toggleReadLater(
          10,
          titleSnapshot: '  测试\t标题  ',
        );
        final tagsRes = await store.setTags(10, const <String>[' 标签A ', '标签B']);
        final noteRes = await store.setNote(10, '  第一行\r\n第二行  ');

        final rawAfterNote = kv.data[labShelfMarkersPropertyKey]!;
        final expectedJson = jsonEncode(<String, Object?>{
          'v': 1,
          'items': <String, Object?>{
            '10': <String, Object?>{
              'rl': true,
              'la': laterRes.currentMarker.laterAddedAt,
              't': '测试 标题',
              'tags': <String>['标签A', '标签B'],
              'n': '第一行\n第二行',
              'at': noteRes.currentMarker.updatedAt,
            },
          },
        });
        expect(rawAfterNote, expectedJson);
        expect(tagsRes[10]?.tags, <String>['标签A', '标签B']);

        // Subsequent inspectMarkers hits cache without reparsing.
        final parseCountBeforeInspect = store.debugParseCount;
        final cached = await store.inspectMarkers();
        expect(store.debugParseCount, parseCountBeforeInspect);
        expect(cached.markers[10]?.note, '第一行\n第二行');

        // Undo note mutation restores empty note and stays byte-identical.
        final afterUndo = await store.undoNoteMutation(noteRes);
        expect(afterUndo[10]?.note, isEmpty);
        final expectedAfterUndo = jsonEncode(<String, Object?>{
          'v': 1,
          'items': <String, Object?>{
            '10': <String, Object?>{
              'rl': true,
              'la': laterRes.currentMarker.laterAddedAt,
              't': '测试 标题',
              'tags': <String>['标签A', '标签B'],
              'at': afterUndo[10]!.updatedAt,
            },
          },
        });
        expect(kv.data[labShelfMarkersPropertyKey], expectedAfterUndo);
      },
    );

    test(
      'offloads >128 KiB payload parse and encode via compute() with sorted keys',
      () async {
        final kv = _InMemoryShelfKvStore();
        final largeItems = <String, Object?>{};
        for (var i = 1; i <= 1600; i++) {
          largeItems['$i'] = <String, Object?>{
            'rl': true,
            'la': 1734160000000 + i,
            't': '长标题作品测试条目编号$i',
            'tags': <String>['标签甲', '标签乙'],
            'n': '这是一段用于触发后台 isolate 编解码阈值的本地备注内容 $i',
            'at': 1734160000000 + i,
          };
        }
        final largeRaw = jsonEncode(<String, Object?>{
          'v': 1,
          'items': largeItems,
        });
        expect(largeRaw.length, greaterThan(128 * 1024));
        kv.data[labShelfMarkersPropertyKey] = largeRaw;

        final store = ShelfMarkerStore(kv: kv, nowMs: () => 1734200000000);
        final cold = await store.inspectMarkers();
        expect(cold.isHealthy, isTrue);
        expect(cold.markers.length, 1600);
        expect(store.debugParseCount, 1);

        // Warm hit does not re-parse.
        final warm = await store.inspectMarkers();
        expect(identical(cold.markers, warm.markers), isTrue);
        expect(store.debugParseCount, 1);

        // Mutating one entry encodes via compute() and preserves sorted keys.
        final updated = await store.setNote(42, '新备注42');
        expect(updated.currentMarker.note, '新备注42');
        expect(store.debugParseCount, 1);
        final decoded =
            jsonDecode(kv.data[labShelfMarkersPropertyKey]!)
                as Map<String, Object?>;
        final items = decoded['items'] as Map<String, Object?>;
        expect(items.length, 1600);
        expect(items.keys.first, '1');
        expect(items.keys.last, '1600');
        expect((items['42'] as Map<String, Object?>)['n'], '新备注42');
      },
    );
  });
}
