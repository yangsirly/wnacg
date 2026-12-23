import 'dart:convert' show ascii, jsonEncode, utf8;
import 'dart:io' hide BytesBuilder;
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:another_xlider/another_xlider.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/comic_reader_override.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_background.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_dim_overlay.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_keep_screen_on.dart';
import 'package:wnacg/configs/reader_scroll_by_screen_percentage.dart';
import 'package:wnacg/configs/reader_side_inset.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/two_page_single_cover.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart';

const Key _kPrevChapterKey = ValueKey<String>('reader_bottom_prev_chapter');
const Key _kNextChapterKey = ValueKey<String>('reader_bottom_next_chapter');
const Key _kChapterListKey = ValueKey<String>('reader_appbar_chapter_list');
const Key _kChapterDrawerKey = ValueKey<String>('reader_chapter_drawer');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await tester.runAsync(
      () => Directory.systemTemp.createTemp('wnacg_ch_nav_$suffix'),
    );
    if (dir == null) {
      fail('Failed to create temp directory.');
    }
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initAllReaderConfigs() async {
    await methods.saveProperty(k: 'host', v: 'https://test.wnacg.invalid');
    await methods.saveProperty(
      k: 'reader_controller_type',
      v: ReaderControllerType.controller.toString(),
    );
    await methods.saveProperty(
      k: 'reader_slider_position',
      v: ReaderSliderPosition.bottom.toString(),
    );
    await methods.saveProperty(
      k: 'readerType',
      v: ReaderType.gallery.toString(),
    );
    await methods.saveProperty(
      k: 'readerDirection',
      v: ReaderDirection.leftToRight.toString(),
    );
    await initHost();
    await initReaderControllerType();
    await initReaderDirection();
    await initReaderSliderPosition();
    await initReaderType();
    await initComicReaderOverrides();
    await initWebToonScrollMode();
    await initReaderScrollByScreenPercentage();
    await initReaderZoomScale();
    await initReaderSideInset();
    await initReaderWheel();
    await initDragRegionLock();
    await initGestureSpeed();
    await initFullScreenPageNumber();
    await setFullScreenShowPageNumber(true);
    await initTwoPageDirection();
    await initTwoPageSingleCover();
    await initReaderTwoPageDirection();
    await initVolumeController();
    await initReaderKeepScreenOn();
    await initReaderBackground();
    await initReaderDimOverlay();
    await initAppOrientation();
    await initNoReaderAnime();
    await setNoReaderAnime(true);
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
    clearResolvedImageMemoryCache();
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _BlockAllHttpOverrides();
    site.setSiteHttpClient(
      MockClient((_) async => throw const SocketException('Offline test')),
    );
    cache.resetImageCacheForTest();
    clearResolvedImageMemoryCache();
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    cache.resetImageCacheForTest();
    clearResolvedImageMemoryCache();
    HttpOverrides.global = previousHttpOverrides;
    await closeStorage();
    for (final dir in tempDirs) {
      try {
        if (dir.existsSync()) {
          dir.deleteSync(recursive: true);
        }
      } catch (_) {}
    }
    tempDirs.clear();
  });

  group('Bidirectional chapter navigation and in-reader chapter drawer', () {
    testWidgets(
      'start/middle/end chapter buttons, narrow 320dp layout without overflow, and standalone hiding',
      (tester) async {
        final root = await createTempRoot(tester, 'bidi_');
        final png = _createTestPng(
          width: 24,
          height: 32,
          r: 80,
          g: 120,
          b: 190,
        );
        const ch1 = ComicSimple(
          id: 94101,
          cover: 'https://img4.wnimg2.cfd/data/ch/c1.png',
          title: '第 1 话',
          favouriteId: 0,
        );
        const ch2 = ComicSimple(
          id: 94102,
          cover: 'https://img4.wnimg2.cfd/data/ch/c2.png',
          title: '第 2 话',
          favouriteId: 0,
        );
        const ch3 = ComicSimple(
          id: 94103,
          cover: 'https://img4.wnimg2.cfd/data/ch/c3.png',
          title: '第 3 话',
          favouriteId: 0,
        );
        final ch1Pages = <ComicPage>[
          const ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/ch/1_0.png',
          ),
          const ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/ch/1_1.png',
          ),
        ];
        final ch2Pages = <ComicPage>[
          const ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/ch/2_0.png',
          ),
          const ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/ch/2_1.png',
          ),
        ];
        final ch3Pages = <ComicPage>[
          const ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/ch/3_0.png',
          ),
          const ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/ch/3_1.png',
          ),
        ];

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllReaderConfigs();
          for (final page in [...ch1Pages, ...ch2Pages, ...ch3Pages]) {
            await _seedDiskCacheImage(
              root: root.path,
              url: page.url,
              bytes: png,
            );
          }
        });

        site.setSiteHttpClient(
          MockClient((http.Request req) async {
            if (req.url.path == '/photos-item-aid-${ch1.id}.html') {
              return http.Response(
                _pagesHtml(ch1Pages.map((e) => e.url).toList()),
                200,
              );
            }
            if (req.url.path == '/photos-item-aid-${ch2.id}.html') {
              return http.Response(
                _pagesHtml(ch2Pages.map((e) => e.url).toList()),
                200,
              );
            }
            if (req.url.path == '/photos-item-aid-${ch3.id}.html') {
              return http.Response(
                _pagesHtml(ch3Pages.map((e) => e.url).toList()),
                200,
              );
            }
            return http.Response('not found', 404);
          }),
        );

        // Narrow 320dp viewport on middle chapter (ch2): both prev & next shown cleanly.
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var completionCount = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: ComicReaderScreen(
              comic: ch2,
              chapters: const <ComicSimple>[ch1, ch2, ch3],
              chapterIndex: 1,
              completionWorkId: 94100,
              onCompletion: () => completionCount += 1,
              loadResult: () async => ComicPagesResult(pages: ch2Pages),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byType(FlutterSlider).evaluate().isNotEmpty,
        );

        expect(tester.takeException(), isNull);
        expect(find.byKey(_kPrevChapterKey), findsOneWidget);
        expect(find.byKey(_kNextChapterKey), findsOneWidget);
        expect(find.byKey(_kChapterListKey), findsOneWidget);

        // Tap 上一章 -> navigates to ch1 (first chapter): prev hidden, next shown.
        await tester.tap(find.byKey(_kPrevChapterKey));
        await _pumpUntil(
          tester,
          () =>
              find.text(ch1.title).evaluate().isNotEmpty &&
              find.text(ch2.title).evaluate().isEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        expect(find.byKey(_kPrevChapterKey), findsNothing);
        expect(find.byKey(_kNextChapterKey), findsOneWidget);

        // Jump to ch3 (last chapter) via drawer -> prev shown, next hidden, completion preserved.
        await tester.tap(find.byKey(_kChapterListKey));
        await tester.pumpAndSettle();
        expect(find.byKey(_kChapterDrawerKey), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_chapter_item_2')),
        );
        await _pumpUntil(
          tester,
          () =>
              find.text(ch3.title).evaluate().isNotEmpty &&
              find.text(ch1.title).evaluate().isEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        expect(find.byKey(_kPrevChapterKey), findsOneWidget);
        expect(find.byKey(_kNextChapterKey), findsNothing);

        // Advance to page 2 of ch3 so 结束阅读 pill appears and fires onCompletion.
        await tester.tap(find.byKey(_kChapterListKey));
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        // Swipe left in LTR single-page gallery to reach final page 2/2.
        await tester.drag(
          find.byType(ComicReaderScreen),
          const Offset(-250, 0),
        );
        await tester.pumpAndSettle();
        expect(find.text('结束阅读'), findsOneWidget);
        await tester.tap(find.text('结束阅读'));
        await tester.pump();
        expect(completionCount, 1);

        // Single-chapter / standalone hides prev, next, and chapter list button.
        await unmountAndFlush(tester);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            home: ComicReaderScreen(
              comic: ch1,
              chapters: const <ComicSimple>[ch1],
              chapterIndex: 0,
              loadResult: () async => ComicPagesResult(pages: ch1Pages),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        expect(find.byKey(_kPrevChapterKey), findsNothing);
        expect(find.byKey(_kNextChapterKey), findsNothing);
        expect(find.byKey(_kChapterListKey), findsNothing);

        await unmountAndFlush(tester);
      },
    );

    testWidgets(
      'chapter drawer reads local read/download badges with zero network calls and loads downloaded chapter offline with online fallback',
      (tester) async {
        final root = await createTempRoot(tester, 'drawer_offline_');
        final png = _createTestPng(
          width: 24,
          height: 32,
          r: 40,
          g: 180,
          b: 120,
        );
        const ch1 = ComicSimple(
          id: 94201,
          cover: 'https://img4.wnimg2.cfd/data/off/c1.png',
          title: '第一章',
          favouriteId: 0,
        );
        const ch2 = ComicSimple(
          id: 94202,
          cover: 'https://img4.wnimg2.cfd/data/off/c2.png',
          title: '第二章',
          favouriteId: 0,
        );
        const ch3 = ComicSimple(
          id: 94203,
          cover: 'https://img4.wnimg2.cfd/data/off/c3.png',
          title: '第三章',
          favouriteId: 0,
        );
        final ch1Pages = <ComicPage>[
          const ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/off/1_0.png',
          ),
          const ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/off/1_1.png',
          ),
        ];
        final ch3OnlinePages = <ComicPage>[
          const ComicPage(
            caption: '1.png',
            url: 'https://img4.wnimg2.cfd/data/off/3_0.png',
          ),
          const ComicPage(
            caption: '2.png',
            url: 'https://img4.wnimg2.cfd/data/off/3_1.png',
          ),
        ];

        final networkRequests = <String>[];

        await tester.runAsync(() async {
          await initStorage(root: root.path);
          await initAllReaderConfigs();
          for (final page in [...ch1Pages, ...ch3OnlinePages]) {
            await _seedDiskCacheImage(
              root: root.path,
              url: page.url,
              bytes: png,
            );
          }
          // Mark ch2 as read in local view_log.
          await methods.saveViewInfo(ch2, initialRank: 0);

          // Seed ch2 as a completed download with valid local page files.
          final ch2File0 = File(p.join(root.path, 'dl_ch2_p0.png'));
          final ch2File1 = File(p.join(root.path, 'dl_ch2_p1.png'));
          await ch2File0.writeAsBytes(png, flush: true);
          await ch2File1.writeAsBytes(png, flush: true);
          final now = DateTime.now().millisecondsSinceEpoch;
          await db.insert('downloads', <String, Object?>{
            'id': ch2.id,
            'host': 'https://test.wnacg.invalid',
            'title': ch2.title,
            'cover': ch2.cover,
            'cover_path': ch2File0.path,
            'cover_download': 1,
            'fetched_info': 1,
            'fetch_page': 1,
            'labels_json': '[]',
            'tags_json': '[]',
            'description': '',
            'page_count': 2,
            'page_down': 2,
            'status': downloads_backend.downloadStatusSuccess,
            'deleting': 0,
            'created_at': now,
            'updated_at': now,
          });
          for (var i = 0; i < 2; i++) {
            await db.insert('download_pages', <String, Object?>{
              'comic_id': ch2.id,
              'page_index': i,
              'caption': '${i + 1}.png',
              'url': 'https://img4.wnimg2.cfd/data/off/2_$i.png',
              'path': i == 0 ? ch2File0.path : ch2File1.path,
              'format': 'png',
              'width': 24,
              'height': 32,
              'status': downloads_backend.downloadStatusSuccess,
            });
          }

          // Seed ch3 as a completed download whose local page record is broken -> triggers online fallback.
          await db.insert('downloads', <String, Object?>{
            'id': ch3.id,
            'host': 'https://test.wnacg.invalid',
            'title': ch3.title,
            'cover': ch3.cover,
            'cover_path': '',
            'cover_download': 1,
            'fetched_info': 1,
            'fetch_page': 1,
            'labels_json': '[]',
            'tags_json': '[]',
            'description': '',
            'page_count': 2,
            'page_down': 2,
            'status': downloads_backend.downloadStatusSuccess,
            'deleting': 0,
            'created_at': now + 1,
            'updated_at': now + 1,
          });
          await db.insert('download_pages', <String, Object?>{
            'comic_id': ch3.id,
            'page_index': 0,
            'caption': '1.png',
            'url': ch3OnlinePages.first.url,
            'path': '',
            'format': 'png',
            'width': 24,
            'height': 32,
            'status': downloads_backend.downloadStatusSuccess,
          });
        });

        site.setSiteHttpClient(
          MockClient((http.Request req) async {
            networkRequests.add(req.url.path);
            if (req.url.path == '/photos-item-aid-${ch3.id}.html') {
              return http.Response(
                _pagesHtml(ch3OnlinePages.map((e) => e.url).toList()),
                200,
              );
            }
            return http.Response('unexpected network request', 500);
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: ComicReaderScreen(
              comic: ch1,
              chapters: const <ComicSimple>[ch1, ch2, ch3],
              chapterIndex: 0,
              loadResult: () async => ComicPagesResult(pages: ch1Pages),
            ),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.byType(FlutterSlider).evaluate().isNotEmpty,
        );

        // Open chapter drawer -> zero network calls, shows 当前, 已读, and 已下载 badges.
        await tester.tap(find.byKey(_kChapterListKey));
        await _pumpUntil(
          tester,
          () =>
              find.byKey(_kChapterDrawerKey).evaluate().isNotEmpty &&
              find.text('已读').evaluate().isNotEmpty &&
              find.text('已下载').evaluate().length == 2,
        );
        expect(find.byKey(_kChapterDrawerKey), findsOneWidget);
        await tester.pumpAndSettle();
        expect(networkRequests, isEmpty);
        expect(find.text('当前'), findsOneWidget);
        expect(find.text('已读'), findsOneWidget);
        expect(find.text('已下载'), findsNWidgets(2));

        // Tap ch2 (downloaded locally) -> loads via offlineDownloadPages with ZERO network calls!
        await tester.tap(
          find.byKey(const ValueKey<String>('reader_chapter_item_1')),
        );
        await _pumpUntil(
          tester,
          () =>
              find.text(ch2.title).evaluate().isNotEmpty &&
              find.text(ch1.title).evaluate().isEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        expect(networkRequests, isEmpty);

        // Tap 下一章 -> ch3 has missing local file -> falls back to online comicPages!
        await tester.tap(find.byKey(_kNextChapterKey));
        await _pumpUntil(
          tester,
          () =>
              find.text(ch3.title).evaluate().isNotEmpty &&
              find.text(ch2.title).evaluate().isEmpty &&
              find.byType(FlutterSlider).evaluate().isNotEmpty,
        );
        expect(networkRequests, contains('/photos-item-aid-${ch3.id}.html'));

        await tester.pump(const Duration(seconds: 5));
        await unmountAndFlush(tester);
      },
    );
  });
}

String _pagesHtml(List<String> urls) {
  final urlsJson = jsonEncode(urls);
  return 'mReader.initData({"page_url":$urlsJson});';
}

String _cacheKeyFor(String url) {
  final uri = Uri.parse(url);
  final canonical = 'https://${uri.host.toLowerCase()}${uri.path}';
  return sha256.convert(utf8.encode(canonical)).toString();
}

Future<String> _seedDiskCacheImage({
  required String root,
  required String url,
  required Uint8List bytes,
  int width = 24,
  int height = 32,
}) async {
  final key = _cacheKeyFor(url);
  final dir = Directory(p.normalize(p.join(dataDir.path, cache.imageCacheDirName)));
  await dir.create(recursive: true);
  final fileName = '$key.png';
  final file = File(p.join(dir.path, fileName));
  await file.writeAsBytes(bytes, flush: true);
  final stat = await file.stat();
  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final metaFile = File(p.join(dir.path, '$key.meta.json'));
  await metaFile.writeAsString(
    jsonEncode(<String, Object>{
      'file': fileName,
      'width': width,
      'height': height,
      'size': bytes.length,
      'updatedAt': nowMs,
      'accessedAt': nowMs,
      'fileMtime': stat.modified.millisecondsSinceEpoch,
    }),
    flush: true,
  );
  return p.normalize(file.path);
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  int maxPumps = 60,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    if (predicate()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  fail('Timed out waiting for condition.');
}

final class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids HTTP.');
  }
}

Uint8List _createTestPng({
  required int width,
  required int height,
  required int r,
  required int g,
  required int b,
}) {
  final raw = BytesBuilder();
  for (var y = 0; y < height; y++) {
    raw.addByte(0);
    for (var x = 0; x < width; x++) {
      raw.addByte(r);
      raw.addByte(g);
      raw.addByte(b);
      raw.addByte(255);
    }
  }
  final compressed = zlib.encode(raw.toBytes());
  final out = BytesBuilder();
  out.add(const <int>[137, 80, 78, 71, 13, 10, 26, 10]);

  void writeChunk(String type, List<int> data) {
    final typeBytes = ascii.encode(type);
    final length = data.length;
    out.add(<int>[
      (length >> 24) & 0xff,
      (length >> 16) & 0xff,
      (length >> 8) & 0xff,
      length & 0xff,
    ]);
    out.add(typeBytes);
    out.add(data);
    final crc = _crc32(<int>[...typeBytes, ...data]);
    out.add(<int>[
      (crc >> 24) & 0xff,
      (crc >> 16) & 0xff,
      (crc >> 8) & 0xff,
      crc & 0xff,
    ]);
  }

  writeChunk('IHDR', <int>[
    (width >> 24) & 0xff,
    (width >> 16) & 0xff,
    (width >> 8) & 0xff,
    width & 0xff,
    (height >> 24) & 0xff,
    (height >> 16) & 0xff,
    (height >> 8) & 0xff,
    height & 0xff,
    8,
    6,
    0,
    0,
    0,
  ]);
  writeChunk('IDAT', compressed);
  writeChunk('IEND', const <int>[]);
  return out.toBytes();
}

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      if ((crc & 1) != 0) {
        crc = (crc >>> 1) ^ 0xedb88320;
      } else {
        crc >>>= 1;
      }
    }
  }
  return crc ^ 0xffffffff;
}
