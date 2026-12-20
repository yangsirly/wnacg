import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/main.dart' as app;
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_histories_screen.dart';
import 'package:wnacg/screens/downloads_screen.dart';
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final tempDirs = <Directory>[];
  final rawHttpRequests = <String>[];
  final siteRequests = <Uri>[];
  final accountRequests = <Uri>[];
  HttpOverrides? previousHttpOverrides;
  MockClient? siteClient;
  MockClient? accountClient;
  late _InMemorySessionStore sessionStore;

  Future<Directory> createTempRoot(String suffix) async {
    final dir = await Directory.systemTemp.createTemp('wnacg-startup-$suffix');
    tempDirs.add(dir);
    return dir;
  }

  Future<void> cleanupAsyncResources() async {
    final pendingLogin = login_state.activeLoginCheckFuture;
    if (pendingLogin != null) {
      try {
        await pendingLogin.timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
    try {
      await downloads.stopDownloads().timeout(const Duration(seconds: 3));
    } catch (_) {}
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    try {
      await closeStorage().timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  Future<void> stopAppAndCloseStorage(WidgetTester tester) async {
    try {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    } catch (_) {
      // Best-effort widget unmount during failure cleanup.
    }
    await tester.runAsync(cleanupAsyncResources);
  }

  setUp(() {
    rawHttpRequests.clear();
    siteRequests.clear();
    accountRequests.clear();

    previousHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = _OfflineHttpOverrides((method, uri) {
      rawHttpRequests.add('$method $uri');
    });

    siteClient = MockClient((request) async {
      siteRequests.add(request.url);
      throw _offlineDnsException(request.url);
    });
    site.setSiteHttpClient(siteClient);

    accountClient = MockClient((request) async {
      accountRequests.add(request.url);
      throw _offlineDnsException(request.url);
    });
    sessionStore = _InMemorySessionStore();
    account.configureAccountServiceForTest(
      account.AccountService(
        store: sessionStore,
        client: accountClient,
      ),
    );
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
  });

  tearDown(() async {
    try {
      await cleanupAsyncResources();
    } finally {
      login_state.resetLoginStateForTest();
      account.resetAccountServiceForTest();
      site.setSiteHttpClient(null);
      site.closeSiteHttpClient();
      try {
        siteClient?.close();
      } catch (_) {}
      siteClient = null;
      try {
        accountClient?.close();
      } catch (_) {}
      accountClient = null;
      try {
        await closeStorage().timeout(const Duration(seconds: 5));
      } catch (_) {}
      HttpOverrides.global = previousHttpOverrides;

      for (final dir in List<Directory>.from(tempDirs)) {
        await _deleteDirBestEffort(dir);
      }
      tempDirs.clear();
    }
  });

  testWidgets('list and settings open', (tester) async {
    try {
      final root = await createTempRoot('open-');
      await app.bootstrapApp(
        storageRoot: root.path,
        manageDesktopWindow: false,
        appKey: UniqueKey(),
      );
      await tester.pump();

      await _until(
        tester,
        () => find.byType(HomeScreen).evaluate().isNotEmpty,
      );
      _expectFourTabNav();
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(BrowserScreen), findsNothing);
      _expectNoHomeRecords();
      expect(find.textContaining('发电'), findsNothing);
      expect(find.textContaining('网络加速'), findsNothing);
      expect(p.isWithin(root.path, dataDir.path), isTrue);

      await _until(
        tester,
        () =>
            find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
            find.text('(点击重试)').evaluate().isNotEmpty,
      );
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
      expect(find.byKey(homeRetryAreaKey), findsOneWidget);
      expect(find.text('(点击重试)'), findsOneWidget);

      await _awaitLoginCheck();
      expect(login_state.loginState, login_state.LoginState.noLogin);
      expect(accountRequests, isEmpty);
      expect(rawHttpRequests, isEmpty);
      final initialHomeAttempts = siteRequests.length;
      expect(initialHomeAttempts, greaterThan(0));
      expect(
        siteRequests.every(
          (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
        ),
        isTrue,
      );

      await _tapWhenReady(tester, find.byKey(homeRetryAreaKey));
      await _until(
        tester,
        () =>
            siteRequests.length > initialHomeAttempts &&
            find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
            find.text('(点击重试)').evaluate().isNotEmpty,
      );
      expect(
        siteRequests.every(
          (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
        ),
        isTrue,
      );

      final requestsBeforeShelf = siteRequests.length;
      await _tapMainTab(tester, '我的书架');
      await _until(
        tester,
        () => find.byKey(favouriteGuestLoginPromptKey).evaluate().isNotEmpty,
      );
      for (final (key, page) in const [
        (favouriteHistoryEntryKey, ComicHistoriesScreen),
        (favouriteDownloadsEntryKey, DownloadsScreen),
      ]) {
        final entry = find.byKey(key);
        await tester.ensureVisible(entry);
        await _tapWhenReady(tester, entry);
        await _until(tester, () => find.byType(page).evaluate().isNotEmpty);
        await tester.pageBack();
        await _until(
          tester,
          () => find.byType(page).evaluate().isEmpty &&
              find.byType(FavouriteScreen).evaluate().isNotEmpty,
        );
      }
      expect(siteRequests.length, requestsBeforeShelf);
      expect(accountRequests, isEmpty);
      expect(rawHttpRequests, isEmpty);

      // Tap 更新 tab to open BrowserScreen (/albums.html) and verify offline list prompt.
      final attemptsBeforeUpdatesTab = siteRequests.length;
      await _tapMainTab(tester, '更新');
      await _until(
        tester,
        () => find.byType(BrowserScreen).evaluate().isNotEmpty,
      );
      expect(find.byType(BrowserScreen), findsOneWidget);
      expect(find.text('全部漫画'), findsOneWidget);

      await _until(
        tester,
        () =>
            find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
            find.text('(点击重试)').evaluate().isNotEmpty,
      );
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
      expect(find.text('(点击重试)'), findsOneWidget);
      final updatesRequests = siteRequests.sublist(attemptsBeforeUpdatesTab);
      expect(updatesRequests, isNotEmpty);
      expect(
        updatesRequests.every(
          (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/albums.html',
        ),
        isTrue,
      );
      expect(login_state.loginState, login_state.LoginState.noLogin);
      expect(accountRequests, isEmpty);
      expect(rawHttpRequests, isEmpty);

      await _tapWhenReady(tester, find.byIcon(Icons.settings));
      await _untilHitTestableAndSettled(tester, find.text('设置'));
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);
      expect(find.text('软件版本'), findsOneWidget);
      expect(find.text(currentVersion()), findsOneWidget);
      expect(find.text('未登录'), findsOneWidget);
      expect(find.textContaining('发电'), findsNothing);
      expect(find.textContaining('网络加速'), findsNothing);
    } finally {
      await stopAppAndCloseStorage(tester);
    }
  });

  testWidgets(
    'offline cold start and restart persist settings and show clear offline prompt',
    (tester) async {
      try {
        final root = await createTempRoot('restart-');

        // Cold start #1 (completely offline, empty temporary storage).
        await app.bootstrapApp(
          storageRoot: root.path,
          manageDesktopWindow: false,
          appKey: UniqueKey(),
        );
        await tester.pump();

        await _until(
          tester,
          () => find.byType(HomeScreen).evaluate().isNotEmpty,
        );
        _expectFourTabNav();
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(find.byType(BrowserScreen), findsNothing);
        _expectNoHomeRecords();
        expect(find.textContaining('发电'), findsNothing);
        expect(find.textContaining('网络加速'), findsNothing);
        expect(p.isWithin(root.path, dataDir.path), isTrue);

        await _until(
          tester,
          () =>
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击重试)').evaluate().isNotEmpty,
        );
        expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
        expect(find.byKey(homeRetryAreaKey), findsOneWidget);
        final firstHomeLoadCount = siteRequests.length;
        expect(firstHomeLoadCount, greaterThan(0));
        expect(
          siteRequests.every(
            (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
          ),
          isTrue,
        );
        await _tapWhenReady(tester, find.byKey(homeRetryAreaKey));
        await _until(
          tester,
          () =>
              siteRequests.length > firstHomeLoadCount &&
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击重试)').evaluate().isNotEmpty,
        );
        expect(
          siteRequests.every(
            (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
          ),
          isTrue,
        );

        // Tap 更新 tab (BrowserScreen = /albums.html) and verify stream offline prompt & retry.
        final attemptsBeforeUpdatesTab = siteRequests.length;
        await _tapMainTab(tester, '更新');
        await _until(
          tester,
          () => find.byType(BrowserScreen).evaluate().isNotEmpty,
        );
        expect(find.byType(BrowserScreen), findsOneWidget);
        expect(find.text('全部漫画'), findsOneWidget);

        await _until(
          tester,
          () =>
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击重试)').evaluate().isNotEmpty,
        );
        expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
        final firstBrowserLoadCount = siteRequests.length;
        final initialUpdatesRequests =
            siteRequests.sublist(attemptsBeforeUpdatesTab);
        expect(initialUpdatesRequests, isNotEmpty);
        expect(
          initialUpdatesRequests.every(
            (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/albums.html',
          ),
          isTrue,
        );
        await _tapWhenReady(tester, find.text('连接不上啦, 请检查网络'));
        await _until(
          tester,
          () =>
              siteRequests.length > firstBrowserLoadCount &&
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击重试)').evaluate().isNotEmpty,
        );
        final streamRetryRequests = siteRequests.sublist(firstBrowserLoadCount);
        expect(streamRetryRequests, isNotEmpty);
        expect(
          streamRetryRequests.every(
            (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/albums.html',
          ),
          isTrue,
        );

        // Open settings and modify preferences via UI.
        await _tapWhenReady(tester, find.byIcon(Icons.settings));
        await _untilHitTestableAndSettled(tester, find.text('设置'));
        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(find.textContaining('发电'), findsNothing);
        expect(find.textContaining('网络加速'), findsNothing);

        final settingsScrollable = find.descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        );

        // Apply an explicit origin preset after a neutral first launch.
        final themeTile = find.widgetWithText(ListTile, '主题');
        await _scrollToVisible(tester, themeTile, settingsScrollable, 200);
        expect(
          find.descendant(of: themeTile, matching: find.text('默认黑白')),
          findsOneWidget,
        );
        await _tapWhenReady(tester, themeTile);
        await _until(tester, () => find.text('选择主题').evaluate().isNotEmpty);
        await _tapWhenReady(tester, find.text('origin'));
        await _until(
          tester,
          () =>
              find.text('选择主题').evaluate().isEmpty &&
              find
                  .descendant(of: themeTile, matching: find.text('origin'))
                  .evaluate()
                  .isNotEmpty,
        );

        // Toggle reader preferences.
        final noAnimeSwitch =
            find.widgetWithText(SwitchListTile, '阅读器无翻页动画');
        await _scrollToVisible(tester, noAnimeSwitch, settingsScrollable, 200);
        expect(tester.widget<SwitchListTile>(noAnimeSwitch).value, isFalse);
        await _tapWhenReady(tester, noAnimeSwitch);
        await _until(
          tester,
          () => tester.widget<SwitchListTile>(noAnimeSwitch).value,
        );

        final viewedMarkSwitch =
            find.widgetWithText(SwitchListTile, '显示看过标识');
        await _scrollToVisible(
          tester,
          viewedMarkSwitch,
          settingsScrollable,
          200,
        );
        expect(tester.widget<SwitchListTile>(viewedMarkSwitch).value, isFalse);
        await _tapWhenReady(tester, viewedMarkSwitch);
        await _until(
          tester,
          () => tester.widget<SwitchListTile>(viewedMarkSwitch).value,
        );

        // Switch mirror host: ACGBUZZ -> ACGSITE (current publish-page preset).
        final hostTile = find.widgetWithText(ListTile, '分流');
        await _scrollToVisible(tester, hostTile, settingsScrollable, -200);
        expect(
          find.descendant(
            of: hostTile,
            matching: find.textContaining('ACGBUZZ'),
          ),
          findsOneWidget,
        );
        await _tapWhenReady(tester, hostTile);
        await _until(tester, () => find.text('选择预设').evaluate().isNotEmpty);
        await _tapWhenReady(tester, find.text('选择预设'));
        await _until(tester, () => find.text('ACGSITE').evaluate().isNotEmpty);
        expect(find.text('ACGBUZZ'), findsOneWidget);
        expect(find.text('ACGSITE'), findsOneWidget);
        expect(find.text('CLOUDSHOP'), findsNothing);
        await _tapWhenReady(tester, find.text('ACGSITE'));
        await _until(
          tester,
          () =>
              find.text('ACGSITE').evaluate().isEmpty &&
              find
                  .descendant(
                    of: hostTile,
                    matching: find.textContaining('ACGSITE'),
                  )
                  .evaluate()
                  .isNotEmpty,
        );
        await _awaitLoginCheck();
        expect(login_state.loginState, login_state.LoginState.noLogin);
        expect(accountRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);

        // Return to 更新 tab (BrowserScreen) and switch to pager mode via bottom sheet.
        Navigator.of(tester.element(find.byType(SettingsScreen))).pop();
        await tester.pump();
        await _until(
          tester,
          () => find.byType(SettingsScreen).evaluate().isEmpty,
        );
        expect(find.byType(BrowserScreen), findsOneWidget);
        expect(find.text('全部漫画'), findsOneWidget);

        await _tapWhenReady(tester, find.byIcon(Icons.menu));
        await _tapWhenReady(tester, find.text('流式'));
        await _until(
          tester,
          () => find.text('请选择分页模式').evaluate().isNotEmpty,
        );
        await _tapWhenReady(tester, find.text('分页器'));
        await _until(
          tester,
          () =>
              find.text('请选择分页模式').evaluate().isEmpty &&
              find.text('分页器').evaluate().isNotEmpty,
        );
        Navigator.of(tester.element(find.text('分页器'))).pop();
        await tester.pump();
        await _until(
          tester,
          () =>
              find.text('分页器').evaluate().isEmpty &&
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击刷新)').evaluate().isNotEmpty,
        );
        expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
        expect(find.text('(点击刷新)'), findsOneWidget);

        final pagerAttemptsBeforeRetry = siteRequests.length;
        await _tapWhenReady(tester, find.text('(点击刷新)'));
        await _until(
          tester,
          () =>
              siteRequests.length > pagerAttemptsBeforeRetry &&
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击刷新)').evaluate().isNotEmpty,
        );
        final postSwitchPagerRequests =
            siteRequests.sublist(pagerAttemptsBeforeRetry);
        expect(postSwitchPagerRequests, isNotEmpty);
        expect(
          postSwitchPagerRequests.every(
            (uri) =>
                uri.host == 'www.wnacg.site' && uri.path == '/albums.html',
          ),
          isTrue,
        );

        // Simulate a full cold restart against the same temp storage root.
        await stopAppAndCloseStorage(tester);
        login_state.resetLoginStateForTest();
        siteRequests.clear();

        await app.bootstrapApp(
          storageRoot: root.path,
          manageDesktopWindow: false,
          appKey: UniqueKey(),
        );
        await tester.pump();

        await _until(
          tester,
          () => find.byType(HomeScreen).evaluate().isNotEmpty,
        );
        _expectFourTabNav();
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(find.byType(BrowserScreen), findsNothing);
        expect(find.textContaining('发电'), findsNothing);
        expect(find.textContaining('网络加速'), findsNothing);
        expect(p.isWithin(root.path, dataDir.path), isTrue);

        await _until(
          tester,
          () =>
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击重试)').evaluate().isNotEmpty,
        );
        expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
        expect(find.byKey(homeRetryAreaKey), findsOneWidget);
        expect(siteRequests, isNotEmpty);
        expect(
          siteRequests.every(
            (uri) => uri.host == 'www.wnacg.site' && uri.path == '/',
          ),
          isTrue,
        );

        final requestsBeforeUpdatesTab = siteRequests.length;
        await _tapMainTab(tester, '更新');
        await _until(
          tester,
          () =>
              find.byType(BrowserScreen).evaluate().isNotEmpty &&
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击刷新)').evaluate().isNotEmpty,
        );
        expect(find.text('全部漫画'), findsOneWidget);
        expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
        expect(find.text('(点击刷新)'), findsOneWidget);

        await _awaitLoginCheck();
        expect(login_state.loginState, login_state.LoginState.noLogin);
        expect(accountRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        final updatesTabRequests =
            siteRequests.sublist(requestsBeforeUpdatesTab);
        expect(updatesTabRequests, isNotEmpty);
        expect(
          updatesTabRequests.every(
            (uri) =>
                uri.host == 'www.wnacg.site' && uri.path == '/albums.html',
          ),
          isTrue,
        );

        // Re-open settings and verify all persisted preferences.
        await _tapWhenReady(tester, find.byIcon(Icons.settings));
        await _untilHitTestableAndSettled(tester, find.text('设置'));
        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(find.text('未登录'), findsOneWidget);
        expect(
          find.descendant(
            of: find.widgetWithText(ListTile, '分流'),
            matching: find.textContaining('ACGSITE'),
          ),
          findsOneWidget,
        );

        final restartScrollable = find.descendant(
          of: find.byType(SettingsScreen),
          matching: find.byType(Scrollable),
        );
        await _scrollToVisible(tester, themeTile, restartScrollable, 200);
        expect(
          find.descendant(of: themeTile, matching: find.text('origin')),
          findsOneWidget,
        );

        await _scrollToVisible(tester, noAnimeSwitch, restartScrollable, 200);
        expect(tester.widget<SwitchListTile>(noAnimeSwitch).value, isTrue);

        await _scrollToVisible(
          tester,
          viewedMarkSwitch,
          restartScrollable,
          200,
        );
        expect(tester.widget<SwitchListTile>(viewedMarkSwitch).value, isTrue);

        expect(await methods.loadProperty(k: 'theme.light'), 'origin');
        expect(
          await methods.loadProperty(k: 'host'),
          'https://www.wnacg.site',
        );
        expect(await methods.loadProperty(k: 'host_source'), 'preset');
        expect(await methods.loadProperty(k: 'noReaderAnime'), 'true');
        expect(await methods.loadProperty(k: 'showViewedMark'), 'true');
        expect(
          await methods.loadProperty(k: 'pager_controller_mode'),
          'PagerControllerMode.pager',
        );
      } finally {
        await stopAppAndCloseStorage(tester);
      }
    },
  );

  testWidgets(
    'offline cold start migrates retired legacy preset and isolates sessions across mirror switch',
    (tester) async {
      try {
        final root = await createTempRoot('migration-isolation-');
        const buzzOrigin = 'https://www.wnacg.buzz';
        const siteOrigin = 'https://www.wnacg.site';

        // Seed a retired legacy preset saved before host_source tracking and
        // an existing session cookie bound only to the default ACGBUZZ origin.
        await initStorage(root: root.path);
        await methods.saveProperty(k: 'fc_host', v: 'true');
        await methods.saveProperty(k: 'host', v: 'https://www.cloudwn.shop');
        await methods.saveProperty(k: 'host_source', v: '');
        await closeStorage();
        await sessionStore.writeCookie(buzzOrigin, 'MPIC_AUTH=buzz_session');

        // Cold start #1 migrates retired preset -> default ACGBUZZ host.
        await app.bootstrapApp(
          storageRoot: root.path,
          manageDesktopWindow: false,
          appKey: UniqueKey(),
        );
        await tester.pump();

        await _until(
          tester,
          () => find.byType(HomeScreen).evaluate().isNotEmpty,
        );
        expect(find.byType(BrowserScreen), findsNothing);
        await _until(
          tester,
          () =>
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击重试)').evaluate().isNotEmpty,
        );
        await _awaitLoginCheck();

        expect(siteRequests, isNotEmpty);
        expect(
          siteRequests.every(
            (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
          ),
          isTrue,
        );
        expect(login_state.loginState, login_state.LoginState.fail);
        expect(accountRequests, isNotEmpty);
        expect(
          accountRequests.every((uri) => uri.host == 'www.wnacg.buzz'),
          isTrue,
        );
        expect(await methods.loadProperty(k: 'host'), buzzOrigin);
        expect(await methods.loadProperty(k: 'host_source'), 'preset');

        // Tap 更新 tab and confirm BrowserScreen (/albums.html) targets migrated buzzOrigin.
        final migrationBeforeUpdatesTab = siteRequests.length;
        await _tapMainTab(tester, '更新');
        await _until(
          tester,
          () => find.byType(BrowserScreen).evaluate().isNotEmpty,
        );
        await _until(
          tester,
          () =>
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击重试)').evaluate().isNotEmpty,
        );
        final migrationUpdatesRequests =
            siteRequests.sublist(migrationBeforeUpdatesTab);
        expect(migrationUpdatesRequests, isNotEmpty);
        expect(
          migrationUpdatesRequests.every(
            (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/albums.html',
          ),
          isTrue,
        );

        // Switch mirror to ACGSITE and confirm strict per-origin isolation.
        await _tapWhenReady(tester, find.byIcon(Icons.settings));
        await _untilHitTestableAndSettled(tester, find.text('设置'));
        expect(find.text('登录失败'), findsOneWidget);

        accountRequests.clear();
        siteRequests.clear();

        final hostTile = find.widgetWithText(ListTile, '分流');
        expect(
          find.descendant(
            of: hostTile,
            matching: find.textContaining('ACGBUZZ'),
          ),
          findsOneWidget,
        );
        await _tapWhenReady(tester, hostTile);
        await _until(tester, () => find.text('选择预设').evaluate().isNotEmpty);
        await _tapWhenReady(tester, find.text('选择预设'));
        await _until(tester, () => find.text('ACGSITE').evaluate().isNotEmpty);
        expect(find.text('CLOUDSHOP'), findsNothing);
        await _tapWhenReady(tester, find.text('ACGSITE'));
        await _until(
          tester,
          () =>
              find.text('ACGSITE').evaluate().isEmpty &&
              find
                  .descendant(
                    of: hostTile,
                    matching: find.textContaining('ACGSITE'),
                  )
                  .evaluate()
                  .isNotEmpty,
        );
        await _awaitLoginCheck();
        await _until(tester, () => find.text('未登录').evaluate().isNotEmpty);

        expect(login_state.loginState, login_state.LoginState.noLogin);
        expect(find.text('登录失败'), findsNothing);
        expect(accountRequests, isEmpty);
        expect(siteRequests, isNotEmpty);
        expect(
          siteRequests.every(
            (uri) =>
                uri.host == 'www.wnacg.site' &&
                (uri.path == '/' || uri.path == '/albums.html'),
          ),
          isTrue,
        );
        expect(
          await sessionStore.readCookie(buzzOrigin),
          'MPIC_AUTH=buzz_session',
        );
        expect(await sessionStore.readCookie(siteOrigin), isNull);

        // Pop Settings back to 更新 tab and verify retry stays strictly on ACGSITE.
        Navigator.of(tester.element(find.byType(SettingsScreen))).pop();
        await tester.pump();
        await _until(
          tester,
          () =>
              find.byType(SettingsScreen).evaluate().isEmpty &&
              find.byType(BrowserScreen).evaluate().isNotEmpty &&
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击重试)').evaluate().isNotEmpty,
        );
        final postSwitchRetryStart = siteRequests.length;
        await _tapWhenReady(tester, find.text('连接不上啦, 请检查网络'));
        await _until(
          tester,
          () =>
              siteRequests.length > postSwitchRetryStart &&
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击重试)').evaluate().isNotEmpty,
        );
        final postSwitchBrowserRequests =
            siteRequests.sublist(postSwitchRetryStart);
        expect(postSwitchBrowserRequests, isNotEmpty);
        expect(
          postSwitchBrowserRequests.every(
            (uri) => uri.host == 'www.wnacg.site' && uri.path == '/albums.html',
          ),
          isTrue,
        );
        expect(accountRequests, isEmpty);

        // Restart confirms persisted ACGSITE host with zero cross-origin leak.
        await stopAppAndCloseStorage(tester);
        login_state.resetLoginStateForTest();
        accountRequests.clear();
        siteRequests.clear();

        await app.bootstrapApp(
          storageRoot: root.path,
          manageDesktopWindow: false,
          appKey: UniqueKey(),
        );
        await tester.pump();
        await _until(
          tester,
          () => find.byType(HomeScreen).evaluate().isNotEmpty,
        );
        expect(find.byType(BrowserScreen), findsNothing);
        await _until(
          tester,
          () =>
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击重试)').evaluate().isNotEmpty,
        );
        await _awaitLoginCheck();

        expect(login_state.loginState, login_state.LoginState.noLogin);
        expect(accountRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(siteRequests, isNotEmpty);
        expect(
          siteRequests.every(
            (uri) => uri.host == 'www.wnacg.site' && uri.path == '/',
          ),
          isTrue,
        );

        final restartBeforeUpdatesTab = siteRequests.length;
        await _tapMainTab(tester, '更新');
        await _until(
          tester,
          () => find.byType(BrowserScreen).evaluate().isNotEmpty,
        );
        await _until(
          tester,
          () =>
              find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
              find.text('(点击重试)').evaluate().isNotEmpty,
        );
        final restartUpdatesRequests =
            siteRequests.sublist(restartBeforeUpdatesTab);
        expect(restartUpdatesRequests, isNotEmpty);
        expect(
          restartUpdatesRequests.every(
            (uri) => uri.host == 'www.wnacg.site' && uri.path == '/albums.html',
          ),
          isTrue,
        );
        expect(accountRequests, isEmpty);
        expect(rawHttpRequests, isEmpty);
        expect(
          await sessionStore.readCookie(buzzOrigin),
          'MPIC_AUTH=buzz_session',
        );
        expect(await sessionStore.readCookie(siteOrigin), isNull);
        expect(await methods.loadProperty(k: 'host'), siteOrigin);
        expect(await methods.loadProperty(k: 'host_source'), 'preset');
      } finally {
        await stopAppAndCloseStorage(tester);
      }
    },
  );
}

SocketException _offlineDnsException(Uri uri) {
  final host = uri.host.isEmpty ? 'www.wnacg.buzz' : uri.host;
  return SocketException(
    "Failed host lookup: '$host'",
    osError: const OSError('No such host is known.', 11001),
  );
}

Future<void> _awaitLoginCheck() async {
  final pending = login_state.activeLoginCheckFuture;
  if (pending != null) {
    await pending;
  }
}

Rect _viewportRect(WidgetTester tester) {
  final view = tester.view;
  final logicalSize = view.physicalSize / view.devicePixelRatio;
  return Offset.zero & logicalSize;
}

bool _isRectWithinViewport(Rect rect, Rect viewport) {
  if (rect.width <= 0 || rect.height <= 0) {
    return false;
  }
  const tolerance = 1.0;
  return viewport.contains(rect.center) &&
      rect.left >= viewport.left - tolerance &&
      rect.top >= viewport.top - tolerance &&
      rect.right <= viewport.right + tolerance &&
      rect.bottom <= viewport.bottom + tolerance;
}

bool _rectNearlyEqual(Rect a, Rect b) {
  const epsilon = 0.5;
  return (a.left - b.left).abs() < epsilon &&
      (a.top - b.top).abs() < epsilon &&
      (a.right - b.right).abs() < epsilon &&
      (a.bottom - b.bottom).abs() < epsilon;
}

Future<void> _untilHitTestableAndSettled(
  WidgetTester tester,
  Finder target, {
  int maxAttempts = 80,
  int requiredStableFrames = 3,
}) async {
  Rect? previousRect;
  var stableFrames = 0;

  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump();
    if (target.evaluate().isNotEmpty) {
      final viewport = _viewportRect(tester);
      final rect = tester.getRect(target.first);
      final inViewport = _isRectWithinViewport(rect, viewport);
      final hitTestable = target.hitTestable().evaluate().isNotEmpty;
      if (inViewport && hitTestable) {
        if (previousRect != null && _rectNearlyEqual(rect, previousRect)) {
          stableFrames++;
          if (stableFrames >= requiredStableFrames) {
            return;
          }
        } else {
          stableFrames = 0;
        }
        previousRect = rect;
      } else {
        previousRect = null;
        stableFrames = 0;
      }
    } else {
      previousRect = null;
      stableFrames = 0;
    }

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  final found = target.evaluate().isNotEmpty;
  final rectInfo = found ? '${tester.getRect(target.first)}' : 'not found';
  final hitInfo = target.hitTestable().evaluate().isNotEmpty;
  final viewportInfo = '${_viewportRect(tester)}';
  final texts = tester
      .widgetList<Text>(find.byType(Text))
      .map((text) => text.data)
      .whereType<String>()
      .take(30)
      .join(' | ');
  fail(
    'target did not become visible, hit-testable, and settled: $target '
    '(rect: $rectInfo, viewport: $viewportInfo, hitTestable: $hitInfo). '
    'texts: $texts',
  );
}

Future<void> _tapWhenReady(WidgetTester tester, Finder target) async {
  await _untilHitTestableAndSettled(tester, target);
  await tester.tap(target);
  await tester.pump();
}

void _expectNoHomeRecords() {
  expect(find.byKey(favouriteHistoryEntryKey), findsNothing);
  expect(find.byKey(favouriteDownloadsEntryKey), findsNothing);
  expect(find.text('浏览历史'), findsNothing);
  expect(find.text('本地下载'), findsNothing);
}

void _expectFourTabNav() {
  expect(find.byType(AppScreen), findsOneWidget);
  expect(find.byKey(mainBottomNavKey), findsOneWidget);
  for (final label in const <String>['首页', '更新', '排行', '我的书架']) {
    expect(
      find.descendant(
        of: find.byKey(mainBottomNavKey),
        matching: find.text(label),
      ),
      findsOneWidget,
    );
  }
}

Future<void> _tapMainTab(WidgetTester tester, String label) async {
  await _tapWhenReady(
    tester,
    find.descendant(
      of: find.byKey(mainBottomNavKey),
      matching: find.text(label),
    ),
  );
}

Future<void> _scrollToVisible(
  WidgetTester tester,
  Finder target,
  Finder scrollable,
  double delta,
) async {
  await tester.scrollUntilVisible(target, delta, scrollable: scrollable);
  await tester.ensureVisible(target);
  await tester.pump();
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 80; i++) {
    await tester.pump();
    if (ready()) {
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    if (ready()) {
      return;
    }
  }
  final texts = tester
      .widgetList<Text>(find.byType(Text))
      .map((text) => text.data)
      .whereType<String>()
      .take(30)
      .join(' | ');
  fail('screen did not appear. texts: $texts');
}

Future<void> _deleteDirBestEffort(Directory dir) async {
  if (!await dir.exists()) return;
  try {
    await dir.delete(recursive: true);
  } catch (_) {
    // Best-effort cleanup for Windows file-handle release timing.
  }
}

class _InMemorySessionStore implements account.SessionStore {
  final Map<String, String> _entries = <String, String>{};

  @override
  Future<String?> readCookie(String origin) async {
    return _entries[account.normalizeHttpsOrigin(origin)];
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    _entries[account.normalizeHttpsOrigin(origin)] =
        account.sanitizeCookieHeader(cookieHeader);
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _entries.remove(account.normalizeHttpsOrigin(origin));
  }
}

class _OfflineHttpOverrides extends HttpOverrides {
  final void Function(String method, Uri uri) onRequest;

  _OfflineHttpOverrides(this.onRequest);

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return _OfflineHttpClient(onRequest);
  }
}

class _OfflineHttpClient implements HttpClient {
  final void Function(String method, Uri uri) onRequest;

  _OfflineHttpClient(this.onRequest);

  @override
  bool autoUncompress = true;

  @override
  Duration? connectionTimeout;

  @override
  Duration idleTimeout = const Duration(seconds: 15);

  @override
  int? maxConnectionsPerHost;

  @override
  String? userAgent;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    onRequest(method, url);
    return Future<HttpClientRequest>.error(_offlineDnsException(url));
  }

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) {
    return openUrl(
      method,
      Uri(scheme: 'http', host: host, port: port, path: path),
    );
  }

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);

  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);

  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);

  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);

  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      open('GET', host, port, path);

  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      open('POST', host, port, path);

  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      open('HEAD', host, port, path);

  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      open('PUT', host, port, path);

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      open('DELETE', host, port, path);

  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      open('PATCH', host, port, path);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError(
      'Offline HttpClient does not support ${invocation.memberName}',
    );
  }
}
