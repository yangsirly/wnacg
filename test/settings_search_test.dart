import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/lab/lab_screen.dart';
import 'package:wnacg/screens/settings_screen.dart';
import 'package:wnacg/screens/settings_search.dart';

class _OfflineHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Settings search test is offline');
}

void main() {
  Directory? root;
  HttpOverrides? originalOverrides;

  setUpAll(() async {
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _OfflineHttpOverrides();
    root = await Directory.systemTemp.createTemp('wnacg_settings_search_test_');
    await initStorage(root: root!.path);
    await initHost();
    await initContentConvert();
    await initNoReaderAnime();
    await initFullScreenPageNumber();
    await initShowViewedMark();
    await initViewLogClean();
    await initAutoCleanConfig();
    if (Platform.isAndroid || Platform.isIOS) {
      await initAppOrientation();
    }
    if (Platform.isAndroid) {
      await initVolumeController();
    }
    await initTheme();
  });

  tearDownAll(() async {
    resetContentConvertForTest();
    await closeStorage();
    HttpOverrides.global = originalOverrides;
    final dir = root;
    if (dir != null && await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  tearDown(() {
    resetContentConvertForTest();
  });

  group('Settings search index & filtering', () {
    test(
      'covers all five Settings categories and Lab including new settings',
      () {
        final categories = allSettingsSearchEntries
            .where((e) => e.category != null)
            .map((e) => e.category!)
            .toSet();
        expect(categories, containsAll(SettingsCategory.values));

        final labEntries = allSettingsSearchEntries
            .where((e) => e.isLab)
            .toList();
        expect(
          labEntries.map((e) => e.id),
          containsAll(<String>[
            'lab_discover',
            'lab_creator_watch',
            'lab_reading_stats',
          ]),
        );

        final ids = allSettingsSearchEntries.map((e) => e.id).toSet();
        expect(ids.length, allSettingsSearchEntries.length);
        expect(ids, contains('appearance_pure_black_dark_mode'));
        expect(ids, contains('about_diagnostic_log'));
        expect(ids, contains('storage_image_cache_limit'));
        expect(ids, contains('lab_reading_stats'));

        final capMatches = filterSettingsSearchEntries(
          'cap',
          platform: TargetPlatform.android,
          isAndroidIo: true,
          supportsCutout: true,
        );
        expect(
          capMatches.map((e) => e.id),
          contains('storage_image_cache_limit'),
        );

        final statsMatches = filterSettingsSearchEntries(
          'stats',
          platform: TargetPlatform.android,
          isAndroidIo: true,
          supportsCutout: true,
        );
        expect(statsMatches.map((e) => e.id), contains('lab_reading_stats'));

        final neverMatches = filterSettingsSearchEntries(
          'never',
          platform: TargetPlatform.android,
          isAndroidIo: true,
          supportsCutout: true,
        ).map((e) => e.id);
        expect(
          neverMatches,
          containsAll(<String>['storage_view_log_clean', 'storage_auto_clean']),
        );

        final sdMatches = filterSettingsSearchEntries(
          'SD卡',
          platform: TargetPlatform.android,
          isAndroidIo: true,
          supportsCutout: true,
        ).map((e) => e.id);
        expect(sdMatches, contains('storage_download_location'));
      },
    );

    test('filters platform-gated items accurately for desktop vs Android', () {
      final desktopIds = filterSettingsSearchEntries(
        '',
        platform: TargetPlatform.linux,
        isAndroidIo: false,
        supportsCutout: false,
      ).map((e) => e.id).toSet();

      expect(desktopIds, isNot(contains('appearance_app_orientation')));
      expect(desktopIds, isNot(contains('reading_volume_controller')));
      expect(desktopIds, isNot(contains('reading_orientation')));
      expect(desktopIds, isNot(contains('reading_keep_screen_on')));
      expect(desktopIds, isNot(contains('reading_fullscreen')));
      expect(desktopIds, isNot(contains('reading_display_cutout')));
      expect(desktopIds, isNot(contains('storage_download_foreground_notice')));
      expect(desktopIds, isNot(contains('storage_download_location')));

      final androidIds = filterSettingsSearchEntries(
        '',
        platform: TargetPlatform.android,
        isAndroidIo: true,
        supportsCutout: true,
      ).map((e) => e.id).toSet();

      expect(androidIds, contains('appearance_app_orientation'));
      expect(androidIds, contains('reading_volume_controller'));
      expect(androidIds, contains('reading_orientation'));
      expect(androidIds, contains('reading_keep_screen_on'));
      expect(androidIds, contains('reading_fullscreen'));
      expect(androidIds, contains('reading_display_cutout'));
      expect(androidIds, contains('storage_download_foreground_notice'));
      expect(androidIds, contains('storage_download_location'));
    });

    test(
      'matches Simplified and Traditional Chinese queries via ccConvert',
      () async {
        resetContentConvertForTest(
          assetLoader: (String assetPath) async {
            if (assetPath.contains('STCharacters')) {
              return '阅\t閱\n读\t讀\n纯\t純\n黑\t黑\n志\t誌';
            }
            if (assetPath.contains('TSCharacters')) {
              return '閱\t阅\n讀\t读\n純\t纯\n黑\t黑\n誌\t志';
            }
            return '';
          },
        );

        final loaded = await setContentConvertMode(
          ContentConvertMode.s2t,
          persist: false,
        );
        expect(loaded, isTrue);

        final matchesTraditional = filterSettingsSearchEntries(
          '閱讀',
          platform: TargetPlatform.android,
          isAndroidIo: true,
          supportsCutout: true,
        );
        expect(
          matchesTraditional.map((e) => e.id),
          containsAll(<String>['reading_direction', 'reading_type']),
        );

        final matchesPureBlack = filterSettingsSearchEntries(
          '純黑',
          platform: TargetPlatform.android,
          isAndroidIo: true,
          supportsCutout: true,
        );
        expect(
          matchesPureBlack.map((e) => e.id),
          contains('appearance_pure_black_dark_mode'),
        );
      },
    );
  });

  group('Settings search UI & deep-links', () {
    testWidgets(
      'AppBar search filters entries, shows empty state, and deep-links into SettingsCategoryScreen and LabScreen',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(theme: lightTheme, home: const SettingsScreen()),
        );
        await tester.pumpAndSettle();

        // Open search from SettingsScreen AppBar.
        expect(find.byKey(settingsSearchActionKey), findsOneWidget);
        await tester.tap(find.byKey(settingsSearchActionKey));
        await tester.pumpAndSettle();

        // Query with no results shows empty state.
        await tester.enterText(find.byType(TextField), '不存在的设置项XYZ');
        await tester.pumpAndSettle();
        expect(find.byKey(settingsSearchEmptyStateKey), findsOneWidget);
        expect(find.text('未找到匹配的设置项'), findsOneWidget);

        // Search for pure black dark mode and tap it to deep-link into Appearance.
        await tester.enterText(find.byType(TextField), '纯黑');
        await tester.pumpAndSettle();
        final pureBlackResult = find.byKey(
          const ValueKey<String>(
            'settings_search_result_appearance_pure_black_dark_mode',
          ),
        );
        expect(pureBlackResult, findsOneWidget);
        await tester.tap(pureBlackResult);
        await tester.pumpAndSettle();

        expect(find.byType(SettingsCategoryScreen), findsOneWidget);
        expect(find.byKey(settingsPureBlackDarkModeKey), findsOneWidget);
        // Allow highlight timer to complete cleanly.
        await tester.pump(const Duration(milliseconds: 1500));
        await tester.pumpAndSettle();

        // Go back and search for a LabScreen entry.
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(settingsSearchActionKey));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), '画师关注');
        await tester.pumpAndSettle();
        final labResult = find.byKey(
          const ValueKey<String>('settings_search_result_lab_creator_watch'),
        );
        expect(labResult, findsOneWidget);
        await tester.tap(labResult);
        await tester.pumpAndSettle();

        expect(find.byType(LabScreen), findsOneWidget);
        expect(find.byKey(labCreatorWatchEntryKey), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 1500));
        await tester.pumpAndSettle();

        // Go back and search for storage_image_cache_limit.
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(settingsSearchActionKey));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), '图片缓存上限');
        await tester.pumpAndSettle();
        final cacheLimitResult = find.byKey(
          const ValueKey<String>(
            'settings_search_result_storage_image_cache_limit',
          ),
        );
        expect(cacheLimitResult, findsOneWidget);
        await tester.tap(cacheLimitResult);
        await tester.pumpAndSettle();

        expect(find.byType(SettingsCategoryScreen), findsOneWidget);
        expect(find.text('图片缓存上限'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 1500));
        await tester.pumpAndSettle();

        // Go back and search for lab_reading_stats.
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(settingsSearchActionKey));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), '阅读统计');
        await tester.pumpAndSettle();
        final statsResult = find.byKey(
          const ValueKey<String>('settings_search_result_lab_reading_stats'),
        );
        expect(statsResult, findsOneWidget);
        await tester.tap(statsResult);
        await tester.pumpAndSettle();

        expect(find.byType(LabScreen), findsOneWidget);
        expect(find.text('阅读统计'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 1500));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'deep-link highlight respects reduced motion and falls back gracefully when item is not rendered',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: const MediaQuery(
              data: MediaQueryData(disableAnimations: true),
              child: SettingsCategoryScreen(
                category: SettingsCategory.about,
                highlightSettingId: 'non_existent_setting_id',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SettingsCategoryScreen), findsOneWidget);
        expect(find.byKey(settingsDiagnosticLogKey), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 1500));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  });
}
