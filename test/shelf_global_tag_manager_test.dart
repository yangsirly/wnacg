import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' show downloadStatusSuccess;
import 'package:wnacg/lab/shelf/shelf_models.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';

import 'support/shelf_fakes.dart';

class _CountingKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};
  int writeCount = 0;

  @override
  Future<String> read(String key) async => data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    writeCount += 1;
    data[key] = value;
  }
}

class _GlobalTagFakeRepository extends FakeShelfRepository {
  final List<ShelfDownloadRecord> downloads;
  final ShelfKvStore kv;
  final ShelfMarkerStore store;
  final Map<int, ShelfMarker>? _initialMarkers;
  bool _seeded = false;

  _GlobalTagFakeRepository({
    required this.downloads,
    required this.kv,
    required this.store,
    Map<int, ShelfMarker>? initialMarkers,
  }) : _initialMarkers = initialMarkers;

  Future<void> _ensureSeeded() async {
    if (_seeded) return;
    _seeded = true;
    final seed = _initialMarkers;
    if (seed != null && seed.isNotEmpty) {
      await seedShelfMarkers(kv, seed);
    }
  }

  @override
  Future<ShelfSnapshot> load({
    int historyLimit = defaultShelfHistoryLimit,
    bool forceReloadMarkers = false,
  }) async {
    await _ensureSeeded();
    final markers = (await store.inspectMarkers()).markers;
    return ShelfSnapshot(
      histories: const <ShelfHistoryRecord>[],
      downloads: downloads,
      markers: Map<int, ShelfMarker>.unmodifiable(markers),
      items: mergeShelfItems(
        histories: const <ShelfHistoryRecord>[],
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
    return store.setReadLaterDetailed(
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
    return store.undoLaterMutation(mutation);
  }

  @override
  Future<Map<int, ShelfMarker>> setTags(
    int comicId,
    Iterable<String> tags,
  ) async {
    await _ensureSeeded();
    return store.setTags(comicId, tags);
  }

  @override
  Future<Map<int, ShelfMarker>> removeMarker(int comicId) async {
    await _ensureSeeded();
    return store.removeMarker(comicId);
  }

  @override
  Future<Map<int, ShelfMarker>> clearAllReadLater() async {
    await _ensureSeeded();
    return store.clearAllReadLater();
  }

  @override
  Future<Map<int, ShelfMarker>> clearAllMarkers() async {
    await _ensureSeeded();
    return store.clearAllMarkers();
  }

  @override
  Future<ShelfBatchLaterMutationResult> setReadLaterBatch(
    Iterable<int> comicIds,
    bool readLater, {
    Map<int, String> titleSnapshots = const <int, String>{},
  }) async {
    await _ensureSeeded();
    return store.setReadLaterBatch(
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
    return store.undoBatchLaterMutation(mutation);
  }

  @override
  Future<Map<int, ShelfMarker>> updateTagsBatch(
    Iterable<int> comicIds, {
    Iterable<String> addTags = const <String>[],
    Iterable<String> removeTags = const <String>[],
  }) async {
    await _ensureSeeded();
    return store.updateTagsBatch(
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
    return store.removeMarkersBatch(comicIds);
  }

  @override
  Future<ShelfGlobalTagMutationResult> renameTagGlobally(
    String fromTag,
    String toTag,
  ) async {
    await _ensureSeeded();
    return store.renameTagGlobally(fromTag, toTag);
  }

  @override
  Future<ShelfGlobalTagMutationResult> mergeTags(
    String sourceTag,
    String targetTag,
  ) async {
    await _ensureSeeded();
    return store.mergeTags(sourceTag, targetTag);
  }

  @override
  Future<ShelfGlobalTagMutationResult> deleteTagGlobally(String tag) async {
    await _ensureSeeded();
    return store.deleteTagGlobally(tag);
  }
}

ShelfDownloadRecord _dl(int id, String title) => ShelfDownloadRecord(
  id: id,
  host: 'https://example.invalid',
  cover: '',
  title: title,
  status: downloadStatusSuccess,
  coverDownload: false,
  fetchedInfo: true,
  fetchPage: true,
  pageCount: 10,
  pageDown: 10,
  deleting: false,
  coverPath: '',
  tags: const <String>[],
  createdAt: 1734100000000,
  updatedAt: 1734100000000,
);

void main() {
  group('ShelfMarkerStore global tag mutations', () {
    late _CountingKvStore kv;
    late ShelfMarkerStore store;

    setUp(() {
      kv = _CountingKvStore();
      store = ShelfMarkerStore(kv: kv, nowMs: () => 1734160000000);
    });

    test(
      'renameTagGlobally updates all affected comics atomically with case-insensitive dedup',
      () async {
        await seedShelfMarkers(kv, <int, ShelfMarker>{
          1: const ShelfMarker(
            readLater: true,
            tags: <String>['OldTag', 'Keep'],
            updatedAt: 1,
          ),
          2: const ShelfMarker(
            readLater: false,
            tags: <String>['oldtag', 'NewTag'],
            updatedAt: 1,
          ),
          3: const ShelfMarker(
            readLater: false,
            tags: <String>['Unrelated'],
            updatedAt: 1,
          ),
        });
        kv.writeCount = 0;

        final result = await store.renameTagGlobally('OldTag', 'NewTag');
        expect(kv.writeCount, 1);
        expect(result.affectedCount, 2);
        expect(result.markers[1]?.readLater, isTrue);
        expect(result.markers[1]?.tags, <String>['NewTag', 'Keep']);
        expect(result.markers[2]?.tags, <String>['NewTag']);
        expect(result.markers[3]?.tags, <String>['Unrelated']);
      },
    );

    test(
      'mergeTags folds source into target across comics without duplicating',
      () async {
        await seedShelfMarkers(kv, <int, ShelfMarker>{
          1: const ShelfMarker(
            readLater: true,
            tags: <String>['短篇', '画风好'],
            updatedAt: 1,
          ),
          2: const ShelfMarker(
            readLater: false,
            tags: <String>['短篇', '精选'],
            updatedAt: 1,
          ),
        });
        kv.writeCount = 0;

        final result = await store.mergeTags('短篇', '精选');
        expect(kv.writeCount, 1);
        expect(result.affectedCount, 2);
        expect(result.markers[1]?.tags, <String>['精选', '画风好']);
        expect(result.markers[1]?.readLater, isTrue);
        expect(result.markers[2]?.tags, <String>['精选']);
      },
    );

    test(
      'deleteTagGlobally removes tag, drops empty markers, and preserves readLater',
      () async {
        await seedShelfMarkers(kv, <int, ShelfMarker>{
          1: const ShelfMarker(
            readLater: true,
            tags: <String>['临时'],
            updatedAt: 1,
          ),
          2: const ShelfMarker(
            readLater: false,
            tags: <String>['临时'],
            updatedAt: 1,
          ),
          3: const ShelfMarker(
            readLater: false,
            tags: <String>['临时', '保留'],
            updatedAt: 1,
          ),
        });
        kv.writeCount = 0;

        final result = await store.deleteTagGlobally('临时');
        expect(kv.writeCount, 1);
        expect(result.affectedCount, 3);
        expect(result.markers[1]?.readLater, isTrue);
        expect(result.markers[1]?.tags, isEmpty);
        expect(result.markers.containsKey(2), isFalse);
        expect(result.markers[3]?.tags, <String>['保留']);
      },
    );

    test(
      'global tag mutations refuse corrupt JSON and unsupported versions without writing',
      () async {
        kv.data[labShelfMarkersPropertyKey] = '{not valid json';
        await expectLater(
          store.renameTagGlobally('A', 'B'),
          throwsA(isA<ShelfMarkerStorageException>()),
        );
        expect(kv.writeCount, 0);
        expect(kv.data[labShelfMarkersPropertyKey], '{not valid json');

        final futureVersion = jsonEncode(<String, Object?>{
          'v': 99,
          'items': <String, Object?>{},
        });
        kv.data[labShelfMarkersPropertyKey] = futureVersion;
        await expectLater(
          store.deleteTagGlobally('A'),
          throwsA(isA<ShelfMarkerStorageException>()),
        );
        expect(kv.writeCount, 0);
        expect(kv.data[labShelfMarkersPropertyKey], futureVersion);
      },
    );
  });

  group('ShelfScreen global tag manager sheet', () {
    testWidgets(
      'opens sheet from 管理标签 button and supports rename, merge, and delete with confirmation',
      (tester) async {
        final kv = _CountingKvStore();
        final store = ShelfMarkerStore(kv: kv, nowMs: () => 1734160000000);
        final repo = _GlobalTagFakeRepository(
          downloads: <ShelfDownloadRecord>[
            _dl(1, '作品一'),
            _dl(2, '作品二'),
            _dl(3, '作品三'),
          ],
          kv: kv,
          store: store,
          initialMarkers: const <int, ShelfMarker>{
            1: ShelfMarker(
              readLater: true,
              tags: <String>['纯爱', '待看'],
              updatedAt: 1,
            ),
            2: ShelfMarker(
              readLater: false,
              tags: <String>['纯爱'],
              updatedAt: 1,
            ),
            3: ShelfMarker(
              readLater: false,
              tags: <String>['全彩'],
              updatedAt: 1,
            ),
          },
        );

        await tester.pumpWidget(
          MaterialApp(home: ShelfScreen(repositoryForTest: repo)),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(shelfManageTagsButtonKey), findsOneWidget);
        await tester.tap(find.byKey(shelfManageTagsButtonKey));
        await tester.pumpAndSettle();

        expect(find.byKey(shelfManageTagsSheetKey), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(shelfManageTagsSheetKey),
            matching: find.text('管理标签'),
          ),
          findsOneWidget,
        );

        // 1. Rename '纯爱' -> '精选纯爱'
        await tester.tap(find.byKey(shelfManageTagRenameKey('纯爱')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, '精选纯爱');
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();

        final afterRename = (await store.inspectMarkers()).markers;
        expect(afterRename[1]?.tags, contains('精选纯爱'));
        expect(afterRename[2]?.tags, equals(<String>['精选纯爱']));

        // 2. Merge '待看' -> '精选纯爱'
        await tester.tap(find.byKey(shelfManageTagMergeKey('待看')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('#精选纯爱'),
          ),
        );
        await tester.pumpAndSettle();

        final afterMerge = (await store.inspectMarkers()).markers;
        expect(afterMerge[1]?.tags, equals(<String>['精选纯爱']));
        expect(afterMerge[1]?.readLater, isTrue);

        // 3. Delete '全彩' with confirmation showing affected count
        await tester.tap(find.byKey(shelfManageTagDeleteKey('全彩')));
        await tester.pumpAndSettle();
        expect(find.textContaining('确定从全部 1 部作品中删除标签「#全彩」吗？'), findsOneWidget);
        await tester.tap(find.byKey(shelfManageTagConfirmDeleteKey));
        await tester.pumpAndSettle();

        final afterDelete = (await store.inspectMarkers()).markers;
        expect(afterDelete.containsKey(3), isFalse);
      },
    );
  });
}
