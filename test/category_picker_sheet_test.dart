import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/cates.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/category_picker_sheet.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/home_screen.dart';

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline category picker widget test');
  }
}

http.Response _utf8Html(String body) {
  return http.Response.bytes(
    utf8.encode(body),
    200,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

String _homeHtml() {
  return '''
<!doctype html>
<html>
<body>
  <div class="title_h2">
    <a class="more" href="/albums.html" title="最新更新">更多</a>
    <h2>最新更新</h2>
  </div>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-1001.html" title="首頁樣本">
            <img src="https://t4.cdn.example.test/data/t/10/01/cover.webp" />
          </a>
        </div>
        <div class="info">
          <div class="title"><a href="/photos-index-aid-1001.html">首頁樣本</a></div>
        </div>
      </li>
    </ul>
  </div>
</body>
</html>
''';
}

String _listHtml(String prefix, int startId) {
  return '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-$startId.html" title="$prefix $startId">
            <img src="https://t4.cdn.example.test/data/t/20/01/cover.webp" />
          </a>
        </div>
        <div class="info">
          <div class="title"><a href="/photos-index-aid-$startId.html">$prefix $startId</a></div>
        </div>
      </li>
    </ul>
  </div>
  <div class="paginator"><span class="thispage">1</span></div>
</body>
</html>
''';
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

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final sw = Stopwatch()..start();
    while (sw.elapsed < timeout) {
      await tester.pump();
      if (predicate()) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 30));
      if (predicate()) return;
    }
    fail('Condition not satisfied within ${timeout.inMilliseconds}ms');
  }

  Future<void> unmountAndDrain(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 6; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> initTestStorage(WidgetTester tester, String suffix) async {
    final dir = await runRealAsync<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_cate_sheet_$suffix'),
    );
    tempDirs.add(dir);
    await runRealAsync<void>(tester, () async {
      await initStorage(root: dir.path);
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await host_config.initHost();
      await initTheme();
      await initVersion();
      await initPagerControllerMode();
      await initPagerViewMode();
      await initPagerColumnCount();
      await initShowViewedMark();
      await initDownloadThreadCount();
      await initContentConvert();
    });
  }

  setUp(() {
    testZone = Zone.current;
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline image cache in widget test'),
    );
    downloads.resetDownloadManagerConfig();
    login_state.resetLoginStateForTest();
    resetContentConvertForTest();
    PaintingBinding.instance.imageCache.clear();
  });

  tearDown(() async {
    await downloads.stopDownloads();
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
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

  group('CategoryPickerSheet structure and state', () {
    test('preserves all 17 category IDs from catesNvMap and catesVnMap', () {
      final groupedIds = <String>{
        '',
        for (final group in categoryPickerGroups)
          for (final option in group.options) option.id,
      };
      expect(groupedIds, equals(catesVnMap.keys.toSet()));
      expect(groupedIds, equals(catesNvMap.values.toSet()));
      expect(groupedIds, hasLength(17));
      expect(
        categoryPickerGroups.map((g) => g.title).toList(),
        equals(const <String>['同人誌', '單行本', '雜誌&短篇']),
      );
    });

    testWidgets(
      'highlights active category with checkmark and handles null/empty/specific states',
      (tester) async {
        String? picked;
        Future<void> openSheet(String? currentCate) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () async {
                        picked = await chooseCate(
                          context,
                          currentCate: currentCate,
                        );
                      },
                      child: const Text('OPEN'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('OPEN'));
          await tester.pumpAndSettle();
        }

        // 1) Home (currentCate == null): no checkmark, shows 返回更新列表 hint.
        await openSheet(null);
        expect(find.byKey(categoryPickerSheetKey), findsOneWidget);
        expect(find.byIcon(Icons.check_rounded), findsNothing);
        expect(find.text('全部漫画'), findsOneWidget);
        expect(find.text('返回更新列表'), findsOneWidget);
        expect(find.text('同人誌'), findsOneWidget);
        expect(find.text('單行本'), findsOneWidget);
        expect(find.text('雜誌&短篇'), findsOneWidget);

        // Close button returns null.
        await tester.tap(find.byKey(categoryPickerCloseButtonKey));
        await tester.pumpAndSettle();
        expect(picked, isNull);
        expect(find.byKey(categoryPickerSheetKey), findsNothing);

        // 2) Updates tab (currentCate == ''): highlights 全部漫画 with checkmark.
        await openSheet('');
        expect(find.byKey(categoryPickerActiveMarkKey('')), findsOneWidget);
        expect(find.byIcon(Icons.check_rounded), findsOneWidget);
        expect(find.text('返回更新列表'), findsNothing);
        await tester.tap(find.byKey(categoryPickerOptionKey('1')));
        await tester.pumpAndSettle();
        expect(picked, '1');

        // 3) Pushed category screen (currentCate == '1'): highlights 漢化 under 同人誌.
        await openSheet('1');
        expect(find.byKey(categoryPickerActiveMarkKey('1')), findsOneWidget);
        expect(find.byIcon(Icons.check_rounded), findsOneWidget);
        expect(find.text('返回更新列表'), findsOneWidget);
        await tester.tap(find.byKey(categoryPickerAllOptionKey));
        await tester.pumpAndSettle();
        expect(picked, '');
      },
    );

    testWidgets('converts all sheet labels via CcText in t2s and s2t modes', (
      tester,
    ) async {
      // Test t2s conversion (Traditional -> Simplified).
      await setContentConvertMode(
        ContentConvertMode.t2s,
        persist: false,
        assetLoader: (path) async {
          if (path.endsWith('TSCharacters.txt')) {
            return '誌\t志\n漢\t汉\n語\t语\n畫\t画\n漫\t漫\n單\t单\n雜\t杂\n圖\t图\n';
          }
          return '';
        },
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: CategoryPickerSheet(currentCate: '1')),
        ),
      );
      await tester.pump();

      expect(find.text('选择分类'), findsOneWidget);
      expect(find.text('全部漫画'), findsOneWidget);
      expect(find.text('返回更新列表'), findsOneWidget);
      expect(find.text('同人志'), findsOneWidget);
      expect(find.text('单行本'), findsOneWidget);
      expect(find.text('杂志&短篇'), findsOneWidget);
      expect(find.text('汉化'), findsNWidgets(3));
      expect(find.text('日语'), findsNWidgets(3));
      expect(find.text('CG画集'), findsOneWidget);
      expect(find.text('3D漫画'), findsOneWidget);
      expect(find.text('AI图集'), findsOneWidget);

      // Switch to s2t conversion (Simplified -> Traditional) and verify live rebuild.
      await setContentConvertMode(
        ContentConvertMode.s2t,
        persist: false,
        assetLoader: (path) async {
          if (path.endsWith('STCharacters.txt')) {
            return '选\t選\n择\t擇\n类\t類\n画\t畫\n';
          }
          return '';
        },
      );
      await tester.pump();

      expect(find.text('選擇分類'), findsOneWidget);
      expect(find.text('全部漫畫'), findsOneWidget);
      expect(find.text('同人誌'), findsOneWidget);
      expect(find.text('單行本'), findsOneWidget);
      expect(find.text('雜誌&短篇'), findsOneWidget);
      expect(find.text('漢化'), findsNWidgets(3));
    });

    testWidgets(
      'disables sheet animation when reduced motion is active and renders cleanly on 320dp 2.0x text scale',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 640),
                disableAnimations: true,
                textScaler: TextScaler.linear(2.0),
              ),
              child: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () {
                        showCategoryPickerSheet(
                          context: context,
                          currentCate: '1',
                        );
                      },
                      child: const Text('OPEN_REDUCED'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OPEN_REDUCED'));
        // With AnimationStyle.noAnimation, a single pump displays the sheet immediately.
        await tester.pump();
        expect(find.byKey(categoryPickerSheetKey), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(categoryPickerCloseButtonKey));
        await tester.pump();
        expect(find.byKey(categoryPickerSheetKey), findsNothing);
      },
    );
  });

  group('Unified category navigation across Home, Updates, and pushed screens', () {
    testWidgets(
      'routes all-comics consistently to main Updates tab with updatePositionScope intact',
      (tester) async {
        await initTestStorage(tester, 'unified_nav_');
        site.setSiteHttpClient(
          MockClient((request) async {
            if (request.url.path == '/') {
              return _utf8Html(_homeHtml());
            }
            if (request.url.path.contains('cate-1')) {
              return _utf8Html(_listHtml('同人漢化', 3001));
            }
            if (request.url.path.contains('cate-9')) {
              return _utf8Html(_listHtml('單行漢化', 4001));
            }
            return _utf8Html(_listHtml('最新更新', 2001));
          }),
        );

        await tester.binding.setSurfaceSize(const Size(420, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [routeObserver],
            home: const AppScreen(),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byKey(homeCategoryActionKey).evaluate().isNotEmpty,
        );

        Future<void> settleTransitions() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump();
        }

        Future<void> openSheetFrom(Finder trigger) async {
          await tester.tap(trigger);
          await pumpUntil(
            tester,
            () => find.byKey(categoryPickerSheetKey).evaluate().isNotEmpty,
          );
          await settleTransitions();
        }

        // 1) From Home -> pick 全部漫画 -> switches to Updates tab.
        await openSheetFrom(find.byKey(homeCategoryActionKey));
        expect(find.byIcon(Icons.check_rounded), findsNothing);
        await tester.tap(find.byKey(categoryPickerAllOptionKey));
        await settleTransitions();

        await pumpUntil(
          tester,
          () => find.byType(BrowserScreen).evaluate().isNotEmpty,
        );
        final updatesBrowser = tester.widget<BrowserScreen>(
          find.byType(BrowserScreen),
        );
        expect(updatesBrowser.inMainTab, isTrue);
        expect(
          tester
              .widget<ComicPager>(find.byType(ComicPager))
              .updatePositionScope,
          isNotNull,
        );
        expect(
          find.descendant(of: find.byType(AppBar), matching: find.text('更新')),
          findsOneWidget,
        );

        // 2) From Updates tab -> open picker -> 全部漫画 is active -> tap 全部漫画 closes sheet & stays on Updates.
        await openSheetFrom(find.byKey(browserCategoryActionKey));
        expect(find.byKey(categoryPickerActiveMarkKey('')), findsOneWidget);
        await tester.tap(find.byKey(categoryPickerAllOptionKey));
        await settleTransitions();
        expect(find.byKey(categoryPickerSheetKey), findsNothing);
        expect(find.byType(BrowserScreen), findsOneWidget);
        expect(find.text('全部漫画'), findsNothing);

        // 3) From Updates tab -> pick 同人誌 - 漢化 (id '1') -> pushes BrowserScreen(cate: '1').
        await openSheetFrom(find.byKey(browserCategoryActionKey));
        await tester.tap(find.byKey(categoryPickerOptionKey('1')));
        await settleTransitions();
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text('同人誌 - 漢化'),
          ),
          findsOneWidget,
        );

        // 4) On pushed category screen -> open picker -> '1' is highlighted -> switch to '9' in place.
        await openSheetFrom(find.byKey(browserCategoryActionKey).last);
        expect(find.byKey(categoryPickerActiveMarkKey('1')), findsOneWidget);
        await tester.tap(find.byKey(categoryPickerOptionKey('9')));
        await settleTransitions();
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text('單行本 - 漢化'),
          ),
          findsOneWidget,
        );

        // 5) On pushed category screen -> open picker -> pick 全部漫画 -> returns to main Updates tab (no pushed 全部漫画 screen).
        await openSheetFrom(find.byKey(browserCategoryActionKey).last);
        expect(find.byKey(categoryPickerActiveMarkKey('9')), findsOneWidget);
        await tester.tap(find.byKey(categoryPickerAllOptionKey));
        await settleTransitions();

        expect(find.text('全部漫画'), findsNothing);
        expect(find.byType(BrowserScreen), findsOneWidget);
        expect(
          tester.widget<BrowserScreen>(find.byType(BrowserScreen)).inMainTab,
          isTrue,
        );
        expect(
          tester
              .widget<ComicPager>(find.byType(ComicPager))
              .updatePositionScope,
          isNotNull,
        );

        // 6) Switch back to Home tab -> push category '1' from Home -> pick 全部漫画 -> returns to Updates tab!
        await tester.tap(
          find.descendant(
            of: find.byKey(mainBottomNavKey),
            matching: find.text('首页'),
          ),
        );
        await settleTransitions();
        await openSheetFrom(find.byKey(homeCategoryActionKey));
        await tester.tap(find.byKey(categoryPickerOptionKey('1')));
        await settleTransitions();
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.text('同人誌 - 漢化'),
          ),
          findsOneWidget,
        );

        await openSheetFrom(find.byKey(browserCategoryActionKey).last);
        await tester.tap(find.byKey(categoryPickerAllOptionKey));
        await settleTransitions();

        expect(find.text('全部漫画'), findsNothing);
        final bottomNav = tester.widget<BottomNavigationBar>(
          find.byKey(mainBottomNavKey),
        );
        expect(bottomNav.currentIndex, 1);

        await unmountAndDrain(tester);
      },
    );
  });
}
