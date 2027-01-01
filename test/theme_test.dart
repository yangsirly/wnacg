import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/portable_property_registry.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/commons.dart';
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/themes.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('wnacg_explicit_pink_');
    await initStorage(root: root.path);
    await writeProperty('theme.light', 'pink');
    await initTheme();
  });

  tearDown(() async {
    await closeStorage();
    await root.delete(recursive: true);
  });

  testWidgets('pink titles stay white and dividers stay hairline', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: lightTheme,
        home: Scaffold(
          appBar: AppBar(title: const Text('标题')),
          body: const Column(children: [Divider(), Text('正文')]),
        ),
      ),
    );

    final title = tester.widget<RichText>(
      find.descendant(of: find.text('标题'), matching: find.byType(RichText)),
    );
    expect(title.text.style?.color, Colors.white);

    final context = tester.element(find.byType(Divider));
    final side = Divider.createBorderSide(context);
    expect(Theme.of(context).useMaterial3, isFalse);
    expect(side.width, 0);
    expect(side.color, Colors.grey.shade200);
  });

  testWidgets('all built-in themes use Material 2 and hairline dividers', (
    tester,
  ) async {
    for (final entry in const <({String light, String dark})>[
      (light: '', dark: ''),
      (light: 'origin', dark: 'dark'),
      (light: 'pink', dark: 'dark'),
    ]) {
      await tester.runAsync(() async {
        await writeProperty('theme.light', entry.light);
        await writeProperty('theme.dark', entry.dark);
        await initTheme();
      });

      expect(lightTheme, isNotNull);
      expect(darkTheme, isNotNull);
      expect(lightTheme!.useMaterial3, isFalse);
      expect(darkTheme!.useMaterial3, isFalse);

      if (entry.light == 'pink') {
        expect(lightTheme!.appBarTheme.backgroundColor, Colors.pink.shade700);
        expect(
          lightTheme!.listTileTheme.selectedTileColor,
          Colors.black.withValues(alpha: 0.05),
        );
      }
      if (entry.dark == 'dark') {
        expect(darkTheme!.appBarTheme.backgroundColor, const Color(0xFF1E1E1E));
        expect(
          darkTheme!.listTileTheme.selectedTileColor,
          const Color(0x1FFFFFFF),
        );
      }

      for (final theme in <ThemeData>[lightTheme!, darkTheme!]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: const Scaffold(body: Divider()),
          ),
        );
        final context = tester.element(find.byType(Divider));
        expect(Theme.of(context).useMaterial3, isFalse);
        expect(Divider.createBorderSide(context).width, 0);
      }
    }
  });

  testWidgets(
    'theme pickers show localized Chinese names, filter by brightness slot, and handle legacy mismatched codes safely',
    (tester) async {
      // Seed legacy mismatched codes (dark in light slot, pink in dark slot).
      await tester.runAsync(() async {
        await writeProperty('theme.light', 'dark');
        await writeProperty('theme.dark', 'pink');
        await initTheme();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: Scaffold(
            body: Column(children: [lightThemeSetting(), darkThemeSetting()]),
          ),
        ),
      );

      // Legacy mismatched codes display their localized names safely.
      expect(find.text('浅色模式主题'), findsOneWidget);
      expect(find.text('深色模式主题'), findsOneWidget);
      expect(find.text('经典深色'), findsOneWidget);
      expect(find.text('樱花粉'), findsOneWidget);

      // Light picker offers only light presets (no 经典深色 / English codes).
      await tester.tap(find.text('浅色模式主题'));
      await tester.pumpAndSettle();
      expect(find.text('选择浅色模式主题'), findsOneWidget);
      final lightDialog = find.byType(AlertDialog);
      expect(
        find.descendant(of: lightDialog, matching: find.text('默认黑白')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: lightDialog, matching: find.text('经典浅色')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: lightDialog, matching: find.text('樱花粉')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: lightDialog, matching: find.text('经典深色')),
        findsNothing,
      );
      expect(
        find.descendant(of: lightDialog, matching: find.text('origin')),
        findsNothing,
      );

      await tester.tap(
        find.descendant(of: lightDialog, matching: find.text('经典浅色')),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(
        await tester.runAsync(() => readProperty('theme.light')),
        'origin',
      );
      expect(find.text('经典浅色'), findsOneWidget);

      // Dark picker offers only dark presets (no 经典浅色 / 樱花粉).
      await tester.tap(find.text('深色模式主题'));
      await tester.pumpAndSettle();
      expect(find.text('选择深色模式主题'), findsOneWidget);
      final darkDialog = find.byType(AlertDialog);
      expect(
        find.descendant(of: darkDialog, matching: find.text('默认黑白')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: darkDialog, matching: find.text('经典深色')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: darkDialog, matching: find.text('经典浅色')),
        findsNothing,
      );
      expect(
        find.descendant(of: darkDialog, matching: find.text('樱花粉')),
        findsNothing,
      );

      await tester.tap(
        find.descendant(of: darkDialog, matching: find.text('经典深色')),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(await tester.runAsync(() => readProperty('theme.dark')), 'dark');
      expect(find.text('经典深色'), findsOneWidget);
    },
  );

  double contrastRatio(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    final lighter = la > lb ? la : lb;
    final darker = la > lb ? lb : la;
    return (lighter + 0.05) / (darker + 0.05);
  }

  testWidgets(
    'all built-in themes render high-contrast SnackBar text and undo action',
    (tester) async {
      for (final entry in const <({String light, String dark})>[
        (light: '', dark: ''),
        (light: 'origin', dark: 'dark'),
        (light: 'pink', dark: 'dark'),
      ]) {
        await tester.runAsync(() async {
          await writeProperty('theme.light', entry.light);
          await writeProperty('theme.dark', entry.dark);
          await initTheme();
        });

        for (final theme in <ThemeData>[lightTheme!, darkTheme!]) {
          final snackTheme = theme.snackBarTheme;
          final bg = snackTheme.backgroundColor!;
          final contentFg = snackTheme.contentTextStyle!.color!;
          final actionFg = snackTheme.actionTextColor!;
          expect(
            contrastRatio(bg, contentFg),
            greaterThanOrEqualTo(4.5),
            reason:
                'SnackBar content contrast too low for ${entry.light}/${entry.dark} (${theme.brightness})',
          );
          expect(
            contrastRatio(bg, actionFg),
            greaterThanOrEqualTo(4.5),
            reason:
                'SnackBar action contrast too low for ${entry.light}/${entry.dark} (${theme.brightness})',
          );

          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: const Text('已忽略该作品'),
                          action: SnackBarAction(label: '撤销', onPressed: () {}),
                        ),
                      );
                    },
                    child: const Text('触发'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('触发'));
          await tester.pumpAndSettle();

          final undoText = tester.widget<Text>(find.text('撤销'));
          final effectiveColor =
              undoText.style?.color ??
              DefaultTextStyle.of(tester.element(find.text('撤销'))).style.color!;
          expect(
            contrastRatio(bg, effectiveColor),
            greaterThanOrEqualTo(4.5),
            reason:
                'Rendered 撤销 button contrast too low for ${entry.light}/${entry.dark} (${theme.brightness})',
          );
        }
      }
    },
  );

  testWidgets(
    'theme.mode persists across initTheme, switches MaterialApp.themeMode, and shows inactive-slot toast',
    (tester) async {
      await tester.runAsync(() async {
        await writeProperty('theme.mode', '');
        await writeProperty('theme.light', 'origin');
        await writeProperty('theme.dark', 'dark');
        await initTheme();
      });
      expect(themeMode, ThemeMode.system);
      expect(themeModeDisplayName(themeMode), '跟随系统');

      Widget buildApp() => MaterialApp(
        themeMode: themeMode,
        theme: lightTheme,
        darkTheme: darkTheme,
        home: Scaffold(
          body: Column(
            children: [
              themeModeSetting(),
              lightThemeSetting(),
              darkThemeSetting(),
            ],
          ),
        ),
      );

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      // Switch theme mode to 深色 via picker.
      await tester.tap(find.byKey(settingsThemeModeKey));
      await tester.pumpAndSettle();
      expect(find.text('选择主题模式'), findsOneWidget);
      await tester.tap(find.text('深色'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(themeMode, ThemeMode.dark);
      expect(await tester.runAsync(() => readProperty('theme.mode')), 'dark');

      // Rebuild MaterialApp so themeMode: ThemeMode.dark takes effect.
      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();
      final appWidget = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(appWidget.themeMode, ThemeMode.dark);

      // Editing inactive light slot while in dark mode shows toast.
      await tester.tap(find.byKey(settingsLightThemeKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('樱花粉'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(find.text('已保存浅色模式主题，将在浅色模式下生效'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      // Reload from storage restores persisted dark mode.
      await tester.runAsync(() async {
        await writeProperty('theme.mode', 'light');
        await initTheme();
      });
      expect(themeMode, ThemeMode.light);
    },
  );

  testWidgets(
    'built-in presets meet WCAG AA contrast for primary/onPrimary, pink bars, dark onSurfaceVariant, and accent presets',
    (tester) async {
      const m2DefaultPurple = Color(0xFF6200EE);

      for (final entry in const <({String light, String dark})>[
        (light: '', dark: ''),
        (light: 'origin', dark: 'dark'),
        (light: 'pink', dark: 'dark'),
      ]) {
        await tester.runAsync(() async {
          await writeProperty('theme.light', entry.light);
          await writeProperty('theme.dark', entry.dark);
          await saveAccentColor(null);
          await initTheme();
        });

        for (final theme in <ThemeData>[lightTheme!, darkTheme!]) {
          final cs = theme.colorScheme;
          expect(cs.primary, isNot(m2DefaultPurple));
          expect(
            contrastRatio(cs.primary, cs.onPrimary),
            greaterThanOrEqualTo(4.5),
            reason:
                'primary/onPrimary contrast too low for ${entry.light}/${entry.dark} (${theme.brightness})',
          );
          expect(
            contrastRatio(theme.scaffoldBackgroundColor, cs.onSurfaceVariant),
            greaterThanOrEqualTo(4.5),
            reason:
                'onSurfaceVariant contrast too low on scaffold for ${entry.light}/${entry.dark} (${theme.brightness})',
          );
        }

        if (entry.light == 'pink') {
          final pink = lightTheme!;
          expect(
            contrastRatio(pink.appBarTheme.backgroundColor!, Colors.white),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrastRatio(
              pink.bottomNavigationBarTheme.selectedItemColor!,
              Colors.white,
            ),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrastRatio(
              pink.bottomNavigationBarTheme.unselectedItemColor!,
              Colors.white,
            ),
            greaterThanOrEqualTo(4.5),
          );
        }
      }

      // Every accent picker preset meets >= 3.0:1 on light, dark (#303030), and AMOLED (#000000).
      expect(accentColorPickerPresets, isNotEmpty);
      expect(accentColorPickerPresets, isNot(contains(Colors.white)));
      expect(accentColorPickerPresets, isNot(contains(Colors.black)));
      for (final swatch in accentColorPickerPresets) {
        expect(contrastRatio(swatch, Colors.white), greaterThanOrEqualTo(3.0));
        expect(
          contrastRatio(swatch, const Color(0xFF303030)),
          greaterThanOrEqualTo(3.0),
        );
        expect(contrastRatio(swatch, Colors.black), greaterThanOrEqualTo(3.0));
      }

      // Accent color tile renders trailing circular swatch and no leading Icon.
      await tester.runAsync(() => saveAccentColor(const Color(0xFF1976D2)));
      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: Scaffold(body: customAccentColorSetting()),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('settings_accent_color_swatch')),
        findsOneWidget,
      );
      final tile = tester.widget<ListTile>(find.byType(ListTile));
      expect(tile.leading, isNull);

      // Custom low-contrast hex shows warning without blocking save.
      await tester.tap(find.byType(ListTile));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '#FFFFFF');
      await tester.pump();
      expect(find.textContaining('对比度较低'), findsOneWidget);
      final confirmOnLowContrast = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '确定'),
      );
      expect(confirmOnLowContrast.onPressed, isNotNull);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'pureBlackDarkMode persists, turns dark surfaces pure black with hairline borders, leaves lightTheme unchanged, and survives accentColor changes',
    (tester) async {
      expect(portableSettingsKeys, contains('appearance.pure_black_dark_mode'));

      for (final darkCode in const <String>['', 'dark']) {
        await tester.runAsync(() async {
          await writeProperty('theme.light', 'pink');
          await writeProperty('theme.dark', darkCode);
          await savePureBlackDarkMode(false);
          await saveAccentColor(null);
          await initTheme();
        });

        final lightBefore = lightTheme!;
        expect(appearance.pureBlackDarkMode, isFalse);

        await tester.runAsync(() async {
          await savePureBlackDarkMode(true);
        });

        expect(
          await tester.runAsync(
            () => readProperty('appearance.pure_black_dark_mode'),
          ),
          'true',
        );

        final dark = darkTheme!;
        expect(dark.brightness, Brightness.dark);
        expect(dark.scaffoldBackgroundColor, Colors.black);
        expect(dark.canvasColor, Colors.black);
        expect(dark.cardColor, Colors.black);
        expect(dark.appBarTheme.backgroundColor, Colors.black);
        expect(dark.bottomNavigationBarTheme.backgroundColor, Colors.black);
        expect(dark.bottomSheetTheme.backgroundColor, Colors.black);
        expect(dark.bottomSheetTheme.modalBackgroundColor, Colors.black);
        expect(dark.colorScheme.surface, Colors.black);
        expect(dark.colorScheme.surfaceContainerLowest, Colors.black);
        expect(dark.colorScheme.surfaceContainerLow, Colors.black);
        for (final tier in <Color>[
          dark.colorScheme.surfaceContainerLowest,
          dark.colorScheme.surfaceContainerLow,
          dark.colorScheme.surfaceContainer,
          dark.colorScheme.surfaceContainerHigh,
          dark.colorScheme.surfaceContainerHighest,
        ]) {
          expect(
            tier.computeLuminance(),
            lessThan(0.01),
            reason: 'Pure black container tier $tier is too bright ($darkCode)',
          );
          expect(
            contrastRatio(tier, dark.colorScheme.onSurface),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            contrastRatio(tier, dark.colorScheme.onSurfaceVariant),
            greaterThanOrEqualTo(4.5),
          );
        }
        expect(dark.cardTheme.color, Colors.black);
        expect(dark.cardTheme.shape, isA<RoundedRectangleBorder>());
        expect(
          (dark.cardTheme.shape! as RoundedRectangleBorder).side.width,
          greaterThan(0),
        );
        expect(dark.dialogTheme.backgroundColor, Colors.black);
        expect(dark.dialogTheme.shape, isA<RoundedRectangleBorder>());
        expect(
          (dark.dialogTheme.shape! as RoundedRectangleBorder).side.width,
          greaterThan(0),
        );
        expect(dark.snackBarTheme.backgroundColor, const Color(0xFF2B2B2B));

        // Light theme surfaces and container tokens remain unchanged.
        final lightAfter = lightTheme!;
        expect(
          lightAfter.scaffoldBackgroundColor,
          lightBefore.scaffoldBackgroundColor,
        );
        expect(lightAfter.canvasColor, lightBefore.canvasColor);
        expect(lightAfter.cardColor, lightBefore.cardColor);
        expect(
          lightAfter.appBarTheme.backgroundColor,
          lightBefore.appBarTheme.backgroundColor,
        );
        expect(
          lightAfter.colorScheme.surfaceContainerLowest,
          lightBefore.colorScheme.surfaceContainerLowest,
        );
        expect(
          lightAfter.colorScheme.surfaceContainerLow,
          lightBefore.colorScheme.surfaceContainerLow,
        );
        expect(
          lightAfter.colorScheme.surfaceContainer,
          lightBefore.colorScheme.surfaceContainer,
        );
        expect(
          lightAfter.colorScheme.surfaceContainerHigh,
          lightBefore.colorScheme.surfaceContainerHigh,
        );
        expect(
          lightAfter.colorScheme.surfaceContainerHighest,
          lightBefore.colorScheme.surfaceContainerHighest,
        );

        // Changing and resetting accentColor preserves pureBlackDarkMode.
        await tester.runAsync(() => saveAccentColor(const Color(0xFF1976D2)));
        expect(appearance.pureBlackDarkMode, isTrue);
        expect(darkTheme!.scaffoldBackgroundColor, Colors.black);
        expect(darkTheme!.canvasColor, Colors.black);
        expect(darkTheme!.colorScheme.surfaceContainerLowest, Colors.black);
        expect(
          darkTheme!.colorScheme.surfaceContainerHighest.computeLuminance(),
          lessThan(0.01),
        );

        await tester.runAsync(() => saveAccentColor(null));
        expect(appearance.pureBlackDarkMode, isTrue);
        expect(darkTheme!.scaffoldBackgroundColor, Colors.black);
        expect(darkTheme!.colorScheme.surfaceContainerLowest, Colors.black);

        // Reloading from storage restores pureBlackDarkMode.
        await tester.runAsync(() => initTheme());
        expect(appearance.pureBlackDarkMode, isTrue);
      }
    },
  );

  testWidgets(
    'custom accent propagates Material 2 chrome and container tokens across all four presets',
    (tester) async {
      const tealSeed = Color(0xFF009688);
      final seededLight = ColorScheme.fromSeed(
        seedColor: tealSeed,
        brightness: Brightness.light,
      );
      final seededDark = ColorScheme.fromSeed(
        seedColor: tealSeed,
        brightness: Brightness.dark,
      );

      for (final preset
          in const <({String light, String dark, bool chromaticLight})>[
            (light: 'pink', dark: 'dark', chromaticLight: true),
            (light: 'origin', dark: 'dark', chromaticLight: true),
            (light: '', dark: '', chromaticLight: false),
          ]) {
        await tester.runAsync(() async {
          await writeProperty('theme.light', preset.light);
          await writeProperty('theme.dark', preset.dark);
          await saveAccentColor(tealSeed);
          await initTheme();
        });

        final lt = lightTheme!;
        final dt = darkTheme!;

        // Light preset token propagation.
        expect(lt.useMaterial3, isFalse);
        expect(lt.primaryColor, seededLight.primary);
        expect(lt.colorScheme.primary, seededLight.primary);
        expect(lt.colorScheme.onPrimary, seededLight.onPrimary);
        expect(lt.colorScheme.primaryContainer, seededLight.primaryContainer);
        expect(
          lt.colorScheme.onPrimaryContainer,
          seededLight.onPrimaryContainer,
        );
        expect(lt.colorScheme.secondary, seededLight.secondary);
        expect(lt.colorScheme.onSecondary, seededLight.onSecondary);
        expect(
          lt.colorScheme.secondaryContainer,
          seededLight.secondaryContainer,
        );
        expect(
          lt.colorScheme.onSecondaryContainer,
          seededLight.onSecondaryContainer,
        );
        expect(
          lt.bottomNavigationBarTheme.selectedItemColor,
          seededLight.primary,
        );
        expect(
          (lt.inputDecorationTheme.focusedBorder as UnderlineInputBorder)
              .borderSide
              .color,
          seededLight.primary,
        );
        expect(lt.snackBarTheme.actionTextColor, seededLight.inversePrimary);
        expect(
          contrastRatio(
            lt.snackBarTheme.backgroundColor!,
            lt.snackBarTheme.actionTextColor!,
          ),
          greaterThanOrEqualTo(4.5),
        );

        if (preset.chromaticLight) {
          expect(lt.appBarTheme.backgroundColor, seededLight.primary);
          expect(lt.appBarTheme.foregroundColor, seededLight.onPrimary);
          expect(lt.appBarTheme.backgroundColor, isNot(Colors.pink.shade700));
        } else {
          // Neutral light keeps surface-colored app bar intact.
          expect(lt.appBarTheme.backgroundColor, Colors.white);
          expect(lt.appBarTheme.foregroundColor, Colors.black);
        }

        // Dark preset token propagation (both _dark and _neutralDark preserve surface app bar).
        expect(dt.useMaterial3, isFalse);
        expect(dt.primaryColor, seededDark.primary);
        expect(dt.colorScheme.primary, seededDark.primary);
        expect(dt.colorScheme.onPrimary, seededDark.onPrimary);
        expect(dt.colorScheme.primaryContainer, seededDark.primaryContainer);
        expect(
          dt.colorScheme.onPrimaryContainer,
          seededDark.onPrimaryContainer,
        );
        expect(
          dt.colorScheme.secondaryContainer,
          seededDark.secondaryContainer,
        );
        expect(
          dt.colorScheme.onSecondaryContainer,
          seededDark.onSecondaryContainer,
        );
        expect(
          dt.bottomNavigationBarTheme.selectedItemColor,
          seededDark.primary,
        );
        expect(
          (dt.inputDecorationTheme.focusedBorder as UnderlineInputBorder)
              .borderSide
              .color,
          seededDark.primary,
        );
        expect(dt.snackBarTheme.actionTextColor, seededDark.primary);
        expect(
          contrastRatio(
            dt.snackBarTheme.backgroundColor!,
            dt.snackBarTheme.actionTextColor!,
          ),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          dt.appBarTheme.backgroundColor,
          preset.dark == 'dark' ? const Color(0xFF1E1E1E) : Colors.black,
        );
      }

      // Reset accent color so subsequent tests start clean.
      await tester.runAsync(() async {
        await saveAccentColor(null);
        await initTheme();
      });
    },
  );

  testWidgets(
    'all five built-in presets expose non-flat surfaceContainer and container tokens with WCAG AA contrast',
    (tester) async {
      for (final entry in const <({String light, String dark})>[
        (light: '', dark: ''),
        (light: 'origin', dark: 'dark'),
        (light: 'pink', dark: 'dark'),
      ]) {
        await tester.runAsync(() async {
          await writeProperty('theme.light', entry.light);
          await writeProperty('theme.dark', entry.dark);
          await savePureBlackDarkMode(false);
          await saveAccentColor(null);
          await initTheme();
        });

        for (final theme in <ThemeData>[lightTheme!, darkTheme!]) {
          final cs = theme.colorScheme;
          expect(theme.useMaterial3, isFalse);

          final tiers = <Color>[
            cs.surfaceContainerLowest,
            cs.surfaceContainerLow,
            cs.surfaceContainer,
            cs.surfaceContainerHigh,
            cs.surfaceContainerHighest,
          ];
          expect(
            tiers.toSet().length,
            5,
            reason:
                'surfaceContainer* tiers must be distinct for ${entry.light}/${entry.dark} (${theme.brightness})',
          );
          if (theme.brightness == Brightness.light) {
            expect(
              cs.surfaceContainerLowest.computeLuminance(),
              greaterThan(cs.surfaceContainerHighest.computeLuminance()),
            );
          } else {
            expect(
              cs.surfaceContainerLowest.computeLuminance(),
              lessThan(cs.surfaceContainerHighest.computeLuminance()),
            );
          }

          expect(
            contrastRatio(cs.primaryContainer, cs.onPrimaryContainer),
            greaterThanOrEqualTo(4.5),
            reason:
                'primaryContainer contrast too low for ${entry.light}/${entry.dark} (${theme.brightness})',
          );
          expect(
            contrastRatio(cs.secondaryContainer, cs.onSecondaryContainer),
            greaterThanOrEqualTo(4.5),
            reason:
                'secondaryContainer contrast too low for ${entry.light}/${entry.dark} (${theme.brightness})',
          );
          for (final tier in tiers) {
            expect(
              contrastRatio(tier, cs.onSurface),
              greaterThanOrEqualTo(4.5),
              reason:
                  'onSurface contrast too low on $tier for ${entry.light}/${entry.dark} (${theme.brightness})',
            );
            expect(
              contrastRatio(tier, cs.onSurfaceVariant),
              greaterThanOrEqualTo(4.5),
              reason:
                  'onSurfaceVariant contrast too low on $tier for ${entry.light}/${entry.dark} (${theme.brightness})',
            );
          }
        }
      }
    },
  );
}
