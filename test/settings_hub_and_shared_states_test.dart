import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/download_read_auto_clean.dart';
import 'package:wnacg/configs/download_thread_count.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart';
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
import 'package:wnacg/configs/two_page_single_cover.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/lab/lab_screen.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/content_loading.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';

double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final lighter = la > lb ? la : lb;
  final darker = la > lb ? lb : la;
  return (lighter + 0.05) / (darker + 0.05);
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
    site.setSiteHttpClient(null);
    await closeStorage();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  testWidgets(
    'SettingsScreen renders 6-category hub with no flat switches and routes into subpages',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(theme: lightTheme, home: const SettingsScreen()),
      );
      await tester.pumpAndSettle();

      // Root hub shows 6 categories with chevrons and no flat switches.
      expect(find.byKey(settingsCategoryAccountKey), findsOneWidget);
      expect(find.byKey(settingsCategoryAppearanceKey), findsOneWidget);
      expect(find.byKey(settingsCategoryReadingKey), findsOneWidget);
      expect(find.byKey(settingsCategoryStorageKey), findsOneWidget);
      expect(find.byKey(settingsLabEntryKey), findsOneWidget);
      expect(find.byKey(settingsCategoryAboutKey), findsOneWidget);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(find.byIcon(Icons.chevron_right), findsNWidgets(6));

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
    'HomeScreen renders ContentLoading while loading and preserves 首页加载失败 on error',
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
      // Initial loading state uses shared ContentLoading.
      expect(find.byType(ContentLoading), findsOneWidget);

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ContentError), findsOneWidget);
      expect(find.text('首页加载失败'), findsOneWidget);
    },
  );
}
