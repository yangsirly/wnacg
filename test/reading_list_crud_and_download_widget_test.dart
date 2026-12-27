import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' show downloadStatusSuccess;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/share/reading_list_codec.dart';
import 'package:wnacg/lab/share/reading_list_store.dart';
import 'package:wnacg/lab/share/reading_lists_screen.dart';
import 'package:wnacg/screens/components/batch_download_helper.dart';

class _FakeKv {
  final Map<String, String> values = <String, String>{};

  ReadingListStore store() => ReadingListStore(
    read: (key) async => values[key],
    write: (key, value) async {
      values[key] = value;
    },
  );
}

FeedNetworkPolicy _wifiPolicy() {
  final policy = FeedNetworkPolicy.forTesting(
    loadProperty: () async => '',
    saveProperty: (_) async {},
    monitorNetwork: false,
  );
  policy.setDownloadOnlyWifi(false);
  policy.debugSetKind(FeedNetworkKind.wifi);
  return policy;
}

void main() {
  testWidgets(
    'supports manual create, inline rename, search without mutating order, and reorder mode toggle',
    (tester) async {
      final kv = _FakeKv();
      final store = kv.store();
      final listA = await store.save(const <SharedWork>[
        SharedWork(id: 101, title: '星空旅人'),
      ], name: '科幻精选');
      final listB = await store.save(const <SharedWork>[
        SharedWork(id: 202, title: '夏日回忆'),
      ], name: '日常合集');

      await tester.pumpWidget(
        MaterialApp(
          home: ReadingListsScreen(
            storeForTest: store,
            clipboardWriterForTest: (_) async {},
            clipboardReaderForTest: () async => null,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Create empty list via + 新建清单
      expect(find.byKey(readingListCreateButtonKey), findsOneWidget);
      await tester.tap(find.byKey(readingListCreateButtonKey));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '新建空清单');
      await tester.tap(find.text('创建'));
      await tester.pumpAndSettle();

      final afterCreate = await store.load();
      expect(afterCreate, hasLength(3));
      expect(afterCreate.last.name, '新建空清单');
      expect(afterCreate.last.works, isEmpty);

      // 2. Inline rename on listA card
      await tester.tap(find.byKey(readingListRenameSavedKey(listA.id)));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '科幻经典');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      final afterRename = await store.load();
      expect(afterRename.firstWhere((l) => l.id == listA.id).name, '科幻经典');

      // 3. Search by work title filters visible cards without mutating persisted order
      final orderBeforeSearch = (await store.load()).map((l) => l.id).toList();
      await tester.enterText(find.byKey(readingListSearchFieldKey), '星空');
      await tester.pumpAndSettle();
      expect(find.byKey(readingListSavedCardKey(listA.id)), findsOneWidget);
      expect(find.byKey(readingListSavedCardKey(listB.id)), findsNothing);

      await tester.enterText(find.byKey(readingListSearchFieldKey), '');
      await tester.pumpAndSettle();
      expect(find.byKey(readingListSavedCardKey(listB.id)), findsOneWidget);
      expect(
        (await store.load()).map((l) => l.id).toList(),
        equals(orderBeforeSearch),
      );

      // 4. Toggle reorder mode shows drag handles
      await tester.tap(find.byKey(readingListReorderToggleKey));
      await tester.pumpAndSettle();
      expect(find.byKey(readingListDragHandleKey(listA.id)), findsOneWidget);
      expect(find.byKey(readingListDragHandleKey(listB.id)), findsOneWidget);
    },
  );

  testWidgets(
    'detail page supports rename, add work, in-list search, reorder toggle, and batch download with host filter',
    (tester) async {
      host_config.host = 'https://www.wnacg.buzz';
      final kv = _FakeKv();
      final store = kv.store();
      final seeded = await store.save(const <SharedWork>[
        SharedWork(id: 301, title: '同站作品A'),
        SharedWork(
          id: 302,
          title: '异站作品B',
          sourceHost: 'https://other-host.example.invalid',
        ),
      ], name: '混合清单');

      final pushed = <List<ComicSimple>>[];
      final policy = _wifiPolicy();

      await tester.pumpWidget(
        MaterialApp(
          home: ReadingListsScreen(
            storeForTest: store,
            clipboardWriterForTest: (_) async {},
            clipboardReaderForTest: () async => null,
            batchDownloadStatusLookupForTest: (_) async => const <int, int>{},
            batchDownloadPusherForTest: (list) async => pushed.add(list),
            networkPolicyForTest: policy,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open detail page
      await tester.tap(find.byKey(readingListViewSavedKey(seeded.id)));
      await tester.pumpAndSettle();

      // Rename from detail page
      await tester.tap(find.byKey(readingListDetailRenameKey));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '重命名详情清单');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('重命名详情清单'), findsOneWidget);

      // Add work from detail page
      await tester.tap(find.byKey(readingListDetailAddWorkKey));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(fields.evaluate().length - 2), '303');
      await tester.enterText(fields.last, '手动新增作品');
      await tester.tap(find.text('添加'));
      await tester.pumpAndSettle();
      expect(find.byKey(readingListWorkKey(303)), findsOneWidget);

      // In-list search
      await tester.tap(find.byKey(readingListDetailSearchToggleKey));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(readingListDetailSearchFieldKey),
        '手动新增',
      );
      await tester.pumpAndSettle();
      expect(find.byKey(readingListWorkKey(303)), findsOneWidget);
      expect(find.byKey(readingListWorkKey(301)), findsNothing);

      // Clear search and test batch download (should skip incompatible host 302)
      await tester.enterText(find.byKey(readingListDetailSearchFieldKey), '');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(readingListDetailBatchDownloadKey));
      await tester.pumpAndSettle();
      expect(find.byKey(batchDownloadConfirmDialogKey), findsOneWidget);
      expect(find.text('将加入下载队列：2 部作品'), findsOneWidget);

      await tester.tap(find.byKey(batchDownloadConfirmButtonKey));
      await tester.pumpAndSettle();

      expect(pushed, hasLength(1));
      expect(pushed.single.map((c) => c.id).toList(), <int>[301, 303]);
      expect(pushed.single.every((c) => c.favouriteId == 0), isTrue);
    },
  );

  testWidgets(
    'saved card batch download triggers shared helper and skips already downloaded works',
    (tester) async {
      final kv = _FakeKv();
      final store = kv.store();
      final seeded = await store.save(const <SharedWork>[
        SharedWork(id: 401, title: '卡片作品1'),
        SharedWork(id: 402, title: '卡片作品2'),
      ], name: '卡片下载清单');

      final pushed = <List<ComicSimple>>[];
      final policy = _wifiPolicy();

      await tester.pumpWidget(
        MaterialApp(
          home: ReadingListsScreen(
            storeForTest: store,
            clipboardWriterForTest: (_) async {},
            clipboardReaderForTest: () async => encodeReadingList(
              const <SharedWork>[SharedWork(id: 501, title: '预览作品1')],
            ),
            batchDownloadStatusLookupForTest: (_) async => const <int, int>{
              401: downloadStatusSuccess,
            },
            batchDownloadPusherForTest: (list) async => pushed.add(list),
            networkPolicyForTest: policy,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Saved card batch download (401 already downloaded, only 402 queued)
      await tester.tap(find.byKey(readingListSavedBatchDownloadKey(seeded.id)));
      await tester.pumpAndSettle();
      expect(find.byKey(batchDownloadConfirmDialogKey), findsOneWidget);
      expect(find.text('将加入下载队列：1 部作品'), findsOneWidget);
      expect(find.text('已跳过：1 部（已下载或在下载队列中）'), findsOneWidget);
      await tester.tap(find.byKey(batchDownloadConfirmButtonKey));
      await tester.pumpAndSettle();

      expect(pushed, hasLength(1));
      expect(pushed.single.map((c) => c.id).toList(), <int>[402]);
    },
  );
}
