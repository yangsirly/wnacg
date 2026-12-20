import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/comments/comments_models.dart';
import 'package:wnacg/lab/comments/comments_sheet.dart';

ComicCommentsPage _page(int fetchNumber) => ComicCommentsPage(
  page: 1,
  sort: CommentSort.hot,
  totalCount: 1,
  hasMore: false,
  items: <ComicCommentItem>[
    ComicCommentItem(
      id: '$fetchNumber',
      author: '读者',
      timeText: '',
      content: '原生只读评论 $fetchNumber',
    ),
  ],
);

void main() {
  testWidgets('official interaction is explicit and native list refreshes on return', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    var fetches = 0;
    final openedComicIds = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ComicCommentsSheet(
            comicId: 62052,
            fetcherForTest: ({
              required int comicId,
              required int page,
              required CommentSort sort,
            }) async {
              fetches++;
              return _page(fetches);
            },
            openOfficialForTest: (context, comicId) async {
              openedComicIds.add(comicId);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(fetches, 1);
    expect(find.text('发表 / 回复'), findsOneWidget);
    expect(find.text('需前往官网并登录'), findsOneWidget);
    expect(find.byKey(comicCommentsOfficialEntryKey).hitTestable(), findsOneWidget);
    expect(find.text('原生只读评论 1'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);

    await tester.tap(find.byKey(comicCommentsOfficialEntryKey));
    await tester.pumpAndSettle();

    expect(openedComicIds, <int>[62052]);
    expect(fetches, 2, reason: 'return from official interaction refreshes once');
    expect(find.text('原生只读评论 2'), findsOneWidget);
    expect(find.textContaining('已发表'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
