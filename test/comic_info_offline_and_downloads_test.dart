import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/basic/translation_visibility.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/drag_region_lock.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/gesture_speed.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_scroll_by_screen_percentage.dart';
import 'package:wnacg/configs/reader_side_inset.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_two_page_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wheel.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart' as app_themes;
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/download_info_screen.dart';
import 'package:wnacg/screens/downloads_screen.dart';

const String _testHost = 'https://mirror.example.test';

final List<int> _tinyPngBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

http.Response _utf8Json(Object payload, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    statusCode,
    headers: const <String, String>{'content-type': 'application/json'},
  );
}

class _RejectAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Network access is forbidden in widget tests.');
  }
}

const String _standaloneDetailHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：單行本</label>
      <label>頁數：2P</label>
      <div class="addtags">
        <a class="tagshow" href="/albums-index-tag-%E6%BC%A2%E5%8C%96.html">漢化</a>
      </div>
      <p>簡介：单本测试简介</p>
    </div>
    <div class="asTBcell uwuinfo">
      <a href="/albums-user-uid-998.html"><p>单本上传者</p></a>
    </div>
  </div>
</body>
</html>
''';

const String _standaloneWithPreviewHtml = '''
<!doctype html>
<html>
<body>
  <div class="uwconn">
    <label>分類：單行本</label>
    <label>頁數：3P</label>
    <p>簡介：含预览图的单本</p>
  </div>
  <div class="uwuinfo"><p>单本上传者</p></div>
  <div class="uwthumb"><img src="////t1.wnimg2.cfd/data/t/0001/001.jpg" /></div>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="gallary_item">
        <div class="pic_box"><a href="/photos-view-id-50100.html"><img src="//t1.wnimg2.cfd/data/t/0001/001.jpg" /></a></div>
        <div class="info"><div class="title"><span class="name">封面1</span></div></div>
      </li>
      <li class="gallary_item">
        <div class="pic_box"><a href="/photos-view-id-50101.html"><img src="//t1.wnimg2.cfd/data/t/0001/002.jpg" /></a></div>
        <div class="info"><div class="title"><span class="name">0002</span></div></div>
      </li>
      <li class="gallary_item">
        <div class="pic_box"><a href="/photos-view-id-50102.html"><img src="//t1.wnimg2.cfd/data/t/0001/003.jpg" /></a></div>
        <div class="info"><div class="title"><span class="name">0003</span></div></div>
      </li>
    </ul>
  </div>
</body>
</html>
''';

const String _seriesFourChaptersHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <label>章節：4 話</label>
      <p>簡介：四话合集简介</p>
    </div>
    <div class="asTBcell uwuinfo">
      <a href="/albums-user-uid-999.html"><p>合集上传者</p></a>
    </div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="850000" data-page="1" data-total="4" data-per="1" data-pageurl="/photos-index-aid-850000-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">
    <a class="tagshow" data-chid="850001" href="/photos-slide-aid-850001-sid-850000.html" title="第1話">第1話</a>
  </div>
</body>
</html>
''';

String _galleryPagesHtml(int aid, List<String> urls) {
  final payload = jsonEncode(<String, Object>{
    'aid': aid,
    'page_url': urls,
  });
  return '<!doctype html><html><body><script>mReader.initData($payload);</script></body></html>';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  HttpOverrides? previousHttpOverrides;

  Future<void> initAllConfigs() async {
    await methods.saveProperty(k: 'host', v: _testHost);
    await methods.saveProperty(
      k: 'readerType',
      v: ReaderType.webtoon.toString(),
    );
    await host_config.initHost();
    await initDownloadThreadCount();
    await app_themes.initTheme();
    await initPagerControllerMode();
    await initPagerViewMode();
    await initPagerColumnCount();
    await initShowViewedMark();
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

  Future<Directory> setupStorage(WidgetTester tester) async {
    late Directory dir;
    await tester.runAsync(() async {
      dir = Directory.systemTemp.createTempSync('wnacg_info_offline_');
      tempDirs.add(dir);
      await initStorage(root: dir.path);
      await initAllConfigs();
    });
    return dir;
  }

  Future<void> seedDownloadRow({
    required Directory rootDir,
    required int comicId,
    required String title,
    required int status,
    bool withPages = false,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final relCover = 'cover.png';
    if (withPages) {
      final comicDir = Directory(
        p.join(rootDir.path, downloads.downloadsDirName, '$comicId'),
      );
      comicDir.createSync(recursive: true);
      File(p.join(comicDir.path, relCover)).writeAsBytesSync(_tinyPngBytes);
      File(p.join(comicDir.path, '0.png')).writeAsBytesSync(_tinyPngBytes);
      File(p.join(comicDir.path, '1.png')).writeAsBytesSync(_tinyPngBytes);
    }
    await db.insert('downloads', <String, Object?>{
      'id': comicId,
      'host': _testHost,
      'cover': '',
      'title': title,
      'status': status,
      'cover_download': withPages ? 1 : 0,
      'fetched_info': 1,
      'fetch_page': withPages ? 1 : 0,
      'page_count': withPages ? 2 : 0,
      'page_down': withPages ? 2 : 0,
      'deleting': 0,
      'cover_path': withPages ? relCover : '',
      'labels_json': '[]',
      'tags_json': '[]',
      'description': '',
      'created_at': now,
      'updated_at': now,
    });
    if (withPages) {
      for (var i = 0; i < 2; i++) {
        await db.insert('download_pages', <String, Object?>{
          'comic_id': comicId,
          'page_index': i,
          'url': 'https://img.example.test/$comicId/$i.png',
          'caption': 'P${i + 1}',
          'status': downloads.downloadStatusSuccess,
          'path': '$i.png',
          'width': 1,
          'height': 1,
        });
      }
    }
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final sw = Stopwatch()..start();
    while (!predicate()) {
      if (sw.elapsed > timeout) {
        throw TimeoutException('pumpUntil timed out');
      }
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> settleAsync(WidgetTester tester, {int rounds = 5}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> unmountAndFlush(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
    await settleAsync(tester, rounds: 4);
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  setUp(() {
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectAllHttpOverrides();
    resetComicTranslationStatusMemoryCache();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () => throw const SocketException('Offline image'),
    );
    resetContentConvertForTest();
  });

  tearDown(() async {
    await downloads.stopDownloads();
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    resetComicTranslationStatusMemoryCache();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    for (final dir in tempDirs) {
      if (dir.existsSync()) {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  testWidgets(
    'completed standalone comic opens locally without comicPages network call and DOWNLOAD_DONE_BUTTON opens DownloadInfoScreen',
    (WidgetTester tester) async {
      final rootDir = await setupStorage(tester);
      const comicId = 860001;
      await tester.runAsync(
        () => seedDownloadRow(
          rootDir: rootDir,
          comicId: comicId,
          title: '本地已下载单本',
          status: downloads.downloadStatusSuccess,
          withPages: true,
        ),
      );

      var comicPagesCalls = 0;
      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.path.contains('photos-item-aid-')) {
            comicPagesCalls++;
            throw StateError('comicPages should not be called for offline comic');
          }
          return _utf8Html(_standaloneDetailHtml);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const ComicInfoScreen(
            ComicSimple(
              id: comicId,
              cover: '',
              title: '本地已下载单本',
              favouriteId: 0,
            ),
          ),
        ),
      );

      await pumpUntil(
        tester,
        () => find.byKey(const Key('DOWNLOAD_DONE_BUTTON')).evaluate().isNotEmpty,
      );
      expect(find.byKey(const Key('DOWNLOAD_BUTTON')), findsNothing);

      // Tap read button -> opens ComicReaderScreen using offlineDownloadPages without calling comicPages.
      await tester.tap(find.text('开始阅读'));
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
      );
      await settleAsync(tester);
      expect(comicPagesCalls, 0);
      expect(tester.takeException(), isNull);

      // Navigate back to ComicInfoScreen.
      final NavigatorState nav = tester.state(find.byType(Navigator));
      nav.pop();
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isEmpty,
      );
      await settleAsync(tester);

      // Tapping DOWNLOAD_DONE_BUTTON opens DownloadInfoScreen for completed standalone comic.
      await tester.tap(find.byKey(const Key('DOWNLOAD_DONE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byType(DownloadInfoScreen).evaluate().isNotEmpty,
      );
      expect(find.byType(DownloadInfoScreen), findsOneWidget);
      expect(find.byType(DownloadsScreen), findsNothing);

      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'completed standalone comic falls back to online comicPages when local download pages are invalid',
    (WidgetTester tester) async {
      final rootDir = await setupStorage(tester);
      const comicId = 860002;
      // Seed status=success without download_pages so offlineDownloadPages throws OfflineDownloadImageException.
      await tester.runAsync(
        () => seedDownloadRow(
          rootDir: rootDir,
          comicId: comicId,
          title: '损坏的离线单本',
          status: downloads.downloadStatusSuccess,
          withPages: false,
        ),
      );

      var comicPagesCalls = 0;
      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.path.contains('photos-item-aid-$comicId')) {
            comicPagesCalls++;
            return _utf8Html(
              _galleryPagesHtml(comicId, const <String>[
                'https://img.example.test/online/1.jpg',
                'https://img.example.test/online/2.jpg',
              ]),
            );
          }
          return _utf8Html(_standaloneDetailHtml);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const ComicInfoScreen(
            ComicSimple(
              id: comicId,
              cover: '',
              title: '损坏的离线单本',
              favouriteId: 0,
            ),
          ),
        ),
      );

      await pumpUntil(
        tester,
        () => find.byKey(const Key('DOWNLOAD_DONE_BUTTON')).evaluate().isNotEmpty,
      );

      await tester.tap(find.text('开始阅读'));
      await pumpUntil(
        tester,
        () =>
            find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
            comicPagesCalls > 0,
      );
      expect(comicPagesCalls, 1);
      expect(find.text('本地下载不可用，已切换在线加载'), findsOneWidget);

      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'DOWNLOAD_DONE_BUTTON navigates to DownloadsScreen for queued standalone comic and completed series',
    (WidgetTester tester) async {
      final rootDir = await setupStorage(tester);
      const queuedComicId = 860003;
      await tester.runAsync(
        () => seedDownloadRow(
          rootDir: rootDir,
          comicId: queuedComicId,
          title: '排队中的单本',
          status: downloads.downloadStatusPending,
          withPages: false,
        ),
      );

      site.setSiteHttpClient(
        MockClient((request) async => _utf8Html(_standaloneDetailHtml)),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const ComicInfoScreen(
            ComicSimple(
              id: queuedComicId,
              cover: '',
              title: '排队中的单本',
              favouriteId: 0,
            ),
          ),
        ),
      );

      await pumpUntil(
        tester,
        () => find.byKey(const Key('DOWNLOAD_DONE_BUTTON')).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(const Key('DOWNLOAD_DONE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byType(DownloadsScreen).evaluate().isNotEmpty,
      );
      expect(find.byType(DownloadsScreen), findsOneWidget);
      expect(find.byType(DownloadInfoScreen), findsNothing);
      await unmountAndFlush(tester);

      // Now test completed series -> also opens DownloadsScreen.
      for (var id = 850001; id <= 850004; id++) {
        await tester.runAsync(
          () => seedDownloadRow(
            rootDir: rootDir,
            comicId: id,
            title: '第${id - 850000}話',
            status: downloads.downloadStatusSuccess,
            withPages: true,
          ),
        );
      }
      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.queryParameters['act'] == 'chapters') {
            return _utf8Json(<String, Object?>{
              'code': 0,
              'total': 4,
              'list': <Map<String, Object?>>[
                for (var i = 1; i <= 4; i++)
                  <String, Object?>{
                    'id': 850000 + i,
                    'idx': i,
                    'name': '第$i話',
                  },
              ],
            });
          }
          return _utf8Html(_seriesFourChaptersHtml);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const ComicInfoScreen(
            ComicSimple(
              id: 850000,
              cover: '',
              title: '全话已下载合集',
              favouriteId: 0,
            ),
          ),
        ),
      );

      await pumpUntil(
        tester,
        () => find.byKey(const Key('DOWNLOAD_DONE_BUTTON')).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(const Key('DOWNLOAD_DONE_BUTTON')));
      await pumpUntil(
        tester,
        () => find.byType(DownloadsScreen).evaluate().isNotEmpty,
      );
      expect(find.byType(DownloadsScreen), findsOneWidget);
      expect(find.byType(DownloadInfoScreen), findsNothing);

      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'DOWNLOAD_BUTTON guards duplicate dialogs, shows busy spinner while enqueueing, and surfaces errors via snackbar',
    (WidgetTester tester) async {
      await setupStorage(tester);
      const comicId = 860004;
      site.setSiteHttpClient(
        MockClient((request) async => _utf8Html(_standaloneDetailHtml)),
      );

      final pushCompleter = Completer<void>();
      var pushCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: ComicInfoScreen(
            const ComicSimple(
              id: comicId,
              cover: '',
              title: '下载防抖与报错测试',
              favouriteId: 0,
            ),
            pushToDownloadsForTest: (targets) {
              pushCalls++;
              return pushCompleter.future;
            },
          ),
        ),
      );

      await pumpUntil(
        tester,
        () => find.byKey(const Key('DOWNLOAD_BUTTON')).evaluate().isNotEmpty,
      );

      // Rapid double tap should open at most one AlertDialog.
      await tester.tap(find.byKey(const Key('DOWNLOAD_BUTTON')));
      await tester.tap(
        find.byKey(const Key('DOWNLOAD_BUTTON')),
        warnIfMissed: false,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(AlertDialog), findsOneWidget);

      // Confirm download -> AppBar shows busy spinner and disables button.
      await tester.tap(find.text('确定'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(pushCalls, 1);
      expect(find.byKey(comicInfoDownloadBusyKey), findsOneWidget);
      final busyButton = tester.widget<IconButton>(
        find.byKey(const Key('DOWNLOAD_BUTTON')),
      );
      expect(busyButton.onPressed, isNull);

      // Fail enqueue -> snackbar shown via _showDetailFeedback and button recovers.
      pushCompleter.completeError(StateError('Simulated disk write failure'));
      await settleAsync(tester);
      expect(find.byKey(comicInfoDownloadBusyKey), findsNothing);
      expect(find.text('加入下载队列失败，请稍后重试'), findsOneWidget);
      final recoveredButton = tester.widget<IconButton>(
        find.byKey(const Key('DOWNLOAD_BUTTON')),
      );
      expect(recoveredButton.onPressed, isNotNull);

      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'series chapter tiles show compact download badges, read downloaded chapters offline, and enqueue/retry single chapters',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final rootDir = await setupStorage(tester);
      await tester.runAsync(() async {
        await seedDownloadRow(
          rootDir: rootDir,
          comicId: 850001,
          title: '第1話 超长章节标题用于检查窄屏布局不会溢出',
          status: downloads.downloadStatusSuccess,
          withPages: true,
        );
        await seedDownloadRow(
          rootDir: rootDir,
          comicId: 850002,
          title: '第2話',
          status: downloads.downloadStatusPending,
        );
        await seedDownloadRow(
          rootDir: rootDir,
          comicId: 850003,
          title: '第3話',
          status: downloads.downloadStatusFailed,
        );
      });

      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.path == '/photos-index-aid-850001.html') {
            return _utf8Html(_standaloneDetailHtml);
          }
          if (request.url.queryParameters['act'] == 'chapters') {
            return _utf8Json(<String, Object?>{
              'code': 0,
              'total': 4,
              'list': const <Map<String, Object?>>[
                <String, Object?>{
                  'id': 850001,
                  'idx': 1,
                  'name': '第1話 超长章节标题用于检查窄屏布局不会溢出',
                },
                <String, Object?>{'id': 850002, 'idx': 2, 'name': '第2話'},
                <String, Object?>{'id': 850003, 'idx': 3, 'name': '第3話'},
                <String, Object?>{'id': 850004, 'idx': 4, 'name': '第4話'},
              ],
            });
          }
          return _utf8Html(_seriesFourChaptersHtml);
        }),
      );

      final enqueuedBatches = <List<int>>[];
      Completer<void>? pendingSingleEnqueue;
      var failNextEnqueue = false;

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: ComicInfoScreen(
            const ComicSimple(
              id: 850000,
              cover: '',
              title: '多状态合集测试',
              favouriteId: 0,
            ),
            pushToDownloadsForTest: (targets) async {
              enqueuedBatches.add(targets.map((e) => e.id).toList());
              if (pendingSingleEnqueue != null) {
                final c = pendingSingleEnqueue!;
                pendingSingleEnqueue = null;
                return c.future;
              }
              if (failNextEnqueue) {
                failNextEnqueue = false;
                throw StateError('single chapter enqueue failed');
              }
            },
          ),
        ),
      );

      await pumpUntil(
        tester,
        () =>
            find.byKey(const Key('DOWNLOAD_BUTTON')).evaluate().isNotEmpty &&
            find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
      );

      // Inline chapter section is removed from detail body.
      expect(find.text('章节 (4)'), findsNothing);
      await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(comicInfoChapterSheetKey), findsOneWidget);
      await settleAsync(tester);

      final sheetScroll = find
          .descendant(
            of: find.byKey(comicInfoChapterSheetKey),
            matching: find.byType(Scrollable),
          )
          .first;

      await tester.scrollUntilVisible(
        find.text('第4話'),
        150,
        scrollable: sheetScroll,
      );
      await settleAsync(tester);

      // Verify compact per-chapter download badges and actions.
      expect(find.byKey(const ValueKey('CHAPTER_DOWNLOAD_BADGE_850001')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('CHAPTER_DOWNLOAD_BADGE_850001')),
          matching: find.text('已下载'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('CHAPTER_DOWNLOAD_ACTION_850001')), findsNothing);

      expect(find.byKey(const ValueKey('CHAPTER_DOWNLOAD_BADGE_850002')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('CHAPTER_DOWNLOAD_BADGE_850002')),
          matching: find.text('排队中'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('CHAPTER_DOWNLOAD_ACTION_850002')), findsNothing);

      expect(find.byKey(const ValueKey('CHAPTER_DOWNLOAD_BADGE_850003')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('CHAPTER_DOWNLOAD_BADGE_850003')),
          matching: find.text('失败'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('CHAPTER_DOWNLOAD_ACTION_850003')), findsOneWidget);

      expect(find.byKey(const ValueKey('CHAPTER_DOWNLOAD_BADGE_850004')), findsNothing);
      expect(find.byKey(const ValueKey('CHAPTER_DOWNLOAD_ACTION_850004')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Enqueue chapter 4 individually with in-flight spinner & duplicate tap guard.
      final ch4Completer = Completer<void>();
      pendingSingleEnqueue = ch4Completer;
      final ch4Action = find.byKey(const ValueKey('CHAPTER_DOWNLOAD_ACTION_850004'));
      await tester.tap(ch4Action);
      await tester.pump();
      expect(enqueuedBatches, <List<int>>[<int>[850004]]);
      expect(
        find.descendant(
          of: ch4Action,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      // Second tap while busy is ignored.
      await tester.tap(ch4Action, warnIfMissed: false);
      await tester.pump();
      expect(enqueuedBatches.length, 1);

      ch4Completer.complete();
      await settleAsync(tester);
      expect(
        find.descendant(
          of: ch4Action,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNothing,
      );
      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'series downloaded chapter opens offline and failed chapter retry surfaces errors cleanly',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final rootDir = await setupStorage(tester);
      await tester.runAsync(() async {
        await seedDownloadRow(
          rootDir: rootDir,
          comicId: 850001,
          title: '第1話',
          status: downloads.downloadStatusSuccess,
          withPages: true,
        );
        await seedDownloadRow(
          rootDir: rootDir,
          comicId: 850003,
          title: '第3話',
          status: downloads.downloadStatusFailed,
        );
      });

      var comicPagesCalls = 0;
      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.path.contains('photos-item-aid-')) {
            comicPagesCalls++;
            throw StateError('comicPages should not be called for downloaded chapter');
          }
          if (request.url.path == '/photos-index-aid-850001.html') {
            return _utf8Html(_standaloneDetailHtml);
          }
          if (request.url.queryParameters['act'] == 'chapters') {
            return _utf8Json(<String, Object?>{
              'code': 0,
              'total': 4,
              'list': const <Map<String, Object?>>[
                <String, Object?>{'id': 850001, 'idx': 1, 'name': '第1話'},
                <String, Object?>{'id': 850002, 'idx': 2, 'name': '第2話'},
                <String, Object?>{'id': 850003, 'idx': 3, 'name': '第3話'},
                <String, Object?>{'id': 850004, 'idx': 4, 'name': '第4話'},
              ],
            });
          }
          return _utf8Html(_seriesFourChaptersHtml);
        }),
      );

      final retriedIds = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: ComicInfoScreen(
            const ComicSimple(
              id: 850000,
              cover: '',
              title: '单话离线与重试测试',
              favouriteId: 0,
            ),
            pushToDownloadsForTest: (targets) async {
              retriedIds.addAll(targets.map((e) => e.id));
              throw StateError('retry failed');
            },
          ),
        ),
      );

      await pumpUntil(
        tester,
        () =>
            find.byKey(const Key('DOWNLOAD_BUTTON')).evaluate().isNotEmpty &&
            find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
      );

      // Inline chapter section is removed from detail body.
      expect(find.text('章节 (4)'), findsNothing);
      await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(comicInfoChapterSheetKey), findsOneWidget);
      await settleAsync(tester);

      final sheetScroll = find
          .descendant(
            of: find.byKey(comicInfoChapterSheetKey),
            matching: find.byType(Scrollable),
          )
          .first;

      await tester.scrollUntilVisible(
        find.text('第3話'),
        150,
        scrollable: sheetScroll,
      );
      await settleAsync(tester);

      // Retry failed chapter 3 -> error surfaced via _showDetailFeedback snackbar.
      await tester.tap(find.byKey(const ValueKey('CHAPTER_DOWNLOAD_ACTION_850003')));
      await settleAsync(tester);
      expect(retriedIds, <int>[850003]);
      expect(find.text('重试下载失败，请稍后重试'), findsOneWidget);

      // Tap downloaded chapter 1 -> opens ComicReaderScreen offline with 0 comicPages calls.
      await tester.tap(find.text('第1話'));
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
      );
      await settleAsync(tester);
      expect(comicPagesCalls, 0);

      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'tapping standalone preview thumbnail shows loading overlay until reader opens or failure toast appears',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await setupStorage(tester);
      const comicId = 860005;

      Completer<http.Response>? pagesCompleter;
      var pagesRequests = 0;

      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.path.contains('photos-item-aid-$comicId')) {
            pagesRequests++;
            return pagesCompleter!.future;
          }
          return _utf8Html(_standaloneWithPreviewHtml);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const ComicInfoScreen(
            ComicSimple(
              id: comicId,
              cover: '',
              title: '预览图加载指示测试',
              favouriteId: 0,
            ),
          ),
        ),
      );

      final tileFinder = find.byKey(const ValueKey('DETAIL_PREVIEW_TILE_50101'));
      final overlayFinder =
          find.byKey(const ValueKey('DETAIL_PREVIEW_OPENING_50101'));

      await pumpUntil(
        tester,
        () => find.byKey(const Key('DOWNLOAD_BUTTON')).evaluate().isNotEmpty,
      );
      final detailScroll = find
          .descendant(
            of: find.descendant(
              of: find.byType(ComicInfoScreen),
              matching: find.byType(CustomScrollView),
            ),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        tileFinder,
        120,
        scrollable: detailScroll,
      );
      await tester.ensureVisible(tileFinder);
      await tester.pump();
      expect(overlayFinder, findsNothing);

      // First tap: fail _loadPreviewPages -> spinner appears while pending, clears on error.
      pagesCompleter = Completer<http.Response>();
      await tester.tapAt(tester.getTopLeft(tileFinder) + const Offset(14, 14));
      await tester.pump();
      expect(pagesRequests, 1);
      expect(overlayFinder, findsOneWidget);

      // Second tap while opening is ignored.
      await tester.tapAt(tester.getTopLeft(tileFinder) + const Offset(14, 14));
      await tester.pump();
      expect(pagesRequests, 1);

      pagesCompleter.completeError(const SocketException('preview load error'));
      await settleAsync(tester);
      expect(overlayFinder, findsNothing);
      expect(find.text('暂无法打开预览对应的页面'), findsOneWidget);

      // Second attempt succeeds -> spinner shows while pending, clears once reader opens.
      pagesCompleter = Completer<http.Response>();
      await tester.tapAt(tester.getTopLeft(tileFinder) + const Offset(14, 14));
      await tester.pump();
      expect(pagesRequests, 2);
      expect(overlayFinder, findsOneWidget);

      pagesCompleter.complete(
        _utf8Html(
          _galleryPagesHtml(comicId, const <String>[
            'https://t1.wnimg2.cfd/data/0001/001.jpg',
            'https://t1.wnimg2.cfd/data/0001/002.jpg',
            'https://t1.wnimg2.cfd/data/0001/003.jpg',
          ]),
        ),
      );
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
      );
      await settleAsync(tester);

      // Pop back and confirm overlay is cleared.
      final NavigatorState nav = tester.state(find.byType(Navigator));
      nav.pop();
      await pumpUntil(
        tester,
        () => find.byType(ComicReaderScreen).evaluate().isEmpty,
      );
      await settleAsync(tester);
      expect(overlayFinder, findsNothing);

      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'DOWNLOAD_BUTTON cancels with stale-scope feedback when host switches during confirm dialog and clears busy state',
    (WidgetTester tester) async {
      await setupStorage(tester);
      const comicId = 860006;
      site.setSiteHttpClient(
        MockClient((request) async => _utf8Html(_standaloneDetailHtml)),
      );

      var pushCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: ComicInfoScreen(
            const ComicSimple(
              id: comicId,
              cover: '',
              title: '下载分流切换取消测试',
              favouriteId: 0,
            ),
            pushToDownloadsForTest: (targets) async {
              pushCalls++;
            },
          ),
        ),
      );

      await pumpUntil(
        tester,
        () => find.byKey(const Key('DOWNLOAD_BUTTON')).evaluate().isNotEmpty,
      );

      await tester.tap(find.byKey(const Key('DOWNLOAD_BUTTON')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(AlertDialog), findsOneWidget);

      await tester.runAsync(
        () => host_config.applyHostSelection(
          'https://mirror2.example.test',
          isCustom: true,
        ),
      );
      await tester.pump();

      await tester.tap(find.text('确定'));
      await settleAsync(tester);

      expect(pushCalls, 0);
      expect(find.text('分流已切换，已取消本次下载'), findsOneWidget);
      expect(find.byKey(comicInfoDownloadBusyKey), findsNothing);
      final button = tester.widget<IconButton>(
        find.byKey(const Key('DOWNLOAD_BUTTON')),
      );
      expect(button.onPressed, isNotNull);

      await unmountAndFlush(tester);
    },
  );
}
