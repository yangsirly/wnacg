import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/config_reload.dart';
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
