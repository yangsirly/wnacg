import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/configs/reader_direction.dart';
import 'package:wnacg/configs/reader_zoom_scale.dart';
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

    test('persists and reloads scale type and zoom start', () async {
      await initReaderZoomScale();
      expect(currentReaderScaleType, ReaderScaleType.fitScreen);
      expect(currentReaderZoomStart, ReaderZoomStart.automatic);

      await setReaderScaleType(ReaderScaleType.smartFit);
      await setReaderZoomStart(ReaderZoomStart.right);

      await initReaderZoomScale();
      expect(currentReaderScaleType, ReaderScaleType.smartFit);
      expect(currentReaderZoomStart, ReaderZoomStart.right);
    });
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
      'gates global readerZoomStartSetting on readerScaleTypeNotifier with inline reason',
      (tester) async {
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

        final tileFinder = find.byKey(
          const ValueKey<String>('settings_reader_zoom_start'),
        );
        var tile = tester.widget<ListTile>(tileFinder);
        expect(tile.enabled, isFalse);
        expect(tile.onTap, isNull);
        expect(
          find.text(readerZoomStartInactiveReason(ReaderScaleType.fitScreen)),
          findsOneWidget,
        );

        // Switching to stretch keeps tile disabled with updated reason.
        readerScaleTypeNotifier.value = ReaderScaleType.stretch;
        await tester.pump();
        tile = tester.widget<ListTile>(tileFinder);
        expect(tile.enabled, isFalse);
        expect(tile.onTap, isNull);
        expect(
          find.text(readerZoomStartInactiveReason(ReaderScaleType.stretch)),
          findsOneWidget,
        );

        // Switching to fitWidth immediately enables tile and hides inactive reason.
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
  });
}
