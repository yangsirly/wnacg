import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/category_picker_sheet.dart'
    show categoryPickerAllOptionKey, categoryPickerSheetKey;
import 'package:wnacg/screens/components/feed_prefetch_controller.dart'
    show FeedVisibilityScope;
import 'package:wnacg/screens/components/quick_resume.dart';
import 'package:wnacg/screens/home_screen.dart';

const String _testHost = 'https://www.wnacg.buzz';
const String _uploaderPage1 = '/albums-user-uid-42.html';
const String _uploaderPage2 = '/albums-user-uid-42-cursor-alpha.html';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline R05 test disables direct network');
  }
}

http.Response _utf8Html(String body) {
  return http.Response.bytes(
    utf8.encode(body),
    200,
    headers: const <String, String>{
      'content-type': 'text/html; charset=utf-8',
    },
  );
}

const String _minimalHomeHtml = '''
<!doctype html>
<html>
<body>
  <div class="title_sort">
    <div class="title_h2">最新<em>更新</em></div>
    <div class="r"><a href="/albums.html" title="最新更新">更多&gt;&gt;</a></div>
  </div>
  <div class="bodywrap">
    <div class="grid">
      <div class="gallary_wrap">
        <ul class="cc">
          <li class="li gallary_item">
            <div class="pic_box">
              <a href="/photos-index-aid-70001.html" title="首页测试本">
                <img alt="首页测试本" src="https://t4.cdn.example.test/cover_70001.webp">
              </a>
            </div>
            <div class="info">
              <div class="title">
                <a href="/photos-index-aid-70001.html" title="首页测试本">首页测试本</a>
              </div>
              <div class="info_col">2026-12-13, 12張圖片</div>
            </div>
          </li>
        </ul>
      </div>
    </div>
  </div>
</body>
</html>
''';

const String _minimalAlbumsHtml = '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap"><ul class="cc">
    <li class="li gallary_item">
      <div class="pic_box">
        <a href="/photos-index-aid-70002.html" title="列表测试本">
          <img src="https://t4.cdn.example.test/cover_70002.webp" />
        </a>
      </div>
      <div class="info">
        <div class="title">
          <a href="/photos-index-aid-70002.html">列表测试本</a>
        </div>
      </div>
    </li>
  </ul></div>
  <div class="paginator"><span class="thispage">1</span></div>
</body>
</html>
''';

String _uploaderPageHtml({
  required int id,
  required String title,
  required int page,
  String? nextPath,
}) {
  final nextHtml = nextPath == null
      ? ''
      : '<span class="next"><a href="$nextPath">下一页</a></span>';
  return '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap"><ul class="cc">
    <li class="gallary_item">
      <div class="pic_box">
        <a href="/photos-index-aid-$id.html" title="$title">
          <img src="/cover/$id.webp" />
        </a>
      </div>
      <div class="info">
        <div class="title">
          <a href="/photos-index-aid-$id.html">$title</a>
        </div>
      </div>
    </li>
  </ul></div>
  <div class="paginator"><span class="thispage">$page</span>$nextHtml</div>
</body>
</html>
''';
}

class _TabbedQuickResumeHarness extends StatefulWidget {
  final Widget homeTab;
  final Widget browserTab;

  const _TabbedQuickResumeHarness({
    required this.homeTab,
    required this.browserTab,
  });

  @override
  State<_TabbedQuickResumeHarness> createState() =>
      _TabbedQuickResumeHarnessState();
}

class _TabbedQuickResumeHarnessState extends State<_TabbedQuickResumeHarness> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      widget.homeTab,
      widget.browserTab,
      const Scaffold(body: Center(child: Text('OtherTab'))),
    ];
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: [
          for (var i = 0; i < pages.length; i++)
            TickerMode(
              enabled: _index == i,
              child: FeedVisibilityScope(
                isActive: _index == i,
                child: pages[i],
              ),
            ),
        ],
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _index,
        onTap: (next) => setState(() => _index = next),
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.home), label: 'TabHome'),
          BottomNavigationBarItem(icon: Icon(Icons.update), label: 'TabUpdate'),
          BottomNavigationBarItem(icon: Icon(Icons.book), label: 'TabOther'),
        ],
      ),
    );
  }
}

class _ControllerHarness extends StatefulWidget {
  final Future<void> Function(
    BuildContext context, {
    VoidCallback? onUnavailable,
  })
  launchAction;
  final void Function(QuickResumeRefreshController controller) onCreated;

  const _ControllerHarness({
    required this.launchAction,
    required this.onCreated,
  });

  @override
  State<_ControllerHarness> createState() => _ControllerHarnessState();
}

class _ControllerHarnessState extends State<_ControllerHarness> {
  late final QuickResumeRefreshController _controller;

  @override
  void initState() {
    super.initState();
    _controller = QuickResumeRefreshController(
      owner: 'harness',
      launchAction: widget.launchAction,
      onStateChanged: () {
        if (mounted) {
          setState(() {});
        }
      },
    );
    widget.onCreated(_controller);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller.syncDependencies(context);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Text(
        'has:${_controller.hasQuickResume},opening:${_controller.opening}',
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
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
        (value) {
          result = value;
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
      await tester.pump(const Duration(milliseconds: 20));
    }
    if (error != null) {
      Error.throwWithStackTrace(error!, stackTrace ?? StackTrace.current);
    }
    return result as T;
  }

  Future<void> drainCycles(WidgetTester tester, {int cycles = 5}) async {
    for (var i = 0; i < cycles; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < timeout) {
      await tester.pump();
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 25));
      if (predicate()) return;
    }
    fail('Condition not satisfied within ${timeout.inMilliseconds}ms.');
  }

  Future<void> initEnv(
    WidgetTester tester,
    String prefix, {
    PagerControllerMode pagerMode = PagerControllerMode.stream,
  }) async {
    final dir = await runRealAsync<Directory>(
      tester,
      () => Directory.systemTemp.createTemp(prefix),
    );
    tempDirs.add(dir);
    await runRealAsync<void>(tester, () async {
      await initStorage(root: dir.path);
      await writeProperty('host', _testHost);
      await writeProperty('pager_controller_mode', pagerMode.toString());
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await writeProperty('show_viewed_mark', 'false');
      await host_config.initHost();
      await initTheme();
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initContentConvert();
    });
  }

  Future<void> unmountAndFlush(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await drainCycles(tester, cycles: 5);
  }

  setUp(() {
    testZone = Zone.current;
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline R05 image cache disabled'),
    );
    setQuickResumeSnapshotLoaderForTest(null);
    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() async {
    setQuickResumeSnapshotLoaderForTest(null);
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    resetContentConvertForTest();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
    PaintingBinding.instance.imageCache.clear();
    for (final dir in List<Directory>.from(tempDirs)) {
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    tempDirs.clear();
  });

  testWidgets(
    'HomeScreen defers quick-resume probes while covered and refreshes once on return',
    (tester) async {
      await initEnv(tester, 'wnacg_r05_home_');
      site.setSiteHttpClient(
        MockClient((request) async => _utf8Html(_minimalHomeHtml)),
      );

      var homeProbes = 0;
      setQuickResumeSnapshotLoaderForTest((owner) {
        if (owner == 'home') {
          homeProbes++;
        }
        return loadQuickResumeSnapshot();
      });
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const HomeScreen(),
        ),
      );
      await pumpUntil(
        tester,
        () => homeProbes == 1 && find.text('最新更新').evaluate().isNotEmpty,
      );
      expect(find.byKey(quickResumeButtonKey), findsNothing);

      final navigator = Navigator.of(tester.element(find.byType(HomeScreen)));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Center(child: Text('Reader'))),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await pumpUntil(tester, () => find.text('Reader').evaluate().isNotEmpty);

      await runRealAsync<void>(tester, () async {
        await methods.saveViewInfo(
          const ComicSimple(
            id: 71001,
            cover: 'https://t4.cdn.example.test/c_71001.webp',
            title: '翻页测试本',
            favouriteId: 0,
          ),
        );
        for (var page = 1; page <= 7; page++) {
          await methods.updateViewLog(71001, page);
        }
      });
      await drainCycles(tester);
      expect(
        homeProbes,
        1,
        reason: 'Covered HomeScreen must not query quick resume on page turns',
      );

      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await pumpUntil(
        tester,
        () =>
            find.text('Reader').evaluate().isEmpty &&
            find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
      );
      await drainCycles(tester, cycles: 3);

      expect(homeProbes, 2);
      expect(find.byKey(quickResumeButtonKey), findsOneWidget);
      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'inactive tabs skip quick-resume probes across history updates and didPopNext, then flush once on activation',
    (tester) async {
      await initEnv(tester, 'wnacg_r05_tabs_');
      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.path == '/' || request.url.path.isEmpty) {
            return _utf8Html(_minimalHomeHtml);
          }
          return _utf8Html(_minimalAlbumsHtml);
        }),
      );

      var homeProbes = 0;
      var browserProbes = 0;
      setQuickResumeSnapshotLoaderForTest((owner) {
        if (owner == 'home') {
          homeProbes++;
        } else if (owner == 'browser') {
          browserProbes++;
        }
        return loadQuickResumeSnapshot();
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const _TabbedQuickResumeHarness(
            homeTab: HomeScreen(),
            browserTab: BrowserScreen(inMainTab: true),
          ),
        ),
      );
      await pumpUntil(
        tester,
        () => homeProbes == 1 && find.text('最新更新').evaluate().isNotEmpty,
      );
      await drainCycles(tester, cycles: 3);
      expect(
        browserProbes,
        0,
        reason: 'Inactive BrowserScreen tab must not probe on initial mount',
      );

      // Switch to BrowserScreen tab -> Updates no longer runs any quick-resume probe.
      await tester.tap(find.text('TabUpdate'));
      await tester.pump();
      await pumpUntil(
        tester,
        () => find
            .descendant(
              of: find.byType(AppBar),
              matching: find.text('更新'),
            )
            .evaluate()
            .isNotEmpty,
      );
      await drainCycles(tester, cycles: 3);
      expect(
        browserProbes,
        0,
        reason: 'Updates tab must not issue any quick-resume probes',
      );
      expect(homeProbes, 1);

      // Push covering route from BrowserScreen tab, emit multiple history writes.
      final navigator =
          Navigator.of(tester.element(find.byType(_TabbedQuickResumeHarness)));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(
            builder: (_) =>
                const Scaffold(body: Center(child: Text('ReaderOverlay'))),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await pumpUntil(
        tester,
        () => find.text('ReaderOverlay').evaluate().isNotEmpty,
      );

      await runRealAsync<void>(tester, () async {
        await methods.saveViewInfo(
          const ComicSimple(
            id: 72001,
            cover: 'https://t4.cdn.example.test/c_72001.webp',
            title: '切标签续读本',
            favouriteId: 0,
          ),
        );
        for (var page = 1; page <= 4; page++) {
          await methods.updateViewLog(72001, page);
        }
      });
      await drainCycles(tester);
      expect(homeProbes, 1);
      expect(browserProbes, 0);

      // Pop back to TabUpdate: Updates still issues zero probes and renders no quick resume; inactive HomeScreen stays deferred.
      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await drainCycles(tester, cycles: 3);
      expect(browserProbes, 0);
      expect(find.byKey(quickResumeButtonKey), findsNothing);
      expect(
        homeProbes,
        1,
        reason: 'Inactive HomeScreen tab must stay deferred after didPopNext',
      );

      // Switch back to TabHome -> HomeScreen flushes exactly once.
      await tester.tap(find.text('TabHome'));
      await tester.pump();
      await pumpUntil(
        tester,
        () =>
            homeProbes == 2 &&
            find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
      );
      await drainCycles(tester, cycles: 3);
      expect(homeProbes, 2);

      // Clean tab switch without history changes triggers zero extra probes.
      await tester.tap(find.text('TabOther'));
      await tester.pump();
      await drainCycles(tester, cycles: 2);
      await tester.tap(find.text('TabHome'));
      await tester.pump();
      await drainCycles(tester, cycles: 3);
      expect(homeProbes, 2);

      // Clearing history while both tabs are inactive defers until HomeScreen is shown again.
      await tester.tap(find.text('TabOther'));
      await tester.pump();
      await runRealAsync<void>(tester, () => methods.clearHistory());
      await drainCycles(tester, cycles: 3);
      expect(homeProbes, 2);
      expect(browserProbes, 0);

      await tester.tap(find.text('TabHome'));
      await tester.pump();
      await pumpUntil(
        tester,
        () =>
            homeProbes == 3 &&
            find.byKey(quickResumeButtonKey).evaluate().isEmpty,
      );
      expect(homeProbes, 3);
      expect(browserProbes, 0);
      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'BrowserScreen skips quick-resume probes in tag, category, and uploader modes while preserving M08 uploader pagination',
    (tester) async {
      await initEnv(
        tester,
        'wnacg_r05_modes_',
        pagerMode: PagerControllerMode.pager,
      );
      await runRealAsync<void>(tester, () async {
        await methods.saveViewInfo(
          const ComicSimple(
            id: 73001,
            cover: 'https://t4.cdn.example.test/c_73001.webp',
            title: '已有历史本',
            favouriteId: 0,
          ),
        );
      });

      final uploaderRequests = <String>[];
      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.path == _uploaderPage1) {
            uploaderRequests.add(request.url.path);
            return _utf8Html(
              _uploaderPageHtml(
                id: 74001,
                title: 'up-p1',
                page: 1,
                nextPath: _uploaderPage2,
              ),
            );
          }
          if (request.url.path == _uploaderPage2) {
            uploaderRequests.add(request.url.path);
            return _utf8Html(
              _uploaderPageHtml(
                id: 74002,
                title: 'up-p2',
                page: 2,
              ),
            );
          }
          return _utf8Html(_minimalAlbumsHtml);
        }),
      );

      // 1) Tag BrowserScreen: zero quick-resume probes across mount, history writes, and route pop.
      var tagProbes = 0;
      setQuickResumeSnapshotLoaderForTest((_) {
        tagProbes++;
        return loadQuickResumeSnapshot();
      });
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const BrowserScreen(
            key: ValueKey<String>('r05_tag_browser'),
            tag: '纯爱',
          ),
        ),
      );
      await pumpUntil(tester, () => find.text('列表测试本').evaluate().isNotEmpty);
      await runRealAsync<void>(tester, () => methods.updateViewLog(73001, 2));
      final tagNav = Navigator.of(tester.element(find.byType(BrowserScreen)));
      unawaited(
        tagNav.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('TagOverlay')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      tagNav.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await drainCycles(tester, cycles: 3);
      expect(tagProbes, 0);
      expect(find.byKey(quickResumeButtonKey), findsNothing);
      await unmountAndFlush(tester);

      // 2) Category BrowserScreen: zero quick-resume probes while category filter is active
      // and still zero when switched back to 全部漫画.
      var cateProbes = 0;
      setQuickResumeSnapshotLoaderForTest((_) {
        cateProbes++;
        return loadQuickResumeSnapshot();
      });
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const BrowserScreen(
            key: ValueKey<String>('r05_cate_browser'),
            cate: '5',
          ),
        ),
      );
      await pumpUntil(tester, () => find.text('列表测试本').evaluate().isNotEmpty);
      await runRealAsync<void>(tester, () => methods.updateViewLog(73001, 3));
      await drainCycles(tester, cycles: 3);
      expect(cateProbes, 0);
      expect(find.byKey(quickResumeButtonKey), findsNothing);

      await tester.tap(find.byKey(browserCategoryActionKey));
      await tester.pump(const Duration(milliseconds: 300));
      await pumpUntil(
        tester,
        () => find.byKey(categoryPickerSheetKey).evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(categoryPickerAllOptionKey));
      await tester.pump(const Duration(milliseconds: 300));
      await pumpUntil(
        tester,
        () => find
            .descendant(
              of: find.byType(AppBar),
              matching: find.text('更新'),
            )
            .evaluate()
            .isNotEmpty,
      );
      await drainCycles(tester, cycles: 3);
      expect(cateProbes, 0);
      expect(find.byKey(quickResumeButtonKey), findsNothing);
      await unmountAndFlush(tester);

      // 3) Uploader BrowserScreen: zero quick-resume probes + M08 forward/backward pagination intact.
      var uploaderProbes = 0;
      setQuickResumeSnapshotLoaderForTest((_) {
        uploaderProbes++;
        return loadQuickResumeSnapshot();
      });
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const BrowserScreen(
            key: ValueKey<String>('r05_uploader_browser'),
            uploader: Uploader(
              name: '测试作者',
              uid: '42',
              listPath: _uploaderPage1,
            ),
            uploaderOrigin: _testHost,
          ),
        ),
      );
      await pumpUntil(tester, () => find.text('up-p1').evaluate().isNotEmpty);
      expect(uploaderRequests, <String>[_uploaderPage1]);

      await tester.tap(find.text('下一页'));
      await pumpUntil(tester, () => find.text('up-p2').evaluate().isNotEmpty);
      expect(uploaderRequests, <String>[_uploaderPage1, _uploaderPage2]);

      await runRealAsync<void>(tester, () async {
        await methods.updateViewLog(73001, 4);
        await methods.updateViewLog(73001, 5);
      });
      await drainCycles(tester, cycles: 3);

      await tester.tap(find.text('上一页'));
      await pumpUntil(tester, () => find.text('up-p1').evaluate().isNotEmpty);
      expect(
        uploaderRequests,
        <String>[_uploaderPage1, _uploaderPage2, _uploaderPage1],
      );
      expect(uploaderProbes, 0);
      expect(find.byKey(quickResumeButtonKey), findsNothing);

      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'late async completion after invalidation never hangs in-flight state or clobbers return result',
    (tester) async {
      await initEnv(tester, 'wnacg_r05_late_async_');
      site.setSiteHttpClient(
        MockClient((request) async => _utf8Html(_minimalHomeHtml)),
      );

      // Part A: HomeScreen invalidates an in-flight probe on cover; late stale null
      // completion after return must not overwrite the fresh quick-resume button.
      var homeProbes = 0;
      final lateHomeCompleter = Completer<QuickResumeSnapshot?>();
      setQuickResumeSnapshotLoaderForTest((owner) {
        if (owner != 'home') {
          return loadQuickResumeSnapshot();
        }
        homeProbes++;
        if (homeProbes == 1) {
          return lateHomeCompleter.future;
        }
        return loadQuickResumeSnapshot();
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: const HomeScreen(),
        ),
      );
      await pumpUntil(
        tester,
        () => homeProbes == 1 && find.text('最新更新').evaluate().isNotEmpty,
      );
      expect(find.byKey(quickResumeButtonKey), findsNothing);

      final homeNav = Navigator.of(tester.element(find.byType(HomeScreen)));
      unawaited(
        homeNav.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('CoverDuringLoad')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await runRealAsync<void>(tester, () async {
        await methods.saveViewInfo(
          const ComicSimple(
            id: 75001,
            cover: 'https://t4.cdn.example.test/c_75001.webp',
            title: '延迟完成保护本',
            favouriteId: 0,
          ),
        );
        await methods.updateViewLog(75001, 2);
      });
      await drainCycles(tester, cycles: 3);
      expect(homeProbes, 1);

      homeNav.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await pumpUntil(
        tester,
        () =>
            homeProbes == 2 &&
            find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
      );

      lateHomeCompleter.complete(null);
      await drainCycles(tester, cycles: 3);
      expect(homeProbes, 2);
      expect(
        find.byKey(quickResumeButtonKey),
        findsOneWidget,
        reason: 'Late invalidated null completion must not hide fresh button',
      );
      await unmountAndFlush(tester);

      // Part B: Invalidating an in-flight probe clears in-flight state immediately;
      // stale completion never clobbers a newer probe or blocks error-tap recovery.
      var harnessProbes = 0;
      Completer<QuickResumeSnapshot?>? heldProbe;
      setQuickResumeSnapshotLoaderForTest((_) {
        harnessProbes++;
        final next = heldProbe;
        if (next != null) {
          heldProbe = null;
          return next.future;
        }
        return loadQuickResumeSnapshot();
      });

      late QuickResumeRefreshController controller;
      var throwOnTap = false;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: _ControllerHarness(
            onCreated: (c) => controller = c,
            launchAction: (context, {onUnavailable}) async {
              if (throwOnTap) {
                throw StateError('Simulated tap failure before push');
              }
            },
          ),
        ),
      );
      await pumpUntil(
        tester,
        () => harnessProbes == 1 && controller.hasQuickResume,
      );
      expect(controller.hasInFlightRefreshForTest, isFalse);

      // Hold probe #2, invalidate via setSupported(false), verify in-flight clears immediately.
      final staleProbe = Completer<QuickResumeSnapshot?>();
      heldProbe = staleProbe;
      controller.requestRefresh();
      await tester.pump();
      expect(harnessProbes, 2);
      expect(controller.hasInFlightRefreshForTest, isTrue);

      controller.setSupported(false);
      expect(
        controller.hasInFlightRefreshForTest,
        isFalse,
        reason: 'Invalidating sequence must clear active in-flight status',
      );

      // Re-enable -> starts probe #3; late completion of probe #2 must not clobber probe #3.
      final freshProbe = Completer<QuickResumeSnapshot?>();
      heldProbe = freshProbe;
      controller.setSupported(true);
      await tester.pump();
      expect(harnessProbes, 3);
      expect(controller.hasInFlightRefreshForTest, isTrue);

      staleProbe.complete(null);
      await drainCycles(tester, cycles: 2);
      expect(controller.hasInFlightRefreshForTest, isTrue);
      expect(controller.hasQuickResume, isTrue);

      final realSnapshot = await runRealAsync<QuickResumeSnapshot?>(
        tester,
        () => loadQuickResumeSnapshot(),
      );
      freshProbe.complete(realSnapshot);
      await drainCycles(tester, cycles: 2);
      expect(controller.hasInFlightRefreshForTest, isFalse);
      expect(controller.hasQuickResume, isTrue);

      // Remove DB rows without historyChanges, then fail handleTap without route push ->
      // finally block must still recover and refresh button state to false.
      await runRealAsync<void>(tester, () async {
        await db.delete('view_log');
      });
      throwOnTap = true;
      final harnessContext = tester.element(find.byType(_ControllerHarness));
      Object? tapError;
      try {
        await controller.handleTap(harnessContext, canLaunch: true);
      } on StateError catch (e) {
        tapError = e;
      }
      expect(tapError, isA<StateError>());
      expect(controller.opening, isFalse);
      await pumpUntil(
        tester,
        () => harnessProbes == 4 && !controller.hasQuickResume,
      );
      expect(controller.hasInFlightRefreshForTest, isFalse);
      await unmountAndFlush(tester);
    },
  );

  testWidgets(
    'quick-resume tap return runs exactly one probe on both fast and settled pops',
    (tester) async {
      await initEnv(tester, 'wnacg_r05_tap_return_');
      await runRealAsync<void>(tester, () async {
        await methods.saveViewInfo(
          const ComicSimple(
            id: 76001,
            cover: 'https://t4.cdn.example.test/c_76001.webp',
            title: '返回去重测试本',
            favouriteId: 0,
          ),
        );
      });

      var harnessProbes = 0;
      setQuickResumeSnapshotLoaderForTest((_) {
        harnessProbes++;
        return loadQuickResumeSnapshot();
      });

      late QuickResumeRefreshController controller;
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          home: _ControllerHarness(
            onCreated: (c) => controller = c,
            launchAction: (context, {onUnavailable}) async {
              await Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('LaunchedReader')),
                ),
              );
            },
          ),
        ),
      );
      await pumpUntil(
        tester,
        () => harnessProbes == 1 && controller.hasQuickResume,
      );

      final harnessContext = tester.element(find.byType(_ControllerHarness));

      // 1) Fast pop before push transition settles (TickerMode still true).
      final fastTap = controller.handleTap(harnessContext, canLaunch: true);
      await tester.pump();
      await runRealAsync<void>(tester, () => methods.updateViewLog(76001, 2));
      expect(harnessProbes, 1);

      Navigator.of(harnessContext).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await fastTap;
      await drainCycles(tester, cycles: 3);
      expect(controller.opening, isFalse);
      expect(
        harnessProbes,
        2,
        reason: 'Fast tap-return must not duplicate probes between didPopNext and finally',
      );

      // 2) Settled pop after push transition completes (TickerMode became false).
      final settledTap = controller.handleTap(harnessContext, canLaunch: true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await drainCycles(tester, cycles: 3);
      await runRealAsync<void>(tester, () async {
        await methods.updateViewLog(76001, 3);
        await methods.updateViewLog(76001, 4);
      });
      await drainCycles(tester, cycles: 2);
      expect(harnessProbes, 2);

      Navigator.of(harnessContext).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await settledTap;
      await drainCycles(tester, cycles: 3);
      expect(controller.opening, isFalse);
      expect(
        harnessProbes,
        3,
        reason: 'Settled tap-return must execute exactly one probe after TickerMode resumes',
      );

      await unmountAndFlush(tester);
    },
  );
}
