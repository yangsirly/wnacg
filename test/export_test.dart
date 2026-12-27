import 'dart:async';
import 'dart:convert' show base64Decode, jsonEncode, latin1, utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/export.dart';
import 'package:wnacg/backend/saf_export.dart';
import 'package:wnacg/backend/storage.dart';

import '../tool/synthetic_png.dart';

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

// Standard 1x1 lossy WebP (VP8).
final Uint8List _sampleWebpLossyBytes = Uint8List.fromList(
  base64Decode('UklGRiQAAABXRUJQVlA4IBgAAAAwAQCdASoBAAEAAwA0JaQAA3AA/vuUAAA='),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];

  Future<Directory> createTempDir(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_export_$prefix');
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
    String host = 'https://example.invalid',
    String description = '',
    String labelsJson = '[]',
    String tagsJson = '[]',
    int status = 1,
    int? pageCount,
    int? pageDown,
    int deleting = 0,
    required List<_SeedPage> pages,
  }) async {
    final resolvedPageCount = pageCount ?? pages.length;
    final resolvedPageDown = pageDown ?? pages.length;

    await db.insert('downloads', <String, Object?>{
      'id': id,
      'host': host,
      'cover': '',
      'title': title,
      'status': status,
      'cover_download': 1,
      'fetched_info': 1,
      'fetch_page': 1,
      'page_count': resolvedPageCount,
      'page_down': resolvedPageDown,
      'deleting': deleting,
      'cover_path': '',
      'labels_json': labelsJson,
      'tags_json': tagsJson,
      'description': description,
      'created_at': 1000,
      'updated_at': 1000,
    });

    for (final page in pages) {
      await db.insert('download_pages', <String, Object?>{
        'comic_id': id,
        'page_index': page.pageIndex,
        'width': page.width,
        'height': page.height,
        'format': page.format,
        'path': page.path,
        'url': '',
        'caption': '',
        'status': page.status,
      });
    }
  }

  tearDown(() async {
    debugSafExportBridgeOverride = null;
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

  group('exportToDir formats and ordering', () {
    test('exports .jpegs.zip (type 1) in ascending page_index order', () async {
      final storageRoot = await createTempDir('zip_storage_');
      final outDir = await createTempDir('zip_out_');
      await initStorage(root: storageRoot.path);

      final pngRed = _createSolidPngBytes(
        width: 4,
        height: 4,
        r: 220,
        g: 30,
        b: 40,
      );
      final pngBlue = _createSolidPngBytes(
        width: 6,
        height: 3,
        r: 20,
        g: 60,
        b: 230,
      );

      final file0 = await writePageFile(
        'downloads/101/raw_a',
        _sampleJpegBytes,
      );
      final file1 = await writePageFile('downloads/101/raw_b', pngRed);
      final file2 = await writePageFile(
        'downloads/101/raw_c',
        _sampleWebpLosslessBytes,
      );
      final file3 = await writePageFile('downloads/101/raw_d', pngBlue);

      // Insert pages intentionally out of order (including multi-digit index)
      // and mix absolute and storage-relative paths.
      await seedComic(
        id: 101,
        title: 'Mixed Order Zip',
        pages: <_SeedPage>[
          _SeedPage(pageIndex: 10, path: file3.path),
          _SeedPage(pageIndex: 2, path: 'downloads/101/raw_c'),
          _SeedPage(pageIndex: 0, path: file0.path),
          _SeedPage(pageIndex: 1, path: file1.path),
        ],
      );

      await exportToDir(
        folder: outDir.path,
        comicIds: const <int>[101],
        exportType: exportTypeZip,
      );

      final entries = await outDir.list().toList();
      expect(entries, hasLength(1));
      final outFile = File(p.join(outDir.path, 'Mixed Order Zip.jpegs.zip'));
      expect(await outFile.exists(), isTrue);

      final archive = ZipDecoder().decodeBytes(
        await outFile.readAsBytes(),
        verify: true,
      );
      final files = archive.files.where((f) => f.isFile).toList();
      expect(
        files.map((f) => f.name).toList(),
        equals(<String>['0001.jpg', '0002.png', '0003.webp', '0004.png']),
      );
      expect(files[0].readBytes(), equals(_sampleJpegBytes));
      expect(files[1].readBytes(), equals(pngRed));
      expect(files[2].readBytes(), equals(_sampleWebpLosslessBytes));
      expect(files[3].readBytes(), equals(pngBlue));

      // Verify relative path file actually exists where expected.
      expect(await file2.exists(), isTrue);
    });

    test('exports .cbz (type 2) in ascending page_index order', () async {
      final storageRoot = await createTempDir('cbz_storage_');
      final outDir = await createTempDir('cbz_out_');
      await initStorage(root: storageRoot.path);

      final pngGreen = _createSolidPngBytes(
        width: 5,
        height: 5,
        r: 30,
        g: 190,
        b: 50,
      );

      final f1 = await writePageFile('downloads/202/p1.png', pngGreen);
      final f2 = await writePageFile(
        'downloads/202/p2.webp',
        _sampleWebpLossyBytes,
      );
      final f3 = await writePageFile('downloads/202/p3.jpg', _sampleJpegBytes);

      await seedComic(
        id: 202,
        title: 'Comic CBZ Test',
        pages: <_SeedPage>[
          _SeedPage(pageIndex: 3, path: f3.path),
          _SeedPage(pageIndex: 1, path: f1.path),
          _SeedPage(pageIndex: 2, path: f2.path),
        ],
      );

      await exportToDir(
        folder: outDir.path,
        comicIds: const <int>[202],
        exportType: exportTypeCbz,
      );

      final entries = await outDir.list().toList();
      expect(entries, hasLength(1));
      final outFile = File(p.join(outDir.path, 'Comic CBZ Test.cbz'));
      expect(await outFile.exists(), isTrue);

      final archive = ZipDecoder().decodeBytes(
        await outFile.readAsBytes(),
        verify: true,
      );
      final files = archive.files.where((f) => f.isFile).toList();
      expect(
        files.map((f) => f.name).toList(),
        equals(<String>['0001.png', '0002.webp', '0003.jpg', 'ComicInfo.xml']),
      );
      expect(files[0].readBytes(), equals(pngGreen));
      expect(files[1].readBytes(), equals(_sampleWebpLossyBytes));
      expect(files[2].readBytes(), equals(_sampleJpegBytes));
      final comicInfo = utf8.decode(files[3].readBytes()!);
      expect(comicInfo, contains('<Title>Comic CBZ Test</Title>'));
      expect(comicInfo, contains('<PageCount>3</PageCount>'));
      expect(
        comicInfo,
        contains(
          '<Web>https://example.invalid/photos-index-aid-202.html</Web>',
        ),
      );
    });

    test('exports streaming .pdf (type 3) with valid structure, page order, '
        'JPEG DCTDecode passthrough, and dart:ui WebP/PNG decoding', () async {
      final storageRoot = await createTempDir('pdf_storage_');
      final outDir = await createTempDir('pdf_out_');
      await initStorage(root: storageRoot.path);

      final pngRed = _createSolidPngBytes(
        width: 4,
        height: 6,
        r: 210,
        g: 25,
        b: 35,
      );
      final pngTransparent = _createSolidPngBytes(
        width: 3,
        height: 5,
        r: 10,
        g: 20,
        b: 200,
        a: 0,
      );

      final fJpeg = await writePageFile(
        'downloads/303/0.jpg',
        _sampleJpegBytes,
      );
      final fPng = await writePageFile('downloads/303/1.png', pngRed);
      final fWebp = await writePageFile(
        'downloads/303/2.webp',
        _sampleWebpLosslessBytes,
      );
      final fAlpha = await writePageFile('downloads/303/3.png', pngTransparent);

      // Insert intentionally out of order.
      await seedComic(
        id: 303,
        title: 'Mixed Formats PDF',
        pages: <_SeedPage>[
          _SeedPage(pageIndex: 3, path: fAlpha.path),
          _SeedPage(pageIndex: 1, path: fPng.path),
          _SeedPage(pageIndex: 2, path: fWebp.path),
          _SeedPage(pageIndex: 0, path: fJpeg.path),
        ],
      );

      await exportToDir(
        folder: outDir.path,
        comicIds: const <int>[303],
        exportType: exportTypePdf,
      );

      final entries = await outDir.list().toList();
      expect(entries, hasLength(1));
      final pdfFile = File(p.join(outDir.path, 'Mixed Formats PDF.pdf'));
      expect(await pdfFile.exists(), isTrue);

      final pdfBytes = await pdfFile.readAsBytes();
      final parsed = _inspectPdf(pdfBytes);

      expect(parsed.pageCount, 4);
      expect(parsed.pages, hasLength(4));

      // Page 0: 1x1 JPEG embedded directly via /DCTDecode.
      expect(parsed.pages[0].mediaBox, equals(<num>[0, 0, 1, 1]));
      expect(parsed.pages[0].imageWidth, 1);
      expect(parsed.pages[0].imageHeight, 1);
      expect(parsed.pages[0].colorSpace, '/DeviceRGB');
      expect(parsed.pages[0].filter, '/DCTDecode');
      expect(parsed.pages[0].streamBytes, equals(_sampleJpegBytes));

      // Page 1: 4x6 solid Red PNG decoded via dart:ui and zlib-compressed.
      expect(parsed.pages[1].mediaBox, equals(<num>[0, 0, 4, 6]));
      expect(parsed.pages[1].imageWidth, 4);
      expect(parsed.pages[1].imageHeight, 6);
      expect(parsed.pages[1].colorSpace, '/DeviceRGB');
      expect(parsed.pages[1].filter, '/FlateDecode');
      final page1Rgb = zlib.decode(parsed.pages[1].streamBytes);
      expect(page1Rgb, hasLength(4 * 6 * 3));
      for (var i = 0; i < page1Rgb.length; i += 3) {
        expect(page1Rgb[i], 210);
        expect(page1Rgb[i + 1], 25);
        expect(page1Rgb[i + 2], 35);
      }

      // Page 2: 1x1 WebP decoded via dart:ui and compressed with FlateDecode.
      expect(parsed.pages[2].mediaBox, equals(<num>[0, 0, 1, 1]));
      expect(parsed.pages[2].imageWidth, 1);
      expect(parsed.pages[2].imageHeight, 1);
      expect(parsed.pages[2].colorSpace, '/DeviceRGB');
      expect(parsed.pages[2].filter, '/FlateDecode');
      final page2Rgb = zlib.decode(parsed.pages[2].streamBytes);
      expect(page2Rgb, hasLength(3));

      // Page 3: 3x5 transparent PNG composited onto white background.
      expect(parsed.pages[3].mediaBox, equals(<num>[0, 0, 3, 5]));
      expect(parsed.pages[3].imageWidth, 3);
      expect(parsed.pages[3].imageHeight, 5);
      expect(parsed.pages[3].colorSpace, '/DeviceRGB');
      expect(parsed.pages[3].filter, '/FlateDecode');
      final page3Rgb = zlib.decode(parsed.pages[3].streamBytes);
      expect(page3Rgb, hasLength(3 * 5 * 3));
      for (var i = 0; i < page3Rgb.length; i++) {
        expect(page3Rgb[i], 255);
      }
    });
  });

  group('exportToDir filename safety and conflict avoidance', () {
    test(
      'sanitizes unsafe titles and avoids overwriting existing files',
      () async {
        final storageRoot = await createTempDir('names_storage_');
        final outDir = await createTempDir('names_out_');
        await initStorage(root: storageRoot.path);

        final p1 = await writePageFile('downloads/401/0.jpg', _sampleJpegBytes);
        final p2 = await writePageFile('downloads/402/0.jpg', _sampleJpegBytes);
        final p3 = await writePageFile('downloads/403/0.jpg', _sampleJpegBytes);
        final p4 = await writePageFile('downloads/404/0.jpg', _sampleJpegBytes);

        // Pre-populate an existing file to verify it is never overwritten.
        final sentinel = File(p.join(outDir.path, 'Duplicate Title.cbz'));
        await sentinel.writeAsString('KEEP_EXISTING_CONTENT');

        await seedComic(
          id: 401,
          title: 'Duplicate Title',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p1.path)],
        );
        await seedComic(
          id: 402,
          title: 'Duplicate Title',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p2.path)],
        );
        await seedComic(
          id: 403,
          title: '../bad:name*?"<>|\\path...',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p3.path)],
        );
        await seedComic(
          id: 404,
          title: 'CON',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p4.path)],
        );

        final p5 = await writePageFile('downloads/405/0.jpg', _sampleJpegBytes);
        await seedComic(
          id: 405,
          title: '   ...   ',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p5.path)],
        );

        await exportToDir(
          folder: outDir.path,
          comicIds: const <int>[401, 402, 403, 404, 405],
          exportType: exportTypeCbz,
        );

        // Existing sentinel file must be untouched.
        expect(await sentinel.readAsString(), 'KEEP_EXISTING_CONTENT');

        // Conflict suffixes allocated cleanly.
        expect(
          await File(p.join(outDir.path, 'Duplicate Title (1).cbz')).exists(),
          isTrue,
        );
        expect(
          await File(p.join(outDir.path, 'Duplicate Title (2).cbz')).exists(),
          isTrue,
        );

        // Windows reserved name prefixed, blank/dots title falls back to ID.
        expect(await File(p.join(outDir.path, '_CON.cbz')).exists(), isTrue);
        expect(
          await File(p.join(outDir.path, 'comic_405.cbz')).exists(),
          isTrue,
        );

        // All output entries reside directly in outDir with no temp files left.
        final allNames = (await outDir.list().toList())
            .map((e) => p.basename(e.path))
            .toList();
        expect(allNames, hasLength(6));
        expect(allNames.where((n) => n.endsWith('.tmp')), isEmpty);
        for (final name in allNames) {
          expect(name.contains('..'), isFalse);
          expect(RegExp(r'[<>:"/\\|?*]').hasMatch(name), isFalse);
        }
      },
    );
  });

  group('exportToDir validation and security', () {
    test('rejects invalid arguments and incomplete downloads', () async {
      final storageRoot = await createTempDir('incomplete_storage_');
      final outDir = await createTempDir('incomplete_out_');
      await initStorage(root: storageRoot.path);

      final validFile = await writePageFile(
        'downloads/500/0.jpg',
        _sampleJpegBytes,
      );

      // Invalid arguments.
      await expectLater(
        exportToDir(
          folder: outDir.path,
          comicIds: const <int>[500],
          exportType: 99,
        ),
        throwsArgumentError,
      );
      await expectLater(
        exportToDir(
          folder: outDir.path,
          comicIds: const <int>[],
          exportType: exportTypeZip,
        ),
        throwsArgumentError,
      );
      await expectLater(
        exportToDir(
          folder: '   ',
          comicIds: const <int>[500],
          exportType: exportTypeZip,
        ),
        throwsArgumentError,
      );

      // Missing comic ID.
      await expectLater(
        exportToDir(
          folder: outDir.path,
          comicIds: const <int>[99999],
          exportType: exportTypeCbz,
        ),
        throwsA(isA<ExportException>()),
      );

      // Status != 1 (still downloading).
      await seedComic(
        id: 501,
        title: 'Downloading',
        status: 0,
        pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: validFile.path)],
      );
      await expectLater(
        exportToDir(
          folder: outDir.path,
          comicIds: const <int>[501],
          exportType: exportTypeCbz,
        ),
        throwsA(isA<ExportException>()),
      );

      // Deleting == 1.
      await seedComic(
        id: 502,
        title: 'Deleting',
        deleting: 1,
        pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: validFile.path)],
      );
      await expectLater(
        exportToDir(
          folder: outDir.path,
          comicIds: const <int>[502],
          exportType: exportTypeCbz,
        ),
        throwsA(isA<ExportException>()),
      );

      // page_down < page_count.
      await seedComic(
        id: 503,
        title: 'Partial Count',
        pageCount: 2,
        pageDown: 1,
        pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: validFile.path)],
      );
      await expectLater(
        exportToDir(
          folder: outDir.path,
          comicIds: const <int>[503],
          exportType: exportTypeCbz,
        ),
        throwsA(isA<ExportException>()),
      );

      // Individual page status != 1.
      await seedComic(
        id: 504,
        title: 'Failed Page',
        pages: <_SeedPage>[
          _SeedPage(pageIndex: 0, path: validFile.path, status: 2),
        ],
      );
      await expectLater(
        exportToDir(
          folder: outDir.path,
          comicIds: const <int>[504],
          exportType: exportTypePdf,
        ),
        throwsA(isA<ExportException>()),
      );

      // Missing page file on disk.
      await seedComic(
        id: 505,
        title: 'Missing File',
        pages: <_SeedPage>[
          _SeedPage(
            pageIndex: 0,
            path: p.join(dataDir.path, 'downloads', '505', 'missing.jpg'),
          ),
        ],
      );
      await expectLater(
        exportToDir(
          folder: outDir.path,
          comicIds: const <int>[505],
          exportType: exportTypeZip,
        ),
        throwsA(isA<ExportException>()),
      );

      // Mixed batch containing a valid comic and an incomplete comic must fail
      // during pre-validation before writing any files.
      await seedComic(
        id: 506,
        title: 'Valid Comic',
        pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: validFile.path)],
      );
      await expectLater(
        exportToDir(
          folder: outDir.path,
          comicIds: const <int>[506, 501],
          exportType: exportTypeCbz,
        ),
        throwsA(isA<ExportException>()),
      );

      expect(await outDir.list().toList(), isEmpty);
    });

    test(
      'rejects arbitrary external files, path traversal, db files, and symlinks',
      () async {
        final storageRoot = await createTempDir('security_storage_');
        final externalDir = await createTempDir('security_external_');
        final outDir = await createTempDir('security_out_');
        await initStorage(root: storageRoot.path);

        final externalImage = File(p.join(externalDir.path, 'secret.jpg'));
        await externalImage.writeAsBytes(_sampleJpegBytes, flush: true);

        // Also place a sibling file directly under storageRoot (outside dart_v1).
        final siblingImage = File(p.join(storageRoot.path, 'sibling.jpg'));
        await siblingImage.writeAsBytes(_sampleJpegBytes, flush: true);

        // 1. Absolute path outside dataDir.
        await seedComic(
          id: 601,
          title: 'External Absolute',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: externalImage.path)],
        );
        await expectLater(
          exportToDir(
            folder: outDir.path,
            comicIds: const <int>[601],
            exportType: exportTypeZip,
          ),
          throwsA(isA<ExportException>()),
        );

        // 2. Relative path traversal escaping dart_v1.
        await seedComic(
          id: 602,
          title: 'Relative Traversal',
          pages: const <_SeedPage>[
            _SeedPage(pageIndex: 0, path: '../sibling.jpg'),
          ],
        );
        await expectLater(
          exportToDir(
            folder: outDir.path,
            comicIds: const <int>[602],
            exportType: exportTypeCbz,
          ),
          throwsA(isA<ExportException>()),
        );

        // 3. Internal SQLite database file inside dataDir.
        await seedComic(
          id: 603,
          title: 'Internal DB',
          pages: <_SeedPage>[
            _SeedPage(
              pageIndex: 0,
              path: p.join(dataDir.path, storageDbFileName),
            ),
          ],
        );
        await expectLater(
          exportToDir(
            folder: outDir.path,
            comicIds: const <int>[603],
            exportType: exportTypeZip,
          ),
          throwsA(isA<ExportException>()),
        );

        // 4. Symlink inside dataDir pointing to an external file (when OS allows).
        final symlinkPath = p.join(
          dataDir.path,
          'downloads',
          '604',
          'link.jpg',
        );
        await Directory(p.dirname(symlinkPath)).create(recursive: true);
        var symlinkCreated = false;
        try {
          await Link(symlinkPath).create(externalImage.path);
          symlinkCreated = true;
        } on FileSystemException {
          // Windows without Developer Mode / admin rights may disallow symlinks.
          symlinkCreated = false;
        }

        if (symlinkCreated) {
          await seedComic(
            id: 604,
            title: 'Symlink Escape',
            pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: symlinkPath)],
          );
          await expectLater(
            exportToDir(
              folder: outDir.path,
              comicIds: const <int>[604],
              exportType: exportTypePdf,
            ),
            throwsA(isA<ExportException>()),
          );
        }

        expect(await outDir.list().toList(), isEmpty);
      },
    );
  });

  group('exportToDir error cleanup', () {
    test(
      'cleans up temporary files when encoding fails mid-comic across all formats',
      () async {
        final storageRoot = await createTempDir('cleanup_storage_');
        final outDir = await createTempDir('cleanup_out_');
        await initStorage(root: storageRoot.path);

        final validPage = await writePageFile(
          'downloads/701/0.png',
          _createSolidPngBytes(width: 2, height: 2, r: 100, g: 150, b: 200),
        );
        final corruptPage = await writePageFile(
          'downloads/701/1.bin',
          utf8.encode('this is definitely not a valid image file'),
        );

        await seedComic(
          id: 701,
          title: 'Corrupt Second Page',
          pages: <_SeedPage>[
            _SeedPage(pageIndex: 0, path: validPage.path),
            _SeedPage(pageIndex: 1, path: corruptPage.path),
          ],
        );

        for (final type in const <int>[
          exportTypeZip,
          exportTypeCbz,
          exportTypePdf,
        ]) {
          await expectLater(
            exportToDir(
              folder: outDir.path,
              comicIds: const <int>[701],
              exportType: type,
            ),
            throwsA(isA<ExportException>()),
          );

          // Every failed export must leave zero partial or temporary files.
          expect(await outDir.list().toList(), isEmpty);
        }
      },
    );
  });

  group('exportToDir cooperative cancellation', () {
    test('aborts immediately when cancelToken is already cancelled', () async {
      final storageRoot = await createTempDir('pre_cancel_storage_');
      final outDir = await createTempDir('pre_cancel_out_');
      await initStorage(root: storageRoot.path);

      final p0 = await writePageFile('downloads/801/0.jpg', _sampleJpegBytes);
      await seedComic(
        id: 801,
        title: 'Pre Cancelled Comic',
        pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p0.path)],
      );

      final token = ExportCancelToken()..cancel();
      await expectLater(
        exportToDir(
          folder: outDir.path,
          comicIds: const <int>[801],
          exportType: exportTypePdf,
          cancelToken: token,
        ),
        throwsA(
          isA<ExportCancelledException>().having(
            (e) => e.completedCount,
            'completedCount',
            0,
          ),
        ),
      );

      expect(await outDir.list().toList(), isEmpty);
    });

    test(
      'cancels mid-page across ZIP, CBZ, and PDF and cleans all temp files',
      () async {
        final storageRoot = await createTempDir('mid_page_cancel_storage_');
        final outDir = await createTempDir('mid_page_cancel_out_');
        await initStorage(root: storageRoot.path);

        final png = _createSolidPngBytes(
          width: 4,
          height: 4,
          r: 40,
          g: 120,
          b: 200,
        );
        final pages = <_SeedPage>[];
        for (var i = 0; i < 4; i++) {
          final f = await writePageFile('downloads/802/$i.png', png);
          pages.add(_SeedPage(pageIndex: i, path: f.path));
        }

        await seedComic(id: 802, title: 'Cancel Mid Page Comic', pages: pages);

        for (final type in const <int>[
          exportTypeZip,
          exportTypeCbz,
          exportTypePdf,
        ]) {
          final token = ExportCancelToken();
          final seenPages = <int>[];

          await expectLater(
            exportToDir(
              folder: outDir.path,
              comicIds: const <int>[802],
              exportType: type,
              cancelToken: token,
              onProgress: (ExportProgress progress) {
                seenPages.add(progress.currentPage);
                if (progress.currentPage == 2) {
                  token.cancel();
                }
              },
            ),
            throwsA(
              isA<ExportCancelledException>().having(
                (e) => e.completedCount,
                'completedCount',
                0,
              ),
            ),
          );

          expect(seenPages, equals(<int>[1, 2]));
          expect(await outDir.list().toList(), isEmpty);

          final lockDir = Directory(p.join(dataDir.path, '.export_locks'));
          if (await lockDir.exists()) {
            expect(await lockDir.list().toList(), isEmpty);
          }
        }
      },
    );

    test(
      'preserves completed books and cleans unfinished temp files on mid-batch cancel',
      () async {
        final storageRoot = await createTempDir('mid_batch_cancel_storage_');
        await initStorage(root: storageRoot.path);

        final png1 = _createSolidPngBytes(
          width: 6,
          height: 4,
          r: 180,
          g: 50,
          b: 70,
        );
        final png2 = _createSolidPngBytes(
          width: 4,
          height: 6,
          r: 50,
          g: 180,
          b: 70,
        );

        final b1p0 = await writePageFile(
          'downloads/810/0.jpg',
          _sampleJpegBytes,
        );
        final b1p1 = await writePageFile('downloads/810/1.png', png1);
        await seedComic(
          id: 810,
          title: 'First Completed Book',
          pages: <_SeedPage>[
            _SeedPage(pageIndex: 0, path: b1p0.path),
            _SeedPage(pageIndex: 1, path: b1p1.path),
          ],
        );

        final b2Pages = <_SeedPage>[];
        for (var i = 0; i < 4; i++) {
          final f = await writePageFile('downloads/811/$i.png', png2);
          b2Pages.add(_SeedPage(pageIndex: i, path: f.path));
        }
        await seedComic(
          id: 811,
          title: 'Second Cancelled Book',
          pages: b2Pages,
        );

        const formatExpectations = <int, String>{
          exportTypeZip: 'First Completed Book.jpegs.zip',
          exportTypeCbz: 'First Completed Book.cbz',
          exportTypePdf: 'First Completed Book.pdf',
        };

        for (final entry in formatExpectations.entries) {
          final outDir = await createTempDir('mid_batch_out_${entry.key}_');
          final token = ExportCancelToken();

          await expectLater(
            exportToDir(
              folder: outDir.path,
              comicIds: const <int>[810, 811],
              exportType: entry.key,
              cancelToken: token,
              onProgress: (ExportProgress progress) {
                if (progress.currentComicId == 811 &&
                    progress.currentPage == 2) {
                  token.cancel();
                }
              },
            ),
            throwsA(
              isA<ExportCancelledException>().having(
                (e) => e.completedCount,
                'completedCount',
                1,
              ),
            ),
          );

          final names =
              (await outDir.list().toList())
                  .map((e) => p.basename(e.path))
                  .toList()
                ..sort();
          expect(names, equals(<String>[entry.value]));

          final preservedFile = File(p.join(outDir.path, entry.value));
          if (entry.key == exportTypePdf) {
            final parsed = _inspectPdf(await preservedFile.readAsBytes());
            expect(parsed.pageCount, 2);
          } else {
            final archive = ZipDecoder().decodeBytes(
              await preservedFile.readAsBytes(),
              verify: true,
            );
            expect(
              archive.files.where((f) => f.isFile).map((f) => f.name).toList(),
              equals(
                entry.key == exportTypeCbz
                    ? <String>['0001.jpg', '0002.png', 'ComicInfo.xml']
                    : <String>['0001.jpg', '0002.png'],
              ),
            );
          }
        }
      },
    );

    test(
      'keeps main isolate responsive while exporting multi-page ZIP archive',
      () async {
        final storageRoot = await createTempDir('zip_responsive_storage_');
        final outDir = await createTempDir('zip_responsive_out_');
        await initStorage(root: storageRoot.path);

        const pageCount = 40;
        const pageBytesLength = 256 * 1024;
        final syntheticJpeg = Uint8List(pageBytesLength);
        syntheticJpeg[0] = 0xFF;
        syntheticJpeg[1] = 0xD8;
        syntheticJpeg[2] = 0xFF;
        for (var i = 3; i < pageBytesLength - 2; i++) {
          syntheticJpeg[i] = i & 0xFF;
        }
        syntheticJpeg[pageBytesLength - 2] = 0xFF;
        syntheticJpeg[pageBytesLength - 1] = 0xD9;

        final pages = <_SeedPage>[];
        for (var i = 0; i < pageCount; i++) {
          final file = await writePageFile(
            'downloads/820/$i.jpg',
            syntheticJpeg,
          );
          pages.add(_SeedPage(pageIndex: i, path: file.path));
        }

        await seedComic(id: 820, title: 'Responsive Zip Comic', pages: pages);

        var timerTicks = 0;
        final seenPages = <int>[];
        final timer = Timer.periodic(
          const Duration(milliseconds: 4),
          (_) => timerTicks++,
        );

        try {
          await exportToDir(
            folder: outDir.path,
            comicIds: const <int>[820],
            exportType: exportTypeZip,
            onProgress: (ExportProgress progress) {
              seenPages.add(progress.currentPage);
            },
          );
        } finally {
          timer.cancel();
        }

        expect(timerTicks, greaterThan(0));
        expect(seenPages, equals(List<int>.generate(pageCount, (i) => i + 1)));

        final outFile = File(
          p.join(outDir.path, 'Responsive Zip Comic.jpegs.zip'),
        );
        expect(await outFile.exists(), isTrue);

        final archive = ZipDecoder().decodeBytes(
          await outFile.readAsBytes(),
          verify: true,
        );
        final files = archive.files.where((f) => f.isFile).toList();
        expect(files, hasLength(pageCount));
        expect(files.first.name, '0001.jpg');
        expect(files.last.name, '0040.jpg');
        expect(files.first.size, pageBytesLength);
      },
    );

    test(
      'cooperatively cancels multi-page ZIP export from main isolate timer and cleans temp files',
      () async {
        final storageRoot = await createTempDir('zip_timer_cancel_storage_');
        final outDir = await createTempDir('zip_timer_cancel_out_');
        await initStorage(root: storageRoot.path);

        const pageCount = 60;
        const pageBytesLength = 256 * 1024;
        final syntheticJpeg = Uint8List(pageBytesLength);
        syntheticJpeg[0] = 0xFF;
        syntheticJpeg[1] = 0xD8;
        syntheticJpeg[2] = 0xFF;
        for (var i = 3; i < pageBytesLength - 2; i++) {
          syntheticJpeg[i] = (i * 31) & 0xFF;
        }
        syntheticJpeg[pageBytesLength - 2] = 0xFF;
        syntheticJpeg[pageBytesLength - 1] = 0xD9;

        final pages = <_SeedPage>[];
        for (var i = 0; i < pageCount; i++) {
          final file = await writePageFile(
            'downloads/821/$i.jpg',
            syntheticJpeg,
          );
          pages.add(_SeedPage(pageIndex: i, path: file.path));
        }

        await seedComic(
          id: 821,
          title: 'Timer Cancelled Zip Comic',
          pages: pages,
        );

        final token = ExportCancelToken();
        Timer? cancelTimer;
        var cancelledAtMicros = false;
        var progressAfterCancel = 0;

        try {
          await expectLater(
            exportToDir(
              folder: outDir.path,
              comicIds: const <int>[821],
              exportType: exportTypeZip,
              cancelToken: token,
              onProgress: (ExportProgress progress) {
                if (cancelledAtMicros) {
                  progressAfterCancel++;
                }
                if (progress.currentPage == 1 && cancelTimer == null) {
                  cancelTimer = Timer(const Duration(milliseconds: 4), () {
                    cancelledAtMicros = true;
                    token.cancel();
                  });
                }
              },
            ),
            throwsA(
              isA<ExportCancelledException>().having(
                (e) => e.completedCount,
                'completedCount',
                0,
              ),
            ),
          );
        } finally {
          cancelTimer?.cancel();
        }

        expect(cancelledAtMicros, isTrue);
        expect(progressAfterCancel, 0);
        expect(await outDir.list().toList(), isEmpty);

        final lockDir = Directory(p.join(dataDir.path, '.export_locks'));
        if (await lockDir.exists()) {
          expect(await lockDir.list().toList(), isEmpty);
        }
      },
    );
  });

  group('exportToDir orphan temp cleanup and Android destination checks', () {
    test(
      'cleans only provably app-owned inactive orphan temp files and never touches user files',
      () async {
        final storageRoot = await createTempDir('orphan_storage_');
        final outDir = await createTempDir('orphan_out_');
        await initStorage(root: storageRoot.path);

        final canonicalOutDir = p.normalize(
          await outDir.resolveSymbolicLinks(),
        );
        final lockDir = Directory(p.join(dataDir.path, '.export_locks'));
        await lockDir.create(recursive: true);

        // 1. Provably app-owned, inactive orphan (unlocked session lock file).
        const deadNonce = '0123456789abcdef';
        const deadRunId = '999991_1700000000000000_1_$deadNonce';
        const deadLockName = 'export_run_$deadRunId.lock';
        const deadTmpName =
            '.wnacg_export_901_1700000000000000_1_$deadNonce.tmp';
        final deadLockFile = File(p.join(lockDir.path, deadLockName));
        await deadLockFile.writeAsString('', flush: true);
        final deadTmpFile = File(p.join(canonicalOutDir, deadTmpName));
        await deadTmpFile.writeAsString('partial-data', flush: true);

        // 2. Recorded entry WITHOUT lock file (fail-closed: must NOT delete).
        const noLockNonce = 'fedcba9876543210';
        const noLockRunId = '999992_1700000000000001_2_$noLockNonce';
        const noLockName = 'export_run_$noLockRunId.lock';
        const noLockTmpName =
            '.wnacg_export_902_1700000000000001_2_$noLockNonce.tmp';
        final noLockTmpFile = File(p.join(canonicalOutDir, noLockTmpName));
        await noLockTmpFile.writeAsString('keep-without-lock', flush: true);

        // 3. Unrelated user files (including .tmp and similar prefix).
        final userTmp = File(p.join(canonicalOutDir, 'user_draft.tmp'));
        await userTmp.writeAsString('USER_TMP', flush: true);
        final lookalikeTmp = File(
          p.join(canonicalOutDir, '.wnacg_export_fake_user.tmp'),
        );
        await lookalikeTmp.writeAsString('USER_LOOKALIKE', flush: true);
        final userPdf = File(p.join(canonicalOutDir, 'Existing Comic.pdf'));
        await userPdf.writeAsString('USER_PDF', flush: true);

        await writeProperty(
          'export_active_temp_files_v1',
          jsonEncode(<Map<String, Object?>>[
            <String, Object?>{
              'runId': deadRunId,
              'path': deadTmpFile.path,
              'folder': canonicalOutDir,
              'fileName': deadTmpName,
              'nonce': deadNonce,
              'lockFile': deadLockName,
              'pid': 999991,
              'createdAtMicros': 1700000000000000,
            },
            <String, Object?>{
              'runId': noLockRunId,
              'path': noLockTmpFile.path,
              'folder': canonicalOutDir,
              'fileName': noLockTmpName,
              'nonce': noLockNonce,
              'lockFile': noLockName,
              'pid': 999992,
              'createdAtMicros': 1700000000000001,
            },
          ]),
        );

        final deleted = await cleanupOrphanExportTempFiles();
        expect(deleted, 1);

        // Proven inactive orphan and its lock file were cleaned.
        expect(await deadTmpFile.exists(), isFalse);
        expect(await deadLockFile.exists(), isFalse);

        // Fail-closed entry without lock proof and all user files are untouched.
        expect(await noLockTmpFile.exists(), isTrue);
        expect(await noLockTmpFile.readAsString(), 'keep-without-lock');
        expect(await userTmp.readAsString(), 'USER_TMP');
        expect(await lookalikeTmp.readAsString(), 'USER_LOOKALIKE');
        expect(await userPdf.readAsString(), 'USER_PDF');
      },
    );

    test(
      'never deletes temp files belonging to an active in-progress export or symlinks',
      () async {
        final storageRoot = await createTempDir('active_protect_storage_');
        final outDir = await createTempDir('active_protect_out_');
        final externalDir = await createTempDir('active_protect_ext_');
        await initStorage(root: storageRoot.path);

        final p0 = await writePageFile('downloads/903/0.jpg', _sampleJpegBytes);
        final p1 = await writePageFile('downloads/903/1.jpg', _sampleJpegBytes);
        await seedComic(
          id: 903,
          title: 'Active Export Comic',
          pages: <_SeedPage>[
            _SeedPage(pageIndex: 0, path: p0.path),
            _SeedPage(pageIndex: 1, path: p1.path),
          ],
        );

        // If OS allows symlinks, also register a ledger entry pointing at a
        // symlink to an external file to verify orphan cleanup refuses symlinks.
        final canonicalOutDir = p.normalize(
          await outDir.resolveSymbolicLinks(),
        );
        final lockDir = Directory(p.join(dataDir.path, '.export_locks'));
        await lockDir.create(recursive: true);
        final externalSecret = File(
          p.join(externalDir.path, 'user_secret.dat'),
        );
        await externalSecret.writeAsString('DO_NOT_DELETE', flush: true);

        const symNonce = '1122334455667788';
        const symRunId = '999993_1700000000000002_3_$symNonce';
        const symLockName = 'export_run_$symRunId.lock';
        const symTmpName = '.wnacg_export_904_1700000000000002_3_$symNonce.tmp';
        final symPath = p.join(canonicalOutDir, symTmpName);
        var symlinkCreated = false;
        try {
          await Link(symPath).create(externalSecret.path);
          symlinkCreated = true;
        } on FileSystemException {
          symlinkCreated = false;
        }
        if (symlinkCreated) {
          await File(p.join(lockDir.path, symLockName)).writeAsString('');
          await writeProperty(
            'export_active_temp_files_v1',
            jsonEncode(<Map<String, Object?>>[
              <String, Object?>{
                'runId': symRunId,
                'path': symPath,
                'folder': canonicalOutDir,
                'fileName': symTmpName,
                'nonce': symNonce,
                'lockFile': symLockName,
                'pid': 999993,
                'createdAtMicros': 1700000000000002,
              },
            ]),
          );
        }

        Future<int>? midExportCleanupFuture;
        await exportToDir(
          folder: outDir.path,
          comicIds: const <int>[903],
          exportType: exportTypeCbz,
          onProgress: (ExportProgress progress) {
            if (progress.currentPage == 1) {
              midExportCleanupFuture ??= cleanupOrphanExportTempFiles();
            }
          },
        );

        expect(midExportCleanupFuture, isNotNull);
        final midExportCleanupDeleted = await midExportCleanupFuture!;
        expect(midExportCleanupDeleted, 0);
        expect(
          await File(p.join(outDir.path, 'Active Export Comic.cbz')).exists(),
          isTrue,
        );
        expect(await externalSecret.readAsString(), 'DO_NOT_DELETE');
        if (symlinkCreated) {
          expect(
            await FileSystemEntity.type(symPath, followLinks: false),
            FileSystemEntityType.link,
          );
        }
      },
    );

    test(
      'rejects non-tree Android SAF content:// URI destination cleanly without writing',
      () async {
        final storageRoot = await createTempDir('saf_storage_');
        await initStorage(root: storageRoot.path);

        final p0 = await writePageFile('downloads/905/0.jpg', _sampleJpegBytes);
        await seedComic(
          id: 905,
          title: 'SAF Uri Check',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p0.path)],
        );

        await expectLater(
          exportToDir(
            folder:
                'content://com.android.externalstorage.documents/document/primary%3ADownload',
            comicIds: const <int>[905],
            exportType: exportTypeCbz,
          ),
          throwsA(
            isA<ExportException>().having(
              (e) => e.message,
              'message',
              contains('content://'),
            ),
          ),
        );
      },
    );
  });

  group('exportToDir preflight batching and parallel validation', () {
    test(
      'chunks preflight SQLite queries across >chunkSize comics and exports all',
      () async {
        final storageRoot = await createTempDir('preflight_chunk_storage_');
        final outDir = await createTempDir('preflight_chunk_out_');
        await initStorage(root: storageRoot.path);

        final comicIds = <int>[1001, 1002, 1003, 1004, 1005];
        for (final id in comicIds) {
          final p0 = await writePageFile(
            'downloads/$id/0.jpg',
            _sampleJpegBytes,
          );
          final p1 = await writePageFile(
            'downloads/$id/1.jpg',
            _sampleJpegBytes,
          );
          await seedComic(
            id: id,
            title: 'Chunked Comic $id',
            pages: <_SeedPage>[
              _SeedPage(pageIndex: 0, path: p0.path),
              _SeedPage(pageIndex: 1, path: p1.path),
            ],
          );
        }

        exportPreflightChunkSizeForTest = 2;
        addTearDown(() => exportPreflightChunkSizeForTest = 500);
        resetDebugExportPreflightQueryCountForTest();

        await exportToDir(
          folder: outDir.path,
          comicIds: comicIds,
          exportType: exportTypeCbz,
        );

        // 5 comics with chunk size 2 => 3 chunks x 2 queries (downloads + pages) = 6 queries.
        expect(debugExportPreflightQueryCountForTest, 6);
        for (final id in comicIds) {
          expect(
            await File(p.join(outDir.path, 'Chunked Comic $id.cbz')).exists(),
            isTrue,
          );
        }
      },
    );

    test(
      'rejects symlinked parent directory escaping dataDir with cached parent resolution',
      () async {
        final storageRoot = await createTempDir('preflight_symparent_storage_');
        final outsideDir = await createTempDir('preflight_symparent_outside_');
        final outDir = await createTempDir('preflight_symparent_out_');
        await initStorage(root: storageRoot.path);

        final outsidePage = File(p.join(outsideDir.path, '0.jpg'));
        await outsidePage.writeAsBytes(_sampleJpegBytes, flush: true);

        final downloadsParent = Directory(p.join(dataDir.path, 'downloads'));
        await downloadsParent.create(recursive: true);
        final symComicDir = Link(p.join(downloadsParent.path, '1101'));
        try {
          await symComicDir.create(outsideDir.path);
        } on FileSystemException {
          // Symlink creation may require elevated permissions on some Windows hosts.
          return;
        }

        final escapedPagePath = p.join(symComicDir.path, '0.jpg');
        await seedComic(
          id: 1101,
          title: 'Escaped Parent Symlink',
          pages: <_SeedPage>[
            _SeedPage(pageIndex: 0, path: escapedPagePath),
            _SeedPage(pageIndex: 1, path: escapedPagePath),
          ],
        );

        await expectLater(
          exportToDir(
            folder: outDir.path,
            comicIds: const <int>[1101],
            exportType: exportTypeCbz,
          ),
          throwsA(
            isA<ExportException>().having(
              (e) => e.message,
              'message',
              contains('outside app storage'),
            ),
          ),
        );
      },
    );

    test(
      'rejects broken leaf symlink cleanly as missing file ExportException',
      () async {
        final storageRoot = await createTempDir(
          'preflight_brokenleaf_storage_',
        );
        final outDir = await createTempDir('preflight_brokenleaf_out_');
        await initStorage(root: storageRoot.path);

        final comicDir = Directory(p.join(dataDir.path, 'downloads', '1102'));
        await comicDir.create(recursive: true);
        final brokenLink = Link(p.join(comicDir.path, '0.jpg'));
        try {
          await brokenLink.create(p.join(comicDir.path, 'nonexistent.jpg'));
        } on FileSystemException {
          return;
        }

        await seedComic(
          id: 1102,
          title: 'Broken Leaf Symlink',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: brokenLink.path)],
        );

        await expectLater(
          exportToDir(
            folder: outDir.path,
            comicIds: const <int>[1102],
            exportType: exportTypeCbz,
          ),
          throwsA(
            isA<ExportException>().having(
              (e) => e.message,
              'message',
              contains('missing or not a regular file'),
            ),
          ),
        );
      },
    );

    test(
      'reports deterministic earliest comic/page error under concurrent validation',
      () async {
        final storageRoot = await createTempDir('preflight_deterr_storage_');
        final outDir = await createTempDir('preflight_deterr_out_');
        await initStorage(root: storageRoot.path);

        final c1p0 = await writePageFile(
          'downloads/1201/0.jpg',
          _sampleJpegBytes,
        );
        final missingC1p1 = p.join(dataDir.path, 'downloads', '1201', '1.jpg');
        await seedComic(
          id: 1201,
          title: 'Comic One',
          pages: <_SeedPage>[
            _SeedPage(pageIndex: 0, path: c1p0.path),
            _SeedPage(pageIndex: 1, path: missingC1p1),
          ],
        );

        final missingC2p0 = p.join(dataDir.path, 'downloads', '1202', '0.jpg');
        await seedComic(
          id: 1202,
          title: 'Comic Two',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: missingC2p0)],
        );

        await expectLater(
          exportToDir(
            folder: outDir.path,
            comicIds: const <int>[1201, 1202],
            exportType: exportTypeCbz,
          ),
          throwsA(
            isA<ExportException>().having(
              (e) => e.message,
              'message',
              allOf(contains('Comic 1201'), contains('page 1')),
            ),
          ),
        );
      },
    );

    test(
      'honors ExportCancelToken during preflight without writing output files',
      () async {
        final storageRoot = await createTempDir('preflight_cancel_storage_');
        final outDir = await createTempDir('preflight_cancel_out_');
        await initStorage(root: storageRoot.path);

        final p0 = await writePageFile(
          'downloads/1301/0.jpg',
          _sampleJpegBytes,
        );
        await seedComic(
          id: 1301,
          title: 'Cancelled Preflight',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p0.path)],
        );

        final cancelToken = ExportCancelToken()..cancel();
        await expectLater(
          exportToDir(
            folder: outDir.path,
            comicIds: const <int>[1301],
            exportType: exportTypeCbz,
            cancelToken: cancelToken,
          ),
          throwsA(isA<ExportCancelledException>()),
        );

        expect(await outDir.list().toList(), isEmpty);
      },
    );

    test(
      'benchmark: batched preflight validates 20 comics x 200 pages in 2 SQLite queries',
      () async {
        final storageRoot = await createTempDir('preflight_bench_storage_');
        final outDir = await createTempDir('preflight_bench_out_');
        await initStorage(root: storageRoot.path);

        const comicCount = 20;
        const pagesPerComic = 200;
        final comicIds = <int>[];

        await db.transaction((txn) async {
          for (var c = 0; c < comicCount; c++) {
            final comicId = 2000 + c;
            comicIds.add(comicId);
            final comicDir = Directory(
              p.join(dataDir.path, 'downloads', '$comicId'),
            );
            await comicDir.create(recursive: true);

            await txn.insert('downloads', <String, Object?>{
              'id': comicId,
              'host': 'https://example.invalid',
              'cover': '',
              'title': 'Bench Comic $comicId',
              'status': 1,
              'cover_download': 1,
              'fetched_info': 1,
              'fetch_page': 1,
              'page_count': pagesPerComic,
              'page_down': pagesPerComic,
              'deleting': 0,
              'cover_path': '',
              'labels_json': '[]',
              'tags_json': '[]',
              'description': '',
              'created_at': 1000 + c,
              'updated_at': 1000 + c,
            });

            final batch = txn.batch();
            for (var i = 0; i < pagesPerComic; i++) {
              final pageFile = File(p.join(comicDir.path, '$i.jpg'));
              await pageFile.writeAsBytes(_sampleJpegBytes);
              batch.insert('download_pages', <String, Object?>{
                'comic_id': comicId,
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
            await batch.commit(noResult: true);
          }
        });

        resetDebugExportPreflightQueryCountForTest();
        final cancelToken = ExportCancelToken();
        final sw = Stopwatch()..start();
        try {
          await exportToDir(
            folder: outDir.path,
            comicIds: comicIds,
            exportType: exportTypeCbz,
            cancelToken: cancelToken,
            onProgress: (ExportProgress progress) {
              // Stop right after preflight completes and first progress fires.
              if (progress.totalPages == comicCount * pagesPerComic) {
                sw.stop();
                cancelToken.cancel();
              }
            },
          );
        } on ExportCancelledException {
          // Expected: benchmark measures preflight phase only.
        }
        if (sw.isRunning) {
          sw.stop();
        }

        // 20 comics < 500 chunk size => exactly 2 SQLite queries (downloads + download_pages).
        expect(debugExportPreflightQueryCountForTest, 2);
        // ignore: avoid_print
        print(
          '[BENCH] export preflight (20 comics x 200 pages = 4000 pages): '
          '${sw.elapsedMilliseconds}ms, queries=$debugExportPreflightQueryCountForTest',
        );
      },
    );
  });

  group('CBZ ComicInfo.xml metadata embedding', () {
    test(
      'embeds ComicInfo v2.0 fields with XML escaping and control-char stripping',
      () async {
        final storageRoot = await createTempDir('comicinfo_storage_');
        final outDir = await createTempDir('comicinfo_out_');
        await initStorage(root: storageRoot.path);

        final p0 = await writePageFile('downloads/701/0.jpg', _sampleJpegBytes);
        final p1 = await writePageFile('downloads/701/1.jpg', _sampleJpegBytes);

        await seedComic(
          id: 701,
          title: 'Tom & Jerry <Special> "1"\u0000\u0007',
          host: 'https://mirror.example.invalid///',
          description: "Line 1 & <tag> 'quote'\nLine 2\u000B\u001F",
          labelsJson: jsonEncode(<String>['同人志', '汉化 & 精选']),
          tagsJson: jsonEncode(<String>['tag<1>', 'tag"2"', '']),
          pages: <_SeedPage>[
            _SeedPage(pageIndex: 0, path: p0.path),
            _SeedPage(pageIndex: 1, path: p1.path),
          ],
        );

        await exportToDir(
          folder: outDir.path,
          comicIds: const <int>[701],
          exportType: exportTypeCbz,
        );

        final outFiles = outDir.listSync().whereType<File>().toList();
        expect(outFiles, hasLength(1));
        final archive = ZipDecoder().decodeBytes(
          await outFiles.single.readAsBytes(),
          verify: true,
        );
        final comicInfoEntry = archive.files.firstWhere(
          (f) => f.name == 'ComicInfo.xml',
        );
        final xml = utf8.decode(comicInfoEntry.readBytes()!);

        expect(xml, startsWith('<?xml version="1.0" encoding="UTF-8"?>'));
        expect(
          xml,
          contains(
            '<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" '
            'xmlns:xsd="http://www.w3.org/2001/XMLSchema">',
          ),
        );
        expect(
          xml,
          contains(
            '<Title>Tom &amp; Jerry &lt;Special&gt; &quot;1&quot;</Title>',
          ),
        );
        expect(
          xml,
          contains(
            '<Summary>Line 1 &amp; &lt;tag&gt; &apos;quote&apos;\nLine 2</Summary>',
          ),
        );
        expect(xml, contains('<Genre>同人志, 汉化 &amp; 精选</Genre>'));
        expect(xml, contains('<Tags>tag&lt;1&gt;, tag&quot;2&quot;</Tags>'));
        expect(xml, contains('<PageCount>2</PageCount>'));
        expect(
          xml,
          contains(
            '<Web>https://mirror.example.invalid/photos-index-aid-701.html</Web>',
          ),
        );
        expect(
          xml.codeUnits.any(
            (c) => c < 0x20 && c != 0x09 && c != 0x0A && c != 0x0D,
          ),
          isFalse,
        );
      },
    );

    test(
      'omits empty optional elements, tolerates malformed JSON, and omits ComicInfo.xml in ZIP',
      () async {
        final storageRoot = await createTempDir('comicinfo_empty_storage_');
        final outDir = await createTempDir('comicinfo_empty_out_');
        await initStorage(root: storageRoot.path);

        final p0 = await writePageFile('downloads/702/0.jpg', _sampleJpegBytes);
        await seedComic(
          id: 702,
          title: 'Minimal Comic',
          host: 'ftp://unsupported.invalid',
          description: '   ',
          labelsJson: '{bad json',
          tagsJson: 'not-a-list',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p0.path)],
        );

        await exportToDir(
          folder: outDir.path,
          comicIds: const <int>[702],
          exportType: exportTypeCbz,
        );
        await exportToDir(
          folder: outDir.path,
          comicIds: const <int>[702],
          exportType: exportTypeZip,
        );

        final cbzArchive = ZipDecoder().decodeBytes(
          await File(p.join(outDir.path, 'Minimal Comic.cbz')).readAsBytes(),
          verify: true,
        );
        final xml = utf8.decode(
          cbzArchive.files
              .firstWhere((f) => f.name == 'ComicInfo.xml')
              .readBytes()!,
        );
        expect(xml, contains('<Title>Minimal Comic</Title>'));
        expect(xml, contains('<PageCount>1</PageCount>'));
        expect(xml, isNot(contains('<Summary>')));
        expect(xml, isNot(contains('<Genre>')));
        expect(xml, isNot(contains('<Tags>')));
        expect(xml, isNot(contains('<Web>')));

        final zipArchive = ZipDecoder().decodeBytes(
          await File(
            p.join(outDir.path, 'Minimal Comic.jpegs.zip'),
          ).readAsBytes(),
          verify: true,
        );
        expect(
          zipArchive.files.any((f) => f.name == 'ComicInfo.xml'),
          isFalse,
          reason: '.jpegs.zip must not contain ComicInfo.xml',
        );
      },
    );
  });

  group('Android SAF export staging and streaming', () {
    const safTreeUri =
        'content://com.android.externalstorage.documents/tree/primary%3ADownload%2Fwnacg';

    test(
      'stages in app-private storage, streams to SAF with conflict numbering, and deletes temp files',
      () async {
        final storageRoot = await createTempDir('saf_storage_');
        final safTargetDir = await createTempDir('saf_target_');
        await initStorage(root: storageRoot.path);

        final p1 = await writePageFile('downloads/801/0.jpg', _sampleJpegBytes);
        final p2 = await writePageFile('downloads/802/0.jpg', _sampleJpegBytes);
        await seedComic(
          id: 801,
          title: 'Same SAF Title',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p1.path)],
        );
        await seedComic(
          id: 802,
          title: 'Same SAF Title',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p2.path)],
        );

        final bridge = _FakeSafExportBridge(targetDir: safTargetDir);
        debugSafExportBridgeOverride = bridge;

        await exportToDir(
          folder: safTreeUri,
          comicIds: const <int>[801, 802],
          exportType: exportTypeCbz,
        );

        final writtenNames =
            safTargetDir.listSync().map((e) => p.basename(e.path)).toList()
              ..sort();
        expect(
          writtenNames,
          equals(<String>['Same SAF Title (1).cbz', 'Same SAF Title.cbz']),
        );

        // Staged temp directory must have zero leftover temp files.
        final stagingDir = Directory(p.join(dataDir.path, '.export_staging'));
        expect(
          stagingDir.existsSync()
              ? stagingDir.listSync()
              : const <FileSystemEntity>[],
          isEmpty,
        );
      },
    );

    test(
      'cancelling mid-SAF-export deletes partial SAF file and staged temp while preserving completed comic',
      () async {
        final storageRoot = await createTempDir('saf_cancel_storage_');
        final safTargetDir = await createTempDir('saf_cancel_target_');
        await initStorage(root: storageRoot.path);

        final p1 = await writePageFile('downloads/811/0.jpg', _sampleJpegBytes);
        final p2 = await writePageFile('downloads/812/0.jpg', _sampleJpegBytes);
        await seedComic(
          id: 811,
          title: 'First SAF Comic',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p1.path)],
        );
        await seedComic(
          id: 812,
          title: 'Second SAF Comic',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p2.path)],
        );

        final token = ExportCancelToken();
        final bridge = _FakeSafExportBridge(
          targetDir: safTargetDir,
          onWriteStart: (int callIndex, String transferId) {
            if (callIndex == 2) {
              token.cancel();
            }
          },
        );
        debugSafExportBridgeOverride = bridge;

        await expectLater(
          () => exportToDir(
            folder: safTreeUri,
            comicIds: const <int>[811, 812],
            exportType: exportTypeCbz,
            cancelToken: token,
          ),
          throwsA(
            isA<ExportCancelledException>().having(
              (e) => e.completedCount,
              'completedCount',
              1,
            ),
          ),
        );

        final writtenNames =
            safTargetDir.listSync().map((e) => p.basename(e.path)).toList()
              ..sort();
        expect(writtenNames, equals(<String>['First SAF Comic.cbz']));
        expect(bridge.beginBatchExportCalls, 1);
        expect(bridge.endBatchExportCalls, 1);
        expect(bridge.endedSessionIds, hasLength(1));
        final stagingDir = Directory(p.join(dataDir.path, '.export_staging'));
        expect(
          stagingDir.existsSync()
              ? stagingDir.listSync()
              : const <FileSystemEntity>[],
          isEmpty,
        );
      },
    );

    test(
      'fails cleanly before staging when SAF permission is revoked',
      () async {
        final storageRoot = await createTempDir('saf_revoked_storage_');
        final safTargetDir = await createTempDir('saf_revoked_target_');
        await initStorage(root: storageRoot.path);

        final p1 = await writePageFile('downloads/821/0.jpg', _sampleJpegBytes);
        await seedComic(
          id: 821,
          title: 'Revoked SAF Comic',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p1.path)],
        );

        debugSafExportBridgeOverride = _FakeSafExportBridge(
          targetDir: safTargetDir,
          accessible: false,
          inaccessibleReason: 'revoked',
        );

        await expectLater(
          () => exportToDir(
            folder: safTreeUri,
            comicIds: const <int>[821],
            exportType: exportTypeCbz,
          ),
          throwsA(
            isA<ExportException>().having(
              (e) => e.message,
              'message',
              contains('Android SAF export folder access revoked'),
            ),
          ),
        );
        expect(safTargetDir.listSync(), isEmpty);
      },
    );

    test(
      'batch SAF export queries access and children once across N comics in M-file folder and closes session',
      () async {
        const existingFileCount = 25;
        const comicCount = 10;
        final storageRoot = await createTempDir('saf_batch_count_storage_');
        final safTargetDir = await createTempDir('saf_batch_count_target_');
        await initStorage(root: storageRoot.path);

        // Pre-populate M existing files in the SAF folder, including a
        // case-insensitive collision for the first comic title.
        await File(
          p.join(safTargetDir.path, 'batch comic 1.cbz'),
        ).writeAsBytes(const <int>[1, 2, 3]);
        for (var i = 1; i < existingFileCount; i++) {
          await File(
            p.join(safTargetDir.path, 'existing_$i.cbz'),
          ).writeAsBytes(const <int>[1, 2, 3]);
        }

        final comicIds = <int>[];
        for (var i = 1; i <= comicCount; i++) {
          final id = 900 + i;
          comicIds.add(id);
          final page = await writePageFile(
            'downloads/$id/0.jpg',
            _sampleJpegBytes,
          );
          await seedComic(
            id: id,
            title: 'Batch Comic $i',
            pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: page.path)],
          );
        }

        final bridge = _FakeSafExportBridge(targetDir: safTargetDir);
        debugSafExportBridgeOverride = bridge;

        await exportToDir(
          folder: safTreeUri,
          comicIds: comicIds,
          exportType: exportTypeCbz,
        );

        expect(bridge.beginBatchExportCalls, 1);
        expect(bridge.endBatchExportCalls, 1);
        expect(bridge.checkTreeAccessCalls, 0);
        expect(bridge.accessQueryCount, 1);
        expect(bridge.childListQueryCount, 1);
        expect(bridge.scannedRowCount, existingFileCount);
        expect(bridge.writeCalls, comicCount);
        expect(bridge.writeSessionIds, hasLength(comicCount));
        final sessionId = bridge.writeSessionIds.first;
        expect(sessionId, isNotNull);
        expect(
          bridge.writeSessionIds.every((id) => id == sessionId),
          isTrue,
          reason: 'All commits in one exportToDir run must reuse one sessionId',
        );
        expect(bridge.endedSessionIds, equals(<String>[sessionId!]));
        expect(
          File(p.join(safTargetDir.path, 'Batch Comic 1 (1).cbz')).existsSync(),
          isTrue,
        );
        expect(
          File(p.join(safTargetDir.path, 'Batch Comic 10.cbz')).existsSync(),
          isTrue,
        );
      },
    );

    test(
      'mid-batch SAF permission revocation surfaces ExportException and closes batch session',
      () async {
        final storageRoot = await createTempDir('saf_mid_revoked_storage_');
        final safTargetDir = await createTempDir('saf_mid_revoked_target_');
        await initStorage(root: storageRoot.path);

        final p1 = await writePageFile('downloads/951/0.jpg', _sampleJpegBytes);
        final p2 = await writePageFile('downloads/952/0.jpg', _sampleJpegBytes);
        await seedComic(
          id: 951,
          title: 'Before Revoke',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p1.path)],
        );
        await seedComic(
          id: 952,
          title: 'After Revoke',
          pages: <_SeedPage>[_SeedPage(pageIndex: 0, path: p2.path)],
        );

        final bridge = _FakeSafExportBridge(
          targetDir: safTargetDir,
          onWriteStart: (int callIndex, String transferId) {
            if (callIndex == 2) {
              throw PlatformException(
                code: 'SAF_PERMISSION_REVOKED',
                message: 'Permission revoked mid-batch.',
              );
            }
          },
        );
        debugSafExportBridgeOverride = bridge;

        await expectLater(
          () => exportToDir(
            folder: safTreeUri,
            comicIds: const <int>[951, 952],
            exportType: exportTypeCbz,
          ),
          throwsA(
            isA<ExportException>().having(
              (e) => e.message,
              'message',
              contains('Android SAF export folder access revoked'),
            ),
          ),
        );

        expect(bridge.beginBatchExportCalls, 1);
        expect(bridge.endBatchExportCalls, 1);
        expect(bridge.endedSessionIds, hasLength(1));
        expect(
          File(p.join(safTargetDir.path, 'Before Revoke.cbz')).existsSync(),
          isTrue,
        );
        expect(
          File(p.join(safTargetDir.path, 'After Revoke.cbz')).existsSync(),
          isFalse,
        );
      },
    );
  });
}

class _FakeSafExportBridge implements SafExportBridge {
  _FakeSafExportBridge({
    required this.targetDir,
    this.accessible = true,
    this.inaccessibleReason,
    this.onWriteStart,
  });

  final Directory targetDir;
  bool accessible;
  String? inaccessibleReason;
  final void Function(int callIndex, String transferId)? onWriteStart;
  final Set<String> cancelledTransfers = <String>{};
  final Map<String, ({String treeUri, Set<String> normalizedNames})> _sessions =
      <String, ({String treeUri, Set<String> normalizedNames})>{};
  int _sessionSeq = 0;
  int checkTreeAccessCalls = 0;
  int beginBatchExportCalls = 0;
  int endBatchExportCalls = 0;
  int accessQueryCount = 0;
  int childListQueryCount = 0;
  int scannedRowCount = 0;
  int writeCalls = 0;
  final List<String?> writeSessionIds = <String?>[];
  final List<String> endedSessionIds = <String>[];

  @override
  Future<SafPickedTree?> pickTree({String? previousTreeUri}) async => null;

  @override
  Future<SafTreeAccessResult> checkTreeAccess(String treeUri) async {
    checkTreeAccessCalls++;
    accessQueryCount++;
    return SafTreeAccessResult(
      accessible: accessible,
      displayLabel: 'Download / wnacg',
      reason: accessible ? null : (inaccessibleReason ?? 'revoked'),
    );
  }

  @override
  Future<bool> releaseTree(String treeUri) async {
    _sessions.removeWhere((_, value) => value.treeUri == treeUri);
    return true;
  }

  @override
  Future<SafBatchExportSession> beginBatchExport(String treeUri) async {
    beginBatchExportCalls++;
    accessQueryCount++;
    if (!accessible) {
      return SafBatchExportSession(
        accessible: false,
        displayLabel: 'Download / wnacg',
        reason: inaccessibleReason ?? 'revoked',
      );
    }
    final normalizedNames = _scanChildDisplayNames();
    final sessionId = 'saf_session_${++_sessionSeq}';
    _sessions[sessionId] = (treeUri: treeUri, normalizedNames: normalizedNames);
    return SafBatchExportSession(
      accessible: true,
      sessionId: sessionId,
      displayLabel: 'Download / wnacg',
    );
  }

  @override
  Future<void> endBatchExport(String sessionId) async {
    endBatchExportCalls++;
    endedSessionIds.add(sessionId);
    _sessions.remove(sessionId);
  }

  Set<String> _scanChildDisplayNames() {
    childListQueryCount++;
    final entries = targetDir.existsSync()
        ? targetDir.listSync()
        : const <FileSystemEntity>[];
    scannedRowCount += entries.length;
    return entries
        .map((e) => p.basename(e.path).trim().toLowerCase())
        .where((name) => name.isNotEmpty)
        .toSet();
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
    writeCalls++;
    writeSessionIds.add(sessionId);
    onWriteStart?.call(writeCalls, transferId);
    if (cancelledTransfers.contains(transferId)) {
      throw PlatformException(code: 'SAF_CANCELLED', message: 'Cancelled');
    }
    final session = sessionId != null ? _sessions[sessionId] : null;
    final Set<String> normalizedNames;
    if (session != null && session.treeUri == treeUri) {
      normalizedNames = session.normalizedNames;
    } else {
      accessQueryCount++;
      if (!accessible) {
        throw PlatformException(
          code: 'SAF_PERMISSION_REVOKED',
          message: 'Revoked',
        );
      }
      normalizedNames = _scanChildDisplayNames();
    }
    var suffix = 0;
    late String candidate;
    while (true) {
      candidate = suffix == 0
          ? '$baseName$extension'
          : '$baseName ($suffix)$extension';
      if (!normalizedNames.contains(candidate.toLowerCase())) {
        break;
      }
      suffix++;
    }
    final dest = File(p.join(targetDir.path, candidate));
    await File(sourcePath).copy(dest.path);
    if (cancelledTransfers.contains(transferId)) {
      if (dest.existsSync()) {
        await dest.delete();
      }
      throw PlatformException(code: 'SAF_CANCELLED', message: 'Cancelled');
    }
    if (session != null && session.treeUri == treeUri) {
      session.normalizedNames.add(candidate.trim().toLowerCase());
    }
    return SafWriteResult(
      documentUri:
          '$treeUri/document/${Uri.encodeComponent(p.basename(dest.path))}',
      fileName: p.basename(dest.path),
    );
  }

  @override
  Future<void> cancelTransfer(String transferId) async {
    cancelledTransfers.add(transferId);
  }
}

class _SeedPage {
  final int pageIndex;
  final String path;
  final int width;
  final int height;
  final String format;
  final int status;

  const _SeedPage({
    required this.pageIndex,
    required this.path,
    this.status = 1,
  }) : width = 0,
       height = 0,
       format = '';
}

/// Generates a minimal, spec-compliant 8-bit PNG (RGB or RGBA) filled with a
/// uniform color.
Uint8List _createSolidPngBytes({
  required int width,
  required int height,
  required int r,
  required int g,
  required int b,
  int a = 255,
}) {
  if (a < 255) {
    return encodeSolidRgbaPng(
      width: width,
      height: height,
      r: r,
      g: g,
      b: b,
      a: a,
    );
  }
  return encodeSolidRgbPng(width: width, height: height, r: r, g: g, b: b);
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

/// Validates PDF 1.4 header, xref table offsets, catalog, page tree order,
/// and extracts each page's image XObject metadata and stream payload.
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
  expect(xrefLines[0], 'xref');

  final headerParts = xrefLines[1].split(' ');
  expect(headerParts, hasLength(2));
  expect(headerParts[0], '0');
  final totalObjects = int.parse(headerParts[1]);
  expect(xrefLines.length, 2 + totalObjects);
  expect(xrefLines[2], '0000000000 65535 f ');

  final objOffsets = <int, int>{};
  for (var id = 1; id < totalObjects; id++) {
    final entry = xrefLines[2 + id];
    expect(entry.length, 19); // +1 for '\n' == 20 bytes per PDF xref spec
    expect(entry.endsWith(' 00000 n '), isTrue);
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

  final catalogObj = readDictObject(1);
  expect(catalogObj, contains('/Type /Catalog'));
  expect(catalogObj, contains('/Pages 2 0 R'));

  final pagesObj = readDictObject(2);
  expect(pagesObj, contains('/Type /Pages'));
  final countMatch = RegExp(r'/Count (\d+)').firstMatch(pagesObj);
  expect(countMatch, isNotNull);
  final pageCount = int.parse(countMatch!.group(1)!);

  final kidsMatch = RegExp(r'/Kids \[([^\]]*)\]').firstMatch(pagesObj);
  expect(kidsMatch, isNotNull);
  final kidIds = RegExp(r'(\d+) 0 R')
      .allMatches(kidsMatch!.group(1)!)
      .map((m) => int.parse(m.group(1)!))
      .toList();
  expect(kidIds, hasLength(pageCount));

  final pages = <_ParsedPdfPage>[];
  for (final pageId in kidIds) {
    final pageObj = readDictObject(pageId);
    expect(pageObj, contains('/Type /Page'));
    expect(pageObj, contains('/Parent 2 0 R'));

    final mediaBoxMatch = RegExp(
      r'/MediaBox \[([0-9.]+) ([0-9.]+) ([0-9.]+) ([0-9.]+)\]',
    ).firstMatch(pageObj);
    expect(mediaBoxMatch, isNotNull);
    final mediaBox = <num>[
      num.parse(mediaBoxMatch!.group(1)!),
      num.parse(mediaBoxMatch.group(2)!),
      num.parse(mediaBoxMatch.group(3)!),
      num.parse(mediaBoxMatch.group(4)!),
    ];

    final imgRefMatch = RegExp(r'/Im0 (\d+) 0 R').firstMatch(pageObj);
    expect(imgRefMatch, isNotNull);
    final imgObjId = int.parse(imgRefMatch!.group(1)!);
    final imgStart = objOffsets[imgObjId]!;

    final streamMarkerIdx = text.indexOf('stream\n', imgStart);
    expect(streamMarkerIdx, greaterThan(imgStart));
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

    final streamBytes = Uint8List.sublistView(pdfBytes, streamStart, streamEnd);

    pages.add(
      _ParsedPdfPage(
        mediaBox: mediaBox,
        imageWidth: width,
        imageHeight: height,
        colorSpace: colorSpace,
        filter: filter,
        streamBytes: streamBytes,
      ),
    );
  }

  return _ParsedPdf(pageCount: pageCount, pages: pages);
}
