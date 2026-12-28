import 'dart:io'
    show Directory, HttpClient, HttpOverrides, SecurityContext, SocketException;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart'
    show downloadStatusFailed, downloadStatusPending, downloadStatusSuccess;
import 'package:wnacg/backend/history.dart' as history;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/login_state.dart' show LoginState, loginState;
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/screens/comic_histories_screen.dart';

import 'support/shelf_fakes.dart';

class _RejectingHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Network disabled in widget test');
  }
}

class _InMemoryShelfKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};

  @override
  Future<String> read(String key) async => data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

class _FakeHistoryShelfRepository extends FakeShelfRepository {
  final List<ShelfHistoryRecord> histories;
  final List<ShelfDownloadRecord> downloads;
  final _InMemoryShelfKvStore _kv = _InMemoryShelfKvStore();
  late final ShelfMarkerStore _store;
  Map<int, ShelfMarker>? _initialMarkers;
  bool _seeded = false;

  _FakeHistoryShelfRepository({
    List<ShelfHistoryRecord>? histories,
    List<ShelfDownloadRecord>? downloads,
    Map<int, ShelfMarker>? initialMarkers,
  }) : histories = List<ShelfHistoryRecord>.of(
         histories ?? const <ShelfHistoryRecord>[],
       ),
       downloads = List<ShelfDownloadRecord>.of(
         downloads ?? const <ShelfDownloadRecord>[],
       ) {
    _store = ShelfMarkerStore(kv: _kv, nowMs: () => 1734160000000);
    if (initialMarkers != null && initialMarkers.isNotEmpty) {
      _initialMarkers = Map<int, ShelfMarker>.of(initialMarkers);
    }
  }

  Future<void> _ensureSeeded() async {
    if (_seeded) return;
    _seeded = true;
    final seed = _initialMarkers;
    if (seed != null) {
      await seedShelfMarkers(_kv, seed);
    }
  }

  Future<Map<int, ShelfMarker>> currentMarkers() async {
    await _ensureSeeded();
    return (await _store.inspectMarkers()).markers;
  }

  Future<void> deleteHistoryById(int comicId) async {
    histories.removeWhere((record) => record.comicId == comicId);
  }

  Future<void> clearAllHistory() async {
    histories.clear();
  }

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    await _ensureSeeded();
    final markers = (await _store.inspectMarkers()).markers;
    final currentHistories = List<ShelfHistoryRecord>.unmodifiable(histories);
    final currentDownloads = List<ShelfDownloadRecord>.unmodifiable(downloads);
    return ShelfSnapshot(
      histories: currentHistories,
      downloads: currentDownloads,
      markers: Map<int, ShelfMarker>.unmodifiable(markers),
      items: mergeShelfItems(
        histories: currentHistories,
        downloads: currentDownloads,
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
  int pageCount = 20,
  int pageDown = 20,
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
    fetchedInfo: true,
    fetchPage: true,
    pageCount: pageCount,
    pageDown: pageDown,
    deleting: false,
    coverPath: '',
    tags: tags,
    createdAt: createdAt,
    updatedAt: updatedAt,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? previousHttpOverrides;

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectingHttpOverrides();
  });

  tearDown(() {
    HttpOverrides.global = previousHttpOverrides;
  });

  test('atomic reader metadata/rank and offline URI storage boundary', () async {
    // All new fixture artifacts stay under the project's ignored build tree.
    final root = await Directory('build/coord43').createTemp('hist48_storage_');
    await initStorage(root: root.path);
    var commits = 0;
    final sub = history.historyChanges.listen((_) => commits++);
    const comic = ComicSimple(
      id: 94801,
      title: 'Atomic reader history',
      cover: 'https://example.invalid/94801.jpg',
      favouriteId: 0,
    );
    try {
      final committed = history.historyChanges.first;
      await history.saveViewInfo(comic, initialRank: 7);
      await committed;
      expect(commits, 1);
      final row = (await db.query('view_log')).single;
      expect(row['title'], comic.title);
      expect(row['cover'], comic.cover);
      expect(row['last_page'], 7);
      expect(row['viewed_at'], greaterThan(0));

      // An initial commit cannot overwrite a later turn queued immediately.
      await Future.wait(<Future<void>>[
        history.saveViewInfo(comic, initialRank: 6),
        history.updateViewLog(comic.id, 2),
      ]);
      expect(await history.loadViewLog(comic.id), 2);
      // The offline reader uses this progress-only API; existing metadata stays.
      await history.updateViewLog(comic.id, 3);
      expect((await history.fetchHistory(1)).comics.single.cover, comic.cover);
      expect(await history.loadViewLog(comic.id), 3);

      // Reject both valid and malformed private schemes at the storage edge;
      // an empty/sanitized incoming cover still preserves a real online cover.
      for (final cover in <String>[
        'wnacg-download://cover/94801',
        '  WNACG-DOWNLOAD:malformed',
      ]) {
        await history.saveViewInfo(ComicSimple(
          id: comic.id,
          title: '',
          cover: cover,
          favouriteId: 0,
        ));
        final saved = (await history.fetchHistory(1)).comics.single;
        expect(saved.title, comic.title);
        expect(saved.cover, comic.cover);
        expect(await history.loadViewLog(comic.id), 3);
      }
      await history.saveViewInfo(const ComicSimple(
        id: 94802,
        title: '',
        cover: 'wnacg-download://cover/94802',
        favouriteId: 0,
      ), initialRank: -4);
      expect(await history.loadViewLog(94802), 0);
      expect((await history.fetchHistory(1)).comics.map((c) => c.id),
          <int>[comic.id]);
      expect(
        await db.rawQuery(
          "SELECT comic_id FROM view_log "
          "WHERE LOWER(LTRIM(cover)) LIKE 'wnacg-download:%'",
        ),
        isEmpty,
      );

      // A failed initial commit must not emit a success or strand the writer
      // queue. Metadata and page remain at the last committed values.
      await db.execute('''
        CREATE TRIGGER hist48_reject BEFORE UPDATE ON view_log
        WHEN NEW.title = 'blocked metadata'
        BEGIN SELECT RAISE(ABORT, 'hist48 blocked'); END
      ''');
      final beforeFailure = commits;
      await expectLater(
        history.saveViewInfo(const ComicSimple(
          id: 94801,
          title: 'blocked metadata',
          cover: 'https://example.invalid/rejected.jpg',
          favouriteId: 0,
        ), initialRank: 9),
        throwsA(predicate<Object>(
          (error) => error.toString().contains('hist48 blocked'),
        )),
      );
      expect(commits, beforeFailure);
      final unchanged = (await db.query('view_log',
          where: 'comic_id = ?', whereArgs: <Object?>[comic.id])).single;
      expect(unchanged['title'], comic.title);
      expect(unchanged['cover'], comic.cover);
      expect(unchanged['last_page'], 3);
      await history.updateViewLog(comic.id, 4);
      expect(await history.loadViewLog(comic.id), 4);
    } finally {
      await sub.cancel();
      await closeStorage();
    }
  });

  group('Unified +48 ComicHistoriesScreen -> ShelfScreen(historyOnly: true)', () {
    testWidgets(
      'const ComicHistoriesScreen delegates to ShelfScreen(historyOnly: true) without uncaught errors',
      (tester) async {
        const Widget constRouteCheck = ComicHistoriesScreen();
        expect(constRouteCheck, isA<ComicHistoriesScreen>());

        await tester.pumpWidget(
          const MaterialApp(home: ComicHistoriesScreen()),
        );
        await tester.pumpAndSettle();

        final shelf = tester.widget<ShelfScreen>(find.byType(ShelfScreen));
        expect(shelf.historyOnly, isTrue);
        expect(shelf.laterOnly, isFalse);
        expect(shelf.collectionOnly, isFalse);
        expect(
          find.descendant(of: find.byType(AppBar), matching: find.text('阅读历史')),
          findsOneWidget,
        );
        expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);
        expect(find.byIcon(Icons.delete_forever), findsNothing);
        await tester.tap(find.byKey(shelfMoreMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(shelfClearHistoryButtonKey), findsOneWidget);
        expect(find.byKey(shelfRefreshButtonKey), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'sorts recent histories by viewedAt desc, excludes unread downloads and later-only entries, and filters by progress',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final repo = _FakeHistoryShelfRepository(
          histories: const <ShelfHistoryRecord>[
            // Older reading item, but has a newer marker timestamp -> must still sort by viewedAt.
            ShelfHistoryRecord(
              comicId: 101,
              title: '历史阅读中',
              cover: 'https://example.invalid/101.jpg',
              lastPage: 4,
              viewedAt: 1734150001000,
            ),
            // Tie on viewedAt with #103 -> higher comicId (#103) must come first.
            ShelfHistoryRecord(
              comicId: 102,
              title: '',
              cover: '',
              lastPage: 19,
              viewedAt: 1734150005000,
            ),
            ShelfHistoryRecord(
              comicId: 103,
              title: '最新未知进度',
              cover: 'https://example.invalid/103.jpg',
              lastPage: 0,
              viewedAt: 1734150005000,
            ),
            // Newest overall (progress-only offline reading attached to download #104).
            ShelfHistoryRecord(
              comicId: 104,
              title: '',
              cover: '',
              lastPage: 6,
              viewedAt: 1734150009000,
            ),
          ],
          downloads: <ShelfDownloadRecord>[
            _download(id: 102, title: '本地已读完', pageCount: 20),
            _download(id: 104, title: '离线阅读中', pageCount: 30),
            // Must NOT appear in historyOnly: completed download without view_log.
            _download(
              id: 201,
              title: '已下载未读不应出现',
              pageCount: 18,
              tags: const <String>['短篇'],
              updatedAt: 1734190000000,
            ),
            // Must NOT appear in historyOnly: pending/failed downloads without view_log.
            _download(
              id: 202,
              title: '下载中不应出现',
              status: downloadStatusPending,
              pageCount: 16,
              pageDown: 4,
            ),
            _download(
              id: 203,
              title: '下载失败不应出现',
              status: downloadStatusFailed,
              pageCount: 16,
              pageDown: 2,
            ),
          ],
          initialMarkers: const <int, ShelfMarker>{
            101: ShelfMarker(
              readLater: true,
              tags: <String>['追更'],
              updatedAt: 1734199000000,
              laterAddedAt: 1734199000000,
            ),
            // Must NOT appear in historyOnly: later-only orphan marker without view_log.
            301: ShelfMarker(
              readLater: true,
              tags: <String>['稍后标签'],
              titleSnapshot: '仅稍后再看不应出现',
              updatedAt: 1734199500000,
              laterAddedAt: 1734199500000,
            ),
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ShelfScreen(
              historyOnly: true,
              repositoryForTest: repo,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Unread downloaded / pending / failed / later-only entries never leak into historyOnly.
        expect(find.text('已下载未读不应出现'), findsNothing);
        expect(find.text('下载中不应出现'), findsNothing);
        expect(find.text('下载失败不应出现'), findsNothing);
        expect(find.text('仅稍后再看不应出现'), findsNothing);
        expect(
          find.byKey(const ValueKey<String>('shelf_filter_downloadedUnread')),
          findsNothing,
        );

        // History items are ordered by viewedAt DESC, then comicId DESC: 104, 103, 102, 101.
        final y104 = tester.getTopLeft(find.byKey(const ValueKey<int>(104))).dy;
        final y103 = tester.getTopLeft(find.byKey(const ValueKey<int>(103))).dy;
        final y102 = tester.getTopLeft(find.byKey(const ValueKey<int>(102))).dy;
        final y101 = tester.getTopLeft(find.byKey(const ValueKey<int>(101))).dy;
        expect(y104, lessThan(y103));
        expect(y103, lessThan(y102));
        expect(y102, lessThan(y101));

        // Filter: reading -> 104 (offline reading) and 101 (online reading).
        await tester.tap(
          find.byKey(const ValueKey<String>('shelf_filter_reading')),
        );
        await tester.pumpAndSettle();
        expect(find.text('离线阅读中'), findsOneWidget);
        expect(find.text('历史阅读中'), findsOneWidget);
        expect(find.text('本地已读完'), findsNothing);
        expect(find.text('最新未知进度'), findsNothing);

        // Filter: finished -> 102 only.
        await tester.tap(
          find.byKey(const ValueKey<String>('shelf_filter_finished')),
        );
        await tester.pumpAndSettle();
        expect(find.text('本地已读完'), findsOneWidget);
        expect(find.text('离线阅读中'), findsNothing);
        expect(find.text('历史阅读中'), findsNothing);

        // Filter: unknown -> 103 only.
        await tester.tap(
          find.byKey(const ValueKey<String>('shelf_filter_unknown')),
        );
        await tester.pumpAndSettle();
        expect(find.text('最新未知进度'), findsOneWidget);
        expect(find.text('本地已读完'), findsNothing);

        // Filter: readLater -> 101 only (never leaks later-only #301).
        await tester.tap(
          find.byKey(const ValueKey<String>('shelf_filter_readLater')),
        );
        await tester.pumpAndSettle();
        expect(find.text('历史阅读中'), findsOneWidget);
        expect(find.text('仅稍后再看不应出现'), findsNothing);

        // The horizontal chip strip extends beyond the viewport; scroll to the
        // actual target rather than tapping an off-screen chip (x=823 at 800px).
        // Filter: downloaded -> 104 and 102 only (never leaks unread download #201).
        final downloadedFilter =
            find.byKey(const ValueKey<String>('shelf_filter_downloaded'));
        await tester.ensureVisible(downloadedFilter);
        await tester.pumpAndSettle();
        await tester.tap(downloadedFilter);
        await tester.pumpAndSettle();
        expect(find.text('离线阅读中'), findsOneWidget);
        expect(find.text('本地已读完'), findsOneWidget);
        expect(find.text('已下载未读不应出现'), findsNothing);

        // Back to all; scroll the chip strip back before tapping.
        final allFilter =
            find.byKey(const ValueKey<String>('shelf_filter_all'));
        await tester.ensureVisible(allFilter);
        await tester.pumpAndSettle();
        await tester.tap(allFilter);
        await tester.pumpAndSettle();
        expect(find.text('离线阅读中'), findsOneWidget);
        expect(find.text('历史阅读中'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'supports single history removal and confirmed clear-all without clearing local markers or downloads',
      (tester) async {
        final deletedIds = <int>[];
        var clearAllCalls = 0;

        final repo = _FakeHistoryShelfRepository(
          histories: const <ShelfHistoryRecord>[
            ShelfHistoryRecord(
              comicId: 401,
              title: '待删单条历史',
              cover: 'https://example.invalid/401.jpg',
              lastPage: 5,
              viewedAt: 1734150008000,
            ),
            ShelfHistoryRecord(
              comicId: 402,
              title: '已下载且有标记历史',
              cover: 'https://example.invalid/402.jpg',
              lastPage: 19,
              viewedAt: 1734150004000,
            ),
          ],
          downloads: <ShelfDownloadRecord>[
            _download(
              id: 402,
              title: '已下载且有标记历史',
              pageCount: 20,
              tags: const <String>['全彩'],
            ),
            _download(
              id: 403,
              title: '已下载未读保留',
              pageCount: 16,
            ),
          ],
          initialMarkers: const <int, ShelfMarker>{
            401: ShelfMarker(
              readLater: true,
              tags: <String>['精选'],
              titleSnapshot: '待删单条历史',
              updatedAt: 1734160000000,
              laterAddedAt: 1734160000000,
            ),
            402: ShelfMarker(
              readLater: true,
              tags: <String>['二刷'],
              titleSnapshot: '已下载且有标记历史',
              updatedAt: 1734160000000,
              laterAddedAt: 1734160000000,
            ),
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ShelfScreen(
              historyOnly: true,
              repositoryForTest: repo,
              onDeleteHistoryByIdForTest: (id) async {
                deletedIds.add(id);
                await repo.deleteHistoryById(id);
              },
              onClearAllHistoryForTest: () async {
                clearAllCalls++;
                await repo.clearAllHistory();
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('待删单条历史'), findsOneWidget);
        expect(find.text('已下载且有标记历史'), findsOneWidget);
        expect(find.text('已下载未读保留'), findsNothing);

        // Delete a single history record via card menu -> requires confirmation and preserves marker.
        await tester.tap(find.byKey(const ValueKey<String>('shelf_menu_401')));
        await tester.pumpAndSettle();
        expect(find.byType(PopupMenuDivider), findsOneWidget);
        final openOnlineDy = tester.getTopLeft(find.text('打开在线详情')).dy;
        final dividerDy =
            tester.getTopLeft(find.byType(PopupMenuDivider)).dy;
        final deleteHistoryDy =
            tester.getTopLeft(find.text('删除此条历史记录')).dy;
        expect(dividerDy, greaterThan(openOnlineDy));
        expect(deleteHistoryDy, greaterThan(dividerDy));

        await tester.tap(find.text('删除此条历史记录'));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(AlertDialog, '删除阅读历史'), findsOneWidget);
        expect(find.textContaining('《待删单条历史》'), findsOneWidget);
        expect(
          find.textContaining('不会删除本地下载、稍后再看、自定义标签或官网收藏'),
          findsOneWidget,
        );
        final confirmButton = tester.widget<TextButton>(
          find.widgetWithText(TextButton, '删除历史'),
        );
        final expectedErrorColor = Theme.of(
          tester.element(find.byType(AlertDialog)),
        ).colorScheme.error;
        expect(
          confirmButton.style?.foregroundColor?.resolve(<WidgetState>{}),
          expectedErrorColor,
        );

        // Cancel keeps item 401 and does not call deletion.
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(deletedIds, isEmpty);
        expect(find.text('待删单条历史'), findsOneWidget);

        // Confirm deletes item 401 while preserving markers and item 402.
        await tester.tap(find.byKey(const ValueKey<String>('shelf_menu_401')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除此条历史记录'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除历史'));
        await tester.pumpAndSettle();

        expect(deletedIds, <int>[401]);
        expect(find.text('待删单条历史'), findsNothing);
        expect(find.text('已下载且有标记历史'), findsOneWidget);
        final markersAfterSingle = await repo.currentMarkers();
        expect(markersAfterSingle[401]?.readLater, isTrue);
        expect(markersAfterSingle[401]?.tags, <String>['精选']);

        // Tap clear-all history -> cancel first -> nothing cleared.
        await tester.tap(find.byKey(shelfMoreMenuButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(shelfClearHistoryButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('清空阅读历史'), findsOneWidget);
        expect(
          find.textContaining('不会删除本地下载、稍后再看、自定义标签或官网收藏'),
          findsOneWidget,
        );
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(clearAllCalls, 0);
        expect(find.text('已下载且有标记历史'), findsOneWidget);

        // Tap clear-all history -> confirm -> histories empty, markers & downloads intact.
        await tester.tap(find.byKey(shelfMoreMenuButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(shelfClearHistoryButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();

        expect(clearAllCalls, 1);
        expect(repo.histories, isEmpty);
        expect(repo.downloads.map((d) => d.id).toList(), <int>[402, 403]);
        final markersAfterClearAll = await repo.currentMarkers();
        expect(markersAfterClearAll.keys.toSet(), <int>{401, 402});
        expect(markersAfterClearAll[402]?.tags, <String>['二刷']);

        expect(find.byKey(shelfEmptyStateKey), findsOneWidget);
        expect(find.text('暂无阅读历史'), findsOneWidget);
        expect(find.text('已下载未读保留'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('ShelfScreen(collectionOnly: true) and default/no-login narrow view', () {
    testWidgets(
      'provides full marker and tag access on collectionOnly: true even without reading history',
      (tester) async {
        final opened = <({int id, bool forceOnline})>[];
        final repo = _FakeHistoryShelfRepository(
          histories: const <ShelfHistoryRecord>[
            // Plain history-only item with no marker and no download tags -> excluded from collectionOnly.
            ShelfHistoryRecord(
              comicId: 501,
              title: '无标记纯历史不应出现',
              cover: 'https://example.invalid/501.jpg',
              lastPage: 3,
              viewedAt: 1734150000000,
            ),
          ],
          downloads: <ShelfDownloadRecord>[
            _download(
              id: 502,
              title: '带下载标签作品',
              pageCount: 24,
              tags: const <String>['全彩'],
            ),
          ],
          initialMarkers: const <int, ShelfMarker>{
            503: ShelfMarker(
              readLater: true,
              tags: <String>['收藏整理'],
              titleSnapshot: '仅本地标记作品',
              updatedAt: 1734160000000,
              laterAddedAt: 1734160000000,
            ),
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ShelfScreen(
              collectionOnly: true,
              repositoryForTest: repo,
              onOpenItemForTest: (_, item, {bool forceOnline = false}) {
                opened.add((id: item.comicId, forceOnline: forceOnline));
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(of: find.byType(AppBar), matching: find.text('标签整理')),
          findsOneWidget,
        );
        expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);
        expect(find.text('无标记纯历史不应出现'), findsNothing);
        expect(find.text('带下载标签作品'), findsOneWidget);
        expect(find.text('仅本地标记作品'), findsOneWidget);
        expect(find.text('#收藏整理'), findsOneWidget);

        // Tap orphan marker item -> triggers navigation callback.
        await tester.tap(find.text('仅本地标记作品'));
        await tester.pumpAndSettle();
        expect(opened.last, (id: 503, forceOnline: false));

        // Add custom tag on downloaded item #502.
        await tester.tap(
          find.byKey(const ValueKey<String>('shelf_edit_tags_502')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('LAB_SHELF_TAG_INPUT')),
          '高分, 晚点看',
        );
        await tester.tap(find.byKey(const Key('LAB_SHELF_TAG_SAVE_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.text('#高分'), findsOneWidget);
        expect(find.text('#晚点看'), findsOneWidget);

        // Filter by custom tag chip.
        await tester.tap(find.byKey(const ValueKey<String>('shelf_tag_高分')));
        await tester.pumpAndSettle();
        expect(find.text('带下载标签作品'), findsOneWidget);
        expect(find.text('仅本地标记作品'), findsNothing);

        // Toggle tag chip off to show both items again.
        await tester.tap(find.byKey(const ValueKey<String>('shelf_tag_高分')));
        await tester.pumpAndSettle();
        expect(find.text('仅本地标记作品'), findsOneWidget);

        // Toggle read-later on #502 and verify undo restores previous state.
        await tester.tap(
          find.byKey(const ValueKey<String>('shelf_read_later_502')),
        );
        await tester.pumpAndSettle();
        expect((await repo.currentMarkers())[502]?.readLater, isTrue);
        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        expect((await repo.currentMarkers())[502]?.readLater ?? false, isFalse);

        // Delete single marker on #503 via card menu.
        await tester.tap(find.byKey(const ValueKey<String>('shelf_menu_503')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除本地标记'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除标记'));
        await tester.pumpAndSettle();
        expect(find.text('仅本地标记作品'), findsNothing);
        expect((await repo.currentMarkers()).containsKey(503), isFalse);

        // Clear all remaining markers from AppBar overflow menu -> download #502 stays via downloadTags.
        await tester.tap(find.byKey(shelfMoreMenuButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(shelfClearAllMarkersMenuKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('全部清空'));
        await tester.pumpAndSettle();

        expect(await repo.currentMarkers(), isEmpty);
        expect(find.text('带下载标签作品'), findsOneWidget);
        expect(find.text('#高分'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'renders cleanly in default no-login 320px narrow view with low motion for historyOnly and collectionOnly',
      (tester) async {
        // Detail-only vs reader-mount SQLite history recording is covered in
        // test/detail_reading_entry_test.dart; this suite stays strictly fake
        // and in-memory with zero real calls or files.
        expect(loginState, LoginState.noLogin);

        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final repo = _FakeHistoryShelfRepository(
          histories: const <ShelfHistoryRecord>[
            ShelfHistoryRecord(
              comicId: 601,
              title: '超长窄屏默认未登录阅读历史标题测试省略与换行表现',
              cover: 'https://example.invalid/601.jpg',
              lastPage: 7,
              viewedAt: 1734150000000,
            ),
          ],
          downloads: <ShelfDownloadRecord>[
            _download(
              id: 601,
              title: '超长窄屏默认未登录阅读历史标题测试省略与换行表现',
              pageCount: 24,
              tags: const <String>['窄屏标签一', '窄屏标签二', '窄屏标签三', '窄屏标签四'],
            ),
          ],
          initialMarkers: const <int, ShelfMarker>{
            601: ShelfMarker(
              readLater: true,
              tags: <String>['自定义甲', '自定义乙'],
              updatedAt: 1734160000000,
              laterAddedAt: 1734160000000,
            ),
          },
        );

        Widget wrapLowMotion(Widget home) {
          return MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: home,
          );
        }

        await tester.pumpWidget(
          wrapLowMotion(
            ShelfScreen(
              historyOnly: true,
              repositoryForTest: repo,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.descendant(of: find.byType(AppBar), matching: find.text('阅读历史')),
          findsOneWidget,
        );
        expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);
        expect(find.byKey(shelfRefreshButtonKey), findsNothing);

        final switcher = tester.widget<AnimatedSwitcher>(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byType(AnimatedSwitcher),
          ),
        );
        expect(switcher.duration, Duration.zero);

        // Search never adds a duplicate destructive action to the narrow toolbar.
        await tester.tap(find.byKey(shelfSearchButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(shelfSearchFieldKey), findsOneWidget);
        expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);
        await tester.tap(find.byIcon(Icons.close));
        await tester.pumpAndSettle();
        expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);
        await tester.tap(find.byKey(shelfMoreMenuButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(shelfClearHistoryButtonKey), findsOneWidget);
        expect(find.byKey(shelfClearHistoryButtonKey).hitTestable(), findsOneWidget);
        expect(find.byKey(shelfRefreshButtonKey), findsOneWidget);
        await tester.tap(find.byKey(shelfRefreshButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);
        expect(find.byKey(shelfRefreshButtonKey), findsNothing);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          wrapLowMotion(
            ShelfScreen(
              collectionOnly: true,
              repositoryForTest: repo,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.descendant(of: find.byType(AppBar), matching: find.text('标签整理')),
          findsOneWidget,
        );
        expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);
        expect(find.text('#自定义甲'), findsOneWidget);
      },
    );

    testWidgets(
      '320px history at 2.0x keeps full title, back/search targets and confirmed overflow clear',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        final semantics = tester.ensureSemantics();
        try {
          final repo = _FakeHistoryShelfRepository(
            histories: const <ShelfHistoryRecord>[
              ShelfHistoryRecord(
                comicId: 701,
                title: '大字历史',
                cover: '',
                lastPage: 7,
                viewedAt: 1734150000000,
              ),
            ],
            downloads: <ShelfDownloadRecord>[
              _download(id: 701, title: '大字历史', pageCount: 24),
            ],
            initialMarkers: const <int, ShelfMarker>{
              701: ShelfMarker(readLater: true, tags: <String>['保留']),
            },
          );
          var clearCalls = 0;
          await tester.pumpWidget(
            MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(2.0),
                  disableAnimations: true,
                ),
                child: child!,
              ),
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => ShelfScreen(
                          historyOnly: true,
                          repositoryForTest: repo,
                          onClearAllHistoryForTest: () async {
                            clearCalls++;
                            await repo.clearAllHistory();
                          },
                        ),
                      ),
                    ),
                    child: const Text('打开历史'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('打开历史'));
          await tester.pumpAndSettle();

          final appBar = find.byType(AppBar);
          final title = find.descendant(of: appBar, matching: find.text('阅读历史'));
          expect(title, findsOneWidget);
          expect(tester.widget<AppBar>(appBar).bottom, isNotNull);
          final titleWidget = tester.widget<Text>(title);
          final titlePainter = TextPainter(
            text: TextSpan(
              text: titleWidget.data,
              style: DefaultTextStyle.of(tester.element(title))
                  .style
                  .merge(titleWidget.style),
            ),
            textDirection: TextDirection.ltr,
            textScaler: TextScaler.linear(2.0),
          )..layout();
          expect(tester.getSize(title).width, greaterThanOrEqualTo(titlePainter.width));
          expect(tester.getSize(title).height, greaterThanOrEqualTo(titlePainter.height));
          titlePainter.dispose();
          final toolbarRect = tester.getRect(appBar);
          final titleRect = tester.getRect(title);
          expect(toolbarRect.contains(titleRect.topLeft), isTrue);
          expect(toolbarRect.contains(titleRect.bottomRight), isTrue);
          for (final target in <Finder>[
            find.byType(BackButton),
            find.byKey(shelfSearchButtonKey),
            find.byKey(shelfMoreMenuButtonKey),
          ]) {
            expect(target.hitTestable(), findsOneWidget);
            final size = tester.getSize(target);
            expect(size.width, greaterThanOrEqualTo(48));
            expect(size.height, greaterThanOrEqualTo(48));
          }
          expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);
          expect(find.byKey(shelfRefreshButtonKey), findsNothing);
          expect(find.byIcon(Icons.delete_forever), findsNothing);
          expect(tester.takeException(), isNull);

          // Card action buttons keep >= 44x44dp touch targets even on 320px width.
          for (final cardAction in <Finder>[
            find.byKey(const ValueKey<String>('shelf_read_later_701')),
            find.byKey(const ValueKey<String>('shelf_menu_701')),
          ]) {
            expect(cardAction.hitTestable(), findsOneWidget);
            final size = tester.getSize(cardAction);
            expect(size.width, greaterThanOrEqualTo(44));
            expect(size.height, greaterThanOrEqualTo(44));
          }

          // Filter and tag chip bars grow with 2.0x text scale without vertical clipping.
          for (final chipFinder in <Finder>[
            find.byKey(const ValueKey<String>('shelf_filter_all')),
            find.byKey(const ValueKey<String>('shelf_tag_保留')),
          ]) {
            expect(chipFinder, findsOneWidget);
            final labelFinder = find.descendant(
              of: chipFinder,
              matching: find.byType(Text),
            );
            expect(labelFinder, findsOneWidget);
            final labelWidget = tester.widget<Text>(labelFinder);
            final labelPainter = TextPainter(
              text: TextSpan(
                text: labelWidget.data,
                style: DefaultTextStyle.of(tester.element(labelFinder))
                    .style
                    .merge(labelWidget.style),
              ),
              textDirection: TextDirection.ltr,
              textScaler: const TextScaler.linear(2.0),
            )..layout();
            final chipRect = tester.getRect(chipFinder);
            final labelRect = tester.getRect(labelFinder);
            expect(chipRect.height, greaterThanOrEqualTo(labelPainter.height));
            expect(labelRect.height, greaterThanOrEqualTo(labelPainter.height));
            expect(chipRect.top, lessThanOrEqualTo(labelRect.top));
            expect(chipRect.bottom, greaterThanOrEqualTo(labelRect.bottom));
            labelPainter.dispose();
          }

          await tester.tap(find.byKey(shelfSearchButtonKey));
          await tester.pumpAndSettle();
          expect(find.byKey(shelfSearchFieldKey).hitTestable(), findsOneWidget);
          await tester.enterText(find.byKey(shelfSearchFieldKey), '大字历史');
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey<int>(701)), findsOneWidget);
          expect(repo.histories.single.lastPage, 7);
          expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);
          await tester.tap(find.byTooltip('关闭筛选'));
          await tester.pumpAndSettle();
          expect(title, findsOneWidget);
          expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);

          // Both cancellation and confirmation are reachable only via overflow.
          for (final confirm in <bool>[false, true]) {
            await tester.tap(find.byKey(shelfMoreMenuButtonKey));
            await tester.pumpAndSettle();
            final clear = find.byKey(shelfClearHistoryButtonKey);
            expect(clear, findsOneWidget);
            expect(clear.hitTestable(), findsOneWidget);
            expect(find.bySemanticsLabel('清空阅读历史'), findsOneWidget);
            expect(tester.getSize(clear).height, greaterThanOrEqualTo(48));
            expect(clearCalls, 0);
            await tester.tap(clear);
            await tester.pumpAndSettle();
            expect(find.widgetWithText(AlertDialog, '清空阅读历史'), findsOneWidget);
            expect(clearCalls, 0);
            await tester.tap(find.text(confirm ? '确定' : '取消'));
            await tester.pumpAndSettle();
            expect(clearCalls, confirm ? 1 : 0);
            expect(repo.histories.length, confirm ? 0 : 1);
            expect(find.byKey(shelfClearHistoryButtonKey), findsNothing);
            expect(repo.downloads.single.id, 701);
            final marker = (await repo.currentMarkers())[701]!;
            expect(marker.readLater, isTrue);
            expect(marker.tags, <String>['保留']);
            expect(tester.takeException(), isNull);
          }
          expect(find.text('暂无阅读历史'), findsOneWidget);
          await tester.tap(find.byType(BackButton));
          await tester.pumpAndSettle();
          expect(find.text('打开历史'), findsOneWidget);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'confirmed deletion of the last history record refreshes cleanly to empty state',
      (tester) async {
        final deletedIds = <int>[];
        final repo = _FakeHistoryShelfRepository(
          histories: const <ShelfHistoryRecord>[
            ShelfHistoryRecord(
              comicId: 801,
              title: '最后一条历史记录',
              cover: '',
              lastPage: 4,
              viewedAt: 1734150000000,
            ),
          ],
          downloads: const <ShelfDownloadRecord>[],
          initialMarkers: const <int, ShelfMarker>{
            801: ShelfMarker(readLater: true, tags: <String>['保留']),
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ShelfScreen(
              historyOnly: true,
              repositoryForTest: repo,
              onDeleteHistoryByIdForTest: (id) async {
                deletedIds.add(id);
                await repo.deleteHistoryById(id);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('最后一条历史记录'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey<String>('shelf_menu_801')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除此条历史记录'));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(AlertDialog, '删除阅读历史'), findsOneWidget);
        await tester.tap(find.text('删除历史'));
        await tester.pumpAndSettle();

        expect(deletedIds, <int>[801]);
        expect(find.byKey(shelfEmptyStateKey), findsOneWidget);
        expect(find.text('暂无阅读历史'), findsOneWidget);
        expect((await repo.currentMarkers())[801]?.readLater, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
