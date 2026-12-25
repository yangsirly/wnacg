import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/pager_column_number.dart';
import 'package:wnacg/configs/pager_controller_mode.dart';
import 'package:wnacg/configs/pager_view_mode.dart';
import 'package:wnacg/screens/components/comic_pager.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/content_loading.dart';

void main() {
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('pager-');
    await initStorage(root: temp.path);
    await writeProperty(
      'pager_controller_mode',
      PagerControllerMode.pager.toString(),
    );
    await initPagerControllerMode();
    await initPagerViewMode();
    await initPagerColumnCount();
  });
  tearDown(() async {
    await closeStorage();
    await temp.delete(recursive: true);
  });

  testWidgets('jump to 20, advance to 21, stop at last page and go back', (
    tester,
  ) async {
    final requested = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ComicPager(
            showViewedMark: false,
            onPage: (page) async {
              requested.add(page);
              return FetchComicResult(
                comics: const [],
                currentPage: page,
                maxPage: 21,
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('第 1 / 21 页'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '20');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.text('第 20 / 21 页'), findsOneWidget);
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    expect(find.text('第 21 / 21 页'), findsOneWidget);
    expect(
      tester
          .widget<InkWell>(
            find.ancestor(of: find.text('下一页'), matching: find.byType(InkWell)),
          )
          .onTap,
      isNull,
    );
    await tester.tap(find.text('上一页'));
    await tester.pumpAndSettle();
    expect(requested, [1, 20, 21, 20]);
  });

  testWidgets(
    'initial and retry SocketException before next frame show ContentError and recover on retry',
    (tester) async {
      final requested = <int>[];
      var attempts = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComicPager(
              showViewedMark: false,
              onPage: (page) {
                requested.add(page);
                attempts++;
                if (attempts == 1) {
                  return Future<FetchComicResult>.error(
                    const SocketException(
                      "Failed host lookup: 'www.wnacg.buzz'",
                    ),
                  );
                }
                if (attempts == 2) {
                  return (() async {
                    throw const SocketException(
                      "Failed host lookup: 'www.wnacg.buzz'",
                    );
                  })();
                }
                return Future<FetchComicResult>.value(
                  FetchComicResult(
                    comics: const [],
                    currentPage: page,
                    maxPage: 5,
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(ContentError), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
      expect(find.text('连接不上啦, 请检查网络'), findsOneWidget);
      expect(find.text('(点击刷新)'), findsOneWidget);
      expect(requested, [1]);

      await tester.tap(find.text('(点击刷新)'));
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(ContentError), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
      expect(find.text('连接不上啦, 请检查网络'), findsOneWidget);
      expect(find.text('(点击刷新)'), findsOneWidget);
      expect(requested, [1, 1]);

      await tester.tap(find.text('(点击刷新)'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ContentError), findsNothing);
      expect(find.text('第 1 / 5 页'), findsOneWidget);
      expect(requested, [1, 1, 1]);
    },
  );

  testWidgets(
    'switching from stream mode to pager mode offline shows ContentError and retries safely',
    (tester) async {
      await tester.runAsync(() async {
        await writeProperty(
          'pager_controller_mode',
          PagerControllerMode.stream.toString(),
        );
        await initPagerControllerMode();
      });

      final requested = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComicPager(
              showViewedMark: false,
              onPage: (page) async {
                requested.add(page);
                throw const SocketException(
                  "Failed host lookup: 'www.wnacg.buzz'",
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('连接不上啦, 请检查网络'), findsOneWidget);
      expect(find.text('(点击重试)'), findsOneWidget);
      final beforeSwitch = requested.length;

      await tester.runAsync(() async {
        await writeProperty(
          'pager_controller_mode',
          PagerControllerMode.pager.toString(),
        );
        await initPagerControllerMode();
      });
      currentPagerControllerModeEvent.broadcast();
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(requested.length, greaterThan(beforeSwitch));
      expect(find.byType(ContentError), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
      expect(find.text('连接不上啦, 请检查网络'), findsOneWidget);
      expect(find.text('(点击刷新)'), findsOneWidget);

      final beforeRetry = requested.length;
      await tester.tap(find.text('(点击刷新)'));
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(requested.length, beforeRetry + 1);
      expect(find.byType(ContentError), findsOneWidget);
      expect(find.text('连接不上啦, 请检查网络'), findsOneWidget);
      expect(find.text('(点击刷新)'), findsOneWidget);
    },
  );

  testWidgets(
    'synchronous throw and non-network error render ContentError and recover on retry',
    (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      try {
        final syncError = StateError('sync parse failure');
        const formatError = FormatException('bad payload');
        final requested = <int>[];
        var attempts = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicPager(
                showViewedMark: false,
                onPage: (page) {
                  requested.add(page);
                  attempts++;
                  if (attempts == 1) {
                    throw syncError;
                  }
                  if (attempts == 2) {
                    return Future<FetchComicResult>.error(formatError);
                  }
                  return Future<FetchComicResult>.value(
                    FetchComicResult(
                      comics: const [],
                      currentPage: page,
                      maxPage: 3,
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(ContentError), findsOneWidget);
        expect(find.byIcon(Icons.highlight_off), findsOneWidget);
        expect(find.text('内容加载失败，请稍后重试'), findsOneWidget);
        expect(find.text('(点击刷新)'), findsOneWidget);
        expect(find.textContaining('sync parse failure'), findsNothing);
        expect(
          find.bySemanticsLabel(RegExp('sync parse failure')),
          findsNothing,
        );
        final firstError = tester.widget<ContentError>(
          find.byType(ContentError),
        );
        expect(firstError.showDetail, isFalse);
        expect(firstError.error, same(syncError));
        expect(firstError.error, isA<StateError>());
        expect((firstError.error! as StateError).message, 'sync parse failure');
        expect(requested, [1]);

        await tester.tap(find.text('(点击刷新)'));
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(ContentError), findsOneWidget);
        expect(find.byIcon(Icons.highlight_off), findsOneWidget);
        expect(find.text('内容加载失败，请稍后重试'), findsOneWidget);
        expect(find.text('(点击刷新)'), findsOneWidget);
        expect(find.textContaining('bad payload'), findsNothing);
        expect(find.bySemanticsLabel(RegExp('bad payload')), findsNothing);
        final secondError = tester.widget<ContentError>(
          find.byType(ContentError),
        );
        expect(secondError.showDetail, isFalse);
        expect(secondError.error, same(formatError));
        expect(secondError.error, isA<FormatException>());
        expect((secondError.error! as FormatException).message, 'bad payload');
        expect(requested, [1, 1]);

        await tester.tap(find.text('(点击刷新)'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(ContentError), findsNothing);
        expect(find.text('第 1 / 3 页'), findsOneWidget);
        expect(requested, [1, 1, 1]);
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'page turn failure retries target page and unmount handles pending rejection safely',
    (tester) async {
      final requested = <int>[];
      var page2Attempts = 0;
      final page3Completer = Completer<FetchComicResult>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComicPager(
              showViewedMark: false,
              onPage: (page) {
                requested.add(page);
                if (page == 1) {
                  return Future<FetchComicResult>.value(
                    FetchComicResult(
                      comics: const [],
                      currentPage: 1,
                      maxPage: 3,
                    ),
                  );
                }
                if (page == 2) {
                  page2Attempts++;
                  if (page2Attempts == 1) {
                    return Future<FetchComicResult>.error(
                      const SocketException(
                        "Failed host lookup: 'www.wnacg.buzz'",
                      ),
                    );
                  }
                  return Future<FetchComicResult>.value(
                    FetchComicResult(
                      comics: const [],
                      currentPage: 2,
                      maxPage: 3,
                    ),
                  );
                }
                return page3Completer.future;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('第 1 / 3 页'), findsOneWidget);

      await tester.tap(find.text('下一页'));
      await tester.pump();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(ContentError), findsOneWidget);
      expect(find.text('连接不上啦, 请检查网络'), findsOneWidget);
      expect(find.text('(点击刷新)'), findsOneWidget);

      await tester.tap(find.text('(点击刷新)'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ContentError), findsNothing);
      expect(find.text('第 2 / 3 页'), findsOneWidget);
      expect(requested, [1, 2, 2]);

      await tester.tap(find.text('下一页'));
      await tester.pump();
      expect(find.byType(ContentLoading), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      page3Completer.completeError(
        const SocketException('Network is unreachable'),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(requested, [1, 2, 2, 3]);
    },
  );
}
