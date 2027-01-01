import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/doh.dart';
import 'package:wnacg/configs/download_read_auto_clean.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/numeric_search_source.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_keep_screen_on.dart';
import 'package:wnacg/configs/reader_tap_zone.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_wide_page.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/screens/components/skeleton_loader.dart';
import 'package:wnacg/configs/two_page_single_cover.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/lab/lab_screen.dart';
import 'package:wnacg/screens/cloud_sync_screen.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/content_loading.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/local_backup_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = la > lb ? la : lb;
  final darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
}

class _MemorySessionStore implements account.SessionStore {
  final Map<String, String> cookies = <String, String>{};
  final List<String> deletedOrigins = <String>[];

  @override
  Future<String?> readCookie(String origin) async => cookies[origin];

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    cookies[origin] = cookieHeader;
  }

  @override
  Future<void> deleteCookie(String origin) async {
    deletedOrigins.add(origin);
    cookies.remove(origin);
  }
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('wnacg_settings_hub_');
    await initStorage(root: root.path);
    await initHost();
    await initVersion();
    await initTheme();
    await initAppOrientation();
    await initPagerControllerMode();
    await initPagerViewMode();
    await initPagerColumnCount();
    await initShowViewedMark();
    await initContentConvert();
    await initNumericSearchSource();
    await initReaderDirection();
    await initReaderType();
    await initTwoPageSingleCover();
    await initReaderWidePageConfig();
    await initReaderTapZoneConfig();
    await initReaderKeepScreenOn();
    await initFullScreenPageNumber();
    await initDownloadThreadCount();
    await initAutoDeleteReadDownloads();
    await initAutoCleanConfig();
    await initViewLogClean();
  });

  tearDown(() async {
    resetOriginWebViewResetForTest();
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
    site.clearSiteClearanceCookies();
    site.setSiteHttpClient(null);
    await closeStorage();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  testWidgets(
    'SettingsScreen renders 7-category hub with dedicated Network & Search and routes into subpages',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(theme: lightTheme, home: const SettingsScreen()),
      );
      await tester.pumpAndSettle();

      // Root hub shows 7 categories with chevrons and no flat switches.
      expect(find.byKey(settingsCategoryAccountKey), findsOneWidget);
      expect(find.byKey(settingsCategoryNetworkKey), findsOneWidget);
      expect(find.byKey(settingsCategoryAppearanceKey), findsOneWidget);
      expect(find.byKey(settingsCategoryReadingKey), findsOneWidget);
      expect(find.byKey(settingsCategoryStorageKey), findsOneWidget);
      expect(find.byKey(settingsLabEntryKey), findsOneWidget);
      expect(find.byKey(settingsCategoryAboutKey), findsOneWidget);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(find.byIcon(Icons.chevron_right), findsNWidgets(7));

      // Hub subtitles accurately reflect their child controls.
      expect(
        find.descendant(
          of: find.byKey(settingsCategoryAccountKey),
          matching: find.text('登录状态、云同步与本地备份'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(settingsCategoryNetworkKey),
          matching: find.text('分流地址、加密 DNS、搜索来源、网络策略与验证重置'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(settingsCategoryStorageKey),
          matching: find.text('离线下载、缓存与自动清理'),
        ),
        findsOneWidget,
      );

      // 账号与同步 renders only login state, cloud sync, and local backup.
      await tester.tap(find.byKey(settingsCategoryAccountKey));
      await tester.pumpAndSettle();
      expect(find.byType(login_state.LoginStateSetting), findsOneWidget);
      expect(find.byKey(cloudSyncEntryKey), findsOneWidget);
      expect(find.byKey(localBackupEntryKey), findsOneWidget);
      expect(find.byKey(settingsDohTileKey), findsNothing);
      expect(find.byKey(settingsNumericSearchSourceKey), findsNothing);
      expect(find.byKey(settingsResetWebViewKey), findsNothing);

      Navigator.of(tester.element(find.byType(SettingsCategoryScreen))).pop();
      await tester.pumpAndSettle();

      // 网络与搜索 renders host, DoH, numeric search source, mobile policies, and WebView reset under section headers.
      await tester.tap(find.byKey(settingsCategoryNetworkKey));
      await tester.pumpAndSettle();
      expect(find.text('连接与分流'), findsOneWidget);
      expect(find.widgetWithText(ListTile, '分流'), findsOneWidget);
      expect(find.byKey(settingsDohTileKey), findsOneWidget);
      expect(find.text('搜索路由'), findsOneWidget);
      expect(find.byKey(settingsNumericSearchSourceKey), findsOneWidget);
      expect(find.text('流量与网络策略'), findsOneWidget);
      final networkScrollable = find
          .descendant(
            of: find.byType(SettingsCategoryScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byKey(settingsResetWebViewKey),
        200,
        scrollable: networkScrollable,
      );
      expect(
        find.byKey(const Key('download_only_wifi_setting')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('allow_mobile_preload_setting')),
        findsOneWidget,
      );
      expect(find.text('连接排查'), findsOneWidget);
      expect(find.byKey(settingsResetWebViewKey), findsOneWidget);

      Navigator.of(tester.element(find.byType(SettingsCategoryScreen))).pop();
      await tester.pumpAndSettle();

      // 下载与存储 omits mobile network switches while keeping storage and cache settings.
      await tester.tap(find.byKey(settingsCategoryStorageKey));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('download_only_wifi_setting')), findsNothing);
      expect(
        find.byKey(const Key('allow_mobile_preload_setting')),
        findsNothing,
      );

      Navigator.of(tester.element(find.byType(SettingsCategoryScreen))).pop();
      await tester.pumpAndSettle();

      // 外观与显示 exposes theme mode, light/dark themes, accent swatch, and 屏幕方向 (not APP方向).
      await tester.tap(find.byKey(settingsCategoryAppearanceKey));
      await tester.pumpAndSettle();
      expect(find.byKey(settingsThemeModeKey), findsOneWidget);
      expect(find.byKey(settingsLightThemeKey), findsOneWidget);
      expect(find.byKey(settingsDarkThemeKey), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('settings_accent_color_swatch')),
        findsOneWidget,
      );
      final appearanceScrollable = find
          .descendant(
            of: find.byType(SettingsCategoryScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('屏幕方向'),
        160,
        scrollable: appearanceScrollable,
      );
      expect(find.text('屏幕方向'), findsOneWidget);
      expect(find.text('APP方向'), findsNothing);

      Navigator.of(tester.element(find.byType(SettingsCategoryScreen))).pop();
      await tester.pumpAndSettle();

      // 阅读 exposes core reader preferences synchronized with reader state.
      await tester.tap(find.byKey(settingsCategoryReadingKey));
      await tester.pumpAndSettle();
      expect(find.byKey(settingsReaderDirectionKey), findsOneWidget);
      expect(find.byKey(settingsReaderTypeKey), findsOneWidget);
      expect(find.byKey(settingsTwoPageSingleCoverKey), findsOneWidget);
      expect(find.byKey(settingsReaderSplitWidePagesKey), findsOneWidget);

      await tester.tap(find.byKey(settingsTwoPageSingleCoverKey));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(twoPageSingleCover, isTrue);

      await tester.tap(find.byKey(settingsReaderSplitWidePagesKey));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(readerSplitWidePages.value, isTrue);

      // All switches on 阅读 subpage are dense SwitchListTiles.
      for (final element in find.byType(SwitchListTile).evaluate()) {
        final widget = element.widget as SwitchListTile;
        expect(widget.dense, isTrue);
      }

      Navigator.of(tester.element(find.byType(SettingsCategoryScreen))).pop();
      await tester.pumpAndSettle();

      // 实验室 navigates directly to LabScreen.
      await tester.tap(find.byKey(settingsLabEntryKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(LabScreen), findsOneWidget);

      Navigator.of(tester.element(find.byType(LabScreen))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // 关于与许可 exposes version and licenses.
      await tester.tap(find.byKey(settingsCategoryAboutKey));
      await tester.pumpAndSettle();
      expect(find.text('软件版本'), findsOneWidget);
      expect(find.byKey(settingsThirdPartyLicensesKey), findsOneWidget);
    },
  );

  testWidgets(
    'ContentLoading and ContentError use theme tokens with >=4.5:1 contrast in dark and AMOLED themes',
    (tester) async {
      for (final darkCode in const <String>['dark', '']) {
        await tester.runAsync(() async {
          await writeProperty('theme.dark', darkCode);
          await saveAccentColor(null);
          await initTheme();
        });
        final theme = darkTheme!;

        // Verify ContentLoading uses translucent onSurface track and high-contrast label.
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: const Scaffold(body: ContentLoading()),
          ),
        );
        await tester.pump();
        final indicator = tester.widget<CircularProgressIndicator>(
          find.byType(CircularProgressIndicator),
        );
        expect(indicator.backgroundColor, isNot(Colors.grey[100]));
        expect(
          indicator.backgroundColor,
          theme.colorScheme.onSurface.withValues(alpha: 0.14),
        );
        final loadingText = tester.widget<Text>(find.text('加载中'));
        expect(loadingText.style?.color, theme.colorScheme.onSurfaceVariant);
        expect(
          _contrastRatio(
            loadingText.style!.color!,
            theme.scaffoldBackgroundColor,
          ),
          greaterThanOrEqualTo(4.5),
        );

        // Verify ContentError default copy and tokenized icon contrast.
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: ContentError(
                error: StateError('boom'),
                stackTrace: StackTrace.current,
                onRefresh: () async {},
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('内容加载失败，请稍后重试'), findsOneWidget);
        expect(find.text('啊哦, 被玩坏了'), findsNothing);
        final icon = tester.widget<Icon>(find.byIcon(Icons.highlight_off));
        expect(icon.color, theme.colorScheme.onSurfaceVariant);
        expect(
          _contrastRatio(icon.color!, theme.scaffoldBackgroundColor),
          greaterThanOrEqualTo(4.5),
        );
      }
    },
  );

  testWidgets(
    'HomeScreen renders HomeScreenSkeleton while loading, shows classified 500 copy, and preserves 首页加载失败 on unclassified errors',
    (tester) async {
      site.setSiteHttpClient(
        MockClient((request) async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          return http.Response('error', 500);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(theme: darkTheme, home: const HomeScreen()),
      );
      // Initial loading state uses layout-matched HomeScreenSkeleton.
      expect(find.byType(HomeScreenSkeleton), findsOneWidget);

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ContentError), findsOneWidget);
      expect(find.text('当前分流服务器异常，请稍后重试或切换分流'), findsOneWidget);
      expect(find.byKey(homeSwitchMirrorButtonKey), findsOneWidget);

      // Unclassified errors (e.g. HTTP 404) still preserve 首页加载失败 fallback.
      site.setSiteHttpClient(
        MockClient((request) async {
          return http.Response('not found', 404);
        }),
      );
      await tester.tap(find.byKey(homeRetryAreaKey));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ContentError), findsOneWidget);
      expect(find.text('首页加载失败'), findsOneWidget);
    },
  );

  group('Network & Search per-origin WebView and cookie reset', () {
    testWidgets(
      'cancel keeps state intact; confirm clears only active origin and preserves other origins and saved login session',
      (tester) async {
        const originA = 'https://www.wnacg.buzz';
        const originB = 'https://www.wnacg.site';
        host = originA;

        final sessionStore = _MemorySessionStore()
          ..cookies[originA] = 'wnacg_auth=session_a_secret'
          ..cookies[originB] = 'wnacg_auth=session_b_secret';
        account.configureAccountServiceForTest(
          account.AccountService(store: sessionStore),
        );
        login_state.resetLoginStateForTest(
          loginUserLoader: () async => throw const account.AccountException(
            account.AccountErrorKind.noLogin,
            'NO_LOGIN',
          ),
        );

        site.setSiteClearanceCookies(
          origin: originA,
          cookie: 'cf_clearance=token_a',
        );
        site.setSiteClearanceCookies(
          origin: originB,
          cookie: 'cf_clearance=token_b',
        );

        final webViewCookiesByOrigin = <String, String>{
          originA: 'cf_clearance=webview_a',
          originB: 'cf_clearance=webview_b',
        };
        final webViewStorageByOrigin = <String, String>{
          originA: 'cache_a',
          originB: 'cache_b',
        };
        final deletedCookieOrigins = <String>[];
        final deletedStorageOrigins = <String>[];

        configureOriginWebViewResetForTest(
          operatingSystemOverride: 'android',
          deleteCookies: (Uri origin) async {
            deletedCookieOrigins.add(origin.toString());
            webViewCookiesByOrigin.remove(origin.toString());
          },
          deleteStorage: (Uri origin) async {
            deletedStorageOrigins.add(origin.toString());
            webViewStorageByOrigin.remove(origin.toString());
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: const SettingsCategoryScreen(
              category: SettingsCategory.network,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.byKey(settingsResetWebViewKey),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(settingsResetWebViewKey), findsOneWidget);
        expect(find.text('重置当前分流 WebView 与 Cookie'), findsOneWidget);

        // 1. Open dialog and cancel -> nothing cleared.
        await tester.tap(find.byKey(settingsResetWebViewKey));
        await tester.pumpAndSettle();
        expect(find.byKey(settingsResetWebViewDialogKey), findsOneWidget);
        expect(find.textContaining(originA), findsOneWidget);

        await tester.tap(find.byKey(settingsResetWebViewCancelKey));
        await tester.pumpAndSettle();
        expect(find.byKey(settingsResetWebViewDialogKey), findsNothing);
        expect(deletedCookieOrigins, isEmpty);
        expect(deletedStorageOrigins, isEmpty);
        expect(site.getSiteClearanceCookies(originA), 'cf_clearance=token_a');
        expect(site.getSiteClearanceCookies(originB), 'cf_clearance=token_b');

        // 2. Open dialog and confirm -> only origin A cleared; origin B and saved login sessions untouched.
        await tester.tap(find.byKey(settingsResetWebViewKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(settingsResetWebViewConfirmKey));
        await tester.pumpAndSettle();

        expect(deletedCookieOrigins, equals(<String>[originA]));
        expect(deletedStorageOrigins, equals(<String>[originA]));
        expect(webViewCookiesByOrigin.containsKey(originA), isFalse);
        expect(webViewCookiesByOrigin[originB], 'cf_clearance=webview_b');
        expect(webViewStorageByOrigin.containsKey(originA), isFalse);
        expect(webViewStorageByOrigin[originB], 'cache_b');
        expect(site.getSiteClearanceCookies(originA), isNull);
        expect(site.getSiteClearanceCookies(originB), 'cf_clearance=token_b');

        // Saved login sessions in SessionStore are completely preserved.
        expect(sessionStore.deletedOrigins, isEmpty);
        expect(
          await sessionStore.readCookie(originA),
          'wnacg_auth=session_a_secret',
        );
        expect(
          await sessionStore.readCookie(originB),
          'wnacg_auth=session_b_secret',
        );
        expect(
          find.text('已重置当前分流（$originA）的 WebView 与 Cookie'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'invalid non-HTTPS host shows safe SnackBar without calling CookieManager',
      (tester) async {
        host = 'http://insecure.example';
        site.setSiteClearanceCookies(
          origin: 'https://www.wnacg.buzz',
          cookie: 'cf_clearance=keep_me',
        );
        var cookieDeleteCalls = 0;
        var storageDeleteCalls = 0;
        configureOriginWebViewResetForTest(
          operatingSystemOverride: 'android',
          deleteCookies: (_) async {
            cookieDeleteCalls++;
          },
          deleteStorage: (_) async {
            storageDeleteCalls++;
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: const SettingsCategoryScreen(
              category: SettingsCategory.network,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.byKey(settingsResetWebViewKey),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(settingsResetWebViewKey));
        await tester.pumpAndSettle();

        expect(find.byKey(settingsResetWebViewDialogKey), findsNothing);
        expect(find.text('当前分流地址无效，无法重置 WebView 与 Cookie'), findsOneWidget);
        expect(cookieDeleteCalls, 0);
        expect(storageDeleteCalls, 0);
        expect(
          site.getSiteClearanceCookies('https://www.wnacg.buzz'),
          'cf_clearance=keep_me',
        );
      },
    );

    testWidgets(
      'unsupported WebView OS and throwing CookieManager still clear site clearance gracefully',
      (tester) async {
        const originA = 'https://www.wnacg.buzz';
        const originB = 'https://www.wnacg.site';
        host = originA;

        // Case 1: Unsupported OS (Linux) skips WebView plugin calls and clears site clearance.
        site.setSiteClearanceCookies(
          origin: originA,
          cookie: 'cf_clearance=linux_a',
        );
        site.setSiteClearanceCookies(
          origin: originB,
          cookie: 'cf_clearance=linux_b',
        );
        var pluginCalls = 0;
        configureOriginWebViewResetForTest(
          operatingSystemOverride: 'linux',
          deleteCookies: (_) async {
            pluginCalls++;
          },
          deleteStorage: (_) async {
            pluginCalls++;
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: const SettingsCategoryScreen(
              category: SettingsCategory.network,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.scrollUntilVisible(
          find.byKey(settingsResetWebViewKey),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(settingsResetWebViewKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(settingsResetWebViewConfirmKey));
        await tester.pumpAndSettle();

        expect(pluginCalls, 0);
        expect(site.getSiteClearanceCookies(originA), isNull);
        expect(site.getSiteClearanceCookies(originB), 'cf_clearance=linux_b');
        expect(
          find.text('已重置当前分流（$originA）的 WebView 与 Cookie'),
          findsOneWidget,
        );

        // Case 2: CookieManager / WebStorageManager throws on Android -> still clears clearance without crashing or leaking secrets.
        site.setSiteClearanceCookies(
          origin: originA,
          cookie: 'cf_clearance=secret_should_not_leak',
        );
        configureOriginWebViewResetForTest(
          operatingSystemOverride: 'android',
          deleteCookies: (_) async {
            throw StateError('plugin failure secret_should_not_leak');
          },
          deleteStorage: (_) async {
            throw StateError('storage failure secret_should_not_leak');
          },
        );

        ScaffoldMessenger.of(
          tester.element(find.byType(Scaffold)),
        ).clearSnackBars();
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(settingsResetWebViewKey));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(settingsResetWebViewConfirmKey));
        await tester.pumpAndSettle();

        expect(site.getSiteClearanceCookies(originA), isNull);
        expect(site.getSiteClearanceCookies(originB), 'cf_clearance=linux_b');
        expect(find.textContaining('secret_should_not_leak'), findsNothing);
      },
    );
  });
}
