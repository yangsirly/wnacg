import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/lab/comments/comments_models.dart';
import 'package:wnacg/lab/comments/comments_sheet.dart';

ComicCommentsPage _pageWithItems(List<ComicCommentItem> items) {
  return ComicCommentsPage(
    page: 1,
    sort: CommentSort.hot,
    totalCount: items.length,
    hasMore: false,
    items: items,
  );
}

void main() {
  tearDown(() {
    site.setSiteHttpClient(null);
  });

  testWidgets(
    'entry stays compact and accessible, opens official page only on explicit tap with matching comicId',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final opened = <int>[];
      final fetcherLog = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComicCommentsSheet(
              comicId: 8844,
              fetcherForTest: ({
                required int comicId,
                required int page,
                required CommentSort sort,
              }) async {
                fetcherLog.add('$comicId:$page:${sort.queryValue}');
                return _pageWithItems(const <ComicCommentItem>[
                  ComicCommentItem(
                    id: '1',
                    author: '测试读者',
                    timeText: '2026-12-14',
                    content: '原生只读浏览仍轻量加载',
                  ),
                ]);
              },
              openOfficialForTest: (context, comicId) async {
                opened.add(comicId);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Opening the sheet only fetches comments; no official page is opened.
      expect(opened, isEmpty);
      expect(fetcherLog, <String>['8844:1:hot']);

      expect(find.byKey(comicCommentsOfficialEntryKey), findsOneWidget);
      expect(find.text('发表 / 回复'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('去官网互动')),
        findsOneWidget,
      );
      // Read-only native sheet: no fake inline input and no fake posting UI.
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(Image), findsNothing);

      await tester.tap(find.byKey(comicCommentsOfficialEntryKey));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(opened, <int>[8844]);
      expect(find.textContaining('已发表'), findsNothing);

      // Native hot/latest browsing remains available alongside the entry.
      await tester.tap(find.byKey(const Key('LAB_COMIC_COMMENTS_SORT_new')));
      await tester.pumpAndSettle();
      expect(fetcherLog.last, '8844:1:new');
      semantics.dispose();
    },
  );

  testWidgets('opener failure shows retry hint instead of fake success', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ComicCommentsSheet(
            comicId: 5522,
            fetcherForTest: ({
              required int comicId,
              required int page,
              required CommentSort sort,
            }) async {
              return _pageWithItems(const <ComicCommentItem>[
                ComicCommentItem(
                  id: '1',
                  author: '读者',
                  timeText: '2026-12-14',
                  content: '评论正文',
                ),
              ]);
            },
            openOfficialForTest: (context, comicId) async {
              throw StateError('synthetic open failure');
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(comicCommentsOfficialEntryKey));
    await tester.pumpAndSettle();
    expect(find.text('无法打开官网评论页，请稍后重试'), findsOneWidget);
    expect(find.textContaining('已发表'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'header manual refresh recovers from failure and reloads comments',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComicCommentsSheet(
              comicId: 6688,
              fetcherForTest: ({
                required int comicId,
                required int page,
                required CommentSort sort,
              }) async {
                calls++;
                if (calls == 1) {
                  throw const CommentLoadException(
                    CommentErrorKind.network,
                    '模拟首次加载失败',
                  );
                }
                return _pageWithItems(<ComicCommentItem>[
                  ComicCommentItem(
                    id: '$calls',
                    author: '读者$calls',
                    timeText: '2026-12-14',
                    content: '第 $calls 次手动刷新内容',
                  ),
                ]);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('模拟首次加载失败'), findsOneWidget);
      expect(find.byKey(comicCommentsRetryButtonKey), findsOneWidget);
      expect(find.byKey(comicCommentsRefreshButtonKey), findsOneWidget);

      await tester.tap(find.byKey(comicCommentsRefreshButtonKey));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('第 2 次手动刷新内容'), findsOneWidget);

      await tester.tap(find.byKey(comicCommentsRefreshButtonKey));
      await tester.pumpAndSettle();
      expect(calls, 3);
      expect(find.text('第 3 次手动刷新内容'), findsOneWidget);
      expect(find.text('第 2 次手动刷新内容'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow phone with 2.0x text scale scrolls comments and keeps entry usable',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final opened = <int>[];

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(2.0),
            ),
            child: Scaffold(
              body: ComicCommentsSheet(
                comicId: 1234,
                fetcherForTest: ({
                  required int comicId,
                  required int page,
                  required CommentSort sort,
                }) async {
                  return _pageWithItems(<ComicCommentItem>[
                    for (var i = 1; i <= 20; i++)
                      ComicCommentItem(
                        id: '$i',
                        author: '很长的测试昵称$i',
                        timeText: '2026-12-14',
                        content: '第 $i 条长评论内容用于验证窄屏布局与滚动。',
                      ),
                  ]);
                },
                openOfficialForTest: (context, comicId) async {
                  opened.add(comicId);
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(comicCommentsOfficialEntryKey), findsOneWidget);
      expect(find.byKey(comicCommentsOfficialEntryKey).hitTestable(), findsOneWidget);
      expect(find.text('发表 / 回复'), findsOneWidget);

      final listScrollable = find.descendant(
        of: find.byKey(comicCommentsListKey),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.textContaining('第 20 条长评论'),
        400,
        scrollable: listScrollable,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final lastComment = find.textContaining('第 20 条长评论');
      expect(lastComment, findsOneWidget);
      expect(lastComment.hitTestable(), findsOneWidget);
      await tester.ensureVisible(lastComment);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(comicCommentsOfficialEntryKey), findsOneWidget);
      expect(find.byKey(comicCommentsOfficialEntryKey).hitTestable(), findsOneWidget);

      await tester.tap(find.byKey(comicCommentsOfficialEntryKey));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(opened, <int>[1234]);
    },
  );

  testWidgets('disabled flag hides entry while keeping native read-only list', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ComicCommentsSheet(
            comicId: 9090,
            showOfficialCommentEntry: false,
            fetcherForTest: ({
              required int comicId,
              required int page,
              required CommentSort sort,
            }) async {
              calls++;
              return _pageWithItems(const <ComicCommentItem>[
                ComicCommentItem(
                  id: '1',
                  author: '读者',
                  timeText: '2026-12-14',
                  content: '禁用入口后仍可只读浏览',
                ),
              ]);
            },
            openOfficialForTest: (context, comicId) async {
              throw StateError('disabled entry must not open official page');
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.byKey(comicCommentsOfficialEntryKey), findsNothing);
    expect(find.text('发表 / 回复'), findsNothing);
    expect(find.text('只读'), findsOneWidget);
    expect(find.text('禁用入口后仍可只读浏览'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('showComicComments forwards disabled flag to sheet', (
    tester,
  ) async {
    site.setSiteHttpClient(
      MockClient((request) async {
        const html = '<!doctype html><html><body><div id="bodywrap">'
            '<div id="plWrap"><div class="cmHead">發表評論</div>'
            '<div class="cmListHd"><span class="cmListTit">全部評論 (0)</span>'
            '</div><div id="plList"><div class="plEmpty">暫無評論</div></div>'
            '</div></div></body></html>';
        return http.Response.bytes(
          utf8.encode(html),
          200,
          headers: const <String, String>{
            'content-type': 'text/html; charset=utf-8',
          },
        );
      }),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showComicComments(
                  context,
                  7788,
                  showOfficialCommentEntry: false,
                ),
                child: const Text('打开评论'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开评论'));
    await tester.pumpAndSettle();
    expect(find.byKey(comicCommentsSheetKey), findsOneWidget);
    expect(find.byKey(comicCommentsOfficialEntryKey), findsNothing);
    expect(find.text('发表 / 回复'), findsNothing);
    expect(find.text('只读'), findsOneWidget);
    expect(find.text('暂无评论'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
