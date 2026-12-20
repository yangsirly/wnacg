import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/feed_network.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/screens/components/comic_list.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/feed_prefetch_controller.dart';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Offline pager reset test rejects network');
}

List<ComicSimple> _longRowComics(int page, int count) {
  return List<ComicSimple>.generate(
    count,
    (index) => ComicSimple(
      id: page * 1000 + index + 1,
      cover: '',
      title: '第$page页-用于分页滚动回归的长标题作品-${index + 1}',
      favouriteId: 0,
    ),
    growable: false,
  );
}

FetchComicResult _pageResult(int page, List<ComicSimple> comics) {
  return FetchComicResult(comics: comics, currentPage: page, maxPage: 3);
}

void main() {
  Directory? root;
  HttpOverrides? originalOverrides;

  setUp(() {
    root = null;
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline cover fixture'),
    );
    resetContentConvertForTest();
  });

  tearDown(() async {
    cache.resetImageCacheForTest();
    HttpOverrides.global = originalOverrides;
    await closeStorage();
    final dir = root;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  Future<void> initPagerEnv(WidgetTester tester, String prefix) async {
    tester.view.physicalSize = const Size(410, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp(prefix);
      root = dir;
      await initStorage(root: dir.path);
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.pager.toString(),
      );
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await writeProperty('pager_column_number', '1');
      await writeProperty('showViewedMark', 'false');
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
    });
  }

  Future<void> prepareEagerNetwork(
    WidgetTester tester,
    FeedNetworkPolicy policy,
  ) async {
    await tester.runAsync(() async {
      await policy.ensureInitialized();
      policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
      policy.debugSetKind(FeedNetworkKind.wifi);
      await Future<void>.delayed(Duration.zero);
    });
  }

  ComicPagerTestDependencies dependenciesFor(FeedNetworkPolicy policy) {
    return ComicPagerTestDependencies(
      enqueue: (_) async {},
      networkPolicy: policy,
      coverBuilder: (context, comic) => const SizedBox.shrink(),
    );
  }

  Finder pagerScrollable() => find.descendant(
    of: find.byType(ComicPager),
    matching: find.byType(Scrollable),
  );

  double pagerPixels(WidgetTester tester) =>
      tester.state<ScrollableState>(pagerScrollable()).position.pixels;

  Future<void> unmountAndDispose(
    WidgetTester tester,
    FeedNetworkPolicy policy,
  ) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(() async {
      policy.dispose();
      await Future<void>.delayed(Duration.zero);
    });
  }

  testWidgets(
    'pager mode without external controller loads page 2 with its first row at top',
    (tester) async {
      await initPagerEnv(tester, 'pager_reset44_success_');
      final page1 = _longRowComics(1, 16);
      final page2 = _longRowComics(2, 16);
      final requested = <int>[];
      final networkPolicy = FeedNetworkPolicy.forTesting(
        loadProperty: () async => 'false',
        saveProperty: (_) async {},
        monitorNetwork: false,
      );

      try {
        await prepareEagerNetwork(tester, networkPolicy);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                prefetchConfig: const FeedPrefetchConfig(enabled: true),
                testDependencies: dependenciesFor(networkPolicy),
                onPage: (page) async {
                  requested.add(page);
                  return _pageResult(page, page == 1 ? page1 : page2);
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(requested, [1]);
        expect(find.text('第 1 / 3 页'), findsOneWidget);

        final scrollable = pagerScrollable();
        await tester.drag(scrollable, const Offset(0, -600));
        await tester.pump();
        expect(requested, [1, 2]);
        await tester.pumpAndSettle();
        expect(pagerPixels(tester), greaterThan(300));

        await tester.tap(find.text('下一页'));
        await tester.pumpAndSettle();

        expect(find.text('第 2 / 3 页'), findsOneWidget);
        expect(requested, [1, 2]);
        expect(pagerPixels(tester), 0.0);
        final viewportTop = tester.getTopLeft(scrollable).dy;
        final firstRowTop = tester.getTopLeft(find.text(page2.first.title)).dy;
        expect(firstRowTop - viewportTop, lessThan(120));
        expect(find.text(page1.first.title), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await unmountAndDispose(tester, networkPolicy);
      }
    },
  );

  testWidgets(
    'pager mode page 2 failure keeps page 1 position and retry loads page 2 at top',
    (tester) async {
      await initPagerEnv(tester, 'pager_reset44_failure_');
      final page1 = _longRowComics(1, 16);
      final page2 = _longRowComics(2, 16);
      final requested = <int>[];
      var failPage2 = true;
      final networkPolicy = FeedNetworkPolicy.forTesting(
        loadProperty: () async => 'false',
        saveProperty: (_) async {},
        monitorNetwork: false,
      );

      try {
        await prepareEagerNetwork(tester, networkPolicy);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                prefetchConfig: const FeedPrefetchConfig(enabled: true),
                testDependencies: dependenciesFor(networkPolicy),
                onPage: (page) async {
                  requested.add(page);
                  if (page == 2 && failPage2) {
                    throw const SocketException('Offline page 2 failure');
                  }
                  return _pageResult(page, page == 1 ? page1 : page2);
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(requested, [1]);

        final scrollable = pagerScrollable();
        await tester.drag(scrollable, const Offset(0, -500));
        await tester.pump();
        expect(requested, [1, 2]);
        await tester.pumpAndSettle();

        final page1Offset = pagerPixels(tester);
        expect(page1Offset, greaterThan(100));
        final list = tester.widget<ComicList>(find.byType(ComicList));
        expect(list.data.map((item) => item.id).toList(), [
          for (final item in page1) item.id,
        ]);
        expect(find.byType(ContentError), findsNothing);
        expect(find.text('第 1 / 3 页'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 200));
        expect(pagerPixels(tester), page1Offset);

        failPage2 = false;
        await tester.tap(find.text('下一页'));
        await tester.pumpAndSettle();

        expect(find.text('第 2 / 3 页'), findsOneWidget);
        expect(pagerPixels(tester), 0.0);
        expect(find.text(page2.first.title), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await unmountAndDispose(tester, networkPolicy);
      }
    },
  );
}
