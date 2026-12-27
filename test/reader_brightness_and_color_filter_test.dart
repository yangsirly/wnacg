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
import 'package:wnacg/configs/reader_dim_overlay.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/images.dart'
    show clearResolvedImageMemoryCache;

final class _BlockAllHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException('Offline test forbids HTTP.');
  }
}

ComicSimple _sampleComic(int id) => ComicSimple(
  id: id,
  title: '亮度测试 $id',
  cover: 'wnacg-download://cover-$id',
  favouriteId: 0,
);

ComicPagesResult _samplePages() => ComicPagesResult(
  pages: const <ComicPage>[
    ComicPage(caption: 'Page 1', url: 'wnacg-download://page-1'),
    ComicPage(caption: 'Page 2', url: 'wnacg-download://page-2'),
  ],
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
  const tabKeys = <String>[
    'reader_setting_tab_layout',
    'reader_setting_tab_display',
    'reader_setting_tab_controls',
  ];
  for (var i = 0; i < tabKeys.length; i++) {
    final listView = find.descendant(
      of: find.byType(ListView),
      matching: find.byType(Scrollable),
    );
    try {
      await tester.scrollUntilVisible(
        target,
        180,
        scrollable: listView.last,
        maxScrolls: 20,
      );
      await tester.pumpAndSettle();
      return;
    } catch (_) {
      if (i + 1 < tabKeys.length) {
        final nextTab = find.byKey(ValueKey<String>(tabKeys[i + 1]));
        if (nextTab.evaluate().isNotEmpty) {
          await tester.tap(nextTab);
          await tester.pumpAndSettle();
        }
      }
    }
  }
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
      final dir = await Directory.systemTemp.createTemp('wnacg_color_filter_');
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

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodsChannel, null);
  });

  group('Reader color filter matrix composition and persistence', () {
    test('returns null when all filters are off', () {
      expect(
        buildReaderPageColorMatrix(
          grayscale: false,
          invert: false,
          warm: false,
        ),
        isNull,
      );
      expect(
        resolveReaderPageColorFilter(
          grayscale: false,
          invert: false,
          warm: false,
        ),
        isNull,
      );
    });

    test('composes grayscale, invert, and warm into a single 4x5 matrix', () {
      final gray = buildReaderPageColorMatrix(
        grayscale: true,
        invert: false,
        warm: false,
      )!;
      expect(gray.length, 20);
      expect(gray[0], closeTo(0.2126, 1e-6));
      expect(gray[1], closeTo(0.7152, 1e-6));
      expect(gray[2], closeTo(0.0722, 1e-6));

      final grayInvert = buildReaderPageColorMatrix(
        grayscale: true,
        invert: true,
        warm: false,
      )!;
      expect(grayInvert[0], closeTo(-0.2126, 1e-6));
      expect(grayInvert[4], closeTo(255.0, 1e-6));

      final warm = buildReaderPageColorMatrix(
        grayscale: false,
        invert: false,
        warm: true,
        warmStrength: 0.5,
      )!;
      expect(warm[0], closeTo(1.0, 1e-6));
      expect(warm[6], lessThan(1.0));
      expect(warm[12], lessThan(warm[6]));
    });

    test('persists brightness and filter flags across re-init', () async {
      await setupFreshStorage();
      try {
        await setReaderCustomBrightnessEnabled(true);
        await commitReaderCustomBrightness(0.45);
        await setReaderFilterGrayscale(true);
        await setReaderFilterInvert(true);
        await setReaderFilterWarm(true);

        readerCustomBrightnessEnabledNotifier.value = false;
        readerCustomBrightnessNotifier.value = 0.9;
        readerFilterGrayscaleNotifier.value = false;
        readerFilterInvertNotifier.value = false;
        readerFilterWarmNotifier.value = false;

        await initReaderColorFilter();
        expect(readerCustomBrightnessEnabled, isTrue);
        expect(readerCustomBrightness, closeTo(0.45, 1e-6));
        expect(readerFilterGrayscale, isTrue);
        expect(readerFilterInvert, isTrue);
        expect(readerFilterWarm, isTrue);

        // Existing dim overlay remains compatible and independent.
        await setReaderDimOverlayEnabled(true);
        await initReaderDimOverlay();
        expect(readerDimOverlayEnabled, isTrue);
      } finally {
        await teardownStorage();
      }
    });

    test(
      'resolveReaderPageCustomColorFilter handles disabled, zero alpha, and all 6 blend modes',
      () {
        expect(
          resolveReaderPageCustomColorFilter(
            enabled: false,
            r: 255,
            g: 200,
            b: 120,
            a: 80,
            blendMode: ReaderCustomColorBlendMode.multiply,
          ),
          isNull,
        );
        expect(
          resolveReaderPageCustomColorFilter(
            enabled: true,
            r: 255,
            g: 200,
            b: 120,
            a: 0,
            blendMode: ReaderCustomColorBlendMode.srcOver,
          ),
          isNull,
        );

        for (final mode in ReaderCustomColorBlendMode.values) {
          final filter = resolveReaderPageCustomColorFilter(
            enabled: true,
            r: 255,
            g: 210,
            b: 150,
            a: 64,
            blendMode: mode,
          );
          expect(
            filter,
            equals(
              ColorFilter.mode(
                const Color.fromARGB(64, 255, 210, 150),
                mode.blendMode,
              ),
            ),
          );
        }
      },
    );

    test(
      'persists custom RGBA filter, clamps corrupt values, and resets cleanly',
      () async {
        await setupFreshStorage();
        try {
          await setReaderFilterCustomEnabled(true);
          await commitReaderFilterCustomRgba(r: 120, g: 80, b: 40, a: 96);
          await setReaderFilterCustomBlendMode(
            ReaderCustomColorBlendMode.overlay,
          );

          readerFilterCustomEnabledNotifier.value = false;
          readerFilterCustomRedNotifier.value = 0;
          readerFilterCustomGreenNotifier.value = 0;
          readerFilterCustomBlueNotifier.value = 0;
          readerFilterCustomAlphaNotifier.value = 0;
          readerFilterCustomBlendModeNotifier.value =
              ReaderCustomColorBlendMode.srcOver;

          await initReaderColorFilter();
          expect(readerFilterCustomEnabled, isTrue);
          expect(readerFilterCustomRed, 120);
          expect(readerFilterCustomGreen, 80);
          expect(readerFilterCustomBlue, 40);
          expect(readerFilterCustomAlpha, 96);
          expect(
            readerFilterCustomBlendMode,
            ReaderCustomColorBlendMode.overlay,
          );
          expect(hasActiveReaderColorFilter, isTrue);

          // Corrupt / out-of-range stored values clamp safely or fall back.
          await methods.saveProperty(
            k: readerFilterCustomRedProperty,
            v: '999',
          );
          await methods.saveProperty(
            k: readerFilterCustomGreenProperty,
            v: '-20',
          );
          await methods.saveProperty(
            k: readerFilterCustomBlueProperty,
            v: 'corrupt',
          );
          await methods.saveProperty(
            k: readerFilterCustomAlphaProperty,
            v: '300',
          );
          await methods.saveProperty(
            k: readerFilterCustomBlendModeProperty,
            v: 'invalidMode',
          );

          await initReaderColorFilter();
          expect(readerFilterCustomRed, 255);
          expect(readerFilterCustomGreen, 0);
          expect(readerFilterCustomBlue, readerFilterCustomBlueDefault);
          expect(readerFilterCustomAlpha, 255);
          expect(
            readerFilterCustomBlendMode,
            ReaderCustomColorBlendMode.srcOver,
          );

          // Reset custom RGBA restores defaults.
          await resetReaderFilterCustomRgba();
          expect(readerFilterCustomRed, readerFilterCustomRedDefault);
          expect(readerFilterCustomGreen, readerFilterCustomGreenDefault);
          expect(readerFilterCustomBlue, readerFilterCustomBlueDefault);
          expect(readerFilterCustomAlpha, readerFilterCustomAlphaDefault);
          expect(
            readerFilterCustomBlendMode,
            readerFilterCustomBlendModeDefault,
          );

          // resetReaderColorFilters disables custom filter too.
          await resetReaderColorFilters();
          expect(readerFilterCustomEnabled, isFalse);
          expect(hasActiveReaderColorFilter, isFalse);
          expect(resolveReaderPageCustomColorFilter(), isNull);
        } finally {
          await teardownStorage();
        }
      },
    );
  });

  group('Android brightness lifecycle and UI controls', () {
    testWidgets(
      'applies brightness on Android, resets on background and dispose, and reapplies on resume',
      (tester) async {
        await setupFreshStorage(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          final calls = <MethodCall>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(methodsChannel, (call) async {
                calls.add(call);
                return null;
              });

          await tester.runAsync(() async {
            await setReaderCustomBrightnessEnabled(true);
            await commitReaderCustomBrightness(0.45);
          });

          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(801),
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          expect(
            calls.where((c) => c.method == 'setScreenBrightness'),
            isNotEmpty,
          );
          expect(
            (calls.lastWhere((c) => c.method == 'setScreenBrightness').arguments
                as Map)['brightness'],
            closeTo(0.45, 1e-6),
          );

          // Backgrounding resets brightness to system default.
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump();
          expect(
            calls.where((c) => c.method == 'resetScreenBrightness').length,
            1,
          );

          // Resuming reapplies saved brightness.
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          expect(
            calls.where((c) => c.method == 'setScreenBrightness').length,
            greaterThanOrEqualTo(2),
          );

          // Compact brightness quick-adjust button exists in Android bottom bar.
          expect(
            find.byKey(
              const ValueKey<String>('reader_bottom_brightness_button'),
            ),
            findsOneWidget,
          );

          // Leaving reader resets brightness.
          await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
          await tester.pumpAndSettle();
          expect(
            calls.where((c) => c.method == 'resetScreenBrightness').length,
            2,
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      'filter chips in _SettingPanel allow combining grayscale + invert and resetting to 原色',
      (tester) async {
        await setupFreshStorage(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(methodsChannel, (call) async => null);
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(802),
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          await tester.tap(find.byTooltip('更多'));
          await tester.pumpAndSettle();

          final grayscaleChip = find.byKey(
            const ValueKey<String>('reader_color_filter_grayscale'),
          );
          await _scrollSettingsUntilVisible(tester, grayscaleChip);

          await tester.tap(grayscaleChip);
          await _flushIo(tester);
          await tester.pumpAndSettle();

          await tester.tap(
            find.byKey(const ValueKey<String>('reader_color_filter_invert')),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          expect(readerFilterGrayscale, isTrue);
          expect(readerFilterInvert, isTrue);
          expect(resolveReaderPageColorFilter(), isNotNull);

          await tester.tap(
            find.byKey(const ValueKey<String>('reader_color_filter_none')),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          expect(hasActiveReaderColorFilter, isFalse);
          expect(resolveReaderPageColorFilter(), isNull);
        } finally {
          debugDefaultTargetPlatformOverride = null;
          await teardownStorage(tester);
        }
      },
    );

    testWidgets(
      'custom RGBA card in Display tab updates filter, blend mode, resets, and keeps reader chrome untinted',
      (tester) async {
        await setupFreshStorage(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(methodsChannel, (call) async => null);
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: _sampleComic(803),
                fullScreenOnInit: false,
                loadResult: () async => _samplePages(),
              ),
            ),
          );
          await _flushIo(tester);
          await tester.pumpAndSettle();

          await tester.tap(find.byTooltip('更多'));
          await tester.pumpAndSettle();

          final customSwitch = find.byKey(
            const ValueKey<String>(
              'reader_setting_custom_color_filter_enabled',
            ),
          );
          await _scrollSettingsUntilVisible(tester, customSwitch);
          await tester.tap(customSwitch);
          await _flushIo(tester);
          await tester.pumpAndSettle();

          expect(readerFilterCustomEnabled, isTrue);
          expect(
            find.byKey(
              const ValueKey<String>('reader_setting_custom_color_filter_card'),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('reader_custom_color_filter_r')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('reader_custom_color_filter_g')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('reader_custom_color_filter_b')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('reader_custom_color_filter_a')),
            findsOneWidget,
          );

          final multiplyChip = find.byKey(
            const ValueKey<String>('reader_custom_color_blend_multiply'),
          );
          await _scrollSettingsUntilVisible(tester, multiplyChip);
          await tester.tap(multiplyChip);
          await _flushIo(tester);
          await tester.pumpAndSettle();

          expect(
            readerFilterCustomBlendMode,
            ReaderCustomColorBlendMode.multiply,
          );
          expect(resolveReaderPageCustomColorFilter(), isNotNull);

          // Reader chrome (AppBar / bottom bar) must remain untinted (no ColorFiltered ancestor).
          expect(
            find.ancestor(
              of: find.byType(AppBar),
              matching: find.byType(ColorFiltered),
            ),
            findsNothing,
          );
          expect(
            find.ancestor(
              of: find.byKey(const ValueKey<String>('reader_bottom_bar')),
              matching: find.byType(ColorFiltered),
            ),
            findsNothing,
          );

          final resetBtn = find.byKey(
            const ValueKey<String>('reader_custom_color_filter_reset'),
          );
          await _scrollSettingsUntilVisible(tester, resetBtn);
          await tester.tap(resetBtn);
          await _flushIo(tester);
          await tester.pumpAndSettle();

          expect(
            readerFilterCustomBlendMode,
            ReaderCustomColorBlendMode.srcOver,
          );
          expect(readerFilterCustomRed, readerFilterCustomRedDefault);
        } finally {
          debugDefaultTargetPlatformOverride = null;
          await teardownStorage(tester);
        }
      },
    );
  });
}
