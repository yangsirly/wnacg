import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/components/content_builder.dart';
import 'package:wnacg/screens/components/content_error.dart';

final class _RejectHttp extends HttpOverrides {
  int attempts = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    attempts++;
    throw StateError('This fixture is in-memory only.');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _RejectHttp guard;
  HttpOverrides? previous;
  setUp(() {
    previous = HttpOverrides.current;
    guard = _RejectHttp();
    HttpOverrides.global = guard;
    expect(HttpOverrides.current, same(guard));
  });
  tearDown(() {
    try {
      expect(HttpOverrides.current, same(guard));
      expect(guard.attempts, 0);
      debugPrint('CONTENT_BUILDER_HTTP_ATTEMPTS=${guard.attempts}');
    } finally {
      HttpOverrides.global = previous;
    }
  });

  for (final replacementFails in [false, true]) {
    testWidgets('pending refresh shows loading, followed by '
        '${replacementFails ? 'new error' : 'success'}', (tester) async {
      final first = Completer<String>();
      final replacement = Completer<String>();
      final active = ValueNotifier<Future<String>>(first.future);
      addTearDown(active.dispose);
      var refreshes = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<Future<String>>(
              valueListenable: active,
              builder: (context, future, _) => ContentBuilder<String>(
                future: future,
                loadingLabel: 'Synthetic loading',
                onRefresh: () async {
                  refreshes++;
                  active.value = replacement.future;
                },
                successBuilder: (context, snapshot) =>
                    Text(snapshot.requireData),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Synthetic loading'), findsOneWidget);
      final error = find.byType(ContentError);
      final retry = find.descendant(of: error, matching: find.text('(点击刷新)'));
      final retryGesture = find.descendant(
        of: error,
        matching: find.byWidgetPredicate(
          (widget) => widget is GestureDetector && widget.onTap != null,
        ),
      );
      final oldHint = find.text('没有权限或路径不可用');
      final newHint = find.text('请检查设备时间');
      first.completeError(StateError('permission denied'));
      await tester.pumpAndSettle();
      expect(oldHint, findsOneWidget);
      expect(retryGesture, findsOneWidget);
      expect(retry.hitTestable(), findsOneWidget);

      await tester.tap(retry);
      await tester.pump();
      expect(refreshes, 1);
      expect(active.value, same(replacement.future));
      expect(replacement.isCompleted, isFalse);
      expect(
        retry.hitTestable(),
        findsNothing,
        reason: 'STALE_RETRY_MUST_BE_HIDDEN_WHILE_REPLACEMENT_IS_PENDING',
      );
      expect(error, findsNothing);
      expect(retryGesture, findsNothing);
      expect(oldHint, findsNothing);
      expect(find.text('Synthetic loading'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      if (replacementFails) {
        replacement.completeError(StateError('time is not synchronize'));
      } else {
        replacement.complete('Synthetic success');
      }
      await tester.pumpAndSettle();
      expect(oldHint, findsNothing);
      if (replacementFails) {
        expect(newHint, findsOneWidget);
        expect(retryGesture, findsOneWidget);
        expect(retry.hitTestable(), findsOneWidget);
      } else {
        expect(find.text('Synthetic success'), findsOneWidget);
        expect(retry, findsNothing);
      }
      expect(refreshes, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
