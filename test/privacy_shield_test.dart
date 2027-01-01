import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/privacy_shield.dart';
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/main.dart';
import 'package:wnacg/screens/settings_screen.dart';
import 'package:wnacg/screens/settings_search.dart';

class _StatefulCounterChild extends StatefulWidget {
  const _StatefulCounterChild();

  @override
  State<_StatefulCounterChild> createState() => _StatefulCounterChildState();
}

class _StatefulCounterChildState extends State<_StatefulCounterChild> {
  int _count = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          key: const Key('COUNTER_BUTTON'),
          onPressed: () => setState(() => _count++),
          child: Text('count:$_count'),
        ),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodsChannel = MethodChannel('methods');
  late Directory root;
  late List<Map<dynamic, dynamic>> privacyCalls;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('wnacg_privacy_shield_test_');
    await initStorage(root: root.path);
    resetPrivacyShieldForTest();
    await initTheme();
    privacyCalls = <Map<dynamic, dynamic>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodsChannel, (MethodCall call) async {
          if (call.method == 'androidSetWindowPrivacy') {
            privacyCalls.add(
              Map<dynamic, dynamic>.from(
                call.arguments as Map<dynamic, dynamic>,
              ),
            );
          }
          return null;
        });
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methodsChannel, null);
    resetPrivacyShieldForTest();
    await closeStorage();
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  group('Privacy shield persistence & Android MethodChannel', () {
    test('defaults to both toggles off and persists across reload', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      await initPrivacyShield();
      expect(privacyBackgroundBlurEnabled, isFalse);
      expect(privacyBlockScreenshotsEnabled, isFalse);
      expect(privacyCalls, <Map<dynamic, dynamic>>[
        <dynamic, dynamic>{'hideRecents': false, 'blockScreenshots': false},
      ]);

      await setPrivacyBackgroundBlur(true);
      expect(privacyBackgroundBlurEnabled, isTrue);
      expect(privacyBlockScreenshotsEnabled, isFalse);
      expect(privacyCalls.last, <dynamic, dynamic>{
        'hideRecents': true,
        'blockScreenshots': false,
      });

      await setPrivacyBlockScreenshots(true);
      expect(privacyBlockScreenshotsEnabled, isTrue);
      expect(privacyCalls.last, <dynamic, dynamic>{
        'hideRecents': true,
        'blockScreenshots': true,
      });

      // Reset in-memory state and reload via config_reload (simulating cold start / restore).
      resetPrivacyShieldForTest();
      expect(privacyBackgroundBlurEnabled, isFalse);
      expect(privacyBlockScreenshotsEnabled, isFalse);

      await reloadRestoredConfigs(
        reloadPreferences: true,
        reloadDiscover: false,
        reloadRecommend: false,
      );
      expect(privacyBackgroundBlurEnabled, isTrue);
      expect(privacyBlockScreenshotsEnabled, isTrue);
      expect(privacyCalls.last, <dynamic, dynamic>{
        'hideRecents': true,
        'blockScreenshots': true,
      });

      // Disabling both clears flags cleanly.
      await setPrivacyBackgroundBlur(false);
      await setPrivacyBlockScreenshots(false);
      expect(privacyCalls.last, <dynamic, dynamic>{
        'hideRecents': false,
        'blockScreenshots': false,
      });
    });
  });

  group('MyApp lifecycle privacy curtain', () {
    testWidgets(
      'does not show overlay when disabled, shows on inactive/hidden/paused when enabled, and preserves child state on resume',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MyApp(
            manageDesktopWindow: false,
            homeOverride: _StatefulCounterChild(),
          ),
        );
        await tester.pumpAndSettle();

        // Increment counter in child widget.
        await tester.tap(find.byKey(const Key('COUNTER_BUTTON')));
        await tester.pump();
        expect(find.text('count:1'), findsOneWidget);

        // Disabled by default: pausing does not show overlay.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pumpAndSettle();
        expect(find.byKey(privacyShieldOverlayKey), findsNothing);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();

        // Enable background blur privacy shield.
        await tester.runAsync(() => setPrivacyBackgroundBlur(true));
        await tester.pump();

        for (final obscuredState in const <AppLifecycleState>[
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(obscuredState);
          tester.binding.scheduleForcedFrame();
          await tester.pump();
          tester.binding.scheduleForcedFrame();
          await tester.pump(const Duration(milliseconds: 200));
          expect(
            find.byKey(privacyShieldOverlayKey),
            findsOneWidget,
            reason: 'Expected privacy overlay on $obscuredState',
          );

          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
          expect(
            find.byKey(privacyShieldOverlayKey),
            findsNothing,
            reason: 'Expected privacy overlay hidden on resumed',
          );
        }

        // Child state is preserved intact without reload.
        expect(find.text('count:1'), findsOneWidget);
      },
    );

    testWidgets(
      'switches instantly without animation when reduce animations is active',
      (WidgetTester tester) async {
        await tester.runAsync(() async {
          await saveReduceAnimations(true);
          await setPrivacyBackgroundBlur(true);
          themeEvent.value++;
        });

        await tester.pumpWidget(
          const MyApp(
            manageDesktopWindow: false,
            homeOverride: _StatefulCounterChild(),
          ),
        );
        await tester.pump();

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        // Single pump (no settle duration needed when Duration.zero).
        await tester.pump();
        expect(find.byKey(privacyShieldOverlayKey), findsOneWidget);

        final switcher = tester.widget<AnimatedSwitcher>(
          find.descendant(
            of: find.byType(PrivacyShieldOverlay),
            matching: find.byType(AnimatedSwitcher),
          ),
        );
        expect(switcher.duration, Duration.zero);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(find.byKey(privacyShieldOverlayKey), findsNothing);
      },
    );
  });

  group('Appearance settings & Settings search integration', () {
    testWidgets(
      'renders Privacy section with Android-only screenshot switch and live preview card',
      (WidgetTester tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;

        await tester.pumpWidget(
          MaterialApp(
            theme: lightTheme,
            home: const SettingsCategoryScreen(
              category: SettingsCategory.appearance,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrollable = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.byKey(settingsPrivacyPreviewCardKey),
          200,
          scrollable: scrollable,
        );

        expect(find.text('隐私保护'), findsOneWidget);
        expect(find.byKey(settingsPrivacyBackgroundBlurKey), findsOneWidget);
        expect(find.byKey(settingsPrivacyBlockScreenshotsKey), findsOneWidget);
        expect(find.byKey(settingsPrivacyPreviewCardKey), findsOneWidget);
        expect(find.text('后台预览效果'), findsOneWidget);
        expect(find.textContaining('开启后切换应用'), findsOneWidget);

        await tester.tap(find.byKey(settingsPrivacyBackgroundBlurKey));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(privacyBackgroundBlurEnabled, isTrue);
        expect(find.text('多任务切换器已遮罩，返回即恢复阅读'), findsOneWidget);

        debugDefaultTargetPlatformOverride = null;
      },
    );

    test('Settings search indexes privacy keywords and platform gating', () {
      for (final query in const <String>['隐私', '模糊', '后台']) {
        final matches = filterSettingsSearchEntries(
          query,
          platform: TargetPlatform.android,
          isAndroidIo: true,
          supportsCutout: true,
        ).map((e) => e.id);
        expect(
          matches,
          contains('appearance_privacy_background_blur'),
          reason: 'Expected "$query" to match background blur toggle',
        );
      }

      final androidScreenshotMatches = filterSettingsSearchEntries(
        '截屏',
        platform: TargetPlatform.android,
        isAndroidIo: true,
        supportsCutout: true,
      ).map((e) => e.id);
      expect(
        androidScreenshotMatches,
        contains('appearance_privacy_block_screenshots'),
      );

      final desktopScreenshotMatches = filterSettingsSearchEntries(
        '截屏',
        platform: TargetPlatform.linux,
        isAndroidIo: false,
        supportsCutout: false,
      ).map((e) => e.id);
      expect(
        desktopScreenshotMatches,
        isNot(contains('appearance_privacy_block_screenshots')),
      );
    });
  });
}
