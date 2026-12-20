import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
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
import 'package:wnacg/screens/components/comic_detail_overview.dart';
import 'package:wnacg/screens/components/comic_detail_selectable_title.dart';
import 'package:wnacg/screens/components/content_error.dart';

const String _testHost = 'https://mirror.example.test';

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
    throw const SocketException('Network access is forbidden in L05 tests.');
  }
}

const String _longSeriesHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <label>章節：300 話</label>
      <div class="addtags">
        <a class="tagshow" href="/albums-index-tag-%E6%BC%A2%E5%8C%96.html">漢化</a>
      </div>
      <p>簡介：超长连载按需构建测试</p>
    </div>
    <div class="asTBcell uwuinfo">
      <a href="/albums-user-uid-880.html"><p>长连载上传者</p></a>
    </div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="880000" data-page="1" data-total="300" data-per="1" data-pageurl="/photos-index-aid-880000-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">
    <a class="tagshow" data-chid="880001" href="/photos-slide-aid-880001-sid-880000.html" title="第1話">第1話</a>
  </div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator"><span class="thispage">1</span></div>
  </div>
</body>
</html>
''';

const String _standaloneHtml = '''
<!doctype html>
<html>
<body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：單行本</label>
      <label>頁數：12P</label>
      <div class="addtags">
        <a class="tagshow" href="/albums-index-tag-%E6%BC%A2%E5%8C%96.html">漢化</a>
      </div>
      <p>簡介：单本详情回归测试</p>
    </div>
    <div class="asTBcell uwuinfo">
      <a href="/albums-user-uid-881.html"><p>单本测试上传者</p></a>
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

  Directory createTempDirSync(String prefix) {
    final dir = Directory.systemTemp.createTempSync('wnacg_l05_$prefix');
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

  Future<void> unmountAndDrain(WidgetTester tester) async {
    await drainDbBarrier(tester, rounds: 2);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await drainDbBarrier(tester);
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  Future<void> scrollHeaderIntoClearView(
    WidgetTester tester,
    Finder header, {
    double delta = 160,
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

  MockClient buildLongSeriesClient({
    int totalChapters = 300,
    List<String>? pageRequests,
  }) {
    final list = List<Map<String, dynamic>>.generate(
      totalChapters,
      (i) => <String, dynamic>{
        'id': 880001 + i,
        'idx': i + 1,
        'name': '第${i + 1}話',
      },
    );
    return MockClient((request) async {
      if (request.url.path == '/photos-index-aid-880000.html') {
        return _utf8Html(_longSeriesHtml);
      }
      if (request.url.path == '/photos-index-aid-880001.html') {
        return _utf8Html(_standaloneHtml);
      }
      if (request.url.path == '/' &&
          request.url.queryParameters['act'] == 'chapters' &&
          request.url.queryParameters['sid'] == '880000') {
        return _utf8Json(<String, dynamic>{
          'code': 0,
          'total': totalChapters,
          'list': list,
        });
      }
      if (request.url.path == '/photos-item-aid-880300.html') {
        pageRequests?.add('${request.url.origin}${request.url.path}');
        final payload = jsonEncode(<String, Object>{
          'aid': 880300,
          'page_caption': const <String>['第1页', '第2页'],
          'page_url': const <String>[
            'https://img5.wnimg2.cfd/data/880300/01.webp',
            'https://img5.wnimg2.cfd/data/880300/02.webp',
          ],
        });
        return _utf8Html(
          '<!doctype html><html><body>'
          '<script>mReader.initData($payload);</script>'
          '</body></html>',
        );
      }
      return _utf8Html('not found', statusCode: 404);
    });
  }

  setUp(() async {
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
    final root = createTempDirSync('case_');
    await initStorage(root: root.path);
    await initAllConfigs();
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    await downloads.stopDownloads();
    downloads.resetDownloadManagerConfig();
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
    'L05: 300-chapter series lazily builds bounded rows, reaches last chapter, and refreshes progress on return',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await awaitFutureInZone<void>(
        tester,
        () => methods.saveChapterProgress(880001, 2),
        reason: 'Timed out seeding chapter 1 progress',
      );

      final pageRequests = <String>[];
      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: pageRequests),
      );

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: 880000,
                cover: '',
                title: '超长合集测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find
                  .byKey(const Key('CONTINUE_READ_BUTTON'))
                  .evaluate()
                  .isNotEmpty &&
              find.text('上传者：长连载上传者').evaluate().isNotEmpty,
        );

        // Header metadata renders under the title inside overview without duplication.
        final overview = find.byType(ComicDetailOverview);
        final title = find.byType(ComicDetailSelectableTitle);
        final categoryMeta = find.descendant(
          of: overview,
          matching: find.textContaining('同人誌'),
        );
        final chapterMeta = find.descendant(
          of: overview,
          matching: find.textContaining(RegExp(r'300\s*[話话章]')),
        );
        expect(categoryMeta, findsOneWidget);
        expect(chapterMeta, findsOneWidget);
        expect(find.textContaining('同人誌'), findsOneWidget);
        expect(
          tester.getRect(categoryMeta).top,
          greaterThanOrEqualTo(tester.getRect(title).bottom),
        );
        expect(
          tester.getRect(chapterMeta).top,
          greaterThanOrEqualTo(tester.getRect(title).bottom),
        );

        // Chapters start collapsed by default with header + progress visible and zero lazy tiles.
        final chapterHeader = find.text('章节 (300)');
        await scrollHeaderIntoClearView(tester, chapterHeader);
        expect(chapterHeader, findsOneWidget);
        expect(find.text('上次读到：第 1 章 · 第 3 页'), findsOneWidget);
        expect(find.byType(ListTile), findsNothing);
        expect(find.text('第1話'), findsNothing);
        expect(find.text('第300話'), findsNothing);
        expect(find.text('上次 · 第3页'), findsNothing);

        // Explicitly expand via header; viewport + cacheExtent must mount only a bounded subset.
        await tester.tap(chapterHeader);
        await pumpUntil(
          tester,
          () =>
              find.text('第1話').evaluate().isNotEmpty &&
              find.text('上次 · 第3页').evaluate().isNotEmpty,
          reason: 'Expanding chapter header did not mount lazy chapter rows',
        );

        final initialMountedTiles = find.byType(ListTile).evaluate().length;
        expect(initialMountedTiles, greaterThan(0));
        expect(initialMountedTiles, lessThanOrEqualTo(40));
        expect(find.text('第1話'), findsOneWidget);
        expect(find.text('第300話'), findsNothing);
        expect(find.text('上次读到：第 1 章 · 第 3 页'), findsOneWidget);

        // Scroll to the very last chapter and confirm old rows were recycled.
        final position = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        for (var i = 0; i < 60 && find.text('第300話').evaluate().isEmpty; i++) {
          position.jumpTo(position.maxScrollExtent);
          await tester.pump();
        }
        expect(find.text('第300話'), findsOneWidget);
        expect(find.text('第1話'), findsNothing);
        final bottomMountedTiles = find.byType(ListTile).evaluate().length;
        expect(bottomMountedTiles, greaterThan(0));
        expect(bottomMountedTiles, lessThanOrEqualTo(40));

        // Tapping chapter 300 opens ComicReaderScreen at index 299; returning
        // via didPopNext updates the visible chapter badge while staying bounded.
        await tester.tap(find.text('第300話'));
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isNotEmpty &&
              pageRequests.isNotEmpty,
          reason: 'ComicReaderScreen did not load chapter 300 pages',
        );
        final reader = tester.widget<ComicReaderScreen>(
          find.byType(ComicReaderScreen),
        );
        expect(reader.chapterIndex, 299);
        expect(reader.comic.id, 880300);
        expect(
          pageRequests,
          equals(<String>['$_testHost/photos-item-aid-880300.html']),
        );
        expect(find.byType(ContentError), findsNothing);

        await drainDbBarrier(tester, rounds: 2);
        await awaitFutureInZone<void>(
          tester,
          () => methods.saveChapterProgress(880300, 4),
          reason: 'Timed out saving chapter 300 progress',
        );
        Navigator.of(tester.element(find.byType(ComicReaderScreen))).pop();
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isEmpty &&
              find.text('上次 · 第5页').evaluate().isNotEmpty,
        );

        expect(find.text('上次 · 第5页'), findsOneWidget);
        expect(find.byType(ListTile).evaluate().length, lessThanOrEqualTo(40));

        // Scroll back to header, verify updated progress, then re-collapse and toggle again.
        position.jumpTo(0);
        await tester.pump();
        await scrollHeaderIntoClearView(tester, chapterHeader);
        expect(find.text('上次读到：第 300 章 · 第 5 页'), findsOneWidget);

        await tester.tap(chapterHeader);
        await tester.pumpAndSettle();
        expect(chapterHeader, findsOneWidget);
        expect(find.text('上次读到：第 300 章 · 第 5 页'), findsOneWidget);
        expect(find.byType(ListTile), findsNothing);
        expect(find.text('第1話'), findsNothing);
        expect(find.text('第300話'), findsNothing);

        await tester.tap(chapterHeader);
        await pumpUntil(
          tester,
          () => find.text('第1話').evaluate().isNotEmpty,
          reason: 'Re-expanding chapter header did not restore lazy chapter rows',
        );
        final reExpandedTiles = find.byType(ListTile).evaluate().length;
        expect(reExpandedTiles, greaterThan(0));
        expect(reExpandedTiles, lessThanOrEqualTo(40));
        expect(find.text('第300話'), findsNothing);

        await unmountAndDrain(tester);
        drained = true;
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        if (!drained) {
          await drainDbBarrier(tester, rounds: 2);
        }
      }
    },
  );

  testWidgets(
    'L05: 300-chapter series renders cleanly at 2.0x text scale with bounded mounted rows',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final pageRequests = <String>[];
      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: pageRequests),
      );

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            builder: (context, child) {
              return MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(2.0)),
                child: child!,
              );
            },
            home: const ComicInfoScreen(
              ComicSimple(
                id: 880000,
                cover: '',
                title: '大字号超长合集测试标题',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.text('上传者：长连载上传者').evaluate().isNotEmpty,
        );

        final chapterHeader = find.text('章节 (300)');
        await scrollHeaderIntoClearView(tester, chapterHeader, delta: 200);
        expect(chapterHeader, findsOneWidget);
        expect(find.byType(ListTile), findsNothing);
        expect(find.text('第1話'), findsNothing);
        expect(find.text('第300話'), findsNothing);

        await tester.tap(chapterHeader);
        await pumpUntil(
          tester,
          () =>
              find.byType(ListTile, skipOffstage: false).evaluate().isNotEmpty,
          reason: 'Expanding chapter header at 2.0x text scale mounted no rows',
        );
        // The +45 bottom action bar sits outside the scroll viewport, so the
        // expanded rows can mount below the fold; scroll them into actual view.
        await tester.scrollUntilVisible(
          find.text('第1話'),
          160,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump();
        final expandedTiles = find.byType(ListTile).evaluate().length;
        expect(expandedTiles, greaterThan(0));
        expect(expandedTiles, lessThanOrEqualTo(30));
        expect(find.text('第300話'), findsNothing);

        await tester.scrollUntilVisible(
          chapterHeader,
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pump();
        await tester.tap(chapterHeader);
        await tester.pumpAndSettle();
        expect(find.byType(ListTile), findsNothing);

        await unmountAndDrain(tester);
        drained = true;
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        if (!drained) {
          await drainDbBarrier(tester, rounds: 2);
        }
      }
    },
  );

  testWidgets(
    'L05: standalone detail preserves first viewport overview, tags, description, and actions without chapter sliver',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.path == '/photos-index-aid-880900.html') {
            return _utf8Html(_standaloneHtml);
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
                id: 880900,
                cover: '',
                title: '单本详情测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () =>
              find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty &&
              find.byKey(const Key('DOWNLOAD_BUTTON')).evaluate().isNotEmpty,
        );

        final overview = find.byType(ComicDetailOverview);
        final title = find.byType(ComicDetailSelectableTitle);
        final categoryMeta = find.descendant(
          of: overview,
          matching: find.textContaining('單行本'),
        );
        final pageMeta = find.descendant(
          of: overview,
          matching: find.textContaining(RegExp(r'12\s*[Pp页頁]')),
        );
        expect(categoryMeta, findsOneWidget);
        expect(pageMeta, findsOneWidget);
        expect(find.textContaining('單行本'), findsOneWidget);
        expect(find.textContaining(RegExp(r'12\s*[Pp页頁]')), findsOneWidget);
        expect(
          tester.getRect(categoryMeta).top,
          greaterThanOrEqualTo(tester.getRect(title).bottom),
        );
        expect(
          tester.getRect(pageMeta).top,
          greaterThanOrEqualTo(tester.getRect(title).bottom),
        );

        expect(find.text('上传者：单本测试上传者'), findsOneWidget);
        expect(find.text('单本详情回归测试'), findsOneWidget);
        expect(find.byKey(const Key('FAVOURITE_BUTTON')), findsOneWidget);
        expect(find.textContaining('章节 ('), findsNothing);
        expect(find.byType(ListTile), findsNothing);

        await unmountAndDrain(tester);
        drained = true;
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        if (!drained) {
          await drainDbBarrier(tester, rounds: 2);
        }
      }
    },
  );
}
