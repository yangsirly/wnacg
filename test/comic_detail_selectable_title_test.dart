import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/configs/appearance.dart' show AppAppearanceTheme;
import 'package:wnacg/screens/components/comic_detail_selectable_title.dart';

const _title =
    'An intentionally long title with several words to select and copy';
const _longTitle = '合成标题保持完整显示，缩窄再放大字号也应当可以换行阅读';
const _shortTitle = 'Short title';
const _mediumLongTitle = '中等偏长标题在右侧信息栏里自动略微缩小字号以完整排版显示';
const _extremeLongTitle =
    '超长极端标题测试第一段用于验证右侧信息栏自动适配最小可读字号并在默认折叠四行时提供轻量展开收起入口'
    '超长极端标题测试第二段用于验证折叠态长按直接选中全部未截断文本且不发生页面自动滚动跳动问题';
const _titleKey = ValueKey('synthetic title');
const _outsideTapKey = ValueKey('outside tap target');

class _RejectHttp extends HttpOverrides {
  int attempts = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('Synthetic selection fixture only.');
  }
}

Future<void> _mount(
  WidgetTester tester, {
  String title = _title,
  double width = 116,
  double? maxHeight,
  Size viewportSize = const Size(320, 640),
  double scale = 1,
  ScrollController? scrollController,
  bool includeScrollFiller = false,
  bool appReduceMotion = false,
  bool systemReduceMotion = false,
  bool darkTheme = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = viewportSize;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final Widget titleBox = ConstrainedBox(
    constraints: BoxConstraints(
      minWidth: width,
      maxWidth: width,
      minHeight: 0,
      maxHeight: maxHeight ?? double.infinity,
    ),
    child: ComicDetailSelectableTitle(title, key: _titleKey),
  );
  final Widget content = includeScrollFiller
      ? SingleChildScrollView(
          controller: scrollController,
          child: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  titleBox,
                  const SizedBox(height: 6),
                  const Text('上传者：测试作者', style: TextStyle(fontSize: 12)),
                  const SizedBox(key: _outsideTapKey, width: 240, height: 900),
                ],
              ),
            ),
          ),
        )
      : Align(
          alignment: Alignment.topLeft,
          child: Padding(padding: const EdgeInsets.all(28), child: titleBox),
        );
  final baseTheme = darkTheme
      ? ThemeData.dark()
      : ThemeData.light();
  await tester.pumpWidget(
    MaterialApp(
      theme: baseTheme.copyWith(
        platform: TargetPlatform.android,
        extensions: [AppAppearanceTheme(reduceAnimations: appReduceMotion)],
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          disableAnimations: systemReduceMotion,
        ),
        child: child!,
      ),
      home: Scaffold(body: content),
    ),
  );
}

Offset _rightHandleCenter(EditableTextState editable, TextSelection selection) {
  final render = editable.renderEditable;
  final controls = editable.widget.selectionControls!;
  final lineHeight = render.preferredLineHeight;
  final endpoint = render.getEndpointsForSelection(selection).last;
  return render.localToGlobal(endpoint.point) +
      controls.getHandleSize(lineHeight).center(Offset.zero) -
      controls.getHandleAnchor(TextSelectionHandleType.right, lineHeight);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  HttpOverrides? prior;
  late _RejectHttp guard;
  late int clipboardDataCalls;
  List<String>? mockCopiedTexts;
  setUp(() {
    expect(defaultTargetPlatform, TargetPlatform.android);
    prior = HttpOverrides.current;
    guard = _RejectHttp();
    HttpOverrides.global = guard;
    clipboardDataCalls = 0;
    mockCopiedTexts = null;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.hasStrings') return {'value': false};
      if (call.method == 'Clipboard.setData' && mockCopiedTexts != null) {
        final args = call.arguments as Map<Object?, Object?>;
        mockCopiedTexts!.add(args['text']! as String);
        return null;
      }
      if (call.method.startsWith('Clipboard.')) {
        clipboardDataCalls++;
        throw StateError('No clipboard data is allowed.');
      }
      return null;
    });
    expect(HttpOverrides.current, same(guard));
  });
  tearDown(() {
    try {
      expect(HttpOverrides.current, same(guard));
      expect(guard.attempts, 0);
      expect(clipboardDataCalls, 0);
      debugPrint(
        'TITLE_GUARD_HTTP=${guard.attempts} CLIPBOARD_DATA=$clipboardDataCalls',
      );
    } finally {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      HttpOverrides.global = prior;
    }
  });

  testWidgets('held press selects all and a native handle drag persists', (
    tester,
  ) async {
    await _mount(
      tester,
      width: 300,
      viewportSize: const Size(400, 640),
    );
    final finder = find.byType(EditableText);
    final editable = tester.state<EditableTextState>(finder);
    final full = TextSelection(baseOffset: 0, extentOffset: _title.length);
    Offset pressPoint() => tester.getTopLeft(finder) + const Offset(22, 10);

    final touch = await tester.startGesture(pressPoint());
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 30));
    await tester.pump();
    expect(editable.widget.controller.selection, full);
    await touch.up();
    await tester.pump();
    expect(editable.selectionOverlay?.handlesVisible, isTrue);

    await tester.pump(const Duration(milliseconds: 200));
    final render = editable.renderEditable;
    final controls = editable.widget.selectionControls!;
    final lineHeight = render.preferredLineHeight;
    final endpoint = render.getEndpointsForSelection(full).last;
    final handleCenter =
        render.localToGlobal(endpoint.point) +
        controls.getHandleSize(lineHeight).center(Offset.zero) -
        controls.getHandleAnchor(TextSelectionHandleType.right, lineHeight);
    await tester.dragFrom(handleCenter, const Offset(-60, 0));
    await tester.pump();
    final subset = editable.widget.controller.selection;
    expect(subset.start, 0);
    expect(subset.end, inExclusiveRange(0, _title.length));
    await tester.pump(const Duration(milliseconds: 200));
    expect(editable.widget.controller.selection, subset);

    final secondTouch = await tester.startGesture(pressPoint());
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 30));
    await tester.pump();
    expect(editable.widget.controller.selection, full);
    await secondTouch.up();
    await tester.pump();
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ordinary tap opens no custom dialog or keyboard', (
    tester,
  ) async {
    await _mount(
      tester,
      width: 300,
      viewportSize: const Size(400, 640),
    );
    final finder = find.byType(EditableText);
    expect(tester.widget<EditableText>(finder).readOnly, isTrue);
    await tester.tapAt(tester.getTopLeft(finder) + const Offset(22, 10));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'an unfocused narrow 2× title clips to 4 lines with fade and reveals all wrapped text on tap',
    (tester) async {
      await _mount(
        tester,
        width: 160,
        scale: 2,
        title: _longTitle,
        viewportSize: const Size(400, 640),
      );
      final semanticsHandle = tester.ensureSemantics();
      try {
        expect(find.byType(EditableText), findsNothing);
        expect(find.text('展开'), findsNothing);
        expect(find.text('收起'), findsNothing);
        final titleFinder = find.byKey(_titleKey);
        final collapsedRect = tester.getRect(titleFinder);
        final previewFinder = find.descendant(
          of: titleFinder,
          matching: find.text(_longTitle),
        );
        expect(previewFinder, findsOneWidget);
        final paragraph = tester.renderObject<RenderParagraph>(previewFinder);
        final painter = TextPainter(
          text: paragraph.text,
          textDirection: paragraph.textDirection,
          textScaler: paragraph.textScaler,
          textAlign: paragraph.textAlign,
          textWidthBasis: paragraph.textWidthBasis,
          locale: paragraph.locale,
          strutStyle: paragraph.strutStyle,
          maxLines: paragraph.maxLines,
        );
        final List<LineMetrics> lines;
        try {
          painter.layout(
            minWidth: paragraph.size.width,
            maxWidth: paragraph.size.width,
          );
          lines = painter.computeLineMetrics();
        } finally {
          painter.dispose();
        }
        expect(lines.length, greaterThan(4));
        final fourLineHeight = lines
            .take(4)
            .fold<double>(0, (sum, line) => sum + line.height);
        expect(collapsedRect.height, closeTo(fourLineHeight, 0.5));
        expect(paragraph.size.height, greaterThan(collapsedRect.height + 0.5));
        final previewRect = tester.getRect(previewFinder);

        final fadeFinder = find.byKey(comicDetailTitleTruncationFadeKey);
        expect(fadeFinder, findsOneWidget);
        expect(tester.widget<ShaderMask>(fadeFinder).blendMode, BlendMode.dstIn);
        final titleSemantics = find.bySemanticsLabel(
          RegExp(RegExp.escape(_longTitle)),
        );
        expect(titleSemantics, findsWidgets);
        expect(
          tester.getSemantics(titleSemantics.first).label,
          contains(_longTitle),
        );

        // Tap reveals the full wrapped, selectable text without reflowing the
        // collapsed header.
        await tester.tap(titleFinder);
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsOneWidget);
        expect(tester.getRect(titleFinder), collapsedRect);
        expect(tester.getRect(previewFinder), previewRect);
        expect(find.byKey(comicDetailTitleTruncationFadeKey), findsOneWidget);
        final editableFinder = find.byType(EditableText);
        expect(editableFinder, findsOneWidget);
        final editable = tester.state<EditableTextState>(editableFinder);
        expect(editable.widget.maxLines, isNull);
        expect(editable.widget.controller.text, _longTitle);
        final render = editable.renderEditable;
        expect(
          render.size.height,
          greaterThan(render.preferredLineHeight * 3),
        );
        final fullPosition = TextSelection(
          baseOffset: 0,
          extentOffset: _longTitle.length,
        );
        final endpoint = render
            .getEndpointsForSelection(fullPosition)
            .last
            .point;
        expect(endpoint.dy, lessThanOrEqualTo(render.size.height + .001));

        // Closing restores the clipped title without layout drift.
        await tester.tapAt(const Offset(380, 600));
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);
        expect(find.byType(EditableText), findsNothing);
        expect(tester.getRect(titleFinder), collapsedRect);
        expect(tester.getRect(previewFinder), previewRect);
        expect(find.byKey(comicDetailTitleTruncationFadeKey), findsOneWidget);
        expect(find.text('展开'), findsNothing);
        expect(find.text('收起'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'long press select-all persists across hold jitter, up settling, toolbar, and tap dismissal',
    (tester) async {
      await _mount(
        tester,
        width: 300,
        viewportSize: const Size(400, 640),
      );
      final finder = find.byType(EditableText);
      final editable = tester.state<EditableTextState>(finder);
      final full = TextSelection(baseOffset: 0, extentOffset: _title.length);
      final pressPoint = tester.getTopLeft(finder) + const Offset(22, 10);

      final touch = await tester.startGesture(pressPoint);
      await tester.pump(const Duration(milliseconds: 120));
      await touch.moveBy(const Offset(1.5, 0.5));
      await tester.pump(kLongPressTimeout);
      await tester.pump();
      expect(editable.widget.controller.selection, full);

      // Realistic touchscreen micro-jitter and drift while still holding the
      // same contact trigger LongPressMoveUpdate on Android.
      for (final delta in const [
        Offset(1.0, 0.5),
        Offset(2.5, -1.0),
        Offset(-3.0, 1.5),
        Offset(10.0, 2.0),
      ]) {
        await touch.moveBy(delta);
        await tester.pump(const Duration(milliseconds: 30));
        expect(editable.widget.controller.selection, full);
      }

      await touch.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(editable.widget.controller.selection, full);
      expect(editable.selectionOverlay?.handlesVisible, isTrue);
      expect(editable.selectionOverlay?.toolbarIsVisible, isTrue);
      expect(find.text('Copy'), findsOneWidget);
      expect(tester.testTextInput.isVisible, isFalse);

      // Tapping on the title dismisses selection cleanly.
      await tester.tapAt(pressPoint);
      await tester.pump();
      expect(editable.widget.controller.selection.isCollapsed, isTrue);
      expect(editable.widget.focusNode.hasFocus, isFalse);
      expect(editable.selectionOverlay?.handlesVisible ?? false, isFalse);
      expect(editable.selectionOverlay?.toolbarIsVisible ?? false, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'handle adjustment after jittery long press copies adjusted range via mock channel only',
    (tester) async {
      final copied = <String>[];
      mockCopiedTexts = copied;
      await _mount(
        tester,
        width: 300,
        viewportSize: const Size(400, 640),
      );
      final finder = find.byType(EditableText);
      final editable = tester.state<EditableTextState>(finder);
      final full = TextSelection(baseOffset: 0, extentOffset: _title.length);
      final pressPoint = tester.getTopLeft(finder) + const Offset(22, 10);

      final touch = await tester.startGesture(pressPoint);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 30));
      await touch.moveBy(const Offset(2.0, 1.0));
      await tester.pump(const Duration(milliseconds: 30));
      await touch.moveBy(const Offset(-1.5, 1.0));
      await tester.pump(const Duration(milliseconds: 30));
      expect(editable.widget.controller.selection, full);
      await touch.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      await tester.dragFrom(
        _rightHandleCenter(editable, full),
        const Offset(-60, 0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final subset = editable.widget.controller.selection;
      expect(subset.start, 0);
      expect(subset.end, inExclusiveRange(0, _title.length));
      expect(find.text('Copy'), findsOneWidget);

      await tester.tap(find.text('Copy'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(copied, [subset.textInside(_title)]);
      expect(editable.widget.controller.selection.isCollapsed, isTrue);
      expect(editable.selectionOverlay?.toolbarIsVisible ?? false, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('measured width boundary toggles inline and collapsed title', (
    tester,
  ) async {
    await _mount(tester, width: 320, viewportSize: const Size(400, 640));
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    expect(editable.widget.controller.text, _title);
    expect(find.text('展开'), findsNothing);
    expect(find.text('收起'), findsNothing);
    expect(find.byKey(comicDetailTitleTruncationFadeKey), findsNothing);
    expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);

    await _mount(tester, width: 200, viewportSize: const Size(400, 640));
    final semanticsHandle = tester.ensureSemantics();
    try {
      expect(find.byType(EditableText), findsNothing);
      expect(find.text('展开'), findsNothing);
      expect(find.text('收起'), findsNothing);
      final fadeFinder = find.byKey(comicDetailTitleTruncationFadeKey);
      expect(fadeFinder, findsOneWidget);
      expect(tester.widget<ShaderMask>(fadeFinder).blendMode, BlendMode.dstIn);
      final titleFinder = find.byKey(_titleKey);
      final collapsedRect = tester.getRect(titleFinder);
      final titleSemantics = find.bySemanticsLabel(
        RegExp(RegExp.escape(_title)),
      );
      expect(titleSemantics, findsWidgets);
      final node = tester.getSemantics(titleSemantics.first);
      expect(node.label, contains(_title));
      expect(
        node.getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );

      node.owner!.performAction(node.id, SemanticsAction.tap);
      await tester.pumpAndSettle();
      expect(find.byKey(comicDetailTitleFloatingLayerKey), findsOneWidget);
      final revealed = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      expect(revealed.widget.controller.text, _title);
      expect(revealed.widget.maxLines, isNull);
      expect(tester.getRect(titleFinder), collapsedRect);
      expect(find.text('展开'), findsNothing);
      expect(find.text('收起'), findsNothing);

      await tester.tapAt(const Offset(380, 600));
      await tester.pumpAndSettle();
      expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);
      expect(find.byType(EditableText), findsNothing);
      expect(tester.getRect(titleFinder), collapsedRect);
      expect(fadeFinder, findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      semanticsHandle.dispose();
    }
  });

  testWidgets(
    'adaptive font steps down from 18 toward legible 15 and respects text scaling',
    (tester) async {
      await _mount(tester, width: 160, title: _shortTitle);
      final shortEditable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      expect(shortEditable.widget.style.fontSize, 18);
      expect(shortEditable.widget.textScaler, isNull);
      expect(find.text('展开'), findsNothing);
      final baseLineHeight = shortEditable.renderEditable.preferredLineHeight;

      await _mount(tester, width: 160, title: _mediumLongTitle);
      final mediumEditable = tester.widget<EditableText>(
        find.byType(EditableText),
      );
      expect(mediumEditable.style.fontSize, inInclusiveRange(15, 17));
      expect(mediumEditable.maxLines, isNull);
      expect(find.text('展开'), findsNothing);

      await _mount(tester, width: 160, scale: 1.5, title: _shortTitle);
      final scaledEditable = tester.state<EditableTextState>(
        find.byType(EditableText),
      );
      expect(scaledEditable.widget.textScaler, isNull);
      expect(
        scaledEditable.renderEditable.preferredLineHeight,
        greaterThan(baseLineHeight),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a modest size step removes one orphan glyph without capping scale', (
    tester,
  ) async {
    const title = 'WWWWWWWWW';
    await _mount(tester, title: title, width: 240);
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    final painter = TextPainter(
      text: TextSpan(text: title, style: editable.widget.style),
      textDirection: TextDirection.ltr,
    );
    late double width;
    try {
      painter.layout();
      // Between the full widths at 17 and 18, including the editable caret gap.
      width = painter.width * 17.5 / 18 + 3;
    } finally {
      painter.dispose();
    }
    await _mount(tester, title: title, width: width);
    expect(editable.widget.style.fontSize, 17);
    expect(
      editable.renderEditable.size.height,
      closeTo(editable.renderEditable.preferredLineHeight, 0.5),
    );
    final lineHeight = editable.renderEditable.preferredLineHeight;
    await _mount(tester, title: title, width: width, scale: 2);
    expect(editable.widget.textScaler, isNull);
    expect(editable.widget.controller.text, title);
    expect(editable.renderEditable.preferredLineHeight, greaterThan(lineHeight));
    expect(editable.renderEditable.size.height, greaterThan(lineHeight * 2));
    expect(tester.takeException(), isNull);
  });

  for (final systemReduceMotion in [false, true]) {
    testWidgets(
      '${systemReduceMotion ? 'system' : 'in-app'} reduced motion snaps floating title layer',
      (tester) async {
        await _mount(
          tester,
          width: 160,
          title: _extremeLongTitle,
          appReduceMotion: !systemReduceMotion,
          systemReduceMotion: systemReduceMotion,
        );
        final titleFinder = find.byKey(_titleKey);
        final collapsedHeight = tester.getSize(titleFinder).height;
        expect(find.text('展开'), findsNothing);
        expect(find.byKey(comicDetailTitleTruncationFadeKey), findsOneWidget);
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);

        await tester.tap(titleFinder);
        await tester.pump();
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsOneWidget);
        expect(
          tester.getSize(find.byKey(comicDetailTitleFloatingLayerKey)).height,
          greaterThan(collapsedHeight),
        );
        expect(tester.getSize(titleFinder).height, closeTo(collapsedHeight, 0.5));

        await tester.tapAt(const Offset(260, 420));
        await tester.pump();
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);
        expect(tester.getSize(titleFinder).height, closeTo(collapsedHeight, 0.5));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'semantics long press opens full floating selection with adjustable handles and Copy while reveal remains available',
    (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      try {
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);
        final copied = <String>[];
        mockCopiedTexts = copied;

        // First confirm inline non-truncated accessibility reveal still works.
        await _mount(
          tester,
          width: 160,
          title: _mediumLongTitle,
          scrollController: scrollController,
          includeScrollFiller: true,
        );
        final inlineEditable = tester.state<EditableTextState>(
          find.byType(EditableText),
        );
        scrollController.jumpTo(140);
        await tester.pump();
        inlineEditable.renderEditable.showOnScreen(
          rect: const Rect.fromLTWH(0, 0, 20, 20),
        );
        await tester.pumpAndSettle();
        expect(scrollController.offset, lessThan(140));
        scrollController.jumpTo(0);
        await tester.pump();

        // Now exercise semantics long press on a truncated title.
        await _mount(
          tester,
          width: 160,
          title: _extremeLongTitle,
          scrollController: scrollController,
          includeScrollFiller: true,
        );
        final collapsedHeight = tester.getSize(find.byKey(_titleKey)).height;

        final longPressSemantics = find.byWidgetPredicate(
          (widget) =>
              widget is Semantics && widget.properties.onLongPress != null,
        );
        final node = tester.getSemantics(longPressSemantics);
        expect(
          node.getSemanticsData().hasAction(SemanticsAction.longPress),
          isTrue,
        );
        // No pointer down: exercise the actual accessibility action.
        node.owner!.performAction(node.id, SemanticsAction.longPress);
        await tester.pump();
        final full = TextSelection(
          baseOffset: 0,
          extentOffset: _extremeLongTitle.length,
        );
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsOneWidget);
        final editable = tester.state<EditableTextState>(
          find.byType(EditableText),
        );
        expect(editable.widget.controller.selection, full);
        expect(
          tester.getSize(find.byKey(_titleKey)).height,
          closeTo(collapsedHeight, 0.5),
        );
        await tester.pumpAndSettle();
        expect(editable.selectionOverlay?.handlesVisible, isTrue);
        expect(editable.selectionOverlay?.toolbarIsVisible, isTrue);
        expect(find.text('Copy'), findsOneWidget);

        await tester.dragFrom(
          _rightHandleCenter(editable, full),
          const Offset(-40, -40),
        );
        await tester.pumpAndSettle();
        final subset = editable.widget.controller.selection;
        expect(subset.start, 0);
        expect(subset.end, inExclusiveRange(0, _extremeLongTitle.length));
        expect(editable.selectionOverlay?.handlesVisible, isTrue);
        expect(find.text('Copy'), findsOneWidget);
        await tester.tap(find.text('Copy'));
        await tester.pumpAndSettle();
        expect(copied, [subset.textInside(_extremeLongTitle)]);
        expect(editable.widget.controller.selection.isCollapsed, isTrue);
        expect(tester.testTextInput.isVisible, isFalse);
        expect(tester.takeException(), isNull);
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'truncated extreme title uses subtle fade, floats without reflow, dismisses via outside/back, and selects full text on long press',
    (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      try {
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        await _mount(
          tester,
          width: 160,
          title: _extremeLongTitle,
          scrollController: scrollController,
          includeScrollFiller: true,
        );
        final titleFinder = find.byKey(_titleKey);
        final uploaderFinder = find.text('上传者：测试作者');
        final full = TextSelection(
          baseOffset: 0,
          extentOffset: _extremeLongTitle.length,
        );

        expect(scrollController.position.maxScrollExtent, greaterThan(200));
        expect(find.text('展开'), findsNothing);
        expect(find.text('收起'), findsNothing);
        expect(find.byKey(comicDetailTitleTruncationFadeKey), findsOneWidget);
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);
        final collapsedTitleSemantics = find.bySemanticsLabel(
          RegExp(RegExp.escape(_extremeLongTitle)),
        );
        expect(collapsedTitleSemantics, findsWidgets);
        expect(
          tester.getSemantics(collapsedTitleSemantics.first).label,
          contains(_extremeLongTitle),
        );

        final collapsedRect = tester.getRect(titleFinder);
        final uploaderBefore = tester.getRect(uploaderFinder);

        // Tap opens anchored floating layer without moving underlying layout.
        await tester.tap(titleFinder);
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsOneWidget);
        final floatingRect = tester.getRect(
          find.byKey(comicDetailTitleFloatingLayerKey),
        );
        expect(floatingRect.height, greaterThan(collapsedRect.height));
        expect(tester.getRect(titleFinder), collapsedRect);
        expect(tester.getRect(uploaderFinder), uploaderBefore);
        expect(scrollController.offset, 0.0);
        final openEditable = tester.state<EditableTextState>(
          find.byType(EditableText),
        );
        expect(openEditable.widget.style.fontSize, 15);
        expect(openEditable.widget.maxLines, isNull);
        expect(openEditable.widget.controller.text, _extremeLongTitle);
        expect(
          tester.getSemantics(find.byType(EditableText)).value,
          _extremeLongTitle,
        );

        // Outside tap dismisses floating layer cleanly.
        await tester.tapAt(const Offset(260, 420));
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);
        expect(tester.getRect(titleFinder), collapsedRect);
        expect(tester.getRect(uploaderFinder), uploaderBefore);

        // Re-open and dismiss via Back without popping the route.
        await tester.tap(titleFinder);
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsOneWidget);
        await Navigator.of(tester.element(titleFinder)).maybePop();
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);
        expect(titleFinder, findsOneWidget);
        expect(tester.getRect(titleFinder), collapsedRect);
        expect(tester.getRect(uploaderFinder), uploaderBefore);

        // Long-pressing while collapsed opens floating layer immediately,
        // selects the full untruncated title, survives hold jitter, supports
        // handle drag + copy, and avoids layout/scroll jump.
        final copied = <String>[];
        mockCopiedTexts = copied;
        final pressPoint = collapsedRect.topLeft + const Offset(22, 10);
        final touch = await tester.startGesture(pressPoint);
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 30));
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsOneWidget);
        final editable = tester.state<EditableTextState>(
          find.byType(EditableText),
        );
        expect(editable.widget.controller.selection, full);
        expect(tester.getRect(titleFinder), collapsedRect);
        expect(tester.getRect(uploaderFinder), uploaderBefore);
        final snappedFloatingHeight = tester
            .getSize(find.byKey(comicDetailTitleFloatingLayerKey))
            .height;
        expect(
          snappedFloatingHeight,
          greaterThanOrEqualTo(editable.renderEditable.size.height),
        );

        await touch.moveBy(const Offset(2.0, 1.0));
        await tester.pump(const Duration(milliseconds: 30));
        expect(
          tester.getSize(find.byKey(comicDetailTitleFloatingLayerKey)).height,
          snappedFloatingHeight,
        );
        await touch.moveBy(const Offset(-2.5, 1.5));
        await tester.pump(const Duration(milliseconds: 30));
        expect(editable.widget.controller.selection, full);
        await touch.up();
        await tester.pumpAndSettle();

        expect(editable.widget.controller.selection, full);
        expect(editable.selectionOverlay?.handlesVisible, isTrue);
        expect(editable.selectionOverlay?.toolbarIsVisible, isTrue);
        expect(find.text('Copy'), findsOneWidget);
        expect(tester.getRect(uploaderFinder), uploaderBefore);
        expect(scrollController.offset, 0.0);

        await tester.dragFrom(
          _rightHandleCenter(editable, full),
          const Offset(-40, -40),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        final subset = editable.widget.controller.selection;
        expect(subset.start, 0);
        expect(subset.end, inExclusiveRange(0, _extremeLongTitle.length));
        expect(find.text('Copy'), findsOneWidget);
        expect(scrollController.offset, 0.0);

        await tester.tap(find.text('Copy'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(copied, [subset.textInside(_extremeLongTitle)]);
        expect(editable.widget.controller.selection.isCollapsed, isTrue);
        expect(editable.selectionOverlay?.toolbarIsVisible ?? false, isFalse);
        expect(scrollController.offset, 0.0);

        // Re-select inside floating layer and dismiss via outside tap.
        final secondTouch = await tester.startGesture(pressPoint);
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 30));
        await secondTouch.up();
        await tester.pumpAndSettle();
        expect(editable.widget.controller.selection, full);

        await tester.tapAt(const Offset(260, 420));
        await tester.pumpAndSettle();
        expect(find.byKey(comicDetailTitleFloatingLayerKey), findsNothing);
        expect(tester.getRect(titleFinder), collapsedRect);
        expect(tester.getRect(uploaderFinder), uploaderBefore);
        expect(scrollController.offset, 0.0);
        expect(tester.takeException(), isNull);
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'floating layer clamps safely in narrow short viewport, dark mode, and large text scaling',
    (tester) async {
      await _mount(
        tester,
        width: 150,
        maxHeight: 54,
        viewportSize: const Size(320, 260),
        scale: 1.5,
        darkTheme: true,
        title: _extremeLongTitle,
      );
      final titleFinder = find.byKey(_titleKey);
      final collapsedRect = tester.getRect(titleFinder);
      expect(collapsedRect.height, lessThanOrEqualTo(54.5));
      expect(find.byKey(comicDetailTitleTruncationFadeKey), findsOneWidget);
      expect(find.text('展开'), findsNothing);

      await tester.tap(titleFinder);
      await tester.pumpAndSettle();

      final floatingFinder = find.byKey(comicDetailTitleFloatingLayerKey);
      expect(floatingFinder, findsOneWidget);
      final floatingRect = tester.getRect(floatingFinder);
      expect(floatingRect.left, greaterThanOrEqualTo(0));
      expect(floatingRect.top, greaterThanOrEqualTo(0));
      expect(floatingRect.right, lessThanOrEqualTo(320));
      expect(floatingRect.bottom, lessThanOrEqualTo(260));
      expect(tester.getRect(titleFinder), collapsedRect);
      expect(
        find.descendant(
          of: floatingFinder,
          matching: find.byType(SingleChildScrollView),
        ),
        findsOneWidget,
      );

      await Navigator.of(tester.element(titleFinder)).maybePop();
      await tester.pumpAndSettle();
      expect(floatingFinder, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
