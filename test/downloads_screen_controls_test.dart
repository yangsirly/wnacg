import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_styled_toast/flutter_styled_toast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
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
      final verticalScrollable = find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );
      await tester.tap(find.byKey(downloadsClearFiltersButtonKey));
      await _settle(tester);
      expect(find.text('Alpha Active'), findsOneWidget);
      expect(find.text('Beta Paused'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Alpha Completed'),
        120,
        scrollable: verticalScrollable,
      );
      expect(find.text('Alpha Completed'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Gamma Failed'),
        120,
        scrollable: verticalScrollable,
      );
      expect(find.text('Gamma Failed'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(downloadsFilterActiveChipKey),
        -120,
        scrollable: verticalScrollable,
      );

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
      final verticalScrollable = find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );
      await tester.scrollUntilVisible(
        find.text('Item Failed'),
        120,
        scrollable: verticalScrollable,
      );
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
          .widgetList<DownloadInfoCard>(
            find.byType(DownloadInfoCard, skipOffstage: false),
          )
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
          .widgetList<DownloadInfoCard>(
            find.byType(DownloadInfoCard, skipOffstage: false),
          )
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

      // Trigger SliverReorderableList onReorder (move item at index 2 to index 0).
      final reorderable = tester.widget<SliverReorderableList>(
        find.byType(SliverReorderableList),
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

  testWidgets(
    'all-downloads sort persists across activeQueue toggle, queue shows non-interactive badge, and empty queue switches to all',
    (tester) async {
      final items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: 'Small Active',
          status: downloads_backend.downloadStatusPending,
          queueOrder: 1,
          createdAt: 100,
        ),
        _dto(
          id: 2,
          title: 'Big Completed',
          status: downloads_backend.downloadStatusSuccess,
          pageDown: 10,
          queueOrder: 2,
          createdAt: 200,
        ),
      ];

      await tester.pumpWidget(
        StyledToast(
          child: MaterialApp(
            home: DownloadsScreen(
              loadDownloadsForTest: () async =>
                  ComicDownloadsRes(downloads: List.of(items)),
              loadDownloadSizesForTest: (_) async => const <int, int>{
                1: 10 * 1024 * 1024,
                2: 80 * 1024 * 1024,
              },
              downloadBusyForTest: ValueNotifier<bool>(false),
              downloadWaitingForWifiForTest: ValueNotifier<bool>(false),
            ),
          ),
        ),
      );
      await _settle(tester);

      // Select 按大小 in All view.
      await tester.tap(find.byKey(downloadsSortButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按大小'));
      await _settle(tester);
      expect(await readProperty(downloadsSortOrderPropertyKey), 'size');
      expect(
        tester
            .widgetList<DownloadInfoCard>(
              find.byType(DownloadInfoCard, skipOffstage: false),
            )
            .map((c) => c.comic.id)
            .toList(),
        equals(<int>[2, 1]),
      );

      // Switch to Active Queue -> sort trigger replaced with non-interactive 队列顺序 badge; persisted sort unchanged.
      await tester.tap(find.byKey(downloadsViewModeQueueKey));
      await _settle(tester);
      expect(find.byKey(downloadsSortButtonKey), findsNothing);
      expect(find.byKey(downloadsQueueOrderBadgeKey), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(downloadsQueueOrderBadgeKey),
          matching: find.text('队列顺序'),
        ),
        findsOneWidget,
      );
      expect(await readProperty(downloadsSortOrderPropertyKey), 'size');

      // Switch back to All -> 按大小 restored.
      await tester.tap(find.byKey(downloadsViewModeAllKey));
      await _settle(tester);
      expect(find.byKey(downloadsSortButtonKey), findsOneWidget);
      expect(find.byKey(downloadsQueueOrderBadgeKey), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(downloadsSortButtonKey),
          matching: find.text('按大小'),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widgetList<DownloadInfoCard>(
              find.byType(DownloadInfoCard, skipOffstage: false),
            )
            .map((c) => c.comic.id)
            .toList(),
        equals(<int>[2, 1]),
      );

      // Now test empty Active Queue state when all downloads are completed.
      await tester.pumpWidget(
        StyledToast(
          child: MaterialApp(
            home: DownloadsScreen(
              key: const ValueKey<String>('empty-queue-screen'),
              loadDownloadsForTest: () async => ComicDownloadsRes(
                downloads: <ComicDownloadDto>[
                  _dto(
                    id: 2,
                    title: 'Big Completed',
                    status: downloads_backend.downloadStatusSuccess,
                    pageDown: 10,
                  ),
                ],
              ),
              downloadBusyForTest: ValueNotifier<bool>(false),
              downloadWaitingForWifiForTest: ValueNotifier<bool>(false),
            ),
          ),
        ),
      );
      await _settle(tester);

      await tester.tap(find.byKey(downloadsViewModeQueueKey));
      await _settle(tester);
      expect(find.byKey(downloadsQueueEmptyStateKey), findsOneWidget);
      expect(find.text('当前没有进行中的下载任务'), findsOneWidget);
      expect(find.byKey(downloadsQueueEmptyActionButtonKey), findsOneWidget);

      await tester.tap(find.byKey(downloadsQueueEmptyActionButtonKey));
      await _settle(tester);
      expect(find.byKey(downloadsQueueEmptyStateKey), findsNothing);
      expect(find.byKey(downloadsSortButtonKey), findsOneWidget);
      expect(find.text('Big Completed'), findsOneWidget);
    },
  );

  testWidgets(
    'activeQueue search shows inline drag-paused hint with one-tap clear and matches ccConvert titles',
    (tester) async {
      await tester.runAsync(() async {
        await setContentConvertMode(ContentConvertMode.t2s, persist: false);
      });
      addTearDown(() async {
        await setContentConvertMode(ContentConvertMode.off, persist: false);
      });

      final items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: '漫畫測試一',
          status: downloads_backend.downloadStatusPending,
          queueOrder: 1,
        ),
        _dto(
          id: 2,
          title: '動畫測試二',
          status: downloads_backend.downloadStatusPaused,
          queueOrder: 2,
        ),
      ];

      await tester.pumpWidget(
        StyledToast(
          child: MaterialApp(
            home: DownloadsScreen(
              loadDownloadsForTest: () async =>
                  ComicDownloadsRes(downloads: List.of(items)),
              downloadBusyForTest: ValueNotifier<bool>(false),
              downloadWaitingForWifiForTest: ValueNotifier<bool>(false),
            ),
          ),
        ),
      );
      await _settle(tester);

      await tester.tap(find.byKey(downloadsViewModeQueueKey));
      await _settle(tester);
      expect(find.byKey(downloadsQueueSearchHintKey), findsNothing);
      expect(find.byKey(const Key('DOWNLOAD_DRAG_HANDLE_1')), findsOneWidget);

      // Search with Simplified query matching Traditional stored title via ccConvert.
      await tester.enterText(find.byKey(downloadsSearchFieldKey), '漫画');
      await _settle(tester);
      expect(find.byKey(downloadsQueueSearchHintKey), findsOneWidget);
      expect(find.byKey(downloadsQueueSearchClearButtonKey), findsOneWidget);
      expect(find.byKey(const Key('DOWNLOAD_DRAG_HANDLE_1')), findsNothing);
      expect(find.text('漫画测试一'), findsOneWidget);
      expect(find.text('动画测试二'), findsNothing);

      // One-tap clear inside the inline hint restores drag handles.
      await tester.tap(find.byKey(downloadsQueueSearchClearButtonKey));
      await _settle(tester);
      expect(find.byKey(downloadsQueueSearchHintKey), findsNothing);
      expect(find.byKey(const Key('DOWNLOAD_DRAG_HANDLE_1')), findsOneWidget);
      expect(find.byKey(const Key('DOWNLOAD_DRAG_HANDLE_2')), findsOneWidget);
    },
  );

  testWidgets(
    'scrollable CustomScrollView scrolls header off-screen, all controls meet 48dp hit targets, and banners have zero overflow at 360dp and 390dp',
    (tester) async {
      for (final width in <double>[360.0, 390.0]) {
        tester.view.physicalSize = Size(width, 844);
        tester.view.devicePixelRatio = 1.0;

        final items = List<ComicDownloadDto>.generate(
          8,
          (i) => _dto(
            id: i + 1,
            title: '下载测试漫画条目 #$i 超长标题用于验证窄屏布局不会溢出',
            status: i == 0
                ? downloads_backend.downloadStatusFailed
                : downloads_backend.downloadStatusSuccess,
            pageDown: i == 0 ? 3 : 10,
            lastErrorCode: i == 0 ? 'network' : '',
            lastErrorMessage: i == 0 ? '连接超时' : '',
            lastErrorHost: i == 0 ? 'https://mirror-a.invalid' : '',
          ),
        );

        await tester.pumpWidget(
          StyledToast(
            child: MaterialApp(
              home: DownloadsScreen(
                key: ValueKey<double>(width),
                loadDownloadsForTest: () async =>
                    ComicDownloadsRes(downloads: List.of(items)),
                loadDownloadSizesForTest: (ids) async => <int, int>{
                  for (final id in ids) id: 12 * 1024 * 1024,
                },
                loadReadDownloadIdsForTest: (_) async => const <int>{2},
                downloadBusyForTest: ValueNotifier<bool>(false),
                downloadWaitingForWifiForTest: ValueNotifier<bool>(true),
              ),
            ),
          ),
        );
        await _settle(tester);

        expect(tester.takeException(), isNull);

        // Verify 48dp touch targets for view-mode chips, sort trigger, status chips, banner buttons, and retry button.
        for (final key in <Key>[
          downloadsViewModeAllKey,
          downloadsViewModeQueueKey,
          downloadsSortButtonKey,
          downloadsFilterAllChipKey,
          downloadsFilterActiveChipKey,
          downloadsFilterPausedChipKey,
          downloadsFilterFailedChipKey,
          downloadsFilterCompletedChipKey,
          downloadsAllowMobileOnceButtonKey,
          downloadsSwitchMirrorButtonKey,
          downloadsRetryAllFailedButtonKey,
          const Key('DOWNLOAD_RETRY_ITEM_1'),
        ]) {
          final finder = find.byKey(key);
          expect(
            finder,
            findsOneWidget,
            reason: 'Expected $key at width $width',
          );
          expect(
            tester.getSize(finder).height,
            greaterThanOrEqualTo(48.0),
            reason: 'Expected $key height >= 48dp at width $width',
          );
        }

        // Scroll down -> storage summary scrolls off-screen while AppBar stays visible.
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -450));
        await tester.pumpAndSettle();
        expect(find.byKey(downloadsStorageSummaryBarKey), findsNothing);
        expect(find.text('下载'), findsOneWidget);
      }

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    },
  );

  testWidgets(
    'multi-select prunes hidden items on filter change with toast, and bulk/global/retry-all show inline busy indicators',
    (tester) async {
      final pauseCompleter = Completer<void>();
      final globalPauseCompleter = Completer<void>();
      final retryAllCompleter = Completer<void>();
      final resumedIds = <int>[];
      final deletedIds = <int>[];

      final items = <ComicDownloadDto>[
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
        _dto(
          id: 3,
          title: 'Failed Three',
          status: downloads_backend.downloadStatusFailed,
        ),
      ];

      await tester.pumpWidget(
        StyledToast(
          child: MaterialApp(
            home: DownloadsScreen(
              loadDownloadsForTest: () async =>
                  ComicDownloadsRes(downloads: List.of(items)),
              pauseAllDownloadsForTest: () => globalPauseCompleter.future,
              resetFailedDownloadsForTest: () => retryAllCompleter.future,
              pauseDownloadsForTest: (_) => pauseCompleter.future,
              resumeDownloadsForTest: (ids) async => resumedIds.addAll(ids),
              deleteDownloadForTest: (id) async => deletedIds.add(id),
              downloadBusyForTest: ValueNotifier<bool>(false),
              downloadWaitingForWifiForTest: ValueNotifier<bool>(false),
            ),
          ),
        ),
      );
      await _settle(tester);

      // 1. Global pause button shows inline CircularProgressIndicator while busy.
      await tester.tap(find.byKey(downloadsGlobalPauseResumeButtonKey));
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(downloadsGlobalPauseResumeButtonKey),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<IconButton>(find.byKey(downloadsGlobalPauseResumeButtonKey))
            .onPressed,
        isNull,
      );
      globalPauseCompleter.complete();
      await _settle(tester);

      // 2. Retry-all-failed button shows inline spinner + 正在重试… while busy.
      await tester.tap(find.byKey(downloadsRetryAllFailedButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定重试'));
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(downloadsRetryAllFailedButtonKey),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(find.text('正在重试…'), findsOneWidget);
      retryAllCompleter.complete();
      await _settle(tester);

      // 3. Multi-select prunes hidden items when filter changes and shows toast.
      await tester.longPress(find.text('Active One'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(downloadsSelectAllVisibleButtonKey));
      await tester.pump();
      expect(find.text('已选 3 项'), findsOneWidget);

      await tester.tap(find.byKey(downloadsFilterPausedChipKey));
      await tester.pump();
      expect(find.text('已选 1 项'), findsOneWidget);
      expect(find.text('筛选变更，已取消选中 2 项不可见下载'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.byKey(downloadsBulkPauseButtonKey))
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(downloadsBulkResumeButtonKey));
      await _settle(tester);
      expect(resumedIds, equals(<int>[2]));

      // Clear filter and test bulk action bar LinearProgressIndicator + button spinner.
      await tester.tap(find.byKey(downloadsFilterAllChipKey));
      await _settle(tester);
      await tester.longPress(find.text('Active One'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(downloadsBulkPauseButtonKey));
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(downloadsBulkActionBarKey),
          matching: find.byType(LinearProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(downloadsBulkPauseButtonKey),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(find.text('暂停中…'), findsOneWidget);
      pauseCompleter.complete();
      await _settle(tester);

      // 4. Single-item delete shows confirmation toast.
      await tester.tap(find.byKey(const Key('DOWNLOAD_MORE_MENU_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除下载'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('删除'),
        ),
      );
      await _settle(tester);
      expect(deletedIds, equals(<int>[1]));
      expect(find.text('已删除《Active One》'), findsOneWidget);

      ToastManager().dismissAll(showAnim: false);
      await tester.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'memoizes visible IDs across pure pageDown ticks, selection toggles, and busy toggles while invalidating on filter, search, sort, reorder, status, title, size, and read updates',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final busyNotifier = ValueNotifier<bool>(false);
      addTearDown(busyNotifier.dispose);

      var computeVisibleCalls = 0;
      var items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: 'Charlie Active',
          status: downloads_backend.downloadStatusPending,
          pageCount: 10,
          pageDown: 2,
          queueOrder: 1,
          createdAt: 100,
        ),
        _dto(
          id: 2,
          title: 'Alpha Paused',
          status: downloads_backend.downloadStatusPaused,
          pageCount: 10,
          pageDown: 3,
          queueOrder: 2,
          createdAt: 300,
        ),
        _dto(
          id: 3,
          title: 'Bravo Completed',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 10,
          pageDown: 10,
          queueOrder: 3,
          createdAt: 200,
        ),
        _dto(
          id: 4,
          title: 'Delta Completed',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 10,
          pageDown: 10,
          queueOrder: 4,
          createdAt: 400,
        ),
      ];
      var sizesById = <int, int>{1: 500, 2: 3000, 3: 1000, 4: 2000};
      var readIds = <int>{3};

      List<int> visibleCardIds() => tester
          .widgetList<DownloadInfoCard>(find.byType(DownloadInfoCard))
          .map((c) => c.comic.id)
          .toList();

      await tester.pumpWidget(
        MaterialApp(
          home: DownloadsScreen(
            downloadBusyForTest: busyNotifier,
            progressThrottleForTest: const Duration(milliseconds: 50),
            loadDownloadsForTest: () async =>
                ComicDownloadsRes(downloads: List<ComicDownloadDto>.of(items)),
            loadDownloadSizesForTest: (_) async => Map<int, int>.of(sizesById),
            loadReadDownloadIdsForTest: (_) async => Set<int>.of(readIds),
            reorderDownloadQueueForTest: (_) async {},
            onComputeVisibleIdsForTest: () => computeVisibleCalls++,
          ),
        ),
      );
      await _settle(tester);

      final initialOrder = visibleCardIds();
      expect(initialOrder, equals(<int>[4, 2, 3, 1]));
      final callsAfterLoad = computeVisibleCalls;

      // 1. Pure pageDown progress tick updates card progress without recomputing visible IDs.
      items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: 'Charlie Active',
          status: downloads_backend.downloadStatusPending,
          pageCount: 10,
          pageDown: 7,
          queueOrder: 1,
          createdAt: 100,
        ),
        items[1],
        items[2],
        items[3],
      ];
      busyNotifier.value = true;
      await tester.pump(const Duration(milliseconds: 80));
      await _settle(tester);
      expect(find.text('7 / 10'), findsOneWidget);
      expect(visibleCardIds(), equals(initialOrder));
      expect(computeVisibleCalls, callsAfterLoad);

      // 2. Busy toggle back to false triggers full sync with unchanged data -> zero recomputes.
      busyNotifier.value = false;
      await tester.pump(const Duration(milliseconds: 80));
      await _settle(tester);
      expect(computeVisibleCalls, callsAfterLoad);

      // 3. Selection toggles (enter, toggle, select-all, exit) trigger rebuilds -> zero recomputes.
      await tester.longPress(find.text('Delta Completed'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Alpha Paused'));
      await tester.pump();
      await tester.tap(find.byKey(downloadsSelectAllVisibleButtonKey));
      await tester.pump();
      await tester.tap(find.byKey(downloadsExitSelectionButtonKey));
      await tester.pump();
      expect(visibleCardIds(), equals(initialOrder));
      expect(computeVisibleCalls, callsAfterLoad);

      // 4. Search input and clear invalidate cache once each.
      var expectedCalls = callsAfterLoad;
      await tester.enterText(find.byKey(downloadsSearchFieldKey), 'alpha');
      await tester.pump();
      expectedCalls++;
      expect(computeVisibleCalls, expectedCalls);
      expect(visibleCardIds(), equals(<int>[2]));

      await tester.tap(find.byKey(downloadsSearchClearButtonKey));
      await tester.pump();
      expectedCalls++;
      expect(computeVisibleCalls, expectedCalls);
      expect(visibleCardIds(), equals(initialOrder));

      // 5. Status filter chips invalidate cache.
      await tester.tap(find.byKey(downloadsFilterReadCleanupChipKey));
      await tester.pump();
      expectedCalls++;
      expect(computeVisibleCalls, expectedCalls);
      expect(visibleCardIds(), equals(<int>[3]));

      // 6. Async read-state update invalidates cache when viewing readCleanup filter.
      readIds = <int>{3, 4};
      await tester.tap(find.byKey(downloadsRefreshButtonKey));
      await _settle(tester);
      expectedCalls++;
      expect(computeVisibleCalls, expectedCalls);
      expect(visibleCardIds(), equals(<int>[4, 3]));

      // Switch back to All filter.
      await tester.tap(find.byKey(downloadsFilterAllChipKey));
      await tester.pump();
      expectedCalls++;
      expect(computeVisibleCalls, expectedCalls);

      // 7. Sort by Size invalidates cache, and async size update reorders list.
      await tester.tap(find.byKey(downloadsSortButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按大小'));
      await _settle(tester);
      expectedCalls++;
      expect(computeVisibleCalls, expectedCalls);
      expect(visibleCardIds(), equals(<int>[2, 4, 3, 1]));

      sizesById = <int, int>{1: 9000, 2: 3000, 3: 1000, 4: 2000};
      await tester.tap(find.byKey(downloadsRefreshButtonKey));
      await _settle(tester);
      expectedCalls++;
      expect(computeVisibleCalls, expectedCalls);
      expect(visibleCardIds(), equals(<int>[1, 2, 4, 3]));

      // 8. Sort by Title and title change invalidate cache and refresh lowercase title key.
      await tester.tap(find.byKey(downloadsSortButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按标题'));
      await _settle(tester);
      expectedCalls++;
      expect(computeVisibleCalls, expectedCalls);
      expect(visibleCardIds(), equals(<int>[2, 3, 1, 4]));

      items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: 'AAA Renamed Active',
          status: downloads_backend.downloadStatusPending,
          pageCount: 10,
          pageDown: 7,
          queueOrder: 1,
          createdAt: 100,
        ),
        items[1],
        items[2],
        items[3],
      ];
      busyNotifier.value = true;
      await tester.pump(const Duration(milliseconds: 80));
      await _settle(tester);
      expectedCalls++;
      expect(computeVisibleCalls, expectedCalls);
      expect(visibleCardIds(), equals(<int>[1, 2, 3, 4]));
      busyNotifier.value = false;
      await _settle(tester);

      // 9. Status transition invalidates cache.
      await tester.tap(find.byKey(downloadsFilterActiveChipKey));
      await tester.pump();
      expectedCalls++;
      expect(computeVisibleCalls, expectedCalls);
      expect(visibleCardIds(), equals(<int>[1]));

      items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: 'AAA Renamed Active',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 10,
          pageDown: 10,
          queueOrder: 1,
          createdAt: 100,
        ),
        items[1],
        items[2],
        items[3],
      ];
      busyNotifier.value = true;
      await tester.pump(const Duration(milliseconds: 80));
      await _settle(tester);
      expectedCalls++;
      expect(computeVisibleCalls, expectedCalls);
      expect(find.byKey(downloadsFilteredEmptyStateKey), findsOneWidget);
      busyNotifier.value = false;
      await _settle(tester);

      // 10. Drag reorder in Active Queue invalidates cache immediately.
      items = <ComicDownloadDto>[
        _dto(
          id: 1,
          title: 'Queue First',
          status: downloads_backend.downloadStatusPending,
          queueOrder: 1,
          createdAt: 100,
        ),
        _dto(
          id: 2,
          title: 'Queue Second',
          status: downloads_backend.downloadStatusPaused,
          queueOrder: 2,
          createdAt: 300,
        ),
        items[2],
        items[3],
      ];
      await tester.tap(find.byKey(downloadsViewModeQueueKey));
      await _settle(tester);
      await tester.tap(find.byKey(downloadsRefreshButtonKey));
      await _settle(tester);
      expect(visibleCardIds(), equals(<int>[1, 2]));
      final callsBeforeReorder = computeVisibleCalls;

      final reorderable = tester.widget<SliverReorderableList>(
        find.byType(SliverReorderableList),
      );
      final void Function(int, int)? onReorder = reorderable.onReorder;
      expect(onReorder, isNotNull);
      onReorder!(1, 0);
      await _settle(tester);
      expect(computeVisibleCalls, callsBeforeReorder + 1);
      expect(visibleCardIds(), equals(<int>[2, 1]));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    },
  );

  testWidgets(
    '500-item download list avoids visible-ID recomputation across repeated progress ticks and rebuilds',
    (tester) async {
      final busyNotifier = ValueNotifier<bool>(false);
      addTearDown(busyNotifier.dispose);

      var computeVisibleCalls = 0;
      const itemCount = 500;
      var items = List<ComicDownloadDto>.generate(itemCount, (index) {
        final id = index + 1;
        final isActive = index == 0;
        return _dto(
          id: id,
          title: isActive
              ? 'AAA Active Comic'
              : 'Comic ${(itemCount - index).toString().padLeft(4, '0')} Title',
          status: isActive
              ? downloads_backend.downloadStatusPending
              : downloads_backend.downloadStatusSuccess,
          pageCount: 100,
          pageDown: isActive ? 1 : 100,
          queueOrder: id,
          createdAt: id,
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          home: DownloadsScreen(
            downloadBusyForTest: busyNotifier,
            progressThrottleForTest: const Duration(milliseconds: 25),
            loadDownloadsForTest: () async =>
                ComicDownloadsRes(downloads: List<ComicDownloadDto>.of(items)),
            onComputeVisibleIdsForTest: () => computeVisibleCalls++,
          ),
        ),
      );
      await _settle(tester);

      // Sort by Title so lowercase title keys are exercised on all 500 items.
      await tester.tap(find.byKey(downloadsSortButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按标题'));
      await _settle(tester);
      expect(find.text('AAA Active Comic'), findsOneWidget);

      final callsBeforeBurst = computeVisibleCalls;
      final stopwatch = Stopwatch()..start();

      // 10 pure pageDown progress ticks while busy.
      busyNotifier.value = true;
      for (var tick = 2; tick <= 11; tick++) {
        items = List<ComicDownloadDto>.of(items);
        items[0] = _dto(
          id: 1,
          title: 'AAA Active Comic',
          status: downloads_backend.downloadStatusPending,
          pageCount: 100,
          pageDown: tick,
          queueOrder: 1,
          createdAt: 1,
        );
        await tester.pump(const Duration(milliseconds: 30));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      busyNotifier.value = false;
      await _settle(tester);

      // Selection enter/exit rebuilds on the 500-item list.
      await tester.longPress(find.text('AAA Active Comic'));
      await tester.pump();
      await tester.tap(find.byKey(downloadsExitSelectionButtonKey));
      await tester.pump();

      stopwatch.stop();

      expect(find.text('11 / 100'), findsOneWidget);
      expect(
        computeVisibleCalls,
        callsBeforeBurst,
        reason:
            'Pure pageDown ticks and selection rebuilds on 500 items must not recompute visible IDs',
      );
      expect(stopwatch.elapsedMilliseconds, lessThan(10000));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    },
  );

  testWidgets(
    'view-mode chips keep count labels single-line and vertically aligned across phone widths and text scales',
    (tester) async {
      final items = <ComicDownloadDto>[
        for (var i = 1; i <= 128; i++)
          _dto(
            id: i,
            title: 'Comic $i',
            status: i <= 24
                ? downloads_backend.downloadStatusPending
                : downloads_backend.downloadStatusSuccess,
            pageDown: i <= 24 ? 3 : 10,
            queueOrder: i,
            createdAt: i,
          ),
      ];
      addTearDown(tester.view.reset);

      for (final size in const <Size>[Size(360, 800), Size(412, 915)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        for (final scale in const <double>[1.0, 1.3]) {
          await tester.pumpWidget(
            StyledToast(
              child: MaterialApp(
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: DownloadsScreen(
                  key: ValueKey<String>('${size.width}_$scale'),
                  loadDownloadsForTest: () async =>
                      ComicDownloadsRes(downloads: List.of(items)),
                  loadDownloadSizesForTest: (_) async => const <int, int>{},
                  loadReadDownloadIdsForTest: (_) async => const <int>{},
                  downloadBusyForTest: ValueNotifier<bool>(false),
                  downloadWaitingForWifiForTest: ValueNotifier<bool>(false),
                ),
              ),
            ),
          );
          await _settle(tester);

          expect(tester.takeException(), isNull);
          expect(find.text('全部下载 (128)'), findsOneWidget);
          expect(find.text('下载队列 (24)'), findsOneWidget);

          final allTextFinder = find.descendant(
            of: find.byKey(downloadsViewModeAllKey),
            matching: find.byType(RichText),
          );
          final queueTextFinder = find.descendant(
            of: find.byKey(downloadsViewModeQueueKey),
            matching: find.byType(RichText),
          );
          expect(allTextFinder, findsOneWidget);
          expect(queueTextFinder, findsOneWidget);

          final allParagraph = tester.renderObject<RenderParagraph>(
            allTextFinder,
          );
          final queueParagraph = tester.renderObject<RenderParagraph>(
            queueTextFinder,
          );
          for (final entry in <({String label, RenderParagraph paragraph})>[
            (label: 'all', paragraph: allParagraph),
            (label: 'queue', paragraph: queueParagraph),
          ]) {
            final painter = TextPainter(
              text: entry.paragraph.text,
              textDirection: entry.paragraph.textDirection,
              textScaler: entry.paragraph.textScaler,
              maxLines: entry.paragraph.maxLines,
            )..layout(maxWidth: entry.paragraph.constraints.maxWidth);
            addTearDown(painter.dispose);
            expect(
              painter.computeLineMetrics().length,
              1,
              reason:
                  '${entry.label} chip must stay single-line at ${size.width} scale=$scale',
            );
            final plainText = entry.paragraph.text.toPlainText();
            final boxes = entry.paragraph.getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: plainText.length),
            );
            expect(boxes, isNotEmpty);
            expect(boxes.map((b) => b.top.round()).toSet().length, 1);
          }
          expect(
            (tester.getCenter(allTextFinder).dy -
                    tester.getCenter(queueTextFinder).dy)
                .abs(),
            lessThanOrEqualTo(1.5),
            reason:
                'View-mode chip labels must stay vertically aligned at ${size.width} scale=$scale',
          );
          expect(
            (tester.getCenter(find.byKey(downloadsViewModeAllKey)).dy -
                    tester.getCenter(find.byKey(downloadsViewModeQueueKey)).dy)
                .abs(),
            lessThanOrEqualTo(1.5),
          );
        }
      }

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    },
  );
}
