import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/export.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/screens/exporting_screen.dart';
import 'package:wnacg/screens/exports_screen.dart';

class _OfflineGuardHttpOverrides extends HttpOverrides {
  int blockedRequests = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    blockedRequests++;
    throw const SocketException(
      'Network access is strictly forbidden during export acceptance.',
    );
  }
}

class _FakeFilePicker extends FilePicker {
  _FakeFilePicker(this._onGetDirectoryPath);

  final Future<String?> Function() _onGetDirectoryPath;
  int callCount = 0;

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) {
    callCount++;
    return _onGetDirectoryPath();
  }
}

Future<void> _seedComicFromSpec(
  Map<String, Object?> comicSpec,
  String fixturesDir,
) async {
  final id = comicSpec['id']! as int;
  final title = comicSpec['title']! as String;
  final pages = (comicSpec['pages']! as List<Object?>)
      .cast<Map<String, Object?>>();

  await db.insert('downloads', <String, Object?>{
    'id': id,
    'host': 'https://offline.invalid',
    'cover': '',
    'title': title,
    'status': 1,
    'cover_download': 1,
    'fetched_info': 1,
    'fetch_page': 1,
    'page_count': pages.length,
    'page_down': pages.length,
    'deleting': 0,
    'cover_path': '',
    'labels_json': '[]',
    'tags_json': '[]',
    'description': '',
    'created_at': 1000,
    'updated_at': 1000,
  });

  // Insert in manifest order (intentionally scrambled page_index values) and
  // mix storage-relative and absolute paths, stripping extensions on some
  // pages to exercise magic-byte format sniffing.
  for (var i = 0; i < pages.length; i++) {
    final page = pages[i];
    final sourceFile = File(p.join(fixturesDir, page['fixtureFile']! as String));
    final rawSlot = page['storageRelPath']! as String;
    final destFile = File(p.join(dataDir.path, rawSlot));
    await destFile.parent.create(recursive: true);
    await sourceFile.copy(destFile.path);

    final useRelativePath = (page['useRelativePath'] as bool?) ?? false;
    await db.insert('download_pages', <String, Object?>{
      'comic_id': id,
      'page_index': page['pageIndex']! as int,
      'width': (page['width'] as int?) ?? 0,
      'height': (page['height'] as int?) ?? 0,
      'format': '',
      'path': useRelativePath ? rawSlot : destFile.path,
      'url': '',
      'caption': '',
      'status': 1,
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final workspaceDir = Platform.environment['WNACG_EXPORT_ACCEPTANCE_DIR'] ?? '';
  final mode = Platform.environment['WNACG_EXPORT_ACCEPTANCE_MODE'] ?? 'full';

  if (workspaceDir.isEmpty) {
    test('requires WNACG_EXPORT_ACCEPTANCE_DIR', () {
      fail(
        'Run this standalone acceptance harness via: '
        'python tool/verify_export_acceptance.py',
      );
    });
    return;
  }

  final offlineGuard = _OfflineGuardHttpOverrides();
  HttpOverrides? previousHttpOverrides;

  setUpAll(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = offlineGuard;
  });

  tearDownAll(() async {
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
  });

  if (mode == 'kill_probe') {
    test('abrupt termination probe writes incremental temp file', () async {
      final manifestFile = File(p.join(workspaceDir, 'kill_manifest.json'));
      final manifest =
          jsonDecode(await manifestFile.readAsString()) as Map<String, Object?>;
      final storageRoot = p.join(workspaceDir, 'kill_storage');
      final outDir = p.join(workspaceDir, 'kill_out');
      await Directory(outDir).create(recursive: true);

      await initStorage(root: storageRoot);
      final comicSpec = manifest['comic']! as Map<String, Object?>;
      await _seedComicFromSpec(
        comicSpec,
        p.join(workspaceDir, 'kill_fixtures'),
      );

      final comicId = comicSpec['id']! as int;
      final exportType = (manifest['exportType'] as int?) ?? exportTypePdf;
      await methods.exportToDir(outDir, <int>[comicId], exportType);
    });
    return;
  }

  if (mode == 'kill_recover') {
    test(
      'subsequent export safely cleans provably inactive orphan temp file',
      () async {
        final manifestFile = File(p.join(workspaceDir, 'kill_manifest.json'));
        final manifest =
            jsonDecode(await manifestFile.readAsString()) as Map<String, Object?>;
        final storageRoot = p.join(workspaceDir, 'kill_storage');
        final outDir = p.join(workspaceDir, 'kill_out');
        await Directory(outDir).create(recursive: true);

        await initStorage(root: storageRoot);
        final recoverSpec = manifest['recoveryComic']! as Map<String, Object?>;
        await _seedComicFromSpec(
          recoverSpec,
          p.join(workspaceDir, 'kill_fixtures'),
        );

        final recoverId = recoverSpec['id']! as int;
        await methods.exportToDir(outDir, <int>[recoverId], exportTypeCbz);
        expect(offlineGuard.blockedRequests, 0);
      },
    );
    return;
  }

  final report = <String, Object?>{
    'offlineNetworkAttempts': 0,
    'exports': <String, Object?>{},
    'midBatchCleanup': <String, Object?>{},
    'midBatchCancel': <String, Object?>{},
    'uiCancellation': <String, Object?>{},
    'exportsScreenFilter': <String, Object?>{},
  };

  void writeReportSync() {
    report['offlineNetworkAttempts'] = offlineGuard.blockedRequests;
    final outFile = File(p.join(workspaceDir, 'runner_report.json'));
    outFile.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(report),
      flush: true,
    );
  }

  test(
    'exports ZIP, CBZ, PDF via methods.exportToDir, verifies mid-batch cancel and failure cleanup',
    () async {
      final manifestFile = File(p.join(workspaceDir, 'manifest.json'));
      final manifest =
          jsonDecode(await manifestFile.readAsString()) as Map<String, Object?>;
      final fixturesDir = p.join(workspaceDir, 'fixtures');
      final storageRoot = p.join(workspaceDir, 'storage');
      final outDir = p.join(workspaceDir, 'out');
      final batchOutDir = p.join(workspaceDir, 'batch_out');
      final cancelBatchOutDir = p.join(workspaceDir, 'cancel_batch_out');
      await Directory(outDir).create(recursive: true);
      await Directory(batchOutDir).create(recursive: true);
      await Directory(cancelBatchOutDir).create(recursive: true);

      await initStorage(root: storageRoot);
      final comics = (manifest['comics']! as List<Object?>)
          .cast<Map<String, Object?>>();
      for (final comic in comics) {
        await _seedComicFromSpec(comic, fixturesDir);
      }

      final mainId = manifest['mainComicId']! as int;
      final oversizedId = manifest['oversizedComicId']! as int;
      final batchOkId = manifest['batchOkComicId']! as int;
      final batchCorruptId = manifest['batchCorruptComicId']! as int;

      final exportsReport = <String, Object?>{};
      for (final entry in const <MapEntry<String, int>>[
        MapEntry<String, int>('zip', exportTypeZip),
        MapEntry<String, int>('cbz', exportTypeCbz),
        MapEntry<String, int>('pdf', exportTypePdf),
      ]) {
        final sw = Stopwatch()..start();
        await methods.exportToDir(outDir, <int>[mainId], entry.value);
        sw.stop();
        exportsReport[entry.key] = <String, Object?>{
          'elapsedMs': sw.elapsedMilliseconds,
        };
      }

      final swOversized = Stopwatch()..start();
      await methods.exportToDir(outDir, <int>[oversizedId], exportTypePdf);
      swOversized.stop();
      exportsReport['oversized_pdf'] = <String, Object?>{
        'elapsedMs': swOversized.elapsedMilliseconds,
      };

      final outEntries = (await Directory(outDir).list().toList())
          .map((e) => p.basename(e.path))
          .toList()
        ..sort();
      final leftoverTmp = outEntries.where((n) => n.endsWith('.tmp')).toList();
      expect(leftoverTmp, isEmpty);
      exportsReport['files'] = outEntries;
      exportsReport['leftoverTmpFiles'] = leftoverTmp;
      report['exports'] = exportsReport;

      // Multi-comic batch where comic 1 is valid and comic 2 has a corrupt 2nd
      // page: comic 1 commits, comic 2 throws ExportException and leaves zero
      // .tmp files behind across ZIP, CBZ, and PDF.
      final midBatchReport = <String, Object?>{};
      for (final entry in const <MapEntry<String, int>>[
        MapEntry<String, int>('zip', exportTypeZip),
        MapEntry<String, int>('cbz', exportTypeCbz),
        MapEntry<String, int>('pdf', exportTypePdf),
      ]) {
        final formatDir = Directory(p.join(batchOutDir, entry.key));
        await formatDir.create(recursive: true);

        Object? caught;
        try {
          await methods.exportToDir(
            formatDir.path,
            <int>[batchOkId, batchCorruptId],
            entry.value,
          );
        } catch (e) {
          caught = e;
        }

        expect(caught, isA<ExportException>());
        final names = (await formatDir.list().toList())
            .map((e) => p.basename(e.path))
            .toList()
          ..sort();
        final tmpFiles = names.where((n) => n.endsWith('.tmp')).toList();
        expect(tmpFiles, isEmpty);
        expect(names, hasLength(1));

        midBatchReport[entry.key] = <String, Object?>{
          'threwExportException': caught is ExportException,
          'error': caught.toString(),
          'filesRemaining': names,
          'leftoverTmpFiles': tmpFiles,
        };
      }
      report['midBatchCleanup'] = midBatchReport;

      // Cooperative mid-batch cancellation across ZIP, CBZ, and PDF:
      // comic 1 commits, comic 2 cancels on page 2 -> preserves comic 1,
      // cleans comic 2 temp file, and throws ExportCancelledException(completedCount=1).
      final midBatchCancelReport = <String, Object?>{};
      for (final entry in const <MapEntry<String, int>>[
        MapEntry<String, int>('zip', exportTypeZip),
        MapEntry<String, int>('cbz', exportTypeCbz),
        MapEntry<String, int>('pdf', exportTypePdf),
      ]) {
        final formatDir = Directory(p.join(cancelBatchOutDir, entry.key));
        await formatDir.create(recursive: true);

        final token = ExportCancelToken();
        final observedPagesForBook2 = <int>[];
        Object? caught;
        try {
          await methods.exportToDir(
            formatDir.path,
            <int>[batchOkId, mainId],
            entry.value,
            cancelToken: token,
            onProgress: (ExportProgress progress) {
              if (progress.currentComicId == mainId) {
                observedPagesForBook2.add(progress.currentPage);
                if (progress.currentPage == 2) {
                  token.cancel();
                }
              }
            },
          );
        } catch (e) {
          caught = e;
        }

        expect(caught, isA<ExportCancelledException>());
        final cancelError = caught! as ExportCancelledException;
        expect(cancelError.completedCount, 1);
        expect(observedPagesForBook2, equals(<int>[1, 2]));

        final names = (await formatDir.list().toList())
            .map((e) => p.basename(e.path))
            .toList()
          ..sort();
        final tmpFiles = names.where((n) => n.endsWith('.tmp')).toList();
        expect(tmpFiles, isEmpty);
        expect(names, hasLength(1));

        midBatchCancelReport[entry.key] = <String, Object?>{
          'threwCancelledException': true,
          'completedCount': cancelError.completedCount,
          'book2PagesSeenBeforeCancel': observedPagesForBook2,
          'preservedFiles': names,
          'leftoverTmpFiles': tmpFiles,
        };
      }
      report['midBatchCancel'] = midBatchCancelReport;
      writeReportSync();
    },
  );

  testWidgets(
    'verifies ExportingScreen cancel button, back navigation, completed-only filter, and UI CBZ export',
    (WidgetTester tester) async {
      final uiOutDir = Directory(p.join(workspaceDir, 'ui_out'))
        ..createSync(recursive: true);
      final uiCancelBtnDir = Directory(p.join(workspaceDir, 'ui_cancel_btn_out'))
        ..createSync(recursive: true);
      final uiBackCancelDir = Directory(p.join(workspaceDir, 'ui_back_cancel_out'))
        ..createSync(recursive: true);

      final manifestFile = File(p.join(workspaceDir, 'manifest.json'));
      final manifest =
          jsonDecode(manifestFile.readAsStringSync()) as Map<String, Object?>;
      final mainId = manifest['mainComicId']! as int;
      final batchOkId = manifest['batchOkComicId']! as int;

      FilePicker? originalPicker;
      try {
        originalPicker = FilePicker.platform;
      } catch (_) {
        originalPicker = null;
      }
      addTearDown(() {
        if (originalPicker != null) {
          FilePicker.platform = originalPicker;
        }
      });

      // 1. Pre-start cancellation: user dismisses folder picker (returns null).
      final cancelPicker = _FakeFilePicker(() async => null);
      FilePicker.platform = cancelPicker;

      await tester.pumpWidget(
        MaterialApp(
          home: ExportingScreen(<int>[mainId]),
        ),
      );
      await tester.pump();

      for (final label in const <String>[
        '导出到*.jpegs.zip',
        '导出到*.cbz',
        '导出到*.pdf',
      ]) {
        await tester.tap(find.text(label));
        await tester.pump();
        expect(find.text('导出中...'), findsNothing);
      }
      final uiEntriesAfterPickerCancel = uiOutDir.listSync();
      expect(uiEntriesAfterPickerCancel, isEmpty);

      // 2. Normal UI CBZ export of mainId (kept for independent Python verification).
      final runPicker = _FakeFilePicker(() async => uiOutDir.path);
      FilePicker.platform = runPicker;

      final navKey = GlobalKey<NavigatorState>();
      Future<void> openExportScreen(List<int> ids) async {
        navKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => ExportingScreen(ids),
          ),
        );
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: const Scaffold(body: Text('acceptance_root')),
        ),
      );
      await openExportScreen(<int>[mainId]);
      await tester.tap(find.text('导出到*.cbz'));
      await tester.pump();

      for (var i = 0; i < 500; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('导出完成').evaluate().isNotEmpty ||
            find.text('导出失败').evaluate().isNotEmpty) {
          break;
        }
      }

      final finishVisible = find.text('导出完成').evaluate().isNotEmpty;
      final errorVisible = find.text('导出失败').evaluate().isNotEmpty;
      expect(finishVisible, isTrue);
      expect(errorVisible, isFalse);

      // Back pops cleanly after completion.
      await navKey.currentState!.maybePop();
      await tester.pumpAndSettle();
      expect(find.byType(ExportingScreen), findsNothing);

      final uiEntriesAfterFinish = uiOutDir
          .listSync()
          .map((e) => p.basename(e.path))
          .toList()
        ..sort();

      // 3. Mid-export Cancel button on multi-book PDF [batchOkId, mainId]:
      // cancel once book 2 begins -> preserves book 1, cleans book 2 temp file,
      // shows 导出已取消, and allows Back navigation.
      final cancelBtnGate = Completer<String?>();
      FilePicker.platform = _FakeFilePicker(() => cancelBtnGate.future);

      await openExportScreen(<int>[batchOkId, mainId]);
      await tester.tap(find.text('导出到*.pdf'));
      await tester.pump();
      cancelBtnGate.complete(uiCancelBtnDir.path);
      await tester.pump();

      final exportingVisible = find.text('导出中...').evaluate().isNotEmpty;
      final cancelButtonVisible = find.text('取消导出').evaluate().isNotEmpty;
      expect(exportingVisible, isTrue);
      expect(cancelButtonVisible, isTrue);

      var reachedBook2 = false;
      for (var i = 0; i < 500; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.textContaining('第 2 / 2 部').evaluate().isNotEmpty) {
          reachedBook2 = true;
          break;
        }
      }
      expect(reachedBook2, isTrue);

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

      final cancelledStateVisible = find.text('导出已取消').evaluate().isNotEmpty;
      final preservedHintVisible =
          find.textContaining('已保留 1 部已完成导出的漫画').evaluate().isNotEmpty;
      expect(cancelledStateVisible, isTrue);
      expect(preservedHintVisible, isTrue);

      await navKey.currentState!.maybePop();
      await tester.pumpAndSettle();
      final poppedAfterCancel = find.byType(ExportingScreen).evaluate().isEmpty;
      expect(poppedAfterCancel, isTrue);

      final cancelBtnFiles = uiCancelBtnDir
          .listSync()
          .map((e) => p.basename(e.path))
          .toList()
        ..sort();
      expect(cancelBtnFiles, equals(<String>['Batch Valid Comic.pdf']));

      // 4. Mid-export Back navigation on single book PDF [mainId]:
      // does not pop mid-write, cancels & cleans temp files, then auto-pops.
      final backCancelGate = Completer<String?>();
      FilePicker.platform = _FakeFilePicker(() => backCancelGate.future);

      await openExportScreen(<int>[mainId]);
      await tester.tap(find.text('导出到*.pdf'));
      await tester.pump();
      backCancelGate.complete(uiBackCancelDir.path);
      await tester.pump();

      await navKey.currentState!.maybePop();
      await tester.pump();
      final stayedMountedWhileCancelling =
          find.byType(ExportingScreen).evaluate().isNotEmpty;
      final cancellingBannerVisible =
          find.textContaining('正在取消导出').evaluate().isNotEmpty;
      expect(stayedMountedWhileCancelling, isTrue);
      expect(cancellingBannerVisible, isTrue);

      for (var i = 0; i < 400; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.byType(ExportingScreen).evaluate().isEmpty) {
          break;
        }
      }

      final autoPoppedAfterBackCancel =
          find.byType(ExportingScreen).evaluate().isEmpty;
      expect(autoPoppedAfterBackCancel, isTrue);

      final backCancelFiles = uiBackCancelDir
          .listSync()
          .map((e) => p.basename(e.path))
          .toList()
        ..sort();
      expect(backCancelFiles, isEmpty);

      // 5. ExportsScreen completed-only filter verification:
      // insert downloading / failed / deleting entries and verify they are hidden.
      await tester.runAsync(() async {
        await db.insert('downloads', <String, Object?>{
          'id': 9501,
          'host': 'https://offline.invalid',
          'cover': '',
          'title': 'Incomplete Downloading Entry',
          'status': 0,
          'cover_download': 0,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 5,
          'page_down': 2,
          'deleting': 0,
          'cover_path': '',
          'labels_json': '[]',
          'tags_json': '[]',
          'description': '',
          'created_at': 2000,
          'updated_at': 2000,
        });
        await db.insert('downloads', <String, Object?>{
          'id': 9502,
          'host': 'https://offline.invalid',
          'cover': '',
          'title': 'Failed Download Entry',
          'status': 2,
          'cover_download': 0,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 5,
          'page_down': 1,
          'deleting': 0,
          'cover_path': '',
          'labels_json': '[]',
          'tags_json': '[]',
          'description': '',
          'created_at': 2001,
          'updated_at': 2001,
        });
        await db.insert('downloads', <String, Object?>{
          'id': 9503,
          'host': 'https://offline.invalid',
          'cover': '',
          'title': 'Deleting Entry',
          'status': 1,
          'cover_download': 1,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 1,
          'page_down': 1,
          'deleting': 1,
          'cover_path': '',
          'labels_json': '[]',
          'tags_json': '[]',
          'description': '',
          'created_at': 2002,
          'updated_at': 2002,
        });
      });

      await tester.pumpWidget(const MaterialApp(home: ExportsScreen()));
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 5));
        if (find.text('Acceptance Sample Comic').evaluate().isNotEmpty) {
          break;
        }
      }

      final completedShown =
          find.text('Acceptance Sample Comic').evaluate().isNotEmpty;
      final downloadingHidden =
          find.text('Incomplete Downloading Entry').evaluate().isEmpty;
      final failedHidden = find.text('Failed Download Entry').evaluate().isEmpty;
      final deletingHidden = find.text('Deleting Entry').evaluate().isEmpty;
      expect(completedShown, isTrue);
      expect(downloadingHidden, isTrue);
      expect(failedHidden, isTrue);
      expect(deletingHidden, isTrue);

      report['uiCancellation'] = <String, Object?>{
        'pickerCancelCalls': cancelPicker.callCount,
        'pickerCancelFilesCreated': uiEntriesAfterPickerCancel.length,
        'completedCleanly': finishVisible,
        'errorVisible': errorVisible,
        'uiExportedFiles': uiEntriesAfterFinish,
        'uiLeftoverTmpFiles':
            uiEntriesAfterFinish.where((n) => n.endsWith('.tmp')).toList(),
        'midExportCancelButtonVisible': cancelButtonVisible,
        'midExportCancelReachedBook2': reachedBook2,
        'midExportCancelStateVisible': cancelledStateVisible,
        'midExportCancelPreservedHintVisible': preservedHintVisible,
        'midExportCancelPreservedFiles': cancelBtnFiles,
        'midExportCancelLeftoverTmp':
            cancelBtnFiles.where((n) => n.endsWith('.tmp')).toList(),
        'poppedCleanlyAfterCancelButton': poppedAfterCancel,
        'backStayedMountedWhileCancelling': stayedMountedWhileCancelling,
        'backCancellingBannerVisible': cancellingBannerVisible,
        'backAutoPoppedAfterCleanup': autoPoppedAfterBackCancel,
        'backCancelRemainingFiles': backCancelFiles,
      };
      report['exportsScreenFilter'] = <String, Object?>{
        'completedComicShown': completedShown,
        'downloadingHidden': downloadingHidden,
        'failedHidden': failedHidden,
        'deletingHidden': deletingHidden,
      };
      writeReportSync();

      // Drain sqflite_common's 10s lock-warning timer created by ComicImage
      // cover queries during ExportsScreen rendering before test teardown.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(seconds: 11));

      expect(offlineGuard.blockedRequests, 0);
    },
  );
}
