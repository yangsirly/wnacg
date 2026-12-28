import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/appearance.dart';
import 'package:wnacg/configs/config_reload.dart';
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/no_reader_anime.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_type.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';
import 'package:wnacg/screens/components/reader_scale_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ReaderScaleType and ReaderZoomStart math', () {
    test('maps every ReaderScaleType to expected BoxFit', () {
      expect(
        boxFitForReaderScaleType(ReaderScaleType.fitScreen),
        BoxFit.contain,
      );
      expect(
        boxFitForReaderScaleType(ReaderScaleType.fitWidth),
        BoxFit.contain,
      );
      expect(
        boxFitForReaderScaleType(ReaderScaleType.fitHeight),
        BoxFit.contain,
      );
      expect(
        boxFitForReaderScaleType(ReaderScaleType.smartFit),
        BoxFit.contain,
      );
      expect(
        boxFitForReaderScaleType(ReaderScaleType.originalSize),
        BoxFit.contain,
      );
      expect(boxFitForReaderScaleType(ReaderScaleType.stretch), BoxFit.fill);
    });

    test('resolves automatic zoom start based on reading direction', () {
      expect(
        resolveEffectiveZoomStart(
          ReaderZoomStart.automatic,
          ReaderDirection.leftToRight,
        ),
        ReaderZoomStart.left,
      );
      expect(
        resolveEffectiveZoomStart(
          ReaderZoomStart.automatic,
          ReaderDirection.rightToLeft,
        ),
        ReaderZoomStart.right,
      );
      expect(
        resolveEffectiveZoomStart(
          ReaderZoomStart.automatic,
          ReaderDirection.topToBottom,
        ),
        ReaderZoomStart.center,
      );
      expect(
        resolveEffectiveZoomStart(
          ReaderZoomStart.left,
          ReaderDirection.rightToLeft,
        ),
        ReaderZoomStart.left,
      );
    });

    test(
      'computes fitScreen, fitWidth, fitHeight, smartFit, and originalSize transforms',
      () {
        const viewport = Size(400, 800);
        const wideImage = Size(1600, 800);
        const tallImage = Size(600, 1800);

        // Fit screen: multiplier 1.0, centered.
        final fitScreen = computeReaderInitialTransform(
          scaleType: ReaderScaleType.fitScreen,
          zoomStart: ReaderZoomStart.automatic,
          direction: ReaderDirection.leftToRight,
          viewport: viewport,
          imageSize: wideImage,
          maxScaleMultiplier: 6.0,
        );
        expect(fitScreen.scaleMultiplier, closeTo(1.0, 1e-6));
        expect(fitScreen.position, Offset.zero);

        // Fit height on wide image: contained is 400x200 -> heightScale = 800/200 = 4.0 -> scaledW = 1600 -> overflowX = 600.
        final fitHeightLtr = computeReaderInitialTransform(
          scaleType: ReaderScaleType.fitHeight,
          zoomStart: ReaderZoomStart.automatic,
          direction: ReaderDirection.leftToRight,
          viewport: viewport,
          imageSize: wideImage,
          maxScaleMultiplier: 6.0,
        );
        expect(fitHeightLtr.scaleMultiplier, closeTo(4.0, 1e-6));
        expect(fitHeightLtr.position.dx, closeTo(600.0, 1e-6));
        expect(fitHeightLtr.position.dy, closeTo(0.0, 1e-6));

        final fitHeightRtl = computeReaderInitialTransform(
          scaleType: ReaderScaleType.fitHeight,
          zoomStart: ReaderZoomStart.automatic,
          direction: ReaderDirection.rightToLeft,
          viewport: viewport,
          imageSize: wideImage,
          maxScaleMultiplier: 6.0,
        );
        expect(fitHeightRtl.scaleMultiplier, closeTo(4.0, 1e-6));
        expect(fitHeightRtl.position.dx, closeTo(-600.0, 1e-6));

        final fitHeightCenter = computeReaderInitialTransform(
          scaleType: ReaderScaleType.fitHeight,
          zoomStart: ReaderZoomStart.center,
          direction: ReaderDirection.rightToLeft,
          viewport: viewport,
          imageSize: wideImage,
          maxScaleMultiplier: 6.0,
        );
        expect(fitHeightCenter.position.dx, closeTo(0.0, 1e-6));

        // Fit width on tall image: contained is 266.67x800 -> widthScale = 1.5 -> scaledH = 1200 -> overflowY = 200.
        final fitWidthTall = computeReaderInitialTransform(
          scaleType: ReaderScaleType.fitWidth,
          zoomStart: ReaderZoomStart.automatic,
          direction: ReaderDirection.leftToRight,
          viewport: viewport,
          imageSize: tallImage,
          maxScaleMultiplier: 6.0,
        );
        expect(fitWidthTall.scaleMultiplier, closeTo(1.5, 1e-6));
        expect(fitWidthTall.position.dx, closeTo(0.0, 1e-6));
        expect(fitWidthTall.position.dy, closeTo(200.0, 1e-6));

        // Smart fit on wide image chooses heightScale (4.0) and respects right zoom start.
        final smartWide = computeReaderInitialTransform(
          scaleType: ReaderScaleType.smartFit,
          zoomStart: ReaderZoomStart.right,
          direction: ReaderDirection.leftToRight,
          viewport: viewport,
          imageSize: wideImage,
          maxScaleMultiplier: 6.0,
        );
        expect(smartWide.scaleMultiplier, closeTo(4.0, 1e-6));
        expect(smartWide.position.dx, closeTo(-600.0, 1e-6));

        // Original size at dpr 2.0: logical width 800 / contained 400 = 2.0.
        final original = computeReaderInitialTransform(
          scaleType: ReaderScaleType.originalSize,
          zoomStart: ReaderZoomStart.center,
          direction: ReaderDirection.leftToRight,
          viewport: viewport,
          imageSize: wideImage,
          maxScaleMultiplier: 6.0,
          devicePixelRatio: 2.0,
        );
        expect(original.scaleMultiplier, closeTo(2.0, 1e-6));
        expect(original.position.dx, closeTo(0.0, 1e-6));
      },
    );

    test(
      'fitScreen with landscapeZoom zooms intact wide spreads to viewport height and respects zoomStart',
      () {
        const portraitViewport = Size(400, 800);
        const landscapeViewport = Size(900, 500);
        const wideImage = Size(1600, 800);
        const portraitImage = Size(600, 900);

        // Portrait viewport + wide image + landscapeZoom=true -> zooms to height (4.0x), LTR starts left (+600).
        final wideLtr = computeReaderInitialTransform(
          scaleType: ReaderScaleType.fitScreen,
          zoomStart: ReaderZoomStart.automatic,
          direction: ReaderDirection.leftToRight,
          viewport: portraitViewport,
          imageSize: wideImage,
          maxScaleMultiplier: 6.0,
          landscapeZoom: true,
        );
        expect(wideLtr.scaleMultiplier, closeTo(4.0, 1e-6));
        expect(wideLtr.position.dx, closeTo(600.0, 1e-6));
        expect(wideLtr.position.dy, closeTo(0.0, 1e-6));

        // RTL automatic aligns to right edge (-600).
        final wideRtl = computeReaderInitialTransform(
          scaleType: ReaderScaleType.fitScreen,
          zoomStart: ReaderZoomStart.automatic,
          direction: ReaderDirection.rightToLeft,
          viewport: portraitViewport,
          imageSize: wideImage,
          maxScaleMultiplier: 6.0,
          landscapeZoom: true,
        );
        expect(wideRtl.scaleMultiplier, closeTo(4.0, 1e-6));
        expect(wideRtl.position.dx, closeTo(-600.0, 1e-6));

        // Center zoomStart aligns to 0.
        final wideCenter = computeReaderInitialTransform(
          scaleType: ReaderScaleType.fitScreen,
          zoomStart: ReaderZoomStart.center,
          direction: ReaderDirection.rightToLeft,
          viewport: portraitViewport,
          imageSize: wideImage,
          maxScaleMultiplier: 6.0,
          landscapeZoom: true,
        );
        expect(wideCenter.scaleMultiplier, closeTo(4.0, 1e-6));
        expect(wideCenter.position.dx, closeTo(0.0, 1e-6));

        // landscapeZoom=false keeps wide image at 1.0x centered.
        final wideDisabled = computeReaderInitialTransform(
          scaleType: ReaderScaleType.fitScreen,
          zoomStart: ReaderZoomStart.automatic,
          direction: ReaderDirection.leftToRight,
          viewport: portraitViewport,
          imageSize: wideImage,
          maxScaleMultiplier: 6.0,
          landscapeZoom: false,
        );
        expect(wideDisabled.scaleMultiplier, closeTo(1.0, 1e-6));
        expect(wideDisabled.position, Offset.zero);

        // Portrait image is unaffected even when landscapeZoom=true.
        final portraitPage = computeReaderInitialTransform(
          scaleType: ReaderScaleType.fitScreen,
          zoomStart: ReaderZoomStart.automatic,
          direction: ReaderDirection.leftToRight,
          viewport: portraitViewport,
          imageSize: portraitImage,
          maxScaleMultiplier: 6.0,
          landscapeZoom: true,
        );
        expect(portraitPage.scaleMultiplier, closeTo(1.0, 1e-6));
        expect(portraitPage.position, Offset.zero);

        // Landscape viewport is a no-op (does not over-zoom wide image).
        final landscapeVp = computeReaderInitialTransform(
          scaleType: ReaderScaleType.fitScreen,
          zoomStart: ReaderZoomStart.automatic,
          direction: ReaderDirection.leftToRight,
          viewport: landscapeViewport,
          imageSize: wideImage,
          maxScaleMultiplier: 6.0,
          landscapeZoom: true,
        );
        expect(landscapeVp.scaleMultiplier, closeTo(1.0, 1e-6));
        expect(landscapeVp.position, Offset.zero);
      },
    );

    test(
      'computeReaderNextPanOffset returns null when unzoomed or invalid',
      () {
        const viewport = Size(400, 800);
        const wideImage = Size(1600, 800);

        expect(
          computeReaderNextPanOffset(
            scale: null,
            currentPosition: Offset.zero,
            viewport: viewport,
            imageSize: wideImage,
            direction: ReaderDirection.leftToRight,
            delta: 1,
          ),
          isNull,
        );
        expect(
          computeReaderNextPanOffset(
            scale: 1.0,
            currentPosition: Offset.zero,
            viewport: viewport,
            imageSize: wideImage,
            direction: ReaderDirection.leftToRight,
            delta: 1,
          ),
          isNull,
        );
        expect(
          computeReaderNextPanOffset(
            scale: 2.0,
            currentPosition: Offset.zero,
            viewport: viewport,
            imageSize: null,
            direction: ReaderDirection.leftToRight,
            delta: 1,
          ),
          isNull,
        );
        expect(
          computeReaderNextPanOffset(
            scale: 2.0,
            currentPosition: Offset.zero,
            viewport: viewport,
            imageSize: wideImage,
            direction: ReaderDirection.leftToRight,
            delta: 0,
          ),
          isNull,
        );
      },
    );

    test(
      'computeReaderNextPanOffset pans horizontal LTR and RTL overflow before turning',
      () {
        const viewport = Size(400, 800);
        // Contained is 400x200; at scale 4.0 -> 1600x800 -> overflowX = 600, overflowY = 0.
        const wideImage = Size(1600, 800);

        // LTR starts at left edge (+600), steps by -300 (75% of 400) until -600.
        var pos = const Offset(600, 0);
        final ltrSteps = <Offset>[];
        while (true) {
          final next = computeReaderNextPanOffset(
            scale: 4.0,
            currentPosition: pos,
            viewport: viewport,
            imageSize: wideImage,
            direction: ReaderDirection.leftToRight,
            delta: 1,
          );
          if (next == null) break;
          ltrSteps.add(next);
          pos = next;
        }
        expect(ltrSteps, const <Offset>[
          Offset(300, 0),
          Offset(0, 0),
          Offset(-300, 0),
          Offset(-600, 0),
        ]);

        // Near edge within epsilon returns null immediately.
        expect(
          computeReaderNextPanOffset(
            scale: 4.0,
            currentPosition: const Offset(-599.0, 0),
            viewport: viewport,
            imageSize: wideImage,
            direction: ReaderDirection.leftToRight,
            delta: 1,
          ),
          isNull,
        );

        // Backward LTR steps back toward +600.
        final backLtr = computeReaderNextPanOffset(
          scale: 4.0,
          currentPosition: const Offset(-600, 0),
          viewport: viewport,
          imageSize: wideImage,
          direction: ReaderDirection.leftToRight,
          delta: -1,
        );
        expect(backLtr, const Offset(-300, 0));

        // RTL starts at right edge (-600), steps by +300 until +600.
        var rtlPos = const Offset(-600, 0);
        final rtlSteps = <Offset>[];
        while (true) {
          final next = computeReaderNextPanOffset(
            scale: 4.0,
            currentPosition: rtlPos,
            viewport: viewport,
            imageSize: wideImage,
            direction: ReaderDirection.rightToLeft,
            delta: 1,
          );
          if (next == null) break;
          rtlSteps.add(next);
          rtlPos = next;
        }
        expect(rtlSteps, const <Offset>[
          Offset(-300, 0),
          Offset(0, 0),
          Offset(300, 0),
          Offset(600, 0),
        ]);

        // Backward RTL steps back toward -600.
        expect(
          computeReaderNextPanOffset(
            scale: 4.0,
            currentPosition: const Offset(600, 0),
            viewport: viewport,
            imageSize: wideImage,
            direction: ReaderDirection.rightToLeft,
            delta: -1,
          ),
          const Offset(300, 0),
        );
      },
    );

    test(
      'computeReaderNextPanOffset pans vertical overflow and 2D overflow across rows',
      () {
        const viewport = Size(400, 800);
        // Contained is 400x800; at scale 2.0 -> 800x1600 -> overflowX = 200, overflowY = 400.
        const matchingImage = Size(800, 1600);

        // LTR 2D: start at top-left (+200, +400), pan X to -200, then step Y down (-600 clamped to -200) and reset X to +200.
        final step1 = computeReaderNextPanOffset(
          scale: 2.0,
          currentPosition: const Offset(200, 400),
          viewport: viewport,
          imageSize: matchingImage,
          direction: ReaderDirection.leftToRight,
          delta: 1,
        );
        expect(step1, const Offset(-100, 400));

        final step2 = computeReaderNextPanOffset(
          scale: 2.0,
          currentPosition: step1!,
          viewport: viewport,
          imageSize: matchingImage,
          direction: ReaderDirection.leftToRight,
          delta: 1,
        );
        expect(step2, const Offset(-200, 400));

        final step3 = computeReaderNextPanOffset(
          scale: 2.0,
          currentPosition: step2!,
          viewport: viewport,
          imageSize: matchingImage,
          direction: ReaderDirection.leftToRight,
          delta: 1,
        );
        expect(step3, const Offset(200, -200));

        // Backward from start of row 2 returns to end of row 1.
        final backRow = computeReaderNextPanOffset(
          scale: 2.0,
          currentPosition: step3!,
          viewport: viewport,
          imageSize: matchingImage,
          direction: ReaderDirection.leftToRight,
          delta: -1,
        );
        expect(backRow, const Offset(-200, 400));

        // Top-to-bottom vertical overflow only.
        const tallImage = Size(
          600,
          1800,
        ); // contained 266.67x800, scale 1.5 -> 400x1200 -> overflowX=0, overflowY=200
        final ttbForward = computeReaderNextPanOffset(
          scale: 1.5,
          currentPosition: const Offset(0, 200),
          viewport: viewport,
          imageSize: tallImage,
          direction: ReaderDirection.topToBottom,
          delta: 1,
        );
        expect(ttbForward, const Offset(0, -200));
        expect(
          computeReaderNextPanOffset(
            scale: 1.5,
            currentPosition: ttbForward!,
            viewport: viewport,
            imageSize: tallImage,
            direction: ReaderDirection.topToBottom,
            delta: 1,
          ),
          isNull,
        );
      },
    );
  });

  group('ReaderScaleType and ReaderZoomStart persistence', () {
    Directory? tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('wnacg_scale_test_');
      await initStorage(root: tempDir!.path);
    });

    tearDown(() async {
      await closeStorage();
      if (tempDir != null && tempDir!.existsSync()) {
        await tempDir!.delete(recursive: true);
      }
    });

    test(
      'persists and reloads scale type, zoom start, and navigate pan',
      () async {
        await initReaderZoomScale();
        expect(currentReaderScaleType, ReaderScaleType.fitScreen);
        expect(currentReaderZoomStart, ReaderZoomStart.automatic);
        expect(currentReaderNavigatePan, isTrue);

        await setReaderScaleType(ReaderScaleType.smartFit);
        await setReaderZoomStart(ReaderZoomStart.right);
        await setReaderNavigatePan(false);

        await initReaderZoomScale();
        expect(currentReaderScaleType, ReaderScaleType.smartFit);
        expect(currentReaderZoomStart, ReaderZoomStart.right);
        expect(currentReaderNavigatePan, isFalse);

        resetReaderScaleConfigForTest();
        expect(currentReaderNavigatePan, isTrue);
      },
    );
  });

  group('ReaderScaleType and ReaderZoomStart widgets', () {
    test('readerScaleTypeUsesZoomStart gates fitScreen and stretch only', () {
      expect(readerScaleTypeUsesZoomStart(ReaderScaleType.fitScreen), isFalse);
      expect(readerScaleTypeUsesZoomStart(ReaderScaleType.stretch), isFalse);
      expect(readerScaleTypeUsesZoomStart(ReaderScaleType.fitWidth), isTrue);
      expect(readerScaleTypeUsesZoomStart(ReaderScaleType.fitHeight), isTrue);
      expect(readerScaleTypeUsesZoomStart(ReaderScaleType.smartFit), isTrue);
      expect(
        readerScaleTypeUsesZoomStart(ReaderScaleType.originalSize),
        isTrue,
      );
    });

    testWidgets('renders scale type and zoom start setting tiles', (
      tester,
    ) async {
      resetReaderScaleConfigForTest();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: <Widget>[
                readerScaleTypeSetting(),
                readerZoomStartSetting(),
              ],
            ),
          ),
        ),
      );
      expect(find.text('翻页缩放方式'), findsOneWidget);
      expect(find.text('适应屏幕'), findsOneWidget);
      expect(find.text('缩放起始位置'), findsOneWidget);
      expect(find.text('自动'), findsOneWidget);
    });

    testWidgets(
      'gates global readerZoomStartSetting on readerScaleTypeNotifier and readerLandscapeZoomNotifier with inline reason',
      (tester) async {
        resetReaderScaleConfigForTest();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                children: <Widget>[
                  readerScaleTypeSetting(),
                  readerLandscapeZoomSetting(),
                  readerZoomStartSetting(),
                ],
              ),
            ),
          ),
        );

        final tileFinder = find.byKey(
          const ValueKey<String>('settings_reader_zoom_start'),
        );
        // Default fitScreen + readerLandscapeZoom=true keeps zoomStart enabled.
        var tile = tester.widget<ListTile>(tileFinder);
        expect(tile.enabled, isTrue);
        expect(tile.onTap, isNotNull);

        // Turning off readerLandscapeZoom disables zoomStart in fitScreen.
        readerLandscapeZoomNotifier.value = false;
        await tester.pump();
        tile = tester.widget<ListTile>(tileFinder);
        expect(tile.enabled, isFalse);
        expect(tile.onTap, isNull);
        expect(
          find.text(readerZoomStartInactiveReason(ReaderScaleType.fitScreen)),
          findsOneWidget,
        );

        // Switching to stretch keeps tile disabled even if landscapeZoom is true.
        readerLandscapeZoomNotifier.value = true;
        readerScaleTypeNotifier.value = ReaderScaleType.stretch;
        await tester.pump();
        tile = tester.widget<ListTile>(tileFinder);
        expect(tile.enabled, isFalse);
        expect(tile.onTap, isNull);
        expect(
          find.text(readerZoomStartInactiveReason(ReaderScaleType.stretch)),
          findsOneWidget,
        );

        // Switching to fitWidth/fitHeight/smartFit/originalSize enables tile even with landscapeZoom off.
        readerLandscapeZoomNotifier.value = false;
        for (final activeType in const <ReaderScaleType>[
          ReaderScaleType.fitWidth,
          ReaderScaleType.fitHeight,
          ReaderScaleType.smartFit,
          ReaderScaleType.originalSize,
        ]) {
          readerScaleTypeNotifier.value = activeType;
          await tester.pump();
          tile = tester.widget<ListTile>(tileFinder);
          expect(tile.enabled, isTrue);
          expect(tile.onTap, isNotNull);
          expect(
            find.text(readerZoomStartInactiveReason(activeType)),
            findsNothing,
          );
        }
      },
    );

    testWidgets(
      'renders readerNavigatePanSetting and _SettingPanel navigate pan switch',
      (tester) async {
        late Directory dir;
        await tester.runAsync(() async {
          dir = await Directory.systemTemp.createTemp('wnacg_nav_pan_');
          await initStorage(root: dir.path);
          await initHost();
          await initRestorablePreferenceConfigs();
          await setNoReaderAnime(true);
          await setReaderType(ReaderType.gallery);
          await loadAppearance();
          await saveReduceAnimations(true);
        });
        try {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ListView(children: <Widget>[readerNavigatePanSetting()]),
              ),
            ),
          );
          expect(find.text('缩放时先平移再翻页'), findsOneWidget);
          expect(currentReaderNavigatePan, isTrue);

          await tester.tap(
            find.byKey(const ValueKey<String>('settings_reader_navigate_pan')),
          );
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pumpAndSettle();
          expect(currentReaderNavigatePan, isFalse);

          // Open ComicReaderScreen _SettingPanel and toggle back on.
          await tester.pumpWidget(
            MaterialApp(
              home: ComicReaderScreen(
                comic: const ComicSimple(
                  id: 951,
                  title: '缩放平移测试',
                  cover: 'wnacg-download://cover-951',
                  favouriteId: 0,
                ),
                fullScreenOnInit: false,
                loadResult: () async => ComicPagesResult(
                  pages: const <ComicPage>[
                    ComicPage(caption: 'P1', url: 'wnacg-download://p1'),
                    ComicPage(caption: 'P2', url: 'wnacg-download://p2'),
                  ],
                ),
              ),
            ),
          );
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 60)),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byTooltip('更多'));
          await tester.pumpAndSettle();

          final panTile = find.byKey(
            const ValueKey<String>('reader_setting_navigate_pan'),
          );
          const tabKeys = <String>[
            'reader_setting_tab_layout',
            'reader_setting_tab_display',
            'reader_setting_tab_controls',
          ];
          var foundPanTile = false;
          for (var i = 0; i < tabKeys.length; i++) {
            final scrollable = find.descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            );
            try {
              await tester.scrollUntilVisible(
                panTile,
                180,
                scrollable: scrollable.last,
                maxScrolls: 20,
              );
              await tester.pumpAndSettle();
              foundPanTile = true;
              break;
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
          expect(foundPanTile, isTrue);
          expect(panTile, findsOneWidget);

          await tester.tap(
            find.descendant(of: panTile, matching: find.byType(Switch)),
          );
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pumpAndSettle();
          expect(currentReaderNavigatePan, isTrue);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          await tester.runAsync(() async {
            resetReaderScaleConfigForTest();
            await closeStorage();
            if (dir.existsSync()) {
              await dir.delete(recursive: true);
            }
          });
        }
      },
    );
  });
}
