import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/reader_controller_type.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_tap_zone.dart';
import 'package:wnacg/screens/components/reader_tap_zone_engine.dart';
import 'package:wnacg/screens/components/reader_tap_zone_overlay.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Reader tap-zone engine', () {
    test(
      'Default preset maps edges by reading direction and center to menu',
      () {
        // LTR: left = prev, right = next, center = menu.
        expect(
          resolveTapZoneAction(
            nx: 0.1,
            ny: 0.5,
            preset: ReaderTapZonePreset.defaultPreset,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.prev,
        );
        expect(
          resolveTapZoneAction(
            nx: 0.9,
            ny: 0.5,
            preset: ReaderTapZonePreset.defaultPreset,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.next,
        );
        expect(
          resolveTapZoneAction(
            nx: 0.5,
            ny: 0.5,
            preset: ReaderTapZonePreset.defaultPreset,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.menu,
        );

        // RTL: left = next, right = prev.
        expect(
          resolveTapZoneAction(
            nx: 0.1,
            ny: 0.5,
            preset: ReaderTapZonePreset.defaultPreset,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.rightToLeft,
          ),
          ReaderTapZoneAction.next,
        );
        expect(
          resolveTapZoneAction(
            nx: 0.9,
            ny: 0.5,
            preset: ReaderTapZonePreset.defaultPreset,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.rightToLeft,
          ),
          ReaderTapZoneAction.prev,
        );
      },
    );

    test(
      'L-shaped, Kindle-ish, Edge, RightAndLeft, and Disabled presets match expected zones',
      () {
        // L-shaped: top band is prev, bottom band is next.
        expect(
          resolveTapZoneAction(
            nx: 0.5,
            ny: 0.1,
            preset: ReaderTapZonePreset.lShaped,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.prev,
        );
        expect(
          resolveTapZoneAction(
            nx: 0.5,
            ny: 0.9,
            preset: ReaderTapZonePreset.lShaped,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.next,
        );

        // Kindle-ish: top band is menu, large right/lower area is next in LTR.
        expect(
          resolveTapZoneAction(
            nx: 0.5,
            ny: 0.1,
            preset: ReaderTapZonePreset.kindleIsh,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.menu,
        );
        expect(
          resolveTapZoneAction(
            nx: 0.5,
            ny: 0.6,
            preset: ReaderTapZonePreset.kindleIsh,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.next,
        );

        // Edge: center is menu, left/right edges are next.
        expect(
          resolveTapZoneAction(
            nx: 0.5,
            ny: 0.5,
            preset: ReaderTapZonePreset.edge,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.menu,
        );
        expect(
          resolveTapZoneAction(
            nx: 0.1,
            ny: 0.5,
            preset: ReaderTapZonePreset.edge,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.next,
        );

        // Right and Left: 3 full-height vertical strips.
        expect(
          resolveTapZoneAction(
            nx: 0.5,
            ny: 0.05,
            preset: ReaderTapZonePreset.rightAndLeft,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.menu,
        );

        // Disabled: center toggles menu, outer corners do not turn pages.
        expect(
          resolveTapZoneAction(
            nx: 0.5,
            ny: 0.5,
            preset: ReaderTapZonePreset.disabled,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.menu,
        );
        expect(
          resolveTapZoneAction(
            nx: 0.05,
            ny: 0.05,
            preset: ReaderTapZonePreset.disabled,
            invert: ReaderTapZoneInvert.none,
            direction: ReaderDirection.leftToRight,
          ),
          isNot(ReaderTapZoneAction.prev),
        );
        expect(
          resolveTapZoneAction(
            nx: 0.95,
            ny: 0.95,
            preset: ReaderTapZonePreset.disabled,
            invert: ReaderTapZoneInvert.both,
            direction: ReaderDirection.rightToLeft,
          ),
          isNot(ReaderTapZoneAction.next),
        );
      },
    );

    test(
      'applies horizontal, vertical, and both inversion before direction resolution',
      () {
        // Horizontal invert flips left/right in LTR.
        expect(
          resolveTapZoneAction(
            nx: 0.1,
            ny: 0.5,
            preset: ReaderTapZonePreset.rightAndLeft,
            invert: ReaderTapZoneInvert.horizontal,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.next,
        );

        // Vertical invert flips top/bottom in L-shaped.
        expect(
          resolveTapZoneAction(
            nx: 0.5,
            ny: 0.1,
            preset: ReaderTapZonePreset.lShaped,
            invert: ReaderTapZoneInvert.vertical,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.next,
        );

        // Both flips X and Y.
        expect(
          resolveTapZoneAction(
            nx: 0.1,
            ny: 0.1,
            preset: ReaderTapZonePreset.lShaped,
            invert: ReaderTapZoneInvert.both,
            direction: ReaderDirection.leftToRight,
          ),
          ReaderTapZoneAction.next,
        );
      },
    );

    test('resolveTapZoneRegions returns regions for every preset', () {
      for (final preset in ReaderTapZonePreset.values) {
        final regions = resolveTapZoneRegions(
          preset: preset,
          invert: ReaderTapZoneInvert.none,
          direction: ReaderDirection.rightToLeft,
        );
        expect(regions, isNotEmpty);
      }
    });
  });

  group('ReaderTapZoneOverlay widget', () {
    testWidgets('renders labeled translucent zones when visible', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              height: 640,
              child: Stack(
                children: <Widget>[
                  ReaderTapZoneOverlay(
                    visible: true,
                    preset: ReaderTapZonePreset.rightAndLeft,
                    invert: ReaderTapZoneInvert.none,
                    direction: ReaderDirection.rightToLeft,
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(find.text('上一页'), findsOneWidget);
      expect(find.text('菜单'), findsOneWidget);
      expect(find.text('下一页'), findsOneWidget);
    });

    testWidgets(
      'keeps AnimatedOpacity mounted across visible transitions and respects reduceMotion',
      (tester) async {
        Widget buildOverlay({required bool visible, bool reduceMotion = false}) {
          return MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 360,
                height: 640,
                child: Stack(
                  children: <Widget>[
                    ReaderTapZoneOverlay(
                      visible: visible,
                      preset: ReaderTapZonePreset.defaultPreset,
                      invert: ReaderTapZoneInvert.none,
                      direction: ReaderDirection.leftToRight,
                      reduceMotion: reduceMotion,
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(buildOverlay(visible: false));
        expect(find.byKey(kReaderTapZoneOverlayKey), findsOneWidget);
        var anim = tester.widget<AnimatedOpacity>(
          find.byKey(kReaderTapZoneOverlayKey),
        );
        expect(anim.opacity, 0.0);
        expect(anim.duration, const Duration(milliseconds: 220));

        await tester.pumpWidget(buildOverlay(visible: true));
        anim = tester.widget<AnimatedOpacity>(
          find.byKey(kReaderTapZoneOverlayKey),
        );
        expect(anim.opacity, 1.0);
        expect(anim.duration, const Duration(milliseconds: 220));

        await tester.pumpWidget(
          buildOverlay(visible: false, reduceMotion: true),
        );
        anim = tester.widget<AnimatedOpacity>(
          find.byKey(kReaderTapZoneOverlayKey),
        );
        expect(anim.opacity, 0.0);
        expect(anim.duration, Duration.zero);
      },
    );

    testWidgets('ReaderTapZoneMiniPreview renders live zones and dims when disabled', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: ReaderTapZoneMiniPreview(
                preset: ReaderTapZonePreset.lShaped,
                invert: ReaderTapZoneInvert.none,
                direction: ReaderDirection.leftToRight,
                enabled: false,
              ),
            ),
          ),
        ),
      );
      final opacity = tester.widget<Opacity>(find.byType(Opacity));
      expect(opacity.opacity, 0.45);
      expect(find.text('上一页'), findsWidgets);
      expect(find.text('菜单'), findsOneWidget);
      expect(find.text('下一页'), findsWidgets);
    });
  });

  group('Global tap-zone mode gating and controller picker', () {
    Directory? tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp(
        'wnacg_tap_zone_gate_test_',
      );
      await initStorage(root: tempDir!.path);
      resetReaderControllerTypeForTest();
      resetReaderTapZoneConfigForTest();
    });

    tearDown(() async {
      resetReaderControllerTypeForTest();
      resetReaderTapZoneConfigForTest();
      await closeStorage();
      if (tempDir != null && tempDir!.existsSync()) {
        await tempDir!.delete(recursive: true);
      }
    });

    testWidgets(
      'disables global tap-zone settings outside threeArea and unlocks via one-tap banner',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                children: <Widget>[
                  readerControllerTypeSetting(),
                  readerTapZoneModeGateBanner(),
                  readerTapZonePresetSetting(),
                  readerTapZoneInvertSetting(),
                  readerTapZoneOverlaySetting(),
                ],
              ),
            ),
          ),
        );

        // Default controller is touchOnce: banner visible, all 3 tap-zone controls disabled.
        expect(
          find.byKey(const ValueKey<String>('settings_reader_controller_type')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('settings_tap_zone_mode_banner')),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            readerTapZonePresetDescription(ReaderTapZonePreset.defaultPreset),
          ),
          findsOneWidget,
        );

        final presetFinder = find.byKey(
          const ValueKey<String>('settings_reader_tap_zone_preset'),
        );
        final invertFinder = find.byKey(
          const ValueKey<String>('settings_reader_tap_zone_invert'),
        );
        final overlayFinder = find.byKey(
          const ValueKey<String>('settings_reader_tap_zone_overlay'),
        );

        expect(tester.widget<ListTile>(presetFinder).enabled, isFalse);
        expect(tester.widget<ListTile>(invertFinder).enabled, isFalse);
        expect(tester.widget<SwitchListTile>(overlayFinder).onChanged, isNull);

        // Tap one-tap enable button -> switches to threeArea and unlocks all 3 controls.
        await tester.tap(
          find.byKey(const ValueKey<String>('settings_enable_three_area_button')),
        );
        await tester.pump();

        expect(currentReaderControllerType, ReaderControllerType.threeArea);
        expect(
          find.byKey(const ValueKey<String>('settings_tap_zone_mode_banner')),
          findsNothing,
        );
        expect(tester.widget<ListTile>(presetFinder).enabled, isTrue);
        expect(tester.widget<ListTile>(invertFinder).enabled, isTrue);
        expect(
          tester.widget<SwitchListTile>(overlayFinder).onChanged,
          isNotNull,
        );

        // Switching away from threeArea disables controls and restores banner.
        readerControllerTypeNotifier.value = ReaderControllerType.touchDouble;
        await tester.pump();
        expect(
          find.byKey(const ValueKey<String>('settings_tap_zone_mode_banner')),
          findsOneWidget,
        );
        expect(tester.widget<ListTile>(presetFinder).enabled, isFalse);
        expect(tester.widget<ListTile>(invertFinder).enabled, isFalse);
        expect(tester.widget<SwitchListTile>(overlayFinder).onChanged, isNull);
      },
    );
  });

  group('Reader tap-zone config persistence and reload', () {
    Directory? tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wnacg_tap_zone_test_');
      await initStorage(root: tempDir!.path);
    });

    tearDown(() async {
      await closeStorage();
      if (tempDir != null && tempDir!.existsSync()) {
        await tempDir!.delete(recursive: true);
      }
    });

    test(
      'persists tap-zone preset, invert mode, and overlay flag via reloadRestoredConfigs',
      () async {
        await initReaderTapZoneConfig();
        expect(currentReaderTapZonePreset, ReaderTapZonePreset.defaultPreset);
        expect(currentReaderTapZoneInvert, ReaderTapZoneInvert.none);
        expect(readerTapZoneShowOverlayOnStart, isFalse);

        await setReaderTapZonePreset(ReaderTapZonePreset.kindleIsh);
        await setReaderTapZoneInvert(ReaderTapZoneInvert.both);
        await setReaderTapZoneShowOverlayOnStart(true);

        readerTapZonePresetNotifier.value = ReaderTapZonePreset.defaultPreset;
        readerTapZoneInvertNotifier.value = ReaderTapZoneInvert.none;
        readerTapZoneShowOverlayNotifier.value = false;

        await reloadRestoredConfigs();

        expect(currentReaderTapZonePreset, ReaderTapZonePreset.kindleIsh);
        expect(currentReaderTapZoneInvert, ReaderTapZoneInvert.both);
        expect(readerTapZoneShowOverlayOnStart, isTrue);
      },
    );
  });
}
