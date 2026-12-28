import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart' show Database;
import 'package:wnacg/backend/downloads.dart' show downloadStatusSuccess;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';

import 'support/shelf_fakes.dart';

class _CountingShelfKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};
  int readCalls = 0;
  int writeCalls = 0;

  @override
  Future<String> read(String key) async {
    readCalls++;
    return data[key] ?? '';
  }

  @override
  Future<void> write(String key, String value) async {
    writeCalls++;
    data[key] = value;
  }

  void resetCounts() {
    readCalls = 0;
    writeCalls = 0;
  }
}

class _QueryEvent {
  final String table;
  final int rowCount;

  const _QueryEvent({required this.table, required this.rowCount});
}

/// Lightweight [Database] proxy recording every `query` and `rawQuery` call
/// made by [SqliteShelfRepository] so tests can assert constant per-page I/O.
class _CountingDatabase implements Database {
  final Database _inner;
  final List<_QueryEvent> queries = <_QueryEvent>[];
  final List<String> rawQueries = <String>[];

  _CountingDatabase(this._inner);

  void resetCounts() {
    queries.clear();
    rawQueries.clear();
  }

  int countTableQueries(String table) =>
      queries.where((q) => q.table == table).length;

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
    final rows = await _inner.query(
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
    queries.add(_QueryEvent(table: table, rowCount: rows.length));
    return rows;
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

class _SpyIncrementalShelfRepository extends FakeShelfRepository {
  final List<ShelfHistoryRecord> _allHistories;
  final int pageSize;
  bool failNextPageLoad;

  int loadCalls = 0;
  final List<ShelfHistoryCursor?> loadMoreCursors = <ShelfHistoryCursor?>[];

  _SpyIncrementalShelfRepository({
    required List<ShelfHistoryRecord> histories,
    this.pageSize = 2,
    this.failNextPageLoad = false,
  }) : _allHistories = List<ShelfHistoryRecord>.of(histories)
         ..sort((a, b) {
           final cmp = b.viewedAt.compareTo(a.viewedAt);
           if (cmp != 0) return cmp;
           return b.comicId.compareTo(a.comicId);
         });

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    loadCalls++;
    final count = pageSize.clamp(0, _allHistories.length);
    final slice = _allHistories.sublist(0, count);
    final hasMore = _allHistories.length > count;
    final cursor = slice.isNotEmpty
        ? ShelfHistoryCursor(
            viewedAt: slice.last.viewedAt,
            comicId: slice.last.comicId,
          )
        : null;
    return ShelfSnapshot(
      histories: slice,
      downloads: const <ShelfDownloadRecord>[],
      markers: const <int, ShelfMarker>{},
      items: mergeShelfItems(
        histories: slice,
        downloads: const <ShelfDownloadRecord>[],
        markers: const <int, ShelfMarker>{},
      ),
      hasMoreHistory: hasMore,
      loadedHistoryLimit: historyLimit,
      historyCursor: cursor,
    );
  }

  @override
  Future<ShelfSnapshot> loadMoreHistory(
    ShelfSnapshot current, {
    int pageSize = shelfHistoryPageIncrement,
  }) async {
    loadMoreCursors.add(current.historyCursor);
    if (failNextPageLoad) {
      failNextPageLoad = false;
      throw StateError('transient keyset page failure');
    }
    final cursor = current.historyCursor;
    final remaining = cursor == null
        ? _allHistories
        : _allHistories
              .where(
                (r) =>
                    r.viewedAt < cursor.viewedAt ||
                    (r.viewedAt == cursor.viewedAt &&
                        r.comicId < cursor.comicId),
              )
              .toList(growable: false);
    final take = this.pageSize.clamp(0, remaining.length);
    final nextSlice = remaining.sublist(0, take);
    final hasMore = remaining.length > take;
    final combined = <int, ShelfHistoryRecord>{
      for (final r in current.histories) r.comicId: r,
      for (final r in nextSlice) r.comicId: r,
    }.values.toList(growable: false);
    final nextCursor = nextSlice.isNotEmpty
        ? ShelfHistoryCursor(
            viewedAt: nextSlice.last.viewedAt,
            comicId: nextSlice.last.comicId,
          )
        : cursor;
    return ShelfSnapshot(
      histories: combined,
      downloads: current.downloads,
      markers: current.markers,
      items: mergeShelfItems(
        histories: combined,
        downloads: current.downloads,
        markers: current.markers,
      ),
      hasMoreHistory: hasMore,
      loadedHistoryLimit: current.loadedHistoryLimit + pageSize,
      historyCursor: nextCursor,
      storageIssue: current.storageIssue,
    );
  }
}

Future<void> _seedKeysetTestDatabase({
  required int historyCount,
  required ShelfLaterController controller,
}) async {
  final db = storage.db;
  const baseTs = 1766570000000;

  // Insert browsing-history rows with deliberate timestamp ties every 3 rows
  // to exercise `(viewed_at = ? AND comic_id < ?)` keyset tie-breaking.
  for (var i = 1; i <= historyCount; i++) {
    final tsBucket = (i - 1) ~/ 3;
    await db.insert('view_log', <String, Object?>{
      'comic_id': i,
      'title': '历史漫画 #$i',
      'cover': 'https://example.invalid/$i.jpg',
      'favourite_id': 0,
      'last_page': i % 7,
      'viewed_at': baseTs + tsBucket * 60000,
    });
  }

  // Progress-only row for offline download #9001 (must not appear as browsing
  // history page row, must stay attached to download #9001).
  await db.insert('view_log', <String, Object?>{
    'comic_id': 9001,
    'title': '',
    'cover': '',
    'favourite_id': 0,
    'last_page': 9,
    'viewed_at': baseTs + 99999999,
  });

  // Unattached progress-only row (must never appear in ShelfItem list).
  await db.insert('view_log', <String, Object?>{
    'comic_id': 9002,
    'title': '',
    'cover': '',
    'favourite_id': 0,
    'last_page': 3,
    'viewed_at': baseTs + 99999998,
  });

  // Downloaded comic whose browsing-history row sits on page 2 (comic_id = 30
  // when historyCount = 45 and pageSize = 10 -> sorted desc: 45..36 page 1,
  // 35..26 page 2). Loaded supplementally on page 1, then encountered again
  // on page 2 -> must not duplicate.
  await db.insert('downloads', <String, Object?>{
    'id': 30,
    'host': 'https://example.invalid',
    'cover': 'https://example.invalid/30.jpg',
    'title': '历史漫画 #30',
    'status': downloadStatusSuccess,
    'cover_download': 0,
    'fetched_info': 1,
    'fetch_page': 1,
    'page_count': 20,
    'page_down': 20,
    'deleting': 0,
    'cover_path': '',
    'labels_json': '["单行本"]',
    'tags_json': '["全彩"]',
    'description': '',
    'created_at': baseTs - 1000,
    'updated_at': baseTs - 1000,
  });

  // Offline-only download with progress-only view_log row #9001.
  await db.insert('downloads', <String, Object?>{
    'id': 9001,
    'host': 'https://example.invalid',
    'cover': 'https://example.invalid/9001.jpg',
    'title': '离线下载 #9001',
    'status': downloadStatusSuccess,
    'cover_download': 0,
    'fetched_info': 1,
    'fetch_page': 1,
    'page_count': 10,
    'page_down': 10,
    'deleting': 0,
    'cover_path': '',
    'labels_json': '[]',
    'tags_json': '[]',
    'description': '',
    'created_at': baseTs - 2000,
    'updated_at': baseTs - 2000,
  });

  // Marked comic whose browsing-history row sits on page 3 (comic_id = 20).
  // Loaded supplementally on page 1, then encountered again on page 3.
  await controller.setLater(20, true, titleSnapshot: '历史漫画 #20');
  await controller.setTags(20, const <String>['追更']);
}

void _expectEquivalentSnapshots(ShelfSnapshot actual, ShelfSnapshot expected) {
  expect(actual.hasMoreHistory, expected.hasMoreHistory);
  expect(actual.historyCursor, expected.historyCursor);
  expect(actual.loadedHistoryLimit, expected.loadedHistoryLimit);
  expect(
    actual.items.map((e) => e.comicId).toList(),
    expected.items.map((e) => e.comicId).toList(),
  );
  for (var i = 0; i < expected.items.length; i++) {
    final a = actual.items[i];
    final e = expected.items[i];
    expect(a.comicId, e.comicId);
    expect(a.title, e.title);
    expect(a.readingState, e.readingState);
    expect(a.downloadState, e.downloadState);
    expect(a.classificationBasis, e.classificationBasis);
    expect(a.isReadLater, e.isReadLater);
    expect(a.customTags, e.customTags);
    expect(a.lastPage, e.lastPage);
    expect(a.viewedAtMs, e.viewedAtMs);
  }
}

void main() {
  group('SqliteShelfRepository incremental keyset pagination', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wnacg_shelf_keyset_');
      await storage.initStorage(root: tempDir.path);
    });

    tearDown(() async {
      await storage.closeStorage();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'executes 1 view_log query per page, 0 downloads/marker reads, deduplicates supplemental rows, and matches full load()',
      () async {
        final kv = _CountingShelfKvStore();
        final store = ShelfMarkerStore(kv: kv, nowMs: () => 1766570000000);
        final controller = ShelfLaterController(store: store);
        await _seedKeysetTestDatabase(historyCount: 45, controller: controller);

        final countingDb = _CountingDatabase(storage.db);
        final repo = SqliteShelfRepository(
          controller: controller,
          databaseProvider: () => countingDb,
        );

        // Page 1 (initial load)
        const pageSize = 10;
        var page = await repo.load(historyLimit: pageSize);
        expect(page.hasMoreHistory, isTrue);
        expect(page.historyCursor, isNotNull);
        expect(page.loadedHistoryLimit, pageSize);

        // Page 2, 3, 4, 5 via incremental keyset pagination
        for (var p = 2; p <= 5; p++) {
          countingDb.resetCounts();
          kv.resetCounts();

          page = await repo.loadMoreHistory(page, pageSize: pageSize);

          expect(
            countingDb.countTableQueries('view_log'),
            1,
            reason: 'Page $p should execute exactly 1 view_log query',
          );
          expect(
            countingDb.countTableQueries('downloads'),
            0,
            reason: 'Page $p should execute 0 downloads queries',
          );
          expect(
            countingDb.rawQueries,
            isEmpty,
            reason: 'Page $p should execute 0 supplemental rawQuery lookups',
          );
          expect(
            kv.readCalls,
            0,
            reason: 'Page $p should perform 0 marker JSON decodes',
          );
          expect(
            countingDb.queries.single.rowCount,
            lessThanOrEqualTo(pageSize + 1),
            reason: 'Page $p should read at most pageSize + 1 rows',
          );

          // Compare against a single full load() covering the same window.
          final fullEquivalent = await SqliteShelfRepository(
            controller: controller,
            databaseProvider: () => storage.db,
          ).load(historyLimit: p * pageSize);
          _expectEquivalentSnapshots(page, fullEquivalent);
        }

        expect(page.hasMoreHistory, isFalse);

        // Supplemental download (#30) and marked (#20) entries must appear once
        // with exact classification preserved.
        final matching30 = page.items.where((e) => e.comicId == 30).toList();
        expect(matching30.length, 1);
        expect(matching30.single.downloadState, ShelfDownloadState.completed);
        expect(matching30.single.readingState, ShelfReadingState.reading);

        final matching20 = page.items.where((e) => e.comicId == 20).toList();
        expect(matching20.length, 1);
        expect(matching20.single.isReadLater, isTrue);
        expect(matching20.single.customTags, const <String>['追更']);

        // Offline download with progress-only view_log (#9001) stays finished;
        // unattached progress-only row (#9002) stays excluded.
        final item9001 = page.items.firstWhere((e) => e.comicId == 9001);
        expect(item9001.readingState, ShelfReadingState.finished);
        expect(page.items.any((e) => e.comicId == 9002), isFalse);

        // Calling loadMoreHistory when hasMoreHistory == false is a no-op.
        countingDb.resetCounts();
        kv.resetCounts();
        final noOp = await repo.loadMoreHistory(page, pageSize: pageSize);
        expect(identical(noOp, page), isTrue);
        expect(countingDb.queries, isEmpty);
        expect(kv.readCalls, 0);
      },
    );

    test(
      'ShelfSnapshot.withUpdatedMarkers and withStorageIssue preserve historyCursor',
      () {
        const cursor = ShelfHistoryCursor(viewedAt: 1766570000000, comicId: 42);
        const snapshot = ShelfSnapshot(
          histories: <ShelfHistoryRecord>[],
          downloads: <ShelfDownloadRecord>[],
          markers: <int, ShelfMarker>{},
          items: <ShelfItem>[],
          hasMoreHistory: true,
          loadedHistoryLimit: 300,
          historyCursor: cursor,
        );

        final updatedMarkers = snapshot.withUpdatedMarkers(
          const <int, ShelfMarker>{
            42: ShelfMarker(readLater: true, updatedAt: 100),
          },
        );
        expect(updatedMarkers.historyCursor, cursor);
        expect(updatedMarkers.hasMoreHistory, isTrue);
        expect(updatedMarkers.loadedHistoryLimit, 300);

        final updatedIssue = updatedMarkers.withStorageIssue(
          const ShelfMarkerStorageException(
            kind: ShelfMarkerStorageErrorKind.corruptJson,
            detail: 'corrupt',
          ),
        );
        expect(updatedIssue.historyCursor, cursor);
      },
    );
  });

  group('ShelfScreen incremental pagination and retry', () {
    for (final historyOnly in <bool>[false, true]) {
      testWidgets(
        'uses loadMoreHistory and retries the exact same cursor (historyOnly: $historyOnly)',
        (tester) async {
          final repo = _SpyIncrementalShelfRepository(
            histories: const <ShelfHistoryRecord>[
              ShelfHistoryRecord(
                comicId: 5,
                title: '条目 5',
                cover: '',
                lastPage: 2,
                viewedAt: 1766570005000,
              ),
              ShelfHistoryRecord(
                comicId: 4,
                title: '条目 4',
                cover: '',
                lastPage: 1,
                viewedAt: 1766570004000,
              ),
              ShelfHistoryRecord(
                comicId: 3,
                title: '条目 3',
                cover: '',
                lastPage: 3,
                viewedAt: 1766570003000,
              ),
              ShelfHistoryRecord(
                comicId: 2,
                title: '条目 2',
                cover: '',
                lastPage: 1,
                viewedAt: 1766570002000,
              ),
            ],
            pageSize: 2,
            failNextPageLoad: true,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: ShelfScreen(
                historyOnly: historyOnly,
                repositoryForTest: repo,
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(repo.loadCalls, 1);
          expect(find.text('条目 5'), findsOneWidget);
          expect(find.text('条目 4'), findsOneWidget);
          expect(find.text('条目 3'), findsNothing);

          final listScrollable = find.descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          );

          // Tap load-more -> first incremental attempt fails.
          await tester.scrollUntilVisible(
            find.byKey(shelfLoadMoreHistoryButtonKey),
            200,
            scrollable: listScrollable,
          );
          await tester.tap(find.byKey(shelfLoadMoreHistoryButtonKey));
          await tester.pumpAndSettle();

          expect(repo.loadCalls, 1);
          expect(repo.loadMoreCursors, const <ShelfHistoryCursor?>[
            ShelfHistoryCursor(viewedAt: 1766570004000, comicId: 4),
          ]);
          expect(find.text('条目 5'), findsOneWidget);
          expect(find.text('条目 4'), findsOneWidget);
          expect(find.text('加载失败，已有历史仍保留'), findsOneWidget);
          expect(find.byKey(shelfRetryHistoryButtonKey), findsOneWidget);

          // Tap retry -> requests the exact same cursor and succeeds.
          await tester.tap(find.byKey(shelfRetryHistoryButtonKey));
          await tester.pumpAndSettle();

          expect(repo.loadCalls, 1);
          expect(repo.loadMoreCursors, const <ShelfHistoryCursor?>[
            ShelfHistoryCursor(viewedAt: 1766570004000, comicId: 4),
            ShelfHistoryCursor(viewedAt: 1766570004000, comicId: 4),
          ]);
          expect(find.byKey(shelfRetryHistoryButtonKey), findsNothing);
          await tester.scrollUntilVisible(
            find.text('条目 2'),
            200,
            scrollable: listScrollable,
          );
          expect(find.text('条目 3'), findsOneWidget);
          expect(find.text('条目 2'), findsOneWidget);
        },
      );
    }

    group('with real SqliteShelfRepository', () {
      Directory? tempDir;

      tearDown(() async {
        await storage.closeStorage();
        final dir = tempDir;
        tempDir = null;
        if (dir != null && dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      });

      testWidgets(
        'tapping shelfLoadMoreHistoryButtonKey executes 1 view_log query and 0 downloads/marker reads',
        (tester) async {
          late _CountingDatabase countingDb;
          late _CountingShelfKvStore kv;
          late SqliteShelfRepository repo;

          await tester.runAsync(() async {
            tempDir = await Directory.systemTemp.createTemp(
              'wnacg_shelf_screen_keyset_',
            );
            await storage.initStorage(root: tempDir!.path);
            kv = _CountingShelfKvStore();
            final controller = ShelfLaterController(
              store: ShelfMarkerStore(kv: kv, nowMs: () => 1766570000000),
            );
            // Seed 305 rows so page 1 (300) has hasMoreHistory == true.
            final db = storage.db;
            const baseTs = 1766570000000;
            final batch = db.batch();
            for (var i = 1; i <= 305; i++) {
              batch.insert('view_log', <String, Object?>{
                'comic_id': i,
                'title': '书架历史 #$i',
                'cover': '',
                'favourite_id': 0,
                'last_page': 1,
                'viewed_at': baseTs + i * 1000,
              });
            }
            await batch.commit(noResult: true);
            countingDb = _CountingDatabase(storage.db);
            repo = SqliteShelfRepository(
              controller: controller,
              databaseProvider: () => countingDb,
            );
          });

          await tester.pumpWidget(
            MaterialApp(
              home: ShelfScreen(historyOnly: true, repositoryForTest: repo),
            ),
          );
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pumpAndSettle();

          countingDb.resetCounts();
          kv.resetCounts();

          final listScrollable = find.descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          );
          await tester.scrollUntilVisible(
            find.byKey(shelfLoadMoreHistoryButtonKey),
            800,
            maxScrolls: 100,
            scrollable: listScrollable,
          );
          await tester.tap(find.byKey(shelfLoadMoreHistoryButtonKey));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pumpAndSettle();

          expect(countingDb.countTableQueries('view_log'), 1);
          expect(countingDb.countTableQueries('downloads'), 0);
          expect(countingDb.rawQueries, isEmpty);
          expect(kv.readCalls, 0);
          expect(find.byKey(shelfLoadMoreHistoryButtonKey), findsNothing);
          await tester.scrollUntilVisible(
            find.text('书架历史 #1'),
            400,
            scrollable: listScrollable,
          );
          expect(find.text('书架历史 #1'), findsOneWidget);
        },
      );
    });

    group('SqliteShelfRepository.searchHistory', () {
      late Directory tempDir;

      setUp(() async {
        tempDir = await Directory.systemTemp.createTemp('wnacg_shelf_search_');
        await storage.initStorage(root: tempDir.path);
      });

      tearDown(() async {
        await storage.closeStorage();
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });

      test(
        'searches full view_log past 300-row cap, escapes LIKE wildcards, and includes matching markers and downloads',
        () async {
          final kv = _CountingShelfKvStore();
          final store = ShelfMarkerStore(kv: kv, nowMs: () => 1766570000000);
          final controller = ShelfLaterController(store: store);
          final db = storage.db;
          const baseTs = 1766570000000;

          final batch = db.batch();
          for (var i = 1; i <= 350; i++) {
            final title = switch (i) {
              1 => '星际迷航：远古档案',
              2 => '100% 纯糖_特辑\\终章',
              3 => '普通漫画标题',
              4 => '仅靠标签匹配的旧作',
              5 => '仅靠下载标签匹配的旧作',
              _ => '常规历史 #$i',
            };
            batch.insert('view_log', <String, Object?>{
              'comic_id': i,
              'title': title,
              'cover': 'https://example.invalid/$i.jpg',
              'favourite_id': 0,
              'last_page': 2,
              'viewed_at': baseTs + i * 1000,
            });
          }
          await batch.commit(noResult: true);

          await controller.setTags(4, const <String>['绝版神作']);
          await controller.setNote(4, '老书架备注');

          await db.insert('downloads', <String, Object?>{
            'id': 5,
            'host': 'https://example.invalid',
            'cover': 'https://example.invalid/5.jpg',
            'title': '仅靠下载标签匹配的旧作',
            'status': downloadStatusSuccess,
            'cover_download': 0,
            'fetched_info': 1,
            'fetch_page': 1,
            'page_count': 20,
            'page_down': 20,
            'deleting': 0,
            'cover_path': '',
            'labels_json': '["单行本"]',
            'tags_json': '["离线珍藏"]',
            'description': '',
            'created_at': baseTs,
            'updated_at': baseTs,
          });

          final repo = SqliteShelfRepository(
            controller: controller,
            databaseProvider: () => db,
          );

          // Initial load caps at 300 rows, so comic #1..#5 are absent.
          final initial = await repo.load();
          expect(initial.histories.any((h) => h.comicId == 1), isFalse);
          expect(initial.hasMoreHistory, isTrue);

          // Blank query returns empty list.
          expect(await repo.searchHistory('   '), isEmpty);

          // Full-DB search finds comic #1 past the 300-row cap.
          final beyondCap = await repo.searchHistory('星际迷航');
          expect(beyondCap.map((h) => h.comicId).toList(), <int>[1]);

          // Escapes %, _, and \ so wildcards do not match arbitrary titles.
          expect(
            (await repo.searchHistory('100%')).map((h) => h.comicId).toList(),
            <int>[2],
          );
          expect(
            (await repo.searchHistory('纯糖_特辑')).map((h) => h.comicId).toList(),
            <int>[2],
          );
          expect(
            (await repo.searchHistory(r'特辑\终章')).map((h) => h.comicId).toList(),
            <int>[2],
          );
          expect(await repo.searchHistory('%'), hasLength(1));
          expect(await repo.searchHistory('_'), hasLength(1));
          expect(await repo.searchHistory(r'\'), hasLength(1));

          // Matches comic_id text past 300-row cap.
          final byId = await repo.searchHistory('349');
          expect(byId.map((h) => h.comicId).toList(), <int>[349]);

          // Matches marker tag and marker note for older comic #4.
          expect(
            (await repo.searchHistory('绝版神作')).map((h) => h.comicId).toList(),
            <int>[4],
          );
          expect(
            (await repo.searchHistory('老书架备注')).map((h) => h.comicId).toList(),
            <int>[4],
          );

          // Matches download tag for older comic #5.
          expect(
            (await repo.searchHistory('离线珍藏')).map((h) => h.comicId).toList(),
            <int>[5],
          );
        },
      );
    });
  });
}
