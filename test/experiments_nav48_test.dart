import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart' show routeObserver;
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_foreground_notice.dart';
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
import 'package:wnacg/lab/discover/discover_access.dart';
import 'package:wnacg/lab/discover/discover_matcher.dart';
import 'package:wnacg/lab/discover/discover_models.dart';
import 'package:wnacg/lab/discover/discover_screen.dart';
import 'package:wnacg/lab/discover/discover_store.dart';
import 'package:wnacg/lab/lab_screen.dart';
import 'package:wnacg/lab/recommend/recommend_controller.dart';
import 'package:wnacg/lab/recommend/recommend_screen.dart';
import 'package:wnacg/main.dart' as app show MyApp;
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/rank_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

const String _testHost = 'https://www.wnacg.buzz';

http.Response _utf8Html(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final siteRequests = <Uri>[];
  final accountRequests = <Uri>[];
  final clients = <http.Client>[];
  HttpOverrides? previousHttpOverrides;
  late Zone testZone;

  MockClient mockClient(Future<http.Response> Function(http.Request) handler) {
    final client = MockClient(handler);
    clients.add(client);
    return client;
  }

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
      await tester.pump(const Duration(milliseconds: 25));
      if (predicate()) return;
    }
    fail('Condition not satisfied within ${timeout.inMilliseconds}ms.');
  }

  Future<void> unmountAndDrain(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    for (var i = 0; i < 4; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
  }

  Future<void> tapMainTab(WidgetTester tester, String label) async {
    final target = find.descendant(
      of: find.byKey(mainBottomNavKey),
      matching: find.text(label),
    );
    // Mounted is not interactive: InitScreen's replacement route may still
    // position this tab outside the viewport or ignore its pointer events.
    await pumpUntil(tester, () {
      if (target.hitTestable().evaluate().length != 1) return false;
      final route = ModalRoute.of(tester.element(target));
      return route != null &&
          route.isCurrent &&
          route.animation?.status == AnimationStatus.completed;
    });
    expect(target.hitTestable(), findsOneWidget);
    await tester.tap(target.hitTestable());
  }

  Future<void> initEnv(
    WidgetTester tester,
    String suffix, {
    bool coldStart = false,
  }) async {
    // Also runs on assertion failure, before global resets / closing SQLite.
    addTearDown(() async {
      await unmountAndDrain(tester);
      final login = login_state.activeLoginCheckFuture;
      if (login != null) {
        await runRealAsync<void>(tester, () => login);
      }
      final cleanup = activeStartupAutoCleanFuture;
      if (cleanup != null) {
        await runRealAsync<bool>(tester, () => cleanup);
      }
      await runRealAsync<void>(tester, () => downloads.stopDownloads());
    });
    final dir = await runRealAsync<Directory>(tester, () async {
      final parent = await Directory('build/coord43').create(recursive: true);
      return parent.createTemp('nav48_$suffix');
    });
    tempDirs.add(dir);
    await runRealAsync<void>(tester, () async {
      await initStorage(root: dir.path);
      await writeProperty('pager_view_mode', PagerViewMode.info.toString());
      await writeProperty(
        'pager_controller_mode',
        PagerControllerMode.stream.toString(),
      );
      // Cold cases leave all config (including reader config) to InitScreen.
      if (coldStart) return;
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
      await initAutoClean();
      if (Platform.isAndroid || Platform.isIOS) {
        await initAppOrientation();
      }
      if (Platform.isAndroid) {
        await initVolumeController();
        await initDownloadForegroundNotice();
      }
    });
  }

  setUp(() {
    testZone = Zone.current;
    siteRequests.clear();
    accountRequests.clear();
    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _RejectHttpOverrides();
    cache.resetImageCacheForTest();
    cache.configureImageCacheForTest(
      httpClientFactory: () =>
          throw const SocketException('Offline image cache in nav48 test'),
    );
    downloads.resetDownloadManagerConfig();
    login_state.resetLoginStateForTest();
    account.configureAccountServiceForTest(
      account.AccountService(
        store: _MemorySessionStore(),
        client: mockClient((request) async {
          accountRequests.add(request.url);
          throw const SocketException('Offline account fixture in nav48 test');
        }),
      ),
    );
    site.setSiteHttpClient(
      mockClient((request) async {
        siteRequests.add(request.url);
        throw const SocketException('Offline site fixture in nav48 test');
      }),
    );
    resetContentConvertForTest();
    resetDiscoverAccessForTest();
    resetDiscoverForTest();
    labTagRecommendController.resetForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDown(() async {
    await downloads.stopDownloads();
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    for (final client in clients) {
      client.close();
    }
    clients.clear();
    resetContentConvertForTest();
    resetDiscoverAccessForTest();
    resetDiscoverForTest();
    labTagRecommendController.resetForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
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
    'SettingsScreen removes duplicated history, exposes single 实验室 entry, preserves account logout, and keeps 发现筛选 off by default',
    (tester) async {
      await initEnv(tester, 'settings_lab_');

      var clearCalls = 0;
      login_state.resetLoginStateForTest(
        loginUserLoader: () async => const LoginUser(nicename: 'MainReader'),
        sessionClearer: () async {
          clearCalls++;
        },
      );
      await runRealAsync<void>(tester, () => login_state.reloadLogin());
      expect(login_state.loginState, login_state.LoginState.success);

      await tester.pumpWidget(
        MaterialApp(theme: lightTheme, home: const SettingsScreen()),
      );
      await tester.pumpAndSettle();

      // Single 实验室 entry in Settings, no duplicated history entry.
      expect(find.byKey(settingsLabEntryKey), findsOneWidget);
      expect(find.text('实验室'), findsOneWidget);
      expect(find.text('历史记录'), findsNothing);

      // Scroll through SettingsScreen to confirm no duplicated 历史记录 or second 实验室.
      final scrollable = find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      for (var i = 0; i < 6; i++) {
        await tester.drag(scrollable, const Offset(0, -320));
        await tester.pumpAndSettle();
        expect(find.text('历史记录'), findsNothing);
      }
      for (var i = 0; i < 6; i++) {
        await tester.drag(scrollable, const Offset(0, 320));
        await tester.pumpAndSettle();
      }

      // Old account operations remain intact inside SettingsScreen.
      await tester.ensureVisible(find.text('登录成功'));
      await tester.tap(find.text('登录成功'));
      await pumpUntil(tester, () => find.text('账号会话').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(find.text('账号会话'), findsOneWidget);
      await tester.tap(find.text('退出登录'));
      await pumpUntil(
        tester,
        () => find
            .byKey(login_state.logoutConfirmSubmitKey)
            .evaluate()
            .isNotEmpty,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(login_state.logoutConfirmSubmitKey));
      await pumpUntil(
        tester,
        () =>
            clearCalls == 1 &&
            login_state.loginState == login_state.LoginState.noLogin,
      );
      await tester.pumpAndSettle();
      expect(clearCalls, 1);
      expect(login_state.loginState, login_state.LoginState.noLogin);
      expect(find.text('未登录'), findsOneWidget);

      // Navigate into LabScreen from the single 实验室 tile.
      await tester.ensureVisible(find.byKey(settingsLabEntryKey));
      await tester.tap(find.byKey(settingsLabEntryKey));
      await pumpUntil(
        tester,
        () => find.byType(LabScreen).evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();

      // LabScreen exposes recommendation & 发现筛选 only; 发现筛选 is OFF by default.
      expect(discoverEnabled.value, isFalse);
      expect(find.byKey(labRecommendEntryKey), findsOneWidget);
      expect(find.text('阅读偏好'), findsOneWidget);
      expect(find.byKey(labDiscoverSwitchKey), findsOneWidget);
      expect(find.text('发现筛选'), findsOneWidget);
      expect(find.byKey(labDiscoverEntryKey), findsNothing);
      expect(
        tester.widget<SwitchListTile>(find.byKey(labDiscoverSwitchKey)).value,
        isFalse,
      );
      for (final stray in const <String>[
        '本地书架',
        '我的清单',
        '阅读历史',
        '浏览历史',
        '下载',
        '历史记录',
      ]) {
        expect(find.text(stray), findsNothing);
      }

      // Wait for LabScreen's async local KV read to finish before toggling.
      await pumpUntil(
        tester,
        () =>
            find.byKey(labDiscoverSwitchKey).evaluate().isNotEmpty &&
            tester
                    .widget<SwitchListTile>(find.byKey(labDiscoverSwitchKey))
                    .onChanged !=
                null,
      );

      // Opt-in toggle persists locally and reveals the entry tile.
      await tester.tap(find.byKey(labDiscoverSwitchKey));
      await pumpUntil(
        tester,
        () =>
            discoverEnabled.value &&
            find.byKey(labDiscoverEntryKey).evaluate().isNotEmpty &&
            find.byKey(labDiscoverSwitchKey).evaluate().isNotEmpty &&
            tester.widget<Switch>(find.byKey(labDiscoverSwitchKey)).onChanged !=
                null,
      );
      expect(
        await runRealAsync<String>(
          tester,
          () => methods.loadProperty(k: discoverEnabledPropertyKey),
        ),
        'true',
      );
      expect(
        tester.widget<Switch>(find.byKey(labDiscoverSwitchKey)).value,
        isTrue,
      );

      // Use Lab's production builders as well as the gesture stubs below.
      // Back is dispatched on the first mounted frame, before route settling
      // or waiting for either screen's local asynchronous load.
      for (final (entryKey, pageType) in <(Key, Type)>[
        (labRecommendEntryKey, RecommendScreen),
        (labDiscoverEntryKey, DiscoverScreen),
      ]) {
        await tester.tap(find.byKey(entryKey));
        await tester.pump();
        // The first mounted frame is offstage for Hero measurement. Include
        // it without advancing the transition before the immediate Back.
        final page = find.byType(pageType, skipOffstage: false);
        expect(page, findsOneWidget);
        final route = ModalRoute.of(tester.element(page))!;
        expect(route.isCurrent, isTrue);
        // Join the real local loads even if a subsequent assertion fails.
        // These joins happen only in cleanup, never before the immediate back.
        if (pageType == RecommendScreen) {
          final pending = labTagRecommendController.ensureOptInLoaded();
          addTearDown(
            () => runRealAsync<void>(tester, () async {
              await pending;
            }),
          );
        } else {
          final pending = discoverMatcherProvider.ensureLoaded();
          addTearDown(
            () => runRealAsync<void>(tester, () async {
              await pending;
            }),
          );
        }
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(route.isCurrent, isFalse);
        await tester.pumpAndSettle();
        expect(page, findsNothing);
        expect(find.byType(LabScreen), findsOneWidget);
        expect(find.byKey(labDiscoverEntryKey).hitTestable(), findsOneWidget);
      }

      // Toggling back off disables and hides the navigation entry again.
      await tester.tap(find.byKey(labDiscoverSwitchKey));
      await pumpUntil(
        tester,
        () =>
            !discoverEnabled.value &&
            find.byKey(labDiscoverEntryKey).evaluate().isEmpty,
      );
      expect(
        await runRealAsync<String>(
          tester,
          () => methods.loadProperty(k: discoverEnabledPropertyKey),
        ),
        'false',
      );
      expect(siteRequests, isEmpty);
      expect(accountRequests, isEmpty);
      expect(tester.takeException(), isNull);

      await unmountAndDrain(tester);
    },
  );

  testWidgets(
    'LabScreen routes to recommendation and opt-in discover pages cleanly under low motion',
    (tester) async {
      await initEnv(tester, 'lab_routes_');

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: LabScreen(
            recommendBuilderForTest: (_) => Scaffold(
              appBar: AppBar(title: const Text('阅读偏好')),
              body: const Focus(
                autofocus: true,
                child: Center(child: Text('RECOMMEND_ROUTE_STUB')),
              ),
            ),
            discoverBuilderForTest: (_) => Scaffold(
              appBar: AppBar(title: const Text('发现筛选')),
              body: const Focus(
                autofocus: true,
                child: Center(child: Text('DISCOVER_ROUTE_STUB')),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Recommendation route opens immediately from LabScreen.
      await tester.tap(find.byKey(labRecommendEntryKey));
      await pumpUntil(
        tester,
        () => find.text('RECOMMEND_ROUTE_STUB').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      final recommendContext = tester.element(
        find.text('RECOMMEND_ROUTE_STUB'),
      );
      final recommendFocus = Focus.of(recommendContext);
      recommendFocus.requestFocus();
      await tester.pump();
      expect(recommendFocus.hasPrimaryFocus, isTrue);
      expect(FocusScope.of(recommendContext).hasFocus, isTrue);
      expect(find.byType(BackButton), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('RECOMMEND_ROUTE_STUB'), findsNothing);
      expect(find.byType(LabScreen), findsOneWidget);
      expect(
        Navigator.of(tester.element(find.byType(LabScreen))).canPop(),
        isFalse,
      );

      // Discover route stays gated until explicitly enabled.
      expect(find.byKey(labDiscoverEntryKey), findsNothing);
      await pumpUntil(
        tester,
        () =>
            find.byKey(labDiscoverSwitchKey).evaluate().isNotEmpty &&
            tester
                    .widget<SwitchListTile>(find.byKey(labDiscoverSwitchKey))
                    .onChanged !=
                null,
      );
      await tester.tap(find.byKey(labDiscoverSwitchKey));
      await pumpUntil(
        tester,
        () =>
            find.byKey(labDiscoverEntryKey).evaluate().isNotEmpty &&
            tester.widget<ListTile>(find.byKey(labDiscoverEntryKey)).onTap !=
                null,
      );
      await tester.tap(find.byKey(labDiscoverEntryKey));
      await pumpUntil(
        tester,
        () => find.text('DISCOVER_ROUTE_STUB').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      final discoverContext = tester.element(find.text('DISCOVER_ROUTE_STUB'));
      final discoverFocus = Focus.of(discoverContext);
      discoverFocus.requestFocus();
      await tester.pump();
      expect(discoverFocus.hasPrimaryFocus, isTrue);
      expect(FocusScope.of(discoverContext).hasFocus, isTrue);
      final route = ModalRoute.of(discoverContext)! as MaterialPageRoute<void>;
      expect(route.isCurrent, isTrue);
      Future<Object?> backGesture(
        String method, [
        Map<String, Object>? arguments,
      ]) async {
        final response = Completer<ByteData?>();
        final channel = SystemChannels.backGesture;
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall(method, arguments)),
          response.complete,
        );
        final data = await response.future;
        return data == null ? null : channel.codec.decodeEnvelope(data);
      }

      Future<void> startAndUpdateBackGesture() async {
        expect(
          await backGesture('startBackGesture', {
            'progress': 0.0,
            'swipeEdge': 0,
          }),
          isFalse,
        );
        await backGesture('updateBackGestureProgress', {
          'progress': 0.5,
          'swipeEdge': 0,
        });
        await tester.pump();
      }

      await startAndUpdateBackGesture();
      await backGesture('cancelBackGesture');
      await tester.pumpAndSettle();
      expect(route.isCurrent, isTrue);
      expect(find.text('DISCOVER_ROUTE_STUB'), findsOneWidget);
      // Cancellation must restore the same real focused child, not merely
      // leave an empty route scope focused. Do not request focus after cancel.
      expect(discoverFocus.hasPrimaryFocus, isTrue);
      expect(FocusScope.of(discoverContext).hasFocus, isTrue);

      await startAndUpdateBackGesture();
      await backGesture('commitBackGesture');
      await tester.pumpAndSettle();
      expect(find.text('DISCOVER_ROUTE_STUB'), findsNothing);
      expect(find.byType(LabScreen), findsOneWidget);
      expect(find.byKey(labDiscoverEntryKey), findsOneWidget);
      expect(
        Navigator.of(tester.element(find.byType(LabScreen))).canPop(),
        isFalse,
      );
      expect(tester.takeException(), isNull);

      await unmountAndDrain(tester);
    },
  );

  for (final persisted in <String?>[null, 'false', 'true']) {
    testWidgets(
      'cold MyApp restores discovery=$persisted before Updates/Rank without Lab',
      (tester) async {
        await initEnv(tester, 'cold_discover_', coldStart: true);
        if (persisted != null) {
          await runRealAsync<void>(
            tester,
            () => writeProperty(discoverEnabledPropertyKey, persisted),
          );
        }
        var preferenceReads = 0;
        configureDiscoverAccessForTest(
          readProperty: (key) {
            expect(key, discoverEnabledPropertyKey);
            preferenceReads++;
            expect(siteRequests, isEmpty);
            expect(accountRequests, isEmpty);
            return methods.loadProperty(k: key);
          },
        );
        account.configureAccountServiceForTest(
          account.AccountService(
            store: _MemorySessionStore(),
            client: mockClient((request) async {
              accountRequests.add(request.url);
              throw StateError('Guest startup must not request account data');
            }),
          ),
        );
        final expectedEnabled = persisted == 'true';
        site.setSiteHttpClient(
          mockClient((request) async {
            siteRequests.add(request.url);
            expect(preferenceReads, 1);
            expect(discoverEnabled.value, expectedEnabled);
            if (request.url.path == '/') return _utf8Html(_homeHtml());
            if (request.url.path == '/albums.html') {
              return _utf8Html(_listHtml(prefix: '冷启动更新', startId: 8100));
            }
            if (request.url.path.startsWith('/albums-favorite_ranking-')) {
              return _utf8Html(_listHtml(prefix: '冷启动排行', startId: 9100));
            }
            throw StateError(
              'Unexpected offline fixture request: ${request.url}',
            );
          }),
        );

        // Exercise the real entry widget and InitScreen, not manual hydration.
        expect(discoverEnabled.value, isFalse);
        await tester.pumpWidget(
          app.MyApp(
            key: UniqueKey(),
            manageDesktopWindow: false,
            ensureStorage: () async {},
          ),
        );
        await pumpUntil(
          tester,
          () => find.byType(AppScreen).evaluate().isNotEmpty,
        );
        expect(discoverEnabled.value, expectedEnabled);
        expect(preferenceReads, 1);
        expect(find.byType(LabScreen, skipOffstage: false), findsNothing);
        expect(discoverStore.trackedOriginCount, 0);

        for (final tab in <String>['更新', '排行']) {
          await tapMainTab(tester, tab);
          final isUpdates = tab == '更新';
          await pumpUntil(
            tester,
            () => find
                .text(isUpdates ? '冷启动更新-1' : '冷启动排行-1')
                .evaluate()
                .isNotEmpty,
          );
          final snapshot = discoverStore.snapshotFor(
            origin: host_config.host,
            source: isUpdates ? DiscoverSource.updates : DiscoverSource.rank,
          );
          expect(
            snapshot.items.map((item) => item.comic.id),
            expectedEnabled ? <int>[isUpdates ? 8101 : 9101] : isEmpty,
          );
          expect(find.byType(LabScreen, skipOffstage: false), findsNothing);
        }
        // Repeated consumers share the startup read; hydration adds no HTTP.
        await loadDiscoverEnabled();
        expect(preferenceReads, 1);
        expect(discoverStore.trackedOriginCount, expectedEnabled ? 1 : 0);
        expect(accountRequests, isEmpty);
        expect(tester.takeException(), isNull);
        await unmountAndDrain(tester);
        final cleanup = activeStartupAutoCleanFuture;
        if (cleanup != null) {
          await runRealAsync<bool>(tester, () => cleanup);
        }
        final login = login_state.activeLoginCheckFuture;
        if (login != null) {
          await runRealAsync<void>(tester, () => login);
        }
      },
    );
  }

  testWidgets(
    'AppScreen keeps experiments disabled by default, avoids duplicate links, and preserves Bookshelf top-bar folder trigger & shortcuts',
    (tester) async {
      await initEnv(tester, 'app_nav48_');

      final store = _MemorySessionStore();
      await store.writeCookie(_testHost, 'MPIC_AUTH=tok_nav48');

      site.setSiteHttpClient(
        mockClient((request) async {
          siteRequests.add(request.url);
          if (request.url.path == '/') {
            return _utf8Html(_homeHtml());
          }
          if (request.url.path == '/albums.html') {
            return _utf8Html(_listHtml(prefix: '更新漫画', startId: 2100));
          }
          if (request.url.path.startsWith('/albums-favorite_ranking-')) {
            return _utf8Html(_listHtml(prefix: '日榜漫画', startId: 3100));
          }
          return _utf8Html('not found', statusCode: 404);
        }),
      );

      account.configureAccountServiceForTest(
        account.AccountService(
          store: store,
          client: mockClient((request) async {
            accountRequests.add(request.url);
            if (request.url.path == '/users-login.html' ||
                request.url.path == '/users.html') {
              return _utf8Html(
                '<!doctype html><html><body>'
                '<p class="nikename_p">NavReader</p>'
                '<a href="/users-users_fav.html">我的收藏</a>'
                '<a href="/?ctl=users&amp;act=logout">退出登錄</a>'
                '</body></html>',
              );
            }
            if (request.url.path == '/users-users_fav.html') {
              return _utf8Html(
                _favoritesHtml(comicId: 71001, comicTitle: '书架全部本-1'),
              );
            }
            if (request.url.path == '/users-users_fav-c-11.html') {
              return _utf8Html(
                _favoritesHtml(comicId: 71011, comicTitle: '精选书架本-11'),
              );
            }
            return _utf8Html('not found', statusCode: 404);
          }),
        ),
      );

      await runRealAsync<void>(tester, () => login_state.initLogin());
      expect(login_state.loginState, login_state.LoginState.success);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(412, 892),
            disableAnimations: true,
          ),
          child: MaterialApp(
            navigatorObservers: [routeObserver],
            theme: lightTheme,
            home: const AppScreen(),
          ),
        ),
      );
      await pumpUntil(tester, () => find.text('最新更新').evaluate().isNotEmpty);

      // Experiments stay disabled and unlinked on Home.
      expect(discoverEnabled.value, isFalse);
      expect(find.text('实验室'), findsNothing);
      expect(find.text('发现筛选'), findsNothing);

      // Load Updates and Rank feeds while Discover is disabled -> zero capture.
      await tapMainTab(tester, '更新');
      await pumpUntil(
        tester,
        () =>
            find.byType(BrowserScreen).evaluate().isNotEmpty &&
            find.text('更新漫画-1').evaluate().isNotEmpty,
      );
      expect(find.text('实验室'), findsNothing);
      expect(discoverStore.trackedOriginCount, 0);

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
            find.text('日榜漫画-1').evaluate().isNotEmpty,
      );
      expect(find.text('实验室'), findsNothing);
      expect(discoverStore.trackedOriginCount, 0);

      // Switch to Bookshelf: single official folder trigger IN top bar,
      // body quick shortcuts 阅读历史 / 我的清单 / 下载 only.
      await tester.tap(
        find.descendant(
          of: find.byKey(mainBottomNavKey),
          matching: find.text('我的书架'),
        ),
      );
      await pumpUntil(
        tester,
        () =>
            find.byType(FavouriteScreen).evaluate().isNotEmpty &&
            find.text('书架全部本-1').evaluate().isNotEmpty,
      );

      final shelf = find.byType(FavouriteScreen);
      final shelfAppBar = find.descendant(
        of: shelf,
        matching: find.byType(AppBar),
      );
      final folderTrigger = find.descendant(
        of: shelfAppBar,
        matching: find.byKey(favouritePartitionSelectorKey),
      );
      expect(find.byKey(favouritePartitionSelectorKey), findsOneWidget);
      expect(folderTrigger, findsOneWidget);
      expect(find.byKey(favouritePartitionManageButtonKey), findsNothing);
      expect(find.byKey(favouriteLocalShelfEntryKey), findsNothing);
      expect(find.text('本地书架'), findsNothing);
      expect(find.text('浏览历史'), findsNothing);
      expect(find.text('实验室'), findsNothing);

      expect(
        find.descendant(
          of: find.byKey(favouriteHistoryEntryKey),
          matching: find.text('阅读历史'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(favouriteLocalReadingListsEntryKey),
          matching: find.text('我的清单'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(favouriteDownloadsEntryKey),
          matching: find.text('下载'),
        ),
        findsOneWidget,
      );

      // Official folder trigger opens the bottom sheet and switches folder cleanly.
      await tester.tap(folderTrigger);
      await pumpUntil(
        tester,
        () => find
            .descendant(
              of: find.byType(BottomSheet),
              matching: find.text('精选书架'),
            )
            .hitTestable()
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('新建收藏夹'),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find
            .descendant(
              of: find.byType(BottomSheet),
              matching: find.text('精选书架'),
            )
            .hitTestable(),
      );
      await pumpUntil(
        tester,
        () => find.text('精选书架本-11').evaluate().isNotEmpty,
      );
      expect(
        find.descendant(of: folderTrigger, matching: find.text('精选书架')),
        findsOneWidget,
      );
      expect(discoverStore.trackedOriginCount, 0);
      expect(tester.takeException(), isNull);

      await unmountAndDrain(tester);
    },
  );
}

String _homeHtml() {
  return '''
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
              <a href="/photos-index-aid-41001.html" title="首页样本-1">
                <img alt="首页样本-1" src="https://t4.cdn.example.test/cover_41001.webp" />
              </a>
            </div>
            <div class="info">
              <div class="title"><a href="/photos-index-aid-41001.html">首页样本-1</a></div>
            </div>
          </li>
        </ul>
      </div>
    </div>
  </div>
</body>
</html>
''';
}

String _listHtml({required String prefix, required int startId}) {
  final id = startId + 1;
  return '''
<!doctype html>
<html>
<body>
  <div class="gallary_wrap">
    <ul class="cc">
      <li class="li gallary_item">
        <div class="pic_box">
          <a href="/photos-index-aid-$id.html" title="$prefix-1">
            <img src="https://t4.cdn.example.test/cover_$id.webp" />
          </a>
        </div>
        <div class="info">
          <div class="title"><a href="/photos-index-aid-$id.html">$prefix-1</a></div>
        </div>
      </li>
    </ul>
  </div>
  <div class="paginator"><span class="thispage">1</span></div>
</body>
</html>
''';
}

String _favoritesHtml({required int comicId, required String comicTitle}) {
  return '''
<!doctype html>
<html>
<body>
  <div class="user_name">NavReader</div>
  <a href="/users-logout.html">退出登錄</a>
  <div class="fav_sidebar">
    <a href="/users-users_fav.html">全部</a>
    <a href="/users-users_fav-c-11.html">精选书架</a>
  </div>
  <ul class="fav_list">
    <li class="gallary_item">
      <a href="/photos-index-aid-$comicId.html" title="$comicTitle">
        <img src="//t4.cdn.example.test/data/t/$comicId/cover.webp" />
      </a>
      <a href="/users-fav_del-aid-${comicId + 10000}.html">删除</a>
    </li>
  </ul>
  <div class="paginator"><span class="thispage">1</span></div>
</body>
</html>
''';
}

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> _entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return _entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    _entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

class _RejectHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Direct network calls disabled in nav48 test');
  }
}
