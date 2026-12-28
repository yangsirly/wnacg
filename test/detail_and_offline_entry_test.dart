import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_styled_toast/flutter_styled_toast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' show Database;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/offline.dart' show OfflineDownloadImageException;
import 'package:wnacg/backend/saf_export.dart'
    show clearSavedExportDestination;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/basic/translation_visibility.dart';
import 'package:wnacg/configs/content_convert.dart';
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
import 'package:wnacg/configs/two_page_direction.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/configs/webtoon_scroll_mode.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/download_info_screen.dart';
import 'package:wnacg/screens/exporting_screen.dart';

const String _testHost = 'https://mirror.example.test';

final List<int> _tinyPngBytes = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
];

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html'},
  );
}

http.Response _utf8Json(Object payload, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    statusCode,
    headers: const <String, String>{'content-type': 'application/json'},
  );
}

class _OfflineGuardHttpOverrides extends HttpOverrides {
  int blockedRequests = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    blockedRequests++;
    throw const SocketException('Network access is forbidden in Q7 tests.');
  }
}

class _FakeFilePicker extends FilePicker {
  _FakeFilePicker(this._onGetDirectoryPath);

  final Future<String?> Function() _onGetDirectoryPath;

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    bool lockParentWindow = false,
    String? initialDirectory,
  }) {
    return _onGetDirectoryPath();
  }
}

class _PushSignalObserver extends NavigatorObserver {
  _PushSignalObserver(this.onPushed);

  final void Function(Route<dynamic> route, Route<dynamic>? previousRoute)
  onPushed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    onPushed(route, previousRoute);
  }
}

const String _seriesFourChaptersHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <label>章節：4 話</label>
      <div class="addtags">
        <a class="tagshow" href="/albums-index-tag-%E6%BC%A2%E5%8C%96.html">漢化</a>
      </div>
      <p>簡介：合集测试简介</p>
    </div>
    <div class="asTBcell uwuinfo">
      <a href="/albums-user-uid-999.html"><p>测试上传者</p></a>
    </div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="740000" data-page="1" data-total="4" data-per="1" data-pageurl="/photos-index-aid-740000-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">
    <a class="tagshow" data-chid="740001" href="/photos-slide-aid-740001-sid-740000.html" title="第1話">第1話</a>
  </div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator"><span class="thispage">1</span></div>
  </div>
</body>
</html>
''';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final offlineGuard = _OfflineGuardHttpOverrides();
  HttpOverrides? previousHttpOverrides;
  FilePicker? originalPicker;

  Directory createTempDirSync(String prefix) {
    final dir = Directory.systemTemp.createTempSync('wnacg_q7_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initAllConfigs() async {
    await methods.saveProperty(k: 'host', v: _testHost);
    await methods.saveProperty(
      k: 'readerType',
      v: ReaderType.webtoon.toString(),
    );
    await host_config.initHost();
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

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    int maxTicks = 120,
    String? reason,
  }) async {
    for (var i = 0; i < maxTicks; i++) {
      if (predicate()) {
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (!predicate()) {
      fail(reason ?? 'pumpUntil timed out after $maxTicks ticks');
    }
  }

  Future<void> waitForDownloadsIdleInZone(
    WidgetTester tester, {
    String? reason,
  }) async {
    // Downloads triggered from UI callbacks run in FakeAsync's zone, so
    // awaiting downloads.waitForDownloadsIdle() directly inside tester.runAsync
    // deadlocks because FakeAsync microtasks stay paused while runAsync waits.
    await pumpUntil(
      tester,
      () => !downloads.downloadBusy.value,
      reason: reason ?? 'Downloads did not become idle',
    );
  }

  Future<void> drainDbBarrier(
    WidgetTester tester, {
    int maxTicks = 120,
    bool pumpFrame = true,
    String? reason,
  }) async {
    Database? activeDb;
    try {
      activeDb = db;
    } on StateError {
      activeDb = null;
    }
    if (activeDb == null || !activeDb.isOpen) {
      return;
    }
    var done = false;
    Object? barrierError;
    StackTrace? barrierStack;
    unawaited(
      activeDb
          .rawQuery('SELECT 1')
          .then(
            (_) {
              done = true;
            },
            onError: (Object error, StackTrace stackTrace) {
              barrierError = error;
              barrierStack = stackTrace;
              done = true;
            },
          ),
    );
    for (var i = 0; i < maxTicks && !done; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      if (pumpFrame) {
        await tester.pump();
      } else {
        await tester.idle();
      }
    }
    if (pumpFrame) {
      await tester.pump();
    } else {
      await tester.idle();
    }
    if (barrierError != null) {
      Error.throwWithStackTrace(
        barrierError!,
        barrierStack ?? StackTrace.current,
      );
    }
    if (!done) {
      fail(reason ?? 'drainDbBarrier timed out after $maxTicks ticks');
    }
  }

  Future<void> stopDownloadsInZone(WidgetTester tester) async {
    var stopped = false;
    Object? stopError;
    StackTrace? stopStack;
    unawaited(
      downloads.stopDownloads().then(
        (_) {
          stopped = true;
        },
        onError: (Object error, StackTrace stackTrace) {
          stopError = error;
          stopStack = stackTrace;
          stopped = true;
        },
      ),
    );
    for (var i = 0; i < 120 && !stopped; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (stopError != null) {
      Error.throwWithStackTrace(stopError!, stopStack ?? StackTrace.current);
    }
    expect(
      stopped,
      isTrue,
      reason: 'downloads.stopDownloads() did not finish inside test zone',
    );

    // Work around _DownloadManager._dbWriteLock retaining the last caller's
    // Zone: rebind the singleton lock chain back to Zone.root while FakeAsync
    // is still alive so tearDown's stopDownloads() and subsequent tests never
    // schedule completion propagation on a dead FakeAsync zone.
    Database? activeDb;
    try {
      activeDb = db;
    } on StateError {
      activeDb = null;
    }
    if (activeDb != null && activeDb.isOpen) {
      var rebound = false;
      Object? rebindError;
      StackTrace? rebindStack;
      unawaited(
        Zone.root
            .run(() => downloads.deleteDownloadById(id: -1))
            .then(
              (_) {
                rebound = true;
              },
              onError: (Object error, StackTrace stackTrace) {
                rebindError = error;
                rebindStack = stackTrace;
                rebound = true;
              },
            ),
      );
      for (var i = 0; i < 120 && !rebound; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      if (rebindError != null) {
        Error.throwWithStackTrace(
          rebindError!,
          rebindStack ?? StackTrace.current,
        );
      }
      expect(
        rebound,
        isTrue,
        reason: 'Failed to rebind download DB write lock to root zone',
      );
    }
  }

  Future<void> unmountAndDrain(WidgetTester tester) async {
    ToastManager().dismissAll();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
    await stopDownloadsInZone(tester);
    await drainDbBarrier(tester, reason: 'DB barrier 1 after unmount');
    await drainDbBarrier(tester, reason: 'DB barrier 2 after unmount');
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  Future<void> seedDownloadRow({
    required int id,
    required String title,
    required int status,
    int deleting = 0,
    int pageCount = 1,
    int pageDown = 1,
    int fetchedInfo = 1,
    int fetchPage = 1,
    bool writeFiles = false,
    String pageCaptionPrefix = 'Page',
    int? pageStatusOverride,
  }) async {
    var coverPath = '';
    if (writeFiles) {
      final coverFile = File(p.join(dataDir.path, 'downloads', '$id', 'c.png'));
      await coverFile.parent.create(recursive: true);
      await coverFile.writeAsBytes(_tinyPngBytes, flush: true);
      coverPath = coverFile.path;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.insert('downloads', <String, Object?>{
      'id': id,
      'host': _testHost,
      'cover': '',
      'title': title,
      'status': status,
      'cover_download': writeFiles ? 1 : 0,
      'fetched_info': fetchedInfo,
      'fetch_page': fetchPage,
      'page_count': pageCount,
      'page_down': pageDown,
      'deleting': deleting,
      'cover_path': coverPath,
      'labels_json': '[]',
      'tags_json': '[]',
      'description': '',
      'created_at': now,
      'updated_at': now,
    });
    if (fetchPage == 1 && pageCount > 0) {
      for (var i = 0; i < pageCount; i++) {
        var pagePath = '';
        if (writeFiles) {
          final f = File(p.join(dataDir.path, 'downloads', '$id', 'p$i.png'));
          await f.parent.create(recursive: true);
          await f.writeAsBytes(_tinyPngBytes, flush: true);
          pagePath = f.path;
        }
        await db.insert('download_pages', <String, Object?>{
          'comic_id': id,
          'page_index': i,
          'width': writeFiles ? 1 : 0,
          'height': writeFiles ? 1 : 0,
          'format': 'png',
          'path': pagePath,
          'url': 'https://offline.invalid/$id/$i.png',
          'caption': '$pageCaptionPrefix $i',
          'status': pageStatusOverride ?? status,
        });
      }
    }
  }

  setUp(() {
    offlineGuard.blockedRequests = 0;
    resetComicTranslationStatusMemoryCache();
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = offlineGuard;
    // On a plain test host the file_picker plugin is never registered, so
    // reading FilePicker.platform throws LateInitializationError.
    originalPicker = null;
    try {
      originalPicker = FilePicker.platform;
    } on Error {
      originalPicker = null;
    }
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    await downloads.stopDownloads();
    downloads.resetDownloadManagerConfig();
    // Never leak a per-test fake picker into later tests.
    FilePicker.platform = originalPicker ?? _FakeFilePicker(() async => null);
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
    'L04 series: separates completed, pending, and failed chapters and retries only missing/failed targets',
    (WidgetTester tester) async {
      final root = createTempDirSync('l04_series_');
      final cachedUrls = <String>[];

      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initAllConfigs();

        await seedDownloadRow(
          id: 740001,
          title: '第1話',
          status: downloads.downloadStatusSuccess,
        );
        await seedDownloadRow(
          id: 740002,
          title: '第2話',
          status: downloads.downloadStatusPending,
          pageDown: 0,
        );
        await seedDownloadRow(
          id: 740003,
          title: '第3話',
          status: downloads.downloadStatusFailed,
          pageDown: 0,
          pageStatusOverride: downloads.downloadStatusFailed,
        );

        downloads.configureDownloadManager(
          maxRetryAttempts: 1,
          retryBaseDelay: Duration.zero,
          dataSource: downloads.DownloadDataSource(
            fetchComicInfo: ({required String host, required int id}) async {
              return const ComicInfoResult(
                comicInfo: ComicInfo(
                  labels: <String>[],
                  tags: <String>[],
                  description: '',
                ),
                uploader: Uploader(name: ''),
              );
            },
            fetchComicPages: ({required String host, required int id}) async {
              return ComicPagesResult(
                pages: <ComicPage>[
                  ComicPage(
                    caption: '0',
                    url: 'https://offline.invalid/$id/0.png',
                  ),
                ],
              );
            },
            cacheImage: ({required String host, required String url}) async {
              cachedUrls.add(url);
              final file = File(
                p.join(root.path, 'cache_${cachedUrls.length}.png'),
              );
              await file.writeAsBytes(_tinyPngBytes, flush: true);
              return CacheImageResult(
                localPath: file.path,
                width: 1,
                height: 1,
              );
            },
          ),
        );
      });

      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.path == '/photos-index-aid-740000.html') {
            return _utf8Html(_seriesFourChaptersHtml);
          }
          if (request.url.path == '/' &&
              request.url.queryParameters['act'] == 'chapters' &&
              request.url.queryParameters['sid'] == '740000') {
            return _utf8Json(<String, dynamic>{
              'code': 0,
              'total': 4,
              'list': <Map<String, dynamic>>[
                {'id': 740001, 'idx': 1, 'name': '第1話'},
                {'id': 740002, 'idx': 2, 'name': '第2話'},
                {'id': 740003, 'idx': 3, 'name': '第3話'},
                {'id': 740004, 'idx': 4, 'name': '第4話'},
              ],
            });
          }
          return _utf8Html('not found', statusCode: 404);
        }),
      );

      const seriesComic = ComicSimple(
        id: 740000,
        cover: '',
        title: 'L04 测试合集',
        favouriteId: 0,
      );

      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: const ComicInfoScreen(seriesComic),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(const Key('DOWNLOAD_BUTTON')).evaluate().isNotEmpty,
        );
        expect(find.byKey(const Key('DOWNLOAD_DONE_BUTTON')), findsNothing);

        await tester.tap(find.byKey(const Key('DOWNLOAD_BUTTON')));
        await tester.pumpAndSettle();
        expect(
          find.text('共 4 话（已下载 1 话，排队中 1 话，失败 1 话），下载剩余 1 话并重试失败的 1 话吗？'),
          findsOneWidget,
        );

        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find
              .byKey(const Key('DOWNLOAD_DONE_BUTTON'))
              .evaluate()
              .isNotEmpty,
        );
        await waitForDownloadsIdleInZone(
          tester,
          reason: 'L04 series downloads did not become idle',
        );

        expect(
          cachedUrls,
          containsAll(<String>[
            'https://offline.invalid/740003/0.png',
            'https://offline.invalid/740004/0.png',
          ]),
        );
        expect(cachedUrls.any((u) => u.contains('/740001/')), isFalse);
        expect(cachedUrls.any((u) => u.contains('/740002/')), isFalse);

        // Unmount and drain before mutating SQLite from runAsync, then
        // re-mark chapter 740003 as failed (0 unstarted chapters left) and
        // verify retry-only confirmation copy.
        await unmountAndDrain(tester);
        await tester.runAsync(() async {
          await db.update(
            'downloads',
            <String, Object?>{'status': downloads.downloadStatusFailed},
            where: 'id = ?',
            whereArgs: <Object?>[740003],
          );
        });

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: const ComicInfoScreen(seriesComic),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(const Key('DOWNLOAD_BUTTON')).evaluate().isNotEmpty,
        );
        await tester.tap(find.byKey(const Key('DOWNLOAD_BUTTON')));
        await tester.pumpAndSettle();
        expect(
          find.text('共 4 话（已下载 2 话，排队中 1 话，失败 1 话），重试失败的 1 话吗？'),
          findsOneWidget,
        );
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        await unmountAndDrain(tester);
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        await unmountAndDrain(tester);
      }
    },
  );

  testWidgets(
    'L04 standalone: failed single comic is retryable instead of marked downloaded',
    (WidgetTester tester) async {
      final root = createTempDirSync('l04_standalone_');
      final cachedUrls = <String>[];

      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initAllConfigs();
        await seedDownloadRow(
          id: 740100,
          title: '失败单本',
          status: downloads.downloadStatusFailed,
          pageDown: 0,
          pageStatusOverride: downloads.downloadStatusFailed,
        );
        downloads.configureDownloadManager(
          maxRetryAttempts: 1,
          retryBaseDelay: Duration.zero,
          dataSource: downloads.DownloadDataSource(
            fetchComicInfo: ({required String host, required int id}) async {
              return const ComicInfoResult(
                comicInfo: ComicInfo(
                  labels: <String>[],
                  tags: <String>[],
                  description: '',
                ),
                uploader: Uploader(name: ''),
              );
            },
            fetchComicPages: ({required String host, required int id}) async {
              return ComicPagesResult(
                pages: <ComicPage>[
                  ComicPage(
                    caption: '0',
                    url: 'https://offline.invalid/$id/0.png',
                  ),
                ],
              );
            },
            cacheImage: ({required String host, required String url}) async {
              cachedUrls.add(url);
              final file = File(
                p.join(root.path, 'single_${cachedUrls.length}.png'),
              );
              await file.writeAsBytes(_tinyPngBytes, flush: true);
              return CacheImageResult(
                localPath: file.path,
                width: 1,
                height: 1,
              );
            },
          ),
        );
      });

      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.path == '/photos-index-aid-740100.html') {
            return _utf8Html(_standaloneDetailHtml);
          }
          return _utf8Html('not found', statusCode: 404);
        }),
      );

      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(id: 740100, cover: '', title: '失败单本', favouriteId: 0),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(const Key('DOWNLOAD_BUTTON')).evaluate().isNotEmpty,
        );
        expect(find.byKey(const Key('DOWNLOAD_DONE_BUTTON')), findsNothing);

        await tester.tap(find.byKey(const Key('DOWNLOAD_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.text('上次下载失败，重试下载这个漫画吗？'), findsOneWidget);

        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find
              .byKey(const Key('DOWNLOAD_DONE_BUTTON'))
              .evaluate()
              .isNotEmpty,
        );
        await waitForDownloadsIdleInZone(
          tester,
          reason: 'L04 standalone download did not become idle',
        );
        expect(cachedUrls, contains('https://offline.invalid/740100/0.png'));

        await unmountAndDrain(tester);
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        await unmountAndDrain(tester);
      }
    },
  );

  testWidgets(
    'D07: DownloadInfoScreen reuses prefetched pages on initial open and reloads SQLite on retry',
    (WidgetTester tester) async {
      const comicId = 740200;
      final root = createTempDirSync('d07_prefetch_');
      late ComicDownloadDto dto;

      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initAllConfigs();
        await seedDownloadRow(
          id: comicId,
          title: 'D07 离线漫画',
          status: downloads.downloadStatusSuccess,
          pageCount: 2,
          pageDown: 2,
          writeFiles: true,
          pageCaptionPrefix: 'Initial',
        );
        dto = (await methods.downloads()).downloads.single;
      });

      final pushedCompleter = Completer<void>();
      final pushObserver = _PushSignalObserver((route, previousRoute) {
        if (previousRoute != null &&
            route is MaterialPageRoute &&
            !pushedCompleter.isCompleted) {
          pushedCompleter.complete();
        }
      });

      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[
              routeObserver,
              pushObserver,
            ],
            home: DownloadInfoScreen(dto),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );
        await drainDbBarrier(tester);

        await tester.tap(find.byKey(const Key('READ_BUTTON')));
        // _openOfflineReader runs in FakeAsync's zone, so alternate real-async
        // yields with tester.idle() (flushes microtasks without pumping a frame)
        // until Navigator.push fires before ComicReaderScreen builds.
        for (var i = 0; i < 120 && !pushedCompleter.isCompleted; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.idle();
        }
        expect(
          pushedCompleter.isCompleted,
          isTrue,
          reason: 'DownloadInfoScreen did not push ComicReaderScreen',
        );
        expect(find.byType(ComicReaderScreen), findsNothing);
        await drainDbBarrier(tester, pumpFrame: false);
        await tester.runAsync(() async {
          // Mutate SQLite AFTER DownloadInfoScreen prefetched pages, BEFORE
          // ComicReaderScreen.initState() invokes loadResult().
          await db.update(
            'downloads',
            <String, Object?>{'status': downloads.downloadStatusPending},
            where: 'id = ?',
            whereArgs: <Object?>[comicId],
          );
          await db.update(
            'download_pages',
            <String, Object?>{'caption': 'Reloaded 0'},
            where: 'comic_id = ? AND page_index = ?',
            whereArgs: <Object?>[comicId, 0],
          );
        });

        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(Image).evaluate().isNotEmpty,
        );
        // Initial open succeeded from the one-shot prefetched result without
        // re-querying SQLite (which now has status = pending).
        expect(find.byType(ContentError), findsNothing);

        final reader = tester.widget<ComicReaderScreen>(
          find.byType(ComicReaderScreen),
        );
        await drainDbBarrier(tester);
        await drainDbBarrier(tester);

        // A subsequent loadResult() (retry) must query SQLite fresh and observe
        // the mutated incomplete status.
        await tester.runAsync(() async {
          await expectLater(
            reader.loadResult(),
            throwsA(isA<OfflineDownloadImageException>()),
          );
          await db.update(
            'downloads',
            <String, Object?>{'status': downloads.downloadStatusSuccess},
            where: 'id = ?',
            whereArgs: <Object?>[comicId],
          );
          final reloaded = await reader.loadResult();
          expect(reloaded.pages, hasLength(2));
          expect(reloaded.pages.first.caption, 'Reloaded 0');
        });

        await unmountAndDrain(tester);
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        await unmountAndDrain(tester);
      }
    },
  );

  testWidgets(
    'DownloadInfoScreen prevents duplicate offline reader pushes during rapid taps and re-enables after returning',
    (WidgetTester tester) async {
      const comicId = 740210;
      final root = createTempDirSync('d07_dedupe_');
      late ComicDownloadDto dto;

      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initAllConfigs();
        await seedDownloadRow(
          id: comicId,
          title: '防连点离线漫画',
          status: downloads.downloadStatusSuccess,
          pageCount: 3,
          pageDown: 3,
          writeFiles: true,
        );
        await methods.updateViewLog(comicId, 1);
        dto = (await methods.downloads()).downloads.single;
      });

      var readerPushes = 0;
      final pushObserver = _PushSignalObserver((route, previousRoute) {
        if (previousRoute != null && route is MaterialPageRoute) {
          readerPushes++;
        }
      });

      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[
              routeObserver,
              pushObserver,
            ],
            home: DownloadInfoScreen(dto),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find
                  .byKey(const Key('CONTINUE_READ_BUTTON'))
                  .evaluate()
                  .isNotEmpty &&
              find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );
        await drainDbBarrier(tester);

        final lockEntered = Zone.root.run(Completer<void>.new);
        final releaseLock = Zone.root.run(Completer<void>.new);
        Future<void>? lockFuture;
        try {
          await tester.runAsync(() async {
            lockFuture = db.transaction((_) async {
              lockEntered.complete();
              await releaseLock.future;
            });
            await lockEntered.future;
          });

          await tester.tap(find.byKey(const Key('CONTINUE_READ_BUTTON')));
          await tester.pump();
          await tester.tap(find.byKey(const Key('CONTINUE_READ_BUTTON')));
          await tester.pump();
          await tester.tap(find.byKey(const Key('READ_BUTTON')));
          await tester.pump();
          expect(readerPushes, 0);
        } finally {
          await tester.runAsync(() async {
            if (!releaseLock.isCompleted) {
              releaseLock.complete();
            }
            if (lockFuture != null) {
              await lockFuture!;
            }
          });
        }

        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(Image).evaluate().isNotEmpty,
        );
        await drainDbBarrier(tester);
        await drainDbBarrier(tester);
        expect(readerPushes, 1);
        expect(
          tester
              .widget<ComicReaderScreen>(find.byType(ComicReaderScreen))
              .initRank,
          1,
        );

        Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
        await tester.pump(const Duration(milliseconds: 400));
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isEmpty &&
              find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );
        await drainDbBarrier(tester);

        await tester.tap(find.byKey(const Key('READ_BUTTON')));
        await pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
        );
        expect(readerPushes, 2);
        expect(
          tester
              .widget<ComicReaderScreen>(find.byType(ComicReaderScreen))
              .initRank,
          0,
        );

        await unmountAndDrain(tester);
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        await unmountAndDrain(tester);
      }
    },
  );

  testWidgets(
    'DownloadInfoScreen drops offline reader push when route is covered or popped while loading',
    (WidgetTester tester) async {
      const comicId = 740211;
      final root = createTempDirSync('d07_route_guard_');
      late ComicDownloadDto dto;

      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initAllConfigs();
        await seedDownloadRow(
          id: comicId,
          title: '退场拦截离线漫画',
          status: downloads.downloadStatusSuccess,
          pageCount: 2,
          pageDown: 2,
          writeFiles: true,
        );
        dto = (await methods.downloads()).downloads.single;
      });

      final pushedRoutes = <Route<dynamic>>[];
      final pushObserver = _PushSignalObserver((route, previousRoute) {
        if (previousRoute != null) {
          pushedRoutes.add(route);
        }
      });

      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[
              routeObserver,
              pushObserver,
            ],
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: [
                    const Text('首页占位'),
                    ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => DownloadInfoScreen(dto),
                          ),
                        );
                      },
                      child: const Text('进入离线详情'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('进入离线详情'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await pumpUntil(
          tester,
          () => find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(milliseconds: 400));
        await drainDbBarrier(tester);
        expect(pushedRoutes, hasLength(1));

        // 1. Another route covers DownloadInfoScreen while loading: drop push.
        final coverLockEntered = Zone.root.run(Completer<void>.new);
        final coverReleaseLock = Zone.root.run(Completer<void>.new);
        Future<void>? coverLockFuture;
        try {
          await tester.runAsync(() async {
            coverLockFuture = db.transaction((_) async {
              coverLockEntered.complete();
              await coverReleaseLock.future;
            });
            await coverLockEntered.future;
          });

          await tester.tap(find.byKey(const Key('READ_BUTTON')));
          await tester.pump();

          final detailContext = tester.element(find.byType(DownloadInfoScreen));
          unawaited(
            Navigator.of(detailContext).push<void>(
              MaterialPageRoute(
                builder: (_) => const Scaffold(body: Text('上层临时页')),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 50));
        } finally {
          await tester.runAsync(() async {
            if (!coverReleaseLock.isCompleted) {
              coverReleaseLock.complete();
            }
            if (coverLockFuture != null) {
              await coverLockFuture!;
            }
          });
        }

        await drainDbBarrier(tester);
        await drainDbBarrier(tester);
        expect(pushedRoutes, hasLength(2));
        expect(find.byType(ComicReaderScreen), findsNothing);
        expect(find.text('上层临时页'), findsOneWidget);

        // Returning to DownloadInfoScreen re-enables opening the reader.
        Navigator.of(tester.element(find.text('上层临时页'))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await pumpUntil(
          tester,
          () =>
              find.text('上层临时页').evaluate().isEmpty &&
              find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );
        await drainDbBarrier(tester);

        await tester.tap(find.byKey(const Key('READ_BUTTON')));
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              find.byType(Image).evaluate().isNotEmpty,
        );
        expect(pushedRoutes, hasLength(3));

        Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isEmpty &&
              find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );
        await drainDbBarrier(tester);

        // 2. DownloadInfoScreen is popped mid-load (still mounted while popping).
        final popLockEntered = Zone.root.run(Completer<void>.new);
        final popReleaseLock = Zone.root.run(Completer<void>.new);
        Future<void>? popLockFuture;
        try {
          await tester.runAsync(() async {
            popLockFuture = db.transaction((_) async {
              popLockEntered.complete();
              await popReleaseLock.future;
            });
            await popLockEntered.future;
          });

          await tester.tap(find.byKey(const Key('READ_BUTTON')));
          await tester.pump();

          Navigator.of(tester.element(find.byType(DownloadInfoScreen))).pop();
          await tester.pump(const Duration(milliseconds: 50));
          expect(find.byType(DownloadInfoScreen), findsOneWidget);
        } finally {
          await tester.runAsync(() async {
            if (!popReleaseLock.isCompleted) {
              popReleaseLock.complete();
            }
            if (popLockFuture != null) {
              await popLockFuture!;
            }
          });
        }

        await drainDbBarrier(tester);
        await drainDbBarrier(tester);
        expect(find.byType(DownloadInfoScreen), findsOneWidget);
        expect(find.byType(ComicReaderScreen), findsNothing);
        expect(pushedRoutes, hasLength(3));

        await tester.pump(const Duration(milliseconds: 400));
        await pumpUntil(
          tester,
          () => find.byType(DownloadInfoScreen).evaluate().isEmpty,
        );
        expect(find.text('首页占位'), findsOneWidget);
        expect(find.byType(ComicReaderScreen), findsNothing);
        expect(pushedRoutes, hasLength(3));

        await unmountAndDrain(tester);
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        await unmountAndDrain(tester);
      }
    },
  );

  testWidgets(
    'DownloadInfoScreen maps offline read errors to actionable Chinese without raw exceptions',
    (WidgetTester tester) async {
      final root = createTempDirSync('offline_err_map_');
      late ComicDownloadDto incompleteDto;
      late ComicDownloadDto deletingDto;

      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initAllConfigs();
        await seedDownloadRow(
          id: 740301,
          title: '未完成离线漫画',
          status: downloads.downloadStatusSuccess,
          pageCount: 2,
          pageDown: 2,
          writeFiles: true,
        );
        await seedDownloadRow(
          id: 740302,
          title: '删除中离线漫画',
          status: downloads.downloadStatusSuccess,
          deleting: 0,
          pageCount: 1,
          pageDown: 1,
          writeFiles: true,
        );
        final all = (await methods.downloads()).downloads;
        incompleteDto = all.firstWhere((d) => d.id == 740301);
        deletingDto = all.firstWhere((d) => d.id == 740302);
      });

      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: DownloadInfoScreen(incompleteDto),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );
        await tester.runAsync(() async {
          await db.update(
            'downloads',
            <String, Object?>{
              'status': downloads.downloadStatusPending,
              'page_down': 1,
            },
            where: 'id = ?',
            whereArgs: <Object?>[740301],
          );
        });
        await tester.tap(find.byKey(const Key('READ_BUTTON')));
        await pumpUntil(
          tester,
          () => find.text('无法离线阅读：该漫画尚未下载完成，请等待或重新下载').evaluate().isNotEmpty,
        );
        expect(find.text('无法离线阅读：该漫画尚未下载完成，请等待或重新下载'), findsOneWidget);
        expect(
          find.textContaining('OfflineDownloadImageException'),
          findsNothing,
        );
        expect(find.textContaining('status='), findsNothing);
        expect(find.textContaining('740301'), findsNothing);

        await unmountAndDrain(tester);

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: DownloadInfoScreen(deletingDto),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        );
        await tester.runAsync(() async {
          await db.update(
            'downloads',
            <String, Object?>{'deleting': 1},
            where: 'id = ?',
            whereArgs: <Object?>[740302],
          );
        });
        await tester.tap(find.byKey(const Key('READ_BUTTON')));
        await pumpUntil(
          tester,
          () => find.text('无法离线阅读：该漫画正在删除中').evaluate().isNotEmpty,
        );
        expect(find.text('无法离线阅读：该漫画正在删除中'), findsOneWidget);
        expect(find.textContaining('is being deleted'), findsNothing);

        await unmountAndDrain(tester);
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        await unmountAndDrain(tester);
      }
    },
  );

  testWidgets(
    'ExportingScreen maps export errors without leaking raw exceptions or paths and handles picker errors',
    (WidgetTester tester) async {
      final root = createTempDirSync('export_err_storage_');
      final outDir = createTempDirSync('export_err_out_');

      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await seedDownloadRow(
          id: 740401,
          title: '未完成导出漫画',
          status: downloads.downloadStatusPending,
          pageCount: 2,
          pageDown: 1,
          writeFiles: true,
        );
        await seedDownloadRow(
          id: 740402,
          title: '已完成导出漫画',
          status: downloads.downloadStatusSuccess,
          pageCount: 1,
          pageDown: 1,
          writeFiles: true,
        );
      });

      try {
        // 1. Missing comic ID -> actionable Chinese message, no raw exception/ID/path.
        FilePicker.platform = _FakeFilePicker(() async => outDir.path);
        await tester.pumpWidget(
          const MaterialApp(
            home: ExportingScreen(<int>[
              999901,
            ], key: ValueKey('export_case_1')),
          ),
        );
        await tester.tap(find.text('CBZ 漫画包'));
        await pumpUntil(tester, () => find.text('导出失败').evaluate().isNotEmpty);
        expect(
          find.text('所选漫画已删除或不在下载列表中，请返回下载列表刷新后重试。（漫画 #999901）'),
          findsOneWidget,
        );
        expect(find.text('出错位置：漫画 ID: 999901'), findsOneWidget);
        expect(find.textContaining('ExportException'), findsNothing);
        expect(find.textContaining(outDir.path), findsNothing);

        // 2. Incomplete download -> actionable Chinese message.
        await tester.pumpWidget(
          const MaterialApp(
            home: ExportingScreen(<int>[
              740401,
            ], key: ValueKey('export_case_2')),
          ),
        );
        await tester.tap(find.text('ZIP 图片压缩包'));
        await pumpUntil(tester, () => find.text('导出失败').evaluate().isNotEmpty);
        expect(
          find.textContaining('所选漫画尚未下载完成，仅支持导出已完整下载的漫画。'),
          findsOneWidget,
        );
        expect(find.textContaining('status='), findsNothing);

        // 3. SAF content:// URI -> actionable Chinese message without leaking URI.
        await tester.runAsync(clearSavedExportDestination);
        const safUri =
            'content://com.android.externalstorage.documents/tree/primary%3ADownload';
        FilePicker.platform = _FakeFilePicker(() async => safUri);
        await tester.pumpWidget(
          const MaterialApp(
            home: ExportingScreen(<int>[
              740402,
            ], key: ValueKey('export_case_3')),
          ),
        );
        await tester.tap(find.text('PDF 文档'));
        await pumpUntil(tester, () => find.text('导出失败').evaluate().isNotEmpty);
        expect(
          find.text('所选导出文件夹不存在或不可写入，请点击“更换文件夹”重新选择后再试。'),
          findsOneWidget,
        );
        expect(find.textContaining('content://'), findsNothing);

        // 4. Folder picker throws -> stays idle and shows friendly toast without raw message.
        await tester.runAsync(clearSavedExportDestination);
        FilePicker.platform = _FakeFilePicker(
          () async => throw Exception('RAW_PICKER_SECRET_ERR'),
        );
        await tester.pumpWidget(
          const MaterialApp(
            home: ExportingScreen(<int>[
              740401,
            ], key: ValueKey('export_case_4')),
          ),
        );
        await tester.tap(find.text('CBZ 漫画包'));
        await pumpUntil(
          tester,
          () => find.text('无法选择文件夹，请重试').evaluate().isNotEmpty,
        );
        expect(find.text('导出中...'), findsNothing);
        expect(find.text('导出失败'), findsNothing);
        expect(find.text('无法选择文件夹，请重试'), findsOneWidget);
        expect(find.textContaining('RAW_PICKER_SECRET_ERR'), findsNothing);

        await unmountAndDrain(tester);
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        await unmountAndDrain(tester);
      }
    },
  );

  testWidgets(
    'PagerViewMode uses clear Chinese labels while preserving enum storage values',
    (WidgetTester tester) async {
      final root = createTempDirSync('pager_mode_');
      await tester.runAsync(() async {
        await initStorage(root: root.path);
        await initPagerViewMode();
        expect(currentPagerViewMode, PagerViewMode.info);
        await methods.saveProperty(k: 'pager_view_mode', v: 'invalid');
        await initPagerViewMode();
        expect(currentPagerViewMode, PagerViewMode.info);

        await initPagerColumnCount();
        expect(pagerColumnNumber, pagerColumnNumberAuto);
        await methods.saveProperty(k: 'pager_column_number', v: 'invalid');
        await initPagerColumnCount();
        expect(pagerColumnNumber, pagerColumnNumberAuto);
        await methods.saveProperty(k: 'pager_column_number', v: '2');
        await initPagerColumnCount();
        expect(pagerColumnNumber, 2);

        const expected = <PagerViewMode, String>{
          PagerViewMode.cover: '封面',
          PagerViewMode.info: '详情',
          PagerViewMode.titleInCover: '标题叠在封面上',
          PagerViewMode.titleAndCover: '标题在封面下方',
        };
        for (final entry in expected.entries) {
          await methods.saveProperty(k: 'pager_view_mode', v: '${entry.key}');
          await initPagerViewMode();
          expect(currentPagerViewMode, entry.key);
          expect(currentPagerViewModeName, entry.value);
        }
        await methods.saveProperty(
          k: 'pager_view_mode',
          v: '${PagerViewMode.cover}',
        );
        await initPagerViewMode();
        await methods.saveProperty(k: 'pager_column_number', v: '3');
        await initPagerColumnCount();
      });

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () => choosePagerViewMode(context),
                  child: const Text('open_mode_dialog'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open_mode_dialog'));
        await tester.pumpAndSettle();
        expect(find.text('标题叠在封面上'), findsOneWidget);
        expect(find.text('标题在封面下方'), findsOneWidget);
        expect(find.text('图文1'), findsNothing);
        expect(find.text('图文2'), findsNothing);

        await tester.tap(find.text('标题在封面下方'));
        await tester.pumpAndSettle();
        await pumpUntil(
          tester,
          () => currentPagerViewMode == PagerViewMode.titleAndCover,
        );
        await drainDbBarrier(tester);

        expect(currentPagerViewMode, PagerViewMode.titleAndCover);
        expect(currentPagerViewModeName, '标题在封面下方');
        final saved = await tester.runAsync(
          () => methods.loadProperty(k: 'pager_view_mode'),
        );
        expect(saved, '${PagerViewMode.titleAndCover}');

        await unmountAndDrain(tester);
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        await unmountAndDrain(tester);
      }
    },
  );
}
