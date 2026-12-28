import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/methods.dart';
import 'package:wnacg/configs/android_display_mode.dart';
import 'package:wnacg/configs/android_version.dart';
import 'package:wnacg/configs/app_orientation.dart';
import 'package:wnacg/configs/auto_clean.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/full_screen_page_number.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/show_viewed_mark.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/configs/view_log_clean.dart';
import 'package:wnacg/configs/volume_controller.dart';
import 'package:wnacg/screens/settings_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    resetAndroidDisplayModeForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('methods'), null);
  });

  group('MethodChannel wire contract (methods.dart)', () {
    test(
      'loadAndroidModes, loadAndroidDisplayState, and setAndroidMode parse responses safely',
      () async {
        final calls = <MethodCall>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(const MethodChannel('methods'), (
              MethodCall call,
            ) async {
              calls.add(call);
              switch (call.method) {
                case 'androidGetModes':
                  return ['hz:60', 'hz:90', 'hz:120', 'hz:144'];
                case 'androidGetDisplayState':
                  return {
                    'sdkInt': 36,
                    'supportedHz': [60, 90, 120, 144],
                    'currentHz': 120.0,
                    'width': 1080,
                    'height': 2400,
                    'powerSave': false,
                    'reducedMotion': false,
                    'arrSupported': true,
                    'appliedStrategy': 'arr_auto',
                    'appliedHz': null,
                    'requestedMode': 'auto',
                  };
                case 'androidSetMode':
                  return {
                    'sdkInt': 36,
                    'supportedHz': [60, 90, 120, 144],
                    'appliedStrategy': 'manual_hz',
                    'appliedHz': 120.0,
                    'requestedMode': call.arguments['mode'],
                  };
              }
              return null;
            });

        final modes = await methods.loadAndroidModes();
        expect(modes, ['hz:60', 'hz:90', 'hz:120', 'hz:144']);

        final state = await methods.loadAndroidDisplayState();
        expect(state['sdkInt'], 36);
        expect(state['supportedHz'], [60, 90, 120, 144]);
        expect(state['arrSupported'], isTrue);

        final applied = await methods.setAndroidMode('hz:120');
        expect(applied['appliedStrategy'], 'manual_hz');
        expect(applied['appliedHz'], 120.0);
        expect(applied['requestedMode'], 'hz:120');

        expect(calls.map((c) => c.method).toList(), [
          'androidGetModes',
          'androidGetDisplayState',
          'androidSetMode',
        ]);
      },
    );

    test(
      'setAndroidMode and loadAndroidDisplayState tolerate null native replies',
      () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('methods'),
              (MethodCall call) async => null,
            );

        expect(await methods.loadAndroidModes(), isEmpty);
        expect(await methods.loadAndroidDisplayState(), isEmpty);
        expect(await methods.setAndroidMode('auto'), isEmpty);
      },
    );
  });

  group('Preference parsing & legacy settings compatibility', () {
    test(
      'defaults empty string to smart auto and parses system/high/manual Hz',
      () {
        expect(
          parseAndroidDisplayMode(''),
          const AndroidDisplayModeSelection.auto(),
        );
        expect(
          parseAndroidDisplayMode('auto'),
          const AndroidDisplayModeSelection.auto(),
        );
        expect(
          parseAndroidDisplayMode('system'),
          const AndroidDisplayModeSelection.system(),
        );
        expect(
          parseAndroidDisplayMode('high'),
          const AndroidDisplayModeSelection.high(),
        );
        expect(
          parseAndroidDisplayMode('hz:60'),
          const AndroidDisplayModeSelection.manualHz(60),
        );
        expect(
          parseAndroidDisplayMode('hz:90'),
          const AndroidDisplayModeSelection.manualHz(90),
        );
        expect(
          parseAndroidDisplayMode('hz:120'),
          const AndroidDisplayModeSelection.manualHz(120),
        );
        expect(
          parseAndroidDisplayMode('hz:144'),
          const AndroidDisplayModeSelection.manualHz(144),
        );
      },
    );

    test('parses legacy Display.Mode.toString() without exposing raw format', () {
      const legacy120 =
          '{id=2, width=1080, height=2400, fps=120.00001, alternativeRefreshRates=[60.0, 90.0]}';
      const legacy90 = '{id=1, width=1080, height=2340, fps=89.94}';
      const legacy144 =
          '{id=5, width=1440, height=3200, fps=144.00002, vsync=144.0, supportedHdrTypes=[2]}';

      final p120 = parseAndroidDisplayMode(legacy120);
      expect(p120.kind, AndroidDisplayModeKind.manualHz);
      expect(p120.targetHz, 120);
      expect(p120.fromLegacy, isTrue);
      expect(p120.canonicalValue, 'hz:120');
      expect(p120.shortLabel, '120 Hz');
      expect(p120.shortLabel, isNot(contains('id=')));
      expect(p120.shortLabel, isNot(contains('fps=')));

      expect(parseAndroidDisplayMode(legacy90).targetHz, 90);
      expect(parseAndroidDisplayMode(legacy144).targetHz, 144);
      expect(parseAndroidDisplayMode('120Hz').targetHz, 120);
      expect(parseAndroidDisplayMode('60').targetHz, 60);
    });

    test('corrupted or out-of-range legacy values degrade safely to auto', () {
      for (final bad in [
        'Mode{broken}',
        '{id=1, fps=0.0}',
        '{id=1, fps=-120}',
        '{id=1, fps=9999.0}',
        'hz:abc',
        '   ',
      ]) {
        final parsed = parseAndroidDisplayMode(bad);
        expect(parsed, const AndroidDisplayModeSelection.auto(), reason: bad);
      }
    });
  });

  group('60/90/120/144 Hz options, ARR & degradation subtitles', () {
    test(
      'builds clean options for 60, 90, 120, and 144 Hz without leaking mode.toString',
      () {
        for (final rates in [
          [60],
          [60, 90],
          [60, 90, 120],
          [60, 90, 120, 144],
        ]) {
          final state = AndroidDisplayState(
            sdkInt: 35,
            supportedHz: rates,
            appliedStrategy: rates.last > 60
                ? 'arr_auto'
                : 'degraded_single_rate',
            arrSupported: rates.last > 60,
          );
          final options = buildAndroidDisplayModeOptions(
            const AndroidDisplayModeSelection.auto(),
            state,
          );
          final values = options.map((e) => e.value).toList();
          expect(values, contains(androidDisplayModeAuto));
          expect(values, contains(androidDisplayModeSystem));
          if (rates.last > 60) {
            expect(values, contains(androidDisplayModeHigh));
          } else {
            expect(values, isNot(contains(androidDisplayModeHigh)));
          }
          for (final hz in rates) {
            expect(values, contains('hz:$hz'));
          }
          for (final item in options) {
            expect(item.title, isNot(contains('id=')));
            expect(item.title, isNot(contains('width=')));
            expect(item.title, isNot(contains('fps=')));
          }
        }
      },
    );

    test(
      'formats ARR, power-save, reduced-motion, and rate-fallback subtitles clearly',
      () {
        const arr120 = AndroidDisplayState(
          sdkInt: 36,
          supportedHz: [60, 90, 120],
          arrSupported: true,
          appliedStrategy: 'arr_auto',
        );
        expect(
          formatAndroidDisplayModeSubtitle(
            const AndroidDisplayModeSelection.auto(),
            arr120,
          ),
          '智能高刷（默认） · 自适应刷新率（最高 120 Hz）',
        );
        expect(
          formatAndroidDisplayModeSubtitle(
            const AndroidDisplayModeSelection.auto(),
            arr120,
          ),
          isNot(contains('ARR')),
        );

        const powerSaveState = AndroidDisplayState(
          sdkInt: 35,
          supportedHz: [60, 90, 120, 144],
          powerSave: true,
          appliedStrategy: 'degraded_power_save',
        );
        expect(
          formatAndroidDisplayModeSubtitle(
            const AndroidDisplayModeSelection.manualHz(144),
            powerSaveState,
          ),
          '144 Hz · 省电模式已回退系统',
        );

        const reducedMotionState = AndroidDisplayState(
          sdkInt: 34,
          supportedHz: [60, 90, 120],
          reducedMotion: true,
          appliedStrategy: 'degraded_reduced_motion',
        );
        expect(
          formatAndroidDisplayModeSubtitle(
            const AndroidDisplayModeSelection.auto(),
            reducedMotionState,
          ),
          '智能高刷（默认） · 减少动画已回退系统',
        );

        const fallbackState = AndroidDisplayState(
          sdkInt: 34,
          supportedHz: [60, 90],
          appliedStrategy: 'degraded_rate_fallback',
          appliedHz: 90.0,
        );
        expect(
          formatAndroidDisplayModeSubtitle(
            const AndroidDisplayModeSelection.manualHz(144),
            fallbackState,
          ),
          '144 Hz · 当前屏幕回退至 90 Hz',
        );
      },
    );
  });

  group('Non-blocking startup, legacy preservation & lifecycle', () {
    test(
      'initAndroidDisplayMode does not block startup when native call is slow',
      () async {
        final slowNative = Completer<Map<String, dynamic>>();
        final savedProperties = <String, String>{};
        final sentModes = <String>[];

        resetAndroidDisplayModeForTest(
          hooks: AndroidDisplayModePlatformHooks(
            isAndroid: () => true,
            getAndroidVersion: () => 35,
            loadProperty: (_) async => '',
            saveProperty: (k, v) async => savedProperties[k] = v,
            setAndroidMode: (mode) {
              sentModes.add(mode);
              return slowNative.future;
            },
            loadAndroidDisplayState: () async => const {},
            loadAndroidModes: () async => const [],
          ),
        );

        // Must return immediately without awaiting slowNative.
        await initAndroidDisplayMode().timeout(
          const Duration(milliseconds: 200),
        );
        expect(
          currentAndroidDisplayModeSelection,
          const AndroidDisplayModeSelection.auto(),
        );
        expect(savedProperties, isEmpty);
        expect(sentModes, ['auto']);

        slowNative.complete({
          'sdkInt': 35,
          'supportedHz': [60, 90, 120],
          'arrSupported': true,
          'appliedStrategy': 'arr_auto',
          'requestedMode': 'auto',
        });
        await waitForAndroidDisplayModeSyncForTest();

        expect(currentAndroidDisplayState?.supportedHz, [60, 90, 120]);
        expect(currentAndroidDisplayState?.appliedStrategy, 'arr_auto');
      },
    );

    test(
      'preserves legacy stored setting on startup without overwriting DB and tolerates native errors',
      () async {
        const legacyValue =
            '{id=3, width=1080, height=2400, fps=120.00001, alternativeRefreshRates=[60.0]}';
        final savedProperties = <String, String>{};
        final sentModes = <String>[];

        resetAndroidDisplayModeForTest(
          hooks: AndroidDisplayModePlatformHooks(
            isAndroid: () => true,
            getAndroidVersion: () => 34,
            loadProperty: (_) async => legacyValue,
            saveProperty: (k, v) async => savedProperties[k] = v,
            setAndroidMode: (mode) async {
              sentModes.add(mode);
              throw PlatformException(
                code: 'UNAVAILABLE',
                message: 'display busy',
              );
            },
            loadAndroidDisplayState: () async => const {},
            loadAndroidModes: () async => const [],
          ),
        );

        await initAndroidDisplayMode();
        await waitForAndroidDisplayModeSyncForTest();

        expect(currentRawAndroidDisplayMode, legacyValue);
        expect(
          currentAndroidDisplayModeSelection.kind,
          AndroidDisplayModeKind.manualHz,
        );
        expect(currentAndroidDisplayModeSelection.targetHz, 120);
        expect(currentAndroidDisplayModeSelection.shortLabel, '120 Hz');
        expect(sentModes, ['hz:120']);
        expect(savedProperties, isEmpty);
      },
    );

    test(
      'newer user selection wins over slower in-flight startup sync',
      () async {
        final startupCompleter = Completer<Map<String, dynamic>>();
        var callIndex = 0;

        resetAndroidDisplayModeForTest(
          hooks: AndroidDisplayModePlatformHooks(
            isAndroid: () => true,
            getAndroidVersion: () => 34,
            loadProperty: (_) async => '',
            saveProperty: (_, _) async {},
            setAndroidMode: (mode) {
              callIndex += 1;
              if (callIndex == 1) {
                return startupCompleter.future;
              }
              return Future.value({
                'sdkInt': 34,
                'supportedHz': [60, 90, 120],
                'appliedStrategy': 'manual_hz',
                'appliedHz': 90.0,
                'requestedMode': mode,
              });
            },
            loadAndroidDisplayState: () async => const {},
            loadAndroidModes: () async => const [],
          ),
        );

        await initAndroidDisplayMode();
        final userUpdate = setAndroidDisplayMode('hz:90');
        startupCompleter.complete({
          'sdkInt': 34,
          'supportedHz': [60, 90, 120],
          'appliedStrategy': 'hint_high',
          'appliedHz': 120.0,
          'requestedMode': 'auto',
        });
        await userUpdate;

        expect(currentAndroidDisplayModeSelection.canonicalValue, 'hz:90');
        expect(currentAndroidDisplayState?.appliedStrategy, 'manual_hz');
        expect(currentAndroidDisplayState?.appliedHz, 90.0);
      },
    );

    testWidgets(
      'lifecycle resume re-syncs power-save state and updates Settings tile cleanly',
      (WidgetTester tester) async {
        var powerSave = false;
        var savedValue = 'hz:120';
        var nativeSetCalls = 0;

        resetAndroidDisplayModeForTest(
          hooks: AndroidDisplayModePlatformHooks(
            isAndroid: () => true,
            getAndroidVersion: () => 35,
            loadProperty: (_) async => savedValue,
            saveProperty: (_, v) async => savedValue = v,
            setAndroidMode: (mode) async {
              nativeSetCalls += 1;
              return {
                'sdkInt': 35,
                'supportedHz': [60, 90, 120, 144],
                'powerSave': powerSave,
                'appliedStrategy': powerSave
                    ? 'degraded_power_save'
                    : 'manual_hz',
                'appliedHz': powerSave ? null : 120.0,
                'requestedMode': mode,
              };
            },
            loadAndroidDisplayState: () async => {
              'sdkInt': 35,
              'supportedHz': [60, 90, 120, 144],
              'powerSave': powerSave,
              'appliedStrategy': powerSave
                  ? 'degraded_power_save'
                  : 'manual_hz',
              'appliedHz': powerSave ? null : 120.0,
              'requestedMode': savedValue,
            },
            loadAndroidModes: () async => const [
              'hz:60',
              'hz:90',
              'hz:120',
              'hz:144',
            ],
          ),
        );

        // Idempotent observer attachment across repeated init calls.
        await initAndroidDisplayMode();
        await initAndroidDisplayMode();
        await waitForAndroidDisplayModeSyncForTest();
        expect(androidDisplayModeObserverAttachCountForTest, 1);

        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: androidDisplayModeSetting())),
        );
        await tester.pump();
        expect(find.text('120 Hz'), findsOneWidget);

        // Toggle power save in background, then resume app.
        powerSave = true;
        final callsBeforeResume = nativeSetCalls;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await waitForAndroidDisplayModeSyncForTest();
        await tester.pump();

        expect(nativeSetCalls, greaterThan(callsBeforeResume));
        expect(find.text('120 Hz · 省电模式已回退系统'), findsOneWidget);
        // User choice is preserved despite power-save degradation.
        expect(savedValue, 'hz:120');

        // Power save turned off -> resume restores 120 Hz.
        powerSave = false;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await waitForAndroidDisplayModeSyncForTest();
        await tester.pump();
        expect(find.text('120 Hz'), findsOneWidget);

        // Tap tile and select 144 Hz -> persists canonical "hz:144" and updates subtitle.
        await tester.tap(find.text('屏幕刷新率(安卓)'));
        await tester.pumpAndSettle();
        expect(find.text('智能高刷（默认，最高 144 Hz）'), findsOneWidget);
        expect(find.text('跟随系统'), findsOneWidget);
        expect(find.text('同分辨率可用高刷（最高 144 Hz）'), findsOneWidget);
        expect(find.text('60 Hz'), findsOneWidget);
        expect(find.text('90 Hz'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('120 Hz'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byIcon(Icons.check),
          ),
          findsOneWidget,
        );
        expect(find.text('144 Hz'), findsOneWidget);

        await tester.tap(find.text('144 Hz'));
        await tester.pumpAndSettle();
        expect(savedValue, 'hz:144');
        expect(find.text('144 Hz'), findsOneWidget);
      },
    );

    testWidgets('non-Android and API < 23 stay hidden and no-op', (
      WidgetTester tester,
    ) async {
      var called = false;
      resetAndroidDisplayModeForTest(
        hooks: AndroidDisplayModePlatformHooks(
          isAndroid: () => false,
          getAndroidVersion: () => 0,
          loadProperty: (_) async {
            called = true;
            return '';
          },
          saveProperty: (_, _) async => called = true,
          setAndroidMode: (_) async {
            called = true;
            return const {};
          },
          loadAndroidDisplayState: () async {
            called = true;
            return const {};
          },
          loadAndroidModes: () async {
            called = true;
            return const [];
          },
        ),
      );

      await initAndroidDisplayMode();
      expect(called, isFalse);
      expect(androidDisplayModeObserverAttachCountForTest, 0);

      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: androidDisplayModeSetting())),
      );
      expect(find.text('屏幕刷新率(安卓)'), findsNothing);

      // Android API 22 also hides setting tile.
      resetAndroidDisplayModeForTest(
        hooks: AndroidDisplayModePlatformHooks(
          isAndroid: () => true,
          getAndroidVersion: () => 22,
          loadProperty: (_) async => '',
          saveProperty: (_, _) async {},
          setAndroidMode: (_) async => const {},
          loadAndroidDisplayState: () async => const {},
          loadAndroidModes: () async => const [],
        ),
      );
      await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: androidDisplayModeSetting())),
      );
      expect(find.text('屏幕刷新率(安卓)'), findsNothing);
    });
  });

  group('Full SettingsScreen regression', () {
    Directory? tempStorageRoot;

    setUpAll(() async {
      tempStorageRoot = await Directory.systemTemp.createTemp(
        'wnacg_settings_refresh_test_',
      );
      await initStorage(root: tempStorageRoot!.path);
      resetLoginStateForTest();
      await initAndroidVersion();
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

    tearDownAll(() async {
      resetLoginStateForTest();
      await closeStorage();
      final root = tempStorageRoot;
      tempStorageRoot = null;
      if (root != null && await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    Future<void> openAppearanceCategory(WidgetTester tester) async {
      final appearanceTile = find.byKey(settingsCategoryAppearanceKey);
      expect(appearanceTile, findsOneWidget);
      await tester.tap(appearanceTile);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsCategoryScreen), findsOneWidget);
    }

    Future<void> scrollSettingsTo(
      WidgetTester tester,
      Finder target, {
      double delta = 180,
    }) async {
      final scrollable = find.descendant(
        of: find.byType(SettingsCategoryScreen),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(target, delta, scrollable: scrollable);
      await tester.pump();
    }

    testWidgets(
      'SettingsScreen mounts refresh rate near theme/reading on Android API >= 23 and refreshes mode state',
      (WidgetTester tester) async {
        final startupSync = Completer<Map<String, dynamic>>();
        var savedValue = '';
        var powerSave = false;

        resetAndroidDisplayModeForTest(
          hooks: AndroidDisplayModePlatformHooks(
            isAndroid: () => true,
            getAndroidVersion: () => 36,
            loadProperty: (_) async => savedValue,
            saveProperty: (_, value) async => savedValue = value,
            setAndroidMode: (mode) {
              if (!startupSync.isCompleted) {
                return startupSync.future;
              }
              return Future.value({
                'sdkInt': 36,
                'supportedHz': [60, 90, 120, 144],
                'powerSave': powerSave,
                'arrSupported': true,
                'appliedStrategy': powerSave
                    ? 'degraded_power_save'
                    : (mode == 'auto' ? 'arr_auto' : 'manual_hz'),
                'appliedHz': powerSave
                    ? null
                    : (mode == 'hz:120' ? 120.0 : null),
                'requestedMode': mode,
              });
            },
            loadAndroidDisplayState: () async => {
              'sdkInt': 36,
              'supportedHz': [60, 90, 120, 144],
              'powerSave': powerSave,
              'arrSupported': true,
              'appliedStrategy': powerSave
                  ? 'degraded_power_save'
                  : (savedValue == 'hz:120' ? 'manual_hz' : 'arr_auto'),
              'appliedHz': (!powerSave && savedValue == 'hz:120')
                  ? 120.0
                  : null,
              'requestedMode': savedValue.isEmpty ? 'auto' : savedValue,
            },
            loadAndroidModes: () async => const [
              'hz:60',
              'hz:90',
              'hz:120',
              'hz:144',
            ],
          ),
        );

        await initAndroidDisplayMode();

        await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
        await tester.pump();

        expect(find.byType(SettingsScreen), findsOneWidget);
        expect(find.text('设置'), findsOneWidget);
        await openAppearanceCategory(tester);

        final refreshTile = find.widgetWithText(ListTile, '屏幕刷新率(安卓)');
        await scrollSettingsTo(tester, refreshTile);
        expect(refreshTile, findsOneWidget);
        expect(
          find.descendant(of: refreshTile, matching: find.text('智能高刷（默认）')),
          findsOneWidget,
        );

        // Verify placement between content-convert and the list/layout section
        // (视图模式) inside the Appearance & Display category screen.
        final contentConvertFinder = find.text('繁简转换');
        final pagerViewModeFinder = find.text('视图模式');
        await Scrollable.ensureVisible(
          tester.element(refreshTile),
          alignment: 0.5,
        );
        await tester.pump();
        expect(contentConvertFinder, findsOneWidget);
        expect(refreshTile, findsOneWidget);
        expect(pagerViewModeFinder, findsOneWidget);
        final convertY = tester.getTopLeft(contentConvertFinder).dy;
        final refreshY = tester.getTopLeft(refreshTile).dy;
        final pagerViewModeY = tester.getTopLeft(pagerViewModeFinder).dy;
        expect(refreshY, greaterThan(convertY));
        expect(refreshY, lessThan(pagerViewModeY));

        // Completing async startup sync refreshes subtitle in SettingsScreen.
        startupSync.complete({
          'sdkInt': 36,
          'supportedHz': [60, 90, 120, 144],
          'powerSave': false,
          'arrSupported': true,
          'appliedStrategy': 'arr_auto',
          'appliedHz': null,
          'requestedMode': 'auto',
        });
        await waitForAndroidDisplayModeSyncForTest();
        await tester.pump();
        expect(
          find.descendant(
            of: refreshTile,
            matching: find.text('智能高刷（默认） · 自适应刷新率（最高 120 Hz）'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: refreshTile,
            matching: find.text('智能高刷（默认） · 自适应刷新率（最高 144 Hz）'),
          ),
          findsOneWidget,
        );

        // Tap tile inside SettingsScreen, pick 120 Hz, and confirm live refresh.
        await tester.tap(refreshTile);
        await tester.pumpAndSettle();
        expect(find.text('安卓屏幕刷新率'), findsOneWidget);
        expect(find.text('120 Hz'), findsOneWidget);

        await tester.tap(find.text('120 Hz'));
        await tester.pumpAndSettle();
        expect(savedValue, 'hz:120');
        expect(
          find.descendant(of: refreshTile, matching: find.text('120 Hz')),
          findsOneWidget,
        );

        // App resume under power save updates SettingsScreen subtitle cleanly.
        powerSave = true;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await waitForAndroidDisplayModeSyncForTest();
        await tester.pump();
        expect(
          find.descendant(
            of: refreshTile,
            matching: find.text('120 Hz · 省电模式已回退系统'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'SettingsScreen refresh rate entry and picker stay usable on small screen without overflow',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final errors = <FlutterErrorDetails>[];
        final originalOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          errors.add(details);
        };
        addTearDown(() {
          FlutterError.onError = originalOnError;
        });

        try {
          var savedValue = 'auto';
          resetAndroidDisplayModeForTest(
            hooks: AndroidDisplayModePlatformHooks(
              isAndroid: () => true,
              getAndroidVersion: () => 35,
              loadProperty: (_) async => savedValue,
              saveProperty: (_, value) async => savedValue = value,
              setAndroidMode: (mode) async => {
                'sdkInt': 35,
                'supportedHz': [60, 90, 120, 144],
                'powerSave': false,
                'arrSupported': true,
                'appliedStrategy': mode == 'auto' ? 'arr_auto' : 'manual_hz',
                'appliedHz': mode == 'hz:144' ? 144.0 : null,
                'requestedMode': mode,
              },
              loadAndroidDisplayState: () async => {
                'sdkInt': 35,
                'supportedHz': [60, 90, 120, 144],
                'powerSave': false,
                'arrSupported': true,
                'appliedStrategy': savedValue == 'auto'
                    ? 'arr_auto'
                    : 'manual_hz',
                'appliedHz': savedValue == 'hz:144' ? 144.0 : null,
                'requestedMode': savedValue,
              },
              loadAndroidModes: () async => const [
                'hz:60',
                'hz:90',
                'hz:120',
                'hz:144',
              ],
            ),
          );

          await initAndroidDisplayMode();
          await waitForAndroidDisplayModeSyncForTest();

          await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
          await tester.pump();
          await openAppearanceCategory(tester);

          final refreshTile = find.widgetWithText(ListTile, '屏幕刷新率(安卓)');
          await scrollSettingsTo(tester, refreshTile, delta: 120);
          expect(refreshTile, findsOneWidget);

          await tester.tap(refreshTile);
          await tester.pumpAndSettle();
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(find.text('安卓屏幕刷新率'), findsOneWidget);

          final dialogScrollable = find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(Scrollable),
          );
          final hz144Option = find.text('144 Hz');
          if (dialogScrollable.evaluate().isNotEmpty) {
            await tester.scrollUntilVisible(
              hz144Option,
              80,
              scrollable: dialogScrollable,
            );
          }
          await tester.tap(hz144Option);
          await tester.pumpAndSettle();

          expect(savedValue, 'hz:144');
          expect(
            find.descendant(of: refreshTile, matching: find.text('144 Hz')),
            findsOneWidget,
          );
          expect(errors, isEmpty);
        } finally {
          FlutterError.onError = originalOnError;
        }
      },
    );

    testWidgets(
      'SettingsScreen hides refresh rate entry on non-Android and Android API < 23 / uninitialized version',
      (WidgetTester tester) async {
        // 1. Default host hooks (non-Android desktop test runtime, androidVersion == 0).
        resetAndroidDisplayModeForTest();
        expect(androidVersion, 0);

        await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
        await tester.pump();
        await openAppearanceCategory(tester);

        await scrollSettingsTo(tester, find.text('视图模式'), delta: 200);
        expect(find.text('屏幕刷新率(安卓)'), findsNothing);
        expect(find.textContaining('刷新率'), findsNothing);

        // 2. Android with uninitialized androidVersion (0) stays hidden.
        resetAndroidDisplayModeForTest(
          hooks: AndroidDisplayModePlatformHooks(
            isAndroid: () => true,
            getAndroidVersion: () => 0,
            loadProperty: (_) async => '',
            saveProperty: (_, _) async {},
            setAndroidMode: (_) async => const {},
            loadAndroidDisplayState: () async => const {},
            loadAndroidModes: () async => const [],
          ),
        );
        await tester.pumpWidget(
          const MaterialApp(key: ValueKey('sdk0'), home: SettingsScreen()),
        );
        await tester.pump();
        await openAppearanceCategory(tester);
        await scrollSettingsTo(tester, find.text('视图模式'), delta: 200);
        expect(find.text('屏幕刷新率(安卓)'), findsNothing);

        // 3. Android API 22 (< 23) stays hidden.
        resetAndroidDisplayModeForTest(
          hooks: AndroidDisplayModePlatformHooks(
            isAndroid: () => true,
            getAndroidVersion: () => 22,
            loadProperty: (_) async => '',
            saveProperty: (_, _) async {},
            setAndroidMode: (_) async => const {},
            loadAndroidDisplayState: () async => const {},
            loadAndroidModes: () async => const [],
          ),
        );
        await tester.pumpWidget(
          const MaterialApp(key: ValueKey('sdk22'), home: SettingsScreen()),
        );
        await tester.pump();
        await openAppearanceCategory(tester);
        await scrollSettingsTo(tester, find.text('视图模式'), delta: 200);
        expect(find.text('屏幕刷新率(安卓)'), findsNothing);
      },
    );
  });
}
