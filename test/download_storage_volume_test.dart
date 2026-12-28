import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/download_storage.dart';
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/offline.dart' as offline;
import 'package:wnacg/backend/storage.dart' as storage;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/download_storage_location.dart';
import 'package:wnacg/screens/components/download_info_card.dart';

final Uint8List _validPngBytes = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];

  Future<Directory> createTempDir(String prefix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg_vol_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  Future<({File coverFile, File pageFile})> seedDownloadedComic({
    required int comicId,
    required String volumeRootPath,
    String title = 'Test Comic',
  }) async {
    final comicDir = Directory(
      p.join(volumeRootPath, downloads.downloadsDirName, '$comicId'),
    );
    final pagesDir = Directory(p.join(comicDir.path, 'pages'));
    await pagesDir.create(recursive: true);

    final coverFile = File(p.join(comicDir.path, 'cover.png'));
    final pageFile = File(p.join(pagesDir.path, '000001.png'));
    await coverFile.writeAsBytes(_validPngBytes, flush: true);
    await pageFile.writeAsBytes(_validPngBytes, flush: true);

    final now = DateTime.now().millisecondsSinceEpoch;
    await storage.db.insert('downloads', <String, Object?>{
      'id': comicId,
      'title': title,
      'cover': 'https://example.com/$comicId/cover.png',
      'cover_download': 1,
      'cover_path': coverFile.path,
      'status': downloads.downloadStatusSuccess,
      'fetched_info': 1,
      'fetch_page': 1,
      'page_count': 1,
      'page_down': 1,
      'deleting': 0,
      'size_bytes': -1,
      'created_at': now,
      'updated_at': now,
    });
    await storage.db.insert('download_pages', <String, Object?>{
      'comic_id': comicId,
      'page_index': 0,
      'caption': '1',
      'url': 'https://example.com/$comicId/1.png',
      'width': 1,
      'height': 1,
      'format': 'png',
      'path': pageFile.path,
      'status': downloads.downloadStatusSuccess,
    });

    return (coverFile: coverFile, pageFile: pageFile);
  }

  tearDown(() async {
    resetDownloadStorageForTest();
    downloads.resetDownloadManagerConfig();
    await storage.closeStorage();
    for (final dir in List<Directory>.from(tempDirs)) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  group('Multi-volume download storage backend', () {
    test(
      'Keep existing switch keeps internal files readable and aggregates size across internal + SD card',
      () async {
        final internalBase = await createTempDir('internal_');
        final sdRoot = await createTempDir('sd_');
        await storage.initStorage(root: internalBase.path);

        setDownloadStorageVolumesProviderForTest(
          () async => <Map<String, dynamic>>[
            <String, dynamic>{
              'path': storage.dataDir.path,
              'label': '内部存储',
              'totalBytes': 64 * 1024 * 1024 * 1024,
              'availableBytes': 20 * 1024 * 1024 * 1024,
              'writable': true,
              'isInternal': true,
              'isRemovable': false,
            },
            <String, dynamic>{
              'path': sdRoot.path,
              'label': 'SD 卡',
              'totalBytes': 128 * 1024 * 1024 * 1024,
              'availableBytes': 80 * 1024 * 1024 * 1024,
              'writable': true,
              'isInternal': false,
              'isRemovable': true,
            },
          ],
        );
        await initDownloadStorageLocation();

        final internalFiles = await seedDownloadedComic(
          comicId: 101,
          volumeRootPath: storage.dataDir.path,
          title: 'Internal Comic',
        );

        final volumes = await listDownloadStorageVolumes();
        expect(volumes, hasLength(2));
        final sdVolume = volumes.firstWhere((v) => !v.isInternal);

        var pausedCalled = false;
        final result = await switchDownloadStorageVolume(
          target: sdVolume,
          moveExisting: false,
          pauseActiveDownloads: () async {
            pausedCalled = true;
          },
        );
        expect(pausedCalled, isTrue);
        expect(result.movedFiles, isFalse);
        expect(
          await storage.readProperty(downloadStorageRootPropertyKey),
          p.normalize(sdRoot.path),
        );
        expect(
          activeDownloadsDirPath(),
          p.normalize(p.join(sdRoot.path, downloads.downloadsDirName)),
        );

        // Old internal comic remains intact and readable offline.
        expect(await internalFiles.coverFile.exists(), isTrue);
        final resolvedInternal = await offline.resolveOfflineDownloadImage(
          offline.buildOfflineDownloadPageUri(101, 0),
          decodeDimensions: false,
        );
        expect(resolvedInternal.localPath, internalFiles.pageFile.path);

        // New comic saved on SD card is also readable and passes integrity check.
        final sdFiles = await seedDownloadedComic(
          comicId: 102,
          volumeRootPath: sdRoot.path,
          title: 'SD Comic',
        );
        final resolvedSd = await offline.resolveOfflineDownloadImage(
          offline.buildOfflineDownloadPageUri(102, 0),
          decodeDimensions: false,
        );
        expect(resolvedSd.localPath, sdFiles.pageFile.path);

        final integrityInternal = await downloads.checkDownloadIntegrity(
          id: 101,
        );
        final integritySd = await downloads.checkDownloadIntegrity(id: 102);
        expect(integrityInternal.isHealthy, isTrue);
        expect(integritySd.isHealthy, isTrue);

        // totalDownloadsSizeBytes sums both internal and SD card comics.
        final totalBytes = await downloads.totalDownloadsSizeBytes(
          forceRefresh: true,
        );
        expect(totalBytes, 4 * _validPngBytes.length);
      },
    );

    test(
      'Move existing copies files atomically, verifies integrity, updates DB paths, and removes source files',
      () async {
        final internalBase = await createTempDir('move_internal_');
        final sdRoot = await createTempDir('move_sd_');
        await storage.initStorage(root: internalBase.path);
        setMigrationSafetyMarginBytesForTest(0);

        setDownloadStorageVolumesProviderForTest(
          () async => <Map<String, dynamic>>[
            <String, dynamic>{
              'path': storage.dataDir.path,
              'label': '内部存储',
              'totalBytes': 64 * 1024 * 1024 * 1024,
              'availableBytes': 20 * 1024 * 1024 * 1024,
              'writable': true,
              'isInternal': true,
              'isRemovable': false,
            },
            <String, dynamic>{
              'path': sdRoot.path,
              'label': 'SD 卡',
              'totalBytes': 128 * 1024 * 1024 * 1024,
              'availableBytes': 80 * 1024 * 1024 * 1024,
              'writable': true,
              'isInternal': false,
              'isRemovable': true,
            },
          ],
        );
        await initDownloadStorageLocation();

        final originalFiles = await seedDownloadedComic(
          comicId: 201,
          volumeRootPath: storage.dataDir.path,
          title: 'Migrated Comic',
        );

        final volumes = await listDownloadStorageVolumes();
        final sdVolume = volumes.firstWhere((v) => !v.isInternal);
        final progressEvents = <DownloadMigrationProgress>[];

        final result = await switchDownloadStorageVolume(
          target: sdVolume,
          moveExisting: true,
          onProgress: progressEvents.add,
        );

        expect(result.movedFiles, isTrue);
        expect(result.migratedComics, 1);
        expect(result.migratedBytes, 2 * _validPngBytes.length);
        expect(progressEvents, isNotEmpty);
        expect(progressEvents.last.completedComics, 1);

        // Source directory removed after verified DB commit.
        expect(await originalFiles.coverFile.exists(), isFalse);
        expect(await originalFiles.pageFile.exists(), isFalse);

        // DB paths point to SD card and offline reader + integrity check succeed.
        final expectedSdPage = p.normalize(
          p.join(sdRoot.path, 'downloads', '201', 'pages', '000001.png'),
        );
        final resolved = await offline.resolveOfflineDownloadImage(
          offline.buildOfflineDownloadPageUri(201, 0),
          decodeDimensions: false,
        );
        expect(p.normalize(resolved.localPath), expectedSdPage);
        final integrity = await downloads.checkDownloadIntegrity(id: 201);
        expect(integrity.isHealthy, isTrue);
      },
    );

    test(
      'Move existing rejects insufficient space and rolls back cleanly on mid-migration I/O error',
      () async {
        final internalBase = await createTempDir('rollback_internal_');
        final sdRoot = await createTempDir('rollback_sd_');
        await storage.initStorage(root: internalBase.path);

        setDownloadStorageVolumesProviderForTest(
          () async => <Map<String, dynamic>>[
            <String, dynamic>{
              'path': storage.dataDir.path,
              'label': '内部存储',
              'totalBytes': 64 * 1024 * 1024,
              'availableBytes': 20 * 1024 * 1024,
              'writable': true,
              'isInternal': true,
              'isRemovable': false,
            },
            <String, dynamic>{
              'path': sdRoot.path,
              'label': 'SD 卡',
              'totalBytes': 100 * 1024 * 1024,
              'availableBytes': 10, // Far below required bytes
              'writable': true,
              'isInternal': false,
              'isRemovable': true,
            },
          ],
        );
        await initDownloadStorageLocation();

        final originalFiles = await seedDownloadedComic(
          comicId: 301,
          volumeRootPath: storage.dataDir.path,
        );

        final lowSpaceSd = (await listDownloadStorageVolumes()).firstWhere(
          (v) => !v.isInternal,
        );
        await expectLater(
          switchDownloadStorageVolume(target: lowSpaceSd, moveExisting: true),
          throwsA(isA<DownloadStorageException>()),
        );
        expect(await originalFiles.coverFile.exists(), isTrue);
        expect(
          await storage.readProperty(downloadStorageRootPropertyKey),
          isEmpty,
        );

        // Now give sufficient space but inject an I/O failure on the 2nd file.
        setMigrationSafetyMarginBytesForTest(0);
        final plentySpaceSd = DownloadStorageVolume(
          id: sdRoot.path,
          label: 'SD 卡',
          rootPath: sdRoot.path,
          totalBytes: 100 * 1024 * 1024,
          availableBytes: 80 * 1024 * 1024,
          writable: true,
          isInternal: false,
          isRemovable: true,
        );
        var copyCount = 0;
        await expectLater(
          switchDownloadStorageVolume(
            target: plentySpaceSd,
            moveExisting: true,
            copyFileForTest: (source, dest) async {
              copyCount += 1;
              if (copyCount == 2) {
                throw const FileSystemException('Simulated ENOSPC');
              }
              await source.copy(dest.path);
            },
          ),
          throwsA(isA<DownloadStorageException>()),
        );

        // Source files & DB remain untouched; staged SD files rolled back.
        expect(await originalFiles.coverFile.exists(), isTrue);
        expect(await originalFiles.pageFile.exists(), isTrue);
        final sdDownloadsDir = Directory(p.join(sdRoot.path, 'downloads'));
        if (await sdDownloadsDir.exists()) {
          expect(await sdDownloadsDir.list().toList(), isEmpty);
        }
        final resolved = await offline.resolveOfflineDownloadImage(
          offline.buildOfflineDownloadPageUri(301, 0),
          decodeDimensions: false,
        );
        expect(resolved.localPath, originalFiles.pageFile.path);
      },
    );

    test(
      'unmounted SD card does not crash startup or delete DB rows, keeps internal comics readable, and marks SD comics unavailable',
      () async {
        final internalBase = await createTempDir('unmount_internal_');
        final sdRoot = await createTempDir('unmount_sd_');
        await storage.initStorage(root: internalBase.path);

        setDownloadStorageVolumesProviderForTest(
          () async => <Map<String, dynamic>>[
            <String, dynamic>{
              'path': storage.dataDir.path,
              'label': '内部存储',
              'totalBytes': 64 * 1024 * 1024 * 1024,
              'availableBytes': 20 * 1024 * 1024 * 1024,
              'writable': true,
              'isInternal': true,
              'isRemovable': false,
            },
            <String, dynamic>{
              'path': sdRoot.path,
              'label': 'SD 卡',
              'totalBytes': 128 * 1024 * 1024 * 1024,
              'availableBytes': 80 * 1024 * 1024 * 1024,
              'writable': true,
              'isInternal': false,
              'isRemovable': true,
            },
          ],
        );
        await initDownloadStorageLocation();

        final internalFiles = await seedDownloadedComic(
          comicId: 401,
          volumeRootPath: storage.dataDir.path,
        );
        final sdVolume = (await listDownloadStorageVolumes()).firstWhere(
          (v) => !v.isInternal,
        );
        await switchDownloadStorageVolume(
          target: sdVolume,
          moveExisting: false,
        );
        final sdFiles = await seedDownloadedComic(
          comicId: 402,
          volumeRootPath: sdRoot.path,
        );

        // Simulate ejecting SD card: remove directory & report only internal volume.
        await sdRoot.delete(recursive: true);
        setDownloadStorageVolumesProviderForTest(
          () async => <Map<String, dynamic>>[
            <String, dynamic>{
              'path': storage.dataDir.path,
              'label': '内部存储',
              'totalBytes': 64 * 1024 * 1024 * 1024,
              'availableBytes': 20 * 1024 * 1024 * 1024,
              'writable': true,
              'isInternal': true,
              'isRemovable': false,
            },
          ],
        );

        // Startup init must succeed without deleting DB rows.
        await initDownloadStorageLocation();
        expect(isActiveDownloadVolumeMissing, isTrue);

        final rows = await storage.db.query('downloads', orderBy: 'id ASC');
        expect(rows.map((r) => r['id']), <Object?>[401, 402]);

        // Internal comic remains readable.
        final internalResolved = await offline.resolveOfflineDownloadImage(
          offline.buildOfflineDownloadPageUri(401, 0),
          decodeDimensions: false,
        );
        expect(internalResolved.localPath, internalFiles.pageFile.path);

        // SD comic reports unavailable volume clearly.
        expect(
          isDownloadPathOnUnavailableVolume(sdFiles.coverFile.path),
          isTrue,
        );
        await expectLater(
          offline.resolveOfflineDownloadImage(
            offline.buildOfflineDownloadPageUri(402, 0),
            decodeDimensions: false,
          ),
          throwsA(
            isA<offline.OfflineDownloadImageException>().having(
              (e) => e.message,
              'message',
              contains('unavailable'),
            ),
          ),
        );
      },
    );
  });

  group('Download storage location UI & DownloadInfoCard', () {
    testWidgets(
      'hides Download storage location tile when only one volume is available',
      (tester) async {
        late Directory root;
        await tester.runAsync<void>(() async {
          root = await createTempDir('ui_single_');
          await storage.initStorage(root: root.path);
          setDownloadStorageVolumesProviderForTest(
            () async => <Map<String, dynamic>>[
              <String, dynamic>{
                'path': storage.dataDir.path,
                'label': '内部存储',
                'totalBytes': 64 * 1024 * 1024 * 1024,
                'availableBytes': 20 * 1024 * 1024 * 1024,
                'writable': true,
                'isInternal': true,
                'isRemovable': false,
              },
            ],
          );
          await initDownloadStorageLocation();
        });

        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: downloadStorageLocationSetting())),
        );
        await tester.runAsync<void>(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pumpAndSettle();

        expect(find.byKey(downloadStorageLocationTileKey), findsNothing);
      },
    );

    testWidgets(
      'shows tile with 2+ volumes, opens volume picker sheet, pauses downloads, and switches with Keep existing',
      (tester) async {
        late Directory internalBase;
        late Directory sdRoot;
        await tester.runAsync<void>(() async {
          internalBase = await createTempDir('ui_multi_internal_');
          sdRoot = await createTempDir('ui_multi_sd_');
          await storage.initStorage(root: internalBase.path);
          setDownloadStorageVolumesProviderForTest(
            () async => <Map<String, dynamic>>[
              <String, dynamic>{
                'path': storage.dataDir.path,
                'label': '内部存储',
                'totalBytes': 64 * 1024 * 1024 * 1024,
                'availableBytes': 20 * 1024 * 1024 * 1024,
                'writable': true,
                'isInternal': true,
                'isRemovable': false,
              },
              <String, dynamic>{
                'path': sdRoot.path,
                'label': 'SD 卡',
                'totalBytes': 128 * 1024 * 1024 * 1024,
                'availableBytes': 80 * 1024 * 1024 * 1024,
                'writable': true,
                'isInternal': false,
                'isRemovable': true,
              },
            ],
          );
          await initDownloadStorageLocation();
        });

        var pausedCalled = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: downloadStorageLocationSetting(
                loadVolumeDownloadsSize: (_) async => 1024 * 1024,
                onPauseDownloads: () async {
                  pausedCalled = true;
                },
              ),
            ),
          ),
        );
        await tester.runAsync<void>(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pumpAndSettle();

        expect(find.byKey(downloadStorageLocationTileKey), findsOneWidget);
        expect(find.text('下载存储位置'), findsOneWidget);

        await tester.tap(find.byKey(downloadStorageLocationTileKey));
        await tester.runAsync<void>(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pumpAndSettle();

        expect(find.byKey(downloadStorageVolumeSheetKey), findsOneWidget);
        expect(find.text('内部存储'), findsOneWidget);
        expect(find.text('SD 卡'), findsOneWidget);

        await tester.tap(find.byKey(downloadStorageVolumeCardKey(sdRoot.path)));
        await tester.runAsync<void>(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await tester.pumpAndSettle();

        expect(pausedCalled, isTrue);
        expect(find.byKey(downloadStorageSwitchDialogKey), findsOneWidget);
        expect(find.byKey(downloadStorageKeepButtonKey), findsOneWidget);
        expect(find.byKey(downloadStorageMoveButtonKey), findsOneWidget);

        await tester.tap(find.byKey(downloadStorageKeepButtonKey));
        for (var i = 0; i < 40 && configuredExternalDownloadRoot == null; i++) {
          await tester.pump();
          await tester.runAsync<void>(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
        await tester.pumpAndSettle();

        expect(configuredExternalDownloadRoot, p.normalize(sdRoot.path));
        // Drain defaultToast timer.
        await tester.pump(const Duration(seconds: 5));
      },
    );

    testWidgets(
      'DownloadInfoCard shows unavailable volume status when SD card is missing',
      (tester) async {
        late Directory internalBase;
        await tester.runAsync<void>(() async {
          internalBase = await createTempDir('ui_card_unmount_');
          await storage.initStorage(root: internalBase.path);
        });

        final missingSdCover = p.join(
          Directory.systemTemp.path,
          'nonexistent_sd_card_wnacg_test',
          'downloads',
          '999',
          'cover.png',
        );
        final comic = ComicDownloadDto(
          id: 999,
          title: 'SD Comic Unavailable',
          cover: '',
          coverDownload: true,
          coverPath: missingSdCover,
          status: downloads.downloadStatusSuccess,
          fetchedInfo: true,
          fetchPage: true,
          pageCount: 10,
          pageDown: 10,
          deleting: false,
          host: 'https://www.wnacg.buzz',
          lastErrorMessage: '',
          lastErrorHost: '',
        );

        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: DownloadInfoCard(comic))),
        );
        await tester.pump();

        expect(find.text('存储卷不可用'), findsOneWidget);
        expect(find.textContaining('SD 卡'), findsOneWidget);
      },
    );
  });
}
