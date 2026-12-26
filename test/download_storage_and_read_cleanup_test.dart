import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_styled_toast/flutter_styled_toast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' show imageCacheSizeBytes;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/history.dart' as history_backend;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/lab/recommend/comic_tag_cache.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_read_auto_clean.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/screens/components/download_info_card.dart';
import 'package:wnacg/screens/downloads_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

ComicDownloadDto _dto({
  required int id,
  required String title,
  int status = downloads_backend.downloadStatusSuccess,
  int pageCount = 10,
  int pageDown = 10,
  bool deleting = false,
}) {
  return ComicDownloadDto(
    host: 'https://offline.invalid',
    id: id,
    cover: '',
    title: title,
    status: status,
    coverDownload: false,
    fetchedInfo: true,
    fetchPage: true,
    pageCount: pageCount,
    pageDown: pageDown,
    deleting: deleting,
    coverPath: '',
  );
}

Future<void> _insertDownloadRow({
  required int id,
  required String title,
  required int status,
  required int pageCount,
  required int pageDown,
  int deleting = 0,
  List<String> tags = const <String>[],
}) async {
  final now = DateTime.now().millisecondsSinceEpoch;
  await db.insert('downloads', <String, Object?>{
    'id': id,
    'host': 'https://offline.invalid',
    'cover': '',
    'title': title,
    'status': status,
    'cover_download': 1,
    'fetched_info': 1,
    'fetch_page': 1,
    'page_count': pageCount,
    'page_down': pageDown,
    'deleting': deleting,
    'cover_path': '',
    'tags_json': jsonEncode(tags),
    'created_at': now,
    'updated_at': now,
  });
}

Future<void> _writeComicBytes(int comicId, int bytes) async {
  final pagesDir = Directory(
    p.join(
      dataDir.path,
      downloads_backend.downloadsDirName,
      '$comicId',
      'pages',
    ),
  );
  await pagesDir.create(recursive: true);
  final file = File(p.join(pagesDir.path, '0001.jpg'));
  await file.writeAsBytes(List<int>.filled(bytes, 42));
}

Future<void> _settle(WidgetTester tester, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('wnacg_dl_storage_');
    await initStorage(root: tempDir.path);
    await initDownloadThreadCount();
    resetAutoDeleteReadDownloadsForTest();
  });

  tearDown(() async {
    ToastManager().dismissAll();
    resetAutoDeleteReadDownloadsForTest();
    resetLoginStateForTest();
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
    await closeStorage();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('Backend download sizes, read-cleanup query, and opt-in auto-delete', () {
    test(
      'computes and caches per-comic and total download sizes separately from image_cache and invalidates on delete',
      () async {
        await _insertDownloadRow(
          id: 101,
          title: 'Comic A',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 10,
          pageDown: 10,
        );
        await _insertDownloadRow(
          id: 102,
          title: 'Comic B',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 20,
          pageDown: 20,
        );
        await _writeComicBytes(101, 2048);
        await _writeComicBytes(102, 4096);

        // Add unrelated temporary image_cache file to confirm strict separation.
        final imageCacheDir = Directory(p.join(dataDir.path, 'image_cache'));
        await imageCacheDir.create(recursive: true);
        await File(
          p.join(imageCacheDir.path, 'temp_img.bin'),
        ).writeAsBytes(List<int>.filled(9999, 7));

        final sizes = await downloads_backend.downloadSizeBytesByIds(
          ids: const [101, 102],
        );
        expect(sizes[101], 2048);
        expect(sizes[102], 4096);

        final totalDownloads = await downloads_backend
            .totalDownloadsSizeBytes();
        expect(totalDownloads, 6144);
        expect(await imageCacheSizeBytes(), 9999);

        // Modify disk without forceRefresh: cached value is returned.
        await _writeComicBytes(101, 3072);
        expect(
          await downloads_backend.downloadSizeBytesForComic(id: 101),
          2048,
        );
        expect(
          await downloads_backend.downloadSizeBytesForComic(
            id: 101,
            forceRefresh: true,
          ),
          3072,
        );

        // Deleting comic 101 removes files and invalidates cached size.
        await downloads_backend.deleteDownloadsByIds(ids: const [101]);
        expect(await downloads_backend.downloadSizeBytesForComic(id: 101), 0);
        expect(
          await downloads_backend.totalDownloadsSizeBytes(forceRefresh: true),
          4096,
        );
        // Temporary image_cache remains untouched.
        expect(await imageCacheSizeBytes(), 9999);
      },
    );

    test(
      'finishedReadDownloadIds matches only completed downloads at or past final page',
      () async {
        // 201: completed, read to final page (0-based 9 of 10) -> ELIGIBLE
        await _insertDownloadRow(
          id: 201,
          title: 'Finished Read',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 10,
          pageDown: 10,
        );
        await history_backend.updateViewLog(201, 9);

        // 202: completed, only read to page 5 of 10 -> NOT eligible
        await _insertDownloadRow(
          id: 202,
          title: 'In Progress Read',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 10,
          pageDown: 10,
        );
        await history_backend.updateViewLog(202, 5);

        // 203: completed, unread -> NOT eligible
        await _insertDownloadRow(
          id: 203,
          title: 'Unread Completed',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 10,
          pageDown: 10,
        );

        // 204: active (pending), last_page at end -> NOT eligible
        await _insertDownloadRow(
          id: 204,
          title: 'Active Download',
          status: downloads_backend.downloadStatusPending,
          pageCount: 10,
          pageDown: 4,
        );
        await history_backend.updateViewLog(204, 9);

        // 205: paused, last_page at end -> NOT eligible
        await _insertDownloadRow(
          id: 205,
          title: 'Paused Download',
          status: downloads_backend.downloadStatusPaused,
          pageCount: 10,
          pageDown: 6,
        );
        await history_backend.updateViewLog(205, 9);

        // 206: failed, last_page at end -> NOT eligible
        await _insertDownloadRow(
          id: 206,
          title: 'Failed Download',
          status: downloads_backend.downloadStatusFailed,
          pageCount: 10,
          pageDown: 6,
        );
        await history_backend.updateViewLog(206, 9);

        // 207: deleting, last_page at end -> NOT eligible
        await _insertDownloadRow(
          id: 207,
          title: 'Deleting Download',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 10,
          pageDown: 10,
          deleting: 1,
        );
        await history_backend.updateViewLog(207, 9);

        final readIds = await downloads_backend.finishedReadDownloadIds();
        expect(readIds, equals(<int>{201}));
      },
    );

    test(
      'opt-in auto-delete defaults to off and only deletes completed finished downloads when enabled',
      () async {
        await initAutoDeleteReadDownloads();
        expect(autoDeleteReadDownloads, isFalse);

        await _insertDownloadRow(
          id: 301,
          title: 'Completed Comic',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 12,
          pageDown: 12,
        );
        await _writeComicBytes(301, 4096);

        await _insertDownloadRow(
          id: 302,
          title: 'Paused Comic',
          status: downloads_backend.downloadStatusPaused,
          pageCount: 12,
          pageDown: 6,
        );
        await _writeComicBytes(302, 2048);

        // Disabled by default -> preserves completed comic even at final page.
        expect(
          await downloads_backend.maybeAutoDeleteFinishedDownload(
            comicId: 301,
            lastPage: 11,
          ),
          isFalse,
        );
        expect(await downloads_backend.hasDownload(id: 301), isTrue);

        // Enable opt-in preference.
        await setAutoDeleteReadDownloads(true);
        expect(autoDeleteReadDownloads, isTrue);

        // Mid-book page -> never deletes.
        expect(
          await downloads_backend.maybeAutoDeleteFinishedDownload(
            comicId: 301,
            lastPage: 5,
          ),
          isFalse,
        );
        expect(await downloads_backend.hasDownload(id: 301), isTrue);

        // Paused download at final page -> never deletes.
        expect(
          await downloads_backend.maybeAutoDeleteFinishedDownload(
            comicId: 302,
            lastPage: 11,
          ),
          isFalse,
        );
        expect(await downloads_backend.hasDownload(id: 302), isTrue);

        // Completed download at final page -> deletes automatically.
        expect(
          await downloads_backend.maybeAutoDeleteFinishedDownload(
            comicId: 301,
            lastPage: 11,
          ),
          isTrue,
        );
        expect(await downloads_backend.hasDownload(id: 301), isFalse);
      },
    );

    test(
      'deleting finished downloads via auto-delete or deleteDownloadsByIds preserves tags and page_count in sharedComicTagCache',
      () async {
        await initAutoDeleteReadDownloads();
        await setAutoDeleteReadDownloads(true);
        await sharedComicTagCache.clear();

        await _insertDownloadRow(
          id: 311,
          title: 'Auto Deleted Tagged Comic',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 28,
          pageDown: 28,
          tags: const <String>['DownloadTagA', 'DownloadTagB'],
        );
        await _writeComicBytes(311, 1024);

        await _insertDownloadRow(
          id: 312,
          title: 'Manually Deleted Tagged Comic',
          status: downloads_backend.downloadStatusSuccess,
          pageCount: 36,
          pageDown: 36,
          tags: const <String>['ManualDeleteTag'],
        );
        await _writeComicBytes(312, 1024);

        expect(
          await downloads_backend.maybeAutoDeleteFinishedDownload(
            comicId: 311,
            lastPage: 27,
          ),
          isTrue,
        );
        await downloads_backend.deleteDownloadsByIds(ids: const <int>[312]);

        expect(await downloads_backend.hasDownload(id: 311), isFalse);
        expect(await downloads_backend.hasDownload(id: 312), isFalse);

        final cached311 = await sharedComicTagCache.lookupEntryAsync(
          'https://offline.invalid',
          311,
        );
        expect(cached311?.tags, const <String>['DownloadTagA', 'DownloadTagB']);
        expect(cached311?.pageCount, 28);

        final cached312 = await sharedComicTagCache.lookupEntryAsync(
          'https://offline.invalid',
          312,
        );
        expect(cached312?.tags, const <String>['ManualDeleteTag']);
        expect(cached312?.pageCount, 36);
      },
    );
  });

  group('DownloadInfoCard & DownloadsScreen UI', () {
    testWidgets(
      'DownloadInfoCard displays formatted per-comic byte size next to page ratio',
      (tester) async {
        final comic = _dto(
          id: 401,
          title: 'Sized Comic',
          pageCount: 128,
          pageDown: 128,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DownloadInfoCard(comic, sizeBytes: 68 * 1024 * 1024),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('下载成功'), findsOneWidget);
        expect(find.text('128 / 128'), findsOneWidget);
        expect(find.byKey(const Key('DOWNLOAD_CARD_SIZE_401')), findsOneWidget);
        expect(find.text('68.00 MB'), findsOneWidget);
      },
    );

    testWidgets(
      'DownloadsScreen renders storage bar async post-frame, filters 已读可清理, and deletes checked items via bottom sheet',
      (tester) async {
        var items = <ComicDownloadDto>[
          _dto(id: 1, title: 'Read Comic One', pageCount: 100, pageDown: 100),
          _dto(id: 2, title: 'Read Comic Two', pageCount: 80, pageDown: 80),
          _dto(id: 3, title: 'Unread Completed', pageCount: 60, pageDown: 60),
          _dto(
            id: 4,
            title: 'Active Downloading',
            status: downloads_backend.downloadStatusPending,
            pageCount: 50,
            pageDown: 12,
          ),
        ];
        final sizeCompleter = Completer<Map<int, int>>();
        var currentSizes = <int, int>{
          1: 100 * 1024 * 1024,
          2: 50 * 1024 * 1024,
          3: 40 * 1024 * 1024,
          4: 10 * 1024 * 1024,
        };
        var currentReadIds = <int>{1, 2};
        var firstSizeCall = true;
        final deletedBatches = <List<int>>[];

        await tester.pumpWidget(
          StyledToast(
            child: MaterialApp(
              home: DownloadsScreen(
                loadDownloadsForTest: () async => ComicDownloadsRes(
                  downloads: List<ComicDownloadDto>.of(items),
                ),
                loadDownloadSizesForTest: (ids) async {
                  if (firstSizeCall) {
                    firstSizeCall = false;
                    return sizeCompleter.future;
                  }
                  return <int, int>{
                    for (final id in ids)
                      if (currentSizes.containsKey(id)) id: currentSizes[id]!,
                  };
                },
                loadReadDownloadIdsForTest: (ids) async {
                  return currentReadIds.intersection(ids.toSet());
                },
                deleteDownloadsForTest: (ids) async {
                  deletedBatches.add(List<int>.of(ids));
                  items = items
                      .where((item) => !ids.contains(item.id))
                      .toList(growable: false);
                  for (final id in ids) {
                    currentSizes.remove(id);
                    currentReadIds.remove(id);
                  }
                },
                downloadBusyForTest: ValueNotifier<bool>(false),
                downloadWaitingForWifiForTest: ValueNotifier<bool>(false),
              ),
            ),
          ),
        );

        // First frame renders list immediately without waiting for async disk scan.
        await tester.pump();
        await tester.pump();
        expect(find.text('Read Comic One'), findsOneWidget);
        expect(find.byKey(downloadsStorageSummaryBarKey), findsOneWidget);
        expect(find.textContaining('计算中...'), findsOneWidget);

        // Complete async size scan.
        sizeCompleter.complete(Map<int, int>.of(currentSizes));
        await _settle(tester);

        expect(find.textContaining('200.00 MB'), findsOneWidget);
        expect(find.textContaining('150.00 MB'), findsOneWidget);
        expect(find.text('已读可清理 (2)'), findsOneWidget);
        expect(find.byKey(const Key('DOWNLOAD_CARD_SIZE_1')), findsOneWidget);
        expect(find.text('100.00 MB'), findsOneWidget);

        // Filter by 已读可清理 -> shows only completed read comics (1 and 2).
        await tester.tap(find.byKey(downloadsFilterReadCleanupChipKey));
        await tester.pump();
        expect(find.text('Read Comic One'), findsOneWidget);
        expect(find.text('Read Comic Two'), findsOneWidget);
        expect(find.text('Unread Completed'), findsNothing);
        expect(find.text('Active Downloading'), findsNothing);

        // Open read-cleanup bottom sheet.
        await tester.tap(find.byKey(downloadsReadCleanupButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(downloadsReadCleanupSheetKey), findsOneWidget);
        expect(find.text('清理已读下载'), findsOneWidget);
        expect(find.text('共 2 本已读完 · 可释放 150.00 MB'), findsOneWidget);
        expect(find.text('删除所选 (2) · 释放 150.00 MB'), findsOneWidget);

        // Uncheck comic 2 -> confirm button updates to 1 item and 100.00 MB.
        await tester.tap(find.byKey(const Key('READ_CLEANUP_CHECKBOX_2')));
        await tester.pump();
        expect(find.text('删除所选 (1) · 释放 100.00 MB'), findsOneWidget);

        // Confirm deletion -> calls deleteDownloadsByIds with ONLY [1].
        await tester.tap(find.byKey(downloadsReadCleanupConfirmButtonKey));
        await _settle(tester);
        await tester.pumpAndSettle();

        expect(
          deletedBatches,
          equals(<List<int>>[
            <int>[1],
          ]),
        );
        expect(find.byKey(downloadsReadCleanupSheetKey), findsNothing);
        expect(find.text('已读可清理 (1)'), findsOneWidget);
        expect(find.textContaining('100.00 MB'), findsWidgets);
        expect(find.text('Read Comic One'), findsNothing);
        expect(find.text('Read Comic Two'), findsOneWidget);
        expect(find.text('已清理 1 本已读下载，释放 100.00 MB'), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'read cleanup button uses 48dp target with 8dp search gap, bulk toggle, CcText titles, and pinned settings link for many items',
      (tester) async {
        tester.view.physicalSize = const Size(390, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.runAsync(() async {
          await initContentConvert();
          await setContentConvertMode(ContentConvertMode.t2s, persist: false);
        });
        addTearDown(() async {
          await setContentConvertMode(ContentConvertMode.off, persist: false);
        });

        final items = List<ComicDownloadDto>.generate(
          20,
          (index) => _dto(
            id: 100 + index,
            title: index == 0 ? '漫畫翻譯測試第 1 本' : 'Read Item ${index + 1}',
            pageCount: 20,
            pageDown: 20,
          ),
        );
        final sizeMap = <int, int>{
          for (final item in items) item.id: 10 * 1024 * 1024,
        };
        final readIds = items.map((item) => item.id).toSet();

        await tester.pumpWidget(
          StyledToast(
            child: MaterialApp(
              home: DownloadsScreen(
                loadDownloadsForTest: () async => ComicDownloadsRes(
                  downloads: List<ComicDownloadDto>.of(items),
                ),
                loadDownloadSizesForTest: (ids) async => <int, int>{
                  for (final id in ids)
                    if (sizeMap.containsKey(id)) id: sizeMap[id]!,
                },
                loadReadDownloadIdsForTest: (ids) async =>
                    readIds.intersection(ids.toSet()),
                downloadBusyForTest: ValueNotifier<bool>(false),
                downloadWaitingForWifiForTest: ValueNotifier<bool>(false),
              ),
            ),
          ),
        );
        await _settle(tester);

        // 48dp touch target on 清理已读 button and >= 8dp gap above search field.
        final cleanupBtnFinder = find.byKey(downloadsReadCleanupButtonKey);
        final searchFieldFinder = find.byKey(downloadsSearchFieldKey);
        expect(cleanupBtnFinder, findsOneWidget);
        expect(searchFieldFinder, findsOneWidget);
        final cleanupRect = tester.getRect(cleanupBtnFinder);
        final storageBarRect = tester.getRect(
          find.byKey(downloadsStorageSummaryBarKey),
        );
        final searchRect = tester.getRect(searchFieldFinder);
        expect(cleanupRect.height, greaterThanOrEqualTo(48.0));
        expect(
          searchRect.top - storageBarRect.bottom,
          greaterThanOrEqualTo(8.0),
        );

        // Open cleanup bottom sheet.
        await tester.tap(cleanupBtnFinder);
        await tester.pumpAndSettle();
        expect(find.byKey(downloadsReadCleanupSheetKey), findsOneWidget);

        // CcText converts traditional Chinese title to simplified Chinese.
        expect(
          find.descendant(
            of: find.byKey(downloadsReadCleanupSheetKey),
            matching: find.text('漫画翻译测试第 1 本'),
          ),
          findsOneWidget,
        );

        // Pinned auto-delete settings link is immediately visible without scrolling even with 20 items.
        final settingsLinkFinder = find.byKey(
          downloadsReadCleanupSettingsLinkKey,
        );
        expect(settingsLinkFinder, findsOneWidget);
        final sheetRect = tester.getRect(
          find.byKey(downloadsReadCleanupSheetKey),
        );
        final settingsRect = tester.getRect(settingsLinkFinder);
        expect(settingsRect.bottom, lessThanOrEqualTo(sheetRect.bottom));

        // Bulk toggle starts as 取消全选 -> tapping clears all selections and disables confirm.
        final toggleFinder = find.byKey(downloadsReadCleanupSelectAllToggleKey);
        expect(toggleFinder, findsOneWidget);
        expect(tester.getRect(toggleFinder).height, greaterThanOrEqualTo(48.0));
        expect(find.text('取消全选'), findsOneWidget);
        expect(find.text('删除所选 (20) · 释放 200.00 MB'), findsOneWidget);

        await tester.tap(toggleFinder);
        await tester.pump();
        expect(find.text('全选'), findsOneWidget);
        expect(find.text('删除所选 (0) · 释放 0 B'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(downloadsReadCleanupConfirmButtonKey),
              )
              .onPressed,
          isNull,
        );

        // Tapping 全选 re-selects all candidates and re-enables confirm.
        await tester.tap(toggleFinder);
        await tester.pump();
        expect(find.text('取消全选'), findsOneWidget);
        expect(find.text('删除所选 (20) · 释放 200.00 MB'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(downloadsReadCleanupConfirmButtonKey),
              )
              .onPressed,
          isNotNull,
        );

        await tester.tap(find.byKey(downloadsReadCleanupCancelButtonKey));
        await _settle(tester, rounds: 6);
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'read cleanup button is disabled at zero read items and storage settings shortcut opens SettingsCategoryScreen(storage)',
      (tester) async {
        await tester.runAsync(() async {
          await initViewLogClean();
          await initAutoCleanConfig();
          await initAutoDeleteReadDownloads();
        });
        final items = <ComicDownloadDto>[
          _dto(id: 501, title: 'Unread Completed', pageCount: 30, pageDown: 30),
        ];

        await tester.pumpWidget(
          StyledToast(
            child: MaterialApp(
              home: DownloadsScreen(
                loadDownloadsForTest: () async => ComicDownloadsRes(
                  downloads: List<ComicDownloadDto>.of(items),
                ),
                loadDownloadSizesForTest: (ids) async => const <int, int>{
                  501: 20 * 1024 * 1024,
                },
                loadReadDownloadIdsForTest: (ids) async => const <int>{},
                downloadBusyForTest: ValueNotifier<bool>(false),
                downloadWaitingForWifiForTest: ValueNotifier<bool>(false),
              ),
            ),
          ),
        );
        await _settle(tester);

        final cleanupBtnFinder = find.byKey(downloadsReadCleanupButtonKey);
        expect(cleanupBtnFinder, findsOneWidget);
        expect(tester.widget<FilledButton>(cleanupBtnFinder).onPressed, isNull);

        await tester.tap(cleanupBtnFinder, warnIfMissed: false);
        await tester.pumpAndSettle();
        expect(find.byKey(downloadsReadCleanupSheetKey), findsNothing);

        final storageBtnFinder = find.byKey(downloadsStorageSettingsButtonKey);
        expect(storageBtnFinder, findsOneWidget);
        await tester.tap(storageBtnFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        final storageScreenFinder = find.byType(SettingsCategoryScreen);
        expect(storageScreenFinder, findsOneWidget);
        expect(
          tester.widget<SettingsCategoryScreen>(storageScreenFinder).category,
          SettingsCategory.storage,
        );
      },
    );
  });

  group('SettingsScreen 存储与同步 offline storage and opt-in auto-delete', () {
    Future<void> initSettingsConfigs() async {
      resetLoginStateForTest();
      await initVersion();
      await initTheme();
      await initHost();
      await initPagerColumnCount();
      await initPagerControllerMode();
      await initPagerViewMode();
      await initContentConvert();
      await initNoReaderAnime();
      await initVolumeController();
      await initFullScreenPageNumber();
      await initShowViewedMark();
      await initAppOrientation();
      await initViewLogClean();
      await initAutoCleanConfig();
      await initAutoDeleteReadDownloads();
    }

    testWidgets(
      'shows separate image_cache and offline download sizes and requires confirmation to enable auto-delete',
      (tester) async {
        await tester.runAsync(() async {
          await initSettingsConfigs();

          // Populate distinct sizes in image_cache vs downloads.
          final imageCacheDir = Directory(p.join(dataDir.path, 'image_cache'));
          await imageCacheDir.create(recursive: true);
          await File(
            p.join(imageCacheDir.path, 'cached.jpg'),
          ).writeAsBytes(List<int>.filled(2 * 1024 * 1024, 1));
          await _writeComicBytes(501, 5 * 1024 * 1024);
        });

        await tester.pumpWidget(
          StyledToast(child: const MaterialApp(home: SettingsScreen())),
        );
        await _settle(tester);

        await tester.tap(find.byKey(settingsCategoryStorageKey));
        await _settle(tester, rounds: 8);

        final scrollable = find.descendant(
          of: find.byType(SettingsCategoryScreen),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.text('清理图片缓存'),
          200,
          scrollable: scrollable,
        );
        await _settle(tester, rounds: 8);

        // Separate storage readouts for image_cache (2.00 MB) and offline downloads (5.00 MB).
        expect(find.text('清理图片缓存'), findsOneWidget);
        expect(find.text('当前缓存：2.00 MB'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.byKey(offlineDownloadStorageTileKey),
          -150,
          scrollable: scrollable,
        );
        await _settle(tester, rounds: 8);

        expect(find.byKey(offlineDownloadStorageTileKey), findsOneWidget);
        expect(find.text('离线下载占用'), findsOneWidget);
        expect(find.text('当前占用：5.00 MB（独立于图片缓存，点击管理）'), findsOneWidget);

        await tester.scrollUntilVisible(
          find.byKey(autoDeleteReadDownloadsSettingKey),
          150,
          scrollable: scrollable,
        );
        await _settle(tester, rounds: 8);

        // Opt-in auto-delete defaults to OFF.
        final switchFinder = find.byKey(autoDeleteReadDownloadsSettingKey);
        expect(switchFinder, findsOneWidget);
        expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);

        // Tap switch -> confirmation dialog appears; cancelling keeps it OFF.
        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        expect(find.text('开启已读下载自动清理'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);
        expect(autoDeleteReadDownloads, isFalse);

        // Tap switch again and confirm -> turns ON and persists.
        await tester.tap(switchFinder);
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await _settle(tester, rounds: 6);
        expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);
        expect(autoDeleteReadDownloads, isTrue);
        final persisted = await tester.runAsync(
          () => readProperty(
            downloads_backend.autoDeleteReadDownloadsPropertyKey,
          ),
        );
        expect(persisted, 'true');
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );
  });
}
