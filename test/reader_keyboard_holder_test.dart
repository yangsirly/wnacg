import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/comic_reader_screen.dart';

void main() {
  final isDesktop = Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  testWidgets(
    'readerKeyboardHolder dispatches UP/DOWN on arrow keys and ignores unrelated keys on desktop',
    (WidgetTester tester) async {
      final events = <String>[];
      final unsubscribe = debugListenReaderControllerEvent(events.add);
      addTearDown(unsubscribe);

      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: readerKeyboardHolder(
              const SizedBox.expand(),
              focusNode: focusNode,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(KeyboardListener), findsOneWidget);
      expect(focusNode.hasFocus, isTrue);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
      expect(events, <String>['UP', 'UP']);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
      expect(events, <String>['UP', 'UP', 'DOWN', 'DOWN']);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      expect(events, <String>['UP', 'UP', 'DOWN', 'DOWN']);
    },
    skip: !isDesktop,
  );
}
