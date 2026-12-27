import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_color_filter.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_dim_overlay.dart';
import 'package:wnacg/configs/reader_slider_position.dart';
import 'package:wnacg/configs/reader_tap_zone.dart';
import 'package:wnacg/configs/webtoon_reading_options.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart'
    show clearResolvedImageMemoryCache;
import 'package:wnacg/screens/components/reader_dark_sheet.dart';

final class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids HTTP.');
  }
}

ThemeData _monochromeLightTheme({Color? customAccent}) {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xFF777777),
        brightness: Brightness.light,
        dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
      ).copyWith(
        primary: customAccent ?? Colors.black,
        onPrimary: Colors.white,
        surface: Colors.white,
        onSurface: Colors.black,
      );
  return ThemeData(
    useMaterial3: false,
    colorScheme: scheme,
    extensions: customAccent == null
        ? const <ThemeExtension<dynamic>>[]
        : <ThemeExtension<dynamic>>[
            AppAppearanceTheme(accentColor: customAccent),
          ],
  );
}

ComicSimple _sampleComic(int id, [String? title]) => ComicSimple(
  id: id,
  title: title ?? '测试漫画 $id',
  cover: 'wnacg-download://cover-$id',
  favouriteId: 0,
);

ComicPagesResult _samplePages([int count = 6]) => ComicPagesResult(
  pages: List<ComicPage>.generate(
    count,
    (i) => ComicPage(caption: 'Page ${i + 1}', url: 'wnacg-download://page-$i'),
  ),
);

Future<void> _flushIo(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 60)),
  );
  await tester.pump();
}

Future<void> _scrollSettingsUntilVisible(
  WidgetTester tester,
  Finder target,
) async {
  final listView = find.descendant(
    of: find.byType(ListView),
    matching: find.byType(Scrollable),
  );
  await tester.scrollUntilVisible(target, 180, scrollable: listView.last);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodsChannel = MethodChannel('methods');
  final tempDirs = <Directory>[];
  HttpOverrides? previousOverrides;

  Future<void> setupFreshStorage([WidgetTester? tester]) async {
    Future<void> init() async {
      final dir = await Directory.systemTemp.createTemp('wnacg_reader_polish_');
      tempDirs.add(dir);
      await initStorage(root: p.join(dir.path, 'storage'));
      await initHost();
      await initRestorablePreferenceConfigs();
      await setNoReaderAnime(true);
      await loadAppearance();
      await saveReduceAnimations(true);
    }

    if (tester != null) {
      await tester.runAsync(init);
    } else {
      await init();
    }
  }

  Future<void> teardownStorage([WidgetTester? tester]) async {
    Future<void> close() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await closeStorage();
    }

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodsChannel, null);
    debugDefaultTargetPlatformOverride = null;

    if (tester != null) {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.runAsync(close);
    } else {
      await close();
    }
  }

  setUpAll(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = _BlockAllHttpOverrides();
  });

  tearDownAll(() async {
    HttpOverrides.global = previousOverrides;
    for (final dir in tempDirs) {
      try {
        if (dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      } catch (_) {}
    }
  });

  setUp(() {
    clearResolvedImageMemoryCache();
  });

  group('Solution 1: Unified ReaderDarkSheetChrome and brightness flush', () {
    testWidgets(
      'quick-brightness sheet uses ReaderDarkSheetChrome, high-contrast theme in light & dark custom accent modes, full width, and flushes mid-drag preview on dismiss',
      (tester) async {
        await setupFreshStorage(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        tester.view.physicalSize = const Size(800, 480);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        try {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(methodsChannel, (call) async => null);

          const darkNavy = Color(0xFF0D1B4C);
          expect(darkNavy.computeLuminance(), lessThanOrEqualTo(0.2));

          await tester.pumpWidget(
            MaterialApp(
              theme: _monochromeLightTheme(customAccent: darkNavy),
              home: ComicReaderScreen(
                comic: _sampleComic(101),
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          await tester.tap(
            find.byKey(
              const ValueKey<String>('reader_bottom_brightness_button'),
            ),
          );
          await tester.pumpAndSettle();

          // Uses ReaderDarkSheetChrome with standard surface, radius, drag handle, and full width.
          expect(find.byType(ReaderDarkSheetChrome), findsOneWidget);
          expect(
            find.byKey(const ValueKey<String>('reader_brightness_drag_handle')),
            findsOneWidget,
          );
          final sheetSize = tester.getSize(find.byType(ReaderDarkSheetChrome));
          expect(sheetSize.width, closeTo(800.0, 0.5));

          final chromeMaterial = tester.widget<Material>(
            find
                .descendant(
                  of: find.byType(ReaderDarkSheetChrome),
                  matching: find.byType(Material),
                )
                .first,
          );
          expect(chromeMaterial.color, kReaderDarkSheetSurfaceColor);
          final shape = chromeMaterial.shape as RoundedRectangleBorder;
          expect(
            shape.borderRadius,
            const BorderRadius.vertical(
              top: Radius.circular(kReaderDarkSheetTopRadius),
            ),
          );

          // Theme inside sheet falls back to high-contrast white despite dark custom accent.
          final switchFinder = find.byKey(
            const ValueKey<String>('reader_quick_brightness_switch'),
          );
          final sliderFinder = find.byKey(
            const ValueKey<String>('reader_quick_brightness_slider'),
          );
          final sheetTheme = Theme.of(tester.element(switchFinder));
          expect(sheetTheme.brightness, Brightness.dark);
          expect(sheetTheme.colorScheme.primary, Colors.white);
          expect(sheetTheme.sliderTheme.activeTrackColor, Colors.white);

          // Enable custom brightness, preview 0.72 WITHOUT calling onChangeEnd, then dismiss.
          await tester.tap(switchFinder);
          await _flushIo(tester);
          await tester.pumpAndSettle();

          final slider = tester.widget<Slider>(sliderFinder);
          slider.onChanged!(0.72);
          await tester.pump();
          expect(readerCustomBrightness, closeTo(0.72, 1e-6));

          // Tap scrim outside to dismiss mid-drag.
          await tester.tapAt(const Offset(10, 10));
          await _flushIo(tester);
          await tester.pumpAndSettle();

          // Verify brightness was flushed to storage on close.
          await tester.runAsync(() async {
            final saved = await methods.loadProperty(
              k: readerCustomBrightnessProperty,
            );
            expect(saved, '0.72');
          });
        } finally {
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      '_ChapterDrawerSheet uses ReaderDarkSheetChrome and dark sheet theme under light app theme',
      (tester) async {
        await setupFreshStorage(tester);
        try {
          final chapters = <ComicSimple>[
            _sampleComic(201, '第 1 话'),
            _sampleComic(202, '第 2 话'),
          ];
          await tester.pumpWidget(
            MaterialApp(
              theme: _monochromeLightTheme(),
              home: ComicReaderScreen(
                comic: chapters.first,
                chapters: chapters,
                chapterIndex: 0,
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          await tester.tap(
            find.byKey(const ValueKey<String>('reader_appbar_chapter_list')),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          expect(find.byType(ReaderDarkSheetChrome), findsOneWidget);
          expect(
            find.byKey(const ValueKey<String>('reader_chapter_drawer')),
            findsOneWidget,
          );
          expect(
            find.byKey(
              const ValueKey<String>('reader_chapter_drawer_drag_handle'),
            ),
            findsOneWidget,
          );

          final drawerTheme = Theme.of(
            tester.element(
              find.byKey(const ValueKey<String>('reader_chapter_drawer')),
            ),
          );
          expect(drawerTheme.brightness, Brightness.dark);
          expect(drawerTheme.colorScheme.primary, Colors.white);
          expect(drawerTheme.colorScheme.onSurface, Colors.white);
        } finally {
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      '_SettingPanel flushes previewed custom brightness on dispose without onChangeEnd',
      (tester) async {
        await setupFreshStorage(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(methodsChannel, (call) async => null);
          await tester.runAsync(() async {
            await setReaderCustomBrightnessEnabled(true);
            await commitReaderCustomBrightness(0.50);
          });

          await tester.pumpWidget(
            MaterialApp(
              theme: _monochromeLightTheme(),
              home: ComicReaderScreen(
                comic: _sampleComic(103),
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          await tester.tap(find.byTooltip('更多'));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_setting_tab_display')),
          );
          await tester.pumpAndSettle();

          final brightnessTile = find.byKey(
            const ValueKey<String>('reader_setting_custom_brightness_slider'),
          );
          await _scrollSettingsUntilVisible(tester, brightnessTile);

          final slider = tester.widget<Slider>(
            find.descendant(of: brightnessTile, matching: find.byType(Slider)),
          );
          slider.onChanged!(0.33);
          await tester.pump();
          expect(readerCustomBrightness, closeTo(0.33, 1e-6));

          // Dismiss sheet without firing onChangeEnd.
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();
          await _flushIo(tester);

          await tester.runAsync(() async {
            final saved = await methods.loadProperty(
              k: readerCustomBrightnessProperty,
            );
            expect(saved, '0.33');
          });
        } finally {
          await teardownStorage(tester);
        }
      },
    );
  });

  group('Solution 2: Warm eye-care consolidation and settings row standards', () {
    test(
      'migrates legacy readerDimOverlayWarm=true once to readerFilterWarm=true with default strength 0.35 and clears legacy flag',
      () async {
        await setupFreshStorage();
        try {
          await methods.saveProperty(
            k: readerDimOverlayWarmProperty,
            v: 'true',
          );
          await methods.saveProperty(k: readerFilterWarmProperty, v: 'false');
          await db.delete(
            'properties',
            where: 'k = ?',
            whereArgs: <Object>[readerFilterWarmStrengthProperty],
          );

          await initReaderDimOverlay();
          await initReaderColorFilter();

          expect(readerFilterWarm, isTrue);
          expect(
            readerFilterWarmStrength,
            closeTo(readerFilterWarmDefaultStrength, 1e-6),
          );
          expect(readerDimOverlayWarm, isFalse);

          // Dim overlay remains neutral even if enabled.
          await setReaderDimOverlayEnabled(true);
          await commitReaderDimOverlayOpacity(0.40);
          expect(
            resolveReaderDimOverlayColor(),
            Colors.black.withValues(alpha: 0.40),
          );

          // Verify persisted values survive re-init and do not re-trigger.
          await setReaderFilterWarm(false);
          await initReaderDimOverlay();
          await initReaderColorFilter();
          expect(readerFilterWarm, isFalse);
          expect(readerDimOverlayWarm, isFalse);
        } finally {
          await teardownStorage();
        }
      },
    );

    test(
      'webtoonPageGapName returns plain spacing labels with no dp jargon',
      () {
        expect(webtoonPageGapName(WebToonPageGap.none), '无（无缝）');
        expect(webtoonPageGapName(WebToonPageGap.small), '小（窄距）');
        expect(webtoonPageGapName(WebToonPageGap.medium), '中（适中）');
        expect(webtoonPageGapName(WebToonPageGap.large), '大（宽距）');
        for (final gap in WebToonPageGap.values) {
          expect(webtoonPageGapName(gap).toLowerCase(), isNot(contains('dp')));
        }
      },
    );

    testWidgets(
      'warm strength slider previews & persists, full-row switch tap works on enabled rows & ignores disabled rows, and orientation row uses 阅读器方向',
      (tester) async {
        await setupFreshStorage(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(methodsChannel, (call) async => null);
          await tester.runAsync(() async {
            await methods.saveProperty(
              k: 'reader_controller_type',
              v: ReaderControllerType.controller.toString(),
            );
            await initReaderControllerType();
          });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(205),
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          await tester.tap(find.byTooltip('更多'));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_setting_tab_display')),
          );
          await tester.pumpAndSettle();

          // 1. Tap 暖色 chip -> reveals 暖色强度 slider.
          final warmChip = find.byKey(
            const ValueKey<String>('reader_color_filter_warm'),
          );
          await _scrollSettingsUntilVisible(tester, warmChip);
          expect(
            find.byKey(
              const ValueKey<String>('reader_setting_warm_strength_slider'),
            ),
            findsNothing,
          );

          await tester.tap(warmChip);
          await _flushIo(tester);
          await tester.pumpAndSettle();

          final warmSliderTile = find.byKey(
            const ValueKey<String>('reader_setting_warm_strength_slider'),
          );
          await _scrollSettingsUntilVisible(tester, warmSliderTile);
          expect(find.text('暖色强度'), findsOneWidget);

          final warmSlider = tester.widget<Slider>(
            find.descendant(of: warmSliderTile, matching: find.byType(Slider)),
          );
          warmSlider.onChanged!(0.65);
          await tester.pump();
          expect(readerFilterWarmStrength, closeTo(0.65, 1e-6));
          warmSlider.onChangeEnd!(0.65);
          await _flushIo(tester);
          expect(
            await tester.runAsync(
              () => methods.loadProperty(k: readerFilterWarmStrengthProperty),
            ),
            '0.65',
          );

          // 3. Tap title text of enabled switch row (夜间调暗遮罩) toggles it; no 暖色调护眼 shown.
          final dimTile = find.byKey(
            const ValueKey<String>('reader_setting_dim_enabled'),
          );
          await _scrollSettingsUntilVisible(tester, dimTile);
          expect(readerDimOverlayEnabled, isFalse);
          await tester.tap(
            find.descendant(of: dimTile, matching: find.text('夜间调暗遮罩')),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();
          expect(readerDimOverlayEnabled, isTrue);
          expect(find.text('暖色调护眼'), findsNothing);
          expect(
            find.byKey(const ValueKey<String>('reader_setting_dim_warm')),
            findsNothing,
          );

          // 3. Disabled switch row (打开章节时显示触控分区提示 when not threeArea) ignores row taps.
          await tester.tap(
            find.byKey(const ValueKey<String>('reader_setting_tab_controls')),
          );
          await tester.pumpAndSettle();
          final disabledTile = find.byKey(
            const ValueKey<String>('reader_setting_tap_zone_overlay'),
          );
          await _scrollSettingsUntilVisible(tester, disabledTile);
          final beforeOverlay = readerTapZoneShowOverlayOnStart;
          await tester.tap(
            find.descendant(
              of: disabledTile,
              matching: find.text('打开章节时显示触控分区提示'),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();
          expect(readerTapZoneShowOverlayOnStart, beforeOverlay);

          // 4. Reader orientation row uses 阅读器方向 with inline selector (no modal dialog).
          final orientationTile = find.byKey(
            const ValueKey<String>('reader_setting_orientation'),
          );
          await _scrollSettingsUntilVisible(tester, orientationTile);
          expect(
            find.descendant(of: orientationTile, matching: find.text('阅读器方向')),
            findsOneWidget,
          );
          await tester.tap(
            find.descendant(of: orientationTile, matching: find.text('横屏')),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();
          expect(find.byType(SimpleDialog), findsNothing);
        } finally {
          await teardownStorage(tester);
        }
      },
    );
  });

  group('Solution 3: 48dp touch targets and landscape safe areas', () {
    testWidgets(
      'fullscreen exit pill is >=48x48dp, responds to outer padding taps, and exposes tooltip and semantic button label',
      (tester) async {
        await setupFreshStorage(tester);
        final semantics = tester.ensureSemantics();
        try {
          await tester.runAsync(() async {
            await methods.saveProperty(
              k: 'reader_controller_type',
              v: ReaderControllerType.controller.toString(),
            );
            await methods.saveProperty(
              k: 'reader_slider_position',
              v: ReaderSliderPosition.right.toString(),
            );
            await initReaderControllerType();
            await initReaderSliderPosition();
          });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(301),
                fullScreenOnInit: true,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          final pillFinder = find.byKey(
            const ValueKey<String>('reader_fullscreen_exit_pill'),
          );
          expect(pillFinder, findsOneWidget);
          final pillRect = tester.getRect(pillFinder);
          expect(pillRect.width, greaterThanOrEqualTo(48.0));
          expect(pillRect.height, greaterThanOrEqualTo(48.0));

          final tooltip = tester.widget<Tooltip>(
            find.ancestor(of: pillFinder, matching: find.byType(Tooltip)).first,
          );
          expect(tooltip.message, '退出全屏');
          expect(find.bySemanticsLabel('退出全屏'), findsOneWidget);

          // Tap outer padding of the pill (near top-left corner, outside the 30x30 icon center).
          await tester.tapAt(pillRect.topLeft + const Offset(3, 3));
          await tester.pumpAndSettle();

          // Exiting fullscreen reveals the bottom bar.
          expect(
            find.byKey(const ValueKey<String>('reader_bottom_bar')),
            findsOneWidget,
          );
        } finally {
          semantics.dispose();
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      'bottom bar is 56dp tall with >=48x48dp buttons, 4dp gap, 48dp scrubber, and zero overflow at 360dp width',
      (tester) async {
        await setupFreshStorage(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        try {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(methodsChannel, (call) async => null);
          await tester.runAsync(() async {
            await methods.saveProperty(
              k: 'reader_slider_position',
              v: ReaderSliderPosition.bottom.toString(),
            );
            await initReaderSliderPosition();
          });

          final chapters = <ComicSimple>[
            _sampleComic(301, '第 1 话'),
            _sampleComic(302, '第 2 话'),
            _sampleComic(303, '第 3 话'),
          ];
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: chapters[1],
                chapters: chapters,
                chapterIndex: 1,
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(36),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);

          final bottomBarRect = tester.getRect(
            find.byKey(const ValueKey<String>('reader_bottom_bar')),
          );
          expect(bottomBarRect.height, equals(56.0));

          final fsButton = find
              .ancestor(
                of: find.byIcon(Icons.fullscreen),
                matching: find.byType(IconButton),
              )
              .first;
          final brightnessButton = find.byKey(
            const ValueKey<String>('reader_bottom_brightness_button'),
          );
          final prevButton = find.byKey(
            const ValueKey<String>('reader_bottom_prev_chapter'),
          );
          final nextButton = find.byKey(
            const ValueKey<String>('reader_bottom_next_chapter'),
          );
          final scrubberBox = find.byKey(
            const ValueKey<String>('reader_bottom_slider_container'),
          );

          final fsRect = tester.getRect(fsButton);
          final brightnessRect = tester.getRect(brightnessButton);
          final prevRect = tester.getRect(prevButton);
          final nextRect = tester.getRect(nextButton);
          final scrubberRect = tester.getRect(scrubberBox);

          expect(fsRect.width, greaterThanOrEqualTo(48.0));
          expect(fsRect.height, greaterThanOrEqualTo(48.0));
          expect(brightnessRect.width, greaterThanOrEqualTo(48.0));
          expect(brightnessRect.height, greaterThanOrEqualTo(48.0));
          expect(brightnessRect.left - fsRect.right, closeTo(4.0, 0.5));
          expect(prevRect.width, greaterThanOrEqualTo(48.0));
          expect(prevRect.height, greaterThanOrEqualTo(48.0));
          expect(nextRect.width, greaterThanOrEqualTo(48.0));
          expect(nextRect.height, greaterThanOrEqualTo(48.0));
          expect(scrubberRect.height, equals(48.0));
        } finally {
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      'landscape display cutouts shift bottom bar row and 48dp left/right side slider docks clear of cutouts',
      (tester) async {
        await setupFreshStorage(tester);
        tester.view.physicalSize = const Size(844, 390);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        try {
          for (final pos in const <ReaderSliderPosition>[
            ReaderSliderPosition.left,
            ReaderSliderPosition.right,
          ]) {
            await tester.runAsync(() async {
              await methods.saveProperty(
                k: 'reader_slider_position',
                v: pos.toString(),
              );
              await initReaderSliderPosition();
            });

            final chapters = <ComicSimple>[
              _sampleComic(310 + pos.index * 3, '第 1 话'),
              _sampleComic(311 + pos.index * 3, '第 2 话'),
              _sampleComic(312 + pos.index * 3, '第 3 话'),
            ];
            await tester.pumpWidget(
              MaterialApp(
                home: MediaQuery(
                  data: const MediaQueryData(
                    size: Size(844, 390),
                    padding: EdgeInsets.only(left: 44, right: 44, bottom: 20),
                  ),
                  child: ComicReaderScreen(
                    comic: chapters[1],
                    chapters: chapters,
                    chapterIndex: 1,
                    fullScreenOnInit: false,
                    loadResult: () async => _samplePages(12),
                  ),
                ),
              ),
            );
            await _flushIo(tester);
            await tester.pumpAndSettle();

            final bottomBarRect = tester.getRect(
              find.byKey(const ValueKey<String>('reader_bottom_bar')),
            );
            expect(bottomBarRect.left, greaterThanOrEqualTo(44.0));
            expect(bottomBarRect.right, lessThanOrEqualTo(844.0 - 44.0));
            expect(bottomBarRect.bottom, lessThanOrEqualTo(390.0 - 20.0));

            final dockKey = pos == ReaderSliderPosition.left
                ? const ValueKey<String>('reader_side_slider_left')
                : const ValueKey<String>('reader_side_slider_right');
            final dockRect = tester.getRect(find.byKey(dockKey));
            expect(dockRect.width, equals(48.0));
            if (pos == ReaderSliderPosition.left) {
              expect(dockRect.left, greaterThanOrEqualTo(44.0));
            } else {
              expect(dockRect.right, lessThanOrEqualTo(844.0 - 44.0));
            }
          }
        } finally {
          await teardownStorage(tester);
        }
      },
    );
  });
}
