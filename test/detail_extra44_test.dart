import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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
import 'package:wnacg/lab/comments/comments_sheet.dart';
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/comic_detail_overview.dart';
import 'package:wnacg/screens/components/comic_detail_tags.dart';
import 'package:wnacg/screens/components/detail_preview.dart';

const String _testHost = 'https://mirror.example.test';

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

String _standalonePreviewHtml(int aid) => '''
<!doctype html><html><body>
<div class="uwconn">
  <label>分類：同人誌</label>
  <label>頁數：6P</label>
  <a class="tagshow" href="/albums-index-tag-fixture.html">测试标签</a>
  <p>簡介：合成详情简介</p>
</div>
<div class="uwuinfo"><a href="/albums-user-uid-42.html">合成上传者</a></div>
<div class="uwthumb"><img src="https://img5.wnimg2.cfd/data/$aid/cover.webp" /></div>
<div class="gallary_wrap"><ul class="cc">
${List<int>.generate(6, (i) => i + 1).map((page) => '''
  <li class="gallary_item">
    <div class="pic_box"><a href="/photos-view-id-${aid * 10 + page}.html">
      <img src="https://img5.wnimg2.cfd/data/$aid/0$page.webp" />
    </a></div>
  </li>
''').join()}
</ul></div>
</body></html>
''';

String _seriesDetailHtml({
  required int seriesId,
  required List<({int id, String title})> chapters,
  List<String> extraLabels = const <String>[],
  List<String> tags = const <String>['测试标签'],
}) {
  final links = chapters
      .map(
        (c) => '<a class="sr_item" href="/photos-index-aid-${c.id}.html">'
            '${c.title}</a>',
      )
      .join();
  final extraLabelHtml =
      extraLabels.map((label) => '<label>$label</label>').join();
  final tagHtml = tags
      .map(
        (tag) =>
            '<a class="tagshow" href="/albums-index-tag-fixture.html">$tag</a>',
      )
      .join();
  return '''
<!doctype html><html><body>
  <div class="asTB">
    <div class="asTBcell uwconn">
      <label>分類：同人誌</label>
      <label>章節：${chapters.length} 話</label>
      $extraLabelHtml
      $tagHtml
      <p>簡介：合成合集简介</p>
    </div>
    <div class="asTBcell uwuinfo"><p>Uploader</p></div>
  </div>
  <div class="cc filter sr_filter" id="sr_pub" data-order="asc" data-mode="list" data-aid="$seriesId" data-page="1" data-total="${chapters.length}" data-per="12" data-pageurl="/photos-index-aid-$seriesId-page-%5B%23page%23%5D.html"></div>
  <div class="sr_compact">$links</div>
  <div class="bot_toolbar cc">
    <div class="f_left paginator"><span class="thispage">1</span></div>
  </div>
</body></html>
''';
}

const String _chapterDetailHtml = '''
<!doctype html><html><body>
  <div class="asTB">
    <div class="asTBcell uwconn"><label>頁數：2P</label></div>
    <div class="asTBcell uwuinfo"><p>Uploader</p></div>
  </div>
</body></html>
''';

const String _commentPageHtml = '''
<!doctype html><html><body>
  <div id="bodywrap"><div id="plWrap">
    <div class="cmHead">發表評論</div>
    <div class="cmListHd"><span class="cmListTit">全部評論 (1)</span></div>
    <div id="plList">
      <div class="plItem" data-id="44">
        <div class="plBody">
          <div class="plHead"><span class="plName">合成读者</span></div>
          <div class="plText">合成评论正文</div>
        </div>
      </div>
    </div>
  </div></div>
</body></html>
''';

class _OfflineGuardHttpOverrides extends HttpOverrides {
  int blockedRequests = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    blockedRequests++;
    throw const SocketException('Network access is forbidden in detail extra tests.');
  }
}

class _MemoryShelfKvStore implements ShelfKvStore {
  final Map<String, String> data = <String, String>{};

  @override
  Future<String> read(String key) async => data[key] ?? '';

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }
}

ShelfLaterController _newLaterController() {
  return ShelfLaterController(
    store: ShelfMarkerStore(
      kv: _MemoryShelfKvStore(),
      nowMs: () => 1734200000000,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final offlineGuard = _OfflineGuardHttpOverrides();
  HttpOverrides? previousHttpOverrides;

  Directory createTempDirSync(String prefix) {
    final dir = Directory.systemTemp.createTempSync('wnacg_detail_extra44_$prefix');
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

  Future<void> unmountAndFlush(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 6; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  Finder detailScrollable() => find
      .descendant(
        of: find.descendant(
          of: find.byType(ComicInfoScreen),
          matching: find.byType(CustomScrollView),
        ),
        matching: find.byType(Scrollable),
      )
      .first;

  setUp(() async {
    offlineGuard.blockedRequests = 0;
    resetComicTranslationStatusMemoryCache();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () => throw const SocketException('Offline image'),
    );
    downloads.resetDownloadManagerConfig();
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = offlineGuard;
    final root = createTempDirSync('setup_');
    await initStorage(root: root.path);
    await initAllConfigs();
  });

  tearDown(() async {
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    resetComicTranslationStatusMemoryCache();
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
    expect(offlineGuard.blockedRequests, 0);
  });

  testWidgets(
    'narrow detail keeps one compact action row below cover above tags and first preview with visible labels and local later toggle',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const aid = 94044;
      const detailPath = '/photos-index-aid-$aid.html';
      final requestPaths = <String>[];
      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.origin, _testHost);
          requestPaths.add(request.url.path);
          if (request.url.path == detailPath) {
            return _utf8Html(_standalonePreviewHtml(aid));
          }
          throw StateError('Unexpected fixture path: ${request.url.path}');
        }),
      );

      final laterController = _newLaterController();
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: ComicInfoScreen(
            const ComicSimple(
              id: aid,
              cover: 'https://img5.wnimg2.cfd/data/94044/cover.webp',
              title: '详情次级操作测试',
              favouriteId: 0,
            ),
            laterControllerForTest: laterController,
          ),
        ),
      );

      final actions = find.byKey(comicInfoQuickActionsKey);
      final grid = find.byKey(detailPreviewGridKey);
      await pumpUntil(
        tester,
        () =>
            actions.evaluate().isNotEmpty &&
            grid.evaluate().isNotEmpty &&
            find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty,
        reason: 'Detail did not finish loading with preview and actions',
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));

      expect(tester.takeException(), isNull);
      expect(find.byKey(comicInfoCoverTapKey).hitTestable(), findsOneWidget);
      expect(find.text('测试标签'), findsOneWidget);
      expect(grid, findsOneWidget);
      expect(
        find.byKey(ValueKey<String>('DETAIL_PREVIEW_TILE_${aid * 10 + 1}')),
        findsOneWidget,
      );
      expect(actions, findsOneWidget);
      expect(find.text('评论'), findsOneWidget);
      expect(find.text('稍后再看'), findsOneWidget);
      expect(find.text('已稍后再看'), findsNothing);
      expect(find.byKey(const Key('FAVOURITE_BUTTON')), findsOneWidget);
      expect(
        find.byKey(comicInfoLaterButtonKey).hitTestable(),
        findsOneWidget,
      );
      expect(
        find.byKey(comicInfoCommentsButtonKey).hitTestable(),
        findsOneWidget,
      );
      expect(find.text('测试标签').hitTestable(), findsOneWidget);
      expect(
        find
            .byKey(ValueKey<String>('DETAIL_PREVIEW_TILE_${aid * 10 + 1}'))
            .hitTestable(),
        findsOneWidget,
      );

      // Sliver order proves the action row sits directly below the header
      // cover/title and above tags, with tags followed by the first preview.
      final scrollView = tester.widget<CustomScrollView>(
        find
            .descendant(
              of: find.byType(ComicInfoScreen),
              matching: find.byType(CustomScrollView),
            )
            .first,
      );
      final slivers = scrollView.slivers;
      final headerIndex = slivers.indexWhere(
        (Widget sliver) =>
            sliver.key == const ValueKey<String>('detail-header'),
      );
      final tagIndex = slivers.indexWhere(
        (Widget sliver) => sliver is ComicDetailTagSliver,
      );
      final previewIndex = slivers.indexWhere(
        (Widget sliver) =>
            sliver is SliverToBoxAdapter && sliver.child is DetailPreview,
      );
      final actionIndex = slivers.indexWhere((Widget sliver) {
        final key = sliver.key;
        return key is ValueKey<String> &&
            key.value.startsWith('secondary-actions-');
      });
      expect(headerIndex, greaterThanOrEqualTo(0));
      expect(actionIndex, greaterThanOrEqualTo(headerIndex + 1));
      expect(tagIndex, greaterThanOrEqualTo(0));
      expect(tagIndex, greaterThan(actionIndex));
      expect(previewIndex, tagIndex + 1);

      // Passive mount only reads the detail: no comment request and no extra
      // network before an explicit tap.
      expect(requestPaths, <String>[detailPath]);
      expect(find.byKey(comicCommentsSheetKey), findsNothing);
      expect(laterController.isLaterSync(aid), isFalse);

      await tester.ensureVisible(find.byKey(comicInfoLaterButtonKey));
      await tester.pump();
      await tester.tap(find.byKey(comicInfoLaterButtonKey));
      await tester.pumpAndSettle();
      expect(laterController.isLaterSync(aid), isTrue);
      expect(find.text('已稍后再看'), findsOneWidget);
      expect(find.text('已加入稍后再看'), findsOneWidget);

      // Let the first SnackBar expire so it cannot cover the toggle row.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text('已加入稍后再看'), findsNothing);

      // The visible label is also a real toggle target.
      await tester.ensureVisible(find.text('已稍后再看'));
      await tester.pump();
      await tester.tap(find.text('已稍后再看'));
      await tester.pumpAndSettle();
      expect(laterController.isLaterSync(aid), isFalse);
      expect(find.text('稍后再看'), findsOneWidget);
      expect(find.text('已移出稍后再看'), findsOneWidget);
      expect(requestPaths, <String>[detailPath]);
      expect(tester.takeException(), isNull);

      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'comment entry opens read-only sheet only on tap with real series work id and keeps reply entry available',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const seriesId = 95044;
      const ch1Id = 95045;
      const ch2Id = 95046;
      const seriesPath = '/photos-index-aid-$seriesId.html';
      const commentPath = '/comment-index-aid-$seriesId.html';
      final sitePaths = <String>[];
      final commentRequests = <String>[];

      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.origin, _testHost);
          sitePaths.add(request.url.path);
          if (request.url.path == seriesPath) {
            return _utf8Html(
              _seriesDetailHtml(
                seriesId: seriesId,
                chapters: const <({int id, String title})>[
                  (id: ch1Id, title: '第 1 话'),
                  (id: ch2Id, title: '第 2 话'),
                ],
              ),
            );
          }
          if (request.url.path == '/photos-index-aid-$ch1Id.html') {
            return _utf8Html(_chapterDetailHtml);
          }
          if (request.url.path.startsWith('/comment-index-')) {
            commentRequests.add(request.url.path);
            if (request.url.path == commentPath) {
              return _utf8Html(_commentPageHtml);
            }
            return _utf8Html('not found', statusCode: 404);
          }
          throw StateError('Unexpected fixture path: ${request.url.path}');
        }),
      );

      final laterController = _newLaterController();
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: ComicInfoScreen(
            const ComicSimple(
              id: seriesId,
              cover: 'https://img5.wnimg2.cfd/data/95044/cover.webp',
              title: '合集评论入口测试',
              favouriteId: 0,
            ),
            laterControllerForTest: laterController,
          ),
        ),
      );

      await pumpUntil(
        tester,
        () =>
            find.byKey(comicInfoQuickActionsKey).evaluate().isNotEmpty &&
            find.byKey(comicInfoCommentsButtonKey).evaluate().isNotEmpty &&
            find.text('评论').evaluate().isNotEmpty,
        reason: 'Series detail did not render secondary actions',
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));

      expect(commentRequests, isEmpty);
      expect(find.byKey(comicCommentsSheetKey), findsNothing);
      expect(find.byType(ComicCommentsSheet), findsNothing);

      final commentsButton = find.byKey(comicInfoCommentsButtonKey);
      await tester.scrollUntilVisible(
        commentsButton,
        120,
        scrollable: detailScrollable(),
      );
      await tester.pump();
      await tester.tap(commentsButton);
      await pumpUntil(
        tester,
        () => find.byKey(comicCommentsSheetKey).evaluate().isNotEmpty,
        reason: 'Tapping comments did not open the sheet',
      );
      await pumpUntil(
        tester,
        () => find.text('合成评论正文').evaluate().isNotEmpty,
        reason: 'Comments sheet did not render fetched synthetic comment',
      );

      // The entry uses the parent work id, not the first chapter id.
      expect(commentRequests, <String>[commentPath]);
      expect(
        sitePaths.where((path) => path.startsWith('/comment-index-')).toList(),
        <String>[commentPath],
      );
      final sheet = tester.widget<ComicCommentsSheet>(
        find.byType(ComicCommentsSheet),
      );
      expect(sheet.comicId, seriesId);
      expect(sheet.showOfficialCommentEntry, isTrue);
      expect(find.text('合成评论正文'), findsOneWidget);
      expect(find.text('只读'), findsOneWidget);
      expect(find.byKey(comicCommentsOfficialEntryKey), findsOneWidget);
      expect(find.text('发表 / 回复'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(comicCommentsCloseButtonKey));
      await pumpUntil(
        tester,
        () => find.byKey(comicCommentsSheetKey).evaluate().isEmpty,
        reason: 'Closing comments sheet did not dispose it',
      );
      expect(commentRequests, <String>[commentPath]);

      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'detail comments center under the bottom reading-button band stays hit-testable and never opens the reader or writes history',
    (tester) async {
      const screenSize = Size(360, 800);
      tester.view.physicalSize = screenSize;
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
      addTearDown(tester.view.reset);

      const seriesId = 96044;
      const ch1Id = 96045;
      const ch2Id = 96046;
      const seriesPath = '/photos-index-aid-$seriesId.html';
      const ch1DetailPath = '/photos-index-aid-$ch1Id.html';
      const commentPath = '/comment-index-aid-$seriesId.html';
      final sitePaths = <String>[];
      final commentRequests = <String>[];

      // Controlled synthetic metadata/tags make this public series detail tall
      // enough that its comments row starts below the bottom reading band at
      // rest, so a nonzero legal scroll can place its center in the band. The
      // count stays small enough that the actions row remains in the sliver
      // cache at the top instead of requiring a far-offscreen build.
      final extraLabels = <String>[
        for (var i = 0; i < 20; i++)
          '备注${String.fromCharCode(0x7532 + i)}：'
              '合成信息${String.fromCharCode(0x7532 + i)}',
      ];
      final tags = <String>[
        for (var i = 0; i < 15; i++)
          '标签${String.fromCharCode(0x7532 + i)}号',
      ];

      site.setSiteHttpClient(
        MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.origin, _testHost);
          sitePaths.add(request.url.path);
          if (request.url.path == seriesPath) {
            return _utf8Html(
              _seriesDetailHtml(
                seriesId: seriesId,
                chapters: const <({int id, String title})>[
                  (id: ch1Id, title: '第 1 话'),
                  (id: ch2Id, title: '第 2 话'),
                ],
                extraLabels: extraLabels,
                tags: tags,
              ),
            );
          }
          if (request.url.path == ch1DetailPath) {
            return _utf8Html(_standalonePreviewHtml(ch1Id));
          }
          if (request.url.path.startsWith('/comment-index-')) {
            commentRequests.add(request.url.path);
            if (request.url.path == commentPath) {
              return _utf8Html(_commentPageHtml);
            }
            return _utf8Html('not found', statusCode: 404);
          }
          throw StateError('Unexpected fixture path: ${request.url.path}');
        }),
      );

      final laterController = _newLaterController();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(useMaterial3: false),
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: ComicInfoScreen(
            const ComicSimple(
              id: seriesId,
              cover: 'https://img5.wnimg2.cfd/data/96044/cover.webp',
              title: '评论遮挡测试',
              favouriteId: 0,
            ),
            laterControllerForTest: laterController,
          ),
        ),
      );

      final commentsFinder = find.byKey(comicInfoCommentsButtonKey);
      final readingFinder = find.byKey(const Key('READ_BUTTON'));
      final gridFinder = find.byKey(detailPreviewGridKey);
      final firstTile = find.byKey(
        ValueKey<String>('DETAIL_PREVIEW_TILE_${ch1Id * 10 + 1}'),
      );
      // The tall header can push the secondary actions beyond the sliver cache,
      // so first wait only for the loaded header actually rendered above the
      // fold. Lazy children are scrolled into view one section at a time.
      await pumpUntil(
        tester,
        () =>
            find.byKey(const ValueKey<String>('detail-header'))
                .evaluate()
                .isNotEmpty &&
            find.byKey(comicDetailOverviewMetadataKey)
                .evaluate()
                .isNotEmpty &&
            find
                .byKey(comicInfoCoverTapKey)
                .hitTestable()
                .evaluate()
                .isNotEmpty &&
            readingFinder.evaluate().isNotEmpty,
        reason: 'Series detail did not finish rendering header above the fold',
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));

      final scrollableState = tester.state<ScrollableState>(detailScrollable());
      final scrollPosition = scrollableState.position;
      expect(scrollPosition.hasContentDimensions, isTrue);

      await tester.scrollUntilVisible(
        commentsFinder,
        180,
        maxScrolls: 12,
        scrollable: detailScrollable(),
      );
      await tester.pump();
      expect(find.byKey(comicInfoLaterButtonKey), findsOneWidget);
      expect(commentsFinder, findsOneWidget);

      await tester.scrollUntilVisible(
        gridFinder,
        180,
        maxScrolls: 12,
        scrollable: detailScrollable(),
      );
      await tester.pump();
      await pumpUntil(
        tester,
        () =>
            gridFinder.evaluate().isNotEmpty &&
            firstTile.evaluate().isNotEmpty,
        reason: 'Series detail preview did not finish rendering after scrolling',
      );

      expect(tester.takeException(), isNull);
      expect(find.byKey(detailPreviewGridKey), findsOneWidget);
      for (var page = 1; page <= 6; page++) {
        expect(
          find.byKey(
            ValueKey<String>('DETAIL_PREVIEW_TILE_${ch1Id * 10 + page}'),
          ),
          findsOneWidget,
        );
      }
      expect(commentRequests, isEmpty);

      // Bring the actions row back on screen to measure its visible center in
      // the same coordinate space as the body viewport and bottom commands.
      await tester.scrollUntilVisible(
        commentsFinder,
        -180,
        maxScrolls: 12,
        scrollable: detailScrollable(),
      );
      await tester.pump();

      Rect rectOf(Finder finder) => tester.getRect(finder);

      Rect viewportRect() {
        final state = tester.state<ScrollableState>(detailScrollable());
        final renderObject = state.context.findRenderObject();
        if (renderObject is! RenderBox) {
          fail('Detail scrollable has no RenderBox');
        }
        if (!renderObject.hasSize) {
          fail('Detail scrollable has not been laid out');
        }
        return renderObject.localToGlobal(Offset.zero) & renderObject.size;
      }

      Rect visibleClipRectFor(RenderBox box) {
        var clip = viewportRect().intersect(
          const Rect.fromLTWH(0.0, 0.0, 360.0, 800.0),
        );
        RenderObject? node = box.parent;
        while (node != null) {
          if (node is RenderBox &&
              node.hasSize &&
              node.size.width.isFinite &&
              node.size.height.isFinite) {
            final type = node.runtimeType.toString();
            if (type.contains('ClipRect') ||
                type.contains('ClipRRect') ||
                type.contains('ClipPath') ||
                type.contains('Viewport')) {
              clip = clip.intersect(
                node.localToGlobal(Offset.zero) & node.size,
              );
            }
          }
          final Object? parent = node.parent;
          node = parent is RenderObject ? parent : null;
        }
        return clip;
      }

      bool hitPathContains(RenderBox target, Offset point) {
        final result = tester.hitTestOnBinding(point);
        for (final entry in result.path) {
          final hitTarget = entry.target;
          if (hitTarget is! RenderObject) continue;
          RenderObject? node = hitTarget;
          while (node != null) {
            if (identical(node, target)) return true;
            final Object? parent = node.parent;
            node = parent is RenderObject ? parent : null;
          }
        }
        return false;
      }

      String hitPathSummary(Offset point) {
        final result = tester.hitTestOnBinding(point);
        return result.path
            .map((entry) => entry.target.runtimeType.toString())
            .join(' -> ');
      }

      String rectText(Rect rect) =>
          '(${rect.left.toStringAsFixed(1)}, ${rect.top.toStringAsFixed(1)})..'
          '(${rect.right.toStringAsFixed(1)}, ${rect.bottom.toStringAsFixed(1)})';

      final measuredOffset = scrollPosition.pixels;
      final measuredCommentsBox =
          tester.renderObject<RenderBox>(commentsFinder);
      expect(
        measuredCommentsBox.attached && measuredCommentsBox.hasSize,
        isTrue,
        reason: 'Comments row must be mounted while visible for measurement',
      );
      final measuredCommentsRect = rectOf(commentsFinder);
      final measuredCenter = measuredCommentsRect.center;
      final measuredClip = visibleClipRectFor(measuredCommentsBox);
      expect(
        measuredClip.contains(measuredCenter),
        isTrue,
        reason: 'Comments row must be visible when deriving the band offset: '
            'center=$measuredCenter clip=${rectText(measuredClip)}',
      );

      final viewport = viewportRect();
      final readingRect = rectOf(readingFinder);
      final favoriteRect = rectOf(find.byKey(const Key('FAVOURITE_BUTTON')));
      expect(
        viewport.overlaps(readingRect),
        isTrue,
        reason: 'Floating reading command sits over the detail body viewport: '
            'viewport=${rectText(viewport)} reading=${rectText(readingRect)}',
      );
      expect(
        viewport.overlaps(favoriteRect),
        isTrue,
        reason: 'Floating favourite command sits over the detail body viewport: '
            'viewport=${rectText(viewport)} favorite=${rectText(favoriteRect)}',
      );
      final bottomSafeInset =
          MediaQuery.paddingOf(tester.element(find.byType(ComicInfoScreen)))
              .bottom;
      expect(
        viewport.bottom - favoriteRect.bottom,
        closeTo(33.0 + bottomSafeInset, 2.0),
        reason: 'Floating favourite command must be raised 1.5x (33px) plus '
            'safe-area inset ($bottomSafeInset) above the bottom edge: '
            'viewport=${rectText(viewport)} favorite=${rectText(favoriteRect)}',
      );

      final readingBandCenterY = readingRect.center.dy;
      final minScrollExtent = scrollPosition.minScrollExtent;
      final maxScrollExtent = scrollPosition.maxScrollExtent;
      final restCenterY =
          measuredCenter.dy + (measuredOffset - minScrollExtent);
      expect(
        restCenterY,
        greaterThan(readingBandCenterY),
        reason: 'Comments must start below the bottom band so a nonzero legal '
            'scroll reaches it: restCenterY=${restCenterY.toStringAsFixed(1)} '
            'bandCenterY=${readingBandCenterY.toStringAsFixed(1)}',
      );
      final bandOffset =
          measuredOffset + (measuredCenter.dy - readingBandCenterY);
      expect(
        bandOffset,
        greaterThanOrEqualTo(minScrollExtent),
        reason: 'Reading-band scroll offset is below the legal range: '
            'offset=${bandOffset.toStringAsFixed(1)} '
            'min=${minScrollExtent.toStringAsFixed(1)}',
      );
      expect(
        bandOffset,
        lessThanOrEqualTo(maxScrollExtent),
        reason: 'Reading-band scroll offset is above the legal range: '
            'offset=${bandOffset.toStringAsFixed(1)} '
            'max=${maxScrollExtent.toStringAsFixed(1)}',
      );
      expect(
        bandOffset,
        greaterThan(minScrollExtent),
        reason: 'Bottom-band position must be reached by a nonzero legal '
            'scroll: offset=${bandOffset.toStringAsFixed(1)} '
            'min=${minScrollExtent.toStringAsFixed(1)}',
      );

      scrollPosition.jumpTo(bandOffset);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(
        (scrollPosition.pixels - bandOffset).abs(),
        lessThan(0.01),
        reason: 'Scroll position did not apply the band offset: '
            'pixels=${scrollPosition.pixels.toStringAsFixed(1)} '
            'target=${bandOffset.toStringAsFixed(1)}',
      );
      final appliedBandOffset = scrollPosition.pixels;
      final bandShift = appliedBandOffset - measuredOffset;
      final projectedBandRect = measuredCommentsRect.shift(
        Offset(0, -bandShift),
      );
      final projectedBandCenter = projectedBandRect.center;
      expect(
        (projectedBandCenter.dy - readingBandCenterY).abs(),
        lessThan(0.01),
        reason: 'Projected comments center did not land at the reading-button '
            'band: projected=$projectedBandCenter '
            'bandCenterY=${readingBandCenterY.toStringAsFixed(1)}',
      );
      expect(
        projectedBandCenter.dy,
        lessThan(viewport.bottom),
        reason: 'Floating reading-button band center sits inside the viewport: '
            'projected=$projectedBandCenter viewport=${rectText(viewport)}',
      );
      final bandEvidence =
          'viewport=${rectText(viewport)} reading=${rectText(readingRect)} '
          'favorite=${rectText(favoriteRect)} '
          'bandCenterY=${readingBandCenterY.toStringAsFixed(1)} '
          'measuredOffset=${measuredOffset.toStringAsFixed(1)} '
          'bandOffset=${appliedBandOffset.toStringAsFixed(1)} '
          'projectedCenter=$projectedBandCenter '
          'projectedRect=${rectText(projectedBandRect)}';

      // At the floating-button band, the floating reading button intercepts hits
      // above the comments row rather than the comments row opening the reader.
      expect(
        commentsFinder.hitTestable(),
        findsNothing,
        reason: 'Comments row must be covered by the floating button and not '
            'hit-testable at the reading band: $bandEvidence',
      );

      final insideCenterY = viewport.center.dy;
      final insideShift = readingBandCenterY - insideCenterY;
      expect(
        insideShift,
        greaterThan(0),
        reason: 'Moving fully inside the viewport requires a positive upward '
            'scroll shift: bandCenterY=${readingBandCenterY.toStringAsFixed(1)} '
            'insideCenterY=${insideCenterY.toStringAsFixed(1)}',
      );
      final insideOffset = appliedBandOffset + insideShift;
      expect(
        insideOffset,
        greaterThanOrEqualTo(minScrollExtent),
        reason: 'Inside-viewport scroll offset is below the legal range: '
            'offset=${insideOffset.toStringAsFixed(1)} '
            'min=${minScrollExtent.toStringAsFixed(1)}',
      );
      expect(
        insideOffset,
        lessThanOrEqualTo(maxScrollExtent),
        reason: 'Inside-viewport scroll offset is above the legal range: '
            'offset=${insideOffset.toStringAsFixed(1)} '
            'max=${maxScrollExtent.toStringAsFixed(1)}',
      );
      scrollPosition.jumpTo(insideOffset);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(
        (scrollPosition.pixels - insideOffset).abs(),
        lessThan(0.01),
        reason: 'Scroll position did not apply the inside-viewport shift: '
            'pixels=${scrollPosition.pixels.toStringAsFixed(1)} '
            'target=${insideOffset.toStringAsFixed(1)}',
      );
      await pumpUntil(
        tester,
        () =>
            commentsFinder.evaluate().isNotEmpty &&
            tester.renderObject<RenderBox>(commentsFinder).attached &&
            tester.renderObject<RenderBox>(commentsFinder).hasSize,
        reason: 'Comments row did not mount after scrolling fully inside the '
            'viewport',
      );
      expect(commentsFinder, findsOneWidget);
      final commentsBox = tester.renderObject<RenderBox>(commentsFinder);
      expect(
        commentsBox.attached && commentsBox.hasSize,
        isTrue,
        reason: 'Comments row must be mounted after moving inside the viewport',
      );
      final commentsRect = rectOf(commentsFinder);
      final clipRect = visibleClipRectFor(commentsBox);
      final finalCenter = commentsRect.center;
      final finalEvidence =
          'viewport=${rectText(viewport)} '
          'bandCenterY=${readingBandCenterY.toStringAsFixed(1)} '
          'bandOffset=${appliedBandOffset.toStringAsFixed(1)} '
          'insideCenterY=${insideCenterY.toStringAsFixed(1)} '
          'insideOffset=${scrollPosition.pixels.toStringAsFixed(1)} '
          'insideShift=${insideShift.toStringAsFixed(1)} '
          'comments=${rectText(commentsRect)} center=$finalCenter '
          'clip=${rectText(clipRect)} '
          'reading=${rectText(readingRect)} favorite=${rectText(favoriteRect)} '
          'overlap=${commentsRect.overlaps(readingRect)}';

      expect(
        (finalCenter.dy - insideCenterY).abs(),
        lessThan(1.0),
        reason: 'Comments center did not move into the viewport by the '
            'measurable shift: $finalEvidence',
      );
      expect(
        commentsRect.top,
        greaterThanOrEqualTo(viewport.top),
        reason: 'Comments row top is above the body viewport: $finalEvidence',
      );
      expect(
        commentsRect.bottom,
        lessThanOrEqualTo(viewport.bottom),
        reason: 'Comments row bottom is below the body viewport: $finalEvidence',
      );
      expect(
        commentsRect.left,
        greaterThanOrEqualTo(viewport.left),
        reason: 'Comments row left is outside the body viewport: $finalEvidence',
      );
      expect(
        commentsRect.right,
        lessThanOrEqualTo(viewport.right),
        reason: 'Comments row right is outside the body viewport: $finalEvidence',
      );
      expect(
        clipRect.contains(finalCenter),
        isTrue,
        reason: 'Comments center is not inside the real viewport clip: '
            '$finalEvidence',
      );
      expect(
        commentsRect.overlaps(readingRect),
        isFalse,
        reason: 'Comments button intersects the reading action: $finalEvidence',
      );
      final hitComments = hitPathContains(commentsBox, finalCenter);
      final hitPath = hitPathSummary(finalCenter);
      final evidence = '$finalEvidence hitPath=$hitPath';
      expect(
        hitComments,
        isTrue,
        reason: 'Comments center is user-visible but hit testing resolves to '
            'another widget instead of the comments RenderBox: $evidence',
      );

      final historyBefore =
          await tester.runAsync(
            () => db.query('view_log', orderBy: 'comic_id ASC'),
          ) ??
          const <Map<String, Object?>>[];
      expect(historyBefore, isEmpty);

      await tester.tapAt(finalCenter);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.byType(ComicReaderScreen),
        findsNothing,
        reason: 'Tapping the comments center opened the reader: $evidence',
      );
      await pumpUntil(
        tester,
        () => find.byKey(comicCommentsSheetKey).evaluate().isNotEmpty,
        reason: 'Tapping the comments center did not open ComicCommentsSheet: '
            '$evidence',
      );
      await pumpUntil(
        tester,
        () => find.text('合成评论正文').evaluate().isNotEmpty,
        reason: 'Comments sheet did not render the synthetic comment',
      );

      expect(find.byType(ComicCommentsSheet), findsOneWidget);
      expect(find.byKey(comicCommentsListKey), findsOneWidget);
      expect(tester.widget(find.byKey(comicCommentsListKey)), isA<ListView>());
      expect(find.text('合成评论正文'), findsOneWidget);
      expect(commentRequests, <String>[commentPath]);
      expect(sitePaths, <String>[seriesPath, ch1DetailPath, commentPath]);

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump();
      final historyAfterComments =
          await tester.runAsync(
            () => db.query('view_log', orderBy: 'comic_id ASC'),
          ) ??
          const <Map<String, Object?>>[];
      expect(
        historyAfterComments,
        equals(historyBefore),
        reason: 'Opening the comments sheet must not modify reading history',
      );

      await tester.tap(find.byKey(comicCommentsCloseButtonKey));
      await pumpUntil(
        tester,
        () => find.byKey(comicCommentsSheetKey).evaluate().isEmpty,
        reason: 'Closing comments sheet did not dispose it',
      );
      await tester.pumpAndSettle();

      final laterLabel = find.text('稍后再看');
      expect(laterLabel, findsOneWidget);
      final laterCenter = tester.getCenter(laterLabel);
      final laterClip = visibleClipRectFor(
        tester.renderObject<RenderBox>(laterLabel),
      );
      final laterHitPath = hitPathSummary(laterCenter);
      expect(
        laterClip.contains(laterCenter),
        isTrue,
        reason: 'Read-later label is not inside the visible viewport clip: '
            'center=$laterCenter clip=${rectText(laterClip)} '
            'hitPath=$laterHitPath',
      );
      expect(
        hitPathContains(
          tester.renderObject<RenderBox>(readingFinder),
          laterCenter,
        ),
        isFalse,
        reason: 'Read-later label center is covered by the reading action: '
            'center=$laterCenter hitPath=$laterHitPath',
      );
      await tester.tapAt(laterCenter);
      await pumpUntil(
        tester,
        () => laterController.isLaterSync(seriesId),
        reason: 'Tapping the visible read-later label did not toggle state',
      );
      expect(laterController.isLaterSync(seriesId), isTrue);
      expect(find.byType(ComicReaderScreen), findsNothing);
      expect(find.byKey(comicCommentsSheetKey), findsNothing);
      expect(commentRequests, <String>[commentPath]);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump();
      final historyAfterLater =
          await tester.runAsync(
            () => db.query('view_log', orderBy: 'comic_id ASC'),
          ) ??
          const <Map<String, Object?>>[];
      expect(
        historyAfterLater,
        equals(historyBefore),
        reason: 'Read-later toggle must not modify reading history',
      );
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      await unmountAndFlush(tester);
    },
  );
}
