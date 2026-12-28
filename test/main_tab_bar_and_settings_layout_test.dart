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
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/components/main_tab_header.dart';
import 'package:wnacg/screens/components/quick_resume.dart';
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/rank_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

class _RejectNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Offline layout regression fixture');
}

http.Response _utf8Html(String body) {
  return http.Response.bytes(
    utf8.encode(body),
    200,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

const String _homeHtml = '''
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
              <a href="/photos-index-aid-80001.html" title="首页示例">
                <img alt="首页示例" src="https://t4.cdn.example.test/cover_80001.webp" />
              </a>
            </div>
            <div class="info">
              <div class="title"><a href="/photos-index-aid-80001.html">首页示例</a></div>
            </div>
          </li>
        </ul>
      </div>
    </div>
  </div>
</body>
</html>
''';

const String _listHtml = '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-80002.html" title="列表示例">
            <img src="https://t4.cdn.example.test/cover_80002.webp" />
          </a>
        </div>
        <div class="info">
          <div class="title"><a href="/photos-index-aid-80002.html">列表示例</a></div>
        </div>
      </li>
    </ul>
  </div>
  <div class="paginator"><span class="thispage">1</span></div>
</body>
</html>
''';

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

  Future<Directory> initEnv(WidgetTester tester, String suffix) async {
    final dir = await runRealAsync<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_layout43_$suffix'),
    );
    tempDirs.add(dir);
    await runRealAsync<void>(tester, () async {
      await initStorage(root: dir.path);
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.stream.toString(),
      );
      await writeProperty('pager_column_number', '2');
      await host_config.initHost();
      await initTheme();
      await initVersion();
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initDownloadThreadCount();
      await initContentConvert();
      await initNoReaderAnime();
      await initFullScreenPageNumber();
      await initViewLogClean();
      await initAutoCleanConfig();
      if (Platform.isAndroid || Platform.isIOS) await initAppOrientation();
      if (Platform.isAndroid) await initVolumeController();
    });
    return dir;
  }

  setUp(() {
    testZone = Zone.current;
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectNetwork();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline image cache'),
    );
    login_state.resetLoginStateForTest();
    setQuickResumeSnapshotLoaderForTest(null);
    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() async {
    setQuickResumeSnapshotLoaderForTest(null);
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
    resetContentConvertForTest();
    await closeStorage();
    HttpOverrides.global = previousHttpOverrides;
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
    '4 main tabs share unified bar order without three-bars/overflow layout menus or Updates quick-resume work on 320dp',
    (tester) async {
      await initEnv(tester, 'tabs_320_');
      await runRealAsync<void>(tester, () async {
        await methods.saveViewInfo(
          const ComicSimple(
            id: 81001,
            cover: 'https://t4.cdn.example.test/cover_81001.webp',
            title: '续读测试作品',
            favouriteId: 0,
          ),
        );
      });

      final probeOwners = <String>[];
      setQuickResumeSnapshotLoaderForTest((owner) {
        probeOwners.add(owner);
        return loadQuickResumeSnapshot();
      });

      site.setSiteHttpClient(
        MockClient((request) async {
          if (request.url.path == '/' || request.url.path.isEmpty) {
            return _utf8Html(_homeHtml);
          }
          return _utf8Html(_listHtml);
        }),
      );

      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [routeObserver],
          theme: lightTheme,
          home: const AppScreen(),
        ),
      );
      await pumpUntil(
        tester,
        () =>
            find.text('最新更新').evaluate().isNotEmpty &&
            find.byKey(quickResumeButtonKey).evaluate().isNotEmpty,
      );

      void expectCleanBar({
        required Finder screen,
        required List<Key> orderedActionKeys,
      }) {
        final appBarFinder = find.descendant(
          of: screen,
          matching: find.byType(AppBar),
        );
        expect(appBarFinder, findsOneWidget);
        expect(tester.widget<AppBar>(appBarFinder).centerTitle, isFalse);
        expect(
          find.descendant(of: appBarFinder, matching: find.byIcon(Icons.menu)),
          findsNothing,
        );
        expect(
          find.descendant(
            of: appBarFinder,
            matching: find.byIcon(Icons.document_scanner),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: appBarFinder,
            matching: find.byKey(mainTabOverflowActionKey),
          ),
          findsNothing,
        );
        Rect? previous;
        for (final key in orderedActionKeys) {
          final target = find.descendant(
            of: appBarFinder,
            matching: find.byKey(key),
          );
          expect(target, findsOneWidget);
          final rect = tester.getRect(target);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(320));
          if (previous != null) {
            expect(previous.left, lessThan(rect.left));
          }
          previous = rect;
        }
      }

      // 1) Home: keeps quick resume + unified order [category, search, settings].
      expectCleanBar(
        screen: find.byType(HomeScreen),
        orderedActionKeys: const <Key>[
          homeCategoryActionKey,
          mainTabSearchActionKey,
          mainTabSettingsActionKey,
        ],
      );
      expect(probeOwners, equals(<String>['home']));

      // 2) Updates: no quick resume button and zero quick-resume probes.
      await tester.tap(
        find.descendant(
          of: find.byKey(mainBottomNavKey),
          matching: find.text('更新'),
        ),
      );
      await pumpUntil(
        tester,
        () =>
            find.byType(BrowserScreen).evaluate().isNotEmpty &&
            find.text('列表示例').evaluate().isNotEmpty,
      );
      expectCleanBar(
        screen: find.byType(BrowserScreen),
        orderedActionKeys: const <Key>[
          browserCategoryActionKey,
          mainTabSearchActionKey,
          mainTabSettingsActionKey,
        ],
      );
      expect(
        find.descendant(
          of: find.byType(BrowserScreen),
          matching: find.byKey(quickResumeButtonKey),
        ),
        findsNothing,
      );
      expect(probeOwners, equals(<String>['home']));

      // 3) Rank: preserves position bookmark + period tabs, removes layout overflow.
      await tester.tap(
        find.descendant(
          of: find.byKey(mainBottomNavKey),
          matching: find.text('排行'),
        ),
      );
      await pumpUntil(
        tester,
        () =>
            find.byType(RankScreen).evaluate().isNotEmpty &&
            find.text('日榜').evaluate().isNotEmpty,
      );
      expectCleanBar(
        screen: find.byType(RankScreen),
        orderedActionKeys: const <Key>[
          rankPositionActionKey,
          mainTabSearchActionKey,
          mainTabSettingsActionKey,
        ],
      );
      expect(find.text('年榜'), findsOneWidget);

      // 4) Bookshelf: trailing settings, no layout overflow menu, local routes intact.
      await tester.tap(
        find.descendant(
          of: find.byKey(mainBottomNavKey),
          matching: find.text('我的书架'),
        ),
      );
      await tester.pumpAndSettle();
      expectCleanBar(
        screen: find.byType(FavouriteScreen),
        orderedActionKeys: const <Key>[
          favouriteRecommendEntryKey,
          mainTabSettingsActionKey,
        ],
      );
      expect(find.byKey(favouriteHistoryEntryKey), findsOneWidget);
      expect(find.byKey(favouriteLocalReadingListsEntryKey), findsOneWidget);
      expect(find.byKey(favouriteDownloadsEntryKey), findsOneWidget);
      expect(
        find.byKey(const Key('FAVOURITE_LOCAL_SHELF_ENTRY')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(seconds: 10));
    },
  );

  testWidgets(
    'SettingsScreen hosts view mode, controller mode, and grid-only 1-3 columns with persistence on 320dp',
    (tester) async {
      final root = await initEnv(tester, 'settings_layout_');

      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      Widget settingsApp() => MaterialApp(
        theme: lightTheme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: const SettingsScreen(),
      );

      await tester.pumpWidget(settingsApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(settingsCategoryAppearanceKey));
      await tester.pumpAndSettle();

      final scrollable = find
          .descendant(
            of: find.byType(SettingsCategoryScreen),
            matching: find.byType(Scrollable),
          )
          .first;

      Future<void> bringIntoView(Finder tile, {double delta = 120}) async {
        if (tile.evaluate().isEmpty) {
          await tester.scrollUntilVisible(tile, delta, scrollable: scrollable);
        }
        await tester.ensureVisible(tile);
        await tester.pumpAndSettle();
      }

      final viewTile = find.byKey(settingsPagerViewModeKey);
      final controllerTile = find.byKey(settingsPagerControllerModeKey);
      final columnTile = find.byKey(settingsPagerColumnNumberKey);

      await bringIntoView(viewTile);
      expect(
        find.descendant(of: viewTile, matching: find.text('详情')),
        findsOneWidget,
      );
      await bringIntoView(controllerTile);
      expect(
        find.descendant(of: controllerTile, matching: find.text('流式')),
        findsOneWidget,
      );
      await bringIntoView(columnTile);

      // Detail mode disables column count and tapping opens no dialog.
      final disabledColumnWidget = tester.widget<ListTile>(columnTile);
      expect(disabledColumnWidget.enabled, isFalse);
      expect(disabledColumnWidget.onTap, isNull);
      await tester.tap(columnTile, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);

      // Switch view mode from 详情 -> 封面: column count becomes enabled at 2 列.
      await bringIntoView(viewTile, delta: -120);
      await tester.tap(viewTile);
      await tester.pumpAndSettle();
      await tester.tap(find.text('封面'));
      await pumpUntil(
        tester,
        () => currentPagerViewMode == PagerViewMode.cover,
      );
      await tester.pumpAndSettle();

      await bringIntoView(columnTile);
      final enabledColumnWidget = tester.widget<ListTile>(columnTile);
      expect(enabledColumnWidget.enabled, isTrue);
      expect(enabledColumnWidget.onTap, isNotNull);
      expect(
        find.descendant(of: columnTile, matching: find.text('2 列')),
        findsOneWidget,
      );

      // Column dialog exposes 自动 and 1..6 columns and persists selection.
      await tester.tap(columnTile);
      await tester.pumpAndSettle();
      final colDialog = find.byType(AlertDialog);
      expect(colDialog, findsOneWidget);
      final colOptions = tester.widgetList<ListTile>(
        find.descendant(of: colDialog, matching: find.byType(ListTile)),
      );
      expect(
        colOptions.map((option) => (option.title as Text).data),
        equals(<String>['自动', '1 列', '2 列', '3 列', '4 列', '5 列', '6 列']),
      );
      await tester.tap(
        find.descendant(of: colDialog, matching: find.text('3 列')),
      );
      await pumpUntil(tester, () => pagerColumnNumber == 3);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: columnTile, matching: find.text('3 列')),
        findsOneWidget,
      );

      // Switch controller mode from 流式 -> 分页器.
      await bringIntoView(controllerTile, delta: -120);
      await tester.tap(controllerTile);
      await tester.pumpAndSettle();
      await tester.tap(find.text('分页器'));
      await pumpUntil(
        tester,
        () => currentPagerControllerMode == PagerControllerMode.pager,
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: controllerTile, matching: find.text('分页器')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(seconds: 10));

      // Reopen storage and verify all three preferences persist and reload cleanly.
      await runRealAsync<void>(tester, () async {
        await closeStorage();
        await initStorage(root: root.path);
        await initPagerViewMode();
        await initPagerControllerMode();
        await initPagerColumnCount();
      });
      expect(currentPagerViewMode, PagerViewMode.cover);
      expect(currentPagerControllerMode, PagerControllerMode.pager);
      expect(pagerColumnNumber, 3);
    },
  );

  testWidgets(
    'mounted pager reacts immediately to settings view, column, and controller changes',
    (tester) async {
      await initEnv(tester, 'settings_reaction_');

      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: Scaffold(
            body: Column(
              children: [
                pagerViewModeSetting(),
                pagerControllerModeSetting(),
                pagerColumnNumberSetting(),
                Expanded(
                  child: ComicPager(
                    showViewedMark: false,
                    onPage: (page) async => FetchComicResult(
                      comics: const [
                        ComicSimple(
                          id: 83001,
                          cover: 'https://t4.cdn.example.test/cover_83001.webp',
                          title: '设置反应测试',
                          favouriteId: 0,
                        ),
                      ],
                      currentPage: page,
                      maxPage: 1,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await pumpUntil(
        tester,
        () =>
            find.text('设置反应测试').evaluate().isNotEmpty &&
            find.text('已加载 1 / 1 页').evaluate().isNotEmpty,
      );
      expect(find.byType(GridView), findsNothing);

      int? gridColumns() {
        for (final grid in tester.widgetList<GridView>(find.byType(GridView))) {
          final delegate = grid.gridDelegate;
          if (delegate is SliverGridDelegateWithFixedCrossAxisCount) {
            return delegate.crossAxisCount;
          }
        }
        return null;
      }

      await tester.tap(find.byKey(settingsPagerViewModeKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('封面'));
      await pumpUntil(
        tester,
        () => currentPagerViewMode == PagerViewMode.cover,
      );
      await tester.pumpAndSettle();
      expect(gridColumns(), 2);

      await tester.tap(find.byKey(settingsPagerColumnNumberKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('3 列'));
      await pumpUntil(tester, () => pagerColumnNumber == 3);
      await tester.pumpAndSettle();
      expect(gridColumns(), 3);

      await tester.tap(find.byKey(settingsPagerControllerModeKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('分页器'));
      await pumpUntil(
        tester,
        () => currentPagerControllerMode == PagerControllerMode.pager,
      );
      await pumpUntil(
        tester,
        () => find.text('第 1 / 1 页').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(find.text('已加载 1 / 1 页'), findsNothing);
      expect(gridColumns(), 3);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(seconds: 10));
    },
  );
}
