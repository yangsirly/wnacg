import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/downloads.dart' as downloads;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/auto_clean.dart' as auto_clean;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/lab/share/shelf_lists.dart' show ReadingListsScreen;
import 'package:wnacg/main.dart';
import 'package:wnacg/screens/app_screen.dart';
import 'package:wnacg/screens/browser_screen.dart';
import 'package:wnacg/screens/comic_histories_screen.dart';
import 'package:wnacg/screens/components/error_types.dart';
import 'package:wnacg/screens/downloads_screen.dart';
import 'package:wnacg/screens/favourite_screen.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

void main() {
  final tempDirs = <Directory>[];
  final rawHttpRequests = <String>[];
  final siteRequests = <Uri>[];
  final accountRequests = <Uri>[];
  HttpOverrides? previousHttpOverrides;
  MockClient? siteClient;
  MockClient? accountClient;
  late _InMemorySessionStore sessionStore;
  var activeLaunchToken = 0;
  late Zone testZone;
  final testStopwatch = Stopwatch();

  void logStage(String stage) {
    debugPrint(
      '[offline_startup_test +${testStopwatch.elapsedMilliseconds}ms] $stage',
    );
  }

  /// Runs real async work (SQLite FFI, file I/O, or futures created across
  /// zones) inside [testZone] while cooperatively pumping [FakeAsync] and
  /// yielding to the real Dart event loop.
  ///
  /// Bare `tester.runAsync(...)` pauses `FakeAsync` microtasks/timers until it
  /// returns; if SQLite or background futures initiated in widget `FakeAsync`
  /// are still completing, bare `runAsync` deadlocks. Interleaving `pump()`
  /// with short real-async yields lets both zones make progress with a bounded
  /// wall-clock timeout and without swallowing exceptions.
  Future<T> runRealAsyncWithPump<T>(
    WidgetTester tester,
    Future<T> Function() action, {
    required String stage,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    logStage('$stage:start');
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

    final stopwatch = Stopwatch()..start();
    while (!done) {
      if (stopwatch.elapsed >= timeout) {
        logStage('$stage:timeout(${stopwatch.elapsedMilliseconds}ms)');
        throw TimeoutException(
          'Stage "$stage" timed out after ${stopwatch.elapsedMilliseconds}ms.',
          timeout,
        );
      }
      await tester.pump();
      if (done) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      if (done) {
        break;
      }
      await tester.pump(const Duration(milliseconds: 20));
    }

    if (error != null) {
      logStage('$stage:error(${error.runtimeType})');
      Error.throwWithStackTrace(error!, stackTrace ?? StackTrace.current);
    }
    logStage('$stage:done(${stopwatch.elapsedMilliseconds}ms)');
    return result as T;
  }

  Future<void> drainAsyncAndPump(WidgetTester tester, {int cycles = 6}) async {
    for (var i = 0; i < cycles; i++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> awaitLoginCheckWithPump(
    WidgetTester tester, {
    required String stage,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final pending = login_state.activeLoginCheckFuture;
    if (pending == null) {
      return;
    }
    await runRealAsyncWithPump<void>(
      tester,
      () => pending,
      stage: stage,
      timeout: timeout,
    );
  }

  Future<Directory> createTempRoot(WidgetTester tester, String suffix) async {
    final dir = await runRealAsyncWithPump<Directory>(
      tester,
      () => Directory.systemTemp.createTemp('wnacg_offline_startup_$suffix'),
      stage: 'createTempRoot($suffix)',
      timeout: const Duration(seconds: 10),
    );
    tempDirs.add(dir);
    return dir;
  }

  Future<void> launchApp(
    WidgetTester tester, {
    required Future<void> Function() ensureStorage,
  }) async {
    final token = ++activeLaunchToken;
    await tester.pumpWidget(
      MyApp(
        key: UniqueKey(),
        manageDesktopWindow: false,
        ensureStorage: () {
          if (token != activeLaunchToken) {
            return Future<void>.value();
          }
          return ensureStorage();
        },
      ),
    );
    await tester.pump();
  }

  Future<void> stopAppAndCloseStorage(
    WidgetTester tester, {
    required String stage,
  }) async {
    logStage('$stage:unmount');
    activeLaunchToken++;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await drainAsyncAndPump(tester);

    await awaitLoginCheckWithPump(tester, stage: '$stage:awaitLogin');
    await runRealAsyncWithPump<void>(
      tester,
      () => downloads.stopDownloads(),
      stage: '$stage:stopDownloads',
      timeout: const Duration(seconds: 10),
    );
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    final pendingAutoClean = auto_clean.activeStartupAutoCleanFuture;
    if (pendingAutoClean != null) {
      await runRealAsyncWithPump<void>(
        tester,
        () => pendingAutoClean.then<void>((_) {}),
        stage: '$stage:awaitAutoClean',
        timeout: const Duration(seconds: 10),
      );
    }
    await runRealAsyncWithPump<void>(
      tester,
      () => closeStorage(),
      stage: '$stage:closeStorage',
      timeout: const Duration(seconds: 15),
    );
    await drainAsyncAndPump(tester, cycles: 2);
  }

  setUp(() {
    testZone = Zone.current;
    rootBundle.evict('lib/assets/version.txt');
    testStopwatch
      ..reset()
      ..start();
    activeLaunchToken++;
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
      account.AccountService(store: sessionStore, client: accountClient),
    );
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
  });

  tearDown(() async {
    activeLaunchToken++;
    downloads.resetDownloadManagerConfig();
    cache.resetImageCacheForTest();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    site.setSiteHttpClient(null);
    site.closeSiteHttpClient();
    siteClient?.close();
    siteClient = null;
    accountClient?.close();
    accountClient = null;
    HttpOverrides.global = previousHttpOverrides;

    for (final dir in List<Directory>.from(tempDirs)) {
      await _deleteDirBestEffort(dir);
    }
    tempDirs.clear();
  });

  group('offline error classification', () {
    test('classifies real Dart offline and network failures as network errors', () {
      final dnsError = _offlineDnsException(
        Uri.parse('https://www.wnacg.buzz/albums.html'),
      );
      expect(errorType('$dnsError'), errorTypeNetwork);
      expect(
        errorType(
          '${const SocketException('Network is unreachable', osError: OSError('Network is unreachable', 101))}',
        ),
        errorTypeNetwork,
      );
      expect(
        errorType('${const SocketException('Connection refused')}'),
        errorTypeNetwork,
      );
      expect(
        errorType('${const SocketException('Connection reset by peer')}'),
        errorTypeNetwork,
      );
      expect(
        errorType(
          '${http.ClientException("Failed host lookup: 'www.wnacg.buzz'", Uri.parse('https://www.wnacg.buzz/albums.html'))}',
        ),
        errorTypeNetwork,
      );
      expect(
        errorType(
          '${const HandshakeException('Connection terminated during handshake')}',
        ),
        errorTypeNetwork,
      );
      expect(
        errorType(
          '${site.SiteTimeoutException('Site request timed out after 15000ms.', duration: const Duration(seconds: 15), uri: Uri.parse('https://www.wnacg.buzz/albums.html'))}',
        ),
        errorTypeNetwork,
      );
      expect(
        errorType('${account.AccountException.network('Network unreachable')}'),
        errorTypeNetwork,
      );

      expect(
        errorType(
          '${const site.SiteParseException('Comic list page is missing expected list container structure.')}',
        ),
        isEmpty,
      );
      expect(
        errorType(
          '${const site.SiteHttpException('Unexpected HTTP status 404.', statusCode: 404)}',
        ),
        isEmpty,
      );
      expect(
        errorType('${account.AccountException.noLogin('NO_LOGIN: empty')}'),
        isEmpty,
      );
      expect(errorType('OS Error: Permission denied'), errorTypePermission);
      expect(errorType('time is not synchronize'), errorTypeTime);
      expect(errorType('album is under review'), errorTypeUnderReview);
    });
  });

  group('M0 offline startup and restart', () {
    testWidgets(
      'offline cold start opens guest homepage, shows clear offline prompt, and persists settings across restart',
      timeout: const Timeout(Duration(seconds: 60)),
      (tester) async {
        var testFailed = false;
        try {
          final root = await createTempRoot(tester, 'cold_restart_');

          // Cold start #1 with an empty temporary storage root.
          await runRealAsyncWithPump<void>(
            tester,
            () => initStorage(root: root.path),
            stage: 'cold_start_1:initStorage',
          );
          await launchApp(
            tester,
            ensureStorage: () => initStorage(root: root.path),
          );

          await _pumpUntil(
            tester,
            () => find.byType(HomeScreen).evaluate().isNotEmpty,
            stage: 'cold_start_1:home_ready',
          );
          logStage('cold_start_1:home_ready');
          _expectFourTabNav();
          expect(find.byType(HomeScreen), findsOneWidget);
          expect(find.byType(BrowserScreen), findsNothing);
          expect(find.byKey(favouriteHistoryEntryKey), findsNothing);
          expect(find.byKey(favouriteLocalReadingListsEntryKey), findsNothing);
          expect(find.byKey(favouriteDownloadsEntryKey), findsNothing);
          expect(find.text('阅读历史'), findsNothing);
          expect(find.text('我的清单'), findsNothing);
          expect(find.text('下载'), findsNothing);
          expect(find.byIcon(Icons.settings), findsOneWidget);
          expect(find.textContaining('发电'), findsNothing);
          expect(find.textContaining('网络加速'), findsNothing);
          expect(p.isWithin(root.path, dataDir.path), isTrue);

          // Home shows explicit offline network prompt and supports
          // retry while offline without blocking navigation.
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'cold_start_1:home_offline_prompt',
          );
          expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
          expect(find.byKey(homeRetryAreaKey), findsOneWidget);
          expect(find.text('(点击重试)'), findsOneWidget);
          final initialHomeAttempts = siteRequests.length;
          expect(initialHomeAttempts, greaterThan(0));
          expect(
            siteRequests.every(
              (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
            ),
            isTrue,
          );

          await _tapWhenReady(tester, find.byKey(homeRetryAreaKey));
          await _pumpUntil(
            tester,
            () =>
                siteRequests.length > initialHomeAttempts &&
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'cold_start_1:home_retry_prompt',
          );
          expect(
            siteRequests.every(
              (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
            ),
            isTrue,
          );

          await awaitLoginCheckWithPump(
            tester,
            stage: 'cold_start_1:awaitLogin',
          );
          expect(login_state.loginState, login_state.LoginState.noLogin);
          expect(accountRequests, isEmpty);
          expect(rawHttpRequests, isEmpty);

          // Relocated records routes stay offline and require no account.
          final requestsBeforeShelf = siteRequests.length;
          await _tapMainTab(tester, '我的书架');
          await _pumpUntil(
            tester,
            () =>
                find.byKey(favouriteGuestLoginPromptKey).evaluate().isNotEmpty,
            stage: 'cold_start_1:bookshelf_guest_ready',
          );
          for (final (key, page) in const [
            (favouriteHistoryEntryKey, ComicHistoriesScreen),
            (favouriteLocalReadingListsEntryKey, ReadingListsScreen),
            (favouriteDownloadsEntryKey, DownloadsScreen),
          ]) {
            final entry = find.byKey(key);
            await tester.ensureVisible(entry);
            await _tapWhenReady(tester, entry);
            await _pumpUntil(
              tester,
              () => find.byType(page).evaluate().isNotEmpty,
              stage: 'cold_start_1:opened_$page',
            );
            await tester.pageBack();
            await _pumpUntil(
              tester,
              () =>
                  find.byType(page).evaluate().isEmpty &&
                  find.byType(FavouriteScreen).evaluate().isNotEmpty,
              stage: 'cold_start_1:returned_from_$page',
            );
          }
          expect(siteRequests.length, requestsBeforeShelf);
          expect(accountRequests, isEmpty);
          expect(rawHttpRequests, isEmpty);

          // Switch via bottom nav to 更新 tab (BrowserScreen = /albums.html)
          // and verify stream-mode offline prompt & retry.
          final attemptsBeforeUpdatesTab = siteRequests.length;
          await _tapMainTab(tester, '更新');
          await _pumpUntil(
            tester,
            () => find.byType(BrowserScreen).evaluate().isNotEmpty,
            stage: 'cold_start_1:browser_ready',
          );
          logStage('cold_start_1:browser_ready');
          expect(find.byType(BrowserScreen), findsOneWidget);
          expect(
            find.descendant(of: find.byType(AppBar), matching: find.text('更新')),
            findsOneWidget,
          );
          expect(find.byIcon(Icons.settings), findsOneWidget);

          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'cold_start_1:stream_offline_prompt',
          );
          expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
          expect(find.text('(点击重试)'), findsOneWidget);
          final initialStreamAttempts = siteRequests.length;
          final initialUpdatesRequests = siteRequests.sublist(
            attemptsBeforeUpdatesTab,
          );
          expect(initialUpdatesRequests, isNotEmpty);
          expect(
            initialUpdatesRequests.every(
              (uri) =>
                  uri.host == 'www.wnacg.buzz' && uri.path == '/albums.html',
            ),
            isTrue,
          );

          await _tapWhenReady(tester, find.text('连接不上啦, 请检查网络'));
          await _pumpUntil(
            tester,
            () =>
                siteRequests.length > initialStreamAttempts &&
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'cold_start_1:stream_retry_prompt',
          );
          final streamRetryRequests = siteRequests.sublist(
            initialStreamAttempts,
          );
          expect(streamRetryRequests, isNotEmpty);
          expect(
            streamRetryRequests.every(
              (uri) =>
                  uri.host == 'www.wnacg.buzz' && uri.path == '/albums.html',
            ),
            isTrue,
          );
          expect(login_state.loginState, login_state.LoginState.noLogin);
          expect(accountRequests, isEmpty);
          expect(rawHttpRequests, isEmpty);

          // Open SettingsScreen and verify guest state, version fallback, and clean UI.
          await _tapWhenReady(tester, find.byIcon(Icons.settings));
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.text('设置'),
            stage: 'cold_start_1:settings_open',
          );
          expect(find.byType(SettingsScreen), findsOneWidget);
          expect(find.text('设置'), findsOneWidget);
          expect(find.textContaining('发电'), findsNothing);
          expect(find.textContaining('网络加速'), findsNothing);

          // Verify version fallback in 关于与许可.
          await _tapWhenReady(tester, find.byKey(settingsCategoryAboutKey));
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.text('软件版本'),
            stage: 'cold_start_1:about_open',
          );
          expect(find.text('软件版本'), findsOneWidget);
          expect(find.text(currentVersion()), findsOneWidget);
          Navigator.of(
            tester.element(find.byType(SettingsCategoryScreen)),
          ).pop();
          await tester.pumpAndSettle();

          // Verify guest state in 账号与同步, then switch mirror in 网络与搜索.
          await _tapWhenReady(tester, find.byKey(settingsCategoryAccountKey));
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.text('未登录'),
            stage: 'cold_start_1:account_open',
          );
          expect(find.text('未登录'), findsOneWidget);
          expect(find.text('点击打开登录页'), findsOneWidget);
          Navigator.of(
            tester.element(find.byType(SettingsCategoryScreen)),
          ).pop();
          await tester.pumpAndSettle();

          await _tapWhenReady(tester, find.byKey(settingsCategoryNetworkKey));
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.widgetWithText(ListTile, '分流'),
            stage: 'cold_start_1:network_open',
          );

          final networkScrollable = find.descendant(
            of: find.byType(SettingsCategoryScreen),
            matching: find.byType(Scrollable),
          );

          // Switch mirror host: ACGBUZZ -> ACGSITE (current publish-page preset).
          final hostTile = find.widgetWithText(ListTile, '分流');
          await _scrollToVisible(tester, hostTile, networkScrollable, 200);
          expect(
            find.descendant(
              of: hostTile,
              matching: find.textContaining('ACGBUZZ'),
            ),
            findsOneWidget,
          );
          await _tapWhenReady(tester, hostTile);
          await _pumpUntil(
            tester,
            () => find.text('ACGSITE').evaluate().isNotEmpty,
            stage: 'cold_start_1:host_presets_open',
          );
          expect(find.text('ACGBUZZ'), findsOneWidget);
          expect(find.text('ACGSITE'), findsOneWidget);
          expect(find.text('CLOUDSHOP'), findsNothing);
          await _tapWhenReady(tester, find.text('ACGSITE'));
          await _pumpUntil(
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
            stage: 'cold_start_1:host_acgsite_saved',
          );
          await awaitLoginCheckWithPump(
            tester,
            stage: 'cold_start_1:awaitLogin_after_host_switch',
          );
          expect(login_state.loginState, login_state.LoginState.noLogin);
          expect(accountRequests, isEmpty);
          expect(rawHttpRequests, isEmpty);

          Navigator.of(
            tester.element(find.byType(SettingsCategoryScreen)),
          ).pop();
          await tester.pumpAndSettle();

          // Open 外观与显示 for theme, motion, viewed mark, and pager controls.
          await _tapWhenReady(
            tester,
            find.byKey(settingsCategoryAppearanceKey),
          );
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.byKey(settingsLightThemeKey),
            stage: 'cold_start_1:appearance_open',
          );
          final settingsScrollable = find.descendant(
            of: find.byType(SettingsCategoryScreen),
            matching: find.byType(Scrollable),
          );

          // Apply an explicit origin preset after a neutral first launch.
          final themeTile = find.byKey(settingsLightThemeKey);
          await _scrollToVisible(tester, themeTile, settingsScrollable, 200);
          expect(
            find.descendant(of: themeTile, matching: find.text('默认黑白')),
            findsOneWidget,
          );
          await _tapWhenReady(tester, themeTile);
          await _pumpUntil(
            tester,
            () => find.text('选择浅色模式主题').evaluate().isNotEmpty,
            stage: 'cold_start_1:theme_dialog_open',
          );
          await _tapWhenReady(tester, find.text('经典浅色'));
          await _pumpUntil(
            tester,
            () =>
                find.text('选择浅色模式主题').evaluate().isEmpty &&
                find
                    .descendant(of: themeTile, matching: find.text('经典浅色'))
                    .evaluate()
                    .isNotEmpty,
            stage: 'cold_start_1:theme_origin_saved',
          );

          // Toggle a retained global preference; reader-only animation controls
          // belong to the reader settings, not SettingsScreen.
          final reduceAnimationsSwitch = find.widgetWithText(
            SwitchListTile,
            '减少动画',
          );
          await _scrollToVisible(
            tester,
            reduceAnimationsSwitch,
            settingsScrollable,
            200,
          );
          expect(
            tester.widget<SwitchListTile>(reduceAnimationsSwitch).value,
            isFalse,
          );
          await _tapWhenReady(tester, reduceAnimationsSwitch);
          await _pumpUntil(
            tester,
            () => tester.widget<SwitchListTile>(reduceAnimationsSwitch).value,
            stage: 'cold_start_1:reduce_animations_saved',
          );

          final viewedMarkSwitch = find.widgetWithText(
            SwitchListTile,
            '显示看过标识',
          );
          await _scrollToVisible(
            tester,
            viewedMarkSwitch,
            settingsScrollable,
            200,
          );
          expect(
            tester.widget<SwitchListTile>(viewedMarkSwitch).value,
            isFalse,
          );
          await _tapWhenReady(tester, viewedMarkSwitch);
          await _pumpUntil(
            tester,
            () => tester.widget<SwitchListTile>(viewedMarkSwitch).value,
            stage: 'cold_start_1:viewed_mark_saved',
          );

          // +44 moved pager controls from the browser sheet into SettingsScreen
          // ("外观与显示"), so switch pager mode here before closing Settings.
          final pagerModeTile = find.byKey(settingsPagerControllerModeKey);
          await _scrollToVisible(
            tester,
            pagerModeTile,
            settingsScrollable,
            200,
          );
          expect(
            find.descendant(of: pagerModeTile, matching: find.text('流式')),
            findsOneWidget,
          );
          await _tapWhenReady(tester, pagerModeTile);
          await _pumpUntil(
            tester,
            () => find.text('请选择分页模式').evaluate().isNotEmpty,
            stage: 'cold_start_1:pager_mode_dialog_open',
          );
          await _tapWhenReady(tester, find.text('分页器'));
          await _pumpUntil(
            tester,
            () =>
                find.text('请选择分页模式').evaluate().isEmpty &&
                find
                    .descendant(of: pagerModeTile, matching: find.text('分页器'))
                    .evaluate()
                    .isNotEmpty,
            stage: 'cold_start_1:pager_mode_saved',
          );

          // Return to 更新 tab (BrowserScreen): persisted pager mode displays
          // the offline prompt with "(点击刷新)".
          Navigator.of(
            tester.element(find.byType(SettingsCategoryScreen)),
          ).pop();
          await tester.pumpAndSettle();
          Navigator.of(tester.element(find.byType(SettingsScreen))).pop();
          await tester.pump();
          await _pumpUntil(
            tester,
            () =>
                find.byType(SettingsScreen).evaluate().isEmpty &&
                find.byType(BrowserScreen).evaluate().isNotEmpty &&
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击刷新)').evaluate().isNotEmpty,
            stage: 'cold_start_1:pager_offline_prompt',
          );
          expect(find.byType(BrowserScreen), findsOneWidget);
          expect(
            find.descendant(of: find.byType(AppBar), matching: find.text('更新')),
            findsOneWidget,
          );
          expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
          expect(find.text('(点击刷新)'), findsOneWidget);

          final pagerAttemptsBeforeRetry = siteRequests.length;
          await _tapWhenReady(tester, find.text('(点击刷新)'));
          await _pumpUntil(
            tester,
            () =>
                siteRequests.length > pagerAttemptsBeforeRetry &&
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击刷新)').evaluate().isNotEmpty,
            stage: 'cold_start_1:pager_refresh_prompt',
          );
          final postSwitchPagerRequests = siteRequests.sublist(
            pagerAttemptsBeforeRetry,
          );
          expect(postSwitchPagerRequests, isNotEmpty);
          expect(
            postSwitchPagerRequests.every(
              (uri) =>
                  uri.host == 'www.wnacg.site' && uri.path == '/albums.html',
            ),
            isTrue,
          );
          logStage('cold_start_1:pager_refresh_done');

          // Cold restart #2: unmount app, stop background tasks, close SQLite
          // DB, reset in-memory login state, reopen the same temporary
          // directory, and re-run InitScreen.
          await stopAppAndCloseStorage(tester, stage: 'restart_2:stop');
          login_state.resetLoginStateForTest();
          siteRequests.clear();

          await runRealAsyncWithPump<void>(
            tester,
            () => initStorage(root: root.path),
            stage: 'restart_2:initStorage',
          );
          await launchApp(
            tester,
            ensureStorage: () => initStorage(root: root.path),
          );

          await _pumpUntil(
            tester,
            () => find.byType(HomeScreen).evaluate().isNotEmpty,
            stage: 'restart_2:home_ready',
          );
          logStage('restart_2:home_ready');
          _expectFourTabNav();
          expect(find.byType(HomeScreen), findsOneWidget);
          expect(find.byType(BrowserScreen), findsNothing);
          expect(find.textContaining('发电'), findsNothing);
          expect(find.textContaining('网络加速'), findsNothing);
          expect(p.isWithin(root.path, dataDir.path), isTrue);

          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'restart_2:home_offline_prompt',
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

          // Switch to 更新 tab: persisted pager mode immediately displays
          // explicit offline prompt against persisted host.
          final requestsBeforeUpdatesTab = siteRequests.length;
          await _tapMainTab(tester, '更新');
          await _pumpUntil(
            tester,
            () =>
                find.byType(BrowserScreen).evaluate().isNotEmpty &&
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击刷新)').evaluate().isNotEmpty,
            stage: 'restart_2:pager_offline_prompt',
          );
          expect(
            find.descendant(of: find.byType(AppBar), matching: find.text('更新')),
            findsOneWidget,
          );
          expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
          expect(find.text('(点击刷新)'), findsOneWidget);

          await awaitLoginCheckWithPump(tester, stage: 'restart_2:awaitLogin');
          expect(login_state.loginState, login_state.LoginState.noLogin);
          expect(accountRequests, isEmpty);
          expect(rawHttpRequests, isEmpty);
          final updatesTabRequests = siteRequests.sublist(
            requestsBeforeUpdatesTab,
          );
          expect(updatesTabRequests, isNotEmpty);
          expect(
            updatesTabRequests.every(
              (uri) =>
                  uri.host == 'www.wnacg.site' && uri.path == '/albums.html',
            ),
            isTrue,
          );

          // Re-open SettingsScreen and confirm all UI settings survived restart.
          await _tapWhenReady(tester, find.byIcon(Icons.settings));
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.text('设置'),
            stage: 'restart_2:settings_open',
          );
          expect(find.byType(SettingsScreen), findsOneWidget);
          await _tapWhenReady(tester, find.byKey(settingsCategoryAccountKey));
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.text('未登录'),
            stage: 'restart_2:account_open',
          );
          expect(find.text('未登录'), findsOneWidget);
          Navigator.of(
            tester.element(find.byType(SettingsCategoryScreen)),
          ).pop();
          await tester.pumpAndSettle();

          await _tapWhenReady(tester, find.byKey(settingsCategoryNetworkKey));
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.widgetWithText(ListTile, '分流'),
            stage: 'restart_2:network_open',
          );
          expect(
            find.descendant(
              of: find.widgetWithText(ListTile, '分流'),
              matching: find.textContaining('ACGSITE'),
            ),
            findsOneWidget,
          );
          Navigator.of(
            tester.element(find.byType(SettingsCategoryScreen)),
          ).pop();
          await tester.pumpAndSettle();

          await _tapWhenReady(
            tester,
            find.byKey(settingsCategoryAppearanceKey),
          );
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.byKey(settingsLightThemeKey),
            stage: 'restart_2:appearance_open',
          );
          final restartScrollable = find.descendant(
            of: find.byType(SettingsCategoryScreen),
            matching: find.byType(Scrollable),
          );
          await _scrollToVisible(tester, themeTile, restartScrollable, 200);
          expect(
            find.descendant(of: themeTile, matching: find.text('经典浅色')),
            findsOneWidget,
          );

          await _scrollToVisible(
            tester,
            reduceAnimationsSwitch,
            restartScrollable,
            200,
          );
          expect(
            tester.widget<SwitchListTile>(reduceAnimationsSwitch).value,
            isTrue,
          );

          await _scrollToVisible(
            tester,
            viewedMarkSwitch,
            restartScrollable,
            200,
          );
          expect(tester.widget<SwitchListTile>(viewedMarkSwitch).value, isTrue);

          final persisted = await runRealAsyncWithPump<Map<String, String>>(
            tester,
            () async {
              return <String, String>{
                'theme.light': await methods.loadProperty(k: 'theme.light'),
                'host': await methods.loadProperty(k: 'host'),
                'host_source': await methods.loadProperty(k: 'host_source'),
                'appearance.reduce_animations': await methods.loadProperty(
                  k: 'appearance.reduce_animations',
                ),
                'showViewedMark': await methods.loadProperty(
                  k: 'showViewedMark',
                ),
                'pager_controller_mode': await methods.loadProperty(
                  k: 'pager_controller_mode',
                ),
              };
            },
            stage: 'restart_2:verify_persisted_properties',
          );
          expect(
            persisted,
            equals(<String, String>{
              'theme.light': 'origin',
              'host': 'https://www.wnacg.site',
              'host_source': 'preset',
              'appearance.reduce_animations': 'true',
              'showViewedMark': 'true',
              'pager_controller_mode': 'PagerControllerMode.pager',
            }),
          );
          logStage('restart_2:verified_all');
        } catch (_) {
          testFailed = true;
          rethrow;
        } finally {
          if (testFailed) {
            try {
              await stopAppAndCloseStorage(
                tester,
                stage: 'cold_restart:finally_after_failure',
              );
            } catch (cleanupError, cleanupStack) {
              debugPrint(
                '[offline_startup_test] cleanup failed after primary test '
                'error: $cleanupError\n$cleanupStack',
              );
            }
          } else {
            await stopAppAndCloseStorage(tester, stage: 'cold_restart:finally');
          }
        }
      },
    );

    testWidgets(
      'startup storage failure shows retry UI and recovers into offline guest home',
      timeout: const Timeout(Duration(seconds: 60)),
      (tester) async {
        var testFailed = false;
        try {
          final root = await createTempRoot(tester, 'retry_');
          var attempts = 0;

          await launchApp(
            tester,
            ensureStorage: () async {
              attempts++;
              if (attempts == 1) {
                throw const FileSystemException(
                  'Simulated storage open failure',
                );
              }
              await initStorage(root: root.path);
            },
          );

          await _pumpUntil(
            tester,
            () => find.text('本地设置加载失败，点击重试').evaluate().isNotEmpty,
            stage: 'retry:error_ui_shown',
          );
          expect(find.byType(AppScreen), findsNothing);
          expect(find.byType(HomeScreen), findsNothing);
          expect(find.byType(BrowserScreen), findsNothing);
          expect(tester.takeException(), isA<FileSystemException>());
          expect(attempts, 1);

          await _tapWhenReady(tester, find.text('本地设置加载失败，点击重试'));

          await _pumpUntil(
            tester,
            () => find.byType(HomeScreen).evaluate().isNotEmpty,
            stage: 'retry:recovered_home_ready',
          );
          expect(attempts, 2);
          _expectFourTabNav();
          expect(find.byType(HomeScreen), findsOneWidget);
          expect(find.byType(BrowserScreen), findsNothing);
          expect(find.textContaining('发电'), findsNothing);
          expect(find.textContaining('网络加速'), findsNothing);
          expect(p.isWithin(root.path, dataDir.path), isTrue);

          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'retry:home_offline_prompt',
          );
          expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
          expect(find.byKey(homeRetryAreaKey), findsOneWidget);
          final homeAttemptsBeforeRetry = siteRequests.length;
          expect(homeAttemptsBeforeRetry, greaterThan(0));
          expect(
            siteRequests.every(
              (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
            ),
            isTrue,
          );

          await _tapWhenReady(tester, find.byKey(homeRetryAreaKey));
          await _pumpUntil(
            tester,
            () =>
                siteRequests.length > homeAttemptsBeforeRetry &&
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'retry:home_retry_prompt',
          );
          expect(
            siteRequests.every(
              (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
            ),
            isTrue,
          );

          // Tap 更新 tab to confirm recovered BrowserScreen (/albums.html) offline flow.
          final attemptsBeforeUpdatesTab = siteRequests.length;
          await _tapMainTab(tester, '更新');
          await _pumpUntil(
            tester,
            () => find.byType(BrowserScreen).evaluate().isNotEmpty,
            stage: 'retry:recovered_browser_ready',
          );
          expect(find.byType(BrowserScreen), findsOneWidget);
          expect(
            find.descendant(of: find.byType(AppBar), matching: find.text('更新')),
            findsOneWidget,
          );

          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'retry:stream_offline_prompt',
          );
          expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
          final updatesRequests = siteRequests.sublist(
            attemptsBeforeUpdatesTab,
          );
          expect(updatesRequests, isNotEmpty);
          expect(
            updatesRequests.every(
              (uri) =>
                  uri.host == 'www.wnacg.buzz' && uri.path == '/albums.html',
            ),
            isTrue,
          );
          await awaitLoginCheckWithPump(tester, stage: 'retry:awaitLogin');
          expect(login_state.loginState, login_state.LoginState.noLogin);
          expect(accountRequests, isEmpty);
          expect(rawHttpRequests, isEmpty);
        } catch (_) {
          testFailed = true;
          rethrow;
        } finally {
          if (testFailed) {
            try {
              await stopAppAndCloseStorage(
                tester,
                stage: 'retry:finally_after_failure',
              );
            } catch (cleanupError, cleanupStack) {
              debugPrint(
                '[offline_startup_test] cleanup failed after primary test '
                'error: $cleanupError\n$cleanupStack',
              );
            }
          } else {
            await stopAppAndCloseStorage(tester, stage: 'retry:finally');
          }
        }
      },
    );

    testWidgets(
      'offline cold start and restart preserve untouched legacy files in root',
      timeout: const Timeout(Duration(seconds: 60)),
      (tester) async {
        var testFailed = false;
        try {
          final root = await createTempRoot(tester, 'legacy_');
          final legacyDb = File(p.join(root.path, 'properties.db'));
          final legacyVersion = File(p.join(root.path, 'version.txt'));
          const legacyBytes = <int>[0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02];

          await runRealAsyncWithPump<void>(tester, () async {
            await legacyDb.writeAsBytes(legacyBytes, flush: true);
            await legacyVersion.writeAsString('1.3.20', flush: true);
            await initStorage(root: root.path);
          }, stage: 'legacy:setup_and_initStorage');

          await launchApp(
            tester,
            ensureStorage: () => initStorage(root: root.path),
          );
          await _pumpUntil(
            tester,
            () => find.byType(HomeScreen).evaluate().isNotEmpty,
            stage: 'legacy_start_1:home_ready',
          );
          expect(find.byType(BrowserScreen), findsNothing);
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'legacy_start_1:home_offline_prompt',
          );
          expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
          expect(siteRequests, isNotEmpty);
          expect(
            siteRequests.every(
              (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
            ),
            isTrue,
          );

          final legacyStart1BeforeUpdates = siteRequests.length;
          await _tapMainTab(tester, '更新');
          await _pumpUntil(
            tester,
            () => find.byType(BrowserScreen).evaluate().isNotEmpty,
            stage: 'legacy_start_1:browser_ready',
          );
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'legacy_start_1:stream_offline_prompt',
          );
          expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
          final legacyStart1Updates = siteRequests.sublist(
            legacyStart1BeforeUpdates,
          );
          expect(legacyStart1Updates, isNotEmpty);
          expect(
            legacyStart1Updates.every(
              (uri) =>
                  uri.host == 'www.wnacg.buzz' && uri.path == '/albums.html',
            ),
            isTrue,
          );

          expect(p.isWithin(root.path, dataDir.path), isTrue);
          expect(dataDir.path, isNot(equals(root.path)));

          // Restart against the same directory and confirm legacy files remain
          // untouched after a full close + reopen cycle.
          await stopAppAndCloseStorage(tester, stage: 'legacy_restart_2:stop');
          login_state.resetLoginStateForTest();
          siteRequests.clear();

          await runRealAsyncWithPump<void>(
            tester,
            () => initStorage(root: root.path),
            stage: 'legacy_restart_2:initStorage',
          );
          await launchApp(
            tester,
            ensureStorage: () => initStorage(root: root.path),
          );
          await _pumpUntil(
            tester,
            () => find.byType(HomeScreen).evaluate().isNotEmpty,
            stage: 'legacy_restart_2:home_ready',
          );
          expect(find.byType(BrowserScreen), findsNothing);
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'legacy_restart_2:home_offline_prompt',
          );
          expect(siteRequests, isNotEmpty);
          expect(
            siteRequests.every(
              (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
            ),
            isTrue,
          );

          final legacyRestart2BeforeUpdates = siteRequests.length;
          await _tapMainTab(tester, '更新');
          await _pumpUntil(
            tester,
            () => find.byType(BrowserScreen).evaluate().isNotEmpty,
            stage: 'legacy_restart_2:browser_ready',
          );
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'legacy_restart_2:stream_offline_prompt',
          );
          final legacyRestart2Updates = siteRequests.sublist(
            legacyRestart2BeforeUpdates,
          );
          expect(legacyRestart2Updates, isNotEmpty);
          expect(
            legacyRestart2Updates.every(
              (uri) =>
                  uri.host == 'www.wnacg.buzz' && uri.path == '/albums.html',
            ),
            isTrue,
          );
          expect(p.isWithin(root.path, dataDir.path), isTrue);
          expect(dataDir.path, isNot(equals(root.path)));

          await stopAppAndCloseStorage(
            tester,
            stage: 'legacy_restart_2:stop_before_read',
          );

          final legacyState = await runRealAsyncWithPump<Map<String, Object>>(
            tester,
            () async {
              return <String, Object>{
                'dbExists': await legacyDb.exists(),
                'dbBytes': await legacyDb.readAsBytes(),
                'versionExists': await legacyVersion.exists(),
                'versionText': await legacyVersion.readAsString(),
              };
            },
            stage: 'legacy:verify_files',
          );
          expect(legacyState['dbExists'], isTrue);
          expect(legacyState['dbBytes'], equals(legacyBytes));
          expect(legacyState['versionExists'], isTrue);
          expect(legacyState['versionText'], '1.3.20');
          expect(accountRequests, isEmpty);
          expect(rawHttpRequests, isEmpty);
        } catch (_) {
          testFailed = true;
          rethrow;
        } finally {
          if (testFailed) {
            try {
              await stopAppAndCloseStorage(
                tester,
                stage: 'legacy:finally_after_failure',
              );
            } catch (cleanupError, cleanupStack) {
              debugPrint(
                '[offline_startup_test] cleanup failed after primary test '
                'error: $cleanupError\n$cleanupStack',
              );
            }
          } else {
            await stopAppAndCloseStorage(tester, stage: 'legacy:finally');
          }
        }
      },
    );

    testWidgets(
      'offline cold start migrates retired legacy preset to default host and preserves explicit custom mirror across restart',
      timeout: const Timeout(Duration(seconds: 60)),
      (tester) async {
        var testFailed = false;
        try {
          final root = await createTempRoot(tester, 'legacy_host_migration_');

          // Seed a retired legacy preset saved before host_source tracking.
          await runRealAsyncWithPump<void>(tester, () async {
            await initStorage(root: root.path);
            await methods.saveProperty(k: 'fc_host', v: 'true');
            await methods.saveProperty(
              k: 'host',
              v: 'https://www.cloudwn.shop',
            );
            await methods.saveProperty(k: 'host_source', v: '');
            await closeStorage();
          }, stage: 'migration:seed_retired_host');

          // Cold start #1 must migrate retired preset -> default ACGBUZZ host.
          await runRealAsyncWithPump<void>(
            tester,
            () => initStorage(root: root.path),
            stage: 'migration_start_1:initStorage',
          );
          await launchApp(
            tester,
            ensureStorage: () => initStorage(root: root.path),
          );

          await _pumpUntil(
            tester,
            () => find.byType(HomeScreen).evaluate().isNotEmpty,
            stage: 'migration_start_1:home_ready',
          );
          expect(find.byType(BrowserScreen), findsNothing);
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'migration_start_1:home_offline_prompt',
          );
          await awaitLoginCheckWithPump(
            tester,
            stage: 'migration_start_1:awaitLogin',
          );

          expect(siteRequests, isNotEmpty);
          expect(
            siteRequests.every(
              (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
            ),
            isTrue,
          );
          expect(accountRequests, isEmpty);
          expect(rawHttpRequests, isEmpty);

          // Verify 更新 tab (BrowserScreen) also targets the migrated default host.
          final migrationStart1BeforeUpdates = siteRequests.length;
          await _tapMainTab(tester, '更新');
          await _pumpUntil(
            tester,
            () => find.byType(BrowserScreen).evaluate().isNotEmpty,
            stage: 'migration_start_1:browser_ready',
          );
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'migration_start_1:browser_offline_prompt',
          );
          final migrationStart1Updates = siteRequests.sublist(
            migrationStart1BeforeUpdates,
          );
          expect(migrationStart1Updates, isNotEmpty);
          expect(
            migrationStart1Updates.every(
              (uri) =>
                  uri.host == 'www.wnacg.buzz' && uri.path == '/albums.html',
            ),
            isTrue,
          );

          // Return to 首页 and open Settings directly from HomeScreen.
          await _tapMainTab(tester, '首页');
          await _pumpUntil(
            tester,
            () => find.byType(HomeScreen).evaluate().isNotEmpty,
            stage: 'migration_start_1:home_returned',
          );

          // Settings must reflect migrated default preset ACGBUZZ.
          await _tapWhenReady(tester, find.byIcon(Icons.settings));
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.text('设置'),
            stage: 'migration_start_1:settings_open',
          );
          await _tapWhenReady(tester, find.byKey(settingsCategoryNetworkKey));
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.widgetWithText(ListTile, '分流'),
            stage: 'migration_start_1:network_open',
          );
          final hostTile = find.widgetWithText(ListTile, '分流');
          expect(
            find.descendant(
              of: hostTile,
              matching: find.textContaining('ACGBUZZ'),
            ),
            findsOneWidget,
          );

          final migrated = await runRealAsyncWithPump<Map<String, String>>(
            tester,
            () async {
              return <String, String>{
                'host': await methods.loadProperty(k: 'host'),
                'host_source': await methods.loadProperty(k: 'host_source'),
              };
            },
            stage: 'migration_start_1:verify_migrated_properties',
          );
          expect(
            migrated,
            equals(<String, String>{
              'host': 'https://www.wnacg.buzz',
              'host_source': 'preset',
            }),
          );

          // Explicitly save a retired host via manual input -> marked custom.
          await _tapWhenReady(tester, hostTile);
          await _pumpUntil(
            tester,
            () => find.text('手动输入').evaluate().isNotEmpty,
            stage: 'migration_start_1:host_dialog_open',
          );
          await _tapWhenReady(tester, find.text('手动输入'));
          await _pumpUntil(
            tester,
            () =>
                find.byType(TextField).evaluate().isNotEmpty &&
                find.text('确定').evaluate().isNotEmpty,
            stage: 'migration_start_1:custom_input_open',
          );
          await tester.enterText(
            find.byType(TextField),
            'https://www.cloudwn.shop',
          );
          await tester.pump();
          await _tapWhenReady(tester, find.text('确定'));
          await _pumpUntil(
            tester,
            () =>
                find.text('确定').evaluate().isEmpty &&
                find
                    .descendant(
                      of: hostTile,
                      matching: find.textContaining('自定义 (www.cloudwn.shop)'),
                    )
                    .evaluate()
                    .isNotEmpty,
            stage: 'migration_start_1:custom_host_saved',
          );

          // Cold restart #2 must preserve explicit custom host without migrating it away.
          await stopAppAndCloseStorage(
            tester,
            stage: 'migration_restart_2:stop',
          );
          login_state.resetLoginStateForTest();
          siteRequests.clear();

          await runRealAsyncWithPump<void>(
            tester,
            () => initStorage(root: root.path),
            stage: 'migration_restart_2:initStorage',
          );
          await launchApp(
            tester,
            ensureStorage: () => initStorage(root: root.path),
          );
          await _pumpUntil(
            tester,
            () => find.byType(HomeScreen).evaluate().isNotEmpty,
            stage: 'migration_restart_2:home_ready',
          );
          expect(find.byType(BrowserScreen), findsNothing);
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'migration_restart_2:home_offline_prompt',
          );
          await awaitLoginCheckWithPump(
            tester,
            stage: 'migration_restart_2:awaitLogin',
          );

          expect(siteRequests, isNotEmpty);
          expect(
            siteRequests.every(
              (uri) => uri.host == 'www.cloudwn.shop' && uri.path == '/',
            ),
            isTrue,
          );

          final migrationRestart2BeforeUpdates = siteRequests.length;
          await _tapMainTab(tester, '更新');
          await _pumpUntil(
            tester,
            () => find.byType(BrowserScreen).evaluate().isNotEmpty,
            stage: 'migration_restart_2:browser_ready',
          );
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'migration_restart_2:browser_offline_prompt',
          );
          final migrationRestart2Updates = siteRequests.sublist(
            migrationRestart2BeforeUpdates,
          );
          expect(migrationRestart2Updates, isNotEmpty);
          expect(
            migrationRestart2Updates.every(
              (uri) =>
                  uri.host == 'www.cloudwn.shop' && uri.path == '/albums.html',
            ),
            isTrue,
          );
          expect(accountRequests, isEmpty);
          expect(rawHttpRequests, isEmpty);

          final persistedCustom =
              await runRealAsyncWithPump<Map<String, String>>(tester, () async {
                return <String, String>{
                  'host': await methods.loadProperty(k: 'host'),
                  'host_source': await methods.loadProperty(k: 'host_source'),
                };
              }, stage: 'migration_restart_2:verify_custom_properties');
          expect(
            persistedCustom,
            equals(<String, String>{
              'host': 'https://www.cloudwn.shop',
              'host_source': 'custom',
            }),
          );
        } catch (_) {
          testFailed = true;
          rethrow;
        } finally {
          if (testFailed) {
            try {
              await stopAppAndCloseStorage(
                tester,
                stage: 'migration:finally_after_failure',
              );
            } catch (cleanupError, cleanupStack) {
              debugPrint(
                '[offline_startup_test] cleanup failed after primary test '
                'error: $cleanupError\n$cleanupStack',
              );
            }
          } else {
            await stopAppAndCloseStorage(tester, stage: 'migration:finally');
          }
        }
      },
    );

    testWidgets(
      'offline mirror switch isolates per-origin account sessions and requests across restart',
      timeout: const Timeout(Duration(seconds: 60)),
      (tester) async {
        var testFailed = false;
        try {
          final root = await createTempRoot(tester, 'mirror_isolation_');
          const buzzOrigin = 'https://www.wnacg.buzz';
          const siteOrigin = 'https://www.wnacg.site';
          await sessionStore.writeCookie(buzzOrigin, 'MPIC_AUTH=buzz_session');

          // Cold start #1 on ACGBUZZ verifies only buzzOrigin's session offline.
          await runRealAsyncWithPump<void>(
            tester,
            () => initStorage(root: root.path),
            stage: 'isolation_start_1:initStorage',
          );
          await launchApp(
            tester,
            ensureStorage: () => initStorage(root: root.path),
          );
          await _pumpUntil(
            tester,
            () => find.byType(HomeScreen).evaluate().isNotEmpty,
            stage: 'isolation_start_1:home_ready',
          );
          expect(find.byType(BrowserScreen), findsNothing);
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'isolation_start_1:home_offline_prompt',
          );
          await awaitLoginCheckWithPump(
            tester,
            stage: 'isolation_start_1:awaitLogin',
          );

          expect(login_state.loginState, login_state.LoginState.fail);
          expect(accountRequests, isNotEmpty);
          expect(
            accountRequests.every((uri) => uri.host == 'www.wnacg.buzz'),
            isTrue,
          );
          expect(siteRequests, isNotEmpty);
          expect(
            siteRequests.every(
              (uri) => uri.host == 'www.wnacg.buzz' && uri.path == '/',
            ),
            isTrue,
          );

          // Tap 更新 tab and verify BrowserScreen (/albums.html) also targets buzzOrigin.
          final isolationStart1BeforeUpdates = siteRequests.length;
          await _tapMainTab(tester, '更新');
          await _pumpUntil(
            tester,
            () => find.byType(BrowserScreen).evaluate().isNotEmpty,
            stage: 'isolation_start_1:browser_ready',
          );
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'isolation_start_1:browser_offline_prompt',
          );
          final isolationStart1Updates = siteRequests.sublist(
            isolationStart1BeforeUpdates,
          );
          expect(isolationStart1Updates, isNotEmpty);
          expect(
            isolationStart1Updates.every(
              (uri) =>
                  uri.host == 'www.wnacg.buzz' && uri.path == '/albums.html',
            ),
            isTrue,
          );
          expect(
            await sessionStore.readCookie(buzzOrigin),
            'MPIC_AUTH=buzz_session',
          );
          expect(await sessionStore.readCookie(siteOrigin), isNull);

          // Switch mirror to ACGSITE via UI and confirm strict per-origin isolation.
          await _tapWhenReady(tester, find.byIcon(Icons.settings));
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.text('设置'),
            stage: 'isolation_start_1:settings_open',
          );
          await _tapWhenReady(tester, find.byKey(settingsCategoryAccountKey));
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.text('登录失败'),
            stage: 'isolation_start_1:account_open',
          );
          expect(find.text('登录失败'), findsOneWidget);
          Navigator.of(
            tester.element(find.byType(SettingsCategoryScreen)),
          ).pop();
          await tester.pumpAndSettle();

          accountRequests.clear();
          siteRequests.clear();

          await _tapWhenReady(tester, find.byKey(settingsCategoryNetworkKey));
          await _pumpUntilHitTestableAndSettled(
            tester,
            find.widgetWithText(ListTile, '分流'),
            stage: 'isolation_start_1:network_open',
          );

          final hostTile = find.widgetWithText(ListTile, '分流');
          await _tapWhenReady(tester, hostTile);
          await _pumpUntil(
            tester,
            () => find.text('ACGSITE').evaluate().isNotEmpty,
            stage: 'isolation_start_1:host_presets_open',
          );
          await _tapWhenReady(tester, find.text('ACGSITE'));
          await _pumpUntil(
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
            stage: 'isolation_start_1:host_acgsite_saved',
          );
          await awaitLoginCheckWithPump(
            tester,
            stage: 'isolation_start_1:awaitLogin_after_switch',
          );
          Navigator.of(
            tester.element(find.byType(SettingsCategoryScreen)),
          ).pop();
          await tester.pumpAndSettle();
          await _tapWhenReady(tester, find.byKey(settingsCategoryAccountKey));
          await _pumpUntil(
            tester,
            () => find.text('未登录').evaluate().isNotEmpty,
            stage: 'isolation_start_1:login_state_isolated',
          );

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
          Navigator.of(
            tester.element(find.byType(SettingsCategoryScreen)),
          ).pop();
          await tester.pumpAndSettle();
          Navigator.of(tester.element(find.byType(SettingsScreen))).pop();
          await tester.pump();
          await _pumpUntil(
            tester,
            () =>
                find.byType(SettingsScreen).evaluate().isEmpty &&
                find.byType(BrowserScreen).evaluate().isNotEmpty &&
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'isolation_start_1:browser_after_host_switch',
          );
          final postSwitchRetryStart = siteRequests.length;
          await _tapWhenReady(tester, find.text('连接不上啦, 请检查网络'));
          await _pumpUntil(
            tester,
            () =>
                siteRequests.length > postSwitchRetryStart &&
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'isolation_start_1:browser_retry_after_host_switch',
          );
          final postSwitchBrowserRequests = siteRequests.sublist(
            postSwitchRetryStart,
          );
          expect(postSwitchBrowserRequests, isNotEmpty);
          expect(
            postSwitchBrowserRequests.every(
              (uri) =>
                  uri.host == 'www.wnacg.site' && uri.path == '/albums.html',
            ),
            isTrue,
          );
          expect(accountRequests, isEmpty);

          // Cold restart #2 stays on ACGSITE with zero cross-origin session leak.
          await stopAppAndCloseStorage(
            tester,
            stage: 'isolation_restart_2:stop',
          );
          login_state.resetLoginStateForTest();
          accountRequests.clear();
          siteRequests.clear();

          await runRealAsyncWithPump<void>(
            tester,
            () => initStorage(root: root.path),
            stage: 'isolation_restart_2:initStorage',
          );
          await launchApp(
            tester,
            ensureStorage: () => initStorage(root: root.path),
          );
          await _pumpUntil(
            tester,
            () => find.byType(HomeScreen).evaluate().isNotEmpty,
            stage: 'isolation_restart_2:home_ready',
          );
          expect(find.byType(BrowserScreen), findsNothing);
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'isolation_restart_2:home_offline_prompt',
          );
          await awaitLoginCheckWithPump(
            tester,
            stage: 'isolation_restart_2:awaitLogin',
          );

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

          final isolationRestart2BeforeUpdates = siteRequests.length;
          await _tapMainTab(tester, '更新');
          await _pumpUntil(
            tester,
            () => find.byType(BrowserScreen).evaluate().isNotEmpty,
            stage: 'isolation_restart_2:browser_ready',
          );
          await _pumpUntil(
            tester,
            () =>
                find.text('连接不上啦, 请检查网络').evaluate().isNotEmpty &&
                find.text('(点击重试)').evaluate().isNotEmpty,
            stage: 'isolation_restart_2:browser_offline_prompt',
          );
          final isolationRestart2Updates = siteRequests.sublist(
            isolationRestart2BeforeUpdates,
          );
          expect(isolationRestart2Updates, isNotEmpty);
          expect(
            isolationRestart2Updates.every(
              (uri) =>
                  uri.host == 'www.wnacg.site' && uri.path == '/albums.html',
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

          final persisted = await runRealAsyncWithPump<Map<String, String>>(
            tester,
            () async {
              return <String, String>{
                'host': await methods.loadProperty(k: 'host'),
                'host_source': await methods.loadProperty(k: 'host_source'),
              };
            },
            stage: 'isolation_restart_2:verify_persisted_host',
          );
          expect(
            persisted,
            equals(<String, String>{
              'host': siteOrigin,
              'host_source': 'preset',
            }),
          );
        } catch (_) {
          testFailed = true;
          rethrow;
        } finally {
          if (testFailed) {
            try {
              await stopAppAndCloseStorage(
                tester,
                stage: 'isolation:finally_after_failure',
              );
            } catch (cleanupError, cleanupStack) {
              debugPrint(
                '[offline_startup_test] cleanup failed after primary test '
                'error: $cleanupError\n$cleanupStack',
              );
            }
          } else {
            await stopAppAndCloseStorage(tester, stage: 'isolation:finally');
          }
        }
      },
    );
  });
}

SocketException _offlineDnsException(Uri uri) {
  final host = uri.host.isEmpty ? 'www.wnacg.buzz' : uri.host;
  return SocketException(
    "Failed host lookup: '$host'",
    osError: const OSError('No such host is known.', 11001),
  );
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

Future<void> _pumpUntilHitTestableAndSettled(
  WidgetTester tester,
  Finder target, {
  String stage = 'pumpUntilHitTestableAndSettled',
  int maxAttempts = 200,
  int requiredStableFrames = 3,
  Duration timeout = const Duration(seconds: 15),
}) async {
  Rect? previousRect;
  var stableFrames = 0;
  final stopwatch = Stopwatch()..start();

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

    if (stopwatch.elapsed >= timeout) {
      break;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 50));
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
    'target did not become visible, hit-testable, and settled at stage '
    '"$stage" after ${stopwatch.elapsedMilliseconds}ms: $target '
    '(rect: $rectInfo, viewport: $viewportInfo, hitTestable: $hitInfo). '
    'texts: $texts',
  );
}

Future<void> _tapWhenReady(WidgetTester tester, Finder target) async {
  await _pumpUntilHitTestableAndSettled(tester, target);
  await tester.tap(target);
  await tester.pump();
}

Finder _activeMainNav() {
  final bottomNav = find.byKey(mainBottomNavKey);
  if (bottomNav.evaluate().isNotEmpty) {
    return bottomNav;
  }
  return find.byKey(mainNavRailKey);
}

void _expectFourTabNav() {
  expect(find.byType(AppScreen), findsOneWidget);
  final nav = _activeMainNav();
  expect(nav, findsOneWidget);
  for (final label in const <String>['首页', '更新', '排行', '我的书架']) {
    expect(
      find.descendant(of: nav, matching: find.text(label)),
      findsOneWidget,
    );
  }
}

Future<void> _tapMainTab(WidgetTester tester, String label) async {
  await _tapWhenReady(
    tester,
    find.descendant(of: _activeMainNav(), matching: find.text(label)),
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

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  String stage = 'pumpUntil',
  int maxAttempts = 200,
  Duration timeout = const Duration(seconds: 15),
}) async {
  final stopwatch = Stopwatch()..start();
  for (var i = 0; i < maxAttempts; i++) {
    await tester.pump();
    if (ready()) {
      return;
    }
    if (stopwatch.elapsed >= timeout) {
      break;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (ready()) {
      return;
    }
    if (stopwatch.elapsed >= timeout) {
      break;
    }
  }
  final texts = tester
      .widgetList<Text>(find.byType(Text))
      .map((text) => text.data)
      .whereType<String>()
      .take(30)
      .join(' | ');
  fail(
    'expected UI state did not appear at stage "$stage" after '
    '${stopwatch.elapsedMilliseconds}ms. texts: $texts',
  );
}

Future<void> _deleteDirBestEffort(Directory dir) async {
  if (!await dir.exists()) return;
  try {
    await dir.delete(recursive: true);
  } catch (firstError) {
    // Allow Windows a brief moment to release recently closed SQLite handles.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    if (!await dir.exists()) return;
    try {
      await dir.delete(recursive: true);
    } catch (secondError) {
      debugPrint(
        '[offline_startup_test] failed to delete temp dir ${dir.path}: '
        '$firstError / $secondError',
      );
    }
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
    _entries[account.normalizeHttpsOrigin(origin)] = account
        .sanitizeCookieHeader(cookieHeader);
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
