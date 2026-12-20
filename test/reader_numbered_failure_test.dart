import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/components/images.dart' show buildError;

void _guardedTest(String name, Future<void> Function(WidgetTester) body) {
  testWidgets(name, (tester) async {
    var http = 0;
    var files = 0;
    await IOOverrides.runZoned(
      () => HttpOverrides.runZoned(
        () async {
          final semantics = tester.ensureSemantics();
          try {
            await body(tester);
          } finally {
            semantics.dispose();
          }
        },
        createHttpClient: (_) {
          http++;
          throw StateError('HTTP is not allowed in presenter tests');
        },
      ),
      createFile: (_) {
        files++;
        throw StateError('File creation is not allowed in presenter tests');
      },
    );
    expect(http, 0);
    expect(files, 0);
  });
}

Widget _host(Widget child, {double scale = 1}) => MaterialApp(
  home: Scaffold(
    body: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(scale)),
      child: Center(child: child),
    ),
  ),
);

void main() {
  _guardedTest('generic errors preserve existing manual retry', (tester) async {
    var retries = 0;
    await tester.pumpWidget(
      _host(buildError(110, 100, onRetry: () => retries++)),
    );
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.textContaining('页'), findsNothing);
    expect(retries, 0);
    await tester.tap(find.text('重试'));
    expect(retries, 1);
  });

  _guardedTest('numbered siblings retry only the selected page', (
    tester,
  ) async {
    final retries = [0, 0];
    await tester.pumpWidget(
      _host(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            buildError(
              130,
              100,
              readerPageNumber: 5,
              onRetry: () => retries[0]++,
            ),
            buildError(
              130,
              100,
              readerPageNumber: 6,
              onRetry: () => retries[1]++,
            ),
          ],
        ),
      ),
    );
    expect(find.text('第 5 页'), findsOneWidget);
    expect(find.text('第 6 页'), findsOneWidget);
    final target = find.bySemanticsLabel('第 6 页加载失败');
    expect(target, findsOneWidget);
    expect(
      tester
          .getSemantics(target)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isTrue,
    );
    await tester.pump(const Duration(seconds: 3));
    expect(retries, [0, 0]);
    await tester.tap(target);
    expect(retries, [0, 1]);
    expect(find.text('第 5 页'), findsOneWidget);
  });

  _guardedTest('passive valid page and invalid or absent number', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            buildError(110, 100, readerPageNumber: 7),
            buildError(110, 100, readerPageNumber: 0),
            buildError(110, 100, readerPageNumber: -4),
            buildError(110, 100),
          ],
        ),
      ),
    );
    expect(find.byIcon(Icons.error_outline), findsNWidgets(4));
    expect(find.textContaining('页'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    final target = find.bySemanticsLabel('第 7 页加载失败');
    expect(target, findsOneWidget);
    expect(
      tester
          .getSemantics(target)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isFalse,
    );
  });

  _guardedTest('compact double-scale renders page and reachable retry', (
    tester,
  ) async {
    var retry = 0;
    await tester.pumpWidget(
      _host(
        buildError(58, 52, readerPageNumber: 1234, onRetry: () => retry++),
        scale: 2,
      ),
    );
    expect(tester.takeException(), isNull);
    final view = find.bySemanticsLabel('第 1234 页加载失败');
    expect(view, findsOneWidget);
    expect(find.text('第 1234 页'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(
      tester
          .getSemantics(view)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isTrue,
    );
    expect(retry, 0);
    await tester.tap(view);
    expect(retry, 1);
  });
}
