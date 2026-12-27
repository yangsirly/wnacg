import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/android_display_mode.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/versions.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/screens/settings_screen.dart';

import '../integration_test/android_motion_profile_test.dart'
    show DemandDrivenVsyncGate, runOfflineMotionProfileSuite;
import '../tool/motion_metrics.dart';

void main() {
  group('motion_metrics frame budget calculations', () {
    test('computes exact refresh-rate budgets for 60/90/120/144 Hz', () {
      expect(frameBudgetMsForRefreshRate(60), closeTo(16.67, 0.01));
      expect(frameBudgetMsForRefreshRate(90), closeTo(11.11, 0.01));
      expect(frameBudgetMsForRefreshRate(120), closeTo(8.33, 0.01));
      expect(frameBudgetMsForRefreshRate(144), closeTo(6.94, 0.01));
      expect(frameBudgetMsForRefreshRate(0), closeTo(16.67, 0.01));
      expect(frameBudgetMsForRefreshRate(double.nan), closeTo(16.67, 0.01));
    });

    test('summarizes P50/P95/P99 and over-budget frames at 120 Hz', () {
      final samples = <FrameSample>[
        for (var i = 1; i <= 100; i++)
          FrameSample(
            buildUs:
                i *
                100, // 0.1 ms .. 10.0 ms (>8.333ms for i=84..100 -> 17 frames)
            rasterUs: i <= 95
                ? 4000
                : 9000, // >8.333ms for i=96..100 -> 5 frames
            totalSpanUs: i * 150,
            vsyncOverheadUs: 200,
            refreshRateHz: 120,
          ),
      ];

      final summary = summarizeMotionScenario(
        name: 'scroll_120hz',
        samples: samples,
        fallbackRefreshRateHz: 120,
      );

      expect(summary.frameCount, 100);
      expect(summary.refreshRateHz, 120.0);
      expect(summary.budgetMs, closeTo(8.333, 0.005));
      expect(summary.uiP50Ms, closeTo(5.0, 0.001));
      expect(summary.uiP95Ms, closeTo(9.5, 0.001));
      expect(summary.uiP99Ms, closeTo(9.9, 0.001));
      expect(summary.rasterP50Ms, closeTo(4.0, 0.001));
      expect(summary.rasterP95Ms, closeTo(4.0, 0.001));
      expect(summary.rasterP99Ms, closeTo(9.0, 0.001));
      expect(summary.uiOverBudgetCount, 17);
      expect(summary.rasterOverBudgetCount, 5);
      expect(summary.eitherOverBudgetCount, 17);
      expect(summary.eitherOverBudgetRate, closeTo(0.17, 0.0001));
    });

    test('evaluates dynamic refresh-rate changes per frame', () {
      final samples = <FrameSample>[
        // 10 ms build: within 60 Hz (16.67 ms), over 144 Hz (6.94 ms).
        const FrameSample(
          buildUs: 10000,
          rasterUs: 3000,
          totalSpanUs: 13000,
          vsyncOverheadUs: 100,
          refreshRateHz: 60,
        ),
        const FrameSample(
          buildUs: 10000,
          rasterUs: 3000,
          totalSpanUs: 13000,
          vsyncOverheadUs: 100,
          refreshRateHz: 144,
        ),
      ];

      final summary = summarizeMotionScenario(
        name: 'dynamic_hz',
        samples: samples,
        fallbackRefreshRateHz: 60,
      );

      expect(summary.minRefreshRateHz, 60);
      expect(summary.maxRefreshRateHz, 144);
      expect(summary.uiOverBudgetCount, 1);
      expect(summary.rasterOverBudgetCount, 0);
      expect(summary.eitherOverBudgetCount, 1);
    });

    test('handles empty samples cleanly for idle scenarios', () {
      final summary = summarizeMotionScenario(
        name: 'idle',
        samples: const <FrameSample>[],
        fallbackRefreshRateHz: 90,
      );

      expect(summary.frameCount, 0);
      expect(summary.refreshRateHz, 90);
      expect(summary.budgetMs, closeTo(11.11, 0.01));
      expect(summary.eitherOverBudgetCount, 0);
      expect(summary.activeVsyncDeltaCount, 0);
      expect(summary.measuredVsyncHz, 0);
    });

    test(
      'measures real vsync cadence and exposes 60 Hz throttling illusion on 120 Hz display',
      () {
        // True 120 Hz cadence (8333 us spacing) with one >100 ms pause between gestures.
        final real120Samples = <FrameSample>[
          for (var i = 0; i < 10; i++)
            FrameSample(
              buildUs: 800,
              rasterUs: 2000,
              totalSpanUs: 4000,
              vsyncOverheadUs: 900,
              vsyncStartUs: 1000000 + i * 8333,
              refreshRateHz: 120,
            ),
          // 300 ms idle pause (> 100 ms threshold, excluded from active cadence deltas)
          for (var i = 0; i < 10; i++)
            FrameSample(
              buildUs: 900,
              rasterUs: 2100,
              totalSpanUs: 4200,
              vsyncOverheadUs: 1100,
              vsyncStartUs: 1400000 + i * 8333,
              refreshRateHz: 120,
            ),
        ];
        final real120 = summarizeMotionScenario(
          name: 'real_120hz',
          samples: real120Samples,
          fallbackRefreshRateHz: 120,
        );
        expect(
          real120.activeVsyncDeltaCount,
          18,
        ); // 9 + 9 active deltas; 1 pause excluded
        expect(real120.vsyncIntervalP50Ms, closeTo(8.333, 0.01));
        expect(real120.measuredVsyncHz, closeTo(120.0, 0.2));
        expect(real120.vsyncOverheadP50Ms, closeTo(0.9, 0.2));
        final vsyncJson = real120.toJson()['vsync'] as Map<String, Object>;
        expect(vsyncJson['activeDeltaCount'], 18);
        expect(vsyncJson['measuredHz'], closeTo(120.0, 0.2));

        // Display reports 120 Hz, but frames actually arrive at 16.67 ms (60 Hz illusion).
        final throttledSamples = <FrameSample>[
          for (var i = 0; i < 10; i++)
            FrameSample(
              buildUs: 800,
              rasterUs: 2000,
              totalSpanUs: 4000,
              vsyncOverheadUs: 500,
              vsyncStartUs: 2000000 + i * 16667,
              refreshRateHz: 120,
            ),
        ];
        final throttled = summarizeMotionScenario(
          name: 'throttled_60hz_on_120hz',
          samples: throttledSamples,
          fallbackRefreshRateHz: 120,
        );
        expect(throttled.refreshRateHz, 120.0);
        expect(throttled.measuredVsyncHz, closeTo(60.0, 0.2));
      },
    );

    test(
      'DemandDrivenVsyncGate passes active frames and suppresses idle spin frames',
      () {
        final gate = DemandDrivenVsyncGate();

        // Active animation frame requested by Flutter scheduler -> stays fullyLive.
        expect(
          gate.onScheduleFrame(),
          LiveTestWidgetsFlutterBindingFramePolicy.fullyLive,
        );
        expect(
          gate.onBeginFrame(hasScheduledFrame: true),
          LiveTestWidgetsFlutterBindingFramePolicy.fullyLive,
        );
        expect(gate.onDrawFrame(), isNull);

        // Next vsync arrives with no framework request -> skip and halt idle spin via benchmark.
        expect(
          gate.onBeginFrame(hasScheduledFrame: false),
          LiveTestWidgetsFlutterBindingFramePolicy.onlyPumps,
        );
        expect(
          gate.onDrawFrame(),
          LiveTestWidgetsFlutterBindingFramePolicy.benchmark,
        );

        // Subsequent gesture schedules a real frame -> immediately resumes fullyLive.
        expect(
          gate.onScheduleFrame(),
          LiveTestWidgetsFlutterBindingFramePolicy.fullyLive,
        );
        expect(
          gate.onBeginFrame(hasScheduledFrame: false),
          LiveTestWidgetsFlutterBindingFramePolicy.fullyLive,
        );
        expect(gate.onDrawFrame(), isNull);
      },
    );

    test(
      'tracks canonical 7 Android motion scenarios including reader_press_zoom',
      () {
        expect(
          kAndroidMotionScenarioNames,
          equals(const <String>[
            'route_transition',
            'list_scroll',
            'reader_page_turn_gallery',
            'reader_toolbar_toggle',
            'reader_press_zoom',
            'reader_zoom_webtoon',
            'idle_stability',
          ]),
        );
        expect(
          missingAndroidMotionScenarios(kAndroidMotionScenarioNames),
          isEmpty,
        );
        expect(
          missingAndroidMotionScenarios(const <String>[
            'route_transition',
            'list_scroll',
          ]),
          equals(const <String>[
            'reader_page_turn_gallery',
            'reader_toolbar_toggle',
            'reader_press_zoom',
            'reader_zoom_webtoon',
            'idle_stability',
          ]),
        );
      },
    );

    test(
      'measures press-zoom hold/drag/restore 120 Hz cadence while excluding 300 ms hold gap',
      () {
        // Touch-down frame, then 300 ms hold gap (>100 ms, excluded), then 120 Hz zoom-in + drag + restore.
        final pressZoomSamples = <FrameSample>[
          const FrameSample(
            buildUs: 700,
            rasterUs: 1800,
            totalSpanUs: 3200,
            vsyncOverheadUs: 500,
            vsyncStartUs: 1000000,
            refreshRateHz: 120,
          ),
          for (var i = 0; i < 40; i++)
            FrameSample(
              buildUs: 900,
              rasterUs: 2200,
              totalSpanUs: 4100,
              vsyncOverheadUs: 800,
              vsyncStartUs: 1310000 + i * 8333,
              refreshRateHz: 120,
            ),
        ];
        final summary = summarizeMotionScenario(
          name: 'reader_press_zoom',
          samples: pressZoomSamples,
          fallbackRefreshRateHz: 120,
        );
        expect(summary.frameCount, 41);
        expect(summary.activeVsyncDeltaCount, 39);
        expect(summary.measuredVsyncHz, closeTo(120.0, 0.2));
        expect(summary.eitherOverBudgetCount, 0);
      },
    );

    test(
      'generateSyntheticPng is deterministic and starts with PNG signature',
      () {
        final a = generateSyntheticPng(7, 32, 48);
        final b = generateSyntheticPng(7, 32, 48);
        expect(a, equals(b));
        expect(
          a.sublist(0, 8),
          equals(const [137, 80, 78, 71, 13, 10, 26, 10]),
        );
      },
    );
  });

  group('MotionAwarePageTransitionsBuilder & theme transitions', () {
    testWidgets(
      'applies FadeUpwards transition normally on Android and skips motion when disableAnimations is true',
      (tester) async {
        Future<void> pumpAndPush({required bool disableAnimations}) async {
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(disableAnimations: disableAnimations),
              child: MaterialApp(
                key: UniqueKey(),
                theme: lightTheme!.copyWith(platform: TargetPlatform.android),
                home: Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const Scaffold(
                              body: Center(child: Text('SecondPage')),
                            ),
                          ),
                        );
                      },
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
            ),
          );

          await tester.tap(find.text('Open'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
        }

        // Normal animations enabled: FadeUpwards builds SlideTransition + FadeTransition.
        await pumpAndPush(disableAnimations: false);
        expect(find.text('SecondPage'), findsOneWidget);
        expect(
          find.ancestor(
            of: find.text('SecondPage'),
            matching: find.byType(SlideTransition),
          ),
          findsOneWidget,
        );
        expect(
          find.ancestor(
            of: find.text('SecondPage'),
            matching: find.byType(FadeTransition),
          ),
          findsOneWidget,
        );

        // Reduced animations enabled: transition skips Slide/Fade layers completely.
        await pumpAndPush(disableAnimations: true);
        expect(find.text('SecondPage'), findsOneWidget);
        expect(
          find.ancestor(
            of: find.text('SecondPage'),
            matching: find.byType(SlideTransition),
          ),
          findsNothing,
        );
        expect(
          find.ancestor(
            of: find.text('SecondPage'),
            matching: find.byType(FadeTransition),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'skips Cupertino delegatedTransition parallax when disableAnimations is true',
      (tester) async {
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: MaterialApp(
              theme: lightTheme!.copyWith(platform: TargetPlatform.iOS),
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const Scaffold(
                            body: Center(child: Text('CupertinoTarget')),
                          ),
                        ),
                      );
                    },
                    child: const Text('OpenIOS'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OpenIOS'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('CupertinoTarget'), findsOneWidget);
        expect(find.byType(CupertinoPageTransition), findsNothing);
      },
    );

    test(
      'pink, dark, origin, and neutral themes all share appPageTransitionsTheme',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'wnacg_theme_motion_',
        );
        try {
          await initStorage(root: tempDir.path);
          await methods.saveProperty(k: 'theme.light', v: 'origin');
          await methods.saveProperty(k: 'theme.dark', v: 'dark');
          await initTheme();

          expect(lightTheme, isNotNull);
          expect(
            lightTheme!.pageTransitionsTheme,
            equals(appPageTransitionsTheme),
          );
          expect(darkTheme, isNotNull);
          expect(
            darkTheme!.pageTransitionsTheme,
            equals(appPageTransitionsTheme),
          );

          await methods.saveProperty(k: 'theme.light', v: '');
          await methods.saveProperty(k: 'theme.dark', v: '');
          await initTheme();
          expect(
            lightTheme!.pageTransitionsTheme,
            equals(appPageTransitionsTheme),
          );
          expect(
            darkTheme!.pageTransitionsTheme,
            equals(appPageTransitionsTheme),
          );

          // Restore defaults for any subsequent tests in the same process.
          await methods.saveProperty(k: 'theme.light', v: 'pink');
          await methods.saveProperty(k: 'theme.dark', v: 'dark');
          await initTheme();
        } finally {
          await closeStorage();
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );
  });

  group('SettingsScreen route transition pacing & accessibility', () {
    Directory? tempRoot;

    setUpAll(() async {
      tempRoot = await Directory.systemTemp.createTemp(
        'wnacg_settings_motion_',
      );
      await initStorage(root: tempRoot!.path);
      resetLoginStateForTest();
      await initVersion();
      await initTheme();
      await initHost();
      await initContentConvert();
      await initNoReaderAnime();
      await initVolumeController();
      await initFullScreenPageNumber();
      await initShowViewedMark();
      await initAppOrientation();
      await initViewLogClean();
      await initAutoCleanConfig();
    });

    tearDown(() {
      resetAndroidDisplayModeForTest();
    });

    tearDownAll(() async {
      resetLoginStateForTest();
      await closeStorage();
      final dir = tempRoot;
      tempRoot = null;
      if (dir != null && await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    testWidgets(
      'paces initial list inflation on animated push, preserves display-mode entry, and avoids pop rebuilds',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2376);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        resetAndroidDisplayModeForTest(
          hooks: AndroidDisplayModePlatformHooks(
            isAndroid: () => true,
            getAndroidVersion: () => 36,
            loadProperty: (_) async => 'auto',
            saveProperty: (_, _) async {},
            setAndroidMode: (_) async => const {
              'sdkInt': 36,
              'supportedHz': [60, 90, 120],
              'currentHz': 120.0,
              'appliedStrategy': 'hint_high',
              'appliedHz': 120.0,
              'requestedMode': 'auto',
            },
            loadAndroidDisplayState: () async => const {},
            loadAndroidModes: () async => const [],
          ),
        );
        await initAndroidDisplayMode();
        await waitForAndroidDisplayModeSyncForTest();

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme!.copyWith(platform: TargetPlatform.android),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const SettingsScreen(),
                      ),
                    );
                  },
                  child: const Text('OpenSettings'),
                ),
              ),
            ),
          ),
        );

        // Push SettingsScreen normally (animations enabled).
        await tester.tap(find.text('OpenSettings'));
        await tester.pump();
        expect(
          find.byType(SettingsScreen, skipOffstage: false),
          findsOneWidget,
        );
        expect(find.byType(PopScope, skipOffstage: false), findsNothing);
        // The categorized hub keeps initial inflation bounded to the 7
        // top-level hub tiles in SettingsScreen.
        expect(
          find.byType(ListTile, skipOffstage: false).evaluate().length,
          lessThanOrEqualTo(7),
        );

        await tester.pumpAndSettle();
        expect(find.byKey(settingsCategoryAccountKey), findsOneWidget);
        expect(find.byKey(settingsCategoryAppearanceKey), findsOneWidget);
        expect(find.byKey(settingsCategoryAboutKey), findsOneWidget);

        // Display mode lives under 外观与显示; verify the entry remains reachable and tappable.
        await tester.tap(find.byKey(settingsCategoryAppearanceKey));
        await tester.pumpAndSettle();
        final displayModeTile = find.widgetWithText(ListTile, '屏幕刷新率(安卓)');
        final categoryScrollable = find.descendant(
          of: find.byType(SettingsCategoryScreen),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          displayModeTile,
          200,
          scrollable: categoryScrollable,
        );
        await tester.ensureVisible(displayModeTile);
        await tester.pumpAndSettle();
        expect(displayModeTile, findsOneWidget);
        expect(displayModeTile.hitTestable(), findsOneWidget);
        expect(tester.widget<ListTile>(displayModeTile).onTap, isNotNull);

        Navigator.of(tester.element(find.byType(SettingsCategoryScreen))).pop();
        await tester.pumpAndSettle();

        // Popping SettingsScreen must not rebuild SettingsScreen itself (no ModalRoute.of dependency).
        var settingsRebuildsDuringPop = 0;
        final prevCallback = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
          if (element.widget is SettingsScreen) {
            settingsRebuildsDuringPop++;
          }
        };
        try {
          Navigator.of(tester.element(find.byType(SettingsScreen))).pop();
          await tester.pumpAndSettle();
        } finally {
          debugOnRebuildDirtyWidget = prevCallback;
        }
        expect(settingsRebuildsDuringPop, 0);
        expect(find.byType(SettingsScreen), findsNothing);
      },
    );

    testWidgets(
      'mounts SettingsScreen immediately on Frame 0 when disableAnimations is true or mounted as first route',
      (tester) async {
        // 1. Direct mount as first route (e.g., widget tests) -> immediate inflation.
        await tester.pumpWidget(
          MaterialApp(theme: lightTheme, home: const SettingsScreen()),
        );
        expect(find.text('账号与同步'), findsOneWidget);
        expect(find.text('关于与许可'), findsOneWidget);

        // 2. Pushed route with MediaQuery.disableAnimations == true -> immediate inflation.
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: MaterialApp(
              key: UniqueKey(),
              theme: lightTheme!.copyWith(platform: TargetPlatform.android),
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const SettingsScreen(),
                        ),
                      );
                    },
                    child: const Text('OpenReduced'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('OpenReduced'));
        await tester.pump();
        expect(find.text('账号与同步', skipOffstage: false), findsOneWidget);
        expect(find.text('关于与许可', skipOffstage: false), findsOneWidget);
      },
    );
  });

  group('Android motion profile harness (offline host verification)', () {
    testWidgets(
      'executes all 7 real-widget synthetic scenarios offline from HomeScreen without claiming device timings',
      (tester) async {
        final report = await runOfflineMotionProfileSuite(tester);
        expect(report['schemaVersion'], 2);
        expect(report['offlineVerified'], isTrue);
        expect(report['isAndroidProfile'], isFalse);
        expect(report['measuredOnRealEngine'], isFalse);
        expect(report['validForAndroidAcceptance'], isFalse);
        expect(report['frameTimingsCaptured'], isA<bool>());
        expect(report['framePolicy'], isA<String>());

        final scenarios = (report['scenarios'] as List<Object?>)
            .cast<Map<String, Object?>>();
        final names = scenarios.map((s) => s['name']).toList();
        expect(names, equals(kAndroidMotionScenarioNames));
        expect(missingAndroidMotionScenarios(names.cast<String>()), isEmpty);

        final byName = <String, Map<String, Object?>>{
          for (final item in scenarios) item['name'] as String: item,
        };

        final routeDetails =
            byName['route_transition']!['details'] as Map<String, Object?>;
        expect(routeDetails['sourceScreen'], 'HomeScreen');
        expect(routeDetails['roundTrips'], 3);

        final listDetails =
            byName['list_scroll']!['details'] as Map<String, Object?>;
        expect(listDetails['tab'], 'updates');
        expect(
          (listDetails['deepOffset'] as num),
          greaterThan(listDetails['startOffset'] as num),
        );

        final galleryDetails =
            byName['reader_page_turn_gallery']!['details']
                as Map<String, Object?>;
        expect(galleryDetails['turns'], 5);

        final toolbarDetails =
            byName['reader_toolbar_toggle']!['details'] as Map<String, Object?>;
        expect(toolbarDetails['togglePairs'], 3);

        final pressZoomDetails =
            byName['reader_press_zoom']!['details'] as Map<String, Object?>;
        expect(pressZoomDetails['readerType'], 'gallery');
        expect(pressZoomDetails['cycles'], 2);
        expect(pressZoomDetails['dragSteps'], 76);
        expect(pressZoomDetails['peakScale'] as num, closeTo(2.0, 0.05));
        expect(pressZoomDetails['maxDragDistancePx'] as num, greaterThan(20));
        expect(pressZoomDetails['restoredToIdentity'], isTrue);

        for (final item in scenarios) {
          final vsync = item['vsync'] as Map<String, Object?>?;
          expect(vsync, isNotNull);
          expect(
            vsync!.keys,
            containsAll(const [
              'activeDeltaCount',
              'intervalP50Ms',
              'measuredHz',
            ]),
          );
        }
      },
    );

    testWidgets(
      'executes all 7 scenarios cleanly under portrait Android phone viewport (1080x2376 @ 3.0x)',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2376);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final report = await runOfflineMotionProfileSuite(tester);
        expect(report['offlineVerified'], isTrue);
        expect(report['measuredOnRealEngine'], isFalse);
        expect(report['validForAndroidAcceptance'], isFalse);

        final scenarios = (report['scenarios'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(
          scenarios.map((s) => s['name']).toList(),
          equals(kAndroidMotionScenarioNames),
        );
        final pressZoom =
            scenarios.firstWhere(
                  (s) => s['name'] == 'reader_press_zoom',
                )['details']
                as Map<String, Object?>;
        expect(pressZoom['peakScale'] as num, closeTo(2.0, 0.05));
        expect(pressZoom['maxDragDistancePx'] as num, greaterThan(20));
        expect(pressZoom['restoredToIdentity'], isTrue);
      },
    );
  });
}
