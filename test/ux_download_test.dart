import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/screens/downloads_screen.dart';
import 'package:wnacg/screens/exports_screen.dart';

ComicDownloadDto _dto({
  required int id,
  required String title,
  int status = downloads_backend.downloadStatusPending,
  int pageCount = 10,
  int pageDown = 0,
  bool deleting = false,
  bool fetchedInfo = true,
  bool fetchPage = true,
}) {
  return ComicDownloadDto(
    host: 'https://offline.invalid',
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
    tempDir = Directory.systemTemp.createTempSync('wnacg_ux_download_');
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

  group('DownloadsScreen UX', () {
    testWidgets('shows empty state when no downloads exist', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: DownloadsScreen(
            loadDownloadsForTest: () async =>
                const ComicDownloadsRes(downloads: <ComicDownloadDto>[]),
          ),
        ),
      );
      await _settle(tester);

      expect(find.byKey(downloadsEmptyStateKey), findsOneWidget);
      expect(find.text('暂无下载任务'), findsOneWidget);
      expect(find.byKey(downloadsRetryAllFailedButtonKey), findsNothing);
    });

    testWidgets(
      'refresh button only refreshes list and never triggers resetDownload; failed retry is explicit and scoped',
      (tester) async {
        var loadCount = 0;
        var resetAllCount = 0;
        final retriedSingleIds = <int>[];

        final items = <ComicDownloadDto>[
          _dto(
            id: 1,
            title: 'Done Comic',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 10,
            pageDown: 10,
          ),
          _dto(
            id: 2,
            title: 'Failed Comic A',
            status: downloads_backend.downloadStatusFailed,
            pageCount: 10,
            pageDown: 3,
          ),
          _dto(
            id: 3,
            title: 'Failed Comic B',
            status: downloads_backend.downloadStatusFailed,
            pageCount: 8,
            pageDown: 1,
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: DownloadsScreen(
              loadDownloadsForTest: () async {
                loadCount++;
                return ComicDownloadsRes(downloads: List.of(items));
              },
              resetFailedDownloadsForTest: () async {
                resetAllCount++;
              },
              retryFailedItemForTest: (item) async {
                retriedSingleIds.add(item.id);
              },
            ),
          ),
        );
        await _settle(tester);
        expect(loadCount, 1);

        // Refresh button only reloads list; must NOT call resetDownload.
        await tester.tap(find.byKey(downloadsRefreshButtonKey));
        await _settle(tester);
        expect(loadCount, 2);
        expect(resetAllCount, 0);
        expect(retriedSingleIds, isEmpty);

        // Single retry button only appears for failed items (2 & 3), NOT done item (1).
        final verticalScrollable = find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        );
        expect(find.byKey(const Key('DOWNLOAD_RETRY_ITEM_1')), findsNothing);
        expect(find.byKey(const Key('DOWNLOAD_RETRY_ITEM_2')), findsOneWidget);
        await tester.scrollUntilVisible(
          find.byKey(const Key('DOWNLOAD_RETRY_ITEM_3')),
          120,
          scrollable: verticalScrollable,
        );
        expect(find.byKey(const Key('DOWNLOAD_RETRY_ITEM_3')), findsOneWidget);

        // Scroll back to top so item 2 and failed banner are visible.
        await tester.scrollUntilVisible(
          find.byKey(downloadsRetryAllFailedButtonKey),
          -120,
          scrollable: verticalScrollable,
        );
        await tester.ensureVisible(
          find.byKey(const Key('DOWNLOAD_RETRY_ITEM_2')),
        );
        await tester.pumpAndSettle();

        // Tap single failed item retry -> only retries comic 2.
        await tester.tap(find.byKey(const Key('DOWNLOAD_RETRY_ITEM_2')));
        await _settle(tester);
        expect(retriedSingleIds, equals(<int>[2]));
        expect(resetAllCount, 0);

        // Retry all failed banner requires explicit confirmation with scope description.
        expect(find.text('有 2 项下载失败'), findsOneWidget);
        await tester.tap(find.byKey(downloadsRetryAllFailedButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('重试全部失败任务'), findsOneWidget);
        expect(find.textContaining('仅重试当前 2 个失败项'), findsOneWidget);

        // Cancel -> does not call resetAll.
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(resetAllCount, 0);

        // Confirm -> calls resetAll once.
        await tester.tap(find.byKey(downloadsRetryAllFailedButtonKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定重试'));
        await _settle(tester);
        expect(resetAllCount, 1);

        // Flush defaultToast dismiss timer before test teardown.
        await tester.pump(const Duration(seconds: 5));
      },
    );

    testWidgets('delete via menu and long-press always requires confirmation', (
      tester,
    ) async {
      final deletedIds = <int>[];
      final items = <ComicDownloadDto>[
        _dto(
          id: 42,
          title: 'Confirm Delete Comic',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 5,
          pageDown: 5,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: DownloadsScreen(
            loadDownloadsForTest: () async =>
                ComicDownloadsRes(downloads: List.of(items)),
            deleteDownloadForTest: (id) async {
              deletedIds.add(id);
              items.removeWhere((e) => e.id == id);
            },
          ),
        ),
      );
      await _settle(tester);

      // Open menu -> tap 删除下载 -> cancel dialog -> no deletion.
      await tester.tap(find.byKey(const Key('DOWNLOAD_MORE_MENU_42')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除下载'));
      await tester.pumpAndSettle();
      expect(find.text('确认删除下载'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(deletedIds, isEmpty);

      // Long-press enters multi-select mode -> bulk delete requires confirmation -> deletes comic 42.
      await tester.longPress(find.text('Confirm Delete Comic'));
      await tester.pumpAndSettle();
      expect(find.byKey(downloadsBulkActionBarKey), findsOneWidget);
      expect(find.text('已选 1 项'), findsOneWidget);

      await tester.tap(find.byKey(downloadsBulkDeleteButtonKey));
      await tester.pumpAndSettle();
      expect(find.text('确认删除下载'), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('删除'),
        ),
      );
      await _settle(tester);
      expect(deletedIds, equals(<int>[42]));
      expect(find.byKey(downloadsEmptyStateKey), findsOneWidget);

      // Flush defaultToast dismiss timer before test teardown.
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets(
      'event-driven progress updates are throttled when visible+busy, paused when hidden, and never poll when idle',
      (tester) async {
        final busyNotifier = ValueNotifier<bool>(false);
        addTearDown(busyNotifier.dispose);

        var loadCount = 0;
        var currentPageDown = 2;
        var currentStatus = downloads_backend.downloadStatusPending;

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navKey,
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: DownloadsScreen(
              downloadBusyForTest: busyNotifier,
              progressThrottleForTest: const Duration(milliseconds: 200),
              loadDownloadsForTest: () async {
                loadCount++;
                return ComicDownloadsRes(
                  downloads: <ComicDownloadDto>[
                    _dto(
                      id: 7,
                      title: 'Live Progress Comic',
                      status: currentStatus,
                      pageCount: 10,
                      pageDown: currentPageDown,
                    ),
                  ],
                );
              },
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(loadCount, 1);
        expect(find.text('2 / 10'), findsOneWidget);

        // Idle (busy == false): advancing time must NOT trigger any polling.
        await tester.pump(const Duration(seconds: 3));
        expect(loadCount, 1);

        // Become busy while visible -> throttled update fires after throttle window.
        currentPageDown = 5;
        busyNotifier.value = true;
        await tester.pump(const Duration(milliseconds: 100));
        expect(loadCount, 1);
        await tester.pump(const Duration(milliseconds: 150));
        expect(loadCount, 2);
        expect(find.text('5 / 10'), findsOneWidget);

        // Cover route with another page (page not visible) -> must stop polling.
        unawaited(
          navKey.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('Other Page')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final loadsWhileCoveredStart = loadCount;
        currentPageDown = 8;
        await tester.pump(const Duration(seconds: 2));
        expect(loadCount, loadsWhileCoveredStart);

        // Pop back to DownloadsScreen -> resumes and refreshes immediately.
        navKey.currentState!.pop();
        await tester.pumpAndSettle();
        expect(find.text('8 / 10'), findsOneWidget);

        // Transition busy -> idle: performs final sync to capture completed state, then stops polling.
        currentPageDown = 10;
        currentStatus = downloads_backend.downloadStatusSuccess;
        busyNotifier.value = false;
        await tester.pump();
        await tester.pump();
        expect(find.text('10 / 10'), findsOneWidget);
        expect(find.text('下载成功'), findsOneWidget);

        final loadsAtIdle = loadCount;
        await tester.pump(const Duration(seconds: 3));
        expect(loadCount, loadsAtIdle);
      },
    );
  });

  group('ExportsScreen UX', () {
    testWidgets(
      'tracks selection count, toggles select-all, refreshes without resetting failed tasks, and retries load errors',
      (tester) async {
        // Seed a real failed download in SQLite to ensure ExportsScreen refresh
        // never resets failed downloads in the database.
        await tester.runAsync(() async {
          await db.insert('downloads', <String, Object?>{
            'id': 501,
            'host': 'https://offline.invalid',
            'cover': '',
            'title': 'Failed DB Comic',
            'status': downloads_backend.downloadStatusFailed,
            'cover_download': 0,
            'fetched_info': 1,
            'fetch_page': 1,
            'page_count': 4,
            'page_down': 1,
            'deleting': 0,
            'cover_path': '',
            'labels_json': '[]',
            'tags_json': '[]',
            'description': '',
            'created_at': 1000,
            'updated_at': 1000,
          });
        });

        var attempts = 0;
        final exportables = <ComicDownloadDto>[
          _dto(
            id: 601,
            title: 'Export Comic 1',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 5,
            pageDown: 5,
          ),
          _dto(
            id: 602,
            title: 'Export Comic 2',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 6,
            pageDown: 6,
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: ExportsScreen(
              loadDownloadsForTest: () async {
                attempts++;
                if (attempts == 1) {
                  throw StateError('Simulated export list error');
                }
                return ComicDownloadsRes(downloads: List.of(exportables));
              },
            ),
          ),
        );
        await _settle(tester);

        // Error state + retry recovery.
        expect(find.text('(点击刷新)'), findsOneWidget);
        await tester.tap(find.text('(点击刷新)'));
        await _settle(tester);
        expect(attempts, 2);
        expect(find.text('已选 0 / 2 部可导出漫画'), findsOneWidget);

        // Tap item 1 -> count updates to 1 / 2 in selection bar, AppBar title stays static.
        await tester.tap(find.text('Export Comic 1'));
        await tester.pump();
        expect(find.text('已选 1 / 2 部可导出漫画'), findsOneWidget);
        expect(find.text('导出'), findsOneWidget);
        expect(find.textContaining('导出（已选'), findsNothing);

        // Tap 全选 -> selects all 2 / 2.
        await tester.tap(find.byKey(exportsSelectAllButtonKey));
        await tester.pump();
        expect(find.text('已选 2 / 2 部可导出漫画'), findsOneWidget);
        expect(find.text('取消全选'), findsOneWidget);

        // Remove item 2 from data source and tap refresh -> prunes stale selection to 1 / 1
        // and does NOT touch failed download in SQLite!
        exportables.removeWhere((e) => e.id == 602);
        await tester.tap(find.byKey(exportsRefreshButtonKey));
        await _settle(tester);
        expect(find.text('已选 1 / 1 部可导出漫画'), findsOneWidget);

        final failedRow = await tester.runAsync(() async {
          final rows = await db.query(
            'downloads',
            where: 'id = ?',
            whereArgs: <Object?>[501],
          );
          return rows.single;
        });
        expect(failedRow!['status'], downloads_backend.downloadStatusFailed);

        // Tap 取消全选 -> clears to 0 / 1.
        await tester.tap(find.byKey(exportsSelectAllButtonKey));
        await tester.pump();
        expect(find.text('已选 0 / 1 部可导出漫画'), findsOneWidget);
      },
    );
  });
}
