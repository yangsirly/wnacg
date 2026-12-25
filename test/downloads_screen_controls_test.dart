import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/screens/components/download_info_card.dart';
import 'package:wnacg/screens/downloads_screen.dart';
import 'package:wnacg/screens/exporting_screen.dart';

ComicDownloadDto _dto({
  required int id,
  required String title,
  String host = 'https://offline.invalid',
  int status = downloads_backend.downloadStatusPending,
  int pageCount = 10,
  int pageDown = 4,
  bool deleting = false,
  bool fetchedInfo = true,
  bool fetchPage = true,
  String lastErrorCode = '',
  String lastErrorMessage = '',
  String lastErrorHost = '',
  int queueOrder = 0,
  int createdAt = 0,
}) {
  return ComicDownloadDto(
    host: host,
    id: id,
    cover: '',
    title: title,
    status: status,
    coverDownload: false,
    fetchedInfo: fetchedInfo,
    fetchPage: fetchPage,
    pageCount: pageCount,
    pageDown: pageDown,
    deleting: deleting,
    coverPath: '',
    lastErrorCode: lastErrorCode,
    lastErrorMessage: lastErrorMessage,
    lastErrorHost: lastErrorHost,
    queueOrder: queueOrder,
    createdAt: createdAt,
  );
}

Future<void> _settle(WidgetTester tester, {int rounds = 3}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('wnacg_dl_controls_');
    await initStorage(root: tempDir.path);
    await initDownloadThreadCount();
  });

  tearDown(() async {
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
    await closeStorage();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  testWidgets(
    'DownloadInfoCard renders paused label, muted progress bar, and preserves selected styling',
    (tester) async {
      final pausedComic = _dto(
        id: 10,
        title: 'Paused Comic',
        status: downloads_backend.downloadStatusPaused,
        pageCount: 10,
        pageDown: 5,
      );

      final theme = ThemeData.light(useMaterial3: true);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(body: DownloadInfoCard(pausedComic, selected: true)),
        ),
      );
      await tester.pump();

      expect(find.text('已暂停'), findsOneWidget);
      expect(find.text('5 / 10'), findsOneWidget);

      final progress = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(progress.value, closeTo(0.5, 0.001));
      expect(progress.color, theme.colorScheme.outline);

      final container = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(DownloadInfoCard),
              matching: find.byType(Container),
            )
            .first,
      );
      final decoration = container.decoration! as BoxDecoration;
      expect(
        decoration.color,
        theme.colorScheme.primaryContainer.withAlpha(72),
      );
    },
  );

  testWidgets(
    'global pause-all / resume-all header toggle and per-item pause/resume card menu actions work',
    (tester) async {
      final pausedIds = <int>[];
      final resumedIds = <int>[];
      var pauseAllCalls = 0;
      var resumeAllCalls = 0;

      var items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: 'Active One',
          status: downloads_backend.downloadStatusPending,
        ),
        _dto(
          id: 2,
          title: 'Paused Two',
          status: downloads_backend.downloadStatusPaused,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: DownloadsScreen(
            loadDownloadsForTest: () async =>
                ComicDownloadsRes(downloads: List<ComicDownloadDto>.of(items)),
            pauseDownloadForTest: (id) async {
              pausedIds.add(id);
              items = items
                  .map(
                    (e) => e.id == id
                        ? _dto(
                            id: e.id,
                            title: e.title,
                            status: downloads_backend.downloadStatusPaused,
                          )
                        : e,
                  )
                  .toList();
            },
            resumeDownloadForTest: (id) async {
              resumedIds.add(id);
              items = items
                  .map(
                    (e) => e.id == id
                        ? _dto(
                            id: e.id,
                            title: e.title,
                            status: downloads_backend.downloadStatusPending,
                          )
                        : e,
                  )
                  .toList();
            },
            pauseAllDownloadsForTest: () async {
              pauseAllCalls++;
              items = items
                  .map(
                    (e) => e.status == downloads_backend.downloadStatusPending
                        ? _dto(
                            id: e.id,
                            title: e.title,
                            status: downloads_backend.downloadStatusPaused,
                          )
                        : e,
                  )
                  .toList();
            },
            resumePausedDownloadsForTest: () async {
              resumeAllCalls++;
              items = items
                  .map(
                    (e) => e.status == downloads_backend.downloadStatusPaused
                        ? _dto(
                            id: e.id,
                            title: e.title,
                            status: downloads_backend.downloadStatusPending,
                          )
                        : e,
                  )
                  .toList();
            },
          ),
        ),
      );
      await _settle(tester);

      // Per-item pause via card menu on active item 1.
      await tester.tap(find.byKey(const Key('DOWNLOAD_MORE_MENU_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('暂停下载'));
      await _settle(tester);
      expect(pausedIds, equals(<int>[1]));

      // Now all items are paused -> header button should offer resume-all.
      expect(find.byTooltip('全部继续'), findsOneWidget);
      await tester.tap(find.byKey(downloadsGlobalPauseResumeButtonKey));
      await _settle(tester);
      expect(resumeAllCalls, 1);

      // Now all items are active -> header button should offer pause-all.
      expect(find.byTooltip('全部暂停'), findsOneWidget);
      await tester.tap(find.byKey(downloadsGlobalPauseResumeButtonKey));
      await _settle(tester);
      expect(pauseAllCalls, 1);

      // Per-item resume via card menu on paused item 2.
      await tester.tap(find.byKey(const Key('DOWNLOAD_MORE_MENU_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续下载'));
      await _settle(tester);
      expect(resumedIds, equals(<int>[2]));

      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'status filter chips and local title search combine accurately, show live counts, and show empty-filter state',
    (tester) async {
      final busyNotifier = ValueNotifier<bool>(false);
      addTearDown(busyNotifier.dispose);

      var loadCalls = 0;
      var items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: 'Alpha Active',
          status: downloads_backend.downloadStatusPending,
        ),
        _dto(
          id: 2,
          title: 'Beta Paused',
          status: downloads_backend.downloadStatusPaused,
        ),
        _dto(
          id: 3,
          title: 'Alpha Completed',
          status: downloads_backend.downloadStatusSuccess,
          pageDown: 10,
        ),
        _dto(
          id: 4,
          title: 'Gamma Failed',
          status: downloads_backend.downloadStatusFailed,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: DownloadsScreen(
            downloadBusyForTest: busyNotifier,
            progressThrottleForTest: const Duration(milliseconds: 100),
            loadDownloadsForTest: () async {
              loadCalls++;
              return ComicDownloadsRes(
                downloads: List<ComicDownloadDto>.of(items),
              );
            },
          ),
        ),
      );
      await _settle(tester);
      expect(loadCalls, 1);

      // Check initial live chip counts.
      expect(find.text('全部 (4)'), findsOneWidget);
      expect(find.text('下载中 (1)'), findsOneWidget);
      expect(find.text('已暂停 (1)'), findsOneWidget);
      expect(find.text('已完成 (1)'), findsOneWidget);
      expect(find.text('失败 (1)'), findsOneWidget);

      // Search locally by title substring -> instant, zero extra loads.
      await tester.enterText(find.byKey(downloadsSearchFieldKey), 'alpha');
      await tester.pump();
      expect(loadCalls, 1);
      expect(find.text('Alpha Active'), findsOneWidget);
      expect(find.text('Alpha Completed'), findsOneWidget);
      expect(find.text('Beta Paused'), findsNothing);
      expect(find.text('Gamma Failed'), findsNothing);

      // Combine with Completed filter chip.
      await tester.tap(find.byKey(downloadsFilterCompletedChipKey));
      await tester.pump();
      expect(find.text('Alpha Completed'), findsOneWidget);
      expect(find.text('Alpha Active'), findsNothing);

      // Switch to Paused filter chip with 'alpha' query -> no matches -> empty-filter state.
      await tester.tap(find.byKey(downloadsFilterPausedChipKey));
      await tester.pump();
      expect(find.byKey(downloadsFilteredEmptyStateKey), findsOneWidget);
      expect(find.text('没有符合条件的下载'), findsOneWidget);

      // Clear filters button restores all items.
      await tester.tap(find.byKey(downloadsClearFiltersButtonKey));
      await _settle(tester);
      expect(find.text('Alpha Active'), findsOneWidget);
      expect(find.text('Beta Paused'), findsOneWidget);
      expect(find.text('Alpha Completed'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Gamma Failed'),
        120,
        scrollable: find.descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        ),
      );
      expect(find.text('Gamma Failed'), findsOneWidget);

      // Background update transitions Alpha Active -> Completed; chip counts update live.
      items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: 'Alpha Active',
          status: downloads_backend.downloadStatusSuccess,
          pageDown: 10,
        ),
        items[1],
        items[2],
        items[3],
      ];
      busyNotifier.value = true;
      await tester.pump(const Duration(milliseconds: 150));
      await _settle(tester);
      expect(find.text('下载中 (0)'), findsOneWidget);
      expect(find.text('已完成 (2)'), findsOneWidget);

      busyNotifier.value = false;
      await _settle(tester);
    },
  );

  testWidgets(
    'long-press enters multi-select mode, select-all scopes to visible items, and bulk pause/resume/retry/delete work',
    (tester) async {
      final pausedIds = <int>[];
      final resumedIds = <int>[];
      final retriedIds = <int>[];
      final bulkDeletedBatches = <List<int>>[];

      var items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: 'Item Active',
          status: downloads_backend.downloadStatusPending,
        ),
        _dto(
          id: 2,
          title: 'Item Paused',
          status: downloads_backend.downloadStatusPaused,
        ),
        _dto(
          id: 3,
          title: 'Item Failed',
          status: downloads_backend.downloadStatusFailed,
        ),
        _dto(
          id: 4,
          title: 'Other Completed',
          status: downloads_backend.downloadStatusSuccess,
          pageDown: 10,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: DownloadsScreen(
            loadDownloadsForTest: () async =>
                ComicDownloadsRes(downloads: List<ComicDownloadDto>.of(items)),
            pauseDownloadForTest: (id) async {
              pausedIds.add(id);
            },
            resumeDownloadForTest: (id) async {
              resumedIds.add(id);
            },
            retryFailedItemForTest: (item) async {
              retriedIds.add(item.id);
            },
            deleteDownloadsForTest: (ids) async {
              bulkDeletedBatches.add(List<int>.of(ids));
              items = items.where((e) => !ids.contains(e.id)).toList();
            },
          ),
        ),
      );
      await _settle(tester);

      // Filter by search "Item" so only IDs 1, 2, 3 are visible.
      await tester.enterText(find.byKey(downloadsSearchFieldKey), 'Item');
      await tester.pump();
      expect(find.text('Other Completed'), findsNothing);

      // Long-press Item Active -> enters multi-select mode with 1 selected.
      await tester.longPress(find.text('Item Active'));
      await tester.pumpAndSettle();
      expect(find.byKey(downloadsBulkActionBarKey), findsOneWidget);
      expect(find.text('已选 1 项'), findsOneWidget);

      // Tap 全选 -> selects only the 3 visible items (1, 2, 3), NOT hidden item 4.
      await tester.tap(find.byKey(downloadsSelectAllVisibleButtonKey));
      await tester.pump();
      expect(find.text('已选 3 项'), findsOneWidget);

      // Bulk pause pauses only pending item 1.
      await tester.tap(find.byKey(downloadsBulkPauseButtonKey));
      await _settle(tester);
      expect(pausedIds, equals(<int>[1]));
      expect(find.byKey(downloadsBulkActionBarKey), findsNothing);

      // Re-enter multi-select, select visible (1, 2, 3), bulk resume -> resumes paused item 2.
      await tester.longPress(find.text('Item Paused'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(downloadsSelectAllVisibleButtonKey));
      await tester.pump();
      await tester.tap(find.byKey(downloadsBulkResumeButtonKey));
      await _settle(tester);
      expect(resumedIds, equals(<int>[2]));

      // Re-enter multi-select, select visible (1, 2, 3), bulk retry -> retries failed item 3.
      await tester.longPress(find.text('Item Failed'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(downloadsSelectAllVisibleButtonKey));
      await tester.pump();
      await tester.tap(find.byKey(downloadsBulkRetryButtonKey));
      await _settle(tester);
      expect(retriedIds, equals(<int>[3]));

      // Re-enter multi-select, select visible (1, 2, 3), bulk delete -> single confirmation dialog.
      await tester.longPress(find.text('Item Active'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(downloadsSelectAllVisibleButtonKey));
      await tester.pump();
      await tester.tap(find.byKey(downloadsBulkDeleteButtonKey));
      await tester.pumpAndSettle();
      expect(find.text('确认删除下载'), findsOneWidget);
      expect(find.textContaining('选中的 3 项'), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('删除'),
        ),
      );
      await _settle(tester);
      expect(bulkDeletedBatches.length, 1);
      expect(bulkDeletedBatches.single.toSet(), equals(<int>{1, 2, 3}));

      // Clear search -> only item 4 remains.
      await tester.tap(find.byKey(downloadsClearFiltersButtonKey));
      await tester.pump();
      expect(find.text('Other Completed'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'failed banner shows diagnostics and inline switch mirror, Wi-Fi banner triggers mobile override, and bulk export filters incomplete items',
    (tester) async {
      final waitingForWifi = ValueNotifier<bool>(true);
      addTearDown(waitingForWifi.dispose);
      var switchMirrorCalls = 0;
      var allowMobileCalls = 0;

      final items = <ComicDownloadDto>[
        _dto(
          id: 11,
          title: 'Failed Mirror Item',
          status: downloads_backend.downloadStatusFailed,
          lastErrorCode: 'network',
          lastErrorMessage: '网络连接失败，请检查网络或切换分流',
          lastErrorHost: 'https://old-mirror.invalid',
        ),
        _dto(
          id: 12,
          title: 'Ready Export Item',
          status: downloads_backend.downloadStatusSuccess,
          pageDown: 10,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: DownloadsScreen(
            downloadWaitingForWifiForTest: waitingForWifi,
            allowMobileDownloadsOnceForTest: () {
              allowMobileCalls++;
              waitingForWifi.value = false;
            },
            chooseHostForTest: (context) async {
              switchMirrorCalls++;
              return true;
            },
            loadDownloadsForTest: () async =>
                ComicDownloadsRes(downloads: items),
          ),
        ),
      );
      await _settle(tester);

      // Wi-Fi waiting banner is shown and one-tap button invokes override.
      expect(find.byKey(downloadsWifiWaitingBannerKey), findsOneWidget);
      expect(find.byKey(downloadsAllowMobileOnceButtonKey), findsOneWidget);
      await tester.tap(find.byKey(downloadsAllowMobileOnceButtonKey));
      await tester.pump();
      expect(allowMobileCalls, 1);
      expect(find.byKey(downloadsWifiWaitingBannerKey), findsNothing);

      // Failed banner shows diagnostic reason, failing host, and inline switch mirror.
      expect(find.textContaining('网络连接失败，请检查网络或切换分流'), findsWidgets);
      expect(find.textContaining('old-mirror.invalid'), findsWidgets);
      expect(find.byKey(downloadsSwitchMirrorButtonKey), findsOneWidget);
      await tester.tap(find.byKey(downloadsSwitchMirrorButtonKey));
      await tester.pump();
      expect(switchMirrorCalls, 1);

      // Multi-select both failed + completed -> bulk export filters out failed item and opens ExportingScreen([12]).
      await tester.longPress(find.text('Failed Mirror Item'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(downloadsSelectAllVisibleButtonKey));
      await tester.pump();
      expect(find.byKey(downloadsBulkExportButtonKey), findsOneWidget);

      await tester.tap(find.byKey(downloadsBulkExportButtonKey));
      await tester.pumpAndSettle();
      expect(find.byType(ExportingScreen), findsOneWidget);
      expect(find.text('您一共选择了 1 部漫画'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'multi-select bulk pause, resume, and retry invoke batched calls (grouped by host for retry)',
    (tester) async {
      final bulkPauseBatches = <List<int>>[];
      final bulkResumeBatches = <List<int>>[];
      final retryPushCalls = <({String host, List<int> ids})>[];

      final items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: 'Active 1',
          status: downloads_backend.downloadStatusPending,
        ),
        _dto(
          id: 2,
          title: 'Active 2',
          status: downloads_backend.downloadStatusPending,
        ),
        _dto(
          id: 3,
          title: 'Paused 3',
          status: downloads_backend.downloadStatusPaused,
        ),
        _dto(
          id: 4,
          title: 'Paused 4',
          status: downloads_backend.downloadStatusPaused,
        ),
        _dto(
          id: 5,
          title: 'Failed A1',
          host: 'https://mirror-a.test',
          status: downloads_backend.downloadStatusFailed,
        ),
        _dto(
          id: 6,
          title: 'Failed B1',
          host: 'https://mirror-b.test',
          status: downloads_backend.downloadStatusFailed,
        ),
        _dto(
          id: 7,
          title: 'Failed A2',
          host: 'https://mirror-a.test',
          status: downloads_backend.downloadStatusFailed,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: DownloadsScreen(
            loadDownloadsForTest: () async =>
                ComicDownloadsRes(downloads: items),
            pauseDownloadsForTest: (ids) async {
              bulkPauseBatches.add(List<int>.of(ids));
            },
            resumeDownloadsForTest: (ids) async {
              bulkResumeBatches.add(List<int>.of(ids));
            },
            pushToDownloadsForTest: (host, comics) async {
              retryPushCalls.add((
                host: host,
                ids: comics.map((c) => c.id).toList(),
              ));
            },
          ),
        ),
      );
      await _settle(tester);

      // Select all items -> bulk pause invokes ONE bulk call with [1, 2].
      await tester.longPress(find.text('Active 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(downloadsSelectAllVisibleButtonKey));
      await tester.pump();
      await tester.tap(find.byKey(downloadsBulkPauseButtonKey));
      await _settle(tester);
      expect(
        bulkPauseBatches,
        equals(<List<int>>[
          <int>[1, 2],
        ]),
      );

      // Re-select all -> bulk resume invokes ONE bulk call with [3, 4].
      await tester.longPress(find.text('Active 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(downloadsSelectAllVisibleButtonKey));
      await tester.pump();
      await tester.tap(find.byKey(downloadsBulkResumeButtonKey));
      await _settle(tester);
      expect(
        bulkResumeBatches,
        equals(<List<int>>[
          <int>[3, 4],
        ]),
      );

      // Re-select all -> bulk retry groups by host preserving item order.
      await tester.longPress(find.text('Active 1'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(downloadsSelectAllVisibleButtonKey));
      await tester.pump();
      await tester.tap(find.byKey(downloadsBulkRetryButtonKey));
      await _settle(tester);
      expect(retryPushCalls.length, 2);
      expect(retryPushCalls[0].host, 'https://mirror-a.test');
      expect(retryPushCalls[0].ids, equals(<int>[5, 7]));
      expect(retryPushCalls[1].host, 'https://mirror-b.test');
      expect(retryPushCalls[1].ids, equals(<int>[6]));

      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'Active Queue view supports drag handles, move-to-top/bottom, long-press multi-select, and persisted sort control',
    (tester) async {
      final reorderedCalls = <List<int>>[];
      final movedTopIds = <int>[];
      final movedBottomIds = <int>[];

      final items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: 'Charlie Active',
          status: downloads_backend.downloadStatusPending,
          queueOrder: 1,
          createdAt: 100,
        ),
        _dto(
          id: 2,
          title: 'Alpha Paused',
          status: downloads_backend.downloadStatusPaused,
          queueOrder: 2,
          createdAt: 300,
        ),
        _dto(
          id: 3,
          title: 'Bravo Active',
          status: downloads_backend.downloadStatusPending,
          queueOrder: 3,
          createdAt: 200,
        ),
        _dto(
          id: 4,
          title: 'Delta Completed',
          status: downloads_backend.downloadStatusSuccess,
          queueOrder: 4,
          createdAt: 400,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: DownloadsScreen(
            loadDownloadsForTest: () async =>
                ComicDownloadsRes(downloads: items),
            loadDownloadSizesForTest: (_) async => const <int, int>{
              1: 500,
              2: 3000,
              3: 1000,
              4: 2000,
            },
            reorderDownloadQueueForTest: (orderedIds) async {
              reorderedCalls.add(List<int>.of(orderedIds));
            },
            moveDownloadToTopForTest: (id) async {
              movedTopIds.add(id);
            },
            moveDownloadToBottomForTest: (id) async {
              movedBottomIds.add(id);
            },
          ),
        ),
      );
      await _settle(tester);

      // In All view, drag handles are hidden.
      expect(find.byKey(const Key('DOWNLOAD_DRAG_HANDLE_1')), findsNothing);

      // Sort by Size in All view -> persists in properties and reorders cards.
      await tester.tap(find.byKey(downloadsSortButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按大小'));
      await _settle(tester);
      expect(await readProperty(downloadsSortOrderPropertyKey), 'size');
      final cardsBySize = tester
          .widgetList<DownloadInfoCard>(find.byType(DownloadInfoCard))
          .map((c) => c.comic.id)
          .toList();
      expect(cardsBySize, equals(<int>[2, 4, 3, 1]));

      // Sort by Title -> Alpha, Bravo, Charlie, Delta.
      await tester.tap(find.byKey(downloadsSortButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按标题'));
      await _settle(tester);
      expect(await readProperty(downloadsSortOrderPropertyKey), 'title');
      final cardsByTitle = tester
          .widgetList<DownloadInfoCard>(find.byType(DownloadInfoCard))
          .map((c) => c.comic.id)
          .toList();
      expect(cardsByTitle, equals(<int>[2, 3, 1, 4]));

      // Switch to Active Queue view -> only pending/paused shown, ordered by queueOrder, with drag handles.
      await tester.tap(find.byKey(downloadsViewModeQueueKey));
      await _settle(tester);
      expect(find.text('Delta Completed'), findsNothing);
      expect(find.byKey(const Key('DOWNLOAD_DRAG_HANDLE_1')), findsOneWidget);
      expect(find.byKey(const Key('DOWNLOAD_DRAG_HANDLE_2')), findsOneWidget);
      expect(find.byKey(const Key('DOWNLOAD_DRAG_HANDLE_3')), findsOneWidget);

      // Trigger ReorderableListView onReorder (move item at index 2 to index 0).
      final reorderable = tester.widget<ReorderableListView>(
        find.byType(ReorderableListView),
      );
      final void Function(int, int)? onReorder = reorderable.onReorder;
      expect(onReorder, isNotNull);
      onReorder!(2, 0);
      await _settle(tester);
      expect(
        reorderedCalls,
        equals(<List<int>>[
          <int>[3, 1, 2],
        ]),
      );

      // Overflow menu exposes 移至队首 and 移至队尾.
      await tester.tap(find.byKey(const Key('DOWNLOAD_MORE_MENU_2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移至队首'));
      await _settle(tester);
      expect(movedTopIds, equals(<int>[2]));

      await tester.tap(find.byKey(const Key('DOWNLOAD_MORE_MENU_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('移至队尾'));
      await _settle(tester);
      expect(movedBottomIds, equals(<int>[1]));

      // Searching disables drag handles.
      await tester.enterText(find.byKey(downloadsSearchFieldKey), 'Alpha');
      await _settle(tester);
      expect(find.byKey(const Key('DOWNLOAD_DRAG_HANDLE_2')), findsNothing);
      await tester.tap(find.byKey(downloadsSearchClearButtonKey));
      await _settle(tester);
      expect(find.byKey(const Key('DOWNLOAD_DRAG_HANDLE_2')), findsOneWidget);

      // Long-pressing card body enters multi-select mode and hides drag handles.
      await tester.longPress(find.text('Charlie Active'));
      await tester.pumpAndSettle();
      expect(find.byKey(downloadsBulkActionBarKey), findsOneWidget);
      expect(find.byKey(const Key('DOWNLOAD_DRAG_HANDLE_1')), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    },
  );
}
