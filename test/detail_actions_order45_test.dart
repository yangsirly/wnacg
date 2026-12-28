// Offline geometry tests for +45 detail action placement: the compact
// "稍后再看" and "评论" entries sit directly below the header cover, above
// visible tags, and the tagged detail still keeps the first three-column
// preview row visible on the standard viewport. Synthetic fixtures only.
import 'dart:convert' show utf8;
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
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/lab/shelf/later_controller.dart';
import 'package:wnacg/lab/shelf/shelf_store.dart';
import 'package:wnacg/screens/comic_info_screen.dart';
import 'package:wnacg/screens/components/comic_detail_tag_chip.dart';
import 'package:wnacg/screens/components/detail_preview.dart';

const String _testHost = 'https://mirror.example.test';

http.Response _utf8Html(String body) {
  return http.Response.bytes(
    utf8.encode(body),
    200,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

String _detailHtml({
  required int aid,
  required int tagCount,
  required int previewCount,
}) {
  final tagLinks = List<String>.generate(
    tagCount,
    (int i) =>
        '<a class="tagshow" href="/albums-index-tag-fixture.html">标签$i</a>',
  ).join();
  final previewItems = List<String>.generate(previewCount, (int i) {
    final page = i + 1;
    return '''
  <li class="gallary_item">
    <div class="pic_box"><a href="/photos-view-id-${aid * 10 + page}.html">
      <img src="https://img5.wnimg2.cfd/data/$aid/0$page.webp" />
    </a></div>
  </li>
''';
  }).join();
  return '''
<!doctype html><html><body>
<div class="uwconn">
  <label>分類：同人誌</label>
  <label>頁數：${previewCount}P</label>
  $tagLinks
  <p>簡介：合成详情简介</p>
</div>
<div class="uwuinfo"><a href="/albums-user-uid-42.html">合成上传者</a></div>
<div class="uwthumb"><img src="https://img5.wnimg2.cfd/data/$aid/cover.webp" /></div>
<div class="gallary_wrap"><ul class="cc">
$previewItems
</ul></div>
</body></html>
''';
}

class _OfflineGuardHttpOverrides extends HttpOverrides {
  int blockedRequests = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    blockedRequests++;
    throw const SocketException(
      'Network access is forbidden in detail action order tests.',
    );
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

  setUp(() async {
    offlineGuard.blockedRequests = 0;
    resetComicTranslationStatusMemoryCache();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline image'),
    );
    downloads.resetDownloadManagerConfig();
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = offlineGuard;
    final root = Directory.systemTemp.createTempSync(
      'wnacg_detail_action_order45_',
    );
    tempDirs.add(root);
    await initStorage(root: root.path);
    await methods.saveProperty(k: 'host', v: _testHost);
    await host_config.initHost();
    await initContentConvert();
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

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    int maxTicks = 120,
    String? reason,
  }) async {
    for (var i = 0; i < maxTicks; i++) {
      if (predicate()) return;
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

  Future<List<String>> pumpDetail(
    WidgetTester tester, {
    required int aid,
    required int tagCount,
    required int previewCount,
    required Size size,
    double textScale = 1.0,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 16);
    addTearDown(tester.view.reset);

    final detailPath = '/photos-index-aid-$aid.html';
    final requestPaths = <String>[];
    site.setSiteHttpClient(
      MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.origin, _testHost);
        requestPaths.add(request.url.path);
        if (request.url.path == detailPath) {
          return _utf8Html(
            _detailHtml(
              aid: aid,
              tagCount: tagCount,
              previewCount: previewCount,
            ),
          );
        }
        throw StateError('Unexpected fixture path: ${request.url.path}');
      }),
    );

    await tester.pumpWidget(
      MaterialApp(
        navigatorObservers: <NavigatorObserver>[routeObserver],
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: ComicInfoScreen(
          ComicSimple(
            id: aid,
            cover: 'https://img5.wnimg2.cfd/data/$aid/cover.webp',
            title: '详情操作顺序测试',
            favouriteId: 0,
          ),
          laterControllerForTest: _newLaterController(),
        ),
      ),
    );

    final actions = find.byKey(comicInfoQuickActionsKey);
    final grid = find.byKey(detailPreviewGridKey);
    final firstTile = find.byKey(
      ValueKey<String>('DETAIL_PREVIEW_TILE_${aid * 10 + 1}'),
    );
    await pumpUntil(
      tester,
      () =>
          actions.evaluate().isNotEmpty &&
          grid.evaluate().isNotEmpty &&
          firstTile.evaluate().isNotEmpty &&
          (tagCount == 0 || find.text('标签0').evaluate().isNotEmpty),
      reason: 'Detail did not finish loading with actions, tags and preview',
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 30));
    expect(tester.takeException(), isNull);
    return requestPaths;
  }

  testWidgets(
    '360x800 keeps later and comments actions on one row below cover above visible tags and first 3-column preview row',
    (tester) async {
      const aid = 96450;
      final requestPaths = await pumpDetail(
        tester,
        aid: aid,
        tagCount: 30,
        previewCount: 6,
        size: const Size(360, 800),
      );

      final cover = find.byKey(comicInfoCoverTapKey);
      final actions = find.byKey(comicInfoQuickActionsKey);
      final later = find.byKey(comicInfoLaterButtonKey);
      final comments = find.byKey(comicInfoCommentsButtonKey);
      final grid = find.byKey(detailPreviewGridKey);
      final scrollViews = find.descendant(
        of: find.byType(ComicInfoScreen),
        matching: find.byType(CustomScrollView),
      );

      expect(requestPaths, <String>['/photos-index-aid-$aid.html']);
      expect(cover, findsOneWidget);
      expect(actions, findsOneWidget);
      expect(later, findsOneWidget);
      expect(comments, findsOneWidget);
      expect(find.text('稍后再看'), findsOneWidget);
      expect(find.text('评论'), findsOneWidget);
      expect(find.text('标签0'), findsOneWidget);
      expect(
        find.byType(ComicDetailTagChip).evaluate().length,
        greaterThan(3),
      );
      expect(later.hitTestable(), findsOneWidget);
      expect(comments.hitTestable(), findsOneWidget);
      expect(find.descendant(of: actions, matching: later), findsOneWidget);
      expect(find.descendant(of: actions, matching: comments), findsOneWidget);
      expect(grid, findsOneWidget);
      expect(scrollViews, findsOneWidget);

      final coverRect = tester.getRect(cover);
      final actionsRect = tester.getRect(actions);
      final laterRect = tester.getRect(later);
      final commentsRect = tester.getRect(comments);

      // The action row sits directly below the header cover, never below tags
      // or previews, and both entries share one horizontal row.
      expect(actionsRect.top, greaterThanOrEqualTo(coverRect.bottom - 0.5));
      expect(actionsRect.top - coverRect.bottom, lessThanOrEqualTo(32.0));
      expect(laterRect.center.dy, closeTo(commentsRect.center.dy, 2.0));
      expect(laterRect.top, lessThan(commentsRect.bottom));
      expect(commentsRect.top, lessThan(laterRect.bottom));
      expect(laterRect.overlaps(commentsRect), isFalse);

      final viewport = tester.getRect(scrollViews);
      final gridRect = tester.getRect(grid);
      expect(gridRect.top, greaterThanOrEqualTo(actionsRect.bottom - 0.5));

      // Visible tags (hit-testable in the collapsed tag area) sit below the
      // actions, above the preview grid, and inside the viewport.
      final visibleTags = find.byType(ComicDetailTagChip).hitTestable();
      expect(visibleTags.evaluate().length, greaterThanOrEqualTo(3));
      for (var i = 0; i < 3; i++) {
        final label = find.text('标签$i');
        expect(label.hitTestable(), findsOneWidget);
        final chip = find.ancestor(
          of: label,
          matching: find.byType(ComicDetailTagChip),
        );
        expect(chip, findsOneWidget);
        final tagRect = tester.getRect(chip);
        expect(tagRect.top, greaterThanOrEqualTo(actionsRect.bottom - 0.5));
        expect(tagRect.bottom, lessThanOrEqualTo(gridRect.top + 0.5));
        expect(tagRect.top, greaterThanOrEqualTo(viewport.top - 0.5));
        expect(tagRect.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
      }

      // The first preview row has three visible tiles with one shared top.
      final rowTiles = <Rect>[];
      for (var page = 1; page <= 3; page++) {
        final tile = find.byKey(
          ValueKey<String>('DETAIL_PREVIEW_TILE_${aid * 10 + page}'),
        );
        expect(tile, findsOneWidget);
        final rect = tester.getRect(tile);
        expect(rect.top, closeTo(gridRect.top, 0.5));
        expect(rect.top, greaterThanOrEqualTo(viewport.top - 0.5));
        expect(rect.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
        expect(rect.left, greaterThanOrEqualTo(viewport.left - 0.5));
        expect(rect.right, lessThanOrEqualTo(viewport.right + 0.5));
        rowTiles.add(rect);
      }
      expect(rowTiles[0].left, closeTo(gridRect.left, 0.5));
      expect(rowTiles[2].right, closeTo(gridRect.right, 0.5));
      expect(rowTiles[1].left, greaterThan(rowTiles[0].right));
      expect(rowTiles[2].left, greaterThan(rowTiles[1].right));
      expect(rowTiles[1].width, closeTo(rowTiles[0].width, 0.5));
      expect(rowTiles[2].width, closeTo(rowTiles[0].width, 0.5));
      expect(rowTiles[1].top, closeTo(rowTiles[0].top, 0.5));
      expect(rowTiles[2].top, closeTo(rowTiles[0].top, 0.5));

      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'no-tags detail keeps actions before previews on narrow and text-scaled layouts',
    (tester) async {
      final cases = <({Size size, double textScale, int aid})>[
        (size: const Size(320, 640), textScale: 1.0, aid: 96451),
        (size: const Size(320, 640), textScale: 1.3, aid: 96452),
        (size: const Size(360, 800), textScale: 1.5, aid: 96453),
      ];

      for (final scenario in cases) {
        final aid = scenario.aid;
        final requestPaths = await pumpDetail(
          tester,
          aid: aid,
          tagCount: 0,
          previewCount: 6,
          size: scenario.size,
          textScale: scenario.textScale,
        );

        final cover = find.byKey(comicInfoCoverTapKey);
        final actions = find.byKey(comicInfoQuickActionsKey);
        final later = find.byKey(comicInfoLaterButtonKey);
        final comments = find.byKey(comicInfoCommentsButtonKey);
        final grid = find.byKey(detailPreviewGridKey);
        final scrollViews = find.descendant(
          of: find.byType(ComicInfoScreen),
          matching: find.byType(CustomScrollView),
        );

        expect(requestPaths, <String>['/photos-index-aid-$aid.html']);
        expect(cover, findsOneWidget);
        expect(actions, findsOneWidget);
        expect(later, findsOneWidget);
        expect(comments, findsOneWidget);
        expect(find.text('稍后再看'), findsOneWidget);
        expect(find.text('评论'), findsOneWidget);
        expect(find.byType(ComicDetailTagChip), findsNothing);
        expect(later.hitTestable(), findsOneWidget);
        expect(comments.hitTestable(), findsOneWidget);
        expect(find.descendant(of: actions, matching: later), findsOneWidget);
        expect(
          find.descendant(of: actions, matching: comments),
          findsOneWidget,
        );
        expect(grid, findsOneWidget);
        expect(scrollViews, findsOneWidget);

        final coverRect = tester.getRect(cover);
        final actionsRect = tester.getRect(actions);
        final laterRect = tester.getRect(later);
        final commentsRect = tester.getRect(comments);

        expect(actionsRect.top, greaterThanOrEqualTo(coverRect.bottom - 0.5));
        if (scenario.size.width <= 320 && scenario.textScale > 1.0) {
          expect(laterRect.top, greaterThanOrEqualTo(actionsRect.top - 0.5));
          expect(
            commentsRect.bottom,
            lessThanOrEqualTo(actionsRect.bottom + 0.5),
          );
        } else {
          expect(laterRect.center.dy, closeTo(commentsRect.center.dy, 2.0));
        }
        expect(laterRect.overlaps(commentsRect), isFalse);

        final viewport = tester.getRect(scrollViews);
        final gridRect = tester.getRect(grid);
        expect(actionsRect.bottom, lessThanOrEqualTo(gridRect.top + 0.5));

        final tileRects = <Rect>[];
        for (var page = 1; page <= 3; page++) {
          final tile = find.byKey(
            ValueKey<String>('DETAIL_PREVIEW_TILE_${aid * 10 + page}'),
          );
          expect(tile, findsOneWidget);
          final rect = tester.getRect(tile);
          expect(rect.top, greaterThanOrEqualTo(actionsRect.bottom - 0.5));
          expect(rect.top, greaterThanOrEqualTo(viewport.top - 0.5));
          expect(rect.bottom, lessThanOrEqualTo(viewport.bottom + 0.5));
          tileRects.add(rect);
        }
        expect(tileRects[1].top, closeTo(tileRects[0].top, 0.5));
        expect(tileRects[2].top, closeTo(tileRects[0].top, 0.5));
        expect(tileRects[1].left, greaterThan(tileRects[0].right));
        expect(tileRects[2].left, greaterThan(tileRects[1].right));

        await unmountAndFlush(tester);
      }
    },
  );
}
