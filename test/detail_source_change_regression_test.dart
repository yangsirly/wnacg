import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_styled_toast/flutter_styled_toast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/favorite_membership.dart';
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
import 'package:wnacg/configs/login_state.dart' as login_state;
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
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/favorite_folder_picker.dart';

const String _originA = 'https://mirror-a.example.test';
const String _originB = 'https://mirror-b.example.test';
const String _originC = 'https://mirror-c.example.test';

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

http.Response _utf8Html(
  String body, {
  int statusCode = 200,
  Map<String, String> headers = const <String, String>{},
}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: <String, String>{'content-type': 'text/html', ...headers},
  );
}

http.Response _utf8Json(Object payload, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(jsonEncode(payload)),
    statusCode,
    headers: const <String, String>{'content-type': 'application/json'},
  );
}

String _comicPagesHtml(int aid, int count) {
  final payload = jsonEncode(<String, Object>{
    'aid': aid,
    'page_caption': List<String>.generate(count, (i) => '第${i + 1}页'),
    'page_url': List<String>.generate(
      count,
      (i) => 'https://img5.wnimg2.cfd/data/$aid/0${i + 1}.webp',
    ),
  });
  return '<!doctype html><html><body>'
      '<script>mReader.initData($payload);</script>'
      '</body></html>';
}

String _seriesHtml({
  required int seriesId,
  required int firstChapterId,
  required String firstChapterTitle,
  required String uploaderName,
  required int uploaderUid,
  int totalChapters = 2,
}) =>
    '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <label>章節：$totalChapters 話</label>
      <p>簡介：$uploaderName 的测试作品</p>
    </div>
    <div class="asTBcell uwuinfo">
      <a href="/albums-user-uid-$uploaderUid.html"><p>$uploaderName</p></a>
    </div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="$seriesId" data-page="1" data-total="$totalChapters" data-per="1" data-pageurl="/photos-index-aid-$seriesId-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">
    <a class="tagshow" data-chid="$firstChapterId" href="/photos-slide-aid-$firstChapterId-sid-$seriesId.html" title="$firstChapterTitle">$firstChapterTitle</a>
  </div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator"><span class="thispage">1</span></div>
  </div>
</body>
</html>
''';

String _standaloneChapterHtml(String label) =>
    '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>頁數：2P</label>
      <p>簡介：$label</p>
    </div>
    <div class="asTBcell uwuinfo"><p>上传者</p></div>
  </div>
</body>
</html>
''';

class _OfflineGuardHttpOverrides extends HttpOverrides {
  int blockedRequests = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    blockedRequests++;
    throw const SocketException('Network access is forbidden in N03 tests.');
  }
}

class _MemSessionStore implements account.SessionStore {
  final Map<String, String> entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final offlineGuard = _OfflineGuardHttpOverrides();
  HttpOverrides? previousHttpOverrides;
  late Directory currentRoot;
  late Zone realZone;

  Directory createTempDirSync(String prefix) {
    final dir = Directory.systemTemp.createTempSync('wnacg_n03_$prefix');
    tempDirs.add(dir);
    return dir;
  }

  Future<void> initAllConfigs({String host = _originA}) async {
    await methods.saveProperty(k: 'host', v: host);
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

  Future<T> awaitFutureInZone<T>(
    WidgetTester tester,
    Future<T> Function() action, {
    int maxTicks = 120,
    String? reason,
  }) async {
    var done = false;
    T? result;
    Object? error;
    StackTrace? stackTrace;
    unawaited(
      Future<T>.sync(action).then(
        (value) {
          result = value;
          done = true;
        },
        onError: (Object e, StackTrace st) {
          error = e;
          stackTrace = st;
          done = true;
        },
      ),
    );
    for (var i = 0; i < maxTicks && !done; i++) {
      await tester.pump();
      if (done) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump();
    }
    if (!done) {
      fail(reason ?? 'awaitFutureInZone timed out after $maxTicks ticks');
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace ?? StackTrace.current);
    }
    return result as T;
  }

  Future<void> scrollHeaderIntoClearView(
    WidgetTester tester,
    Finder header, {
    double delta = 200,
  }) async {
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(header, delta, scrollable: scrollable);
    await tester.pump();
    final viewport = tester.getRect(scrollable);
    final rect = tester.getRect(header);
    if (rect.bottom > viewport.bottom - 120) {
      final position = tester.state<ScrollableState>(scrollable).position;
      position.jumpTo(
        (position.pixels + 180).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      await tester.pump();
    }
  }

  Future<void> revealInViewport(
    WidgetTester tester,
    Finder target, {
    double delta = 120,
    int maxScrolls = 8,
  }) async {
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      target,
      delta,
      scrollable: scrollable,
      maxScrolls: maxScrolls,
    );
    await tester.ensureVisible(target);
    await tester.pump();
  }

  Future<void> drainDbBarrier(
    WidgetTester tester, {
    int rounds = 1,
    int maxTicks = 120,
  }) async {
    for (var round = 0; round < rounds; round++) {
      try {
        if (!db.isOpen) {
          return;
        }
      } on StateError {
        return;
      }
      await awaitFutureInZone<Object?>(
        tester,
        () => db.rawQuery('SELECT 1'),
        maxTicks: maxTicks,
        reason:
            'Timed out draining SQLite barrier (round ${round + 1}/$rounds)',
      );
    }
    await tester.pump();
  }

  Future<void> waitForDownloadsIdleInZone(
    WidgetTester tester, {
    String? reason,
  }) async {
    await pumpUntil(
      tester,
      () => !downloads.downloadBusy.value,
      reason: reason ?? 'Downloads did not become idle',
    );
  }

  Future<void> stopDownloadsInZone(WidgetTester tester) async {
    if (!downloads.downloadBusy.value) {
      return;
    }
    var stopped = false;
    unawaited(
      downloads.stopDownloads().whenComplete(() {
        stopped = true;
      }),
    );
    for (var i = 0; i < 120 && !stopped; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> rebindDownloadDbLockToRealZone(WidgetTester tester) async {
    try {
      if (!db.isOpen) {
        return;
      }
    } on StateError {
      return;
    }
    // DownloadManager._runDbWrite chains _dbWriteLock in Zone.current; if a
    // download ran inside FakeAsync, the completed lock Future stays bound to
    // that dying zone and deadlocks tearDown()'s stopDownloads(). Running a
    // no-op delete for sentinel id -1 in realZone while FakeAsync is still
    // alive flushes the handoff microtask and rebinds _dbWriteLock to realZone.
    final handoff = realZone.run(() => downloads.deleteDownloadById(id: -1));
    await awaitFutureInZone<void>(
      tester,
      () => handoff,
      reason: 'Timed out rebinding download DB write lock to real zone',
    );
  }

  Future<void> unmountAndDrain(WidgetTester tester) async {
    await stopDownloadsInZone(tester);
    await drainDbBarrier(tester, rounds: 2);
    ToastManager().dismissAll();
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    await drainDbBarrier(tester);
    await rebindDownloadDbLockToRealZone(tester);
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  Future<void> seedDownloadRow({
    required int id,
    required String title,
    required int status,
    String host = _originA,
  }) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await db.insert('downloads', <String, Object?>{
      'id': id,
      'host': host,
      'cover': '',
      'title': title,
      'status': status,
      'cover_download': 0,
      'fetched_info': 1,
      'fetch_page': 1,
      'page_count': 1,
      'page_down': status == downloads.downloadStatusSuccess ? 1 : 0,
      'deleting': 0,
      'cover_path': '',
      'labels_json': '[]',
      'tags_json': '[]',
      'description': '',
      'created_at': now,
      'updated_at': now,
    });
  }

  setUp(() async {
    realZone = Zone.current;
    offlineGuard.blockedRequests = 0;
    resetComicTranslationStatusMemoryCache();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () => throw const SocketException('Offline image'),
    );
    // Initialize the lazy DownloadManager singleton in the real async zone so
    // its idle _dbWriteLock Future is never bound to an ephemeral FakeAsync
    // zone that would deadlock tearDown()'s stopDownloads().
    downloads.resetDownloadManagerConfig();
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = offlineGuard;
    currentRoot = createTempDirSync('case_');
    await initStorage(root: currentRoot.path);
    await initAllConfigs(host: _originA);
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    await downloads.stopDownloads();
    downloads.resetDownloadManagerConfig();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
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
    'N03 default path: no extra requests on steady host or no-op hostEvent and preserves Q7 failed/complete download status',
    (WidgetTester tester) async {
      final requests = <String>[];

      await awaitFutureInZone<void>(tester, () async {
        await seedDownloadRow(
          id: 850001,
          title: '第1話',
          status: downloads.downloadStatusSuccess,
        );
        await seedDownloadRow(
          id: 850002,
          title: '第2話',
          status: downloads.downloadStatusFailed,
        );
      }, reason: 'Timed out seeding initial download rows');

      site.setSiteHttpClient(
        MockClient((request) async {
          requests.add('${request.url.origin}${request.url.path}');
          if (request.url.path == '/photos-index-aid-850000.html') {
            return _utf8Html(
              _seriesHtml(
                seriesId: 850000,
                firstChapterId: 850001,
                firstChapterTitle: '第1話',
                uploaderName: '分流A上传者',
                uploaderUid: 501,
              ),
            );
          }
          if (request.url.path == '/photos-index-aid-850001.html') {
            return _utf8Html(_standaloneChapterHtml('第1話'));
          }
          if (request.url.path == '/' &&
              request.url.queryParameters['act'] == 'chapters') {
            return _utf8Json(<String, dynamic>{
              'code': 0,
              'total': 2,
              'list': <Map<String, dynamic>>[
                {'id': 850001, 'idx': 1, 'name': '第1話'},
                {'id': 850002, 'idx': 2, 'name': '第2話'},
              ],
            });
          }
          return _utf8Html('not found', statusCode: 404);
        }),
      );

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: 850000,
                cover: '',
                title: '默认路径测试合集',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.byKey(const Key('DOWNLOAD_BUTTON')).evaluate().isNotEmpty &&
              requests.contains('$_originA/photos-index-aid-850001.html'),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 30));

        // No-op hostEvent with unchanged host must not trigger any reload.
        host_config.hostEvent.broadcast();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          requests,
          equals(<String>[
            '$_originA/photos-index-aid-850000.html',
            '$_originA/',
            '$_originA/photos-index-aid-850001.html',
          ]),
        );
        expect(find.byKey(comicInfoStaleSourceBannerKey), findsNothing);

        // Q7 failed/complete semantics preserved.
        await tester.tap(find.byKey(const Key('DOWNLOAD_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.text('共 2 话（已下载 1 话，失败 1 话），重试失败的 1 话吗？'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        await unmountAndDrain(tester);
        drained = true;
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        if (!drained) {
          await stopDownloadsInZone(tester);
          await drainDbBarrier(tester, rounds: 2);
          await rebindDownloadDbLockToRealZone(tester);
        }
      }
    },
  );

  testWidgets(
    'N03 in-flight stale response: switching source reloads new origin and ignores late stale origin response',
    (WidgetTester tester) async {
      final staleOriginACompleter = Completer<http.Response>();
      final cachedUrls = <String>[];

      downloads.configureDownloadManager(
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
              p.join(currentRoot.path, 'cache_${cachedUrls.length}.png'),
            );
            await file.writeAsBytes(_tinyPngBytes, flush: true);
            return CacheImageResult(localPath: file.path, width: 1, height: 1);
          },
        ),
      );

      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.origin == _originA &&
              request.url.path == '/photos-index-aid-850200.html') {
            return staleOriginACompleter.future;
          }
          if (request.url.origin == _originB &&
              request.url.path == '/photos-index-aid-850200.html') {
            return _utf8Html(
              _seriesHtml(
                seriesId: 850200,
                firstChapterId: 850202,
                firstChapterTitle: '分流B新章节',
                uploaderName: '分流B上传者',
                uploaderUid: 502,
                totalChapters: 1,
              ),
            );
          }
          if (request.url.origin == _originB &&
              request.url.path == '/photos-index-aid-850202.html') {
            return _utf8Html(_standaloneChapterHtml('分流B新章节'));
          }
          if (request.url.origin == _originB &&
              request.url.path == '/' &&
              request.url.queryParameters['act'] == 'chapters') {
            return _utf8Json(<String, dynamic>{
              'code': 0,
              'total': 1,
              'list': <Map<String, dynamic>>[
                {'id': 850202, 'idx': 1, 'name': '分流B新章节'},
              ],
            });
          }
          return _utf8Html('not found', statusCode: 404);
        }),
      );

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: 850200,
                cover: '',
                title: '并发切分流测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 30));

        // Switch source while originA request is still in-flight.
        host_config.host = _originB;
        host_config.hostEvent.broadcast();

        await pumpUntil(
          tester,
          () => find.text('上传者：分流B上传者').evaluate().isNotEmpty,
        );

        // Now complete stale originA response late.
        staleOriginACompleter.complete(
          _utf8Html(
            _seriesHtml(
              seriesId: 850200,
              firstChapterId: 850201,
              firstChapterTitle: '分流A过期章节',
              uploaderName: '分流A过期上传者',
              uploaderUid: 501,
              totalChapters: 1,
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 40));

        expect(find.text('上传者：分流B上传者'), findsOneWidget);
        expect(find.text('上传者：分流A过期上传者'), findsNothing);
        expect(find.text('分流A过期章节'), findsNothing);

        // Chapters start collapsed; expanding reveals only originB's chapter.
        final chapterHeader = find.text('章节 (1)');
        await scrollHeaderIntoClearView(tester, chapterHeader);
        expect(chapterHeader, findsOneWidget);
        expect(find.byType(ListTile), findsNothing);
        await tester.tap(chapterHeader);
        await tester.pumpAndSettle();
        await revealInViewport(tester, find.text('分流B新章节'));
        expect(find.text('分流B新章节'), findsOneWidget);
        expect(find.text('分流A过期章节'), findsNothing);

        // Download targets only originB's chapter 850202, never stale 850201.
        await tester.tap(find.byKey(const Key('DOWNLOAD_BUTTON')));
        await tester.pumpAndSettle();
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
          reason: 'OriginB chapter download did not become idle',
        );
        expect(
          cachedUrls,
          equals(<String>['https://offline.invalid/850202/0.png']),
        );

        await unmountAndDrain(tester);
        drained = true;
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        if (!drained) {
          await stopDownloadsInZone(tester);
          await drainDbBarrier(tester, rounds: 2);
          await rebindDownloadDbLockToRealZone(tester);
        }
      }
    },
  );

  testWidgets(
    'N03 off-route Settings switch: defers reload until didPopNext without intermediate mirror requests',
    (WidgetTester tester) async {
      final requestedOrigins = <String>[];

      site.setSiteHttpClient(
        MockClient((request) async {
          requestedOrigins.add('${request.url.origin}${request.url.path}');
          if (request.url.origin == _originA &&
              request.url.path == '/photos-index-aid-850300.html') {
            return _utf8Html(
              _seriesHtml(
                seriesId: 850300,
                firstChapterId: 850301,
                firstChapterTitle: '分流A第一章',
                uploaderName: '分流A上传者',
                uploaderUid: 501,
                totalChapters: 1,
              ),
            );
          }
          if (request.url.origin == _originC &&
              request.url.path == '/photos-index-aid-850300.html') {
            return _utf8Html(
              _seriesHtml(
                seriesId: 850300,
                firstChapterId: 850303,
                firstChapterTitle: '分流C第一章',
                uploaderName: '分流C上传者',
                uploaderUid: 503,
                totalChapters: 1,
              ),
            );
          }
          if (request.url.origin == _originA &&
              request.url.path == '/photos-index-aid-850301.html') {
            return _utf8Html(_standaloneChapterHtml('分流A第一章'));
          }
          if (request.url.origin == _originC &&
              request.url.path == '/photos-index-aid-850303.html') {
            return _utf8Html(_standaloneChapterHtml('分流C第一章'));
          }
          if (request.url.path == '/' &&
              request.url.queryParameters['act'] == 'chapters') {
            final isC = request.url.origin == _originC;
            return _utf8Json(<String, dynamic>{
              'code': 0,
              'total': 1,
              'list': <Map<String, dynamic>>[
                {
                  'id': isC ? 850303 : 850301,
                  'idx': 1,
                  'name': isC ? '分流C第一章' : '分流A第一章',
                },
              ],
            });
          }
          return _utf8Html('not found', statusCode: 404);
        }),
      );

      final navKey = GlobalKey<NavigatorState>();
      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navKey,
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: 850300,
                cover: '',
                title: '设置切分流测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.text('上传者：分流A上传者').evaluate().isNotEmpty &&
              requestedOrigins.contains('$_originA/photos-index-aid-850301.html'),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 30));
        // Single-chapter SSR HTML already contains the full chapter list, plus
        // one first-child preview metadata fetch for chapter 850301.
        expect(
          requestedOrigins,
          equals(<String>[
            '$_originA/photos-index-aid-850300.html',
            '$_originA/photos-index-aid-850301.html',
          ]),
        );

        // Push a simulated Settings route over ComicInfoScreen.
        unawaited(
          navKey.currentState!.push<void>(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('simulated_settings')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Switch A -> B -> C while Settings is on top: zero background requests.
        host_config.host = _originB;
        host_config.hostEvent.broadcast();
        await tester.pump(const Duration(milliseconds: 30));
        host_config.host = _originC;
        host_config.hostEvent.broadcast();
        await tester.pump(const Duration(milliseconds: 30));

        expect(
          requestedOrigins,
          equals(<String>[
            '$_originA/photos-index-aid-850300.html',
            '$_originA/photos-index-aid-850301.html',
          ]),
        );
        expect(requestedOrigins.any((u) => u.startsWith(_originB)), isFalse);

        // Pop Settings -> didPopNext triggers a single reload for final originC.
        navKey.currentState!.pop();
        await pumpUntil(
          tester,
          () =>
              find.text('上传者：分流C上传者').evaluate().isNotEmpty &&
              requestedOrigins.contains('$_originC/photos-index-aid-850303.html'),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 30));

        expect(requestedOrigins.any((u) => u.startsWith(_originB)), isFalse);
        expect(
          requestedOrigins.where(
            (u) => u == '$_originC/photos-index-aid-850300.html',
          ),
          hasLength(1),
        );
        expect(
          requestedOrigins.where(
            (u) => u == '$_originC/photos-index-aid-850303.html',
          ),
          hasLength(1),
        );
        expect(
          requestedOrigins.contains('$_originC/photos-index-aid-850301.html'),
          isFalse,
        );

        // Switching away and back (C -> B -> C) while covered must not trigger a
        // redundant reload for already-loaded originC.
        final requestCountAfterC = requestedOrigins.length;
        unawaited(
          navKey.currentState!.push<void>(
            MaterialPageRoute<void>(
              builder: (_) =>
                  const Scaffold(body: Text('simulated_settings_2')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        host_config.host = _originB;
        host_config.hostEvent.broadcast();
        await tester.pump(const Duration(milliseconds: 20));
        host_config.host = _originC;
        host_config.hostEvent.broadcast();
        await tester.pump(const Duration(milliseconds: 20));
        navKey.currentState!.pop();
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump(const Duration(milliseconds: 30));
        expect(requestedOrigins, hasLength(requestCountAfterC));

        await unmountAndDrain(tester);
        drained = true;
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        if (!drained) {
          await stopDownloadsInZone(tester);
          await drainDbBarrier(tester, rounds: 2);
          await rebindDownloadDbLockToRealZone(tester);
        }
      }
    },
  );

  testWidgets(
    'N03 mid-dialog switch: aborts stale download and stale favorite write with user feedback',
    (WidgetTester tester) async {
      resetFavoriteMembershipForTest();
      addTearDown(resetFavoriteMembershipForTest);
      final store = _MemSessionStore();
      var favoriteSaveWrites = 0;

      await awaitFutureInZone<void>(tester, () async {
        await seedDownloadRow(
          id: 850401,
          title: '第1話',
          status: downloads.downloadStatusFailed,
        );
        await store.writeCookie(_originA, 'MPIC_AUTH=origin_a_session');
      }, reason: 'Timed out seeding mid-dialog fixture data');

      final accountClient = MockClient((request) async {
        final path = request.url.path;
        if (path == '/users-login.html') {
          return _utf8Html(
            '',
            statusCode: 302,
            headers: const <String, String>{'location': '/users.html'},
          );
        }
        if (path == '/users.html') {
          return _utf8Html('''
<html><body>
  <p class="nikename_p">分流A用户</p>
  <a href="/users-users_fav.html">我的收藏</a>
  <a href="/users-logout.html">退出</a>
</body></html>''');
        }
        if (path == '/users-users_fav.html') {
          return _utf8Html('''
<html><body>
  <a href="/users-logout.html">退出</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    <a href="/users-users_fav-c-11.html">分流A收藏夹一</a>
    <a href="/users-users_fav-c-12.html">分流A收藏夹二</a>
  </div>
</body></html>''');
        }
        if (path.startsWith('/users-save_fav')) {
          favoriteSaveWrites++;
          return _utf8Html('{"ret":true}');
        }
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(accountClient.close);
      account.configureAccountServiceForTest(
        account.AccountService(store: store, client: accountClient),
      );

      site.setSiteHttpClient(
        MockClient((request) async {
          final isB = request.url.origin == _originB;
          if (request.url.path == '/photos-index-aid-850400.html') {
            return _utf8Html(
              _seriesHtml(
                seriesId: 850400,
                firstChapterId: isB ? 850402 : 850401,
                firstChapterTitle: isB ? '分流B章节' : '分流A章节',
                uploaderName: isB ? '分流B上传者' : '分流A上传者',
                uploaderUid: isB ? 602 : 601,
                totalChapters: 1,
              ),
            );
          }
          if ((!isB && request.url.path == '/photos-index-aid-850401.html') ||
              (isB && request.url.path == '/photos-index-aid-850402.html')) {
            return _utf8Html(_standaloneChapterHtml(isB ? '分流B章节' : '分流A章节'));
          }
          if (request.url.path == '/' &&
              request.url.queryParameters['act'] == 'chapters') {
            return _utf8Json(<String, dynamic>{
              'code': 0,
              'total': 1,
              'list': <Map<String, dynamic>>[
                {
                  'id': isB ? 850402 : 850401,
                  'idx': 1,
                  'name': isB ? '分流B章节' : '分流A章节',
                },
              ],
            });
          }
          return _utf8Html('not found', statusCode: 404);
        }),
      );

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: 850400,
                cover: '',
                title: '弹窗切分流测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(const Key('DOWNLOAD_BUTTON')).evaluate().isNotEmpty,
        );

        // Part A: Open download confirm dialog on originA, switch to originB, tap confirm.
        await tester.tap(find.byKey(const Key('DOWNLOAD_BUTTON')));
        await tester.pumpAndSettle();
        host_config.host = _originB;
        host_config.hostEvent.broadcast();
        await tester.pump();
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find.text('分流已切换，已取消本次下载').evaluate().isNotEmpty,
        );
        expect(find.text('分流已切换，已取消本次下载'), findsOneWidget);

        // Failed row 850401 must remain failed (never retried under originB).
        final dlAfterAbort = await awaitFutureInZone(
          tester,
          methods.downloads,
          reason: 'Timed out loading downloads after aborted dialog',
        );
        expect(dlAfterAbort.downloads.single.id, 850401);
        expect(
          dlAfterAbort.downloads.single.status,
          downloads.downloadStatusFailed,
        );

        // Detail reloads for originB cleanly; switch back to originA for Part B.
        await pumpUntil(
          tester,
          () => find.text('上传者：分流B上传者').evaluate().isNotEmpty,
        );
        host_config.host = _originA;
        host_config.hostEvent.broadcast();
        await pumpUntil(
          tester,
          () => find.text('上传者：分流A上传者').evaluate().isNotEmpty,
        );

        // Part B: Open favorite folder picker on originA, switch to originB, select folder.
        await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
        await pumpUntil(
          tester,
          () => find.text('分流A收藏夹一').evaluate().isNotEmpty,
        );
        expect(find.byKey(favoriteFolderPickerDialogKey), findsOneWidget);
        host_config.host = _originB;
        host_config.hostEvent.broadcast();
        await tester.pump();
        final confirmButton = find.byKey(favoriteFolderConfirmButtonKey);
        expect(confirmButton, findsOneWidget);
        expect(tester.widget<FilledButton>(confirmButton).onPressed, isNull);
        expect(favoriteSaveWrites, 0);
        final staleFolderOption = find.byKey(favoriteFolderOptionKey(11));
        expect(staleFolderOption, findsOneWidget);
        await tester.tap(staleFolderOption);
        await tester.pump();
        expect(favoriteSaveWrites, 0,
            reason: 'Selecting a folder must not write while the host is stale');
        expect(find.byKey(favoriteFolderPickerDialogKey), findsOneWidget);
        expect(find.text('分流已切换，已取消本次收藏'), findsNothing);
        expect(tester.widget<FilledButton>(confirmButton).onPressed, isNotNull);
        expect(
          find.descendant(
            of: confirmButton,
            matching: find.text('确认收藏到「分流A收藏夹一」'),
          ),
          findsOneWidget,
        );
        await tester.tap(confirmButton);
        await pumpUntil(
          tester,
          () => find.text('分流已切换，已取消本次收藏').evaluate().isNotEmpty,
        );
        expect(find.text('分流已切换，已取消本次收藏'), findsOneWidget);
        expect(favoriteSaveWrites, 0);

        await unmountAndDrain(tester);
        drained = true;
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        if (!drained) {
          await stopDownloadsInZone(tester);
          await drainDbBarrier(tester, rounds: 2);
          await rebindDownloadDbLockToRealZone(tester);
        }
      }
    },
  );

  testWidgets(
    'N03 stale origin guard: download, favorite, read, cover, chapter, and uploader block stale actions and banner reload recovers with real pages',
    (WidgetTester tester) async {
      var accountRequests = 0;
      final readerPageRequests = <String>[];
      final uploaderRequests = <String>[];

      final accountClient = MockClient((request) async {
        accountRequests++;
        return _utf8Html('not found', statusCode: 404);
      });
      addTearDown(accountClient.close);
      account.configureAccountServiceForTest(
        account.AccountService(
          store: _MemSessionStore(),
          client: accountClient,
        ),
      );

      site.setSiteHttpClient(
        MockClient((request) async {
          final isB = request.url.origin == _originB;
          if (request.url.path == '/photos-index-aid-850500.html') {
            return _utf8Html(
              _seriesHtml(
                seriesId: 850500,
                firstChapterId: isB ? 850502 : 850501,
                firstChapterTitle: isB ? '分流B第一章' : '分流A第一章',
                uploaderName: isB ? '分流B上传者' : '分流A上传者',
                uploaderUid: isB ? 702 : 701,
                totalChapters: 1,
              ),
            );
          }
          if ((!isB && request.url.path == '/photos-index-aid-850501.html') ||
              (isB && request.url.path == '/photos-index-aid-850502.html')) {
            return _utf8Html(_standaloneChapterHtml(isB ? '分流B第一章' : '分流A第一章'));
          }
          if (request.url.path == '/' &&
              request.url.queryParameters['act'] == 'chapters') {
            return _utf8Json(<String, dynamic>{
              'code': 0,
              'total': 1,
              'list': <Map<String, dynamic>>[
                {
                  'id': isB ? 850502 : 850501,
                  'idx': 1,
                  'name': isB ? '分流B第一章' : '分流A第一章',
                },
              ],
            });
          }
          if (request.url.path.startsWith('/photos-item-aid-')) {
            readerPageRequests.add('${request.url.origin}${request.url.path}');
            if (isB && request.url.path == '/photos-item-aid-850502.html') {
              return _utf8Html(_comicPagesHtml(850502, 2));
            }
            return _utf8Html('stale page request forbidden', statusCode: 500);
          }
          if (request.url.path.startsWith('/albums-user-uid-')) {
            uploaderRequests.add('${request.url.origin}${request.url.path}');
            return _utf8Html(
              'stale uploader request forbidden',
              statusCode: 500,
            );
          }
          return _utf8Html('not found', statusCode: 404);
        }),
      );

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: 850500,
                cover: '',
                title: '过期分流提示测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.byKey(const Key('DOWNLOAD_BUTTON')).evaluate().isNotEmpty &&
              find.text('上传者：分流A上传者').evaluate().isNotEmpty,
          reason: 'initial originA detail did not render',
        );

        // Simulate stale host without hostEvent (e.g. direct host mutation).
        host_config.host = _originB;

        // 1. Download blocked with notice + stale banner revealed (no dialog, no enqueue).
        await tester.tap(find.byKey(const Key('DOWNLOAD_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.text('当前详情来自原分流，请重新加载或切回原分流'), findsOneWidget);
        expect(find.byKey(comicInfoStaleSourceBannerKey), findsOneWidget);
        expect(find.text('确定'), findsNothing);
        final dls = await awaitFutureInZone(
          tester,
          methods.downloads,
          reason: 'Timed out loading downloads in stale origin guard test',
        );
        expect(dls.downloads, isEmpty);

        // 2. Favorite blocked with notice (zero account requests).
        await tester.tap(find.byKey(const Key('FAVOURITE_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.text('当前详情来自原分流，请重新加载或切回原分流'), findsOneWidget);
        expect(accountRequests, 0);

        // 3. Read CTA blocked with notice (does not push ComicReaderScreen or fetch pages).
        await tester.tap(find.byKey(const Key('READ_BUTTON')));
        await tester.pumpAndSettle();
        expect(find.byType(ComicReaderScreen), findsNothing);
        expect(readerPageRequests, isEmpty);
        expect(find.text('当前详情来自原分流，请重新加载或切回原分流'), findsOneWidget);

        // 4. Cover tap blocked with notice (kept clear of the stale notice).
        await scrollHeaderIntoClearView(tester, find.byKey(comicInfoCoverTapKey));
        await tester.tap(find.byKey(comicInfoCoverTapKey));
        await tester.pumpAndSettle();
        expect(find.byType(ComicReaderScreen), findsNothing);
        expect(readerPageRequests, isEmpty);
        expect(find.text('当前详情来自原分流，请重新加载或切回原分流'), findsOneWidget);

        // 5. Uploader tap blocked with notice (does not push BrowserScreen or fetch uploader).
        await scrollHeaderIntoClearView(tester, find.text('上传者：分流A上传者'));
        await tester.tap(find.text('上传者：分流A上传者'));
        await tester.pumpAndSettle();
        expect(find.byType(BrowserScreen), findsNothing);
        expect(uploaderRequests, isEmpty);
        expect(find.text('当前详情来自原分流，请重新加载或切回原分流'), findsOneWidget);

        // 6. Expand collapsed chapter header, then chapter tap is blocked with notice.
        // The collapsed chapter header is the final sliver, so it cannot scroll
        // above the visible stale notice; let the notice expire first.
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(find.text('当前详情来自原分流，请重新加载或切回原分流'), findsNothing);
        final chapterHeader = find.text('章节 (1)');
        await scrollHeaderIntoClearView(tester, chapterHeader);
        expect(chapterHeader, findsOneWidget);
        expect(find.byType(ListTile), findsNothing);
        expect(find.text('分流A第一章'), findsNothing);
        await tester.tap(chapterHeader);
        await tester.pumpAndSettle();
        await revealInViewport(tester, find.text('分流A第一章'));
        expect(find.text('分流A第一章'), findsOneWidget);
        await tester.tap(find.text('分流A第一章'));
        await tester.pumpAndSettle();
        expect(find.byType(ComicReaderScreen), findsNothing);
        expect(readerPageRequests, isEmpty);
        expect(find.text('当前详情来自原分流，请重新加载或切回原分流'), findsOneWidget);

        // Let the stale notice expire before reloading so the reloaded collapsed
        // chapter header is not covered when expanding it for originB.
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
        expect(find.text('当前详情来自原分流，请重新加载或切回原分流'), findsNothing);

        // Re-collapse chapter list before reloading for originB.
        await scrollHeaderIntoClearView(tester, chapterHeader);
        await tester.tap(chapterHeader);
        await tester.pumpAndSettle();
        expect(find.byType(ListTile), findsNothing);

        // 7. Tap "重新加载" inside the top stale-source banner -> safely reloads for originB.
        final position = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        position.jumpTo(0);
        await tester.pump();
        expect(find.byKey(comicInfoStaleSourceBannerKey), findsOneWidget);
        await tester.tap(
          find.descendant(
            of: find.byKey(comicInfoStaleSourceBannerKey),
            matching: find.text('重新加载'),
          ),
        );
        await pumpUntil(
          tester,
          () => find.text('上传者：分流B上传者').evaluate().isNotEmpty,
          reason: 'originB detail did not load after banner reload',
        );
        expect(find.text('分流A第一章'), findsNothing);
        expect(find.byKey(comicInfoStaleSourceBannerKey), findsNothing);

        // Reloaded originB detail stays collapsed; expanding shows originB chapter.
        await scrollHeaderIntoClearView(tester, chapterHeader);
        expect(find.byType(ListTile), findsNothing);
        await tester.tap(chapterHeader);
        await tester.pumpAndSettle();
        await revealInViewport(tester, find.text('分流B第一章'));
        expect(find.text('分流B第一章'), findsOneWidget);
        expect(find.text('分流A第一章'), findsNothing);

        // 8. Reading now fetches real non-empty synthetic pages strictly on originB.
        await tester.tap(find.byKey(const Key('READ_BUTTON')));
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              readerPageRequests.isNotEmpty,
          reason: 'ComicReaderScreen did not request originB pages',
        );
        await drainDbBarrier(tester, rounds: 2);
        await tester.pump(const Duration(milliseconds: 30));

        expect(find.byType(ComicReaderScreen), findsOneWidget);
        expect(find.byType(ContentError), findsNothing);
        expect(
          readerPageRequests,
          equals(<String>['$_originB/photos-item-aid-850502.html']),
        );
        expect(uploaderRequests, isEmpty);

        await unmountAndDrain(tester);
        drained = true;
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        if (!drained) {
          await stopDownloadsInZone(tester);
          await drainDbBarrier(tester, rounds: 2);
          await rebindDownloadDbLockToRealZone(tester);
        }
      }
    },
  );
}
