import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart'
    show downloadStatusFailed, downloadStatusPending, downloadStatusSuccess;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/screens/components/batch_download_helper.dart';

import 'support/shelf_fakes.dart';

class _RecordingKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};
  int writeCount = 0;

  @override
  Future<String> read(String key) async => data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    writeCount++;
    data[key] = value;
  }
}

class _BatchFakeShelfRepository extends FakeShelfRepository {
  final List<ShelfHistoryRecord> histories;
  final List<ShelfDownloadRecord> downloads;
  final _RecordingKvStore kv;
  Map<int, ShelfMarker>? _initialMarkers;
  bool _seeded = false;

  _BatchFakeShelfRepository({
    List<ShelfHistoryRecord>? histories,
    List<ShelfDownloadRecord>? downloads,
    Map<int, ShelfMarker>? initialMarkers,
    String? rawKvOverride,
  }) : histories = List<ShelfHistoryRecord>.of(
         histories ?? const <ShelfHistoryRecord>[],
       ),
       downloads = List<ShelfDownloadRecord>.of(
         downloads ?? const <ShelfDownloadRecord>[],
       ),
       kv = _RecordingKvStore() {
    if (rawKvOverride != null) {
      kv.data[labShelfMarkersPropertyKey] = rawKvOverride;
      _seeded = true;
    } else if (initialMarkers != null && initialMarkers.isNotEmpty) {
      _initialMarkers = Map<int, ShelfMarker>.of(initialMarkers);
    }
    _effectiveStore = ShelfMarkerStore(kv: kv, nowMs: () => 1766570000000);
    _effectiveController = ShelfLaterController(store: _effectiveStore);
  }

  late final ShelfMarkerStore _effectiveStore;
  late final ShelfLaterController _effectiveController;

  Future<void> _ensureSeeded() async {
    if (_seeded) return;
    _seeded = true;
    final seed = _initialMarkers;
    if (seed != null) {
      await seedShelfMarkers(kv, seed);
      kv.writeCount = 0;
    }
  }

  Future<Map<int, ShelfMarker>> currentMarkers() async {
    await _ensureSeeded();
    return (await _effectiveStore.inspectMarkers()).markers;
  }

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    await _ensureSeeded();
    final inspection = await _effectiveStore.inspectMarkers();
    final currentHistories = List<ShelfHistoryRecord>.unmodifiable(histories);
    final currentDownloads = List<ShelfDownloadRecord>.unmodifiable(downloads);
    return ShelfSnapshot(
      histories: currentHistories,
      downloads: currentDownloads,
      markers: Map<int, ShelfMarker>.unmodifiable(inspection.markers),
      items: mergeShelfItems(
        histories: currentHistories,
        downloads: currentDownloads,
        markers: inspection.markers,
      ),
      hasMoreHistory: false,
      loadedHistoryLimit: historyLimit,
      storageIssue: inspection.issue,
    );
  }

  @override
  Future<ShelfLaterMutationResult> setReadLater(
    int comicId,
    bool readLater, {
    String? titleSnapshot,
  }) async {
    await _ensureSeeded();
    return _effectiveController.setLater(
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
    return _effectiveController.undoLaterMutation(mutation);
  }

  @override
  Future<Map<int, ShelfMarker>> setTags(
    int comicId,
    Iterable<String> tags,
  ) async {
    await _ensureSeeded();
    return _effectiveController.setTags(comicId, tags);
  }

  @override
  Future<Map<int, ShelfMarker>> removeMarker(int comicId) async {
    await _ensureSeeded();
    return _effectiveController.removeMarker(comicId);
  }

  @override
  Future<Map<int, ShelfMarker>> clearAllReadLater() async {
    await _ensureSeeded();
    return _effectiveController.clearAllLater();
  }

  @override
  Future<Map<int, ShelfMarker>> clearAllMarkers() async {
    await _ensureSeeded();
    return _effectiveController.clearAllMarkers();
  }

  @override
  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
  }) async {
    await _ensureSeeded();
    return _effectiveController.setLaterBatch(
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
    return _effectiveController.undoBatchLaterMutation(mutation);
  }

  @override
  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) async {
    await _ensureSeeded();
    return _effectiveController.updateTagsBatch(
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
    return _effectiveController.removeMarkersBatch(comicIds);
  }
}

ShelfHistoryRecord _history(
  int id,
  String title, {
  int lastPage = 5,
  int viewedAt = 1766560000000,
}) {
  return ShelfHistoryRecord(
    comicId: id,
    title: title,
    cover: 'https://example.invalid/$id.jpg',
    lastPage: lastPage,
    viewedAt: viewedAt,
  );
}

ShelfDownloadRecord _download(
  int id,
  String title, {
  int status = downloadStatusSuccess,
  int pageCount = 20,
  int pageDown = 20,
}) {
  return ShelfDownloadRecord(
    id: id,
    host: 'https://example.invalid',
    cover: 'https://example.invalid/$id.jpg',
    title: title,
    status: status,
    coverDownload: false,
    fetchedInfo: true,
    fetchPage: true,
    pageCount: pageCount,
    pageDown: pageDown,
    deleting: false,
    coverPath: '',
    createdAt: 1766550000000,
    updatedAt: 1766550000000,
  );
}

void main() {
  group('ShelfMarkerStore batch mutations & KV protection', () {
    test(
      'setReadLaterBatch and undoBatchLaterMutation execute in single KV writes and preserve concurrent tag edits',
      () async {
        final kv = _RecordingKvStore();
        final store = ShelfMarkerStore(kv: kv, nowMs: () => 1766570000000);
        await seedShelfMarkers(kv, const <int, ShelfMarker>{
          1: ShelfMarker(readLater: false, tags: <String>['保留A'], updatedAt: 1),
          2: ShelfMarker(
            readLater: true,
            tags: <String>['保留B'],
            laterAddedAt: 100,
            titleSnapshot: '旧标题2',
            updatedAt: 100,
          ),
        });
        kv.writeCount = 0;

        final batchResult = await store.setReadLaterBatch(
          const <int>[1, 2, 3, 1],
          true,
          titleSnapshots: const <int, String>{1: '作品一', 3: '作品三'},
        );
        expect(kv.writeCount, 1);
        expect(batchResult.affectedCount, 2);
        expect(batchResult.markers[1]?.readLater, isTrue);
        expect(batchResult.markers[1]?.tags, <String>['保留A']);
        expect(batchResult.markers[1]?.titleSnapshot, '作品一');
        expect(batchResult.markers[2]?.readLater, isTrue);
        expect(batchResult.markers[2]?.laterAddedAt, 100);
        expect(batchResult.markers[3]?.readLater, isTrue);
        expect(batchResult.markers[3]?.titleSnapshot, '作品三');

        // Simulate concurrent custom tag edit on comic #1 before Undo.
        await store.setTags(1, const <String>['保留A', '新增并发标签']);
        kv.writeCount = 0;

        final undone = await store.undoBatchLaterMutation(batchResult);
        expect(kv.writeCount, 1);
        expect(undone[1]?.readLater, isFalse);
        expect(undone[1]?.tags, <String>['保留A', '新增并发标签']);
        expect(undone[2]?.readLater, isTrue);
        expect(undone[2]?.laterAddedAt, 100);
        expect(undone.containsKey(3), isFalse);
      },
    );

    test(
      'updateTagsBatch adds and removes tags atomically while preserving untouched tags',
      () async {
        final kv = _RecordingKvStore();
        final store = ShelfMarkerStore(kv: kv, nowMs: () => 1766570000000);
        await seedShelfMarkers(kv, const <int, ShelfMarker>{
          10: ShelfMarker(
            readLater: true,
            tags: <String>['保留甲', '待移除'],
            laterAddedAt: 50,
            updatedAt: 50,
          ),
          11: ShelfMarker(
            readLater: false,
            tags: <String>['保留乙', '待移除'],
            updatedAt: 50,
          ),
        });
        kv.writeCount = 0;

        final updated = await store.updateTagsBatch(
          const <int>[10, 11, 12],
          addTags: const <String>['新标签'],
          removeTags: const <String>['待移除'],
        );
        expect(kv.writeCount, 1);
        expect(updated[10]?.tags, <String>['保留甲', '新标签']);
        expect(updated[10]?.readLater, isTrue);
        expect(updated[11]?.tags, <String>['保留乙', '新标签']);
        expect(updated[12]?.tags, <String>['新标签']);
      },
    );

    test(
      'removeMarkersBatch removes only selected comics in one KV write',
      () async {
        final kv = _RecordingKvStore();
        final store = ShelfMarkerStore(kv: kv, nowMs: () => 1766570000000);
        await seedShelfMarkers(kv, const <int, ShelfMarker>{
          1: ShelfMarker(readLater: true, tags: <String>['A'], updatedAt: 1),
          2: ShelfMarker(readLater: true, tags: <String>['B'], updatedAt: 1),
          3: ShelfMarker(readLater: true, tags: <String>['C'], updatedAt: 1),
        });
        kv.writeCount = 0;

        final remaining = await store.removeMarkersBatch(const <int>[1, 3]);
        expect(kv.writeCount, 1);
        expect(remaining.keys, <int>[2]);
      },
    );

    test(
      'corrupted or unsupported-version KV blocks all batch writes with 0 KV writes',
      () async {
        for (final raw in const <String>[
          '{"v":1,"items":{"1":{"rl":true',
          '{"v":2,"items":{"1":{"rl":true}}}',
          '{"v":1,"items":{"1":{"rl":true},"bad":{"rl":"nope"}}}',
        ]) {
          final kv = _RecordingKvStore()
            ..data[labShelfMarkersPropertyKey] = raw;
          final store = ShelfMarkerStore(kv: kv, nowMs: () => 1766570000000);

          await expectLater(
            store.setReadLaterBatch(const <int>[1, 2], true),
            throwsA(isA<ShelfMarkerStorageException>()),
          );
          await expectLater(
            store.updateTagsBatch(
              const <int>[1, 2],
              addTags: const <String>['X'],
            ),
            throwsA(isA<ShelfMarkerStorageException>()),
          );
          await expectLater(
            store.removeMarkersBatch(const <int>[1]),
            throwsA(isA<ShelfMarkerStorageException>()),
          );
          await expectLater(
            store.undoBatchLaterMutation(
              const ShelfBatchLaterMutationResult(
                readLater: true,
                previousMarkers: <int, ShelfMarker>{1: ShelfMarker.empty},
                markers: <int, ShelfMarker>{},
                affectedCount: 1,
              ),
            ),
            throwsA(isA<ShelfMarkerStorageException>()),
          );

          expect(kv.writeCount, 0, reason: 'raw=$raw');
          expect(kv.data[labShelfMarkersPropertyKey], raw);
        }
      },
    );
  });

  group('ShelfScreen multi-select mode', () {
    testWidgets(
      'long-press enters selection mode across all four modes and back press exits without popping route',
      (tester) async {
        for (final mode
            in const <
              ({
                String name,
                bool historyOnly,
                bool laterOnly,
                bool collectionOnly,
              })
            >[
              (
                name: 'historyOnly',
                historyOnly: true,
                laterOnly: false,
                collectionOnly: false,
              ),
              (
                name: 'laterOnly',
                historyOnly: false,
                laterOnly: true,
                collectionOnly: false,
              ),
              (
                name: 'collectionOnly',
                historyOnly: false,
                laterOnly: false,
                collectionOnly: true,
              ),
              (
                name: 'all',
                historyOnly: false,
                laterOnly: false,
                collectionOnly: false,
              ),
            ]) {
          final repo = _BatchFakeShelfRepository(
            histories: <ShelfHistoryRecord>[
              _history(101, '测试作品甲'),
              _history(102, '测试作品乙'),
            ],
            initialMarkers: const <int, ShelfMarker>{
              101: ShelfMarker(
                readLater: true,
                tags: <String>['精选'],
                updatedAt: 1,
              ),
              102: ShelfMarker(
                readLater: true,
                tags: <String>['精选'],
                updatedAt: 2,
              ),
            },
          );
          var popped = false;
          await tester.pumpWidget(
            MaterialApp(
              key: ValueKey<String>('multi_select_app_${mode.name}'),
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () {
                        Navigator.of(context)
                            .push<void>(
                              MaterialPageRoute<void>(
                                builder: (_) => ShelfScreen(
                                  historyOnly: mode.historyOnly,
                                  laterOnly: mode.laterOnly,
                                  collectionOnly: mode.collectionOnly,
                                  repositoryForTest: repo,
                                ),
                              ),
                            )
                            .then((_) => popped = true);
                      },
                      child: const Text('OPEN'),
                    ),
                  ),
                ),
              ),
            ),
          );

          await tester.tap(find.text('OPEN'));
          await tester.pumpAndSettle();

          await tester.longPress(find.byKey(const ValueKey<int>(101)));
          await tester.pumpAndSettle();

          expect(
            find.text('已选 1 项'),
            findsOneWidget,
            reason: 'mode=${mode.name}',
          );
          expect(
            find.byKey(shelfSelectionBottomBarKey),
            findsOneWidget,
            reason: 'mode=${mode.name}',
          );

          // System back should exit selection mode without popping ShelfScreen.
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();

          expect(popped, isFalse, reason: 'mode=${mode.name}');
          expect(
            find.byType(ShelfScreen),
            findsOneWidget,
            reason: 'mode=${mode.name}',
          );
          expect(
            find.byKey(shelfSelectionBottomBarKey),
            findsNothing,
            reason: 'mode=${mode.name}',
          );
        }
      },
    );

    testWidgets(
      'batch Delete History requires confirmation and invokes clearHistoryByIds once',
      (tester) async {
        final deletedBatches = <List<int>>[];
        final repo = _BatchFakeShelfRepository(
          histories: <ShelfHistoryRecord>[
            _history(201, '历史甲', viewedAt: 1766560000000),
            _history(202, '历史乙', viewedAt: 1766550000000),
            _history(203, '历史丙', viewedAt: 1766540000000),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: ShelfScreen(
              historyOnly: true,
              repositoryForTest: repo,
              onDeleteHistoryByIdsForTest: (ids) async {
                final idList = ids.toList(growable: false);
                deletedBatches.add(idList);
                repo.histories.removeWhere((h) => idList.contains(h.comicId));
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Enter via overflow menu "多选管理"
        await tester.tap(find.byKey(shelfMoreMenuButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(shelfMultiSelectMenuKey));
        await tester.pumpAndSettle();
        expect(find.text('已选 0 项'), findsOneWidget);

        // Select two items by tapping cards
        await tester.tap(find.byKey(const ValueKey<int>(201)));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey<int>(202)));
        await tester.pumpAndSettle();
        expect(find.text('已选 2 项'), findsOneWidget);

        // Tap Delete History -> confirmation dialog appears
        await tester.tap(find.byKey(shelfBatchDeleteHistoryButtonKey));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('2 项'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('官网收藏'),
          ),
          findsOneWidget,
        );

        // Cancel -> 0 deletes, still in selection mode
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('取消'),
          ),
        );
        await tester.pumpAndSettle();
        expect(deletedBatches, isEmpty);
        expect(find.byKey(shelfSelectionBottomBarKey), findsOneWidget);

        // Confirm -> single clearHistoryByIds call with both IDs, exits selection mode
        await tester.tap(find.byKey(shelfBatchDeleteHistoryButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('删除历史'),
          ),
        );
        await tester.pumpAndSettle();

        expect(deletedBatches.length, 1);
        expect(deletedBatches.single.toSet(), <int>{201, 202});
        expect(find.byKey(shelfSelectionBottomBarKey), findsNothing);
        expect(find.text('历史甲'), findsNothing);
        expect(find.text('历史乙'), findsNothing);
        expect(find.text('历史丙'), findsOneWidget);
      },
    );

    testWidgets(
      'batch Read Later (with Undo), batch Edit Tags (preserving untouched tags), batch Download, and batch Remove Markers',
      (tester) async {
        final pushedDownloads = <List<ComicSimple>>[];
        final repo = _BatchFakeShelfRepository(
          histories: <ShelfHistoryRecord>[
            _history(301, '漫画一'),
            _history(302, '漫画二'),
            _history(303, '漫画三'),
          ],
          downloads: <ShelfDownloadRecord>[
            _download(302, '漫画二', status: downloadStatusSuccess),
            _download(303, '漫画三', status: downloadStatusFailed),
          ],
          initialMarkers: const <int, ShelfMarker>{
            301: ShelfMarker(
              readLater: false,
              tags: <String>['独有A', '共同标签'],
              updatedAt: 1,
            ),
            302: ShelfMarker(
              readLater: false,
              tags: <String>['独有B', '共同标签'],
              updatedAt: 2,
            ),
          },
        );

        final policy =
            FeedNetworkPolicy.forTesting(
                loadProperty: () async => '',
                saveProperty: (_) async {},
                monitorNetwork: false,
              )
              ..setDownloadOnlyWifi(false)
              ..debugSetKind(FeedNetworkKind.wifi);
        addTearDown(policy.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: ShelfScreen(
              repositoryForTest: repo,
              batchDownloadStatusLookupForTest: (_) async => const <int, int>{
                302: downloadStatusSuccess,
                303: downloadStatusFailed,
              },
              networkPolicyForTest: policy,
              onPushToDownloadsForTest: (comics) async {
                pushedDownloads.add(comics);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Long-press 301, then Select All visible
        await tester.longPress(find.byKey(const ValueKey<int>(301)));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(shelfSelectionSelectAllButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('已选 3 项'), findsOneWidget);

        // 1. Batch Read Later -> single KV write + Undo SnackBar
        repo.kv.writeCount = 0;
        await tester.tap(find.byKey(shelfBatchReadLaterButtonKey));
        await tester.pumpAndSettle();
        expect(repo.kv.writeCount, 1);
        var markers = await repo.currentMarkers();
        expect(markers[301]?.readLater, isTrue);
        expect(markers[302]?.readLater, isTrue);
        expect(markers[303]?.readLater, isTrue);

        // Tap Undo on SnackBar
        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        markers = await repo.currentMarkers();
        expect(markers[301]?.readLater, isFalse);
        expect(markers[302]?.readLater, isFalse);
        expect(markers.containsKey(303), isFalse);

        // 2. Batch Edit Tags -> add "新批次", mark "共同标签" for removal
        repo.kv.writeCount = 0;
        await tester.tap(find.byKey(shelfBatchEditTagsButtonKey));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('LAB_SHELF_BATCH_TAG_INPUT')),
          '新批次',
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('batch_remove_tag_共同标签')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('LAB_SHELF_BATCH_TAG_SAVE_BUTTON')),
        );
        await tester.pumpAndSettle();

        expect(repo.kv.writeCount, 1);
        markers = await repo.currentMarkers();
        expect(markers[301]?.tags, <String>['独有A', '新批次']);
        expect(markers[302]?.tags, <String>['独有B', '新批次']);
        expect(markers[303]?.tags, <String>['新批次']);

        // 3. Batch Download -> shows confirmation dialog, queues eligible 301 and 303 (skips completed 302), exits selection mode
        await tester.tap(find.byKey(shelfBatchDownloadButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(batchDownloadConfirmDialogKey), findsOneWidget);
        expect(find.text('将加入下载队列：2 部作品'), findsOneWidget);
        expect(find.text('已跳过：1 部（已下载或在下载队列中）'), findsOneWidget);
        await tester.tap(find.byKey(batchDownloadConfirmButtonKey));
        await tester.pumpAndSettle();
        expect(pushedDownloads.length, 1);
        expect(pushedDownloads.single.map((c) => c.id).toSet(), <int>{
          301,
          303,
        });
        expect(find.byKey(shelfSelectionBottomBarKey), findsNothing);

        // Dismiss confirmation SnackBar, then re-enter selection mode and select all for Step 4
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();
        await tester.longPress(find.byKey(const ValueKey<int>(301)));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(shelfSelectionSelectAllButtonKey));
        await tester.pumpAndSettle();

        // 4. Batch Remove Markers -> requires confirmation, removes markers, exits selection mode
        await tester.tap(find.byKey(shelfBatchRemoveMarkersButtonKey));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('移除标记'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(shelfSelectionBottomBarKey), findsNothing);
        markers = await repo.currentMarkers();
        expect(markers, isEmpty);
      },
    );

    testWidgets(
      'selection prunes when filters change, invert works, 48dp touch targets & reduced motion hold',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = _BatchFakeShelfRepository(
          histories: <ShelfHistoryRecord>[
            _history(401, '阅读中作品', lastPage: 5),
            _history(402, '已读完作品', lastPage: 19),
            _history(403, '仅浏览作品', lastPage: 0),
          ],
          downloads: <ShelfDownloadRecord>[
            _download(402, '已读完作品', pageCount: 20, pageDown: 20),
          ],
          initialMarkers: const <int, ShelfMarker>{
            401: ShelfMarker(readLater: true, updatedAt: 1),
          },
        );

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(390, 844),
              disableAnimations: true,
            ),
            child: MaterialApp(
              home: ShelfScreen(historyOnly: true, repositoryForTest: repo),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Enter selection mode with 401 selected
        await tester.longPress(find.byKey(const ValueKey<int>(401)));
        await tester.pump();
        // With disableAnimations: true (reduced motion), selection bar appears immediately.
        expect(find.text('已选 1 项'), findsOneWidget);
        expect(find.byKey(shelfSelectionBottomBarKey), findsOneWidget);

        // Verify >= 48dp touch targets on contextual AppBar, checkbox, and bottom bar buttons
        for (final key in <Key>[
          shelfSelectionCloseButtonKey,
          shelfSelectionSelectAllButtonKey,
          shelfSelectionInvertButtonKey,
          const ValueKey<String>('shelf_select_checkbox_401'),
          shelfBatchReadLaterButtonKey,
          shelfBatchEditTagsButtonKey,
          shelfBatchDownloadButtonKey,
          shelfBatchRemoveMarkersButtonKey,
          shelfBatchDeleteHistoryButtonKey,
        ]) {
          final size = tester.getSize(find.byKey(key));
          expect(
            size.width,
            greaterThanOrEqualTo(48.0),
            reason: 'width for $key was ${size.width}',
          );
          expect(
            size.height,
            greaterThanOrEqualTo(48.0),
            reason: 'height for $key was ${size.height}',
          );
        }

        // Invert selection -> selects 402 and 403 (2 items)
        await tester.tap(find.byKey(shelfSelectionInvertButtonKey));
        await tester.pump();
        expect(find.text('已选 2 项'), findsOneWidget);

        // Switch filter to "已读完" -> only 402 remains visible, so selection prunes from 2 to 1
        await tester.tap(
          find.byKey(const ValueKey<String>('shelf_filter_finished')),
        );
        await tester.pump();
        expect(find.text('已选 1 项'), findsOneWidget);

        // Close button exits selection mode cleanly
        await tester.tap(find.byKey(shelfSelectionCloseButtonKey));
        await tester.pump();
        expect(find.byKey(shelfSelectionBottomBarKey), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'renders selection mode cleanly on 320px narrow screen in dark mode with zero overflow',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final repo = _BatchFakeShelfRepository(
          histories: <ShelfHistoryRecord>[
            _history(501, '很长的漫画标题用来测试极窄屏幕下多选模式是否会产生溢出'),
            _history(502, '第二本作品'),
          ],
          downloads: <ShelfDownloadRecord>[
            _download(502, '第二本作品', status: downloadStatusPending),
          ],
          initialMarkers: const <int, ShelfMarker>{
            501: ShelfMarker(
              readLater: true,
              tags: <String>['长标签测试'],
              updatedAt: 1,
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

        await tester.longPress(find.byKey(const ValueKey<int>(501)));
        await tester.pumpAndSettle();

        // All 5 bottom bar actions visible on 320px narrow screen without overflow!
        expect(find.byKey(shelfBatchReadLaterButtonKey), findsOneWidget);
        expect(find.byKey(shelfBatchEditTagsButtonKey), findsOneWidget);
        expect(find.byKey(shelfBatchDownloadButtonKey), findsOneWidget);
        expect(find.byKey(shelfBatchRemoveMarkersButtonKey), findsOneWidget);
        expect(find.byKey(shelfBatchDeleteHistoryButtonKey), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'batch Download cancel keeps selection mode open and does not enqueue',
      (tester) async {
        final pushedDownloads = <List<ComicSimple>>[];
        final repo = _BatchFakeShelfRepository(
          histories: <ShelfHistoryRecord>[
            _history(601, '取消测试一'),
            _history(602, '取消测试二'),
          ],
        );
        final policy =
            FeedNetworkPolicy.forTesting(
                loadProperty: () async => '',
                saveProperty: (_) async {},
                monitorNetwork: false,
              )
              ..setDownloadOnlyWifi(false)
              ..debugSetKind(FeedNetworkKind.wifi);
        addTearDown(policy.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: ShelfScreen(
              repositoryForTest: repo,
              batchDownloadStatusLookupForTest: (_) async => const <int, int>{},
              networkPolicyForTest: policy,
              onPushToDownloadsForTest: (comics) async {
                pushedDownloads.add(comics);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.longPress(find.byKey(const ValueKey<int>(601)));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(shelfSelectionSelectAllButtonKey));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(shelfBatchDownloadButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(batchDownloadConfirmDialogKey), findsOneWidget);
        expect(find.text('来源：本地数据'), findsOneWidget);
        expect(find.text('将加入下载队列：2 部作品'), findsOneWidget);

        await tester.tap(find.byKey(batchDownloadCancelButtonKey));
        await tester.pumpAndSettle();

        expect(pushedDownloads, isEmpty);
        expect(find.byKey(shelfSelectionBottomBarKey), findsOneWidget);
        expect(find.text('已选 2 项'), findsOneWidget);
      },
    );

    testWidgets(
      'batch Download uses live status lookup to skip newly downloaded/pending items and shows Wi-Fi-only pause notice',
      (tester) async {
        final pushedDownloads = <List<ComicSimple>>[];
        final repo = _BatchFakeShelfRepository(
          histories: <ShelfHistoryRecord>[
            _history(701, '实时状态一'),
            _history(702, '实时状态二'),
            _history(703, '实时状态三'),
          ],
        );
        final policy =
            FeedNetworkPolicy.forTesting(
                loadProperty: () async => '',
                saveProperty: (_) async {},
                monitorNetwork: false,
              )
              ..setDownloadOnlyWifi(true)
              ..debugSetKind(FeedNetworkKind.mobile);
        addTearDown(policy.dispose);

        var liveStatuses = const <int, int>{
          702: downloadStatusSuccess,
          703: downloadStatusPending,
        };

        await tester.pumpWidget(
          MaterialApp(
            home: ShelfScreen(
              repositoryForTest: repo,
              batchDownloadStatusLookupForTest: (_) async => liveStatuses,
              networkPolicyForTest: policy,
              onPushToDownloadsForTest: (comics) async {
                pushedDownloads.add(comics);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.longPress(find.byKey(const ValueKey<int>(701)));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(shelfSelectionSelectAllButtonKey));
        await tester.pumpAndSettle();

        // First: all items appear eligible in memory, but live lookup skips 702 & 703
        // and Wi-Fi-only notice is shown because policy is on mobile.
        await tester.tap(find.byKey(shelfBatchDownloadButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(batchDownloadConfirmDialogKey), findsOneWidget);
        expect(find.text('将加入下载队列：1 部作品'), findsOneWidget);
        expect(find.text('已跳过：2 部（已下载或在下载队列中）'), findsOneWidget);
        expect(find.byKey(batchDownloadWifiNoticeKey), findsOneWidget);

        // Cancel and simulate all items becoming pending/downloaded before retry.
        await tester.tap(find.byKey(batchDownloadCancelButtonKey));
        await tester.pumpAndSettle();

        liveStatuses = const <int, int>{
          701: downloadStatusPending,
          702: downloadStatusSuccess,
          703: downloadStatusPending,
        };
        await tester.tap(find.byKey(shelfBatchDownloadButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(batchDownloadConfirmDialogKey), findsNothing);
        expect(find.text('所选作品均已下载或在下载队列中'), findsOneWidget);
        expect(find.byKey(shelfSelectionBottomBarKey), findsOneWidget);
        expect(pushedDownloads, isEmpty);

        // Now make 701 eligible again and confirm -> enqueues 701 and exits selection mode.
        liveStatuses = const <int, int>{
          702: downloadStatusSuccess,
          703: downloadStatusPending,
        };
        await tester.tap(find.byKey(shelfBatchDownloadButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(batchDownloadConfirmButtonKey));
        await tester.pumpAndSettle();

        expect(pushedDownloads.length, 1);
        expect(pushedDownloads.single.map((c) => c.id).toList(), <int>[701]);
        expect(find.byKey(shelfSelectionBottomBarKey), findsNothing);
      },
    );
  });
}
