import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_view/photo_view.dart';
import 'package:wnacg/screens/file_photo_view_screen.dart';

import '../tool/synthetic_png.dart';

List<int> _createSolidPng({
  required int width,
  required int height,
  int r = 120,
  int g = 180,
  int b = 220,
}) => encodeSolidRgbPng(width: width, height: height, r: r, g: g, b: b);

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxPumps = 80,
}) async {
  for (var i = 0; i < maxPumps; i++) {
    if (condition()) {
      return;
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(condition(), isTrue);
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('file_photo_view_test_');
  });

  tearDown(() async {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
    'back button respects SafeArea insets, has >=48x48dp hit box, tooltip, semantics, Material ripple surface, and pops route',
    (WidgetTester tester) async {
      final imageFile = File('${tempDir.path}/valid.png');
      await tester.runAsync(() async {
        await imageFile.writeAsBytes(
          _createSolidPng(width: 64, height: 64),
          flush: true,
        );
      });

      final semanticsHandle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(412, 915),
              padding: EdgeInsets.only(top: 54, left: 12),
              viewPadding: EdgeInsets.only(top: 54, left: 12),
            ),
            child: MaterialApp(
              home: Builder(
                builder: (BuildContext context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => FilePhotoViewScreen(imageFile.path),
                          ),
                        );
                      },
                      child: const Text('打开预览'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开预览'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));

        expect(find.byType(FilePhotoViewScreen), findsOneWidget);

        final backButtonFinder = find.byKey(
          const ValueKey<String>('file_photo_view_back_button'),
        );
        expect(backButtonFinder, findsOneWidget);

        // SafeArea clearance below simulated top/left cutout & status bar.
        final backRect = tester.getRect(backButtonFinder);
        expect(backRect.top, greaterThanOrEqualTo(54.0));
        expect(backRect.left, greaterThanOrEqualTo(12.0));

        // Minimum 48x48dp accessible hit target.
        expect(backRect.width, greaterThanOrEqualTo(48.0));
        expect(backRect.height, greaterThanOrEqualTo(48.0));

        // Localized tooltip & semantics.
        expect(find.byTooltip('返回'), findsOneWidget);
        expect(find.bySemanticsLabel('返回'), findsOneWidget);

        // Material surface ancestor with visible ripple (no opaque Container over InkWell).
        final materialFinder = find.ancestor(
          of: backButtonFinder,
          matching: find.byType(Material),
        );
        expect(materialFinder, findsWidgets);
        final backMaterial = tester.widget<Material>(materialFinder.first);
        expect(backMaterial.color, isNotNull);
        expect(backMaterial.color!.a, greaterThan(0));
        expect(backMaterial.clipBehavior, Clip.antiAlias);
        expect(
          find.descendant(
            of: backButtonFinder,
            matching: find.byWidgetPredicate(
              (Widget widget) => widget is InkResponse,
            ),
          ),
          findsOneWidget,
        );

        // Tapping back button dismisses the preview route cleanly.
        await tester.tap(backButtonFinder);
        await tester.pumpAndSettle();
        expect(find.byType(FilePhotoViewScreen), findsNothing);
        expect(find.text('打开预览'), findsOneWidget);
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'shows localized loading indicator before image finishes decoding',
    (WidgetTester tester) async {
      final imageFile = File('${tempDir.path}/loading.png');
      await tester.runAsync(() async {
        await imageFile.writeAsBytes(
          _createSolidPng(width: 48, height: 48),
          flush: true,
        );
      });

      await tester.pumpWidget(
        MaterialApp(home: FilePhotoViewScreen(imageFile.path)),
      );

      // Immediately after initial pump, loadingBuilder is rendered.
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('正在加载图片...'), findsOneWidget);

      await _pumpUntil(tester, () => find.text('正在加载图片...').evaluate().isEmpty);
      expect(find.text('图片加载失败'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'shows localized error panel without raw paths or exception names on 0-byte file and recovers on retry',
    (WidgetTester tester) async {
      final emptyFile = File('${tempDir.path}/secret_empty_page.png');
      await tester.runAsync(() async {
        await emptyFile.writeAsBytes(const <int>[], flush: true);
      });

      await tester.pumpWidget(
        MaterialApp(home: FilePhotoViewScreen(emptyFile.path)),
      );

      await _pumpUntil(tester, () => find.text('图片加载失败').evaluate().isNotEmpty);

      expect(find.byIcon(Icons.broken_image), findsNothing);
      expect(find.text('图片加载失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('返回'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Ensure no raw file path or exception class name leaks into UI text.
      final renderedTexts = tester
          .widgetList<Text>(find.byType(Text))
          .map((Text t) => t.data ?? '')
          .join(' ');
      expect(renderedTexts, isNot(contains(emptyFile.path)));
      expect(renderedTexts, isNot(contains('secret_empty_page.png')));
      expect(renderedTexts, isNot(contains('StateError')));
      expect(renderedTexts, isNot(contains('Exception')));

      // Replace the empty file with valid PNG bytes and tap 重试.
      await tester.runAsync(() async {
        await emptyFile.writeAsBytes(
          _createSolidPng(width: 40, height: 30, r: 80, g: 160, b: 240),
          flush: true,
        );
      });

      await tester.tap(find.text('重试'));
      await _pumpUntil(
        tester,
        () =>
            find.text('图片加载失败').evaluate().isEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty,
      );

      expect(find.byType(PhotoView), findsOneWidget);
      expect(find.text('图片加载失败'), findsNothing);
      expect(find.byIcon(Icons.broken_image), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'shows localized error panel on corrupt file and error panel back button pops route',
    (WidgetTester tester) async {
      final corruptFile = File('${tempDir.path}/corrupt_page.png');
      await tester.runAsync(() async {
        await corruptFile.writeAsBytes(const <int>[
          1,
          2,
          3,
          4,
          5,
          6,
          7,
          8,
        ], flush: true);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (BuildContext context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => FilePhotoViewScreen(corruptFile.path),
                      ),
                    );
                  },
                  child: const Text('打开损坏图片'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开损坏图片'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      await _pumpUntil(tester, () => find.text('图片加载失败').evaluate().isNotEmpty);

      expect(find.byIcon(Icons.broken_image), findsNothing);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('返回'), findsOneWidget);
      expect(tester.takeException(), isNull);

      final renderedTexts = tester
          .widgetList<Text>(find.byType(Text))
          .map((Text t) => t.data ?? '')
          .join(' ');
      expect(renderedTexts, isNot(contains(corruptFile.path)));
      expect(renderedTexts, isNot(contains('corrupt_page.png')));
      expect(renderedTexts, isNot(contains('Exception')));

      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();

      expect(find.byType(FilePhotoViewScreen), findsNothing);
      expect(find.text('打开损坏图片'), findsOneWidget);
    },
  );
}
