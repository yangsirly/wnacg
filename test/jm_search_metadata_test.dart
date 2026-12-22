import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/components/jm_search_metadata.dart';

const _title = 'SeaTitle';
const _author = 'LinQing';

void main() {
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.hasStrings') {
        return const <String, dynamic>{'value': false};
      }
      if (call.method == 'Clipboard.getData') {
        return const <String, dynamic>{'text': null};
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('original title follows trimmed equality; blank author is omitted', (
    tester,
  ) async {
    final controller = TextEditingController(text: _title);
    try {
      await _pump(tester, controller, _author);
      _expectOriginal(false);
      expect(find.text('作者：$_author'), findsOneWidget);

      controller.text = '$_title more';
      await tester.pump();
      _expectOriginal(true);
      expect(find.text('作者：$_author'), findsOneWidget);

      controller.text = _title;
      await tester.pump();
      _expectOriginal(false);

      controller.text = '  $_title  ';
      await tester.pump();
      _expectOriginal(false);
      expect(find.text('作者：$_author'), findsOneWidget);

      await _pump(tester, controller, null);
      expect(find.textContaining('作者：'), findsNothing);
      await _pump(tester, controller, '');
      expect(find.textContaining('作者：'), findsNothing);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    }
  });

  testWidgets('long press selects the original title value', (tester) async {
    final controller = TextEditingController(text: '$_title more');
    try {
      await _pump(tester, controller, _author);
      _expectOriginal(true);
      await _longPressValue(tester, 'JM 原标题：$_title', _title);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    }
  });

  testWidgets('long press selects the author when the original title is hidden', (
    tester,
  ) async {
    final controller = TextEditingController(text: '  $_title  ');
    try {
      await _pump(tester, controller, _author);
      _expectOriginal(false);
      await _longPressValue(tester, '作者：$_author', _author);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    }
  });
}

void _expectOriginal(bool shown) {
  expect(find.text('JM 原标题：$_title'), shown ? findsOneWidget : findsNothing);
}

Future<void> _pump(
  WidgetTester tester,
  TextEditingController controller,
  String? author,
) {
  return tester.pumpWidget(MaterialApp(
    theme: ThemeData(platform: TargetPlatform.android),
    home: Scaffold(
      body: JmSearchMetadata(
        title: _title,
        author: author,
        titleController: controller,
      ),
    ),
  ));
}

Future<void> _longPressValue(
  WidgetTester tester,
  String line,
  String value,
) async {
  final finder = find.text(line);
  expect(finder, findsOneWidget);
  final paragraphFinder = find.descendant(
    of: finder,
    matching: find.byType(RichText),
  );
  expect(paragraphFinder, findsOneWidget);
  final before = tester.renderObject<RenderParagraph>(paragraphFinder);
  final start = before.text.toPlainText().indexOf(value) + 1;
  expect(start, greaterThan(0));
  final boxes = before.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: start + 1),
  );
  expect(boxes, isNotEmpty);
  await tester.longPressAt(before.localToGlobal(boxes.first.toRect().center));
  await tester.pump();

  final paragraph = tester.renderObject<RenderParagraph>(paragraphFinder);
  final plain = paragraph.text.toPlainText();
  expect(
    paragraph.selections
        .where((selection) => selection.isValid && !selection.isCollapsed)
        .map((selection) => selection.textInside(plain)),
    <String>[value],
  );
}
