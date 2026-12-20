import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:another_xlider/another_xlider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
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
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart';
import 'package:wnacg/screens/download_info_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final rawHttpRequests = <String>[];
  final siteRequests = <Uri>[];
  var cacheNetworkAttempts = 0;
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_reader_flow_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temporary storage directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initReaderConfigs({
    required ReaderType readerType,
    ReaderControllerType controllerType = ReaderControllerType.threeArea,
    bool showFullScreenPageNumber = true,
  }) async {
    await methods.saveProperty(k: 'readerType', v: readerType.toString());
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: controllerType.toString(),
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
    await setFullScreenShowPageNumber(showFullScreenPageNumber);
    await initTwoPageDirection();
    await initReaderTwoPageDirection();
    await initVolumeController();
    await initNoReaderAnime();
    await setNoReaderAnime(true);
    await initContentConvert();
  }

  Future<void> reloadReaderConfigsFromStorage() async {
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
    await initContentConvert();
  }

  Future<void> unmountAndFlush(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  setUp(() {
    rawHttpRequests.clear();
    siteRequests.clear();
    cacheNetworkAttempts = 0;

    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectAllHttpOverrides((method, uri) {
      rawHttpRequests.add('$method $uri');
    });

    site.setSiteHttpClient(
      MockClient((request) async {
        siteRequests.add(request.url);
        throw const SocketException('Offline reader test: site HTTP disabled');
      }),
    );

    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () {
        cacheNetworkAttempts++;
        throw const SocketException('Offline reader test: image HTTP disabled');
      },
    );

    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDown(() async {
    await downloads_backend.stopDownloads();
    downloads_backend.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();

    for (final dir in tempDirs) {
      await _deleteDirBestEffort(dir);
    }
    tempDirs.clear();
  });

  group('Reader widget flow (offline storage + local 1x1 PNG)', () {
    testWidgets(
      'WebToon reader displays offline cached 1x1 PNGs and restores saved progress across storage restart',
      (tester) async {
        final root = await createTempRoot(tester, 'webtoon_');
        const comic = ComicSimple(
          id: 41001,
          cover: 'https://img4.wnimg2.cfd/data/reader_flow/wt_cover.png',
          title: '离线阅读测试本',
          favouriteId: 0,
        );
        const pages = <ComicPage>[
          ComicPage(
            caption: '001.png',
            url: 'https://img4.wnimg2.cfd/data/reader_flow/wt_p0.png',
          ),
          ComicPage(
            caption: '002.png',
            url: 'https://img4.wnimg2.cfd/data/reader_flow/wt_p1.png',
          ),
          ComicPage(
            caption: '003.png',
            url: 'https://img4.wnimg2.cfd/data/reader_flow/wt_p2.png',
          ),
          ComicPage(
            caption: '004.png',
            url: 'https://img4.wnimg2.cfd/data/reader_flow/wt_p3.png',
          ),
        ];

        final cachedPaths = <String, String>{};
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(readerType: ReaderType.webtoon);
          for (var i = 0; i < pages.length; i++) {
            final png = _createTestPng(width: 1, height: 1, seed: i + 1);
            cachedPaths[pages[i].url] = await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: png,
              width: 1,
              height: 1,
            );
          }
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: ComicReaderScreen(
              comic: comic,
              initRank: 0,
              loadResult: () async => const ComicPagesResult(pages: pages),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.byType(FlutterSlider).evaluate().isNotEmpty &&
              _hasDecodedWebToonPage(tester, pages[0].url) &&
              _noLoadingIconsInReader(tester),
        );

        expect(find.text(comic.title), findsOneWidget);
        expect(
          tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values,
          equals(<double>[0.0]),
        );
        _expectWebToonPageRenderedOffline(
          tester,
          url: pages[0].url,
          expectedLocalPath: cachedPaths[pages[0].url]!,
        );
        expect(
          find.descendant(
            of: find.byType(ComicReaderScreen),
            matching: find.byIcon(Icons.error_outline),
          ),
          findsNothing,
        );

        // Turn two pages forward via the reader's bottom three-area tap target
        // (0 -> 1 -> 2) and verify progress is written to SQLite.
        await tester.tapAt(const Offset(400, 470));
        await _pumpUntil(
          tester,
          () =>
              _readerSliderIndex(tester) == 1 &&
              _hasDecodedWebToonPage(tester, pages[1].url) &&
              _noLoadingIconsInReader(tester),
        );

        await tester.tapAt(const Offset(400, 470));
        await _pumpUntil(
          tester,
          () =>
              _readerSliderIndex(tester) == 2 &&
              _hasDecodedWebToonPage(tester, pages[2].url) &&
              _noLoadingIconsInReader(tester),
        );

        await _waitForViewLog(tester, comic.id, expectedRank: 2);

        // Simulate full cold restart: unmount, close SQLite, clear image cache,
        // reopen the same temp storage, and reload reader configs from disk.
        await unmountAndFlush(tester);
        await tester.runAsync(() async {
          await closeStorage();
          await initStorage(root: root.path);
          await reloadReaderConfigsFromStorage();
        });

        final restoredRank = await tester.runAsync(
          () => methods.loadViewLog(comic.id),
        );
        expect(restoredRank, 2);

        // Reopen reader at the restored progress in fullscreen mode to verify
        // both the visible page counter ("3 / 4") and offline image rendering.
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: ComicReaderScreen(
              comic: comic,
              initRank: restoredRank!,
              fullScreenOnInit: true,
              loadResult: () async => const ComicPagesResult(pages: pages),
            ),
          ),
        );

        await _pumpUntil(
          tester,
          () =>
              find.text('3 / 4').evaluate().isNotEmpty &&
              _hasDecodedWebToonPage(tester, pages[2].url) &&
              _noLoadingIconsInReader(tester),
        );

        expect(find.text('3 / 4'), findsOneWidget);
        _expectWebToonPageRenderedOffline(
          tester,
          url: pages[2].url,
          expectedLocalPath: cachedPaths[pages[2].url]!,
        );
        expect(
          find.descendant(
            of: find.byType(ComicReaderScreen),
            matching: find.byIcon(Icons.error_outline),
          ),
          findsNothing,
        );

        // Tap center area to exit fullscreen and confirm the slider also
        // reflects the restored index 2.
        await tester.tapAt(const Offset(400, 300));
        await _pumpUntil(
          tester,
          () => find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        expect(
          tester.widget<FlutterSlider>(find.byType(FlutterSlider)).values,
          equals(<double>[2.0]),
        );

        // Strict offline check: zero network calls throughout the entire flow.
        expect(rawHttpRequests, isEmpty);
        expect(siteRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'DownloadInfoScreen continue-read restores progress into Gallery reader and displays offline 1x1 PNGs',
      (tester) async {
        final root = await createTempRoot(tester, 'download_gallery_');
        const comicId = 42002;
        const coverUrl = 'https://img4.wnimg2.cfd/data/reader_flow/dl_cover.png';
        const title = '离线下载续读测试本';
        const pageUrls = <String>[
          'https://img4.wnimg2.cfd/data/reader_flow/dl_p0.png',
          'https://img4.wnimg2.cfd/data/reader_flow/dl_p1.png',
          'https://img4.wnimg2.cfd/data/reader_flow/dl_p2.png',
          'https://img4.wnimg2.cfd/data/reader_flow/dl_p3.png',
        ];

        late ComicDownloadDto downloadDto;
        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initReaderConfigs(readerType: ReaderType.gallery);

          // Seed completed SQLite download records + offline files under
          // dataDir/downloads/<id>.
          final coverPng = _createTestPng(width: 1, height: 1, seed: 10);
          final coverDownloadFile = File(
            p.join(
              dataDir.path,
              downloads_backend.downloadsDirName,
              '$comicId',
              'cover.png',
            ),
          );
          await coverDownloadFile.parent.create(recursive: true);
          await coverDownloadFile.writeAsBytes(coverPng, flush: true);

          await db.insert('downloads', <String, Object?>{
            'id': comicId,
            'host': host,
            'cover': coverUrl,
            'title': title,
            'status': downloads_backend.downloadStatusSuccess,
            'cover_download': 1,
            'fetched_info': 1,
            'fetch_page': 1,
            'page_count': pageUrls.length,
            'page_down': pageUrls.length,
            'deleting': 0,
            'cover_path': coverDownloadFile.path,
            'labels_json': '["同人誌"]',
            'tags_json': '["离线测试"]',
            'description': '本地离线测试漫画',
            'created_at': 1000,
            'updated_at': 1000,
          });

          for (var i = 0; i < pageUrls.length; i++) {
            final pagePng = _createTestPng(width: 1, height: 1, seed: 20 + i);
            final downloadPageFile = File(
              p.join(
                dataDir.path,
                downloads_backend.downloadsDirName,
                '$comicId',
                'pages',
                '${i.toString().padLeft(5, '0')}.png',
              ),
            );
            await downloadPageFile.parent.create(recursive: true);
            await downloadPageFile.writeAsBytes(pagePng, flush: true);

            await db.insert('download_pages', <String, Object?>{
              'comic_id': comicId,
              'page_index': i,
              'width': 1,
              'height': 1,
              'format': 'png',
              'path': downloadPageFile.path,
              'url': pageUrls[i],
              'caption': '${i + 1}.png',
              'status': downloads_backend.downloadStatusSuccess,
            });
          }

          // Persist prior reading progress at page index 2 (3rd page).
          await methods.updateViewLog(comicId, 2);

          final listRes = await methods.downloads();
          expect(listRes.downloads, hasLength(1));
          downloadDto = listRes.downloads.single;
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: DownloadInfoScreen(downloadDto),
          ),
        );

        // Wait until DownloadInfoScreen loads download metadata, cover image,
        // and saved reading progress (which reveals the continue-read FAB).
        await _pumpUntil(
          tester,
          () =>
              find
                  .byKey(const Key('CONTINUE_READ_BUTTON'))
                  .evaluate()
                  .isNotEmpty &&
              find.byIcon(Icons.auto_stories).evaluate().isNotEmpty &&
              find.byIcon(Icons.downloading).evaluate().isEmpty &&
              find.byType(RawImage).evaluate().isNotEmpty &&
              tester.widget<RawImage>(find.byType(RawImage).first).image !=
                  null,
        );

        expect(find.text(title), findsNWidgets(2));
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text(title),
          ),
          findsOneWidget,
        );
        expect(find.byIcon(Icons.error_outline), findsNothing);

        // Tap continue-read FAB to enter ComicReaderScreen at restored rank 2.
        await tester.tap(find.byIcon(Icons.auto_stories));
        await tester.pump();

        await _pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              _readerGalleryPage(tester) == 2.0 &&
              _readerSliderIndex(tester) == 2 &&
              _hasDecodedGalleryPage(
                tester,
                'wnacg-download://page/42002/2',
              ) &&
              _noLoadingIconsInReader(tester),
        );
        // Allow the MaterialPageRoute push transition to finish before tapping.
        await tester.pump(const Duration(milliseconds: 400));

        expect(_readerGalleryPage(tester), 2.0);
        expect(_readerSliderIndex(tester), 2);
        _expectGalleryPageRenderedOffline(
          tester,
          url: 'wnacg-download://page/42002/2',
        );
        expect(
          find.descendant(
            of: find.byType(ComicReaderScreen),
            matching: find.byIcon(Icons.error_outline),
          ),
          findsNothing,
        );

        // Advance to page 3 (4th page) and confirm UI + SQLite progress update.
        await tester.tapAt(const Offset(400, 470));
        await _pumpUntil(
          tester,
          () =>
              _readerSliderIndex(tester) == 3 &&
              _readerGalleryPage(tester) == 3.0 &&
              _hasDecodedGalleryPage(
                tester,
                'wnacg-download://page/42002/3',
              ) &&
              _noLoadingIconsInReader(tester),
        );

        expect(_readerGalleryPage(tester), 3.0);
        expect(_readerSliderIndex(tester), 3);
        _expectGalleryPageRenderedOffline(
          tester,
          url: 'wnacg-download://page/42002/3',
        );
        await _waitForViewLog(tester, comicId, expectedRank: 3);

        // Strict offline check: zero network calls throughout the entire flow.
        expect(rawHttpRequests, isEmpty);
        expect(siteRequests, isEmpty);
        expect(cacheNetworkAttempts, 0);

        await unmountAndFlush(tester);
      },
    );
  });
}

int? _readerSliderIndex(WidgetTester tester) {
  final sliderFinder = find.descendant(
    of: find.byType(ComicReaderScreen),
    matching: find.byType(FlutterSlider),
  );
  if (sliderFinder.evaluate().isEmpty) {
    return null;
  }
  final values = tester.widget<FlutterSlider>(sliderFinder.first).values;
  if (values.isEmpty) {
    return null;
  }
  return values.first.round();
}

double? _readerGalleryPage(WidgetTester tester) {
  final pageViewFinder = find.descendant(
    of: find.byType(ComicReaderScreen),
    matching: find.byType(PageView),
  );
  if (pageViewFinder.evaluate().isEmpty) {
    return null;
  }
  final controller = tester.widget<PageView>(pageViewFinder.first).controller;
  if (controller == null || !controller.hasClients) {
    return null;
  }
  return controller.page;
}

bool _noLoadingIconsInReader(WidgetTester tester) {
  return find
      .descendant(
        of: find.byType(ComicReaderScreen),
        matching: find.byIcon(Icons.downloading),
      )
      .evaluate()
      .isEmpty;
}

Finder _findWebToonComicImage(String url) {
  return find.descendant(
    of: find.byType(ComicReaderScreen),
    matching: find.byWidgetPredicate(
      (widget) => widget is ComicImage && widget.url == url,
    ),
  );
}

bool _hasDecodedWebToonPage(WidgetTester tester, String url) {
  final pageFinder = _findWebToonComicImage(url);
  if (pageFinder.evaluate().isEmpty) {
    return false;
  }
  final rawFinder = find.descendant(
    of: pageFinder,
    matching: find.byType(RawImage),
  );
  if (rawFinder.evaluate().isEmpty) {
    return false;
  }
  final rawImage = tester.widget<RawImage>(rawFinder.first);
  return rawImage.image != null;
}

void _expectWebToonPageRenderedOffline(
  WidgetTester tester, {
  required String url,
  required String expectedLocalPath,
}) {
  final pageFinder = _findWebToonComicImage(url);
  expect(pageFinder, findsOneWidget);

  final imageFinder = find.descendant(
    of: pageFinder,
    matching: find.byType(Image),
  );
  expect(imageFinder, findsOneWidget);

  final imageWidget = tester.widget<Image>(imageFinder);
  expect(imageWidget.image, isA<FileImage>());
  final fileImage = imageWidget.image as FileImage;
  expect(p.normalize(fileImage.file.path), p.normalize(expectedLocalPath));
  expect(fileImage.file.existsSync(), isTrue);

  final rawFinder = find.descendant(
    of: pageFinder,
    matching: find.byType(RawImage),
  );
  expect(rawFinder, findsOneWidget);
  final rawImage = tester.widget<RawImage>(rawFinder);
  expect(rawImage.image, isNotNull);
  expect(rawImage.image!.width, 1);
  expect(rawImage.image!.height, 1);
}

Finder _findGalleryPageImage(String url) {
  return find.descendant(
    of: find.byType(ComicReaderScreen),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is Image &&
          widget.image is ComicImageProvider &&
          (widget.image as ComicImageProvider).url == url,
    ),
  );
}

bool _hasDecodedGalleryPage(WidgetTester tester, String url) {
  final imageFinder = _findGalleryPageImage(url);
  if (imageFinder.evaluate().isEmpty) {
    return false;
  }
  final rawFinder = find.descendant(
    of: imageFinder,
    matching: find.byType(RawImage),
  );
  if (rawFinder.evaluate().isEmpty) {
    return false;
  }
  final rawImage = tester.widget<RawImage>(rawFinder.first);
  return rawImage.image != null;
}

void _expectGalleryPageRenderedOffline(
  WidgetTester tester, {
  required String url,
}) {
  final imageFinder = _findGalleryPageImage(url);
  expect(imageFinder, findsOneWidget);

  final rawFinder = find.descendant(
    of: imageFinder,
    matching: find.byType(RawImage),
  );
  expect(rawFinder, findsOneWidget);
  final rawImage = tester.widget<RawImage>(rawFinder);
  expect(rawImage.image, isNotNull);
  expect(rawImage.image!.width, 1);
  expect(rawImage.image!.height, 1);
}

Future<void> _waitForViewLog(
  WidgetTester tester,
  int comicId, {
  required int expectedRank,
  int maxAttempts = 80,
}) async {
  int? lastValue;
  for (var i = 0; i < maxAttempts; i++) {
    lastValue = await tester.runAsync(() => methods.loadViewLog(comicId));
    if (lastValue == expectedRank) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump();
  }
  expect(
    lastValue,
    expectedRank,
    reason: 'Timed out waiting for view_log($comicId) to become $expectedRank.',
  );
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  int maxAttempts = 120,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump();
    if (ready()) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (ready()) {
      return;
    }
  }
  final texts = tester
      .widgetList<Text>(find.byType(Text))
      .map((text) => text.data)
      .whereType<String>()
      .take(30)
      .join(' | ');
  fail('Expected reader UI state did not appear. texts: $texts');
}

/// Seeds a valid disk cache entry directly under `dataDir/image_cache/` so
/// `methods.cacheImage(url)` hits local disk without touching any network.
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

Future<void> _deleteDirBestEffort(Directory dir) async {
  if (!await dir.exists()) return;
  try {
    await dir.delete(recursive: true);
  } catch (_) {
    // Best-effort cleanup for Windows file-handle release timing.
  }
}

class _RejectAllHttpOverrides extends HttpOverrides {
  final void Function(String method, Uri uri) onRequest;

  _RejectAllHttpOverrides(this.onRequest);

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return _RejectAllHttpClient(onRequest);
  }
}

class _RejectAllHttpClient implements HttpClient {
  final void Function(String method, Uri uri) onRequest;

  _RejectAllHttpClient(this.onRequest);

  @override
  bool autoUncompress = true;

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  int? maxConnectionsPerHost;

  @override
  String? userAgent;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    onRequest(method, url);
    return Future<HttpClientRequest>.error(
      const SocketException('Offline reader test: raw HTTP disabled'),
    );
  }

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) {
    return openUrl(
      method,
      Uri(scheme: 'http', host: host, port: port, path: path),
    );
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);

  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);

  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);

  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);

  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      open('GET', host, port, path);

  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      open('POST', host, port, path);

  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      open('HEAD', host, port, path);

  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      open('PUT', host, port, path);

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      open('DELETE', host, port, path);

  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      open('PATCH', host, port, path);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
      'Offline HttpClient does not support ${invocation.memberName}',
    );
  }
}

/// Builds a valid RGB PNG image of exact dimensions [width] x [height] using
/// standard PNG chunks and `dart:io`'s [zlib] encoder.
Uint8List _createTestPng({
  required int width,
  required int height,
  int seed = 0,
}) {
  final output = BytesBuilder(copy: false);
  output.add(const <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);

  final ihdr = BytesBuilder(copy: false);
  _writeUint32BE(ihdr, width);
  _writeUint32BE(ihdr, height);
  ihdr.add(const <int>[
    8, // bit depth
    2, // color type: RGB
    0, // compression method
    0, // filter method
    0, // interlace method
  ]);
  _writePngChunk(output, 'IHDR', ihdr.takeBytes());

  final rawScanlines = BytesBuilder(copy: false);
  var state = (seed + 1) * 0x9E3779B1;
  for (var y = 0; y < height; y++) {
    rawScanlines.addByte(0); // filter type: None
    for (var x = 0; x < width; x++) {
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      rawScanlines.addByte((state >>> 16) & 0xFF);
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      rawScanlines.addByte((state >>> 16) & 0xFF);
      state = (state * 1664525 + 1013904223) & 0xFFFFFFFF;
      rawScanlines.addByte((state >>> 16) & 0xFF);
    }
  }
  final compressed = zlib.encode(rawScanlines.takeBytes());
  _writePngChunk(output, 'IDAT', compressed);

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
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xEDB88320;
      } else {
        crc = crc >>> 1;
      }
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
