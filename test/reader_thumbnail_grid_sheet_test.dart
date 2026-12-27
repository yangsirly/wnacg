import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';
import 'dart:typed_data' show Uint8List;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/offline.dart' as offline_backend;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_color_filter.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart'
    show clearResolvedImageMemoryCache;

import '../tool/synthetic_png.dart';

final class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids HTTP.');
  }
}

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _values = <String, List<String>>{};

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>['$value'];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>>
    implements HttpClientResponse {
  final Uint8List _bytes;
  final _FakeHttpHeaders _headers = _FakeHttpHeaders();

  _FakeHttpClientResponse(this._bytes) {
    _headers.set(HttpHeaders.contentTypeHeader, 'image/png');
  }

  @override
  int get statusCode => 200;

  @override
  int get contentLength => _bytes.length;

  @override
  HttpHeaders get headers => _headers;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    return Stream<List<int>>.value(_bytes).listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  @override
  final Uri uri;
  final Uint8List _bytes;
  final void Function(Uri) _onRequest;
  final _FakeHttpHeaders _headers = _FakeHttpHeaders();

  _FakeHttpClientRequest(this.uri, this._bytes, this._onRequest);

  @override
  HttpHeaders get headers => _headers;

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  Future<HttpClientResponse> close() async {
    _onRequest(uri);
    return _FakeHttpClientResponse(_bytes);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeImageHttpClient implements HttpClient {
  final Uint8List _bytes;
  final void Function(Uri) _onRequest;

  _FakeImageHttpClient(this._bytes, this._onRequest);

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  bool autoUncompress = true;

  @override
  String? userAgent;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    return _FakeHttpClientRequest(url, _bytes, _onRequest);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _cacheKeyFor(String url) {
  final uri = Uri.parse(url);
  final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
  return sha256.convert(utf8.encode(canonical)).toString();
}

Uint8List _createTestPng({int width = 80, int height = 110, int seed = 1}) =>
    encodeRgbaPng(
      width: width,
      height: height,
      pixelAt: (x, y) => (
        (seed * 37 + x * 9) & 0xFF,
        (seed * 53 + y * 11) & 0xFF,
        (seed * 71 + x + y) & 0xFF,
        0xFF,
      ),
    );

Future<String> _seedDiskCacheImage({
  required String url,
  required Uint8List pngBytes,
  required int width,
  required int height,
}) async {
  final cacheKey = _cacheKeyFor(url);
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

Future<void> _flushIo(WidgetTester tester, {int ms = 80}) async {
  await tester.pump();
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
  await tester.pump();
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  int maxPumps = 60,
  String Function()? debugInfo,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    if (predicate()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(predicate(), isTrue, reason: debugInfo?.call());
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_thumb_grid_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initConfigs({
    required ReaderType readerType,
    ReaderDirection direction = ReaderDirection.leftToRight,
  }) async {
    await methods.saveProperty(k: 'readerType', v: readerType.toString());
    await methods.saveProperty(k: 'readerDirection', v: direction.toString());
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: ReaderControllerType.controller.toString(),
    );
    await methods.saveProperty(
      k: 'reader_slider_position',
      v: ReaderSliderPosition.bottom.toString(),
    );
    await initHost();
    await initRestorablePreferenceConfigs();
    await initReaderControllerType();
    await initReaderDirection();
    await initReaderSliderPosition();
    await initReaderType();
    await initNoReaderAnime();
    await setNoReaderAnime(true);
    await initContentConvert();
    await initReaderColorFilter();
    await resetReaderColorFilters();
  }

  Future<void> unmountAndFlush(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _BlockAllHttpOverrides();
    site.setSiteHttpClient(
      MockClient((_) async => throw const SocketException('Offline test')),
    );
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () => throw const SocketException('Offline test'),
    );
    feedNetwork.debugSetKind(null);
    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    clearResolvedImageMemoryCache();
  });

  tearDown(() async {
    feedNetwork.debugSetKind(null);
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
    clearResolvedImageMemoryCache();
    for (final dir in tempDirs) {
      try {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {}
    }
    tempDirs.clear();
  });

  group('Modal visual page thumbnail grid sheet', () {
    for (final readerType in <ReaderType>[
      ReaderType.gallery,
      ReaderType.webtoon,
    ]) {
      testWidgets(
        '$readerType: opens thumbnail grid with current highlight & bookmark badges, taps tile to jump, and keeps decode width <= 360',
        (tester) async {
          final root = await createTempRoot(tester, '${readerType.name}_');
          final pages = List<ComicPage>.generate(
            9,
            (i) => ComicPage(
              caption: '${i + 1}.png',
              url:
                  'https://img4.wnimg2.cfd/data/sc/thumb_${readerType.name}_$i.png',
            ),
          );
          final png = _createTestPng(width: 80, height: 110);

          await tester.runAsync(() async {
            await initStorage(root: root.path);
            await initConfigs(
              readerType: readerType,
              direction: readerType == ReaderType.webtoon
                  ? ReaderDirection.topToBottom
                  : ReaderDirection.leftToRight,
            );
            for (final page in pages) {
              await _seedDiskCacheImage(
                url: page.url,
                pngBytes: png,
                width: 80,
                height: 110,
              );
            }
            await methods.toggleReaderBookmark(97101, 4);
          });

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark().copyWith(
                platform: TargetPlatform.android,
              ),
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 97101,
                  cover: '',
                  title: '缩略图网格测试',
                  favouriteId: 0,
                ),
                initRank: 1,
                loadResult: () async => ComicPagesResult(pages: pages),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          final jumpBtn = find.byKey(
            const ValueKey<String>('reader_bottom_page_jump_button'),
          );
          expect(jumpBtn, findsOneWidget);

          await tester.tap(jumpBtn);
          await _pumpUntil(
            tester,
            () =>
                find
                        .descendant(
                          of: find.byKey(
                            const ValueKey<String>('reader_thumbnail_grid'),
                          ),
                          matching: find.byType(Image),
                        )
                        .evaluate()
                        .length >=
                    4 &&
                find
                    .descendant(
                      of: find.byKey(
                        const ValueKey<String>('reader_thumbnail_grid'),
                      ),
                      matching: find.byType(CircularProgressIndicator),
                    )
                    .evaluate()
                    .isEmpty,
            debugInfo: () =>
                'grid=${find.byKey(const ValueKey<String>('reader_thumbnail_grid')).evaluate().length}, '
                'images=${find.descendant(of: find.byKey(const ValueKey<String>('reader_thumbnail_grid')), matching: find.byType(Image)).evaluate().length}, '
                'spinners=${find.descendant(of: find.byKey(const ValueKey<String>('reader_thumbnail_grid')), matching: find.byType(CircularProgressIndicator)).evaluate().length}, '
                'refresh=${find.descendant(of: find.byKey(const ValueKey<String>('reader_thumbnail_grid')), matching: find.byIcon(Icons.refresh_rounded)).evaluate().length}, '
                'cloud=${find.descendant(of: find.byKey(const ValueKey<String>('reader_thumbnail_grid')), matching: find.byIcon(Icons.cloud_download_outlined)).evaluate().length}, '
                'placeholder=${find.descendant(of: find.byKey(const ValueKey<String>('reader_thumbnail_grid')), matching: find.byIcon(Icons.image_outlined)).evaluate().length}',
          );
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey<String>('reader_thumbnail_grid')),
            findsOneWidget,
          );
          // Current page (index 1 -> page 2) shows '当前' badge.
          expect(
            find.byKey(
              const ValueKey<String>('reader_thumbnail_current_badge_1'),
            ),
            findsOneWidget,
          );
          // Bookmarked page (index 4 -> page 5) shows amber bookmark icon.
          final bookmarkFinder = find.byKey(
            const ValueKey<String>('reader_thumbnail_bookmark_4'),
          );
          expect(bookmarkFinder, findsOneWidget);
          expect(tester.widget<Icon>(bookmarkFinder).color, Colors.amber);

          // Decoded thumbnail ResizeImage width is bounded <= 360px.
          final gridImages = tester
              .widgetList<Image>(
                find.descendant(
                  of: find.byKey(
                    const ValueKey<String>('reader_thumbnail_grid'),
                  ),
                  matching: find.byType(Image),
                ),
              )
              .toList();
          expect(gridImages, isNotEmpty);
          for (final img in gridImages) {
            final provider = img.image;
            expect(provider, isA<ResizeImage>());
            final resize = provider as ResizeImage;
            expect(resize.width, isNotNull);
            expect(resize.width!, lessThanOrEqualTo(360));
          }

          // Tap tile 5 (index 5 -> page 6) to jump and close sheet.
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_thumbnail_tile_5')),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey<String>('reader_thumbnail_grid')),
            findsNothing,
          );
          expect(
            tester
                .widget<Text>(
                  find.byKey(
                    const ValueKey<String>('reader_bottom_page_indicator'),
                  ),
                )
                .data,
            '6/9',
          );

          await unmountAndFlush(tester);
        },
      );
    }

    testWidgets(
      'offline comics load thumbnails locally with zero network requests',
      (tester) async {
        final root = await createTempRoot(tester, 'offline_');
        final png = _createTestPng(width: 80, height: 110);
        const comicId = 97102;
        late List<ComicPage> pages;

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(readerType: ReaderType.gallery);
          final dlDir = Directory(
            p.join(dataDir.path, 'downloads', '$comicId'),
          );
          await dlDir.create(recursive: true);
          final coverFile = File(p.join(dlDir.path, 'cover.png'));
          await coverFile.writeAsBytes(png, flush: true);

          await db.insert('downloads', <String, Object?>{
            'id': comicId,
            'title': '离线测试漫画',
            'cover': '',
            'cover_path': 'downloads/$comicId/cover.png',
            'cover_download': 1,
            'status': downloads_backend.downloadStatusSuccess,
            'fetch_page': 1,
            'page_count': 4,
            'page_down': 4,
            'deleting': 0,
          });
          for (var i = 0; i < 4; i++) {
            final file = File(p.join(dlDir.path, 'p$i.png'));
            await file.writeAsBytes(png, flush: true);
            await db.insert('download_pages', <String, Object?>{
              'comic_id': comicId,
              'page_index': i,
              'caption': '${i + 1}.png',
              'url': 'https://img4.wnimg2.cfd/offline/$i.png',
              'path': 'downloads/$comicId/p$i.png',
              'status': downloads_backend.downloadStatusSuccess,
            });
          }
          final loaded = await offline_backend.loadOfflineDownloadPages(
            comicId,
          );
          pages = loaded.pages;
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: ComicSimple(
                id: comicId,
                cover: offline_backend.buildOfflineDownloadCoverUri(comicId),
                title: '离线测试漫画',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await _flushIo(tester);
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey<String>('reader_bottom_page_jump_button')),
        );
        await _pumpUntil(
          tester,
          () =>
              find
                  .descendant(
                    of: find.byKey(
                      const ValueKey<String>('reader_thumbnail_grid'),
                    ),
                    matching: find.byType(Image),
                  )
                  .evaluate()
                  .length ==
              4,
        );
        await tester.pumpAndSettle();

        final gridImages = find.descendant(
          of: find.byKey(const ValueKey<String>('reader_thumbnail_grid')),
          matching: find.byType(Image),
        );
        expect(gridImages, findsNWidgets(4));
        expect(tester.takeException(), isNull);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'metered mobile network shows cached thumbnails immediately and issues zero auto-fetches for uncached tiles until tapped',
      (tester) async {
        final root = await createTempRoot(tester, 'metered_');
        final png = _createTestPng(width: 80, height: 110);
        final requestedUrls = <String>[];
        final pages = List<ComicPage>.generate(
          6,
          (i) => ComicPage(
            caption: '${i + 1}.png',
            url: 'https://img4.wnimg2.cfd/data/sc/metered_$i.png',
          ),
        );

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initConfigs(readerType: ReaderType.gallery);
          // Seed only pages 0 and 1 on disk; leave 2..5 uncached.
          for (var i = 0; i < 2; i++) {
            await _seedDiskCacheImage(
              url: pages[i].url,
              pngBytes: png,
              width: 80,
              height: 110,
            );
          }
          // Configure metered mobile network with allowMobilePreload = false.
          await feedNetwork.setAllowMobilePreload(false);
          feedNetwork.debugSetKind(FeedNetworkKind.mobile);
        });

        cache.configureImageCacheForTest(
          httpClientFactory: () => _FakeImageHttpClient(
            png,
            (uri) => requestedUrls.add(uri.toString()),
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: const ComicSimple(
                id: 97103,
                cover: '',
                title: '流量模式缩略图测试',
                favouriteId: 0,
              ),
              initRank: 0,
              loadResult: () async => ComicPagesResult(pages: pages),
            ),
          ),
        );
        await _flushIo(tester);
        await tester.pumpAndSettle();

        // Clear any reader-level fetches so we strictly measure thumbnail sheet traffic.
        requestedUrls.clear();

        await tester.tap(
          find.byKey(const ValueKey<String>('reader_bottom_page_jump_button')),
        );
        await _pumpUntil(
          tester,
          () =>
              find
                  .byKey(const ValueKey<String>('reader_thumbnail_load_2'))
                  .evaluate()
                  .isNotEmpty &&
              find
                  .descendant(
                    of: find.byKey(
                      const ValueKey<String>('reader_thumbnail_tile_0'),
                    ),
                    matching: find.byType(Image),
                  )
                  .evaluate()
                  .isNotEmpty &&
              find
                  .descendant(
                    of: find.byKey(
                      const ValueKey<String>('reader_thumbnail_grid'),
                    ),
                    matching: find.byType(CircularProgressIndicator),
                  )
                  .evaluate()
                  .isEmpty,
        );
        await tester.pumpAndSettle();

        // Zero automatic network fetches on metered mobile network!
        expect(requestedUrls, isEmpty);

        // Cached tiles 0 and 1 display Image immediately.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('reader_thumbnail_tile_0')),
            matching: find.byType(Image),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('reader_thumbnail_tile_1')),
            matching: find.byType(Image),
          ),
          findsOneWidget,
        );

        // Uncached tile 2 displays explicit tap-to-load control.
        final loadTile2 = find.byKey(
          const ValueKey<String>('reader_thumbnail_load_2'),
        );
        expect(loadTile2, findsOneWidget);

        // Tapping explicit load control fetches ONLY tile 2.
        await tester.tap(loadTile2);
        await _pumpUntil(
          tester,
          () => find
              .descendant(
                of: find.byKey(
                  const ValueKey<String>('reader_thumbnail_tile_2'),
                ),
                matching: find.byType(Image),
              )
              .evaluate()
              .isNotEmpty,
        );
        await tester.pumpAndSettle();

        expect(requestedUrls.length, 1);
        expect(requestedUrls.single, contains('metered_2.png'));
        expect(
          find.descendant(
            of: find.byKey(const ValueKey<String>('reader_thumbnail_tile_2')),
            matching: find.byType(Image),
          ),
          findsOneWidget,
        );

        await unmountAndFlush(tester);
      },
    );

    test(
      'lookupCachedImage returns null on miss and path on hit without issuing HTTP',
      () async {
        final dir = await Directory.systemTemp.createTemp('wnacg_lookup_');
        tempDirs.add(dir);
        await initStorage(root: dir.path);
        await initHost();

        const url = 'https://img4.wnimg2.cfd/data/sc/never_cached.png';
        final miss = await cache.lookupCachedImage(
          host: host,
          url: url,
          ignoreFormat: true,
        );
        expect(miss, isNull);

        final seededPath = await _seedDiskCacheImage(
          url: url,
          pngBytes: _createTestPng(width: 40, height: 60),
          width: 40,
          height: 60,
        );
        final hit = await cache.lookupCachedImage(
          host: host,
          url: url,
          ignoreFormat: true,
        );
        expect(hit, isNotNull);
        expect(hit!.localPath, seededPath);
      },
    );
  });
}
