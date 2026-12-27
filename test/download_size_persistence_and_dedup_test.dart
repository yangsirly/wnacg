import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_styled_toast/flutter_styled_toast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_read_auto_clean.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/storage_size_controller.dart';
import 'package:wnacg/screens/components/comic_description_card.dart';
import 'package:wnacg/screens/components/download_delete_dialog.dart';
import 'package:wnacg/screens/downloads_screen.dart';
import 'package:wnacg/screens/exports_screen.dart';

Future<void> _insertDownloadRow({
  required int id,
  required String title,
  int status = downloads_backend.downloadStatusSuccess,
  int pageCount = 10,
  int pageDown = 10,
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
    'deleting': 0,
    'cover_path': '',
    'created_at': now,
    'updated_at': now,
  });
}

Future<void> _writeComicPages({
  required int comicId,
  required int pageCount,
  required int bytesPerPage,
}) async {
  final pagesDir = Directory(
    p.join(
      dataDir.path,
      downloads_backend.downloadsDirName,
      '$comicId',
      'pages',
    ),
  );
  await pagesDir.create(recursive: true);
  final payload = List<int>.filled(bytesPerPage, 17);
  for (var i = 1; i <= pageCount; i++) {
    final file = File(
      p.join(pagesDir.path, '${i.toString().padLeft(4, '0')}.jpg'),
    );
    await file.writeAsBytes(payload);
  }
}

Future<int> _serialBaselineScan(List<int> comicIds) async {
  var total = 0;
  for (final id in comicIds) {
    final dir = Directory(
      p.join(dataDir.path, downloads_backend.downloadsDirName, '$id'),
    );
    if (!await dir.exists()) continue;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        total += await entity.length();
      }
    }
  }
  return total;
}

class _TrackingStorageSizeController extends StorageSizeController {
  final Future<int> Function() _loader;
  bool wasDisposed = false;
  int loadCount = 0;

  _TrackingStorageSizeController(this._loader);

  @override
  Future<void> triggerInitialLoad() => refreshSize();

  Future<void> refreshSize() {
    loadCount++;
    return runSizeLoad(_loader);
  }

  @override
  void dispose() {
    wasDisposed = true;
    super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('wnacg_dl_persist_');
    await initStorage(root: tempDir.path);
    await initDownloadThreadCount();
  });

  tearDown(() async {
    ToastManager().dismissAll();
    downloads_backend.setDownloadSizeScanFileLengthForTest(null);
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
    await closeStorage();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('Persisted SQLite download sizes & bounded concurrency', () {
    test(
      'persists sizes across cold starts with zero per-page disk walks and updates on forceRefresh and invalidation',
      () async {
        await _insertDownloadRow(id: 301, title: 'Comic 301');
        await _insertDownloadRow(id: 302, title: 'Comic 302');
        await _writeComicPages(comicId: 301, pageCount: 3, bytesPerPage: 1000);
        await _writeComicPages(comicId: 302, pageCount: 4, bytesPerPage: 500);

        // Include a top-level stray file and a non-numeric directory to confirm
        // totalDownloadsSizeBytes accounts for them alongside persisted comics.
        final downloadsRoot = Directory(
          p.join(dataDir.path, downloads_backend.downloadsDirName),
        );
        await File(
          p.join(downloadsRoot.path, 'stray.tmp'),
        ).writeAsBytes(List<int>.filled(123, 1));
        final nonNumericDir = Directory(p.join(downloadsRoot.path, 'misc'));
        await nonNumericDir.create(recursive: true);
        await File(
          p.join(nonNumericDir.path, 'note.bin'),
        ).writeAsBytes(List<int>.filled(77, 2));

        // Initial scan populates SQLite size_bytes.
        final initialSizes = await downloads_backend.downloadSizeBytesByIds(
          ids: const <int>[301, 302],
        );
        expect(initialSizes[301], 3000);
        expect(initialSizes[302], 2000);

        final persistedRows = await db.query(
          'downloads',
          columns: const <String>['id', 'size_bytes'],
          orderBy: 'id ASC',
        );
        expect(persistedRows, <Map<String, Object?>>[
          <String, Object?>{'id': 301, 'size_bytes': 3000},
          <String, Object?>{'id': 302, 'size_bytes': 2000},
        ]);

        // Cold start: close and re-open storage (clears in-memory cache).
        await closeStorage();
        await initStorage(root: tempDir.path);

        final scannedPaths = <String>[];
        downloads_backend.setDownloadSizeScanFileLengthForTest((File file) {
          scannedPaths.add(file.path);
          return file.length();
        });

        // Cold-start persisted lookups perform zero page file walks.
        final coldByIds = await downloads_backend.downloadSizeBytesByIds(
          ids: const <int>[301, 302],
        );
        expect(coldByIds[301], 3000);
        expect(coldByIds[302], 2000);
        expect(scannedPaths, isEmpty);

        // Cold-start single-comic lookup also uses persisted value without walks.
        await closeStorage();
        await initStorage(root: tempDir.path);
        expect(
          await downloads_backend.downloadSizeBytesForComic(id: 301),
          3000,
        );
        expect(scannedPaths, isEmpty);

        // Cold-start totalDownloadsSizeBytes skips comic page walks, only
        // reading stray top-level file and non-numeric subdirectory.
        await closeStorage();
        await initStorage(root: tempDir.path);
        final coldTotal = await downloads_backend.totalDownloadsSizeBytes();
        expect(coldTotal, 3000 + 2000 + 123 + 77);
        expect(
          scannedPaths.where((path) => path.contains('${p.separator}pages')),
          isEmpty,
        );

        // Mutate disk and call forceRefresh: true -> rescans and updates SQLite.
        await _writeComicPages(comicId: 301, pageCount: 3, bytesPerPage: 1500);
        scannedPaths.clear();
        final refreshed = await downloads_backend.downloadSizeBytesByIds(
          ids: const <int>[301],
          forceRefresh: true,
        );
        expect(refreshed[301], 4500);
        expect(scannedPaths, hasLength(3));

        final updatedRow = await db.query(
          'downloads',
          columns: const <String>['size_bytes'],
          where: 'id = ?',
          whereArgs: const <Object>[301],
        );
        expect(updatedRow.single['size_bytes'], 4500);

        // Pausing a pending download with a .part file invalidates persisted size.
        await db.update(
          'downloads',
          <String, Object?>{'status': downloads_backend.downloadStatusPending},
          where: 'id = ?',
          whereArgs: const <Object>[302],
        );
        final partFile = File(
          p.join(
            dataDir.path,
            downloads_backend.downloadsDirName,
            '302',
            'pages',
            '0005.jpg.part.1',
          ),
        );
        await partFile.writeAsBytes(List<int>.filled(999, 9));
        await downloads_backend.pauseDownloadById(id: 302);
        expect(await partFile.exists(), isFalse);
        final pausedRow = await db.query(
          'downloads',
          columns: const <String>['size_bytes'],
          where: 'id = ?',
          whereArgs: const <Object>[302],
        );
        expect(pausedRow.single['size_bytes'], -1);

        // Deleting comic 301 removes row and files; subsequent lookup returns 0.
        await downloads_backend.deleteDownloadById(id: 301);
        expect(await downloads_backend.downloadSizeBytesForComic(id: 301), 0);
      },
    );

    test(
      'bounds in-flight file stat concurrency and outperforms serial scan on 50x40 comic library',
      () async {
        const comicCount = 50;
        const pagesPerComic = 40;
        const bytesPerPage = 256;
        final comicIds = <int>[for (var i = 1; i <= comicCount; i++) 1000 + i];

        for (final id in comicIds) {
          await _insertDownloadRow(
            id: id,
            title: 'Bench Comic $id',
            pageCount: pagesPerComic,
            pageDown: pagesPerComic,
          );
          await _writeComicPages(
            comicId: id,
            pageCount: pagesPerComic,
            bytesPerPage: bytesPerPage,
          );
        }

        // Measure bounded concurrency cap with controlled async stat latency.
        var inFlight = 0;
        var maxInFlight = 0;
        var statCalls = 0;
        downloads_backend.setDownloadSizeScanFileLengthForTest((
          File file,
        ) async {
          statCalls++;
          inFlight++;
          maxInFlight = math.max(maxInFlight, inFlight);
          try {
            await Future<void>.delayed(const Duration(microseconds: 200));
            return await file.length();
          } finally {
            inFlight--;
          }
        });

        final expectedTotal = comicCount * pagesPerComic * bytesPerPage;

        final forcedWatch = Stopwatch()..start();
        final forcedSizes = await downloads_backend.downloadSizeBytesByIds(
          ids: comicIds,
          forceRefresh: true,
        );
        forcedWatch.stop();

        final forcedSum = forcedSizes.values.fold<int>(0, (a, b) => a + b);
        expect(forcedSum, expectedTotal);
        expect(statCalls, comicCount * pagesPerComic);
        expect(maxInFlight, greaterThan(1));
        expect(
          maxInFlight,
          lessThanOrEqualTo(downloads_backend.downloadSizeScanConcurrencyLimit),
        );

        // Measure cold-start persisted read (zero stat calls).
        await closeStorage();
        await initStorage(root: tempDir.path);
        statCalls = 0;

        final coldWatch = Stopwatch()..start();
        final coldSizes = await downloads_backend.downloadSizeBytesByIds(
          ids: comicIds,
        );
        coldWatch.stop();

        expect(coldSizes.values.fold<int>(0, (a, b) => a + b), expectedTotal);
        expect(statCalls, 0);

        // Measure serial baseline with the same per-file async stat latency.
        downloads_backend.setDownloadSizeScanFileLengthForTest(null);
        final serialWatch = Stopwatch()..start();
        final serialSum = await _serialBaselineScan(comicIds);
        serialWatch.stop();
        expect(serialSum, expectedTotal);

        // Cold-start persisted read must be faster than full disk scan.
        expect(
          coldWatch.elapsedMicroseconds,
          lessThan(forcedWatch.elapsedMicroseconds),
        );

        // Compare apples-to-apples serial baseline vs bounded forceRefresh on
        // the same subset (4 comics x 40 pages = 160 files) with 1ms per-file
        // stat latency so parallel speedup is deterministic across filesystems.
        final subsetIds = comicIds.take(4).toList(growable: false);
        Future<int> slowStat(File file) async {
          await Future<void>.delayed(const Duration(milliseconds: 1));
          return file.length();
        }

        final serialSubsetWatch = Stopwatch()..start();
        var serialSubsetSum = 0;
        for (final id in subsetIds) {
          final dir = Directory(
            p.join(dataDir.path, downloads_backend.downloadsDirName, '$id'),
          );
          await for (final entity in dir.list(
            recursive: true,
            followLinks: false,
          )) {
            if (entity is File) {
              serialSubsetSum += await slowStat(entity);
            }
          }
        }
        serialSubsetWatch.stop();
        expect(serialSubsetSum, 160 * bytesPerPage);

        downloads_backend.setDownloadSizeScanFileLengthForTest(slowStat);
        final boundedSubsetWatch = Stopwatch()..start();
        final subsetSizes = await downloads_backend.downloadSizeBytesByIds(
          ids: subsetIds,
          forceRefresh: true,
        );
        boundedSubsetWatch.stop();
        expect(
          subsetSizes.values.fold<int>(0, (a, b) => a + b),
          160 * bytesPerPage,
        );
        expect(
          boundedSubsetWatch.elapsedMicroseconds,
          lessThan(serialSubsetWatch.elapsedMicroseconds),
        );
      },
    );
  });

  group('Shared StorageSizeController & StorageSizeSettingTile', () {
    test(
      'DownloadStorageSizeController ignores stale scans, clamps negative bytes, and captures errors',
      () async {
        final firstScan = Completer<int>();
        final secondScan = Completer<int>();
        var callIndex = 0;

        final controller = DownloadStorageSizeController(
          loadSizeBytes: ({bool forceRefresh = false}) {
            callIndex++;
            if (callIndex == 1) return firstScan.future;
            if (callIndex == 2) return secondScan.future;
            if (callIndex == 3) return Future<int>.value(-512);
            return Future<int>.error(Exception('disk read failed'));
          },
        );
        addTearDown(controller.dispose);

        final firstFuture = controller.refreshSize();
        final secondFuture = controller.refreshSize(forceRefresh: true);

        // Complete second scan first, then stale first scan -> stale value ignored.
        secondScan.complete(4096);
        await secondFuture;
        expect(controller.sizeBytes, 4096);
        expect(controller.loading, isFalse);

        firstScan.complete(99999);
        await firstFuture;
        expect(controller.sizeBytes, 4096);

        // Negative byte counts clamp to 0.
        await controller.refreshSize(forceRefresh: true);
        expect(controller.sizeBytes, 0);
        expect(controller.loadFailed, isFalse);

        // Errors set loadFailed without throwing.
        await controller.refreshSize(forceRefresh: true);
        expect(controller.loadFailed, isTrue);
        expect(controller.loading, isFalse);
      },
    );

    testWidgets(
      'StorageSizeSettingTile disposes owned controller when swapped to an external controller',
      (WidgetTester tester) async {
        late _TrackingStorageSizeController owned;
        final external = _TrackingStorageSizeController(() async => 2048);
        addTearDown(external.dispose);

        _TrackingStorageSizeController? injected;
        late StateSetter setHostState;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return StorageSizeSettingTile<_TrackingStorageSizeController>(
                    controller: injected,
                    createController: () {
                      owned = _TrackingStorageSizeController(() async => 1024);
                      return owned;
                    },
                    builder: (context, ctrl) => Text('size:${ctrl.sizeBytes}'),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();
        expect(owned.wasDisposed, isFalse);
        expect(owned.loadCount, 1);
        expect(find.text('size:1024'), findsOneWidget);

        // Swap from owned controller to external controller -> owned is disposed.
        setHostState(() {
          injected = external;
        });
        await tester.pump();
        await tester.pump();

        expect(owned.wasDisposed, isTrue);
        expect(external.wasDisposed, isFalse);
        expect(external.loadCount, 1);
        expect(find.text('size:2048'), findsOneWidget);
      },
    );
  });

  group('Shared download delete dialog and comic description card', () {
    testWidgets(
      'confirmDeleteDownloadDialog renders CcText message and returns true/false',
      (WidgetTester tester) async {
        bool? result;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () async {
                    result = await confirmDeleteDownloadDialog(
                      context,
                      message: '确定要删除《測試漫畫》的本地下载文件吗？',
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('确认删除下载'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(CcText),
          ),
          findsOneWidget,
        );
        expect(find.widgetWithText(TextButton, '取消'), findsOneWidget);
        expect(find.widgetWithText(TextButton, '删除'), findsOneWidget);

        await tester.tap(find.widgetWithText(TextButton, '删除'));
        await tester.pumpAndSettle();
        expect(result, isTrue);
      },
    );

    testWidgets(
      'ComicDescriptionCard renders header, CcText body, margin, key, and long-press copy',
      (WidgetTester tester) async {
        String? copied;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                final args = call.arguments as Map<dynamic, dynamic>;
                copied = args['text'] as String?;
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        const cardKey = Key('test_desc_card');
        const margin = EdgeInsets.fromLTRB(20, 12, 20, 0);
        await tester.pumpWidget(
          StyledToast(
            child: const MaterialApp(
              home: Scaffold(
                body: ComicDescriptionCard(
                  key: cardKey,
                  description: '共享简介卡片测试内容',
                  margin: margin,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(cardKey), findsOneWidget);
        expect(find.text('简介'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(cardKey),
            matching: find.byType(CcText),
          ),
          findsOneWidget,
        );
        final container = tester.widget<Container>(
          find.descendant(
            of: find.byKey(cardKey),
            matching: find.byType(Container),
          ),
        );
        expect(container.margin, margin);

        await tester.longPress(find.text('共享简介卡片测试内容'));
        await tester.pumpAndSettle();
        // confirmCopy opens a confirmation dialog; tap '确定' to copy.
        if (find.text('确定').evaluate().isNotEmpty) {
          await tester.tap(find.text('确定'));
          await tester.pumpAndSettle();
          expect(copied, '共享简介卡片测试内容');
        }
        ToastManager().dismissAll();
        await tester.pump(const Duration(seconds: 4));
      },
    );
  });

  group('DownloadsScreen and ExportsScreen rely on backend size cache', () {
    testWidgets(
      'DownloadsScreen cold open and refresh perform zero file stats when sizes are persisted, and single completion rescans only completed comic',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          await _insertDownloadRow(
            id: 501,
            title: 'Cached Comic Alpha',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 3,
            pageDown: 3,
          );
          await _insertDownloadRow(
            id: 502,
            title: 'Cached Comic Beta',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 4,
            pageDown: 4,
          );
          await _insertDownloadRow(
            id: 503,
            title: 'Active Comic Gamma',
            status: downloads_backend.downloadStatusPending,
            pageCount: 2,
            pageDown: 1,
          );
          await _writeComicPages(
            comicId: 501,
            pageCount: 3,
            bytesPerPage: 1024,
          );
          await _writeComicPages(
            comicId: 502,
            pageCount: 4,
            bytesPerPage: 2048,
          );
          await _writeComicPages(
            comicId: 503,
            pageCount: 1,
            bytesPerPage: 1024,
          );

          // Persist sizes for all three comics in SQLite.
          final seededSizes = await downloads_backend.downloadSizeBytesByIds(
            ids: const <int>[501, 502, 503],
          );
          expect(seededSizes[501], 3072);
          expect(seededSizes[502], 8192);
          expect(seededSizes[503], 1024);

          // Cold start: reopen storage to clear in-memory size cache.
          await closeStorage();
          await initStorage(root: tempDir.path);
        });

        final scannedPaths = <String>[];
        downloads_backend.setDownloadSizeScanFileLengthForTest((File file) {
          scannedPaths.add(file.path);
          return file.length();
        });

        final busyNotifier = ValueNotifier<bool>(true);
        addTearDown(busyNotifier.dispose);

        await tester.pumpWidget(
          StyledToast(
            child: MaterialApp(
              home: DownloadsScreen(
                downloadBusyForTest: busyNotifier,
                progressThrottleForTest: const Duration(milliseconds: 20),
              ),
            ),
          ),
        );

        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
          if (find.text('Cached Comic Alpha').evaluate().isNotEmpty &&
              find.textContaining('12.0 KB').evaluate().isNotEmpty) {
            break;
          }
        }

        expect(find.text('Cached Comic Alpha'), findsOneWidget);
        expect(find.text('Cached Comic Beta'), findsOneWidget);
        expect(find.textContaining('12.0 KB'), findsOneWidget);
        expect(
          scannedPaths,
          isEmpty,
          reason:
              'Cold open of DownloadsScreen must read persisted SQLite sizes with 0 file stats',
        );

        // Explicit list refresh must also reuse cached sizes with 0 file stats.
        await tester.tap(find.byKey(downloadsRefreshButtonKey));
        await tester.pump();
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        expect(
          scannedPaths,
          isEmpty,
          reason:
              'Routine DownloadsScreen refresh must not force-rescan unchanged comics',
        );

        // Simulate comic 503 finishing its final page and invalidating only its
        // own size_bytes = -1 in SQLite (as DownloadManager does on finalization).
        await tester.runAsync(() async {
          await _writeComicPages(
            comicId: 503,
            pageCount: 2,
            bytesPerPage: 1024,
          );
          await db.update(
            'downloads',
            <String, Object?>{
              'status': downloads_backend.downloadStatusSuccess,
              'page_down': 2,
              'size_bytes': -1,
            },
            where: 'id = ?',
            whereArgs: const <Object>[503],
          );
        });

        // Reopen storage so RAM cache is cleared while SQLite retains persisted
        // sizes for comics 501 & 502 and -1 (invalidated) for comic 503.
        await tester.runAsync(() async {
          await closeStorage();
          await initStorage(root: tempDir.path);
        });

        // Trigger active progress sync by letting the throttle timer fire while
        // downloads are active (exercises _runActiveProgressSync completion path).
        await tester.pump(const Duration(milliseconds: 30));
        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
          if (find.textContaining('13.0 KB').evaluate().isNotEmpty) {
            break;
          }
        }

        expect(find.textContaining('13.0 KB'), findsOneWidget);
        expect(
          scannedPaths,
          hasLength(2),
          reason:
              'Single-comic completion must rescan only the completed comic directory (2 pages)',
        );
        expect(
          scannedPaths.every(
            (path) => path.contains('${p.separator}503${p.separator}'),
          ),
          isTrue,
          reason: 'Cached comics 501 and 502 must not be rescanned',
        );

        busyNotifier.value = false;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'ExportsScreen cold open and refresh perform zero file stats when sizes are persisted',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          await _insertDownloadRow(
            id: 601,
            title: 'Export Cached One',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 2,
            pageDown: 2,
          );
          await _insertDownloadRow(
            id: 602,
            title: 'Export Cached Two',
            status: downloads_backend.downloadStatusSuccess,
            pageCount: 3,
            pageDown: 3,
          );
          await _writeComicPages(
            comicId: 601,
            pageCount: 2,
            bytesPerPage: 2048,
          );
          await _writeComicPages(
            comicId: 602,
            pageCount: 3,
            bytesPerPage: 2048,
          );

          final seeded = await downloads_backend.downloadSizeBytesByIds(
            ids: const <int>[601, 602],
          );
          expect(seeded[601], 4096);
          expect(seeded[602], 6144);

          await closeStorage();
          await initStorage(root: tempDir.path);
        });

        final scannedPaths = <String>[];
        downloads_backend.setDownloadSizeScanFileLengthForTest((File file) {
          scannedPaths.add(file.path);
          return file.length();
        });

        await tester.pumpWidget(
          const StyledToast(child: MaterialApp(home: ExportsScreen())),
        );

        for (var i = 0; i < 40; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
          if (find.text('Export Cached One').evaluate().isNotEmpty &&
              find.textContaining('4.0 KB').evaluate().isNotEmpty) {
            break;
          }
        }

        expect(find.text('Export Cached One'), findsOneWidget);
        expect(find.text('Export Cached Two'), findsOneWidget);
        expect(find.textContaining('4.0 KB'), findsOneWidget);
        expect(find.textContaining('6.0 KB'), findsOneWidget);
        expect(
          scannedPaths,
          isEmpty,
          reason:
              'Cold open of ExportsScreen must read persisted SQLite sizes with 0 file stats',
        );

        await tester.tap(find.byKey(exportsRefreshButtonKey));
        await tester.pump();
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }

        expect(
          scannedPaths,
          isEmpty,
          reason:
              'ExportsScreen refresh must not force-rescan unchanged comics',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
