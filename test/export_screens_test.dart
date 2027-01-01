import 'dart:async';
import 'dart:convert' show base64Decode, latin1, utf8;
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/export.dart'
    show
        ExportCancelToken,
        ExportCancelledException,
        ExportException,
        ExportProgress,
        ExportProgressCallback,
        cleanupOrphanExportTempFiles;
import 'package:wnacg/backend/export_path_policy.dart'
    show AndroidExportPermissionOutcome;
import 'package:wnacg/backend/saf_export.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/screens/exporting_screen.dart';
import 'package:wnacg/screens/exports_screen.dart';

// Standard 1x1 baseline RGB JPEG (SOF0 + EOI).
final Uint8List _sampleJpegBytes = Uint8List.fromList(
  base64Decode(
    '/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAP////////////////////////////////////////'
    '//////////////////////////////////////////////2wBDAf//////////////////////'
    '////////////////////////////////////////////////////////////////wAARCAABAA'
    'EDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAP/xAAUEAEAAAAAAAAAAAAAAAAAAAAA'
    '/8QAFAEBAAAAAAAAAAAAAAAAAAAAAP/EABQRAQAAAAAAAAAAAAAAAAAAAAD/2gAMAwEAAhEDEQ'
    'A/AJgA/9k=',
  ),
);

class _OfflineGuardHttpOverrides extends HttpOverrides {
  int blockedRequests = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    blockedRequests++;
    throw const SocketException('Network access is forbidden in widget tests.');
  }
}

class _FakeFilePicker extends FilePicker {
  _FakeFilePicker(this._onGetDirectoryPath);

  final Future<String?> Function() _onGetDirectoryPath;
  int callCount = 0;
  String? lastInitialDirectory;

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) {
    callCount++;
    lastInitialDirectory = initialDirectory;
    return _onGetDirectoryPath();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final offlineGuard = _OfflineGuardHttpOverrides();
  HttpOverrides? previousHttpOverrides;
  FilePicker? originalPicker;

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 10),
    String Function()? describeFailure,
  }) async {
    final sw = Stopwatch()..start();
    while (!predicate()) {
      await tester.pump(Duration.zero);
      if (predicate()) {
        break;
      }
      if (sw.elapsed >= timeout) {
        throw TimeoutException(
          describeFailure?.call() ??
              'Timed out waiting for export test condition.',
          timeout,
        );
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    await tester.pump(Duration.zero);
  }

  Directory createTempDirSync(String prefix) {
    final dir = Directory.systemTemp.createTempSync('wnacg_export_ui_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  Future<void> seedDownload({
    required int id,
    required String title,
    int status = 1,
    int pageCount = 1,
    int pageDown = 1,
    int deleting = 0,
    bool writePageFiles = true,
  }) async {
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
      'labels_json': '[]',
      'tags_json': '[]',
      'description': '',
      'created_at': 1000 + id,
      'updated_at': 1000 + id,
    });

    if (!writePageFiles) {
      return;
    }

    for (var i = 0; i < pageCount; i++) {
      final pageFile = File(p.join(dataDir.path, 'downloads', '$id', '$i.jpg'));
      await pageFile.parent.create(recursive: true);
      await pageFile.writeAsBytes(_sampleJpegBytes, flush: true);
      await db.insert('download_pages', <String, Object?>{
        'comic_id': id,
        'page_index': i,
        'width': 1,
        'height': 1,
        'format': 'jpg',
        'path': pageFile.path,
        'url': '',
        'caption': '',
        'status': 1,
      });
    }
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = offlineGuard;
    offlineGuard.blockedRequests = 0;
    try {
      originalPicker = FilePicker.platform;
    } catch (_) {
      originalPicker = null;
    }
  });

  tearDown(() async {
    debugExportIsAndroidOverride = null;
    debugExportAndroidSdkIntOverride = null;
    debugSafExportBridgeOverride = null;
    if (originalPicker != null) {
      FilePicker.platform = originalPicker!;
    }
    HttpOverrides.global = previousHttpOverrides;
    await closeStorage();
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup.
        }
      }
    }
    tempDirs.clear();
  });

  testWidgets(
    'ExportsScreen only lists completed non-deleting downloads and shows empty state',
    (WidgetTester tester) async {
      final storageRoot = createTempDirSync('filter_storage_');
      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
        await seedDownload(
          id: 101,
          title: 'Completed Ready Comic',
          status: 1,
          pageCount: 2,
          pageDown: 2,
          deleting: 0,
        );
        await seedDownload(
          id: 102,
          title: 'Still Downloading Comic',
          status: 0,
          pageCount: 4,
          pageDown: 2,
          deleting: 0,
          writePageFiles: false,
        );
        await seedDownload(
          id: 103,
          title: 'Failed Download Comic',
          status: 2,
          pageCount: 3,
          pageDown: 1,
          deleting: 0,
          writePageFiles: false,
        );
        await seedDownload(
          id: 104,
          title: 'Deleting Comic',
          status: 1,
          pageCount: 2,
          pageDown: 2,
          deleting: 1,
        );
        await seedDownload(
          id: 105,
          title: 'Incomplete Count Comic',
          status: 1,
          pageCount: 5,
          pageDown: 3,
          deleting: 0,
          writePageFiles: false,
        );
      });

      await tester.pumpWidget(const MaterialApp(home: ExportsScreen()));
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (find.text('Completed Ready Comic').evaluate().isNotEmpty) {
          break;
        }
      }

      expect(find.text('Completed Ready Comic'), findsOneWidget);
      expect(find.text('Still Downloading Comic'), findsNothing);
      expect(find.text('Failed Download Comic'), findsNothing);
      expect(find.text('Deleting Comic'), findsNothing);
      expect(find.text('Incomplete Count Comic'), findsNothing);

      // Select the completed comic and navigate to ExportingScreen.
      await tester.tap(find.text('Completed Ready Comic'));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.check));
      await tester.pumpAndSettle();

      expect(find.byType(ExportingScreen), findsOneWidget);
      expect(find.text('您一共选择了 1 部漫画'), findsOneWidget);
      expect(find.textContaining('将跳过没有下载的页面'), findsNothing);
      expect(find.textContaining('仅导出已完成下载的漫画'), findsOneWidget);
      expect(offlineGuard.blockedRequests, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 11));
    },
  );

  testWidgets(
    'ExportsScreen shows empty state when no downloads are completed',
    (WidgetTester tester) async {
      final storageRoot = createTempDirSync('empty_storage_');
      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
        await seedDownload(
          id: 110,
          title: 'Unfinished Comic',
          status: 0,
          pageCount: 3,
          pageDown: 1,
          writePageFiles: false,
        );
      });

      await tester.pumpWidget(const MaterialApp(home: ExportsScreen()));
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (find.text('暂无已完成下载的可导出漫画').evaluate().isNotEmpty) {
          break;
        }
      }

      expect(find.text('暂无已完成下载的可导出漫画'), findsOneWidget);
      expect(find.text('Unfinished Comic'), findsNothing);
      expect(offlineGuard.blockedRequests, 0);
    },
  );

  testWidgets(
    'ExportingScreen mid-export cancel button preserves completed book, cleans temp files, and allows back',
    (WidgetTester tester) async {
      final storageRoot = createTempDirSync('ui_cancel_storage_');
      final outDir = createTempDirSync('ui_cancel_out_');
      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
        await seedDownload(
          id: 201,
          title: 'Book One Done',
          pageCount: 1,
          pageDown: 1,
        );
        await seedDownload(
          id: 202,
          title: 'Book Two Long',
          pageCount: 12,
          pageDown: 12,
        );
      });

      final gate = Completer<String?>();
      FilePicker.platform = _FakeFilePicker(() => gate.future);

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const ExportingScreen(<int>[201, 202]),
                    ),
                  );
                },
                child: const Text('open_export'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_export'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('CBZ 漫画包'));
      await tester.pump();
      gate.complete(outDir.path);
      await tester.pump();

      expect(find.text('导出中...'), findsOneWidget);
      expect(find.text('取消导出'), findsOneWidget);

      // Advance until Book 1 has committed and Book 2 starts reporting progress.
      var reachedBook2 = false;
      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.textContaining('第 2 / 2 部').evaluate().isNotEmpty) {
          reachedBook2 = true;
          break;
        }
      }
      expect(
        reachedBook2,
        isTrue,
        reason:
            'Expected export to reach book 2; visible texts='
            '${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).toList()}; '
            'outDir=${outDir.listSync().map((e) => '${p.basename(e.path)}(${e is File ? e.lengthSync() : -1}B)').toList()}',
      );

      // Tap Cancel button mid-book 2.
      await tester.tap(find.text('取消导出'));
      await tester.pump();

      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('导出已取消').evaluate().isNotEmpty) {
          break;
        }
      }

      expect(find.text('导出已取消'), findsOneWidget);
      expect(find.textContaining('已保留 1 部已完成导出的漫画'), findsOneWidget);

      final outNames = outDir.listSync().map((e) => p.basename(e.path)).toList()
        ..sort();
      expect(outNames, equals(<String>['Book One Done.cbz']));

      final cbzBytes = File(
        p.join(outDir.path, 'Book One Done.cbz'),
      ).readAsBytesSync();
      final decoded = ZipDecoder().decodeBytes(cbzBytes, verify: true);
      final cbzEntries = decoded.files
          .where((f) => f.isFile)
          .map((f) => f.name)
          .toList();
      expect(cbzEntries, equals(<String>['0001.jpg', 'ComicInfo.xml']));

      // Back navigation works immediately once cancelled.
      await navKey.currentState!.maybePop();
      await tester.pumpAndSettle();
      expect(find.byType(ExportingScreen), findsNothing);
      expect(find.text('open_export'), findsOneWidget);
      expect(offlineGuard.blockedRequests, 0);
    },
  );

  testWidgets(
    'ExportingScreen back press while exporting cancels cleanly, cleans temp files, and pops once done',
    (WidgetTester tester) async {
      final storageRoot = createTempDirSync('ui_back_storage_');
      final outDir = createTempDirSync('ui_back_out_');
      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
        await seedDownload(
          id: 301,
          title: 'Single Book Back Cancel',
          pageCount: 15,
          pageDown: 15,
        );
      });

      final gate = Completer<String?>();
      FilePicker.platform = _FakeFilePicker(() => gate.future);

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const ExportingScreen(<int>[301]),
                    ),
                  );
                },
                child: const Text('open_export'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_export'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('PDF 文档'));
      await tester.pump();
      gate.complete(outDir.path);
      await tester.pump();

      expect(find.text('导出中...'), findsOneWidget);

      // Press Back while exporting: should NOT pop immediately mid-write,
      // should transition into cancelling state, clean up, and then auto-pop.
      await navKey.currentState!.maybePop();
      await tester.pump();
      expect(find.byType(ExportingScreen), findsOneWidget);
      expect(find.textContaining('正在取消导出'), findsOneWidget);

      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.byType(ExportingScreen).evaluate().isEmpty) {
          break;
        }
      }

      expect(find.byType(ExportingScreen), findsNothing);
      expect(find.text('open_export'), findsOneWidget);
      expect(outDir.listSync(), isEmpty);
      expect(offlineGuard.blockedRequests, 0);
    },
  );

  testWidgets(
    'ExportingScreen allows immediate back after picker cancel, completion, and error',
    (WidgetTester tester) async {
      final storageRoot = createTempDirSync('ui_states_storage_');
      final outDir = createTempDirSync('ui_states_out_');
      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
        await seedDownload(
          id: 401,
          title: 'Finish Flow Comic',
          pageCount: 1,
          pageDown: 1,
        );
      });

      final navKey = GlobalKey<NavigatorState>();
      Future<void> pushExporting(List<int> ids) async {
        navKey.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => ExportingScreen(ids)),
        );
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: const Scaffold(body: Text('home_root')),
        ),
      );

      // 1. Pre-start picker cancel -> stays idle, immediate back pops cleanly.
      FilePicker.platform = _FakeFilePicker(() async => null);
      await pushExporting(const <int>[401]);
      await tester.tap(find.text('ZIP 图片压缩包'));
      await tester.pump();
      expect(find.text('导出中...'), findsNothing);
      await navKey.currentState!.maybePop();
      await tester.pumpAndSettle();
      expect(find.byType(ExportingScreen), findsNothing);

      // 2. Normal completion -> transitions to 导出完成 and immediate back pops.
      FilePicker.platform = _FakeFilePicker(() async => outDir.path);
      await pushExporting(const <int>[401]);
      await tester.tap(find.text('CBZ 漫画包'));
      await tester.pump();
      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('导出完成').evaluate().isNotEmpty ||
            find.text('导出失败').evaluate().isNotEmpty) {
          break;
        }
      }
      expect(
        find.text('导出完成'),
        findsOneWidget,
        reason:
            'visible texts='
            '${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).toList()}',
      );
      await navKey.currentState!.maybePop();
      await tester.pumpAndSettle();
      expect(find.byType(ExportingScreen), findsNothing);

      // 3. Error state (missing comic ID) -> transitions to 导出失败 and back pops.
      await pushExporting(const <int>[999999]);
      await tester.tap(find.text('PDF 文档'));
      await tester.pump();
      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('导出失败').evaluate().isNotEmpty) {
          break;
        }
      }
      expect(find.text('导出失败'), findsOneWidget);
      await navKey.currentState!.maybePop();
      await tester.pumpAndSettle();
      expect(find.byType(ExportingScreen), findsNothing);
      expect(offlineGuard.blockedRequests, 0);
    },
  );

  testWidgets(
    'ExportingScreen maps PDF decode and compress failures without leaking raw exceptions or paths',
    (WidgetTester tester) async {
      const expectedImageErrorBase =
          '导出过程中发现图片格式异常或损坏，无法完成转换。所选文件夹中可能已有部分文件，请先核对。';
      final compressMsg = formatExportError(
        const ExportException(
          'Failed to compress image for comic 99 page 2.',
          'RAW_ZLIB_SECRET',
        ),
      );
      expect(compressMsg, contains(expectedImageErrorBase));
      expect(compressMsg, contains('漫画 #99 第 3 页'));
      expect(compressMsg, isNot(contains('RAW_ZLIB_SECRET')));
      expect(compressMsg, isNot(contains('ExportException')));

      final fsMsg = formatExportError(
        const FileSystemException('Access denied', r'C:\secret\folder\a.pdf'),
      );
      expect(fsMsg, contains('写入导出文件失败'));
      expect(fsMsg, isNot(contains(r'C:\secret')));
      expect(fsMsg, isNot(contains('Access denied')));

      final unknownMsg = formatExportError(StateError('RAW_STATE_ERR'));
      expect(unknownMsg, contains('未能完成导出'));
      expect(unknownMsg, isNot(contains('RAW_STATE_ERR')));
      expect(unknownMsg, isNot(contains('StateError')));

      final storageRoot = createTempDirSync('ui_corrupt_storage_');
      final outDir = createTempDirSync('ui_corrupt_out_');
      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
        await seedDownload(
          id: 501,
          title: 'Corrupt Page Comic',
          pageCount: 1,
          pageDown: 1,
          writePageFiles: false,
        );
        final corruptFile = File(
          p.join(dataDir.path, 'downloads', '501', '0.bin'),
        );
        await corruptFile.parent.create(recursive: true);
        await corruptFile.writeAsBytes(
          utf8.encode('not-a-valid-image-payload'),
          flush: true,
        );
        await db.insert('download_pages', <String, Object?>{
          'comic_id': 501,
          'page_index': 0,
          'width': 1,
          'height': 1,
          'format': 'bin',
          'path': corruptFile.path,
          'url': '',
          'caption': '',
          'status': 1,
        });
      });

      FilePicker.platform = _FakeFilePicker(() async => outDir.path);
      await tester.pumpWidget(
        const MaterialApp(home: ExportingScreen(<int>[501])),
      );
      await tester.tap(find.text('PDF 文档'));
      await tester.pump();

      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('导出失败').evaluate().isNotEmpty) {
          break;
        }
      }

      expect(find.text('导出失败'), findsOneWidget);
      expect(find.textContaining(expectedImageErrorBase), findsOneWidget);
      expect(find.textContaining('漫画 #501 第 1 页'), findsOneWidget);
      expect(find.textContaining('ExportException'), findsNothing);
      expect(find.textContaining('Failed to decode'), findsNothing);
      expect(find.textContaining('Failed to compress'), findsNothing);
      expect(find.textContaining(outDir.path), findsNothing);
      expect(find.textContaining(dataDir.path), findsNothing);
      expect(offlineGuard.blockedRequests, 0);
    },
  );

  testWidgets(
    'ExportingScreen rejects an unsafe picked folder before exporting anything',
    (WidgetTester tester) async {
      final storageRoot = createTempDirSync('ui_unsafe_folder_storage_');
      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
        await seedDownload(
          id: 451,
          title: 'Unsafe Folder Comic',
          pageCount: 1,
          pageDown: 1,
        );
      });

      var pickerCalls = 0;
      FilePicker.platform = _FakeFilePicker(() async {
        pickerCalls++;
        return 'relative_export_dir';
      });

      await tester.pumpWidget(
        const MaterialApp(home: ExportingScreen(<int>[451])),
      );
      await tester.tap(find.text('PDF 文档'));
      await tester.pump();
      await tester.pump();

      expect(pickerCalls, 1);
      expect(find.text('所选位置无效，请重新选择导出文件夹'), findsOneWidget);
      expect(find.text('导出中...'), findsNothing);
      expect(find.text('导出失败'), findsNothing);
      expect(Directory('relative_export_dir').existsSync(), isFalse);

      // Let the toast finish so no timers stay pending.
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
      expect(offlineGuard.blockedRequests, 0);
    },
  );

  testWidgets(
    'ExportingScreen shows pending-cleanup cancel message and preserves completed book when temp deletion is blocked',
    (WidgetTester tester) async {
      final storageRoot = createTempDirSync('ui_pending_cleanup_storage_');
      final outDir = createTempDirSync('ui_pending_cleanup_out_');
      late String canonicalOutDir;
      late String canonicalGatePagePath;

      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
        await seedDownload(
          id: 502,
          title: 'Partial Completed Book',
          pageCount: 1,
          pageDown: 1,
        );
        await seedDownload(
          id: 503,
          title: 'Pending Cleanup Cancel',
          pageCount: 2,
          pageDown: 2,
        );
        canonicalOutDir = p.normalize(await outDir.resolveSymbolicLinks());
        final gatePageFile = File(
          p.join(dataDir.path, 'downloads', '503', '0.jpg'),
        );
        canonicalGatePagePath = p.normalize(
          await gatePageFile.resolveSymbolicLinks(),
        );
      });

      final pickerGate = Completer<String?>();
      FilePicker.platform = _FakeFilePicker(() => pickerGate.future);

      final book2TempOpened = Completer<File>();
      final book2Page0Reading = Completer<void>();
      final allowBook2Page0Read = Completer<void>();
      final tempDeleteAttempted = Completer<void>();
      var blockTempDelete = false;
      var markedReadOnly = false;
      File? capturedTempFile;

      final previousIoOverrides = IOOverrides.current;
      IOOverrides.global = _ControlledExportIOOverrides(
        onCreateFile: (File realFile) {
          final normalized = p.normalize(realFile.path);
          if (p.equals(normalized, canonicalGatePagePath)) {
            return _ControlledFile(
              realFile,
              onBeforeReadAsBytes: (_) async {
                if (!book2Page0Reading.isCompleted) {
                  book2Page0Reading.complete();
                }
                await allowBook2Page0Read.future;
              },
            );
          }
          if (p.equals(p.dirname(normalized), canonicalOutDir) &&
              p.basename(normalized).startsWith('.wnacg_export_503_') &&
              normalized.endsWith('.tmp')) {
            return _ControlledFile(
              realFile,
              onOpenCompleted: (File file, FileMode mode) {
                if (mode == FileMode.write && !book2TempOpened.isCompleted) {
                  book2TempOpened.complete(file);
                }
              },
              onBeforeDelete: (_) {
                if (!tempDeleteAttempted.isCompleted) {
                  tempDeleteAttempted.complete();
                }
              },
              shouldBlockDelete: Platform.isWindows
                  ? null
                  : (_) => blockTempDelete,
            );
          }
          return realFile;
        },
      );

      try {
        await tester.pumpWidget(
          const MaterialApp(home: ExportingScreen(<int>[502, 503])),
        );
        await tester.tap(find.text('PDF 文档'));
        await tester.pump();
        pickerGate.complete(outDir.path);
        await tester.pump();

        // Wait deterministically for Book 2 page 0 read (Book 1 is already
        // committed and Book 2's temp file is already open with PDF header).
        // Drive the fake-async clock (Duration.zero) alongside real I/O turns
        // because exportToDir runs in the widget test's FakeAsync zone and
        // yields via Future<void>.delayed(Duration.zero) between pages.
        await pumpUntil(
          tester,
          () => book2Page0Reading.isCompleted,
          describeFailure: () =>
              'Timed out waiting for book 2 page 0 read; visible texts='
              '${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).toList()}',
        );

        expect(book2TempOpened.isCompleted, isTrue);
        capturedTempFile = await book2TempOpened.future;
        final preservedPdf = File(
          p.join(outDir.path, 'Partial Completed Book.pdf'),
        );
        expect(preservedPdf.existsSync(), isTrue);
        expect(find.textContaining('第 2 / 2 部'), findsOneWidget);

        if (Platform.isWindows) {
          final attrResult = Process.runSync('attrib', <String>[
            '+R',
            capturedTempFile.path,
          ]);
          expect(attrResult.exitCode, 0);
          markedReadOnly = true;
        } else {
          blockTempDelete = true;
        }

        await tester.tap(find.text('取消导出'));
        await tester.pump();
        expect(find.textContaining('正在取消导出'), findsOneWidget);

        allowBook2Page0Read.complete();

        await pumpUntil(
          tester,
          () => tempDeleteAttempted.isCompleted,
          describeFailure: () =>
              'Timed out waiting for blocked temp deletion attempt; visible texts='
              '${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).toList()}',
        );
        for (var i = 0; i < 60; i++) {
          await tester.pump(Duration.zero);
          if (find.text('导出已取消').evaluate().isNotEmpty ||
              find.text('导出失败').evaluate().isNotEmpty ||
              find.text('导出完成').evaluate().isNotEmpty) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
        }

        expect(
          find.text('导出已取消'),
          findsOneWidget,
          reason:
              'visible texts=${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).toList()}',
        );
        expect(
          find.text('部分未完成的临时文件当前被占用，将在下次导出时自动清理，已保留 1 部已完成导出的漫画'),
          findsOneWidget,
        );
        expect(find.textContaining('已清理未完成的临时文件'), findsNothing);
        expect(find.textContaining('ExportCancelledException'), findsNothing);
        expect(find.textContaining(outDir.path), findsNothing);

        // Partial export book 1 stays intact while book 2 temp and lock remain.
        final pdfText = latin1.decode(preservedPdf.readAsBytesSync());
        expect(pdfText.startsWith('%PDF-1.4\n'), isTrue);
        expect(pdfText.endsWith('%%EOF\n'), isTrue);
        expect(capturedTempFile.existsSync(), isTrue);
        final lockDir = Directory(p.join(dataDir.path, '.export_locks'));
        expect(lockDir.existsSync(), isTrue);
        expect(lockDir.listSync(), hasLength(1));

        // Cleanup while still blocked returns 0 and keeps temp, lock, and book 1.
        final blockedCleanup = await tester.runAsync(
          cleanupOrphanExportTempFiles,
        );
        expect(blockedCleanup, 0);
        expect(capturedTempFile.existsSync(), isTrue);
        expect(lockDir.listSync(), hasLength(1));
        expect(preservedPdf.existsSync(), isTrue);

        if (Platform.isWindows) {
          final clearResult = Process.runSync('attrib', <String>[
            '-R',
            capturedTempFile.path,
          ]);
          expect(clearResult.exitCode, 0);
          markedReadOnly = false;
        } else {
          blockTempDelete = false;
        }

        final cleaned = await tester.runAsync(cleanupOrphanExportTempFiles);
        expect(cleaned, 1);
        expect(capturedTempFile.existsSync(), isFalse);
        expect(lockDir.listSync(), isEmpty);
        expect(preservedPdf.existsSync(), isTrue);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        blockTempDelete = false;
        if (markedReadOnly && capturedTempFile != null) {
          Process.runSync('attrib', <String>['-R', capturedTempFile.path]);
          markedReadOnly = false;
        }
        if (!pickerGate.isCompleted) {
          pickerGate.complete(null);
        }
        if (!allowBook2Page0Read.isCompleted) {
          allowBook2Page0Read.complete();
        }
        IOOverrides.global = previousIoOverrides;
      }
    },
  );

  testWidgets(
    'ExportingScreen renders clear format cards, determinate progress, completion summary with copy path, and error recovery actions',
    (WidgetTester tester) async {
      final storageRoot = createTempDirSync('ui_redesign_storage_');
      final outDir1 = createTempDirSync('ui_redesign_out1_');
      final outDir2 = createTempDirSync('ui_redesign_out2_');
      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
        await seedDownload(
          id: 601,
          title: 'Redesigned Export Comic',
          pageCount: 2,
          pageDown: 2,
        );
      });

      final navKey = GlobalKey<NavigatorState>();
      var pickerCalls = 0;
      String? nextPickedPath = outDir1.path;
      FilePicker.platform = _FakeFilePicker(() async {
        pickerCalls++;
        return nextPickedPath;
      });

      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments as Map<dynamic, dynamic>;
              copiedText = args['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => const ExportingScreen(<int>[601]),
                    ),
                  );
                },
                child: const Text('open_redesign'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_redesign'));
      await tester.pumpAndSettle();

      // Clear Material format cards replace raw glob labels.
      expect(find.byKey(exportingZipFormatCardKey), findsOneWidget);
      expect(find.byKey(exportingCbzFormatCardKey), findsOneWidget);
      expect(find.byKey(exportingPdfFormatCardKey), findsOneWidget);
      expect(find.text('ZIP 图片压缩包'), findsOneWidget);
      expect(find.text('CBZ 漫画包'), findsOneWidget);
      expect(find.text('PDF 文档'), findsOneWidget);
      expect(find.textContaining('导出到*.'), findsNothing);

      // Start CBZ export and verify determinate progress indicator appears.
      await tester.tap(find.byKey(exportingCbzFormatCardKey));
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('导出完成').evaluate().isNotEmpty) {
          break;
        }
      }

      expect(find.text('导出完成'), findsOneWidget);
      expect(find.textContaining('CBZ 漫画包'), findsOneWidget);
      expect(find.textContaining(outDir1.path), findsOneWidget);
      expect(find.byKey(exportingCopyPathButtonKey), findsOneWidget);
      expect(find.byKey(exportingDoneButtonKey), findsOneWidget);

      await tester.tap(find.byKey(exportingCopyPathButtonKey));
      await tester.pump();
      expect(copiedText, outDir1.path);

      await tester.tap(find.byKey(exportingDoneButtonKey));
      await tester.pumpAndSettle();
      expect(find.byType(ExportingScreen), findsNothing);

      // Error recovery: missing comic fails -> remembered folder starts in one
      // tap without reopening picker, Retry keeps same folder, Change Folder opens picker.
      pickerCalls = 0;
      nextPickedPath = outDir1.path;
      navKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const ExportingScreen(<int>[999888]),
        ),
      );
      await tester.pumpAndSettle();
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('已记住此文件夹').evaluate().isNotEmpty) {
          break;
        }
      }
      expect(find.byKey(exportingDestinationCardKey), findsOneWidget);

      await tester.tap(find.byKey(exportingZipFormatCardKey));
      await tester.pump();
      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('导出失败').evaluate().isNotEmpty) {
          break;
        }
      }
      expect(pickerCalls, 0);
      expect(find.byKey(exportingRetryButtonKey), findsOneWidget);
      expect(find.byKey(exportingChangeFolderButtonKey), findsOneWidget);
      expect(find.byKey(exportingErrorBackButtonKey), findsOneWidget);

      // Retry reuses previously chosen folder without reopening picker.
      await tester.tap(find.byKey(exportingRetryButtonKey));
      await tester.pump();
      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('导出失败').evaluate().isNotEmpty) {
          break;
        }
      }
      expect(pickerCalls, 0);

      // Change folder re-opens picker.
      nextPickedPath = outDir2.path;
      await tester.tap(find.byKey(exportingChangeFolderButtonKey));
      await tester.pump();
      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('导出失败').evaluate().isNotEmpty) {
          break;
        }
      }
      expect(pickerCalls, 1);

      // Back button pops cleanly.
      await tester.tap(find.byKey(exportingErrorBackButtonKey));
      await tester.pumpAndSettle();
      expect(find.byType(ExportingScreen), findsNothing);
    },
  );

  testWidgets(
    'ExportingScreen on Android 11+ shows remembered SAF folder card, exports in one tap, and recovers from revoked grant',
    (WidgetTester tester) async {
      final storageRoot = createTempDirSync('ui_saf_storage_');
      final safTargetDir1 = createTempDirSync('ui_saf_target1_');
      final safTargetDir2 = createTempDirSync('ui_saf_target2_');
      const safUri1 =
          'content://com.android.externalstorage.documents/tree/primary%3ADownload%2Fwnacg';
      const safUri2 =
          'content://com.android.externalstorage.documents/tree/primary%3ADocuments%2Fcomics';

      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
        await seedDownload(
          id: 701,
          title: 'Android SAF Comic',
          pageCount: 1,
          pageDown: 1,
        );
        await saveExportDestination(
          const SavedExportDestination(
            mode: ExportDestinationMode.safTree,
            target: safUri1,
            displayLabel: 'Download / wnacg',
          ),
        );
      });

      debugExportIsAndroidOverride = true;
      debugExportAndroidSdkIntOverride = 34;

      var pickCalls = 0;
      var accessible = true;
      var activeTargetDir = safTargetDir1;
      String nextPickedUri = safUri2;
      String nextPickedLabel = 'Documents / comics';

      final widgetSafBridge = _FakeWidgetSafBridge(
        onPick: () async {
          pickCalls++;
          return SafPickedTree(
            treeUri: nextPickedUri,
            displayLabel: nextPickedLabel,
          );
        },
        onCheckAccess: (String uri) async {
          if (uri == safUri1 && !accessible) {
            return const SafTreeAccessResult(
              accessible: false,
              displayLabel: 'Download / wnacg',
              reason: 'revoked',
            );
          }
          return SafTreeAccessResult(
            accessible: true,
            displayLabel: uri == safUri1
                ? 'Download / wnacg'
                : 'Documents / comics',
          );
        },
        resolveTargetDir: () => activeTargetDir,
      );
      debugSafExportBridgeOverride = widgetSafBridge;

      // 1. Reopening ExportingScreen shows remembered SAF card and exports in one tap.
      await tester.pumpWidget(
        const MaterialApp(home: ExportingScreen(<int>[701])),
      );
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('Download / wnacg').evaluate().isNotEmpty) {
          break;
        }
      }

      expect(find.byKey(exportingDestinationCardKey), findsOneWidget);
      expect(find.text('Download / wnacg'), findsOneWidget);
      expect(find.text('已记住此文件夹 · 无需全部文件访问权限'), findsOneWidget);
      expect(find.text('点击格式即可直接导出到上方文件夹'), findsOneWidget);
      expect(find.text('通过系统文件夹授权安全写入，随时可在上方更换目标位置'), findsOneWidget);

      await tester.tap(find.byKey(exportingCbzFormatCardKey));
      await tester.pump();
      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('导出完成').evaluate().isNotEmpty) {
          break;
        }
      }

      expect(pickCalls, 0);
      expect(widgetSafBridge.beginBatchExportCalls, 1);
      expect(widgetSafBridge.endBatchExportCalls, 1);
      expect(widgetSafBridge.writeSessionIds, hasLength(1));
      expect(widgetSafBridge.writeSessionIds.single, isNotNull);
      expect(find.text('导出完成'), findsOneWidget);
      expect(find.text('Download / wnacg'), findsOneWidget);
      expect(find.textContaining('content://'), findsNothing);
      expect(
        safTargetDir1.listSync().map((e) => p.basename(e.path)).toList(),
        equals(<String>['Android SAF Comic.cbz']),
      );

      // 2. Revoked permission recovery: clears broken status, notifies, and opens SAF picker in one step.
      accessible = false;
      activeTargetDir = safTargetDir2;
      await tester.pumpWidget(
        MaterialApp(home: ExportingScreen(const <int>[701], key: UniqueKey())),
      );
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('Download / wnacg').evaluate().isNotEmpty) {
          break;
        }
      }

      await tester.tap(find.byKey(exportingZipFormatCardKey));
      await tester.pump();
      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('导出完成').evaluate().isNotEmpty) {
          break;
        }
      }

      expect(pickCalls, 1);
      expect(find.text('导出完成'), findsOneWidget);
      expect(find.text('Documents / comics'), findsOneWidget);
      expect(find.textContaining('content://'), findsNothing);
      expect(
        safTargetDir2.listSync().map((e) => p.basename(e.path)).toList(),
        equals(<String>['Android SAF Comic.jpegs.zip']),
      );

      // Clear toast timers cleanly.
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'ExportingScreen cancelled state offers Material 3 retry, change-folder, and back actions without re-selecting comics',
    (WidgetTester tester) async {
      final outDir1 = createTempDirSync('ui_cancel_recover_1_');
      final outDir2 = createTempDirSync('ui_cancel_recover_2_');

      var pickerCalls = 0;
      String? nextPickedPath = outDir1.path;
      FilePicker.platform = _FakeFilePicker(() async {
        pickerCalls++;
        return nextPickedPath;
      });

      final exportedFolders = <String>[];
      final exportedIds = <List<int>>[];
      var attempt = 0;
      final navKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                      builder: (_) => ExportingScreen(
                        const <int>[701, 702],
                        isAndroidForTest: false,
                        isIOSForTest: false,
                        exportToDirForTest:
                            (
                              String folder,
                              List<int> comicIds,
                              int exportType, {
                              ExportCancelToken? cancelToken,
                              ExportProgressCallback? onProgress,
                            }) async {
                              attempt++;
                              exportedFolders.add(folder);
                              exportedIds.add(List<int>.of(comicIds));
                              if (attempt <= 2) {
                                throw const ExportCancelledException(
                                  'Export cancelled.',
                                  1,
                                  false,
                                );
                              }
                            },
                      ),
                    ),
                  );
                },
                child: const Text('open_cancel_recovery'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_cancel_recovery'));
      await tester.pumpAndSettle();

      // 1. First export is cancelled -> Material 3 cancelled screen renders.
      await tester.tap(find.byKey(exportingCbzFormatCardKey));
      await tester.pumpAndSettle();

      expect(pickerCalls, 1);
      expect(find.byIcon(Icons.cancel_outlined), findsOneWidget);
      expect(find.text('导出已取消'), findsOneWidget);
      expect(find.text('已取消 · CBZ 漫画包'), findsOneWidget);
      expect(find.textContaining('已保留 1 部已完成导出的漫画'), findsOneWidget);
      expect(find.byKey(exportingRetryButtonKey), findsOneWidget);
      expect(find.byKey(exportingChangeFolderButtonKey), findsOneWidget);
      expect(find.byKey(exportingCancelledBackButtonKey), findsOneWidget);

      // 2. Retry reuses the same folder without reopening picker and keeps comic IDs.
      await tester.tap(find.byKey(exportingRetryButtonKey));
      await tester.pumpAndSettle();

      expect(pickerCalls, 1);
      expect(exportedFolders, <String>[outDir1.path, outDir1.path]);
      expect(exportedIds.last, const <int>[701, 702]);
      expect(find.text('导出已取消'), findsOneWidget);

      // 3. Change folder reopens picker and completes export to the new folder.
      nextPickedPath = outDir2.path;
      await tester.tap(find.byKey(exportingChangeFolderButtonKey));
      await tester.pumpAndSettle();

      expect(pickerCalls, 2);
      expect(exportedFolders, <String>[
        outDir1.path,
        outDir1.path,
        outDir2.path,
      ]);
      expect(find.text('导出完成'), findsOneWidget);

      // 4. Back button on cancelled screen pops cleanly.
      await tester.tap(find.byKey(exportingDoneButtonKey));
      await tester.pumpAndSettle();
      expect(find.byType(ExportingScreen), findsNothing);

      attempt = 0;
      await tester.tap(find.text('open_cancel_recovery'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(exportingCbzFormatCardKey));
      await tester.pumpAndSettle();
      expect(find.text('导出已取消'), findsOneWidget);
      await tester.tap(find.byKey(exportingCancelledBackButtonKey));
      await tester.pumpAndSettle();
      expect(find.byType(ExportingScreen), findsNothing);
    },
  );

  testWidgets(
    'ExportingScreen opens app settings dialog on Android permanent denial and shows toast on normal denial',
    (WidgetTester tester) async {
      var openSettingsCalls = 0;
      var permissionOutcome = AndroidExportPermissionOutcome.permanentlyDenied;

      await tester.pumpWidget(
        MaterialApp(
          home: ExportingScreen(
            const <int>[711],
            isAndroidForTest: true,
            isIOSForTest: false,
            requestAndroidPermissionForTest: () async => permissionOutcome,
            openAppSettingsForTest: () async {
              openSettingsCalls++;
              return true;
            },
          ),
        ),
      );

      // Permanent denial opens settings guidance dialog and invokes openAppSettings.
      await tester.tap(find.byKey(exportingZipFormatCardKey));
      await tester.pumpAndSettle();

      expect(find.byKey(exportingPermissionSettingsDialogKey), findsOneWidget);
      expect(find.text('需要存储权限'), findsOneWidget);
      expect(find.byKey(exportingOpenSettingsButtonKey), findsOneWidget);

      await tester.tap(find.byKey(exportingOpenSettingsButtonKey));
      await tester.pumpAndSettle();
      expect(openSettingsCalls, 1);
      expect(find.byKey(exportingPermissionSettingsDialogKey), findsNothing);

      // Normal denial shows toast without opening settings dialog.
      permissionOutcome = AndroidExportPermissionOutcome.denied;
      await tester.tap(find.byKey(exportingZipFormatCardKey));
      await tester.pump();
      await tester.pump();

      expect(find.byKey(exportingPermissionSettingsDialogKey), findsNothing);
      expect(find.text('申请权限被拒绝'), findsOneWidget);
      expect(openSettingsCalls, 1);

      // Flush toast timer.
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'ExportingScreen hides raw iOS sandbox path and copy button on completion',
    (WidgetTester tester) async {
      const fakeSandboxPath =
          '/var/mobile/Containers/Data/Application/1234-5678/Documents';
      await tester.pumpWidget(
        MaterialApp(
          home: ExportingScreen(
            const <int>[721],
            isAndroidForTest: false,
            isIOSForTest: true,
            iosGetDocumentDirForTest: () async => fakeSandboxPath,
            exportToDirForTest:
                (
                  String folder,
                  List<int> comicIds,
                  int exportType, {
                  ExportCancelToken? cancelToken,
                  ExportProgressCallback? onProgress,
                }) async {},
          ),
        ),
      );

      await tester.tap(find.byKey(exportingPdfFormatCardKey));
      await tester.pumpAndSettle();

      // Confirm iOS export dialog.
      expect(find.text('您确认导出吗'), findsOneWidget);
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();

      expect(find.text('导出完成'), findsOneWidget);
      expect(find.textContaining('文件'), findsWidgets);
      expect(find.textContaining(fakeSandboxPath), findsNothing);
      expect(find.byKey(exportingCopyPathButtonKey), findsNothing);
      expect(find.byKey(exportingDoneButtonKey), findsOneWidget);
    },
  );

  testWidgets(
    'ExportingScreen displays preflight validation copy before progress and converts active and failed titles via CcText',
    (WidgetTester tester) async {
      final outDir = createTempDirSync('ui_preflight_cc_');
      FilePicker.platform = _FakeFilePicker(() async => outDir.path);

      resetContentConvertForTest(
        assetLoader: (String path) async => '漫画\t漫畫\n测试\t測試\n',
      );
      await setContentConvertMode(ContentConvertMode.s2t, persist: false);
      addTearDown(() {
        resetContentConvertForTest();
      });

      final preflightGate = Completer<void>();
      final failGate = Completer<void>();

      await tester.pumpWidget(
        MaterialApp(
          home: ExportingScreen(
            const <int>[801],
            isAndroidForTest: false,
            isIOSForTest: false,
            exportToDirForTest:
                (
                  String folder,
                  List<int> comicIds,
                  int exportType, {
                  ExportCancelToken? cancelToken,
                  ExportProgressCallback? onProgress,
                }) async {
                  await preflightGate.future;
                  onProgress?.call(
                    const ExportProgress(
                      completedComics: 0,
                      totalComics: 1,
                      currentComicId: 801,
                      currentComicTitle: '测试漫画标题',
                      currentPage: 1,
                      totalPages: 3,
                    ),
                  );
                  await failGate.future;
                  throw const ExportException(
                    'Failed to decode image for comic 801 page 0.',
                  );
                },
          ),
        ),
      );

      await tester.tap(find.byKey(exportingCbzFormatCardKey));
      await tester.pump();
      await tester.pump();

      // Preflight stage copy is visible while _progress == null.
      expect(find.text('导出中...'), findsOneWidget);
      expect(find.byKey(exportingPreflightStatusKey), findsOneWidget);
      expect(find.textContaining('正在校验'), findsOneWidget);

      // Emit first progress -> preflight copy disappears and active title is converted via CcText.
      preflightGate.complete();
      await tester.pump();

      expect(find.byKey(exportingPreflightStatusKey), findsNothing);
      expect(find.text('測試漫畫标题'), findsOneWidget);
      expect(find.text('测试漫画标题'), findsNothing);

      // Fail export -> failed comic details also render converted title via CcText.
      failGate.complete();
      await tester.pumpAndSettle();

      expect(find.text('导出失败'), findsOneWidget);
      expect(find.textContaining('《測試漫畫标题》'), findsOneWidget);
      expect(find.textContaining('《测试漫画标题》'), findsNothing);
    },
  );

  testWidgets(
    'ExportsScreen keeps static AppBar title, disables confirm at zero selection, and displays sizeBytes',
    (WidgetTester tester) async {
      final exportables = <ComicDownloadDto>[
        ComicDownloadDto(
          id: 901,
          host: 'https://offline.invalid',
          cover: '',
          title: 'Sized Comic One',
          status: 1,
          coverDownload: true,
          fetchedInfo: true,
          fetchPage: true,
          pageCount: 10,
          pageDown: 10,
          deleting: false,
          coverPath: '',
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: ExportsScreen(
            loadDownloadsForTest: () async =>
                ComicDownloadsRes(downloads: exportables),
            loadDownloadSizesForTest: (List<int> ids) async => <int, int>{
              901: 3 * 1024 * 1024,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Static AppBar title, single selection count in bar, confirm disabled at 0 selected.
      expect(find.text('导出'), findsOneWidget);
      expect(find.text('已选 0 / 1 部可导出漫画'), findsOneWidget);
      final confirmBefore = tester.widget<IconButton>(
        find.byKey(exportsConfirmButtonKey),
      );
      expect(confirmBefore.onPressed, isNull);

      // Size bytes displayed on DownloadInfoCard.
      expect(find.byKey(const Key('DOWNLOAD_CARD_SIZE_901')), findsOneWidget);
      expect(find.text('3.00 MB'), findsOneWidget);

      // Selecting comic enables confirm while AppBar title stays static.
      await tester.tap(find.text('Sized Comic One'));
      await tester.pump();
      expect(find.text('导出'), findsOneWidget);
      expect(find.textContaining('导出（已选'), findsNothing);
      expect(find.text('已选 1 / 1 部可导出漫画'), findsOneWidget);
      final confirmAfter = tester.widget<IconButton>(
        find.byKey(exportsConfirmButtonKey),
      );
      expect(confirmAfter.onPressed, isNotNull);
    },
  );

  testWidgets(
    'ExportingScreen offers direct integrity check handoff on missing/corrupt page errors and hides it on unrelated errors',
    (WidgetTester tester) async {
      final storageRoot = createTempDirSync('integrity_handoff_');
      final exportDir = createTempDirSync('integrity_handoff_out_');
      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
      });

      FilePicker.platform = _FakeFilePicker(() async => exportDir.path);
      final handedOffComicIds = <int>[];
      Object nextError = ExportException(
        'Comic 55001 page 4 file is missing or not a regular file.',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ExportingScreen(
            const <int>[55001],
            isAndroidForTest: false,
            isIOSForTest: false,
            exportToDirForTest:
                (
                  folder,
                  comicIds,
                  exportType, {
                  cancelToken,
                  onProgress,
                }) async {
                  throw nextError;
                },
            onCheckIntegrityForTest: (comicId) {
              handedOffComicIds.add(comicId);
            },
          ),
        ),
      );
      await tester.pump();

      // Trigger ZIP export -> fails with missing file ExportException.
      await tester.tap(find.byKey(exportingZipFormatCardKey));
      await pumpUntil(
        tester,
        () =>
            find.byKey(exportingCheckIntegrityButtonKey).evaluate().isNotEmpty,
      );
      expect(find.byKey(exportingCheckIntegrityButtonKey), findsOneWidget);
      expect(find.text('检查并修复完整性'), findsOneWidget);

      await tester.tap(find.byKey(exportingCheckIntegrityButtonKey));
      await tester.pump();
      expect(handedOffComicIds, <int>[55001]);

      // Retry with an unrelated filesystem error -> integrity check button is hidden.
      nextError = const FileSystemException('Disk full');
      await tester.tap(find.byKey(exportingRetryButtonKey));
      await pumpUntil(
        tester,
        () => find.byKey(exportingCheckIntegrityButtonKey).evaluate().isEmpty,
      );
      expect(find.byKey(exportingCheckIntegrityButtonKey), findsNothing);
    },
  );

  testWidgets(
    'ExportingScreen formats cancelled Android SAF destination and preserves native label on retry',
    (WidgetTester tester) async {
      final storageRoot = createTempDirSync('saf_cancel_retry_');
      final safTargetDir = createTempDirSync('saf_cancel_retry_out_');
      const safUri =
          'content://com.android.externalstorage.documents/tree/primary%3ADownload%2Fwnacg';
      const nativeLabel = '自定义漫画导出目录';

      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
      });

      debugExportIsAndroidOverride = true;
      debugExportAndroidSdkIntOverride = 34;
      debugSafExportBridgeOverride = _FakeWidgetSafBridge(
        onPick: () async =>
            const SafPickedTree(treeUri: safUri, displayLabel: nativeLabel),
        onCheckAccess: (_) async => const SafTreeAccessResult(
          accessible: true,
          displayLabel: nativeLabel,
        ),
        resolveTargetDir: () => safTargetDir,
      );

      var attempt = 0;
      final exportedFolders = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: ExportingScreen(
            const <int>[731],
            exportToDirForTest:
                (
                  String folder,
                  List<int> comicIds,
                  int exportType, {
                  ExportCancelToken? cancelToken,
                  ExportProgressCallback? onProgress,
                }) async {
                  attempt++;
                  exportedFolders.add(folder);
                  if (attempt <= 2) {
                    throw const ExportCancelledException(
                      'Export cancelled.',
                      0,
                      false,
                    );
                  }
                },
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(exportingCbzFormatCardKey));
      await pumpUntil(tester, () => find.text('导出已取消').evaluate().isNotEmpty);

      expect(find.text('保存位置：$nativeLabel'), findsOneWidget);
      expect(find.textContaining('content://'), findsNothing);
      expect(find.textContaining('primary%3A'), findsNothing);

      // Retry once -> still cancels, native displayLabel is preserved instead of
      // falling back to the decoded URI path.
      await tester.tap(find.byKey(exportingRetryButtonKey));
      await pumpUntil(
        tester,
        () => attempt == 2 && find.text('导出已取消').evaluate().isNotEmpty,
      );

      expect(exportedFolders, <String>[safUri, safUri]);
      expect(find.text('保存位置：$nativeLabel'), findsOneWidget);
      expect(find.textContaining('content://'), findsNothing);
      expect(find.textContaining('primary%3A'), findsNothing);

      // Retry again -> finishes and still renders the preserved native label.
      await tester.tap(find.byKey(exportingRetryButtonKey));
      await pumpUntil(tester, () => find.text('导出完成').evaluate().isNotEmpty);

      expect(exportedFolders, <String>[safUri, safUri, safUri]);
      expect(find.text(nativeLabel), findsOneWidget);
      expect(find.textContaining('content://'), findsNothing);
    },
  );

  testWidgets(
    'ExportingScreen decodes cancelled Android SAF URI when native displayLabel is empty',
    (WidgetTester tester) async {
      final storageRoot = createTempDirSync('saf_cancel_fallback_');
      final safTargetDir = createTempDirSync('saf_cancel_fallback_out_');
      const safUri =
          'content://com.android.externalstorage.documents/tree/primary%3ADownload%2Fwnacg';

      await tester.runAsync(() async {
        await initStorage(root: storageRoot.path);
      });

      debugExportIsAndroidOverride = true;
      debugExportAndroidSdkIntOverride = 34;
      debugSafExportBridgeOverride = _FakeWidgetSafBridge(
        onPick: () async =>
            const SafPickedTree(treeUri: safUri, displayLabel: ''),
        onCheckAccess: (_) async =>
            const SafTreeAccessResult(accessible: true, displayLabel: ''),
        resolveTargetDir: () => safTargetDir,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ExportingScreen(
            const <int>[732],
            exportToDirForTest:
                (
                  String folder,
                  List<int> comicIds,
                  int exportType, {
                  ExportCancelToken? cancelToken,
                  ExportProgressCallback? onProgress,
                }) async {
                  throw const ExportCancelledException(
                    'Export cancelled.',
                    0,
                    false,
                  );
                },
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(exportingZipFormatCardKey));
      await pumpUntil(tester, () => find.text('导出已取消').evaluate().isNotEmpty);

      expect(find.text('保存位置：Download / wnacg'), findsOneWidget);
      expect(find.textContaining('content://'), findsNothing);
      expect(find.textContaining('primary%3A'), findsNothing);
    },
  );

  testWidgets(
    'ExportingScreen keeps iOS Files label and hides sandbox path on iOS cancel',
    (WidgetTester tester) async {
      const fakeSandboxPath =
          '/var/mobile/Containers/Data/Application/1234-5678/Documents';
      await tester.pumpWidget(
        MaterialApp(
          home: ExportingScreen(
            const <int>[733],
            isAndroidForTest: false,
            isIOSForTest: true,
            iosGetDocumentDirForTest: () async => fakeSandboxPath,
            exportToDirForTest:
                (
                  String folder,
                  List<int> comicIds,
                  int exportType, {
                  ExportCancelToken? cancelToken,
                  ExportProgressCallback? onProgress,
                }) async {
                  throw const ExportCancelledException(
                    'Export cancelled.',
                    0,
                    false,
                  );
                },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(exportingPdfFormatCardKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();

      expect(find.text('导出已取消'), findsOneWidget);
      expect(find.text('保存位置：iOS “文件”应用（本应用目录）'), findsOneWidget);
      expect(find.textContaining(fakeSandboxPath), findsNothing);
    },
  );
}

class _FakeWidgetSafBridge implements SafExportBridge {
  _FakeWidgetSafBridge({
    required this.onPick,
    required this.onCheckAccess,
    required this.resolveTargetDir,
  });

  final Future<SafPickedTree?> Function() onPick;
  final Future<SafTreeAccessResult> Function(String treeUri) onCheckAccess;
  final Directory Function() resolveTargetDir;
  int _sessionSeq = 0;
  int beginBatchExportCalls = 0;
  int endBatchExportCalls = 0;
  final List<String?> writeSessionIds = <String?>[];

  @override
  Future<SafPickedTree?> pickTree({String? previousTreeUri}) => onPick();

  @override
  Future<SafTreeAccessResult> checkTreeAccess(String treeUri) =>
      onCheckAccess(treeUri);

  @override
  Future<bool> releaseTree(String treeUri) async => true;

  @override
  Future<SafBatchExportSession> beginBatchExport(String treeUri) async {
    beginBatchExportCalls++;
    final access = await onCheckAccess(treeUri);
    if (!access.accessible) {
      return SafBatchExportSession(
        accessible: false,
        displayLabel: access.displayLabel,
        reason: access.reason,
      );
    }
    return SafBatchExportSession(
      accessible: true,
      sessionId: 'widget_saf_session_${++_sessionSeq}',
      displayLabel: access.displayLabel,
    );
  }

  @override
  Future<void> endBatchExport(String sessionId) async {
    endBatchExportCalls++;
  }

  @override
  Future<SafWriteResult> writeFileToTree({
    required String treeUri,
    required String sourcePath,
    required String baseName,
    required String extension,
    required String mimeType,
    required String transferId,
    String? sessionId,
  }) async {
    writeSessionIds.add(sessionId);
    final dir = resolveTargetDir();
    final dest = File(p.join(dir.path, '$baseName$extension'));
    await File(sourcePath).copy(dest.path);
    return SafWriteResult(
      documentUri:
          '$treeUri/document/${Uri.encodeComponent(p.basename(dest.path))}',
      fileName: p.basename(dest.path),
    );
  }

  @override
  Future<void> cancelTransfer(String transferId) async {}
}

final class _ControlledExportIOOverrides extends IOOverrides {
  _ControlledExportIOOverrides({required this.onCreateFile});

  final File Function(File realFile) onCreateFile;

  @override
  File createFile(String path) => onCreateFile(super.createFile(path));

  // Dart SDK quirk: once any IOOverrides is installed, FileSystemEntity.type
  // strips the trailing NUL from the path and the default fseGetType passes
  // the bytes to the native lookup without it, so existing files can be
  // reported as notFound. Re-append the terminator to get the real answer.
  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) =>
      super.fseGetType(_nulTerminatedPath(path), followLinks);

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) =>
      super.fseGetTypeSync(_nulTerminatedPath(path), followLinks);

  static String _nulTerminatedPath(String path) =>
      path.endsWith('\u0000') ? path : '$path\u0000';
}

class _ControlledFile implements File {
  _ControlledFile(
    this._inner, {
    this.onOpenCompleted,
    this.onBeforeReadAsBytes,
    this.onBeforeDelete,
    this.shouldBlockDelete,
  });

  final File _inner;
  final void Function(File file, FileMode mode)? onOpenCompleted;
  final Future<void> Function(File file)? onBeforeReadAsBytes;
  final void Function(File file)? onBeforeDelete;
  final bool Function(File file)? shouldBlockDelete;

  @override
  String get path => _inner.path;

  @override
  Uri get uri => _inner.uri;

  @override
  bool get isAbsolute => _inner.isAbsolute;

  @override
  File get absolute => _inner.absolute;

  @override
  Directory get parent => _inner.parent;

  @override
  Future<bool> exists() => _inner.exists();

  @override
  bool existsSync() => _inner.existsSync();

  @override
  Future<FileStat> stat() => _inner.stat();

  @override
  FileStat statSync() => _inner.statSync();

  @override
  Future<int> length() => _inner.length();

  @override
  int lengthSync() => _inner.lengthSync();

  @override
  Future<String> resolveSymbolicLinks() => _inner.resolveSymbolicLinks();

  @override
  String resolveSymbolicLinksSync() => _inner.resolveSymbolicLinksSync();

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    await _inner.create(recursive: recursive, exclusive: exclusive);
    return this;
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    final raf = await _inner.open(mode: mode);
    onOpenCompleted?.call(_inner, mode);
    return raf;
  }

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    final raf = _inner.openSync(mode: mode);
    onOpenCompleted?.call(_inner, mode);
    return raf;
  }

  @override
  Future<Uint8List> readAsBytes() async {
    if (onBeforeReadAsBytes != null) {
      await onBeforeReadAsBytes!(_inner);
    }
    return _inner.readAsBytes();
  }

  @override
  Uint8List readAsBytesSync() => _inner.readAsBytesSync();

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async {
    await _inner.writeAsBytes(bytes, mode: mode, flush: flush);
    return this;
  }

  @override
  Future<File> rename(String newPath) => _inner.rename(newPath);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    onBeforeDelete?.call(_inner);
    if (shouldBlockDelete != null && shouldBlockDelete!(_inner)) {
      throw FileSystemException(
        'Cannot delete file (blocked by test)',
        _inner.path,
      );
    }
    return _inner.delete(recursive: recursive);
  }

  @override
  void deleteSync({bool recursive = false}) {
    onBeforeDelete?.call(_inner);
    if (shouldBlockDelete != null && shouldBlockDelete!(_inner)) {
      throw FileSystemException(
        'Cannot delete file (blocked by test)',
        _inner.path,
      );
    }
    _inner.deleteSync(recursive: recursive);
  }

  @override
  String toString() => _inner.toString();

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnimplementedError(
      'Unexpected File member: ${invocation.memberName}',
    );
  }
}
