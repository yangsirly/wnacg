import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/history.dart' as history;
import 'package:wnacg/backend/jm_id_lookup.dart'
    show configureJmIdLookupForTest, resetJmIdLookupForTest;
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

  MockClient buildLongSeriesClient({
    int totalChapters = 300,
    List<String>? pageRequests,
    VoidCallback? onChapterApiCall,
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
        onChapterApiCall?.call();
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
    configureJmIdLookupForTest(
      loadProperty: (_) async => '',
      saveProperty: (_, _) async {},
      resolver: ({required String title, String? author}) async => null,
      hostProvider: () async => const <String>[],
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
    resetJmIdLookupForTest();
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

        Finder chapterRows({bool skipOffstage = true}) =>
            find.byWidgetPredicate((widget) {
              final key = widget.key;
              return key is ValueKey<String> &&
                  key.value.startsWith('CHAPTER_ROW_');
            }, skipOffstage: skipOffstage);

        // Detail body no longer mounts an inline chapter section; directory button opens modal dialog.
        expect(find.text('300 话'), findsNothing);
        expect(chapterRows(), findsNothing);
        expect(find.text('第1話'), findsNothing);
        expect(find.text('第300話'), findsNothing);
        expect(find.text('上次 · 第3页'), findsNothing);

        final directory = find.byKey(comicInfoDirectoryButtonKey);
        expect(directory, findsOneWidget);
        await tester.tap(directory);
        await pumpUntil(
          tester,
          () =>
              find.byKey(comicInfoChapterSheetKey).evaluate().isNotEmpty &&
              find.text('第1話').evaluate().isNotEmpty &&
              find.text('上次 · 第3页').evaluate().isNotEmpty,
          reason: 'Opening chapter sheet did not mount lazy chapter rows',
        );

        final initialMountedTiles = chapterRows().evaluate().length;
        expect(initialMountedTiles, greaterThan(0));
        expect(initialMountedTiles, lessThanOrEqualTo(40));
        expect(
          find.descendant(
            of: find.byKey(comicInfoChapterSheetKey),
            matching: find.text('章节'),
          ),
          findsOneWidget,
        );
        expect(find.text('300 话'), findsOneWidget);
        expect(find.text('第1話'), findsOneWidget);
        expect(find.text('第300話'), findsNothing);
        expect(find.text('上次读到：第 1 章 · 第 3 页'), findsOneWidget);

        // Scroll inside the chapter sheet to the very last chapter and confirm old rows were recycled.
        final sheetScroll = find
            .descendant(
              of: find.byKey(comicInfoChapterSheetKey),
              matching: find.byType(Scrollable),
            )
            .first;
        final position = tester.state<ScrollableState>(sheetScroll).position;
        for (var i = 0; i < 60 && find.text('第300話').evaluate().isEmpty; i++) {
          position.jumpTo(position.maxScrollExtent);
          await tester.pump();
        }
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('第300話'));
        await tester.pumpAndSettle();
        expect(find.text('第300話'), findsOneWidget);
        expect(find.text('第1話'), findsNothing);
        final bottomMountedTiles = chapterRows().evaluate().length;
        expect(bottomMountedTiles, greaterThan(0));
        expect(bottomMountedTiles, lessThanOrEqualTo(40));

        // Tapping chapter 300 closes the sheet and opens ComicReaderScreen at index 299;
        // returning via didPopNext refreshes progress when re-opening the sheet.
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
        await tester.pumpAndSettle();
        await pumpUntil(
          tester,
          () =>
              find.byType(ComicReaderScreen).evaluate().isEmpty &&
              find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );
        expect(find.byKey(comicInfoChapterSheetKey), findsNothing);

        await tester.tap(directory);
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoChapterSheetKey), findsOneWidget);
        await pumpUntil(
          tester,
          () => find.text('上次读到：第 300 章 · 第 5 页').evaluate().isNotEmpty,
          reason: 'Series progress did not refresh after returning from reader',
        );
        expect(
          find.descendant(
            of: find.byKey(comicInfoChapterSheetKey),
            matching: find.text('章节'),
          ),
          findsOneWidget,
        );
        expect(find.text('300 话'), findsOneWidget);
        expect(chapterRows().evaluate().length, lessThanOrEqualTo(40));

        await tester.tap(find.byKey(comicInfoChapterSheetCloseKey));
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoChapterSheetKey), findsNothing);
        expect(chapterRows(), findsNothing);

        await tester.tap(directory);
        await tester.pumpAndSettle();
        expect(find.text('第300話'), findsOneWidget);
        expect(find.text('第1話'), findsNothing);
        final reExpandedTiles = chapterRows().evaluate().length;
        expect(reExpandedTiles, greaterThan(0));
        expect(reExpandedTiles, lessThanOrEqualTo(40));

        // Manually scroll to Chapter 1, then tap the resume banner to jump back to Chapter 300.
        final reopenedScroll = find
            .descendant(
              of: find.byKey(comicInfoChapterSheetKey),
              matching: find.byType(Scrollable),
            )
            .first;
        tester.state<ScrollableState>(reopenedScroll).position.jumpTo(0.0);
        await tester.pumpAndSettle();
        expect(find.text('第1話'), findsOneWidget);
        expect(find.text('第300話'), findsNothing);

        await tester.tap(find.byKey(comicInfoChapterSheetResumeKey));
        await tester.pumpAndSettle();
        expect(find.text('第300話'), findsOneWidget);

        await tester.tap(find.byKey(comicInfoChapterSheetCloseKey));
        await tester.pumpAndSettle();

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

        Finder chapterRows({bool skipOffstage = true}) =>
            find.byWidgetPredicate((widget) {
              final key = widget.key;
              return key is ValueKey<String> &&
                  key.value.startsWith('CHAPTER_ROW_');
            }, skipOffstage: skipOffstage);

        expect(find.text('300 话'), findsNothing);
        expect(chapterRows(), findsNothing);
        expect(find.text('第1話'), findsNothing);
        expect(find.text('第300話'), findsNothing);

        final directory = find.byKey(comicInfoDirectoryButtonKey);
        await tester.tap(directory);
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoChapterSheetKey), findsOneWidget);
        expect(
          chapterRows(skipOffstage: false).evaluate().isNotEmpty,
          isTrue,
          reason: 'Opening chapter sheet at 2.0x text scale mounted no rows',
        );
        final expandedTiles = chapterRows().evaluate().length;
        expect(expandedTiles, greaterThan(0));
        expect(expandedTiles, lessThanOrEqualTo(30));
        expect(find.text('第300話'), findsNothing);

        await tester.tap(find.byKey(comicInfoChapterSheetCloseKey));
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoChapterSheetKey), findsNothing);
        expect(chapterRows(), findsNothing);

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

  testWidgets(
    'L05: chapter popover morphs from directory button, hides button while open, and collapses on outside tap or back',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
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
                title: '锚点悬浮窗测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        final directory = find.byKey(comicInfoDirectoryButtonKey);
        final favButton = find.byKey(const Key('FAVOURITE_BUTTON'));
        final initialDirRect = tester.getRect(directory);
        final initialFavRect = tester.getRect(favButton);

        // No inline chapter list before opening.
        expect(find.byKey(comicInfoChapterSheetKey), findsNothing);
        expect(find.text('第1話'), findsNothing);

        // Tap directory button -> expands anchored popover, hides button.
        await tester.tap(directory);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(find.byKey(comicInfoChapterSheetKey), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoChapterSheetKey), findsOneWidget);
        expect(directory, findsNothing);
        expect(directory.hitTestable(), findsNothing);

        final sheetRect = tester.getRect(find.byKey(comicInfoChapterSheetKey));
        // Anchored near left margin and cleanly above favorite button.
        expect(sheetRect.left, lessThanOrEqualTo(24));
        expect(sheetRect.bottom, closeTo(initialDirRect.bottom, 2));
        expect(sheetRect.bottom, lessThanOrEqualTo(initialFavRect.top));

        // Tapping outside popover (top scrim area) collapses it and restores button.
        await tester.tapAt(const Offset(195, 80));
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoChapterSheetKey), findsNothing);
        expect(directory, findsOneWidget);
        expect(directory.hitTestable(), findsOneWidget);

        // Re-open and verify system back closes popover before leaving page.
        await tester.tap(directory);
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoChapterSheetKey), findsOneWidget);
        expect(directory, findsNothing);

        final nav = Navigator.of(tester.element(find.byType(ComicInfoScreen)));
        await nav.maybePop();
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoChapterSheetKey), findsNothing);
        expect(find.byType(ComicInfoScreen), findsOneWidget);
        expect(directory, findsOneWidget);
        expect(directory.hitTestable(), findsOneWidget);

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
    'L05: compact (360x220) and narrow (220x640) viewports open cleanly within safe areas and expose >= 48x48dp M2 touch targets',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 220);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
      );

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light(useMaterial3: false),
            navigatorObservers: <NavigatorObserver>[routeObserver],
            builder: (context, child) {
              return MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(padding: const EdgeInsets.only(top: 24, bottom: 16)),
                child: child!,
              );
            },
            home: const ComicInfoScreen(
              ComicSimple(
                id: 880000,
                cover: '',
                title: '紧凑视口测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final sheetFinder = find.byKey(comicInfoChapterSheetKey);
        expect(sheetFinder, findsOneWidget);
        final compactRect = tester.getRect(sheetFinder);
        expect(compactRect.top, greaterThanOrEqualTo(24.0));
        expect(compactRect.bottom, lessThanOrEqualTo(220.0 - 16.0));
        expect(compactRect.left, greaterThanOrEqualTo(0.0));
        expect(compactRect.right, lessThanOrEqualTo(360.0));

        // Verify >= 48x48dp touch targets under Material 2 theme.
        final closeSize = tester.getSize(
          find.byKey(comicInfoChapterSheetCloseKey),
        );
        expect(closeSize.width, greaterThanOrEqualTo(48.0));
        expect(closeSize.height, greaterThanOrEqualTo(48.0));

        final downloadBtnFinder = find.byKey(
          const ValueKey('CHAPTER_DOWNLOAD_ACTION_880001'),
        );
        await pumpUntil(
          tester,
          () => downloadBtnFinder.evaluate().isNotEmpty,
          reason: 'Per-chapter download button did not appear',
        );
        final downloadSize = tester.getSize(downloadBtnFinder);
        expect(downloadSize.width, greaterThanOrEqualTo(48.0));
        expect(downloadSize.height, greaterThanOrEqualTo(48.0));

        await tester.tap(find.byKey(comicInfoChapterSheetCloseKey));
        await tester.pumpAndSettle();
        expect(sheetFinder, findsNothing);

        // Resize to narrow 220x640 viewport and verify zero horizontal overflow.
        tester.view.physicalSize = const Size(220, 640);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(sheetFinder, findsOneWidget);
        final narrowRect = tester.getRect(sheetFinder);
        expect(narrowRect.left, greaterThanOrEqualTo(0.0));
        expect(narrowRect.right, lessThanOrEqualTo(220.0));

        await tester.tap(find.byKey(comicInfoChapterSheetCloseKey));
        await tester.pumpAndSettle();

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
    'L05: chapter popover sort, filter chips, empty reset, and jump-to-last-read work locally without extra network calls',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await awaitFutureInZone<void>(
        tester,
        () => methods.saveChapterProgress(880001, 1),
        reason: 'Timed out seeding chapter 1 progress',
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await awaitFutureInZone<void>(
        tester,
        () => methods.saveChapterProgress(880300, 4),
        reason: 'Timed out seeding chapter 300 progress',
      );

      final pageRequests = <String>[];
      var chapterApiCalls = 0;
      site.setSiteHttpClient(
        buildLongSeriesClient(
          totalChapters: 300,
          pageRequests: pageRequests,
          onChapterApiCall: () => chapterApiCalls++,
        ),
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
                title: '排序筛选测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        // Initially collapsed per PRODUCT.md:14.
        expect(find.byKey(comicInfoChapterSheetKey), findsNothing);
        final apiCallsBeforeOpen = chapterApiCalls;

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();
        await pumpUntil(
          tester,
          () => find.text('上次读到：第 300 章 · 第 5 页').evaluate().isNotEmpty,
        );
        expect(find.text('第300話'), findsOneWidget);

        // Toggle sort to descending -> Chapter 300 keeps badge '300' and opens at chapterIndex 299.
        await tester.tap(find.byKey(comicInfoChapterSheetSortKey));
        await tester.pumpAndSettle();
        expect(find.text('倒序'), findsOneWidget);
        await tester.tap(find.byKey(comicInfoChapterSheetResumeKey));
        await tester.pumpAndSettle();
        expect(find.text('第300話'), findsOneWidget);
        expect(find.text('300'), findsOneWidget);

        // Filter to Unread -> hides read chapters (1 and 300), shows 298/300 count.
        await tester.tap(find.byKey(comicInfoChapterSheetFilterUnreadKey));
        await tester.pumpAndSettle();
        expect(find.text('298/300 话'), findsOneWidget);
        expect(find.text('第300話'), findsNothing);

        // Tapping resume banner while last-read chapter is filtered out clears filter and jumps to Chapter 300.
        await tester.tap(find.byKey(comicInfoChapterSheetResumeKey));
        await tester.pumpAndSettle();
        expect(find.text('300 话'), findsOneWidget);
        expect(find.text('第300話'), findsOneWidget);

        // Filter to Downloaded (none seeded) -> empty filtered state with Reset filters button.
        await tester.tap(find.byKey(comicInfoChapterSheetFilterDownloadedKey));
        await tester.pumpAndSettle();
        expect(find.text('0/300 话'), findsOneWidget);
        expect(find.text('当前筛选下暂无章节'), findsOneWidget);
        expect(
          find.byKey(comicInfoChapterSheetResetFiltersKey),
          findsOneWidget,
        );

        await tester.tap(find.byKey(comicInfoChapterSheetResetFiltersKey));
        await tester.pumpAndSettle();
        expect(find.text('300 话'), findsOneWidget);

        // Verify zero extra network calls during sort, filter, and jump.
        expect(chapterApiCalls, apiCallsBeforeOpen);

        // Opening Chapter 300 in descending mode still passes original chapterIndex 299.
        await tester.tap(find.byKey(comicInfoChapterSheetResumeKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('第300話'));
        await pumpUntil(
          tester,
          () => find.byType(ComicReaderScreen).evaluate().isNotEmpty,
        );
        final reader = tester.widget<ComicReaderScreen>(
          find.byType(ComicReaderScreen),
        );
        expect(reader.chapterIndex, 299);
        expect(reader.comic.id, 880300);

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
    'L05: multi-select mode filters covered chapters, confirms and queues exact subset, and resets on close',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // Seed chapter 1 (880001) as already downloaded (covered).
      await awaitFutureInZone<void>(tester, () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        await db.insert('downloads', <String, Object?>{
          'id': 880001,
          'host': _testHost,
          'cover': '',
          'title': '第1話',
          'status': downloads.downloadStatusSuccess,
          'cover_download': 0,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 2,
          'page_down': 2,
          'deleting': 0,
          'cover_path': '',
          'labels_json': '[]',
          'tags_json': '[]',
          'description': '',
          'created_at': now,
          'updated_at': now,
        });
      }, reason: 'Timed out seeding completed download for chapter 1');

      final queuedBatches = <List<int>>[];
      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
      );

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: ComicInfoScreen(
              const ComicSimple(
                id: 880000,
                cover: '',
                title: '多选批量下载测试',
                favouriteId: 0,
              ),
              pushToDownloadsForTest: (targets) async {
                queuedBatches.add(targets.map((c) => c.id).toList());
              },
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();
        await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('CHAPTER_DOWNLOAD_BADGE_880001'))
              .evaluate()
              .isNotEmpty,
          reason: 'Completed download badge for chapter 1 did not appear',
        );

        // Long-press Chapter 2 to enter multi-select mode.
        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880002')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(comicInfoChapterSheetSelectionBarKey),
          findsOneWidget,
        );
        expect(find.text('已选 1 话'), findsOneWidget);

        // Select Chapter 1 (covered) and Chapter 3 (uncovered).
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880001')));
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880003')));
        await tester.pumpAndSettle();
        expect(find.text('已选 3 话'), findsOneWidget);

        // Test Clear and re-select.
        await tester.tap(find.byKey(comicInfoChapterSheetClearSelectionKey));
        await tester.pumpAndSettle();
        expect(find.text('已选 0 话'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880001')));
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880002')));
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880003')));
        await tester.pumpAndSettle();

        // Tap Download selected -> confirm dialog -> queues only uncovered [880002, 880003].
        await tester.tap(find.byKey(comicInfoChapterSheetDownloadSelectedKey));
        await tester.pumpAndSettle();
        expect(find.textContaining('下载剩余 2 话'), findsOneWidget);
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();

        expect(
          queuedBatches,
          equals(<List<int>>[
            <int>[880002, 880003],
          ]),
        );
        expect(find.byKey(comicInfoChapterSheetSelectionBarKey), findsNothing);

        // Filter by Downloaded -> only seeded Chapter 1 appears with 1/300 count.
        await tester.tap(find.byKey(comicInfoChapterSheetFilterDownloadedKey));
        await tester.pumpAndSettle();
        expect(find.text('1/300 话'), findsOneWidget);
        expect(find.text('第1話'), findsOneWidget);
        expect(find.text('第2話'), findsNothing);
        await tester.tap(find.byKey(comicInfoChapterSheetFilterAllKey));
        await tester.pumpAndSettle();

        // Re-enter via toolbar Select toggle, tap Select all visible, then close -> state resets.
        await tester.tap(find.byKey(comicInfoChapterSheetSelectToggleKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(comicInfoChapterSheetSelectAllVisibleKey));
        await tester.pumpAndSettle();
        expect(find.text('已选 300 话'), findsOneWidget);

        await tester.tap(find.byKey(comicInfoChapterSheetCloseKey));
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoChapterSheetKey), findsNothing);

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoChapterSheetSelectionBarKey), findsNothing);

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
    'L05: chapter selection bar bulk mark-read, mark-unread, and mark-previous-read work in asc and desc order without polluting fetchHistory',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // Seed chapter 2 (880002) as already read at page 5 (index 4).
      await awaitFutureInZone<void>(
        tester,
        () => methods.saveChapterProgress(880002, 4),
        reason: 'Timed out seeding chapter 2 progress',
      );

      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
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
                title: '章节批量已读未读测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        // Chapter list still starts collapsed.
        expect(find.byKey(comicInfoChapterSheetKey), findsNothing);

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();
        await pumpUntil(
          tester,
          () => find.text('上次读到：第 2 章 · 第 5 页').evaluate().isNotEmpty,
          reason: 'Seeded chapter 2 progress did not load',
        );

        // Enter multi-select by long-pressing chapter 1 (880001).
        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880001')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(comicInfoChapterSheetSelectionBarKey),
          findsOneWidget,
        );

        // Chapter 1 is unread and has sourceIndex 0 -> markRead enabled,
        // markUnread disabled, markPreviousRead disabled, deleteDownloads disabled.
        expect(
          tester
              .widget<TextButton>(find.byKey(comicInfoChapterSheetMarkReadKey))
              .onPressed,
          isNotNull,
        );
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetMarkUnreadKey),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetMarkPreviousReadKey),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetDeleteSelectedKey),
              )
              .onPressed,
          isNull,
        );

        // Also select chapter 2 (already read at page 5) and chapter 3 (unread).
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880002')));
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880003')));
        await tester.pumpAndSettle();
        expect(find.text('已选 3 话'), findsOneWidget);

        // Tap 标记已读 -> marks 1 and 3 read, preserves chapter 2's lastPage=4.
        await tester.tap(find.byKey(comicInfoChapterSheetMarkReadKey));
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
          reason: 'Bulk mark-read did not complete and close selection bar',
        );
        await drainDbBarrier(tester, rounds: 2);
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880001),
          ),
          isTrue,
        );
        expect(
          await awaitFutureInZone<int>(
            tester,
            () => methods.loadViewLog(880002),
          ),
          4,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880003),
          ),
          isTrue,
        );
        // Metadata-less chapter progress must not pollute fetchHistory.
        final historyResult = await awaitFutureInZone<FetchComicResult>(
          tester,
          () => methods.fetchHistory(0),
        );
        expect(historyResult.comics, isEmpty);

        // Re-enter multi-select and select chapters 1, 2, 3 (all read) ->
        // markRead disabled, markUnread enabled.
        await tester.tap(find.byKey(comicInfoChapterSheetSelectToggleKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880001')));
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880002')));
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880003')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextButton>(find.byKey(comicInfoChapterSheetMarkReadKey))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetMarkUnreadKey),
              )
              .onPressed,
          isNotNull,
        );

        // Tap 标记未读 -> opens destructive confirmation dialog -> confirm -> clears chapters 1, 2, 3.
        await tester.tap(find.byKey(comicInfoChapterSheetMarkUnreadKey));
        await tester.pumpAndSettle();
        expect(find.text('标记 3 话为未读'), findsOneWidget);
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
          reason: 'Bulk mark-unread did not complete and close selection bar',
        );
        await drainDbBarrier(tester, rounds: 2);
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880001),
          ),
          isFalse,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880002),
          ),
          isFalse,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880003),
          ),
          isFalse,
        );

        // Toggle sort to descending (倒序) and select Chapter 3 (sourceIndex 2).
        // 标记此前已读 must mark Chapters 1 and 2 (sourceIndex < 2), not Chapters 4..10.
        await tester.tap(find.byKey(comicInfoChapterSheetSortKey));
        await tester.pumpAndSettle();
        expect(find.text('倒序'), findsOneWidget);

        await tester.tap(find.byKey(comicInfoChapterSheetSelectToggleKey));
        await tester.pumpAndSettle();

        final sheetScroll = find
            .descendant(
              of: find.byKey(comicInfoChapterSheetKey),
              matching: find.byType(Scrollable),
            )
            .first;
        final pos = tester.state<ScrollableState>(sheetScroll).position;
        for (
          var i = 0;
          i < 60 &&
              find
                  .byKey(const ValueKey('CHAPTER_ROW_880003'))
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          pos.jumpTo(pos.maxScrollExtent);
          await tester.pump();
        }
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const ValueKey('CHAPTER_ROW_880003')),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880003')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetMarkPreviousReadKey),
              )
              .onPressed,
          isNotNull,
        );

        await tester.tap(find.byKey(comicInfoChapterSheetMarkPreviousReadKey));
        await tester.pumpAndSettle();
        expect(find.text('标记此前 2 话为已读'), findsOneWidget);
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
          reason:
              'Bulk mark-previous-read did not complete and close selection bar',
        );
        await drainDbBarrier(tester, rounds: 2);

        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880001),
          ),
          isTrue,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880002),
          ),
          isTrue,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880003),
          ),
          isFalse,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880004),
          ),
          isFalse,
        );

        // Drain defaultToast overlay timer before unmounting.
        await tester.pump(const Duration(seconds: 5));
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
    'L05: chapter selection bar bulk delete-downloads confirms, cancels cleanly, and deletes only selected downloaded chapters',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // Seed chapter 1 (completed), chapter 2 (paused), chapter 4 (completed),
      // plus an unrelated download row (999999) to ensure scoped lookup.
      await awaitFutureInZone<void>(tester, () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        Future<void> seedDownload(int id, int status) {
          return db.insert('downloads', <String, Object?>{
            'id': id,
            'host': _testHost,
            'cover': '',
            'title': 'Comic $id',
            'status': status,
            'cover_download': 0,
            'fetched_info': 1,
            'fetch_page': 1,
            'page_count': 2,
            'page_down': status == downloads.downloadStatusSuccess ? 2 : 0,
            'deleting': 0,
            'cover_path': '',
            'labels_json': '[]',
            'tags_json': '[]',
            'description': '',
            'created_at': now,
            'updated_at': now,
          });
        }

        await seedDownload(880001, downloads.downloadStatusSuccess);
        await seedDownload(880002, downloads.downloadStatusPaused);
        await seedDownload(880004, downloads.downloadStatusSuccess);
        await seedDownload(999999, downloads.downloadStatusSuccess);
      }, reason: 'Timed out seeding downloads');

      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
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
                title: '章节批量删除下载测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();
        await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('CHAPTER_DOWNLOAD_BADGE_880001'))
              .evaluate()
              .isNotEmpty,
          reason: 'Completed download badge for chapter 1 did not appear',
        );

        // Long-press chapter 3 (not downloaded) -> deleteDownloads disabled.
        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880003')),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetDeleteSelectedKey),
              )
              .onPressed,
          isNull,
        );

        // Also select chapter 1 (completed) and chapter 2 (paused) ->
        // deleteDownloads enabled with 2 deletable chapters.
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880001')));
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880002')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetDeleteSelectedKey),
              )
              .onPressed,
          isNotNull,
        );

        // Tap 删除下载 -> cancel -> nothing deleted and selection preserved.
        await tester.tap(find.byKey(comicInfoChapterSheetDeleteSelectedKey));
        await tester.pumpAndSettle();
        expect(find.textContaining('2 话本地下载'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(comicInfoChapterSheetSelectionBarKey),
          findsOneWidget,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasDownload(880001),
          ),
          isTrue,
        );

        // Tap 删除下载 again -> confirm -> deletes 880001 and 880002, keeps 880004 and 999999.
        await tester.tap(find.byKey(comicInfoChapterSheetDeleteSelectedKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
          reason:
              'Bulk delete-downloads did not complete and close selection bar',
        );
        await drainDbBarrier(tester, rounds: 2);
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasDownload(880001),
          ),
          isFalse,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasDownload(880002),
          ),
          isFalse,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasDownload(880004),
          ),
          isTrue,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasDownload(999999),
          ),
          isTrue,
        );

        await tester.pump(const Duration(seconds: 5));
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
    'L05: bulk mark-unread shows destructive confirmation with exact read count and cancels cleanly without clearing history',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // Seed chapters 1 and 2 as read; chapter 3 stays unread.
      await awaitFutureInZone<void>(tester, () async {
        await methods.saveChapterProgress(880001, 2);
        await methods.saveChapterProgress(880002, 5);
      }, reason: 'Timed out seeding chapter view logs');

      final clearedIds = <int>[];
      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
      );

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: ComicInfoScreen(
              const ComicSimple(
                id: 880000,
                cover: '',
                title: '章节标记未读确认测试',
                favouriteId: 0,
              ),
              clearHistoryByIdForTest: (id) async {
                clearedIds.add(id);
                await methods.clearHistoryById(id);
              },
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();
        await pumpUntil(
          tester,
          () => find.text('上次读到：第 2 章 · 第 6 页').evaluate().isNotEmpty,
          reason: 'Seeded chapter 2 progress did not load',
        );

        // Select chapters 1 (read), 2 (read), and 3 (unread) -> 2 read targets.
        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880001')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880002')));
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880003')));
        await tester.pumpAndSettle();
        expect(find.text('已选 3 话'), findsOneWidget);

        // Tap 标记未读 -> destructive confirmation dialog names 2 read chapters.
        await tester.tap(find.byKey(comicInfoChapterSheetMarkUnreadKey));
        await tester.pumpAndSettle();
        expect(find.text('标记 2 话为未读'), findsOneWidget);
        expect(
          find.text('确定清除已选中的 2 话本地阅读历史与阅读进度吗？仅清除阅读记录，不会删除本地下载或收藏。'),
          findsOneWidget,
        );
        final confirmButton = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, '确定'),
        );
        final expectedErrorColor = Theme.of(
          tester.element(find.widgetWithText(FilledButton, '确定')),
        ).colorScheme.error;
        expect(
          confirmButton.style?.backgroundColor?.resolve(<WidgetState>{}),
          expectedErrorColor,
        );

        // Cancel -> zero clearHistoryById calls, selection & history preserved.
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(clearedIds, isEmpty);
        expect(
          find.byKey(comicInfoChapterSheetSelectionBarKey),
          findsOneWidget,
        );
        expect(find.text('已选 3 话'), findsOneWidget);
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880001),
          ),
          isTrue,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880002),
          ),
          isTrue,
        );

        // Confirm -> clears only the 2 read chapters.
        await tester.tap(find.byKey(comicInfoChapterSheetMarkUnreadKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
          reason: 'Confirmed bulk mark-unread did not complete',
        );
        await drainDbBarrier(tester, rounds: 2);
        expect(clearedIds, <int>[880001, 880002]);
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880001),
          ),
          isFalse,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880002),
          ),
          isFalse,
        );

        await tester.pump(const Duration(seconds: 5));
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
    'L05: canMarkPreviousRead disables when all earlier chapters are read and mark-previous-read confirms or cancels cleanly',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      // Seed chapters 1 and 2 as already read; chapters 3 and 4 remain unread.
      await awaitFutureInZone<void>(tester, () async {
        await methods.saveChapterProgress(880001, 1);
        await methods.saveChapterProgress(880002, 3);
      }, reason: 'Timed out seeding earlier chapters');

      final savedIds = <int>[];
      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
      );

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: ComicInfoScreen(
              const ComicSimple(
                id: 880000,
                cover: '',
                title: '章节此前已读门禁与确认测试',
                favouriteId: 0,
              ),
              saveChapterProgressForTest: (id, initRank) async {
                savedIds.add(id);
                await methods.saveChapterProgress(id, initRank);
              },
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();
        await pumpUntil(
          tester,
          () => find.text('上次读到：第 2 章 · 第 4 页').evaluate().isNotEmpty,
          reason: 'Seeded chapter 2 progress did not load',
        );

        // Select chapter 1 (minSelectedIndex == 0) -> disabled.
        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880001')),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetMarkPreviousReadKey),
              )
              .onPressed,
          isNull,
        );

        // Clear and select chapter 3 (minSelectedIndex == 2, chapters 1 & 2 already read) -> disabled.
        await tester.tap(find.byKey(comicInfoChapterSheetClearSelectionKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880003')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetMarkPreviousReadKey),
              )
              .onPressed,
          isNull,
        );

        // Clear and select chapter 4 (minSelectedIndex == 3, chapter 3 is unread) -> enabled.
        await tester.tap(find.byKey(comicInfoChapterSheetClearSelectionKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880004')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetMarkPreviousReadKey),
              )
              .onPressed,
          isNotNull,
        );

        // Tap 标记此前已读 -> dialog names exact count (1 unread earlier chapter).
        await tester.tap(find.byKey(comicInfoChapterSheetMarkPreviousReadKey));
        await tester.pumpAndSettle();
        expect(find.text('标记此前 1 话为已读'), findsOneWidget);
        expect(find.text('确定将此前的 1 话未读章节标记为已读吗？'), findsOneWidget);

        // Cancel -> zero saveChapterProgress calls, selection preserved.
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(savedIds, isEmpty);
        expect(
          find.byKey(comicInfoChapterSheetSelectionBarKey),
          findsOneWidget,
        );
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880003),
          ),
          isFalse,
        );

        // Confirm -> marks only chapter 3 read.
        await tester.tap(find.byKey(comicInfoChapterSheetMarkPreviousReadKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
          reason: 'Confirmed mark-previous-read did not complete',
        );
        await drainDbBarrier(tester, rounds: 2);
        expect(savedIds, <int>[880003]);
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasViewLog(880003),
          ),
          isTrue,
        );

        await tester.pump(const Duration(seconds: 5));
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
    'L05: bulk mark-read, mark-unread, and mark-previous-read show inline spinner, determinate progress bar, live count, and disabled controls while running',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final saveGates = <int, Completer<void>>{};
      final clearGates = <int, Completer<void>>{};
      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
      );

      void expectAllSelectionControlsDisabled() {
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetSelectAllVisibleKey),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetClearSelectionKey),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(find.byKey(comicInfoChapterSheetMarkReadKey))
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetMarkUnreadKey),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetMarkPreviousReadKey),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetDownloadSelectedKey),
              )
              .onPressed,
          isNull,
        );
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetDeleteSelectedKey),
              )
              .onPressed,
          isNull,
        );
      }

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: ComicInfoScreen(
              const ComicSimple(
                id: 880000,
                cover: '',
                title: '章节批量进度条测试',
                favouriteId: 0,
              ),
              saveChapterProgressForTest: (id, initRank) async {
                final gate = saveGates[id];
                if (gate != null) {
                  await gate.future;
                }
                await methods.saveChapterProgress(id, initRank);
              },
              clearHistoryByIdForTest: (id) async {
                final gate = clearGates[id];
                if (gate != null) {
                  await gate.future;
                }
                await methods.clearHistoryById(id);
              },
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();

        // 1. Bulk mark-read progress (2 chapters: 880001, 880002).
        saveGates[880001] = Completer<void>();
        saveGates[880002] = Completer<void>();

        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880001')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880002')));
        await tester.pumpAndSettle();
        expect(find.byKey(comicInfoChapterSheetBulkProgressKey), findsNothing);

        await tester.tap(find.byKey(comicInfoChapterSheetMarkReadKey));
        await tester.pump();

        expect(
          find.byKey(comicInfoChapterSheetBulkProgressKey),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(comicInfoChapterSheetBulkProgressKey),
            matching: find.byType(CircularProgressIndicator),
          ),
          findsOneWidget,
        );
        expect(find.text('正在标记已读 (0/2)…'), findsOneWidget);
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byKey(comicInfoChapterSheetBulkProgressBarKey),
              )
              .value,
          closeTo(0.0, 0.001),
        );
        expectAllSelectionControlsDisabled();

        // Complete first chapter -> 1/2.
        saveGates[880001]!.complete();
        await pumpUntil(
          tester,
          () => find.text('正在标记已读 (1/2)…').evaluate().isNotEmpty,
          reason: 'Mark-read progress did not advance to 1/2',
        );
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byKey(comicInfoChapterSheetBulkProgressBarKey),
              )
              .value,
          closeTo(0.5, 0.001),
        );
        expectAllSelectionControlsDisabled();

        // Complete second chapter -> finishes and closes selection bar.
        saveGates[880002]!.complete();
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
          reason: 'Mark-read did not finish',
        );
        saveGates.clear();

        // 2. Bulk mark-unread progress (2 chapters: 880001, 880002).
        clearGates[880001] = Completer<void>();
        clearGates[880002] = Completer<void>();

        await tester.tap(find.byKey(comicInfoChapterSheetSelectToggleKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880001')));
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880002')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(comicInfoChapterSheetMarkUnreadKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(comicInfoChapterSheetBulkProgressKey),
          findsOneWidget,
        );
        expect(find.text('正在标记未读 (0/2)…'), findsOneWidget);
        expectAllSelectionControlsDisabled();

        clearGates[880001]!.complete();
        await pumpUntil(
          tester,
          () => find.text('正在标记未读 (1/2)…').evaluate().isNotEmpty,
          reason: 'Mark-unread progress did not advance to 1/2',
        );
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byKey(comicInfoChapterSheetBulkProgressBarKey),
              )
              .value,
          closeTo(0.5, 0.001),
        );

        clearGates[880002]!.complete();
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
          reason: 'Mark-unread did not finish',
        );
        clearGates.clear();

        // 3. Bulk mark-previous-read progress (select chapter 3 -> 2 earlier unread chapters).
        saveGates[880001] = Completer<void>();
        saveGates[880002] = Completer<void>();

        await tester.tap(find.byKey(comicInfoChapterSheetSelectToggleKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880003')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(comicInfoChapterSheetMarkPreviousReadKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(comicInfoChapterSheetBulkProgressKey),
          findsOneWidget,
        );
        expect(find.text('正在标记此前已读 (0/2)…'), findsOneWidget);
        expectAllSelectionControlsDisabled();

        saveGates[880001]!.complete();
        await pumpUntil(
          tester,
          () => find.text('正在标记此前已读 (1/2)…').evaluate().isNotEmpty,
          reason: 'Mark-previous-read progress did not advance to 1/2',
        );
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.byKey(comicInfoChapterSheetBulkProgressBarKey),
              )
              .value,
          closeTo(0.5, 0.001),
        );

        saveGates[880002]!.complete();
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
          reason: 'Mark-previous-read did not finish',
        );
        saveGates.clear();

        await tester.pump(const Duration(seconds: 5));
        await unmountAndDrain(tester);
        drained = true;
        expect(tester.takeException(), isNull);
        expect(offlineGuard.blockedRequests, 0);
      } finally {
        for (final gate in saveGates.values) {
          if (!gate.isCompleted) gate.complete();
        }
        for (final gate in clearGates.values) {
          if (!gate.isCompleted) gate.complete();
        }
        if (!drained) {
          await drainDbBarrier(tester, rounds: 2);
        }
      }
    },
  );

  testWidgets(
    'L05: multi-select download failure surfaces error toast, keeps selection, and clears busy state for retry',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final queuedBatches = <List<int>>[];
      var failFirst = true;
      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
      );

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: ComicInfoScreen(
              const ComicSimple(
                id: 880000,
                cover: '',
                title: '多选下载失败恢复测试',
                favouriteId: 0,
              ),
              pushToDownloadsForTest: (targets) async {
                if (failFirst) {
                  failFirst = false;
                  throw StateError('Simulated enqueue failure');
                }
                queuedBatches.add(targets.map((c) => c.id).toList());
              },
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();

        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880001')),
        );
        await tester.pumpAndSettle();
        await pumpUntil(
          tester,
          () =>
              tester
                  .widget<TextButton>(
                    find.byKey(comicInfoChapterSheetDownloadSelectedKey),
                  )
                  .onPressed !=
              null,
          reason: 'Download selected button did not become enabled',
        );

        // First attempt fails -> error feedback shown, selection bar stays open, busy cleared.
        await tester.tap(find.byKey(comicInfoChapterSheetDownloadSelectedKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();

        expect(find.text('加入下载队列失败，请稍后重试'), findsOneWidget);
        expect(
          find.byKey(comicInfoChapterSheetSelectionBarKey),
          findsOneWidget,
        );
        expect(queuedBatches, isEmpty);

        // Retry succeeds -> proves _downloadBusy and _enqueuingDownload were reset.
        await tester.tap(find.byKey(comicInfoChapterSheetDownloadSelectedKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();

        expect(
          queuedBatches,
          equals(<List<int>>[
            <int>[880001],
          ]),
        );
        expect(find.byKey(comicInfoChapterSheetSelectionBarKey), findsNothing);

        await tester.pump(const Duration(seconds: 5));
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
    'L05: bulk delete-downloads cancels with stale-scope feedback on host switch and clears busy state',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await awaitFutureInZone<void>(tester, () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        await db.insert('downloads', <String, Object?>{
          'id': 880001,
          'host': _testHost,
          'cover': '',
          'title': 'Comic 880001',
          'status': downloads.downloadStatusSuccess,
          'cover_download': 0,
          'fetched_info': 1,
          'fetch_page': 1,
          'page_count': 2,
          'page_down': 2,
          'deleting': 0,
          'cover_path': '',
          'labels_json': '[]',
          'tags_json': '[]',
          'description': '',
          'created_at': now,
          'updated_at': now,
        });
      }, reason: 'Timed out seeding download');

      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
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
                title: '批量删除分流切换取消测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();
        await pumpUntil(
          tester,
          () => find
              .byKey(const ValueKey('CHAPTER_DOWNLOAD_BADGE_880001'))
              .evaluate()
              .isNotEmpty,
          reason: 'Completed download badge for chapter 1 did not appear',
        );

        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880001')),
        );
        await tester.pumpAndSettle();

        // Trigger bulk delete confirm dialog, then switch host before confirming.
        await tester.tap(find.byKey(comicInfoChapterSheetDeleteSelectedKey));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);

        await awaitFutureInZone<bool>(
          tester,
          () => host_config.applyHostSelection(
            'https://mirror2.example.test',
            isCustom: true,
          ),
          reason: 'Timed out switching host',
        );
        await tester.pump();

        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();

        expect(find.text('分流已切换，已取消本次删除'), findsOneWidget);
        expect(
          await awaitFutureInZone<bool>(
            tester,
            () => methods.hasDownload(880001),
          ),
          isTrue,
        );
        // Delete button remains enabled, confirming _downloadBusy was reset.
        expect(
          tester
              .widget<TextButton>(
                find.byKey(comicInfoChapterSheetDeleteSelectedKey),
              )
              .onPressed,
          isNotNull,
        );

        await tester.pump(const Duration(seconds: 5));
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
    'L05: bulk mark-read surfaces error feedback and clears busy state when storage write fails',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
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
                title: '批量已读异常恢复测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();
        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880001')),
        );
        await tester.pumpAndSettle();

        // Close storage so methods.saveChapterProgress throws, exercising error toast + finally cleanup.
        await awaitFutureInZone<void>(
          tester,
          () => closeStorage(),
          reason: 'Timed out closing storage',
        );
        await tester.tap(find.byKey(comicInfoChapterSheetMarkReadKey));
        await tester.pumpAndSettle();

        expect(find.text('更新阅读状态失败，请稍后重试'), findsOneWidget);
        expect(
          tester
              .widget<TextButton>(find.byKey(comicInfoChapterSheetMarkReadKey))
              .onPressed,
          isNotNull,
        );

        await tester.pump(const Duration(seconds: 5));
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
    'L06: bulk mark-read, mark-unread, and mark-previous-read route through batched history APIs with single historyChanges broadcast per action',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
      );

      var historyChangeEvents = 0;
      final sub = history.historyChanges.listen((_) {
        historyChangeEvents++;
      });
      addTearDown(sub.cancel);

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: const ComicInfoScreen(
              ComicSimple(
                id: 880000,
                cover: '',
                title: '批量章节历史合批测试',
                favouriteId: 0,
              ),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();

        // 1. Bulk mark-read on 3 chapters (880001, 880002, 880003) without per-item hooks.
        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880001')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880002')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880003')));
        await tester.pump();

        historyChangeEvents = 0;
        await tester.tap(find.byKey(comicInfoChapterSheetMarkReadKey));
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
        );

        expect(historyChangeEvents, 1);
        final afterMarkRead = await awaitFutureInZone<Map<String, bool>>(
          tester,
          () => methods.hasViewLogs(const <int>[880001, 880002, 880003]),
        );
        expect(afterMarkRead['880001'], isTrue);
        expect(afterMarkRead['880002'], isTrue);
        expect(afterMarkRead['880003'], isTrue);

        // 2. Bulk mark-unread on 3 chapters (880001, 880002, 880003).
        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880001')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880002')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880003')));
        await tester.pump();

        historyChangeEvents = 0;
        await tester.tap(find.byKey(comicInfoChapterSheetMarkUnreadKey));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
        );

        expect(historyChangeEvents, 1);
        final afterMarkUnread = await awaitFutureInZone<Map<String, bool>>(
          tester,
          () => methods.hasViewLogs(const <int>[880001, 880002, 880003]),
        );
        expect(afterMarkUnread['880001'], isFalse);
        expect(afterMarkUnread['880002'], isFalse);
        expect(afterMarkUnread['880003'], isFalse);

        // 3. Bulk mark-previous-read from chapter 4 (marks 880001, 880002, 880003 as read).
        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880004')),
        );
        await tester.pumpAndSettle();

        historyChangeEvents = 0;
        await tester.tap(find.byKey(comicInfoChapterSheetMarkPreviousReadKey));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
        );

        expect(historyChangeEvents, 1);
        final afterMarkPrevious = await awaitFutureInZone<Map<String, bool>>(
          tester,
          () =>
              methods.hasViewLogs(const <int>[880001, 880002, 880003, 880004]),
        );
        expect(afterMarkPrevious['880001'], isTrue);
        expect(afterMarkPrevious['880002'], isTrue);
        expect(afterMarkPrevious['880003'], isTrue);
        expect(afterMarkPrevious['880004'], isFalse);

        await tester.pump(const Duration(seconds: 5));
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
    'L07: saveChapterProgressBatchForTest and clearHistoryByIdsForTest hooks are invoked once per bulk action',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      site.setSiteHttpClient(
        buildLongSeriesClient(totalChapters: 300, pageRequests: <String>[]),
      );

      final savedBatches = <List<int>>[];
      final clearedBatches = <List<int>>[];

      var drained = false;
      try {
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: <NavigatorObserver>[routeObserver],
            home: ComicInfoScreen(
              const ComicSimple(
                id: 880000,
                cover: '',
                title: '批量钩子测试',
                favouriteId: 0,
              ),
              saveChapterProgressBatchForTest: (ids, initRank) async {
                savedBatches.add(ids.toList(growable: false));
                await methods.saveChapterProgressBatch(ids, initRank);
              },
              clearHistoryByIdsForTest: (ids) async {
                clearedBatches.add(ids.toList(growable: false));
                await methods.clearHistoryByIds(ids);
              },
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(comicInfoDirectoryButtonKey).evaluate().isNotEmpty,
        );

        await tester.tap(find.byKey(comicInfoDirectoryButtonKey));
        await tester.pumpAndSettle();

        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880001')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880002')));
        await tester.pump();

        await tester.tap(find.byKey(comicInfoChapterSheetMarkReadKey));
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
        );
        expect(savedBatches, <List<int>>[
          <int>[880001, 880002],
        ]);

        await tester.longPress(
          find.byKey(const ValueKey('CHAPTER_ROW_880001')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('CHAPTER_ROW_880002')));
        await tester.pump();

        await tester.tap(find.byKey(comicInfoChapterSheetMarkUnreadKey));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确定'));
        await pumpUntil(
          tester,
          () => find
              .byKey(comicInfoChapterSheetSelectionBarKey)
              .evaluate()
              .isEmpty,
        );
        expect(clearedBatches, <List<int>>[
          <int>[880001, 880002],
        ]);

        await tester.pump(const Duration(seconds: 5));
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
