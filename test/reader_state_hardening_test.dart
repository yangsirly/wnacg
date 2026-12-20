import 'dart:async';
import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:photo_view/photo_view.dart';
import 'package:photo_view/photo_view_gallery.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/history.dart';
import 'package:wnacg/backend/downloads.dart' show downloadStatusSuccess;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_scroll_by_screen_percentage.dart';
import 'package:wnacg/configs/reader_side_inset.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/lab/shelf/shelf_repository.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/lab/shelf/shelf_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/quick_resume.dart'
    show loadQuickResumeSnapshot, tryResolveOfflineQuickResume;
import 'package:wnacg/screens/components/images.dart'
    show
        clearResolvedImageMemoryCache,
        isOfflineDownloadUrl,
        maxGalleryDecodeDimension,
        maxGalleryDecodePixels;
import 'package:wnacg/screens/file_photo_view_screen.dart';

const Key _kPageIndicatorKey = ValueKey<String>('reader_bottom_page_indicator');
const Key _kPreviewButtonKey = ValueKey<String>('reader_more_preview_image');
const List<String> _kAllOverlays = <String>[
  'SystemUiOverlay.top',
  'SystemUiOverlay.bottom',
];

final class _RejectAllHttpOverrides extends HttpOverrides {
  int attempts = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('Offline hardening test forbids raw HTTP.');
  }
}

Future<void> _initReaderConfigs({
  ReaderType readerType = ReaderType.gallery,
  ReaderControllerType controllerType = ReaderControllerType.controller,
  bool enableVolumeController = false,
}) async {
  await methods.saveProperty(k: 'readerType', v: readerType.toString());
  await methods.saveProperty(
    k: 'reader_controller_type',
    v: controllerType.toString(),
  );
  await methods.saveProperty(
    k: 'volumeController',
    v: enableVolumeController ? 'true' : 'false',
  );
  await initHost();
  await initReaderControllerType();
  await initReaderDirection();
  await initReaderSliderPosition();
  await initReaderType();
  await initWebToonScrollMode();
  await initReaderScrollByScreenPercentage();
  await initReaderZoomScale();
  await initReaderSideInset();
  await initReaderWheel();
  await initDragRegionLock();
  await initGestureSpeed();
  await initFullScreenPageNumber();
  await initTwoPageDirection();
  await initReaderTwoPageDirection();
  await initVolumeController();
  await initNoReaderAnime();
  await setNoReaderAnime(true);
  await initContentConvert();
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxPumps = 100,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    await tester.pump();
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 30));
    if (condition()) return;
  }
  expect(
    condition(),
    isTrue,
    reason: 'Timed out waiting for widget condition.',
  );
}

Future<void> _unmountAndFlush(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 80)),
  );
  PaintingBinding.instance.imageCache.clear();
  PaintingBinding.instance.imageCache.clearLiveImages();
  clearResolvedImageMemoryCache();
}

Future<String> _seedDiskCacheImage({
  required String url,
  required Uint8List pngBytes,
  required int width,
  required int height,
}) async {
  final uri = Uri.parse(url);
  final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
  final cacheKey = sha256.convert(utf8.encode(canonical)).toString();
  final cacheDir = Directory(
    p.normalize(p.join(dataDir.path, cache.imageCacheDirName)),
  );
  if (!await cacheDir.exists()) {
    await cacheDir.create(recursive: true);
  }
  final fileName = '$cacheKey.png';
  final dataFile = File(p.join(cacheDir.path, fileName));
  await dataFile.writeAsBytes(pngBytes, flush: true);

  final stat = await dataFile.stat();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final metaFile = File(p.join(cacheDir.path, '$cacheKey.meta.json'));
  await metaFile.writeAsString(
    jsonEncode(<String, Object>{
      'file': fileName,
      'width': width,
      'height': height,
      'size': pngBytes.length,
      'updatedAt': nowMs,
      'accessedAt': nowMs,
      'fileMtime': stat.modified.millisecondsSinceEpoch,
    }),
    flush: true,
  );
  return p.normalize(dataFile.path);
}

/// Resolves [provider] in the widget zone (file IO completions need frames
/// and real-async turns, so it pumps until the stream reports a result).
Future<({int width, int height})> _decodeImageSize(
  WidgetTester tester,
  ImageProvider<Object> provider,
) async {
  ({int width, int height})? size;
  Object? failure;
  final stream = provider.resolve(ImageConfiguration.empty);
  late ImageStreamListener listener;
  listener = ImageStreamListener(
    (ImageInfo info, bool _) {
      size = (width: info.image.width, height: info.image.height);
      info.dispose();
      stream.removeListener(listener);
    },
    onError: (Object error, StackTrace? stackTrace) {
      failure = error;
      stream.removeListener(listener);
    },
  );
  stream.addListener(listener);
  await _pumpUntil(tester, () => size != null || failure != null);
  if (failure != null) {
    throw failure!;
  }
  return size!;
}

Uint8List _createSolidPng({
  required int width,
  required int height,
  int r = 40,
  int g = 120,
  int b = 200,
}) {
  final output = BytesBuilder(copy: false);
  output.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);

  final ihdr = BytesBuilder(copy: false);
  _writeUint32BE(ihdr, width);
  _writeUint32BE(ihdr, height);
  ihdr.add(const <int>[8, 2, 0, 0, 0]);
  _writePngChunk(output, 'IHDR', ihdr.takeBytes());

  final row = Uint8List(1 + width * 3);
  row[0] = 0; // filter type: None
  for (var x = 0; x < width; x++) {
    final offset = 1 + x * 3;
    row[offset] = r;
    row[offset + 1] = g;
    row[offset + 2] = b;
  }
  final rawScanlines = BytesBuilder(copy: false);
  for (var y = 0; y < height; y++) {
    rawScanlines.add(row);
  }
  _writePngChunk(output, 'IDAT', zlib.encode(rawScanlines.takeBytes()));
  _writePngChunk(output, 'IEND', const <int>[]);
  return output.takeBytes();
}

void _writePngChunk(BytesBuilder output, String type, List<int> data) {
  final typeBytes = ascii.encode(type);
  _writeUint32BE(output, data.length);
  output.add(typeBytes);
  output.add(data);
  final crcInput = BytesBuilder(copy: false)
    ..add(typeBytes)
    ..add(data);
  _writeUint32BE(output, _crc32(crcInput.takeBytes()));
}

void _writeUint32BE(BytesBuilder output, int value) {
  output.add(<int>[
    (value >>> 24) & 0xFF,
    (value >>> 16) & 0xFF,
    (value >>> 8) & 0xFF,
    value & 0xFF,
  ]);
}

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc ^= byte & 0xFF;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xEDB88320 : crc >>> 1;
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

Future<void> _deleteDirBestEffort(Directory dir) async {
  if (!await dir.exists()) return;
  try {
    await dir.delete(recursive: true);
  } catch (_) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  late _RejectAllHttpOverrides httpGuard;
  HttpOverrides? previousHttp;

  Future<Directory> createTempRoot(WidgetTester tester, String prefix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp(prefix),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  setUp(() {
    previousHttp = HttpOverrides.current;
    httpGuard = _RejectAllHttpOverrides();
    HttpOverrides.global = httpGuard;
    site.setSiteHttpClient(
      MockClient((_) async => throw const SocketException('Offline test')),
    );
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () => throw const SocketException('Offline test'),
    );
    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  });

  tearDown(() async {
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    await closeStorage();
    HttpOverrides.global = previousHttp;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
    expect(httpGuard.attempts, 0);
    for (final dir in tempDirs) {
      await _deleteDirBestEffort(dir);
    }
    tempDirs.clear();
  });

  group('R01: serialized bounded progress writes on fast flip-back', () {
    const comic = ComicSimple(
      id: 94101,
      cover: '',
      title: 'R01 Progress Chapter',
      favouriteId: 0,
    );
    const series = ComicSimple(
      id: 94102,
      cover: '',
      title: 'R01 Progress Series',
      favouriteId: 0,
    );
    final pages = List<ComicPage>.generate(
      4,
      (i) => ComicPage(
        caption: '${i + 1}.png',
        url: 'https://img4.wnacg.test/r01/p$i.png',
      ),
    );

    for (final exitBeforeB in <bool>[true, false]) {
      final mode = exitBeforeB
          ? 'chapter, unmount before B completes'
          : 'standalone, unmount after B completes';
      testWidgets('persists final page A and coalesces bursts ($mode)', (
        tester,
      ) async {
        final root = await createTempRoot(tester, 'wnacg_q1_r01_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await _initReaderConfigs(readerType: ReaderType.gallery);
          final png = _createSolidPng(width: 8, height: 10);
          for (final page in pages) {
            await _seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 8,
              height: 10,
            );
          }

          const limit = Duration(seconds: 5);
          // Chapter mode writes series + rank; standalone commits metadata and
          // rank atomically. Count every mount event so a second standalone
          // write cannot race savedA and masquerade as a successful page turn.
          var mountCommits = 0;
          final mountSub = historyChanges.listen((_) => mountCommits++);
          final initialWrites = historyChanges.take(exitBeforeB ? 2 : 1).length;
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: comic,
                series: exitBeforeB ? series : null,
                loadResult: () async => ComicPagesResult(pages: pages),
              ),
            ),
          );
          try {
            await initialWrites.timeout(limit);
            await tester.pump();
            await Future<void>.delayed(const Duration(milliseconds: 40));
            expect(mountCommits, exitBeforeB ? 2 : 1);
            expect(await loadViewLog(comic.id), 0);
            final initialHistory = await fetchHistory(1);
            expect(
              initialHistory.comics.map((item) => item.id),
              <int>[exitBeforeB ? series.id : comic.id],
            );
          } finally {
            await mountSub.cancel();
          }

          final turn = tester
              .widget<PhotoViewGallery>(find.byType(PhotoViewGallery))
              .onPageChanged!;
          final savedA = historyChanges.first;
          turn(1);
          await savedA.timeout(limit);
          expect(await loadViewLog(comic.id), 1);

          var burstCommitCount = 0;
          final sub = historyChanges.listen((_) => burstCommitCount++);
          final twoCommits = historyChanges.take(2).length;
          try {
            // Hold SQLite writer so B (2) stays in flight while flipping 2->3->1.
            await db.transaction((_) async {
              turn(2);
              turn(3);
              turn(1);
              if (exitBeforeB) {
                await tester.pumpWidget(const SizedBox.shrink());
              }
            });
            await twoCommits.timeout(limit);
            await Future<void>.delayed(const Duration(milliseconds: 40));
          } finally {
            await sub.cancel();
          }

          // Only B (in-flight) and coalesced final A should commit (not 3).
          expect(burstCommitCount, 2);
          if (!exitBeforeB) {
            await tester.pumpWidget(const SizedBox.shrink());
          }
          expect(await loadViewLog(comic.id), 1);
        });
        expect(tester.takeException(), isNull);
        await _unmountAndFlush(tester);
      });
    }
  });

  for (final initialRank in <int>[0, 2]) {
    testWidgets('offline mount keeps titled history and local cover across '
        'restart/removal (page $initialRank)', (tester) async {
      final root = await tester.runAsync(
        () => Directory('build/coord43').createTemp('hist48_reader_'),
      );
      expect(root, isNotNull);
      const id = 94810;
      late String coverPath;
      await tester.runAsync(() async {
        await initStorage(root: root!.path);
        await _initReaderConfigs();
        final dir = await Directory(p.join(dataDir.path, 'downloads', '$id'))
            .create(recursive: true);
        final image = File(p.join(dir.path, 'local.png'));
        await image.writeAsBytes(_createSolidPng(width: 8, height: 10));
        coverPath = image.path;
        for (final comicId in <int>[id, id + 1]) {
          await db.insert('downloads', <String, Object?>{
            'id': comicId,
            'title': comicId == id ? '离线阅读历史' : '未读下载保留',
            'cover': 'https://example.invalid/$comicId.jpg',
            'status': downloadStatusSuccess,
            'cover_download': 1,
            'cover_path': coverPath,
            'fetch_page': 1,
            'page_count': 3,
            'page_down': 3,
          });
        }
        for (var index = 0; index < 3; index++) {
          await db.insert('download_pages', <String, Object?>{
            'comic_id': id,
            'page_index': index,
            'width': 8,
            'height': 10,
            'path': image.path,
            'status': downloadStatusSuccess,
          });
        }
        final markers = ShelfMarkerStore();
        await markers.setReadLater(id, true);
        await markers.setReadLater(id + 2, true);
        expect(await hasViewLog(id), isFalse);

        final initialCommit = historyChanges.first;
        await tester.pumpWidget(MaterialApp(
          home: ComicReaderScreen(
            comic: ComicSimple(
              id: id,
              title: '离线阅读历史',
              cover: methods.offlineDownloadCoverUri(id),
              favouriteId: 0,
            ),
            initRank: initialRank,
            loadResult: () => methods.offlineDownloadPages(id),
          ),
        ));
        await initialCommit.timeout(const Duration(seconds: 5));
        expect(await loadViewLog(id), initialRank);
        final row = (await db.query('view_log')).single;
        expect(row['title'], '离线阅读历史');
        expect(row['cover'], '');
        expect(row['viewed_at'], greaterThan(0));
        final savedHistory = (await fetchHistory(1)).comics.single;
        expect(savedHistory.id, id);
        expect(savedHistory.title, '离线阅读历史');
        expect(savedHistory.cover, '');
      });
      await _pumpUntil(tester, () =>
          find.byType(PhotoViewGallery).evaluate().isNotEmpty);
      await _unmountAndFlush(tester);

      final repo = SqliteShelfRepository(markerStore: ShelfMarkerStore());
      await tester.runAsync(() async {
        await closeStorage();
        await initStorage(root: root!.path);
        expect(await loadViewLog(id), initialRank);
        final snapshot = await repo.load();
        final read = snapshot.items.singleWhere((item) => item.comicId == id);
        expect(read.hasViewRecord, isTrue);
        expect(read.hasHistory, isTrue);
        expect(read.localCoverPath, coverPath);
        expect(read.hasLocalCover, isTrue);
        expect(read.lastPage, initialRank);
      });
      await tester.pumpWidget(MaterialApp(home: ShelfScreen(
        historyOnly: true,
        repositoryForTest: repo,
      )));
      await _pumpUntil(tester, () =>
          find.text('离线阅读历史').evaluate().isNotEmpty);
      expect(find.text('未读下载保留'), findsNothing);
      final localCover = find.byWidgetPredicate((widget) {
        if (widget is! Image) return false;
        final provider = widget.image;
        final original = provider is ResizeImage ? provider.imageProvider : provider;
        return original is FileImage && original.file.path == coverPath;
      });
      expect(localCover, findsOneWidget);
      await _unmountAndFlush(tester);

      await tester.runAsync(() async {
        await clearHistoryById(id);
        expect(await hasViewLog(id), isFalse);
        expect(await loadViewLog(id), 0);
        final afterSingle = await repo.load();
        expect(afterSingle.items.where((item) => item.hasViewRecord), isEmpty);
        expect(afterSingle.downloads.map((item) => item.id).toSet(),
            <int>{id, id + 1});
        expect(afterSingle.markers[id]?.readLater, isTrue);
        await updateViewLog(id, 2);
        await clearHistory();
        await closeStorage();
        await initStorage(root: root!.path);
        expect(await hasViewLog(id), isFalse);
        final afterClear = await repo.load();
        expect(afterClear.items.where((item) => item.hasViewRecord), isEmpty);
        expect(afterClear.downloads.length, 2);
        expect(afterClear.markers.keys.toSet(), <int>{id, id + 2});
        expect(afterClear.downloads.first.coverPath, coverPath);
      });
      expect(tester.takeException(), isNull);
    });
  }

  for (final initialRank in <int>[0, 2]) {
    for (final knownOnline in <bool>[false, true]) {
      testWidgets('offline reader history survives download deletion and reopen '
          '(page $initialRank, online metadata $knownOnline)', (tester) async {
        final root = await tester.runAsync(
          () => Directory('build/coord43').absolute.createTemp('offline_delete48_'),
        );
        expect(root, isNotNull);
        const id = 94820;
        const offlineTitle = '离线独立阅读';
        const onlineTitle = '已知在线标题';
        const onlineCover = 'https://example.invalid/known-cover.jpg';
        final expectedTitle = knownOnline ? onlineTitle : offlineTitle;
        var siteRequests = 0;
        site.setSiteHttpClient(MockClient((_) async {
          siteRequests++;
          throw const SocketException('Offline reader must not request HTTP');
        }));
        late String imagePath;
        late int viewedAt;
        await tester.runAsync(() async {
          await initStorage(root: root!.path);
          await _initReaderConfigs();
          final dir = await Directory(p.join(dataDir.path, 'downloads', '$id'))
              .create(recursive: true);
          final image = File(p.join(dir.path, 'local.png'));
          await image.writeAsBytes(
            _createSolidPng(width: 8, height: 10),
            flush: true,
          );
          imagePath = image.path;
          expect(p.isAbsolute(imagePath), isTrue);
          expect(await image.exists(), isTrue);
          await db.insert('downloads', <String, Object?>{
            'id': id,
            'title': offlineTitle,
            'cover': onlineCover,
            'status': downloadStatusSuccess,
            'cover_download': 1,
            'cover_path': imagePath,
            'fetch_page': 1,
            'page_count': 3,
            'page_down': 3,
          });
          for (var index = 0; index < 3; index++) {
            await db.insert('download_pages', <String, Object?>{
              'comic_id': id,
              'page_index': index,
              'width': 8,
              'height': 10,
              'path': imagePath,
              'status': downloadStatusSuccess,
            });
          }
          if (knownOnline) {
            await saveViewInfo(const ComicSimple(
              id: id,
              title: onlineTitle,
              cover: onlineCover,
              favouriteId: 73,
            ), initialRank: 1);
          }
          final committed = historyChanges.first;
          await tester.pumpWidget(MaterialApp(
            home: ComicReaderScreen(
              comic: ComicSimple(
                id: id,
                title: offlineTitle,
                cover: methods.offlineDownloadCoverUri(id),
                favouriteId: 0,
              ),
              initRank: initialRank,
              loadResult: () => methods.offlineDownloadPages(id),
            ),
          ));
          await committed.timeout(const Duration(seconds: 5));
          final row = (await db.query('view_log')).single;
          expect(row['title'], expectedTitle);
          expect(row['cover'], knownOnline ? onlineCover : '');
          expect(row['favourite_id'], knownOnline ? 73 : 0);
          expect(row['last_page'], initialRank);
          viewedAt = row['viewed_at'] as int;
          expect(viewedAt, greaterThan(0));

          // A promoted offline history row must still resolve to local pages,
          // not the online quick-resume path, while the download exists.
          final snapshot = await loadQuickResumeSnapshot();
          expect(snapshot, isNotNull);
          final target = await tryResolveOfflineQuickResume(snapshot!);
          expect(target, isNotNull);
          expect(target!.offline, isTrue);
          expect(target.comic.title, expectedTitle);
          expect(target.initRank, initialRank);
          final reloaded = await target.reloadPages();
          expect(reloaded.pages, hasLength(3));
          expect(reloaded.pages.every((page) => isOfflineDownloadUrl(page.url)),
              isTrue);
        });
        await _pumpUntil(tester, () =>
            find.byType(PhotoViewGallery).evaluate().isNotEmpty);
        // Mounting the gallery does not await its page codecs (including the
        // adjacent prefetched page). Keep the files until decoding is complete.
        await _pumpUntil(tester, () {
          final images = tester.widgetList<RawImage>(
            find.byType(RawImage, skipOffstage: false),
          );
          return images.isNotEmpty &&
              images.every((image) => image.image != null) &&
              PaintingBinding.instance.imageCache.pendingImageCount == 0;
        });
        await _unmountAndFlush(tester);

        await tester.runAsync(() async {
          // Delete through the real download API, not direct SQL. No marker
          // may supplement the entry after the download has gone away.
          expect(await ShelfMarkerStore().loadMarkersStrict(), isEmpty);
          await methods.deleteDownloadById(id);
          expect(await File(imagePath).exists(), isFalse);
          expect(await db.query('downloads'), isEmpty);
          expect(await db.query('download_pages'), isEmpty);

          // These intentional progress-only/empty rows must stay excluded.
          await saveChapterProgress(id + 1, 2);
          await updateViewLog(id + 2, 1);
          await saveViewInfo(ComicSimple(
            id: id + 3,
            title: '',
            cover: methods.offlineDownloadCoverUri(id + 3),
            favouriteId: 0,
          ), initialRank: 2);
          await closeStorage();
          await initStorage(root: root!.path);
          final row = (await db.query('view_log',
            where: 'comic_id = ?', whereArgs: <Object?>[id])).single;
          expect(row['title'], expectedTitle);
          expect(row['cover'], knownOnline ? onlineCover : '');
          expect(row['favourite_id'], knownOnline ? 73 : 0);
          expect(row['last_page'], initialRank);
          expect(row['viewed_at'], viewedAt);
          expect(await loadViewLog(id), initialRank);
          final history = (await fetchHistory(1)).comics;
          expect(history.map((comic) => comic.id), <int>[id]);
          expect(history.single.title, expectedTitle);
          expect(await db.rawQuery(
            "SELECT comic_id FROM view_log "
            "WHERE LOWER(LTRIM(cover)) LIKE 'wnacg-download:%'",
          ), isEmpty);
          final reloaded = await SqliteShelfRepository(
            markerStore: ShelfMarkerStore(),
          ).load();
          expect(reloaded.markers, isEmpty);
          expect(reloaded.downloads, isEmpty);
          final item = reloaded.items.single;
          expect(item.comicId, id);
          expect(item.hasHistory, isTrue);
          expect(item.title, expectedTitle);
          expect(item.lastPage, initialRank);
        });
        await tester.pumpWidget(MaterialApp(home: ShelfScreen(
          historyOnly: true,
          repositoryForTest: SqliteShelfRepository(markerStore: ShelfMarkerStore()),
        )));
        await _pumpUntil(tester, () =>
            find.text(expectedTitle).evaluate().isNotEmpty);
        expect(find.text('漫画 #$id'), findsNothing);
        await _unmountAndFlush(tester);
        expect(siteRequests, 0);
        expect(tester.takeException(), isNull);
      });
    }
  }

  group('R02: fullscreen chapter switch system UI lifecycle', () {
    const ch1 = ComicSimple(
      id: 94201,
      cover: '',
      title: 'Chapter 1',
      favouriteId: 0,
    );
    const ch2 = ComicSimple(
      id: 94202,
      cover: '',
      title: 'Chapter 2',
      favouriteId: 0,
    );
    const ch1Pages = <ComicPage>[
      ComicPage(
        caption: '1.png',
        url: 'https://img4.wnimg2.cfd/data/q1/ch1_0.png',
      ),
      ComicPage(
        caption: '2.png',
        url: 'https://img4.wnimg2.cfd/data/q1/ch1_1.png',
      ),
    ];
    const ch2Pages = <ComicPage>[
      ComicPage(
        caption: '1.png',
        url: 'https://img4.wnimg2.cfd/data/q1/ch2_0.png',
      ),
    ];

    List<List<String>> captureSystemUiOverlays() {
      final history = <List<String>>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setEnabledSystemUIOverlays') {
          final raw = call.arguments as List<dynamic>? ?? const <dynamic>[];
          history.add(raw.map((e) => e.toString()).toList(growable: false));
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });
      return history;
    }

    Future<void> openFullscreenChapter1(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ComicReaderScreen(
                        comic: ch1,
                        chapters: const <ComicSimple>[ch1, ch2],
                        chapterIndex: 0,
                        initRank: ch1Pages.length - 1,
                        fullScreenOnInit: true,
                        loadResult: () async =>
                            const ComicPagesResult(pages: ch1Pages),
                      ),
                    ),
                  );
                },
                child: const Text('OPEN_READER'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OPEN_READER'));
      await _pumpUntil(tester, () => find.text('下一章').evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 400));
    }

    for (final delayed in <bool>[false, true]) {
      testWidgets('keeps system bars hidden across fullscreen switch '
          '(${delayed ? 'delayed' : 'immediate'} load) and restores on exit', (
        tester,
      ) async {
        expect(defaultTargetPlatform, TargetPlatform.android);
        final root = await createTempRoot(tester, 'wnacg_q1_r02_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await _initReaderConfigs(
            readerType: ReaderType.gallery,
            controllerType: ReaderControllerType.controller,
          );
          final png = _createSolidPng(width: 8, height: 10);
          for (final page in <ComicPage>[...ch1Pages, ...ch2Pages]) {
            await _seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 8,
              height: 10,
            );
          }
        });

        final gate = Completer<void>();
        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path == '/photos-item-aid-${ch2.id}.html') {
              if (delayed) {
                await gate.future;
              }
              final urlsJson = jsonEncode(
                ch2Pages.map((p) => p.url).toList(growable: false),
              );
              return http.Response.bytes(
                utf8.encode('mReader.initData({"page_url":$urlsJson});'),
                200,
                headers: const <String, String>{
                  'content-type': 'text/html; charset=utf-8',
                },
              );
            }
            return http.Response('not found', 404);
          }),
        );

        final overlays = captureSystemUiOverlays();
        await openFullscreenChapter1(tester);
        expect(overlays, isNotEmpty);
        expect(overlays.last, isEmpty);

        final beforeSwitch = overlays.length;
        await tester.tap(find.text('下一章'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        if (delayed) {
          // Chapter 1 disposed during transition, but must not restore bars.
          expect(overlays.last, isEmpty);
          expect(
            overlays.skip(beforeSwitch).where((e) => e.isNotEmpty),
            isEmpty,
          );
          gate.complete();
        }

        await _pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().length == 1 &&
              tester
                      .widget<ComicReaderScreen>(find.byType(ComicReaderScreen))
                      .comic
                      .id ==
                  ch2.id &&
              find.byType(PhotoViewGallery).evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(milliseconds: 400));

        expect(overlays.last, isEmpty);
        expect(overlays.skip(beforeSwitch).where((e) => e.isNotEmpty), isEmpty);

        Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
        await _pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isEmpty,
        );
        await tester.pump(const Duration(milliseconds: 100));

        expect(overlays.last, equals(_kAllOverlays));
        expect(tester.takeException(), isNull);
        await _unmountAndFlush(tester);
      });
    }

    testWidgets('restores system bars when fullscreen next chapter fails', (
      tester,
    ) async {
      expect(defaultTargetPlatform, TargetPlatform.android);
      final root = await createTempRoot(tester, 'wnacg_q1_r02_err_');
      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await _initReaderConfigs(
          readerType: ReaderType.gallery,
          controllerType: ReaderControllerType.controller,
        );
        final png = _createSolidPng(width: 8, height: 10);
        for (final page in ch1Pages) {
          await _seedDiskCacheImage(
            url: page.url,
            pngBytes: png,
            width: 8,
            height: 10,
          );
        }
      });

      site.setSiteHttpClient(
        MockClient((_) async => throw const SocketException('chapter failed')),
      );

      final overlays = captureSystemUiOverlays();
      await openFullscreenChapter1(tester);
      expect(overlays.last, isEmpty);

      await tester.tap(find.text('下一章'));
      // Wait until the replaced chapter route has left the tree, so only the
      // new (failed) reader remains.
      await _pumpUntil(
        tester,
        () =>
            find.byType(ContentError).evaluate().isNotEmpty &&
            find.byType(ComicReaderScreen).evaluate().length == 1,
      );

      expect(overlays.last, equals(_kAllOverlays));

      Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
      await _pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isEmpty,
      );
      expect(overlays.last, equals(_kAllOverlays));
      expect(tester.takeException(), isNull);
      await _unmountAndFlush(tester);
    });
  });

  group('R03: volume key events blocked while overlay or preview is active', () {
    const comic = ComicSimple(
      id: 94301,
      cover: '',
      title: 'R03 Volume Guard',
      favouriteId: 0,
    );
    final pages = List<ComicPage>.generate(
      4,
      (i) => ComicPage(
        caption: '${i + 1}.png',
        url: 'https://img4.wnimg2.cfd/data/q1/r03_$i.png',
      ),
    );

    testWidgets(
      'ignores volume DOWN on settings sheet and preview, resumes after return',
      (tester) async {
        final root = await createTempRoot(tester, 'wnacg_q1_r03_');
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await _initReaderConfigs(
            readerType: ReaderType.gallery,
            controllerType: ReaderControllerType.controller,
            enableVolumeController: true,
          );
          final png = _createSolidPng(width: 12, height: 16);
          for (final page in pages) {
            await _seedDiskCacheImage(
              url: page.url,
              pngBytes: png,
              width: 12,
              height: 16,
            );
          }
        });

        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        MockStreamHandlerEventSink? volumeSink;
        messenger.setMockStreamHandler(
          volumeButtonChannel,
          MockStreamHandler.inline(
            onListen: (_, events) {
              volumeSink = events;
            },
            onCancel: (_) {
              volumeSink = null;
            },
          ),
        );
        addTearDown(() {
          messenger.setMockStreamHandler(volumeButtonChannel, null);
        });

        await tester.pumpWidget(
          MaterialApp(
            home: ComicReaderScreen(
              comic: comic,
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () =>
              find.byKey(_kPageIndicatorKey).evaluate().isNotEmpty &&
              volumeSink != null,
        );

        String pageIndicatorText() =>
            tester.widget<Text>(find.byKey(_kPageIndicatorKey)).data ?? '';

        expect(pageIndicatorText(), '1/4');

        // Active reader route responds to volume key normally.
        volumeSink!.success('DOWN');
        await _pumpUntil(tester, () => pageIndicatorText() == '2/4');

        // Open settings bottom sheet; volume key must not turn underlying page.
        await tester.tap(find.byTooltip('更多'));
        await _pumpUntil(
          tester,
          () => find.byKey(_kPreviewButtonKey).evaluate().isNotEmpty,
        );
        // Let the sheet slide fully on screen before interacting.
        await tester.pump(const Duration(seconds: 1));
        volumeSink!.success('DOWN');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        // Close settings sheet and verify underlying page did not move.
        Navigator.of(tester.element(find.byKey(_kPreviewButtonKey))).pop();
        await _pumpUntil(
          tester,
          () => find.byKey(_kPreviewButtonKey).evaluate().isEmpty,
        );
        expect(pageIndicatorText(), '2/4');

        // Open current-page preview; volume key must not turn underlying page.
        await tester.tap(find.byTooltip('更多'));
        await _pumpUntil(
          tester,
          () => find.byKey(_kPreviewButtonKey).evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(find.byKey(_kPreviewButtonKey));
        await _pumpUntil(
          tester,
          () => find.byType(FilePhotoViewScreen).evaluate().isNotEmpty,
        );

        volumeSink!.success('DOWN');
        volumeSink!.success('DOWN');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        // Return to reader; page stays at 2/4 and volume key works again.
        await tester.tap(find.byIcon(Icons.keyboard_backspace));
        await _pumpUntil(
          tester,
          () => find.byType(FilePhotoViewScreen).evaluate().isEmpty,
        );
        expect(pageIndicatorText(), '2/4');

        volumeSink!.success('DOWN');
        await _pumpUntil(tester, () => pageIndicatorText() == '3/4');

        expect(tester.takeException(), isNull);
        await _unmountAndFlush(tester);
      },
    );
  });

  group('I06: FilePhotoViewScreen bounded decode with full-fidelity zoom', () {
    testWidgets(
      'preserves native resolution for normal pages and caps oversized strips',
      (tester) async {
        final root = await createTempRoot(tester, 'wnacg_q1_i06_');
        final normalFile = File(p.join(root.path, 'normal_120x80.png'));
        final stripFile = File(p.join(root.path, 'strip_180x5000.png'));
        final emptyFile = File(p.join(root.path, 'empty.png'));
        final corruptFile = File(p.join(root.path, 'corrupt.png'));

        await tester.runAsync(() async {
          await normalFile.writeAsBytes(
            _createSolidPng(width: 120, height: 80, r: 30, g: 160, b: 90),
            flush: true,
          );
          await stripFile.writeAsBytes(
            _createSolidPng(width: 180, height: 5000, r: 180, g: 60, b: 40),
            flush: true,
          );
          await emptyFile.writeAsBytes(const <int>[], flush: true);
          await corruptFile.writeAsBytes(
            utf8.encode('not-a-valid-png-image-payload'),
            flush: true,
          );
        });

        // Normal page: full native resolution and preserved zoom bounds.
        await tester.pumpWidget(
          MaterialApp(home: FilePhotoViewScreen(normalFile.path)),
        );
        await tester.pump();
        final normalPhotoView = tester.widget<PhotoView>(
          find.byType(PhotoView),
        );
        expect(normalPhotoView.imageProvider, isNotNull);
        expect(normalPhotoView.imageProvider, isNot(isA<FileImage>()));
        expect(normalPhotoView.initialScale, PhotoViewComputedScale.contained);
        expect(normalPhotoView.minScale, PhotoViewComputedScale.contained);
        expect(normalPhotoView.maxScale, PhotoViewComputedScale.covered);
        expect(
          (normalPhotoView.maxScale as PhotoViewComputedScale).multiplier,
          4.0,
        );

        final normalDecoded = await _decodeImageSize(
          tester,
          normalPhotoView.imageProvider!,
        );
        expect(normalDecoded, equals((width: 120, height: 80)));

        // Oversized strip: proportionally bounded across repeated open/close.
        for (var cycle = 0; cycle < 2; cycle++) {
          await tester.pumpWidget(
            MaterialApp(home: FilePhotoViewScreen(stripFile.path)),
          );
          await tester.pump();
          final stripPhotoView = tester.widget<PhotoView>(
            find.byType(PhotoView),
          );
          final stripDecoded = await _decodeImageSize(
            tester,
            stripPhotoView.imageProvider!,
          );
          expect(stripDecoded.height, maxGalleryDecodeDimension);
          expect(
            stripDecoded.width,
            (180 * maxGalleryDecodeDimension / 5000).round(),
          );
          expect(
            stripDecoded.width * stripDecoded.height,
            lessThanOrEqualTo(maxGalleryDecodePixels),
          );
          await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
          await tester.pump();
        }

        // Empty file fails cleanly when mounted normally, evicts the failed
        // entry from imageCache, and recovers after valid bytes replace it.
        await tester.pumpWidget(
          MaterialApp(home: FilePhotoViewScreen(emptyFile.path)),
        );
        final emptyProvider = tester
            .widget<PhotoView>(find.byType(PhotoView))
            .imageProvider!;
        await _pumpUntil(
          tester,
          () => find.byIcon(Icons.broken_image).evaluate().isNotEmpty,
        );
        expect(tester.takeException(), isA<StateError>());
        final emptyStatus = PaintingBinding.instance.imageCache.statusForKey(
          emptyProvider,
        );
        expect(emptyStatus.pending, isFalse);
        expect(emptyStatus.live, isFalse);
        expect(emptyStatus.keepAlive, isFalse);

        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pump();
        await tester.runAsync(() async {
          await emptyFile.writeAsBytes(
            _createSolidPng(width: 24, height: 16, r: 90, g: 120, b: 200),
            flush: true,
          );
        });
        await tester.pumpWidget(
          MaterialApp(home: FilePhotoViewScreen(emptyFile.path)),
        );
        await tester.pump();
        final recoveredEmptyProvider = tester
            .widget<PhotoView>(find.byType(PhotoView))
            .imageProvider!;
        final recoveredEmptyDecoded = await _decodeImageSize(
          tester,
          recoveredEmptyProvider,
        );
        expect(recoveredEmptyDecoded, equals((width: 24, height: 16)));
        await tester.pump();
        expect(find.byIcon(Icons.broken_image), findsNothing);

        // Non-empty corrupt image fails during decode, evicts the failed entry
        // from imageCache, and recovers once valid bytes replace it.
        await tester.pumpWidget(
          MaterialApp(home: FilePhotoViewScreen(corruptFile.path)),
        );
        final corruptProvider = tester
            .widget<PhotoView>(find.byType(PhotoView))
            .imageProvider!;
        await _pumpUntil(
          tester,
          () => find.byIcon(Icons.broken_image).evaluate().isNotEmpty,
        );
        final corruptError = tester.takeException();
        expect(corruptError, isNotNull);
        expect(corruptError, isNot(isA<StateError>()));
        final corruptStatus = PaintingBinding.instance.imageCache.statusForKey(
          corruptProvider,
        );
        expect(corruptStatus.pending, isFalse);
        expect(corruptStatus.live, isFalse);
        expect(corruptStatus.keepAlive, isFalse);

        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pump();
        await tester.runAsync(() async {
          await corruptFile.writeAsBytes(
            _createSolidPng(width: 32, height: 20, r: 200, g: 140, b: 50),
            flush: true,
          );
        });
        await tester.pumpWidget(
          MaterialApp(home: FilePhotoViewScreen(corruptFile.path)),
        );
        await tester.pump();
        final recoveredCorruptProvider = tester
            .widget<PhotoView>(find.byType(PhotoView))
            .imageProvider!;
        final recoveredCorruptDecoded = await _decodeImageSize(
          tester,
          recoveredCorruptProvider,
        );
        expect(recoveredCorruptDecoded, equals((width: 32, height: 20)));
        await tester.pump();
        expect(find.byIcon(Icons.broken_image), findsNothing);
        expect(tester.takeException(), isNull);

        await _unmountAndFlush(tester);
      },
    );
  });
}
