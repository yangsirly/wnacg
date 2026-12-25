import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/components/content_error.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'M05: ContentError fits and scrolls without overflow on narrow, short, and large-font screens',
    (tester) async {
      final errors = <FlutterErrorDetails>[];
      final previousOnError = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() {
        FlutterError.onError = previousOnError;
      });
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final longToken = 'x' * 360;
      final multiLineError = StateError(
        'parse failed $longToken\n#0 fakeStackFrame (package:wnacg/test.dart:1)',
      );

      final profiles = <({Size size, double scale})>[
        (size: const Size(320, 240), scale: 2.0),
        (size: const Size(320, 240), scale: 3.0),
        (size: const Size(320, 568), scale: 2.0),
        (size: const Size(320, 568), scale: 3.0),
        (size: const Size(640, 300), scale: 2.0),
      ];

      for (final profile in profiles) {
        var refreshes = 0;
        await tester.binding.setSurfaceSize(profile.size);
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(profile.scale)),
              child: child!,
            ),
            home: Scaffold(
              body: ContentError(
                error: multiLineError,
                stackTrace: null,
                onRefresh: () async {
                  refreshes++;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          MediaQuery.textScalerOf(
            tester.element(find.byType(ContentError)),
          ).scale(10),
          closeTo(profile.scale * 10, 0.01),
        );
        expect(errors, isEmpty, reason: 'No overflow at $profile');
        expect(tester.takeException(), isNull);
        expect(find.text('内容加载失败，请稍后重试'), findsOneWidget);
        expect(find.text('(点击刷新)'), findsOneWidget);
        expect(find.textContaining('Bad state'), findsNothing);
        expect(find.textContaining('fakeStackFrame'), findsNothing);

        final detailFinder = find.textContaining('parse failed');
        expect(detailFinder, findsOneWidget);
        final detailText = tester.widget<Text>(detailFinder);
        expect(detailText.data!.length, lessThanOrEqualTo(161));
        expect(detailText.maxLines, 3);
        expect(detailText.overflow, TextOverflow.ellipsis);

        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(0, -60),
        );
        await tester.pumpAndSettle();
        expect(
          refreshes,
          0,
          reason: 'Scroll should not trigger tap at $profile',
        );

        await tester.tap(find.byType(ContentError));
        await tester.pump();
        expect(refreshes, 1, reason: 'Tap refresh works at $profile');
      }
    },
  );

  testWidgets(
    'M05: ContentError does not leak raw network exceptions, secrets, URL queries, or local paths',
    (tester) async {
      // 1. Recognized network error shows only friendly copy, not raw SocketException.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ContentError(
              error: const SocketException(
                "Failed host lookup: 'internal.example.test'",
              ),
              stackTrace: null,
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
      expect(find.text('连接不上啦, 请检查网络'), findsOneWidget);
      expect(find.text('(点击刷新)'), findsOneWidget);
      expect(find.textContaining('SocketException'), findsNothing);
      expect(find.textContaining('internal.example.test'), findsNothing);

      // 2. Unrecognized error carrying credentials/cookies drops detail completely.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ContentError(
              error: StateError(
                'Cookie: PHPSESSID=abc123; wnacg_auth=xyz Bearer topsecret',
              ),
              stackTrace: null,
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('内容加载失败，请稍后重试'), findsOneWidget);
      expect(find.textContaining('PHPSESSID'), findsNothing);
      expect(find.textContaining('wnacg_auth'), findsNothing);
      expect(find.textContaining('topsecret'), findsNothing);

      // 3. Unrecognized error strips URL credentials/query/fragment and local paths.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ContentError(
              error: StateError(
                r'failed at https://u:p@example.com/item?k=1#sec from C:\Users\alice\a.db and /data/user/0/app/b.db',
              ),
              stackTrace: null,
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('https://example.com/item'), findsOneWidget);
      expect(find.textContaining('<path>'), findsOneWidget);
      expect(find.textContaining('u:p'), findsNothing);
      expect(find.textContaining('k=1'), findsNothing);
      expect(find.textContaining('#sec'), findsNothing);
      expect(find.textContaining('alice'), findsNothing);
      expect(find.textContaining('/data/user'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'M05: ContentError exposes button semantics and preserves short non-network error summary',
    (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      try {
        var refreshes = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ContentError(
                error: StateError('sync parse failure'),
                stackTrace: null,
                onRefresh: () async {
                  refreshes++;
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('内容加载失败，请稍后重试'), findsOneWidget);
        expect(find.text('(点击刷新)'), findsOneWidget);
        expect(find.text('sync parse failure'), findsOneWidget);
        expect(find.textContaining('Bad state'), findsNothing);

        final semanticsData = tester
            .getSemantics(find.byType(ContentError))
            .getSemanticsData();
        expect(semanticsData.flagsCollection.isButton, isTrue);
        expect(semanticsData.hasAction(SemanticsAction.tap), isTrue);

        await tester.tap(find.text('(点击刷新)'));
        await tester.pump();
        expect(refreshes, 1);
        expect(tester.takeException(), isNull);
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'M05: ContentError showDetail false hides and does not announce parser details',
    (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      try {
        final unknownError = StateError(
          'pagination parser secret-parser-token',
        );
        var refreshes = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ContentError(
                error: unknownError,
                stackTrace: null,
                onRefresh: () async {
                  refreshes++;
                },
                showDetail: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.highlight_off), findsOneWidget);
        expect(find.text('内容加载失败，请稍后重试'), findsOneWidget);
        expect(find.text('(点击刷新)'), findsOneWidget);
        expect(find.textContaining('pagination parser'), findsNothing);
        expect(
          find.bySemanticsLabel(RegExp('pagination parser')),
          findsNothing,
        );
        expect(find.textContaining('Bad state'), findsNothing);
        expect(
          tester.widget<ContentError>(find.byType(ContentError)).error,
          same(unknownError),
        );

        final unknownSemantics = tester
            .getSemantics(find.byType(ContentError))
            .getSemanticsData();
        expect(unknownSemantics.flagsCollection.isButton, isTrue);
        expect(unknownSemantics.hasAction(SemanticsAction.tap), isTrue);

        await tester.tap(find.text('(点击刷新)'));
        await tester.pump();
        expect(refreshes, 1);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ContentError(
                error: const SocketException(
                  "Failed host lookup: 'internal.example.test'",
                ),
                stackTrace: null,
                onRefresh: () async {},
                showDetail: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
        expect(find.text('连接不上啦, 请检查网络'), findsOneWidget);
        expect(find.text('(点击刷新)'), findsOneWidget);
        expect(find.textContaining('SocketException'), findsNothing);
        expect(find.textContaining('internal.example.test'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        semanticsHandle.dispose();
      }
    },
  );
}
