import 'dart:async';
import 'dart:convert' show base64Decode, jsonDecode, jsonEncode, latin1, utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/export.dart';
import 'package:wnacg/backend/storage.dart';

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

// Standard 1x1 lossless WebP (VP8L).
final Uint8List _sampleWebpLosslessBytes = Uint8List.fromList(
  base64Decode('UklGRh4AAABXRUJQVlA4TBEAAAAvAAAAAAfQ//73v/+BiOh/AAA='),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];

  Future<Directory> createTempDir(String prefix) async {
    final dir = await Directory.systemTemp.createTemp(
      'wnacg_export_harden_$prefix',
    );
    tempDirs.add(dir);
    return dir;
  }

  Future<File> writePageFile(String relativeSubPath, List<int> bytes) async {
    final file = File(p.join(dataDir.path, relativeSubPath));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  Future<void> seedComic({
    required int id,
    required String title,
    required List<File> pageFiles,
  }) async {
    await db.insert('downloads', <String, Object?>{
      'id': id,
      'host': 'https://example.invalid',
      'cover': '',
      'title': title,
      'status': 1,
      'cover_download': 1,
      'fetched_info': 1,
      'fetch_page': 1,
      'page_count': pageFiles.length,
      'page_down': pageFiles.length,
      'deleting': 0,
      'cover_path': '',
      'labels_json': '[]',
      'tags_json': '[]',
      'description': '',
      'created_at': 1000,
      'updated_at': 1000,
    });

    for (var i = 0; i < pageFiles.length; i++) {
      await db.insert('download_pages', <String, Object?>{
        'comic_id': id,
        'page_index': i,
        'width': 0,
        'height': 0,
        'format': '',
        'path': pageFiles[i].path,
        'url': '',
        'caption': '',
        'status': 1,
      });
    }
  }

  tearDown(() async {
    await closeStorage();
    for (final dir in tempDirs) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {
          // Best-effort cleanup for temporary test directories.
        }
      }
    }
    tempDirs.clear();
  });

  group('E01 PDF bounded decoding and background compression', () {
    test(
      'downscales oversized strip PNG exceeding axis limit while preserving aspect ratio and color',
      () async {
        final storageRoot = await createTempDir('e01_strip_storage_');
        final outDir = await createTempDir('e01_strip_out_');
        await initStorage(root: storageRoot.path);

        final stripPng = _createSolidRgbPngBytes(
          width: 100,
          height: 10000,
          r: 180,
          g: 60,
          b: 90,
        );
        final page = await writePageFile('downloads/1001/0.png', stripPng);
        await seedComic(
          id: 1001,
          title: 'Tall Strip PNG',
          pageFiles: <File>[page],
        );

        await exportToDir(
          folder: outDir.path,
          comicIds: const <int>[1001],
          exportType: exportTypePdf,
        );

        final pdfFile = File(p.join(outDir.path, 'Tall Strip PNG.pdf'));
        expect(await pdfFile.exists(), isTrue);

        final parsed = _inspectPdf(await pdfFile.readAsBytes());
        expect(parsed.pageCount, 1);
        final first = parsed.pages.single;
        expect(first.filter, '/FlateDecode');
        expect(first.colorSpace, '/DeviceRGB');
        expect(first.imageWidth, 81);
        expect(first.imageHeight, 8192);
        expect(
          first.imageWidth * first.imageHeight,
          lessThanOrEqualTo(8 * 1024 * 1024),
        );
        expect(first.mediaBox, equals(<num>[0, 0, 81, 8192]));

        final rgb = zlib.decode(first.streamBytes);
        expect(rgb, hasLength(first.imageWidth * first.imageHeight * 3));
        for (final pixelIndex in <int>[
          0,
          (first.imageWidth * first.imageHeight) ~/ 2,
          first.imageWidth * first.imageHeight - 1,
        ]) {
          final offset = pixelIndex * 3;
          expect(rgb[offset], closeTo(180, 1));
          expect(rgb[offset + 1], closeTo(60, 1));
          expect(rgb[offset + 2], closeTo(90, 1));
        }
      },
    );

    test(
      'downscales high-megapixel PNG exceeding pixel budget before decoding',
      () async {
        final storageRoot = await createTempDir('e01_mp_storage_');
        final outDir = await createTempDir('e01_mp_out_');
        await initStorage(root: storageRoot.path);

        final largeSquarePng = _createSolidRgbPngBytes(
          width: 3000,
          height: 3000,
          r: 40,
          g: 160,
          b: 220,
        );
        final page = await writePageFile(
          'downloads/1002/0.png',
          largeSquarePng,
        );
        await seedComic(
          id: 1002,
          title: 'High Pixel PNG',
          pageFiles: <File>[page],
        );

        await exportToDir(
          folder: outDir.path,
          comicIds: const <int>[1002],
          exportType: exportTypePdf,
        );

        final pdfFile = File(p.join(outDir.path, 'High Pixel PNG.pdf'));
        expect(await pdfFile.exists(), isTrue);

        final parsed = _inspectPdf(await pdfFile.readAsBytes());
        expect(parsed.pageCount, 1);
        final first = parsed.pages.single;
        expect(first.filter, '/FlateDecode');
        expect(first.imageWidth, 2896);
        expect(first.imageHeight, 2896);
        expect(
          first.imageWidth * first.imageHeight,
          lessThanOrEqualTo(8 * 1024 * 1024),
        );

        final rgb = zlib.decode(first.streamBytes);
        expect(rgb, hasLength(first.imageWidth * first.imageHeight * 3));
        expect(rgb[0], closeTo(40, 1));
        expect(rgb[1], closeTo(160, 1));
        expect(rgb[2], closeTo(220, 1));
      },
    );

    test(
      'composites opaque, transparent, and semi-transparent RGBA onto white in worker isolate and handles WebP',
      () async {
        final storageRoot = await createTempDir('e01_alpha_storage_');
        final outDir = await createTempDir('e01_alpha_out_');
        await initStorage(root: storageRoot.path);

        final alphaStripPng = _createRgbaRowPngBytes(const <List<int>>[
          <int>[210, 25, 35, 255],
          <int>[10, 20, 200, 0],
          <int>[200, 100, 0, 128],
        ]);
        final p0 = await writePageFile('downloads/1003/0.png', alphaStripPng);
        final p1 = await writePageFile(
          'downloads/1003/1.webp',
          _sampleWebpLosslessBytes,
        );
        await seedComic(
          id: 1003,
          title: 'Alpha And WebP PDF',
          pageFiles: <File>[p0, p1],
        );

        await exportToDir(
          folder: outDir.path,
          comicIds: const <int>[1003],
          exportType: exportTypePdf,
        );

        final pdfFile = File(p.join(outDir.path, 'Alpha And WebP PDF.pdf'));
        final parsed = _inspectPdf(await pdfFile.readAsBytes());
        expect(parsed.pageCount, 2);

        final page0 = parsed.pages[0];
        expect(page0.imageWidth, 3);
        expect(page0.imageHeight, 1);
        expect(page0.filter, '/FlateDecode');
        final rgb0 = zlib.decode(page0.streamBytes);
        expect(rgb0, hasLength(9));
        // Opaque pixel.
        expect(rgb0.sublist(0, 3), equals(<int>[210, 25, 35]));
        // Fully transparent pixel -> white.
        expect(rgb0.sublist(3, 6), equals(<int>[255, 255, 255]));
        // Semi-transparent pixel composited onto white.
        expect(rgb0[6], closeTo(227, 1));
        expect(rgb0[7], closeTo(177, 1));
        expect(rgb0[8], closeTo(127, 1));

        final page1 = parsed.pages[1];
        expect(page1.imageWidth, 1);
        expect(page1.imageHeight, 1);
        expect(page1.filter, '/FlateDecode');
        expect(zlib.decode(page1.streamBytes), hasLength(3));
      },
    );
  });

  group('E02 lock discipline and orphan temp retry', () {
    test(
      'preserves session lock file when temp deletion fails on cancel and cleans temp, lock, and ledger on retry',
      () async {
        final storageRoot = await createTempDir('e02_retry_storage_');
        final outDir = await createTempDir('e02_retry_out_');
        await initStorage(root: storageRoot.path);

        final png = _createSolidRgbPngBytes(
          width: 4,
          height: 4,
          r: 80,
          g: 120,
          b: 160,
        );
        final pages = <File>[];
        for (var i = 0; i < 3; i++) {
          pages.add(await writePageFile('downloads/2001/$i.png', png));
        }
        await seedComic(id: 2001, title: 'Locked Temp Retry', pageFiles: pages);

        final token = ExportCancelToken();
        File? capturedTempFile;
        var markedReadOnly = false;

        try {
          await expectLater(
            exportToDir(
              folder: outDir.path,
              comicIds: const <int>[2001],
              exportType: exportTypePdf,
              cancelToken: token,
              onProgress: (ExportProgress progress) {
                if (progress.currentPage == 1 && !markedReadOnly) {
                  final tmpFiles = outDir
                      .listSync()
                      .whereType<File>()
                      .where((f) => p.basename(f.path).endsWith('.tmp'))
                      .toList();
                  if (tmpFiles.isNotEmpty) {
                    capturedTempFile = tmpFiles.first;
                    // On Windows, FILE_ATTRIBUTE_READONLY causes DeleteFileW to
                    // fail with access denied without relying on share-mode quirks.
                    final attrResult = Process.runSync('attrib', <String>[
                      '+R',
                      capturedTempFile!.path,
                    ]);
                    if (attrResult.exitCode == 0) {
                      markedReadOnly = true;
                    }
                  }
                  token.cancel();
                }
              },
            ),
            throwsA(
              isA<ExportCancelledException>()
                  .having((e) => e.completedCount, 'completedCount', 0)
                  .having(
                    (e) => e.hasPendingTempCleanup,
                    'hasPendingTempCleanup',
                    isTrue,
                  ),
            ),
          );

          expect(capturedTempFile, isNotNull);
          expect(markedReadOnly, isTrue);
          expect(await capturedTempFile!.exists(), isTrue);

          // Session lock file must remain on disk (unlocked) while ledger has pending cleanup.
          final lockDir = Directory(p.join(dataDir.path, '.export_locks'));
          expect(await lockDir.exists(), isTrue);
          final locksBeforeRetry = await lockDir.list().toList();
          expect(locksBeforeRetry, hasLength(1));

          final ledgerBeforeRetry =
              jsonDecode(await readProperty('export_active_temp_files_v1'))
                  as List;
          expect(ledgerBeforeRetry, hasLength(1));

          // Retry while still undeletable must fail safely and preserve lock & ledger.
          expect(await cleanupOrphanExportTempFiles(), 0);
          expect(await capturedTempFile!.exists(), isTrue);
          expect(await lockDir.list().toList(), hasLength(1));

          // Clear read-only flag and retry cleanup: temp, lock, and ledger must all be removed.
          final clearResult = Process.runSync('attrib', <String>[
            '-R',
            capturedTempFile!.path,
          ]);
          expect(clearResult.exitCode, 0);
          markedReadOnly = false;

          expect(await cleanupOrphanExportTempFiles(), 1);
          expect(await capturedTempFile!.exists(), isFalse);
          expect(await lockDir.list().toList(), isEmpty);
          final ledgerAfterRetry =
              jsonDecode(await readProperty('export_active_temp_files_v1'))
                  as List;
          expect(ledgerAfterRetry, isEmpty);
        } finally {
          if (markedReadOnly && capturedTempFile != null) {
            Process.runSync('attrib', <String>['-R', capturedTempFile!.path]);
          }
        }
      },
      skip: !Platform.isWindows,
    );

    test(
      'cleans preserved lock file, orphan temp file, and ledger entry once inactive without touching user files',
      () async {
        final storageRoot = await createTempDir('e02_orphan_storage_');
        final outDir = await createTempDir('e02_orphan_out_');
        await initStorage(root: storageRoot.path);

        final canonicalOutDir = p.normalize(
          await outDir.resolveSymbolicLinks(),
        );
        final lockDir = Directory(p.join(dataDir.path, '.export_locks'));
        await lockDir.create(recursive: true);

        const nonce = 'abcdef0123456789';
        const runId = '777777_1700000000000010_1_$nonce';
        const lockName = 'export_run_$runId.lock';
        const tmpName = '.wnacg_export_2002_1700000000000010_1_$nonce.tmp';

        final lockFile = File(p.join(lockDir.path, lockName));
        await lockFile.writeAsString('', flush: true);
        final tmpFile = File(p.join(canonicalOutDir, tmpName));
        await tmpFile.writeAsString('unfinished', flush: true);
        final userFile = File(p.join(canonicalOutDir, 'keep_me.pdf'));
        await userFile.writeAsString('USER_DATA', flush: true);

        await writeProperty(
          'export_active_temp_files_v1',
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'runId': runId,
              'path': tmpFile.path,
              'folder': canonicalOutDir,
              'fileName': tmpName,
              'nonce': nonce,
              'lockFile': lockName,
              'pid': 777777,
              'createdAtMicros': 1700000000000010,
            },
          ]),
        );

        expect(await cleanupOrphanExportTempFiles(), 1);
        expect(await tmpFile.exists(), isFalse);
        expect(await lockFile.exists(), isFalse);
        expect(
          jsonDecode(await readProperty('export_active_temp_files_v1')),
          isEmpty,
        );
        expect(await userFile.readAsString(), 'USER_DATA');
      },
    );

    test(
      'cancels cleanly without opening readonly temp file when cancelled right after temp creation',
      () async {
        final storageRoot = await createTempDir('e02_early_cancel_storage_');
        final outDir = await createTempDir('e02_early_cancel_out_');
        await initStorage(root: storageRoot.path);

        final page0 = await writePageFile(
          'downloads/2003/0.jpg',
          _sampleJpegBytes,
        );
        await seedComic(
          id: 2003,
          title: 'Early Cancel Readonly Temp',
          pageFiles: <File>[page0],
        );

        final canonicalOutDir = p.normalize(
          await outDir.resolveSymbolicLinks(),
        );
        final token = ExportCancelToken();
        File? createdTempFile;
        var openWriteCount = 0;
        var markedReadOnly = false;
        var blockTempDelete = false;

        final previousIoOverrides = IOOverrides.current;
        IOOverrides.global = _ControlledExportIOOverrides(
          onCreateFile: (File realFile) {
            final normalized = p.normalize(realFile.path);
            if (p.equals(p.dirname(normalized), canonicalOutDir) &&
                p.basename(normalized).startsWith('.wnacg_export_2003_') &&
                normalized.endsWith('.tmp')) {
              return _ControlledFile(
                realFile,
                onCreateCompleted: (File file) {
                  createdTempFile = file;
                  if (Platform.isWindows) {
                    final attrResult = Process.runSync('attrib', <String>[
                      '+R',
                      file.path,
                    ]);
                    if (attrResult.exitCode == 0) {
                      markedReadOnly = true;
                    }
                  } else {
                    blockTempDelete = true;
                  }
                  token.cancel();
                },
                onOpenCompleted: (_, FileMode mode) {
                  if (mode == FileMode.write) {
                    openWriteCount++;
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
          await expectLater(
            exportToDir(
              folder: outDir.path,
              comicIds: const <int>[2003],
              exportType: exportTypePdf,
              cancelToken: token,
            ),
            throwsA(
              isA<ExportCancelledException>()
                  .having((e) => e.completedCount, 'completedCount', 0)
                  .having(
                    (e) => e.hasPendingTempCleanup,
                    'hasPendingTempCleanup',
                    isTrue,
                  ),
            ),
          );

          expect(createdTempFile, isNotNull);
          expect(openWriteCount, 0);
          expect(await createdTempFile!.exists(), isTrue);

          final lockDir = Directory(p.join(dataDir.path, '.export_locks'));
          expect(await lockDir.list().toList(), hasLength(1));
          expect(await cleanupOrphanExportTempFiles(), 0);

          if (Platform.isWindows) {
            final clearResult = Process.runSync('attrib', <String>[
              '-R',
              createdTempFile!.path,
            ]);
            expect(clearResult.exitCode, 0);
            markedReadOnly = false;
          } else {
            blockTempDelete = false;
          }

          expect(await cleanupOrphanExportTempFiles(), 1);
          expect(await createdTempFile!.exists(), isFalse);
          expect(await lockDir.list().toList(), isEmpty);
          expect(
            jsonDecode(await readProperty('export_active_temp_files_v1')),
            isEmpty,
          );
        } finally {
          IOOverrides.global = previousIoOverrides;
          if (markedReadOnly && createdTempFile != null) {
            Process.runSync('attrib', <String>['-R', createdTempFile!.path]);
          }
        }
      },
    );
  });

  group('E03 UTF-8 255-byte filename safety', () {
    test(
      'truncates 100-CJK, mixed emoji, and Windows-reserved long titles within 255 UTF-8 bytes across all formats and duplicates',
      () async {
        final storageRoot = await createTempDir('e03_names_storage_');
        await initStorage(root: storageRoot.path);

        final p1 = await writePageFile(
          'downloads/3001/0.jpg',
          _sampleJpegBytes,
        );
        final p2 = await writePageFile(
          'downloads/3002/0.jpg',
          _sampleJpegBytes,
        );
        final p3 = await writePageFile(
          'downloads/3003/0.jpg',
          _sampleJpegBytes,
        );
        final p4 = await writePageFile(
          'downloads/3004/0.jpg',
          _sampleJpegBytes,
        );
        final p5 = await writePageFile(
          'downloads/3005/0.jpg',
          _sampleJpegBytes,
        );

        final cjk100 = List<String>.filled(100, '汉').join();
        final mixedEmoji = List<String>.filled(40, '漫🎉画🔥').join();
        final reservedLong = 'CON.$cjk100';

        await seedComic(id: 3001, title: cjk100, pageFiles: <File>[p1]);
        await seedComic(id: 3002, title: cjk100, pageFiles: <File>[p2]);
        await seedComic(id: 3003, title: mixedEmoji, pageFiles: <File>[p3]);
        await seedComic(id: 3004, title: mixedEmoji, pageFiles: <File>[p4]);
        await seedComic(id: 3005, title: reservedLong, pageFiles: <File>[p5]);

        const formatExtensions = <int, String>{
          exportTypeZip: '.jpegs.zip',
          exportTypeCbz: '.cbz',
          exportTypePdf: '.pdf',
        };

        for (final entry in formatExtensions.entries) {
          final outDir = await createTempDir('e03_out_${entry.key}_');
          await exportToDir(
            folder: outDir.path,
            comicIds: const <int>[3001, 3002, 3003, 3004, 3005],
            exportType: entry.key,
          );

          final names =
              (await outDir.list().toList())
                  .map((e) => p.basename(e.path))
                  .toList()
                ..sort();
          expect(names, hasLength(5));

          for (final name in names) {
            expect(name.endsWith(entry.value), isTrue);
            expect(name.endsWith('.tmp'), isFalse);
            expect(RegExp(r'[<>:"/\\|?*]').hasMatch(name), isFalse);
            final utf8Bytes = utf8.encode(name);
            expect(utf8Bytes.length, lessThanOrEqualTo(255));
            expect(utf8.decode(utf8Bytes, allowMalformed: false), name);
          }

          expect(names.where((n) => n.startsWith('_CON.')).length, 1);
          expect(
            names.where((n) => n.endsWith(' (1)${entry.value}')).length,
            2,
          );
        }
      },
    );
  });

  group('E04 test IO override keeps real file type lookups', () {
    test(
      'reports existing files, directories, and missing paths correctly while installed',
      () async {
        final root = await createTempDir('e04_io_override_type_');
        final file = File(p.join(root.path, 'page.jpg'));
        await file.writeAsBytes(_sampleJpegBytes, flush: true);
        final missingPath = p.join(root.path, 'missing.jpg');

        final previousIoOverrides = IOOverrides.current;
        IOOverrides.global = _ControlledExportIOOverrides(
          onCreateFile: (File realFile) => realFile,
        );
        try {
          for (final followLinks in <bool>[true, false]) {
            expect(
              await FileSystemEntity.type(file.path, followLinks: followLinks),
              FileSystemEntityType.file,
            );
            expect(
              FileSystemEntity.typeSync(file.path, followLinks: followLinks),
              FileSystemEntityType.file,
            );
            expect(
              await FileSystemEntity.type(root.path, followLinks: followLinks),
              FileSystemEntityType.directory,
            );
            expect(
              await FileSystemEntity.type(
                missingPath,
                followLinks: followLinks,
              ),
              FileSystemEntityType.notFound,
            );
          }
        } finally {
          IOOverrides.global = previousIoOverrides;
        }
      },
    );
  });

  group('E05 deterministic concurrent cleanup', () {
    test(
      'runs concurrent cleanup strictly while export is in-flight without deleting active temp file or lock',
      () async {
        final storageRoot = await createTempDir('e05_inflight_storage_');
        final outDir = await createTempDir('e05_inflight_out_');
        await initStorage(root: storageRoot.path);

        final p0 = await writePageFile(
          'downloads/4001/0.jpg',
          _sampleJpegBytes,
        );
        final p1 = await writePageFile(
          'downloads/4001/1.jpg',
          _sampleJpegBytes,
        );
        await seedComic(
          id: 4001,
          title: 'In Flight Cleanup Check',
          pageFiles: <File>[p0, p1],
        );

        final canonicalPage1Path = p.normalize(await p1.resolveSymbolicLinks());
        final page2Reading = Completer<void>();
        final allowPage2Read = Completer<void>();
        var exportFinished = false;

        final previousIoOverrides = IOOverrides.current;
        IOOverrides.global = _ControlledExportIOOverrides(
          onCreateFile: (File realFile) {
            if (p.equals(p.normalize(realFile.path), canonicalPage1Path)) {
              return _ControlledFile(
                realFile,
                onBeforeReadAsBytes: (_) async {
                  if (!page2Reading.isCompleted) {
                    page2Reading.complete();
                  }
                  await allowPage2Read.future;
                },
              );
            }
            return realFile;
          },
        );

        try {
          final exportFuture =
              exportToDir(
                folder: outDir.path,
                comicIds: const <int>[4001],
                exportType: exportTypePdf,
              ).whenComplete(() {
                exportFinished = true;
              });

          await page2Reading.future.timeout(const Duration(seconds: 10));
          expect(exportFinished, isFalse);

          final tmpFiles = outDir
              .listSync()
              .whereType<File>()
              .where((f) => p.basename(f.path).endsWith('.tmp'))
              .toList();
          expect(tmpFiles, hasLength(1));
          final activeTempFile = tmpFiles.single;

          final lockDir = Directory(p.join(dataDir.path, '.export_locks'));
          expect(lockDir.existsSync(), isTrue);
          expect(lockDir.listSync(), hasLength(1));

          final deleted = await cleanupOrphanExportTempFiles();
          expect(deleted, 0);
          expect(exportFinished, isFalse);
          expect(activeTempFile.existsSync(), isTrue);
          expect(lockDir.listSync(), hasLength(1));

          allowPage2Read.complete();
          await exportFuture;
          expect(exportFinished, isTrue);

          final outFile = File(
            p.join(outDir.path, 'In Flight Cleanup Check.pdf'),
          );
          expect(await outFile.exists(), isTrue);
          final parsed = _inspectPdf(await outFile.readAsBytes());
          expect(parsed.pageCount, 2);

          final remainingFiles = (await outDir.list().toList())
              .map((e) => p.basename(e.path))
              .toList();
          expect(
            remainingFiles,
            equals(<String>['In Flight Cleanup Check.pdf']),
          );
          expect(await lockDir.list().toList(), isEmpty);
        } finally {
          if (!allowPage2Read.isCompleted) {
            allowPage2Read.complete();
          }
          IOOverrides.global = previousIoOverrides;
        }
      },
    );
  });
}

Uint8List _createSolidRgbPngBytes({
  required int width,
  required int height,
  required int r,
  required int g,
  required int b,
}) {
  final rowLength = 1 + width * 3;
  final row = Uint8List(rowLength);
  row[0] = 0;
  for (var x = 0; x < width; x++) {
    final offset = 1 + x * 3;
    row[offset] = r;
    row[offset + 1] = g;
    row[offset + 2] = b;
  }

  final scanlines = Uint8List(height * rowLength);
  for (var y = 0; y < height; y++) {
    scanlines.setRange(y * rowLength, (y + 1) * rowLength, row);
  }

  return _encodeRawPng(
    width: width,
    height: height,
    colorType: 2,
    scanlines: scanlines,
  );
}

Uint8List _createRgbaRowPngBytes(List<List<int>> pixels) {
  final width = pixels.length;
  final scanlines = Uint8List(1 + width * 4);
  scanlines[0] = 0;
  for (var x = 0; x < width; x++) {
    final px = pixels[x];
    final offset = 1 + x * 4;
    scanlines[offset] = px[0];
    scanlines[offset + 1] = px[1];
    scanlines[offset + 2] = px[2];
    scanlines[offset + 3] = px[3];
  }
  return _encodeRawPng(
    width: width,
    height: 1,
    colorType: 6,
    scanlines: scanlines,
  );
}

Uint8List _encodeRawPng({
  required int width,
  required int height,
  required int colorType,
  required Uint8List scanlines,
}) {
  final ihdr = BytesBuilder(copy: false)
    ..add(_uint32Be(width))
    ..add(_uint32Be(height))
    ..addByte(8)
    ..addByte(colorType)
    ..addByte(0)
    ..addByte(0)
    ..addByte(0);

  final idatData = zlib.encode(scanlines);
  final out = BytesBuilder(copy: false)
    ..add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(_pngChunk('IHDR', ihdr.takeBytes()))
    ..add(_pngChunk('IDAT', idatData))
    ..add(_pngChunk('IEND', const <int>[]));
  return out.takeBytes();
}

Uint8List _pngChunk(String type, List<int> data) {
  final typeBytes = type.codeUnits;
  final crcInput = BytesBuilder(copy: false)
    ..add(typeBytes)
    ..add(data);
  final crc = _crc32(crcInput.takeBytes());
  final chunk = BytesBuilder(copy: false)
    ..add(_uint32Be(data.length))
    ..add(typeBytes)
    ..add(data)
    ..add(_uint32Be(crc));
  return chunk.takeBytes();
}

Uint8List _uint32Be(int value) {
  return Uint8List.fromList(<int>[
    (value >>> 24) & 0xFF,
    (value >>> 16) & 0xFF,
    (value >>> 8) & 0xFF,
    value & 0xFF,
  ]);
}

final List<int> _crc32Table = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
  }
  return c;
}, growable: false);

int _crc32(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc = _crc32Table[(crc ^ byte) & 0xFF] ^ (crc >>> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

class _ParsedPdf {
  final int pageCount;
  final List<_ParsedPdfPage> pages;

  const _ParsedPdf({required this.pageCount, required this.pages});
}

class _ParsedPdfPage {
  final List<num> mediaBox;
  final int imageWidth;
  final int imageHeight;
  final String colorSpace;
  final String filter;
  final Uint8List streamBytes;

  const _ParsedPdfPage({
    required this.mediaBox,
    required this.imageWidth,
    required this.imageHeight,
    required this.colorSpace,
    required this.filter,
    required this.streamBytes,
  });
}

_ParsedPdf _inspectPdf(Uint8List pdfBytes) {
  final text = latin1.decode(pdfBytes);
  expect(text.startsWith('%PDF-1.4\n'), isTrue);
  expect(text.endsWith('%%EOF\n'), isTrue);

  final startXrefMatch = RegExp(r'startxref\n(\d+)\n%%EOF\n$').firstMatch(text);
  expect(startXrefMatch, isNotNull);
  final xrefOffset = int.parse(startXrefMatch!.group(1)!);
  expect(text.startsWith('xref\n', xrefOffset), isTrue);

  final trailerIdx = text.indexOf('trailer\n', xrefOffset);
  expect(trailerIdx, greaterThan(xrefOffset));
  final xrefLines = text.substring(xrefOffset, trailerIdx).split('\n')
    ..removeLast();
  final totalObjects = int.parse(xrefLines[1].split(' ')[1]);

  final objOffsets = <int, int>{};
  for (var id = 1; id < totalObjects; id++) {
    final entry = xrefLines[2 + id];
    final offset = int.parse(entry.substring(0, 10));
    expect(text.startsWith('$id 0 obj\n', offset), isTrue);
    objOffsets[id] = offset;
  }

  String readDictObject(int id) {
    final start = objOffsets[id]!;
    final end = text.indexOf('endobj\n', start);
    expect(end, greaterThan(start));
    return text.substring(start, end);
  }

  final pagesObj = readDictObject(2);
  final pageCount = int.parse(
    RegExp(r'/Count (\d+)').firstMatch(pagesObj)!.group(1)!,
  );
  final kidsRaw = RegExp(r'/Kids \[([^\]]*)\]').firstMatch(pagesObj)!.group(1)!;
  final kidIds = RegExp(
    r'(\d+) 0 R',
  ).allMatches(kidsRaw).map((m) => int.parse(m.group(1)!)).toList();
  expect(kidIds, hasLength(pageCount));

  final pages = <_ParsedPdfPage>[];
  for (final pageId in kidIds) {
    final pageObj = readDictObject(pageId);
    final mediaBoxMatch = RegExp(
      r'/MediaBox \[([0-9.]+) ([0-9.]+) ([0-9.]+) ([0-9.]+)\]',
    ).firstMatch(pageObj)!;
    final mediaBox = <num>[
      num.parse(mediaBoxMatch.group(1)!),
      num.parse(mediaBoxMatch.group(2)!),
      num.parse(mediaBoxMatch.group(3)!),
      num.parse(mediaBoxMatch.group(4)!),
    ];

    final imgObjId = int.parse(
      RegExp(r'/Im0 (\d+) 0 R').firstMatch(pageObj)!.group(1)!,
    );
    final imgStart = objOffsets[imgObjId]!;
    final streamMarkerIdx = text.indexOf('stream\n', imgStart);
    final imgDict = text.substring(imgStart, streamMarkerIdx);

    final width = int.parse(
      RegExp(r'/Width (\d+)').firstMatch(imgDict)!.group(1)!,
    );
    final height = int.parse(
      RegExp(r'/Height (\d+)').firstMatch(imgDict)!.group(1)!,
    );
    final colorSpace = RegExp(
      r'/ColorSpace (/[A-Za-z0-9]+)',
    ).firstMatch(imgDict)!.group(1)!;
    final filter = RegExp(
      r'/Filter (/[A-Za-z0-9]+)',
    ).firstMatch(imgDict)!.group(1)!;
    final length = int.parse(
      RegExp(r'/Length (\d+)').firstMatch(imgDict)!.group(1)!,
    );

    final streamStart = streamMarkerIdx + 'stream\n'.length;
    final streamEnd = streamStart + length;
    expect(text.startsWith('\nendstream\nendobj\n', streamEnd), isTrue);

    pages.add(
      _ParsedPdfPage(
        mediaBox: mediaBox,
        imageWidth: width,
        imageHeight: height,
        colorSpace: colorSpace,
        filter: filter,
        streamBytes: Uint8List.sublistView(pdfBytes, streamStart, streamEnd),
      ),
    );
  }

  return _ParsedPdf(pageCount: pageCount, pages: pages);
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
    this.onCreateCompleted,
    this.onOpenCompleted,
    this.onBeforeReadAsBytes,
    this.shouldBlockDelete,
  });

  final File _inner;
  final void Function(File file)? onCreateCompleted;
  final void Function(File file, FileMode mode)? onOpenCompleted;
  final Future<void> Function(File file)? onBeforeReadAsBytes;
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
    onCreateCompleted?.call(_inner);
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
