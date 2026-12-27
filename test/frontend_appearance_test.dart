import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/screens/settings_screen.dart';

class _NoNetwork extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      throw const SocketException('Appearance fixture is offline');
}

void main() {
  Directory? root;
  HttpOverrides? originalOverrides;

  setUp(() async {
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _NoNetwork();
    final dir = await Directory.systemTemp.createTemp('frontend_appearance_');
    root = dir;
    await initStorage(root: dir.path);
    // Settings normally mounts after these Stable preferences are loaded.
    // Use that local setup, but do not bootstrap accounts or a desktop window.
    await initHost();
    await initContentConvert();
    await initNoReaderAnime();
    await initFullScreenPageNumber();
    await initShowViewedMark();
    await initViewLogClean();
    await initAutoCleanConfig();
    if (Platform.isAndroid || Platform.isIOS) await initAppOrientation();
    if (Platform.isAndroid) await initVolumeController();
    await initTheme();
  });

  tearDown(() async {
    await closeStorage();
    HttpOverrides.global = originalOverrides;
    final dir = root;
    if (dir != null && await dir.exists()) await dir.delete(recursive: true);
  });

  test(
    'fresh palettes are neutral; explicitly stored presets still reopen',
    () async {
      Color appBarBackground(ThemeData theme) =>
          theme.appBarTheme.backgroundColor ?? theme.colorScheme.surface;
      void expectNeutral(Color color) {
        expect(color.r, closeTo(color.g, 0.001));
        expect(color.g, closeTo(color.b, 0.001));
      }

      final freshLight = lightTheme!;
      final freshDark = darkTheme!;
      for (final theme in [freshLight, freshDark]) {
        expectNeutral(theme.scaffoldBackgroundColor);
        final bar = appBarBackground(theme);
        final barText =
            theme.appBarTheme.foregroundColor ?? theme.colorScheme.onSurface;
        expectNeutral(bar);
        expectNeutral(barText);
        expect(
          (bar.computeLuminance() - barText.computeLuminance()).abs(),
          greaterThan(0.65),
        );
        expectNeutral(theme.colorScheme.primary);
        expect(
          (theme.scaffoldBackgroundColor.computeLuminance() -
                  theme.colorScheme.primary.computeLuminance())
              .abs(),
          greaterThan(0.65),
          reason: 'Neutral foreground must contrast with its own background',
        );
      }
      expect(freshLight.brightness, Brightness.light);
      expect(freshDark.brightness, Brightness.dark);
      expect(
        freshLight.scaffoldBackgroundColor.computeLuminance(),
        greaterThan(0.85),
      );
      expect(
        freshDark.scaffoldBackgroundColor.computeLuminance(),
        lessThan(0.12),
      );
      expect(await readProperty('theme.light'), '');
      expect(await readProperty('theme.dark'), '');

      await writeProperty('theme.light', 'origin');
      await writeProperty('theme.dark', 'dark');
      await closeStorage();
      await initStorage(root: root!.path);
      await initTheme();
      expect(await readProperty('theme.light'), 'origin');
      expect(await readProperty('theme.dark'), 'dark');
      expect(lightTheme!.colorScheme.primary, Colors.blue.shade700);
      expect(appBarBackground(darkTheme!), const Color(0xFF1E1E1E));
      expect(darkTheme!.colorScheme.secondary, Colors.pink.shade200);

      await writeProperty('theme.light', 'pink');
      await closeStorage();
      await initStorage(root: root!.path);
      await initTheme();
      expect(await readProperty('theme.light'), 'pink');
      expect(await readProperty('theme.dark'), 'dark');
      expect(appBarBackground(lightTheme!), Colors.pink.shade700);
      expect(appBarBackground(darkTheme!), const Color(0xFF1E1E1E));
    },
  );

  testWidgets('narrow Settings saves color, simple, and motion separately', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<void> waitFor(bool Function() ready) async {
      final timer = Stopwatch()..start();
      while (timer.elapsed < const Duration(seconds: 5)) {
        await tester.pump(const Duration(milliseconds: 30));
        if (ready()) return;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      fail('Appearance preference did not reach the expected state');
    }

    await tester.runAsync(() async {
      await writeProperty('theme.light', 'pink');
      await writeProperty('theme.dark', 'dark');
      await initTheme();
    });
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
    Future<void> bringIntoView(Finder tile) async {
      await tester.scrollUntilVisible(
        tile.hitTestable(),
        110,
        scrollable: scrollable,
      );
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      expect(tile.hitTestable(), findsOneWidget);
    }

    final accent = find.byKey(settingsAccentColorKey);
    await bringIntoView(accent);
    await tester.tap(accent);
    await tester.pumpAndSettle();
    final colorDialog = find.byType(AlertDialog);
    expect(colorDialog, findsOneWidget);
    final input = find.descendant(
      of: colorDialog,
      matching: find.byType(TextField),
    );
    expect(input.hitTestable(), findsOneWidget);
    await tester.enterText(input, '#1F5D72');
    await tester.tap(
      find.descendant(of: colorDialog, matching: find.text('确定')),
    );
    await waitFor(() => appearance.accentColor == const Color(0xFF1F5D72));
    expect(appearance.reduceAnimations, isFalse);
    expect(appearance.simpleMode, isFalse);

    final simple = find.byKey(settingsSimpleModeKey);
    await bringIntoView(simple);
    expect(tester.widget<SwitchListTile>(simple).value, isFalse);
    await tester.tap(simple);
    await waitFor(() => appearance.simpleMode);
    expect(tester.widget<SwitchListTile>(simple).value, isTrue);
    expect(appearance.reduceAnimations, isFalse);

    final motion = find.byKey(settingsReduceAnimationsKey);
    await bringIntoView(motion);
    expect(tester.widget<SwitchListTile>(motion).value, isFalse);
    await tester.tap(motion);
    await waitFor(() => appearance.reduceAnimations);
    expect(tester.widget<SwitchListTile>(motion).value, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());

    await tester.runAsync(() async {
      await closeStorage();
      await initStorage(root: root!.path);
      await initTheme();
    });
    expect(appearance.simpleMode, isTrue);
    expect(appearance.reduceAnimations, isTrue);
    expect(appearance.accentColor, const Color(0xFF1F5D72));

    await tester.pumpWidget(settingsApp());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(settingsCategoryAppearanceKey));
    await tester.pumpAndSettle();
    await bringIntoView(accent);
    final reset = find.descendant(
      of: accent,
      matching: find.byTooltip('恢复默认强调色'),
    );
    expect(reset.hitTestable(), findsOneWidget);
    await tester.tap(reset);
    await waitFor(() => appearance.accentColor == null);
    expect(find.text('使用默认强调色'), findsOneWidget);
    expect(await tester.runAsync(() => readProperty('theme.light')), 'pink');
    expect(await tester.runAsync(() => readProperty('theme.dark')), 'dark');
    expect(appearance.simpleMode, isTrue);
    expect(appearance.reduceAnimations, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());

    await tester.runAsync(() => saveReduceAnimations(false));
    await tester.pumpWidget(
      MaterialApp(
        theme: lightTheme,
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Builder(
            builder: (context) => Text(
              appShouldReduceMotion(context) ? 'system-reduced' : 'animated',
            ),
          ),
        ),
      ),
    );
    expect(appearance.simpleMode, isTrue);
    expect(appearance.reduceAnimations, isFalse);
    expect(find.text('system-reduced'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'SettingsScreen displays all labeled Chinese section headers and host input dialog shows title and hint',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(theme: lightTheme, home: const SettingsScreen()),
      );
      await tester.pumpAndSettle();

      final scrollable = find
          .descendant(
            of: find.byType(SettingsScreen),
            matching: find.byType(Scrollable),
          )
          .first;

      for (final header in const <String>[
        '账号与同步',
        '网络与搜索',
        '外观与显示',
        '阅读',
        '下载与存储',
        '实验室',
        '关于与许可',
      ]) {
        await tester.scrollUntilVisible(
          find.text(header),
          160,
          scrollable: scrollable,
        );
        expect(find.text(header), findsOneWidget);
      }

      // Open 网络与搜索 and verify manual host entry dialog shows explicit title and hint.
      await tester.tap(find.byKey(settingsCategoryNetworkKey));
      await tester.pumpAndSettle();
      final hostTile = find.widgetWithText(ListTile, '分流');
      await tester.ensureVisible(hostTile);
      await tester.pumpAndSettle();
      await tester.tap(hostTile);
      await tester.pumpAndSettle();
      await tester.tap(find.text('手动输入'));
      await tester.pumpAndSettle();

      expect(find.text('手动输入分流'), findsOneWidget);
      final textField = tester.widget<TextField>(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
      );
      expect(textField.decoration?.hintText, isNotNull);
      expect(textField.decoration!.hintText, contains('https://'));

      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'pureBlackDarkModeSetting appears below darkThemeSetting and persists toggle state',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          darkTheme: darkTheme,
          home: const SettingsCategoryScreen(
            category: SettingsCategory.appearance,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final darkThemeTile = find.byKey(settingsDarkThemeKey);
      final pureBlackTile = find.byKey(settingsPureBlackDarkModeKey);
      expect(darkThemeTile, findsOneWidget);
      expect(pureBlackTile, findsOneWidget);
      expect(
        tester.getTopLeft(pureBlackTile).dy,
        greaterThan(tester.getTopLeft(darkThemeTile).dy),
      );
      expect(tester.widget<SwitchListTile>(pureBlackTile).value, isFalse);

      await tester.tap(pureBlackTile);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(appearance.pureBlackDarkMode, isTrue);
      expect(tester.widget<SwitchListTile>(pureBlackTile).value, isTrue);
      expect(
        await tester.runAsync(
          () => readProperty('appearance.pure_black_dark_mode'),
        ),
        'true',
      );
    },
  );
}
