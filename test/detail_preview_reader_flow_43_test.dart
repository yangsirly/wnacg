import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads_backend;
import 'package:wnacg/backend/jm_id_lookup.dart';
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
import 'package:wnacg/configs/host.dart';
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
import 'package:wnacg/screens/components/detail_preview.dart';
import 'package:wnacg/screens/components/series_detail_preview.dart';

const String _testHost = 'https://mirror.example.test';

/// Approved live divergent CDN shape (build/coord43/previewlive43.md):
/// detail thumbnails use opaque numeric stems under `/data/t/<dir>/` on one CDN
/// host while `mReader.initData` pages use sequential numeric stems under
/// `/data/<dir>/` on a different CDN host, with extensions aligned by 0-based
/// gallery index. Small synthetic 8-page fixture only; no remote reads.
const List<String> _liveShapeExtensions = <String>[
  'webp',
  'webp',
  'jpg',
  'jpg',
  'webp',
  'webp',
  'webp',
  'webp',
];

String _liveThumbStem(int index) => '${17654321098765430 + index}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final rawHttpRequests = <String>[];
  final siteRequests = <Uri>[];
  HttpOverrides? previousHttpOverrides;
  late Zone testZone;

  Future<T> runRealAsync<T>(
    WidgetTester tester,
    Future<T> Function() action,
  ) async {
    var done = false;
    T? result;
    Object? error;
    StackTrace? stackTrace;
    testZone.run(() {
      Future<T>.sync(action).then(
        (v) {
          result = v;
          done = true;
        },
        onError: (Object e, StackTrace st) {
          error = e;
          stackTrace = st;
          done = true;
        },
      );
    });
    final sw = Stopwatch()..start();
    while (!done) {
      if (sw.elapsed > const Duration(seconds: 15)) {
        throw TimeoutException('runRealAsync timed out');
      }
      await tester.pump();
      if (done) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      if (done) break;
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace ?? StackTrace.current);
    }
    return result as T;
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate,
  ) async {
    final sw = Stopwatch()..start();
    while (!predicate()) {
      if (sw.elapsed > const Duration(seconds: 10)) {
        throw TimeoutException('pumpUntil timed out');
      }
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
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

  Future<void> initConfigs() async {
    await methods.saveProperty(k: 'host', v: _testHost);
    await methods.saveProperty(
      k: 'readerType',
      v: ReaderType.webtoon.toString(),
    );
    await initHost();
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

  Future<void> initTestStorage(WidgetTester tester) async {
    await runRealAsync(tester, () async {
      final dir = await Directory.systemTemp.createTemp(
        'wnacg_preview_reader_43_',
      );
      tempDirs.add(dir);
      await initStorage(root: dir.path);
      await methods.saveProperty(
        k: 'pager_view_mode',
        v: '${PagerViewMode.titleAndCover}',
      );
      await initConfigs();
    });
  }

  setUp(() {
    testZone = Zone.current;
    rawHttpRequests.clear();
    siteRequests.clear();
    resetComicTranslationStatusMemoryCache();
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectAllHttpOverrides((m, u) {
      rawHttpRequests.add('$m $u');
    });
    site.setSiteHttpClient(
      MockClient((request) async {
        siteRequests.add(request.url);
        throw const SocketException('Offline test');
      }),
    );
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () => throw const SocketException('Offline image'),
    );
    configureJmIdLookupForTest(
      resolver: ({required String title, String? author}) async => null,
      loadProperty: (_) async => '',
      saveProperty: (_, _) async {},
    );
    resetContentConvertForTest();
  });

  tearDown(() async {
    resetJmIdLookupForTest();
    downloads_backend.resetDownloadManagerConfig();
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
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  testWidgets(
    'standalone preview with live divergent CDN shape opens reader at exact page',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await initTestStorage(tester);

      const aid = 74100;
      const detailPath = '/photos-index-aid-$aid.html';
      const pagesPath = '/photos-item-aid-$aid.html';
      const photoIdBase = 91000;
      site.setSiteHttpClient(MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.origin, _testHost);
        siteRequests.add(request.url);
        return switch (request.url.path) {
          detailPath => _utf8Html(
            _divergentDetailHtml(aid: aid, photoIdBase: photoIdBase),
          ),
          pagesPath => _utf8Html(_divergentPagesHtml(aid)),
          _ => throw StateError('Unexpected fixture path: ${request.url.path}'),
        };
      }));

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: const ComicInfoScreen(
            ComicSimple(
              id: aid,
              cover: 'https://t1.wnimg2.cfd/data/t/2026/05/cover.webp',
              title: 'Divergent CDN standalone fixture',
              favouriteId: 0,
            ),
          ),
        ),
      );
      final grid = find.byKey(detailPreviewGridKey);
      final firstTile = find.byKey(
        ValueKey<String>('DETAIL_PREVIEW_TILE_${photoIdBase + 1}'),
      );
      await pumpUntil(
        tester,
        () =>
            find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty &&
            grid.evaluate().isNotEmpty &&
            firstTile.evaluate().isNotEmpty,
      );

      // Quadruple-slash cover deduped dom[0], so visible tiles carry pageIndex
      // 1..6 rather than 0..5.
      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_$photoIdBase')),
        findsNothing,
      );
      expect(siteRequests.map((uri) => uri.path), <String>[detailPath]);

      await tester.scrollUntilVisible(
        grid,
        110,
        scrollable: detailScrollable(),
      );
      final readerFinder = find.byType(ComicReaderScreen);

      Future<void> tapTileAndExpectRank(int photoId, int expectedRank) async {
        final tile = find.byKey(
          ValueKey<String>('DETAIL_PREVIEW_TILE_$photoId'),
        );
        expect(tile, findsOneWidget);
        await tester.ensureVisible(tile);
        await tester.pump();
        await tester.tapAt(tester.getTopLeft(tile) + const Offset(14, 14));
        await pumpUntil(tester, () => readerFinder.evaluate().isNotEmpty);
        final reader = tester.widget<ComicReaderScreen>(readerFinder);
        expect(reader.initRank, expectedRank);
        expect(reader.comic.id, aid);
        expect(reader.chapters, isEmpty);
        expect(reader.series, isNull);
        Navigator.of(tester.element(readerFinder)).pop();
        await pumpUntil(tester, () => readerFinder.evaluate().isEmpty);
        await tester.pumpAndSettle();
      }

      // dom[1] (.webp) -> page 2 (index 1); dom[3] (.jpg) -> page 4 (index 3).
      await tapTileAndExpectRank(photoIdBase + 1, 1);
      await tapTileAndExpectRank(photoIdBase + 3, 3);

      expect(
        siteRequests.map((uri) => uri.path),
        <String>[detailPath, pagesPath, pagesPath],
      );
      await unmountAndFlush(tester);
      expect(rawHttpRequests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'series first-chapter preview opens child reader at exact page with parent identity',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await initTestStorage(tester);

      const seriesId = 74200;
      const ch1Id = 74201;
      const ch2Id = 74202;
      const ch3Id = 74203;
      const photoIdBase = 92000;
      const seriesPath = '/photos-index-aid-$seriesId.html';
      const ch1DetailPath = '/photos-index-aid-$ch1Id.html';
      const ch1PagesPath = '/photos-item-aid-$ch1Id.html';
      site.setSiteHttpClient(MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.origin, _testHost);
        siteRequests.add(request.url);
        return switch (request.url.path) {
          seriesPath => _utf8Html(
            _seriesDetailHtml(
              seriesId: seriesId,
              labels: const <String>['分類：測試／漢化／合集'],
              chapters: const <({int id, String title})>[
                (id: ch1Id, title: '第 1 话'),
                (id: ch2Id, title: '第 2 话'),
                (id: ch3Id, title: '第 3 话'),
              ],
            ),
          ),
          ch1DetailPath => _utf8Html(
            _divergentDetailHtml(aid: ch1Id, photoIdBase: photoIdBase),
          ),
          ch1PagesPath => _utf8Html(_divergentPagesHtml(ch1Id)),
          _ => throw StateError('Unexpected fixture path: ${request.url.path}'),
        };
      }));

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: <NavigatorObserver>[routeObserver],
          home: const ComicInfoScreen(
            ComicSimple(
              id: seriesId,
              cover: 'https://t1.wnimg2.cfd/data/t/2026/05/cover.webp',
              title: 'Divergent CDN series fixture',
              favouriteId: 0,
            ),
          ),
        ),
      );
      final grid = find.byKey(detailPreviewGridKey);
      final firstTile = find.byKey(
        ValueKey<String>('DETAIL_PREVIEW_TILE_${photoIdBase + 1}'),
      );
      await pumpUntil(
        tester,
        () =>
            find.byKey(const Key('READ_BUTTON')).evaluate().isNotEmpty &&
            grid.evaluate().isNotEmpty &&
            firstTile.evaluate().isNotEmpty,
      );

      expect(
        find.byKey(const ValueKey<String>('DETAIL_PREVIEW_TILE_$photoIdBase')),
        findsNothing,
      );
      expect(
        siteRequests.map((uri) => uri.path),
        <String>[seriesPath, ch1DetailPath],
      );

      await tester.scrollUntilVisible(
        grid,
        110,
        scrollable: detailScrollable(),
      );
      final readerFinder = find.byType(ComicReaderScreen);

      Future<void> tapTileAndExpectChild(int photoId, int expectedRank) async {
        final tile = find.byKey(
          ValueKey<String>('DETAIL_PREVIEW_TILE_$photoId'),
        );
        expect(tile, findsOneWidget);
        await tester.ensureVisible(tile);
        await tester.pump();
        await tester.tapAt(tester.getTopLeft(tile) + const Offset(14, 14));
        await pumpUntil(tester, () => readerFinder.evaluate().isNotEmpty);
        final reader = tester.widget<ComicReaderScreen>(readerFinder);
        expect(reader.initRank, expectedRank);
        expect(reader.comic.id, ch1Id);
        expect(reader.chapterIndex, 0);
        expect(
          reader.chapters.map((chapter) => chapter.id).toList(),
          <int>[ch1Id, ch2Id, ch3Id],
        );
        expect(reader.series?.id, seriesId);
        expect(reader.seriesInfo, isNotNull);
        Navigator.of(tester.element(readerFinder)).pop();
        await pumpUntil(tester, () => readerFinder.evaluate().isEmpty);
        await tester.pumpAndSettle();
      }

      await tapTileAndExpectChild(photoIdBase + 1, 1);
      await tapTileAndExpectChild(photoIdBase + 3, 3);

      expect(
        siteRequests.map((uri) => uri.path),
        <String>[
          seriesPath,
          ch1DetailPath,
          ch1PagesPath,
          ch1PagesPath,
        ],
      );
      await unmountAndFlush(tester);
      expect(rawHttpRequests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ambiguous or unverified divergent preview never guesses a page',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await initTestStorage(tester);

      final cover = ValueNotifier<bool>(true);
      addTearDown(cover.dispose);
      final opened = <int>[];
      final feedbacks = <String>[];
      var pageCalls = 0;

      const thumbnails = <site.ComicPreviewThumbnail>[
        // Candidate index 1 is duplicated below, so this must fail closed.
        site.ComicPreviewThumbnail(
          photoId: 93001,
          url:
              'https://t1.wnimg2.cfd/data/t/2026/05/17654321098765431.webp',
          pageIndex: 1,
        ),
        // No verified gallery index; divergent stem alone never unlocks Tier 2.
        site.ComicPreviewThumbnail(
          photoId: 93002,
          url:
              'https://t1.wnimg2.cfd/data/t/2026/05/17654321098765432.webp',
        ),
        // Out-of-bounds page index.
        site.ComicPreviewThumbnail(
          photoId: 93003,
          url:
              'https://t1.wnimg2.cfd/data/t/2026/05/17654321098765433.webp',
          pageIndex: 4,
        ),
      ];
      const pages = ComicPagesResult(
        pages: <ComicPage>[
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0001.webp?verify=v0',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0002.webp?verify=a',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0002.webp?verify=b',
          ),
          ComicPage(
            caption: '',
            url: 'https://img4.wnimg2.cfd/data/2026/05/0004.webp?verify=v3',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: SeriesDetailPreview(
                key: const ValueKey<String>('series-preview-0-1-93000'),
                chapterId: 93000,
                coverSettled: cover,
                enabled: true,
                onOpen: (_, index) => opened.add(index),
                loadChapterDetailForTest: (id) async => _chapterDetail(
                  chapterId: id,
                  thumbnails: thumbnails,
                ),
                loadChapterPagesForTest: (_) async {
                  pageCalls++;
                  return pages;
                },
                imageLoaderForTest: (_, _) async => const CacheImageResult(
                  localPath: '',
                  width: 0,
                  height: 0,
                ),
                onFeedbackForTest: feedbacks.add,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final photoId in <int>[93001, 93002, 93003]) {
        final tile = find.byKey(
          ValueKey<String>('DETAIL_PREVIEW_TILE_$photoId'),
        );
        expect(tile, findsOneWidget);
        await tester.tapAt(tester.getTopLeft(tile) + const Offset(14, 14));
        await tester.pumpAndSettle();
      }

      expect(pageCalls, 3);
      expect(opened, isEmpty);
      expect(
        feedbacks,
        List<String>.filled(3, '暂无法确认预览对应的页面'),
      );
      expect(siteRequests, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(rawHttpRequests, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}

site.ComicDetailResult _chapterDetail({
  required int chapterId,
  List<site.ComicPreviewThumbnail> thumbnails =
      const <site.ComicPreviewThumbnail>[],
  List<ComicSimple> chapters = const <ComicSimple>[],
  bool isSeries = false,
}) {
  return site.ComicDetailResult(
    info: const ComicInfoResult(
      comicInfo: ComicInfo(
        labels: <String>[],
        tags: <String>[],
        description: '',
      ),
      uploader: Uploader(name: '测试上传者'),
    ),
    chapters: FetchComicResult(comics: chapters, currentPage: 1, maxPage: 1),
    preview: site.ComicPreviewResult(
      comicId: chapterId,
      thumbnails: thumbnails,
      isSeries: isSeries,
      chapterCount: chapters.length,
    ),
  );
}

String _seriesDetailHtml({
  required int seriesId,
  required List<String> labels,
  required List<({int id, String title})> chapters,
}) {
  final labelHtml = labels.map((l) => '<label>$l</label>').join();
  final links = chapters
      .map(
        (c) =>
            '<a class="sr_item" href="/photos-index-aid-${c.id}.html">${c.title}</a>',
      )
      .join();
  return '''
<!doctype html>
<html><body>
  <div class="asTB">
    <div class="asTBcell uwconn">$labelHtml<p>簡介：合成合集</p></div>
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

String _divergentDetailHtml({
  required int aid,
  required int photoIdBase,
}) {
  final cards = StringBuffer();
  for (var i = 0; i < _liveShapeExtensions.length; i++) {
    final stem = _liveThumbStem(i);
    final label = i == 0 ? '封面1' : (i + 1).toString().padLeft(4, '0');
    cards.write('''
<li class="gallary_item">
  <div class="pic_box"><a href="/photos-view-id-${photoIdBase + i}.html"><img src="//t1.wnimg2.cfd/data/t/2026/05/$stem.${_liveShapeExtensions[i]}" /></a></div>
  <div class="info"><div class="title"><span class="name">$label</span></div></div>
</li>
''');
  }
  return '''
<!doctype html><html><body>
  <div class="uwconn"><label>頁數：8P</label></div>
  <div class="uwuinfo"><p>Uploader</p></div>
  <div class="uwthumb"><img src="////t1.wnimg2.cfd/data/t/2026/05/${_liveThumbStem(0)}.webp" /></div>
  <div class="gallary_wrap"><ul class="cc">$cards</ul></div>
</body></html>
''';
}

String _divergentPagesHtml(int aid) {
  final pageUrls = <String>[
    for (var i = 0; i < _liveShapeExtensions.length; i++)
      'http://img4.wnimg2.cfd/data/2026/05/${(i + 1).toString().padLeft(4, '0')}.${_liveShapeExtensions[i]}?verify=v$i',
  ];
  final payload = jsonEncode(<String, Object>{
    'aid': aid,
    'page_url': pageUrls,
  });
  return '<!doctype html><html><body><script>mReader.initData($payload);</script></body></html>';
}

http.Response _utf8Html(String html) => http.Response.bytes(
      utf8.encode(html),
      200,
      headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
    );

class _RejectAllHttpOverrides extends HttpOverrides {
  final void Function(String method, Uri uri) onRequest;
  _RejectAllHttpOverrides(this.onRequest);

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _RejectingHttpClient(onRequest);
}

class _RejectingHttpClient implements HttpClient {
  final void Function(String method, Uri uri) onRequest;
  _RejectingHttpClient(this.onRequest);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    onRequest(method, url);
    return Future<HttpClientRequest>.error(
      SocketException('Offline test: $method $url'),
    );
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
