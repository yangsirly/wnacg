import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/lab/comments/comments_models.dart';
import 'package:wnacg/lab/comments/comments_parser.dart';
import 'package:wnacg/lab/comments/comments_service.dart';
import 'package:wnacg/lab/comments/comments_sheet.dart';

String _buildSyntheticFullPageHtml({
  required int totalCount,
  required String listInnerHtml,
  bool includeGuestBanner = true,
  bool includeAdNodes = true,
}) {
  final adBlock = includeAdNodes
      ? '''
<div class="gg"><a href="https://ad.example.invalid/promo">推广广告</a></div>
<div class="dlh"><img src="https://ad.example.invalid/banner.jpg" /></div>
<div id="ad-demo" data-adxad-v3="demo"><div class="plItem" data-id="99999"><div class="plBody"><div class="plHead"><span class="plName">广告伪装</span></div><div class="plText">不应解析</div></div></div></div>
'''
      : '';
  final guestBanner = includeGuestBanner
      ? '<div class="cmGuest">請 <a href="/users-login.html">登入</a> 後發表評論</div>'
      : '';

  return '''
<!doctype html>
<html>
<head>
  <script src="/statics/comment/comment.js"></script>
  <script src="https://static.adxadserv.com/js/adbld.js"></script>
</head>
<body>
  <div id="header">
    <div id="settings_person"><a href="/users-login.html">登入</a></div>
  </div>
  $adBlock
  <div id="bodywrap" class="cc">
    <div id="plWrap">
      <div class="cmHead">發表評論</div>
      $guestBanner
      <div class="cmListHd">
        <span class="cmListTit">全部評論 ($totalCount)</span>
        <div class="plSort">
          <a class="plSortBtn on" data-sort="hot">熱門</a>
          <a class="plSortBtn" data-sort="new">最新</a>
        </div>
      </div>
      <div id="plList">
        $listInnerHtml
      </div>
    </div>
  </div>
  <script>window.PL_CFG={aid:1001,cur:0,sort:'hot',relocate:true};</script>
</body>
</html>
''';
}

String _buildSyntheticItemHtml({
  required int id,
  required String author,
  required String time,
  required String bodyHtml,
  String repliesHtml = '',
  bool folded = false,
  String foldReason = '該評論因踩數過多已折疊',
}) {
  final contentSection = folded
      ? '''
<div class="plFold">$foldReason <a class="plFoldShow" href="javascript:;">展開</a></div>
<div class="plHidden"><div class="plText">$bodyHtml</div></div>
'''
      : '<div class="plText">$bodyHtml</div>';

  return '''
<div class="plItem" data-id="$id">
  <img class="plAv" src="https://cdn.example.invalid/avatar/$id.png" />
  <div class="plBody">
    <div class="plHead">
      <span class="plName">$author</span>
      <span class="plTime">$time</span>
    </div>
    $contentSection
    <div class="plMeta">
      <a class="plUp" data-id="$id" href="javascript:;"><i>12</i></a>
      <a class="plDown" data-id="$id" href="javascript:;"><i>1</i></a>
      <a class="plReply" data-id="$id" data-name="$author" href="javascript:;">回覆</a>
    </div>
    $repliesHtml
  </div>
</div>
''';
}

String _buildSyntheticReplyHtml({
  required int id,
  required String author,
  String? replyTo,
  required String time,
  required String bodyHtml,
}) {
  final replyToSpan =
      replyTo == null ? '' : '<span class="plReTo">$replyTo</span>';
  return '''
<div class="plRe" data-id="$id">
  <img class="plReAv" src="https://cdn.example.invalid/re/$id.png" />
  <div class="plReBody">
    <div class="plHead">
      <span class="plName">$author</span>
      $replyToSpan
      <span class="plTime">$time</span>
    </div>
    <div class="plText">$bodyHtml</div>
    <div class="plMeta">
      <a class="plUp" data-id="$id" href="javascript:;"><i>2</i></a>
      <a class="plReply" data-id="$id" data-name="$author" href="javascript:;">回覆</a>
    </div>
  </div>
</div>
''';
}

http.Response _utf8Response(String body, {int statusCode = 200}) {
  return http.Response.bytes(
    utf8.encode(body),
    statusCode,
    headers: const <String, String>{'content-type': 'text/html; charset=utf-8'},
  );
}

void main() {
  tearDown(() {
    site.setSiteHttpClient(null);
  });

  group('comments_parser', () {
    test(
      'parses official #plWrap structure, prefers .plReFull over .plReHot, and strips ads/scripts/images/links',
      () {
        final item1Replies = '''
<div class="plReplies">
  <div class="plReHot">
    ${_buildSyntheticReplyHtml(id: 201, author: '读者乙', replyTo: '回覆 @读者甲', time: '2026-12-10', bodyHtml: '热评预览回复')}
    <a class="plReToggle" data-act="open" href="javascript:;">查看全部 3 條回覆 ▾</a>
  </div>
  <div class="plReFull">
    ${_buildSyntheticReplyHtml(id: 201, author: '读者乙', replyTo: '回覆 @读者甲', time: '2026-12-10', bodyHtml: '热评预览回复')}
    ${_buildSyntheticReplyHtml(id: 202, author: '读者丙', replyTo: '回覆 @读者乙', time: '2026-12-11', bodyHtml: '补充一条<br>第二行<script>alert(1)</script><img src="https://x.invalid/a.png" />')}
    ${_buildSyntheticReplyHtml(id: 203, author: '读者丁', time: '2天前', bodyHtml: '看看 <a href="https://evil.example/track">纯文本外链</a>')}
  </div>
</div>
''';

        final item2Replies = '''
<div class="plReplies">
  <div class="plReHot">
    ${_buildSyntheticReplyHtml(id: 301, author: '读者戊', replyTo: '回覆 @读者二号', time: '2026-12-12', bodyHtml: '仅热区回复')}
  </div>
</div>
''';

        final html = _buildSyntheticFullPageHtml(
          totalCount: 25,
          listInnerHtml: '''
${_buildSyntheticItemHtml(
            id: 101,
            author: '读者甲',
            time: '2026-12-09',
            bodyHtml: '第一行内容<br>第二行内容<script>bad()</script><style>.x{}</style><img src="https://img.invalid/1.jpg" /><a href="https://outer.invalid">外链文本</a><span class="ad">广告文案</span>',
            repliesHtml: item1Replies,
          )}
${_buildSyntheticItemHtml(
            id: 101,
            author: '读者甲重复',
            time: '2026-12-09',
            bodyHtml: '重复 ID 应被去重',
          )}
${_buildSyntheticItemHtml(
            id: 102,
            author: '读者二号',
            time: '3天前',
            bodyHtml: '折叠隐藏正文',
            repliesHtml: item2Replies,
            folded: true,
          )}
''',
        );

        final page = parseCommentPageHtml(
          html,
          page: 1,
          sort: CommentSort.hot,
          isFragment: false,
        );

        expect(page.totalCount, 25);
        expect(page.availableSorts, <CommentSort>[
          CommentSort.hot,
          CommentSort.newest,
        ]);
        expect(page.hasMore, isFalse);
        expect(page.items.length, 2);

        final first = page.items[0];
        expect(first.id, '101');
        expect(first.author, '读者甲');
        expect(first.timeText, '2026-12-09');
        expect(first.content, '第一行内容\n第二行内容外链文本');
        expect(first.content, isNot(contains('alert')));
        expect(first.content, isNot(contains('bad')));
        expect(first.content, isNot(contains('https://')));
        expect(first.content, isNot(contains('广告')));
        expect(first.isFolded, isFalse);
        expect(first.replies.length, 3);
        expect(first.replies.map((r) => r.id).toList(), <String>[
          '201',
          '202',
          '203',
        ]);
        expect(first.replies[0].replyTo, '回覆 @读者甲');
        expect(first.replies[1].content, '补充一条\n第二行');
        expect(first.replies[2].content, '看看 纯文本外链');
        expect(first.replies[2].content, isNot(contains('https://')));

        final second = page.items[1];
        expect(second.id, '102');
        expect(second.isFolded, isTrue);
        expect(second.foldReason, '該評論因踩數過多已折疊');
        expect(second.content, '折叠隐藏正文');
        expect(second.replies.length, 1);
        expect(second.replies.first.id, '301');
      },
    );

    test('parses empty state (.plEmpty) on both full page and fragment', () {
      final fullEmpty = _buildSyntheticFullPageHtml(
        totalCount: 0,
        listInnerHtml: '<div class="plEmpty">暫無評論</div>',
      );
      final page1 = parseCommentPageHtml(
        fullEmpty,
        page: 1,
        sort: CommentSort.hot,
        isFragment: false,
      );
      expect(page1.items, isEmpty);
      expect(page1.totalCount, 0);
      expect(page1.hasMore, isFalse);

      final fragEmpty = parseCommentPageHtml(
        '<div class="plEmpty">沒有更多了</div>',
        page: 2,
        sort: CommentSort.hot,
        isFragment: true,
      );
      expect(fragEmpty.items, isEmpty);
      expect(fragEmpty.hasMore, isFalse);
    });

    test('detects anti-bot challenge, permission restriction, and broken HTML',
        () {
      expect(
        () => parseCommentPageHtml(
          '<html><title>Just a moment...</title><div class="cf-turnstile"></div></html>',
          page: 1,
          sort: CommentSort.hot,
          isFragment: false,
        ),
        throwsA(
          isA<CommentLoadException>()
              .having((e) => e.kind, 'kind', CommentErrorKind.challenge),
        ),
      );

      expect(
        () => parseCommentPageHtml(
          '<html><body><div class="msg">您沒有權限，需要登錄！</div></body></html>',
          page: 1,
          sort: CommentSort.hot,
          isFragment: false,
        ),
        throwsA(
          isA<CommentLoadException>().having(
            (e) => e.kind,
            'kind',
            CommentErrorKind.permissionRestricted,
          ),
        ),
      );

      expect(
        () => parseCommentPageHtml(
          '<html><body><div class="unknown_layout">变更后的未知模板</div></body></html>',
          page: 1,
          sort: CommentSort.hot,
          isFragment: false,
        ),
        throwsA(
          isA<CommentLoadException>()
              .having((e) => e.kind, 'kind', CommentErrorKind.parseError),
        ),
      );
    });
  });

  group('comments_service', () {
    test('builds strict relative paths and rejects invalid comicId or arbitrary host',
        () {
      final spec1 = buildCommentRequestSpec(
        comicId: 42001,
        page: 1,
        sort: CommentSort.hot,
      );
      expect(spec1.path, '/comment-index-aid-42001.html');
      expect(spec1.queryParameters, isNull);
      expect(spec1.isFragment, isFalse);

      final spec2 = buildCommentRequestSpec(
        comicId: 42001,
        page: 2,
        sort: CommentSort.hot,
      );
      expect(spec2.path, '/');
      expect(spec2.queryParameters, <String, String>{
        'ctl': 'comment',
        'act': 'frag',
        'aid': '42001',
        'sort': 'hot',
        'page': '2',
      });
      expect(spec2.isFragment, isTrue);

      final specNew = buildCommentRequestSpec(
        comicId: 42001,
        page: 1,
        sort: CommentSort.newest,
      );
      expect(specNew.path, '/');
      expect(specNew.queryParameters?['sort'], 'new');
      expect(specNew.queryParameters?['page'], '1');

      expect(
        () => buildCommentRequestSpec(
          comicId: 0,
          page: 1,
          sort: CommentSort.hot,
        ),
        throwsA(
          isA<CommentLoadException>()
              .having((e) => e.kind, 'kind', CommentErrorKind.invalidRequest),
        ),
      );

      expect(
        () => resolveActiveCommentHost('http://insecure.example'),
        throwsA(
          isA<CommentLoadException>()
              .having((e) => e.kind, 'kind', CommentErrorKind.invalidRequest),
        ),
      );

      expect(
        () => resolveActiveCommentHost('https://evil.example/arbitrary/path'),
        throwsA(
          isA<CommentLoadException>()
              .having((e) => e.kind, 'kind', CommentErrorKind.invalidRequest),
        ),
      );
    });

    test(
      'sends anonymous HTTPS GET via siteGet, blocks cross-origin redirects, and maps HTTP statuses',
      () async {
        final seenRequests = <http.Request>[];
        final client = MockClient((request) async {
          seenRequests.add(request);
          if (request.url.path == '/comment-index-aid-5001.html') {
            return _utf8Response(
              _buildSyntheticFullPageHtml(
                totalCount: 1,
                listInnerHtml: _buildSyntheticItemHtml(
                  id: 1,
                  author: '匿名测试员',
                  time: '2026-12-14',
                  bodyHtml: '第一页评论',
                ),
              ),
            );
          }
          if (request.url.path == '/comment-index-aid-5002.html') {
            return http.Response(
              '',
              302,
              headers: const <String, String>{
                'location': 'https://evil.example/hijack',
              },
            );
          }
          if (request.url.path == '/comment-index-aid-5003.html') {
            return _utf8Response('Forbidden', statusCode: 403);
          }
          if (request.url.path == '/comment-index-aid-5004.html') {
            return _utf8Response('Unauthorized', statusCode: 401);
          }
          return _utf8Response('Not Found', statusCode: 404);
        });

        final ok = await fetchComicCommentsPage(
          comicId: 5001,
          hostOverride: 'https://www.wnacg.buzz',
          client: client,
        );
        expect(ok.items.length, 1);
        expect(seenRequests.first.method, 'GET');
        expect(seenRequests.first.headers.containsKey('cookie'), isFalse);
        expect(seenRequests.first.headers.containsKey('Cookie'), isFalse);

        await expectLater(
          fetchComicCommentsPage(
            comicId: 5002,
            hostOverride: 'https://www.wnacg.buzz',
            client: client,
          ),
          throwsA(
            isA<CommentLoadException>()
                .having((e) => e.kind, 'kind', CommentErrorKind.invalidRequest),
          ),
        );

        await expectLater(
          fetchComicCommentsPage(
            comicId: 5003,
            hostOverride: 'https://www.wnacg.buzz',
            client: client,
          ),
          throwsA(
            isA<CommentLoadException>()
                .having((e) => e.kind, 'kind', CommentErrorKind.challenge),
          ),
        );

        await expectLater(
          fetchComicCommentsPage(
            comicId: 5004,
            hostOverride: 'https://www.wnacg.buzz',
            client: client,
          ),
          throwsA(
            isA<CommentLoadException>().having(
              (e) => e.kind,
              'kind',
              CommentErrorKind.permissionRestricted,
            ),
          ),
        );
      },
    );
  });

  group('showComicComments & ComicCommentsSheet', () {
    testWidgets(
      'fetches only after opening, discards all comments on close, and stays strictly read-only',
      (tester) async {
        var requestCount = 0;
        site.setSiteHttpClient(
          MockClient((request) async {
            requestCount++;
            expect(request.method, 'GET');
            expect(request.url.path, '/comment-index-aid-7788.html');
            return _utf8Response(
              _buildSyntheticFullPageHtml(
                totalCount: 2,
                listInnerHtml: _buildSyntheticItemHtml(
                  id: 700 + requestCount,
                  author: '测试用户$requestCount',
                  time: '2026-12-14',
                  bodyHtml: '第 $requestCount 次打开的评论内容',
                ),
              ),
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () => showComicComments(context, 7788),
                    child: const Text('查看评论'),
                  ),
                ),
              ),
            ),
          ),
        );

        // Zero requests before opening the comments sheet.
        expect(requestCount, 0);

        await tester.tap(find.text('查看评论'));
        await tester.pumpAndSettle();

        expect(requestCount, 1);
        expect(find.byKey(comicCommentsSheetKey), findsOneWidget);
        expect(find.text('评论 (2)'), findsOneWidget);
        expect(find.text('只读'), findsOneWidget);
        expect(find.text('第 1 次打开的评论内容'), findsOneWidget);
        // Strictly read-only plain text: no input fields, no images.
        expect(find.byType(TextField), findsNothing);
        expect(find.byType(Image), findsNothing);

        // Close sheet: no comments retained.
        await tester.tap(find.byKey(comicCommentsCloseButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(comicCommentsSheetKey), findsNothing);
        expect(find.text('第 1 次打开的评论内容'), findsNothing);

        // Reopen: fetches fresh data rather than showing cached comments.
        await tester.tap(find.text('查看评论'));
        await tester.pumpAndSettle();
        expect(requestCount, 2);
        expect(find.text('第 2 次打开的评论内容'), findsOneWidget);
        expect(find.text('第 1 次打开的评论内容'), findsNothing);
      },
    );

    testWidgets(
      'handles pagination, cross-page dedup, load-more retry, reply expand/collapse, and folded reveal',
      (tester) async {
        var page2Attempts = 0;
        Future<ComicCommentsPage> fetcher({
          required int comicId,
          required int page,
          required CommentSort sort,
        }) async {
          if (page == 1) {
            return ComicCommentsPage(
              page: 1,
              sort: sort,
              totalCount: 12,
              hasMore: true,
              items: <ComicCommentItem>[
                ComicCommentItem(
                  id: '1',
                  author: '首条作者',
                  timeText: '2026-12-10',
                  content: '带多条楼中楼回复的主评论',
                  replies: const <ComicCommentReply>[
                    ComicCommentReply(
                      id: 'r1',
                      author: '回复者1',
                      replyTo: '回覆 @首条作者',
                      timeText: '2026-12-10',
                      content: '第一条回复',
                    ),
                    ComicCommentReply(
                      id: 'r2',
                      author: '回复者2',
                      replyTo: '回覆 @回复者1',
                      timeText: '2026-12-11',
                      content: '第二条回复',
                    ),
                    ComicCommentReply(
                      id: 'r3',
                      author: '回复者3',
                      replyTo: '回覆 @首条作者',
                      timeText: '2026-12-12',
                      content: '第三条隐藏回复',
                    ),
                  ],
                ),
                const ComicCommentItem(
                  id: '2',
                  author: '折叠作者',
                  timeText: '2026-12-11',
                  content: '折叠后的纯文本内容',
                  isFolded: true,
                  foldReason: '该评论已折叠',
                ),
                for (var i = 3; i <= 10; i++)
                  ComicCommentItem(
                    id: '$i',
                    author: '作者$i',
                    timeText: '2026-12-12',
                    content: '第 $i 条评论',
                  ),
              ],
            );
          }

          page2Attempts++;
          if (page2Attempts == 1) {
            throw const CommentLoadException(
              CommentErrorKind.network,
              '模拟分页临时失败',
            );
          }

          return ComicCommentsPage(
            page: 2,
            sort: sort,
            hasMore: false,
            items: const <ComicCommentItem>[
              // Duplicate id=10 from page 1 must be deduplicated.
              ComicCommentItem(
                id: '10',
                author: '作者10',
                timeText: '2026-12-12',
                content: '重复的第 10 条评论',
              ),
              ComicCommentItem(
                id: '11',
                author: '作者11',
                timeText: '2026-12-13',
                content: '第二页新增评论',
              ),
            ],
          );
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicCommentsSheet(
                comicId: 2026,
                fetcherForTest: fetcher,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Reply hierarchy: first 2 visible, 3rd hidden until expanded.
        expect(find.text('第一条回复'), findsOneWidget);
        expect(find.text('第二条回复'), findsOneWidget);
        expect(find.text('第三条隐藏回复'), findsNothing);
        await tester.tap(find.text('展开其余 1 条回复（共 3 条）'));
        await tester.pumpAndSettle();
        expect(find.text('第三条隐藏回复'), findsOneWidget);
        expect(find.text('收起回复'), findsOneWidget);

        // Folded comment reveal.
        expect(find.text('该评论已折叠'), findsOneWidget);
        expect(find.text('折叠后的纯文本内容'), findsNothing);
        await tester.tap(find.text('展开内容'));
        await tester.pumpAndSettle();
        expect(find.text('折叠后的纯文本内容'), findsOneWidget);

        // Scroll to footer -> triggers page 2 (first attempt fails cleanly).
        await tester.drag(find.byKey(comicCommentsListKey), const Offset(0, -1800));
        await tester.pumpAndSettle();
        expect(page2Attempts, 1);
        expect(find.text('重试加载更多'), findsOneWidget);

        // Retry page 2 -> deduplicates id=10 and appends id=11.
        await tester.tap(find.byKey(comicCommentsLoadMoreButtonKey));
        await tester.pumpAndSettle();
        expect(page2Attempts, 2);
        expect(find.text('第二页新增评论'), findsOneWidget);
        expect(find.text('重复的第 10 条评论'), findsNothing);
        expect(find.text('已显示全部评论（第 2 页）'), findsOneWidget);
      },
    );

    testWidgets(
      'displays challenge/permission/empty states, retries cleanly, and safely discards late response after close',
      (tester) async {
        var stage = 0;
        final lateCompleter = Completer<ComicCommentsPage>();

        Future<ComicCommentsPage> fetcher({
          required int comicId,
          required int page,
          required CommentSort sort,
        }) {
          stage++;
          if (stage == 1) {
            return Future<ComicCommentsPage>.error(
              const CommentLoadException(
                CommentErrorKind.challenge,
                '站点触发人机验证，请稍后重试',
              ),
            );
          }
          if (stage == 2) {
            return Future<ComicCommentsPage>.error(
              const CommentLoadException(
                CommentErrorKind.permissionRestricted,
                '当前评论区需要登录或存在权限限制',
              ),
            );
          }
          if (stage == 3) {
            return Future<ComicCommentsPage>.value(
              const ComicCommentsPage(
                items: <ComicCommentItem>[],
                page: 1,
                sort: CommentSort.hot,
                totalCount: 0,
                hasMore: false,
              ),
            );
          }
          return lateCompleter.future;
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ComicCommentsSheet(
                comicId: 3030,
                fetcherForTest: fetcher,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('需要验证或暂时受限'), findsOneWidget);

        // Retry -> permission restricted.
        await tester.tap(find.byKey(comicCommentsRetryButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('评论区访问受限'), findsOneWidget);

        // Retry -> empty state.
        await tester.tap(find.byKey(comicCommentsRetryButtonKey));
        await tester.pumpAndSettle();
        expect(find.text('暂无评论'), findsOneWidget);

        // Refresh starts an in-flight request; unmount before it finishes.
        await tester.tap(find.byKey(comicCommentsRetryButtonKey));
        await tester.pump();
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        lateCompleter.complete(
          const ComicCommentsPage(
            items: <ComicCommentItem>[
              ComicCommentItem(
                id: '99',
                author: '迟到评论',
                timeText: '2026-12-14',
                content: '不应崩溃或保留',
              ),
            ],
            page: 1,
            sort: CommentSort.hot,
            hasMore: false,
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'adapts to dark theme, 320dp narrow screen, and 2.0x text scale without overflow',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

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
                  comicId: 4040,
                  fetcherForTest: ({
                    required int comicId,
                    required int page,
                    required CommentSort sort,
                  }) async {
                    return const ComicCommentsPage(
                      page: 1,
                      sort: CommentSort.hot,
                      totalCount: 128,
                      hasMore: true,
                      items: <ComicCommentItem>[
                        ComicCommentItem(
                          id: '1',
                          author: '一个非常长非常长的测试昵称用于窄屏换行检验',
                          timeText: '2026-12-14',
                          content: '暗色主题与 320dp 窄屏 2.0x 字体缩放下的纯文本评论正文测试。',
                          replies: <ComicCommentReply>[
                            ComicCommentReply(
                              id: 'r1',
                              author: '楼中楼较长测试昵称',
                              replyTo: '回覆 @一个非常长非常长的测试昵称',
                              timeText: '2天前',
                              content: '窄屏回复内容正常换行不溢出。',
                            ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(comicCommentsSheetKey), findsOneWidget);
        expect(find.text('评论 (128)'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
