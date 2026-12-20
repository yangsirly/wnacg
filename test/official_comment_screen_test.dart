import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show NavigationActionPolicy;
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/lab/comments/official_comment_screen.dart';

const String _origin = 'https://mirror-a.example';

class _RecordingNavigatorObserver extends NavigatorObserver {
  final List<Route<dynamic>> pushedRoutes = <Route<dynamic>>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushedRoutes.add(route);
  }
}

Future<OfficialCommentWebViewTestBridge> _pumpCommentScreen(
  WidgetTester tester, {
  int comicId = 1001,
  String host = _origin,
  String os = 'android',
  bool disableAnimations = false,
  void Function(OfficialCommentWebViewTestBridge bridge)? onBridge,
}) async {
  OfficialCommentWebViewTestBridge? captured;
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) {
        if (!disableAnimations) return child!;
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        );
      },
      home: OfficialCommentScreen(
        comicId: comicId,
        hostOverride: host,
        operatingSystemOverride: os,
        webViewBuilderForTest: (_, bridge) {
          captured = bridge;
          onBridge?.call(bridge);
          return const ColoredBox(
            key: ValueKey('mock_official_webview'),
            color: Colors.white,
          );
        },
      ),
    ),
  );
  await tester.pump();
  expect(captured, isNotNull);
  return captured!;
}

void main() {
  test('buildCommentUri 严格校验来源与作品编号', () {
    final origin = Uri.parse('https://Mirror-A.Example');
    expect(
      OfficialCommentPolicy.buildCommentUri(
        origin: origin,
        comicId: 42,
      )?.toString(),
      '$_origin/comment-index-aid-42.html',
    );
    expect(
      OfficialCommentPolicy.commentIndexPath(42),
      '/comment-index-aid-42.html',
    );
    for (final id in <int>[0, -1]) {
      expect(OfficialCommentPolicy.commentIndexPath(id), isNull);
      expect(
        OfficialCommentPolicy.buildCommentUri(origin: origin, comicId: id),
        isNull,
      );
    }
    for (final raw in <String>[
      'http://mirror-a.example',
      'https://mirror-a.example:8443',
      'https://user@mirror-a.example',
      'https://mirror-a.example/path',
      'https://mirror-a.example?q=1',
      'https://mirror-a.example#frag',
    ]) {
      expect(
        OfficialCommentPolicy.buildCommentUri(
          origin: Uri.parse(raw),
          comicId: 42,
        ),
        isNull,
        reason: raw,
      );
    }
  });

  test('策略仅允许精确评论页、已核实分页与登录/验证流程', () {
    final origin = Uri.parse(_origin);
    OfficialCommentNavigationScope scope(String? target, {Uri? from}) {
      return OfficialCommentPolicy.evaluateTopLevelNavigation(
        origin: from ?? origin,
        target: target == null ? null : Uri.parse(target),
        comicId: 1001,
      );
    }

    expect(
      scope('$_origin/comment-index-aid-1001.html'),
      OfficialCommentNavigationScope.commentIndex,
    );
    expect(
      scope('$_origin/comment-index-aid-1001.html#comments'),
      OfficialCommentNavigationScope.commentIndex,
    );
    expect(
      scope('$_origin/?ctl=comment&act=frag&aid=1001&sort=hot&page=2'),
      OfficialCommentNavigationScope.commentPagination,
    );
    expect(
      scope('$_origin/?ctl=comment&act=frag&aid=1001&sort=new&page=1'),
      OfficialCommentNavigationScope.commentPagination,
    );
    expect(
      scope('$_origin/?ctl=comment&act=frag&aid=1001'),
      OfficialCommentNavigationScope.commentPagination,
    );

    for (final raw in <String>[
      '$_origin/comment-index-aid-1001.html?x=1',
      '$_origin/comment-index-aid-1002.html',
      '$_origin/comment-index-aid-1001.html/',
      '$_origin/comment-index-aid-1001.htm',
      '$_origin/?ctl=comment&act=frag&aid=1002',
      '$_origin/?ctl=comment&act=frag&aid=1001&sort=old',
      '$_origin/?ctl=comment&act=frag&aid=1001&page=0',
      '$_origin/?ctl=comment&act=frag&aid=1001&extra=1',
      '$_origin/?ctl=comment&act=frag&aid=1001&page=1&page=2',
      '$_origin/index.php?ctl=comment&act=frag&aid=1001',
      '$_origin/',
      '$_origin/users.html',
      '$_origin/index.html',
    ]) {
      expect(
        scope(raw),
        OfficialCommentNavigationScope.disallowedBrowsing,
        reason: raw,
      );
    }

    for (final raw in <String>[
      '$_origin/users-login.html',
      '$_origin/users-dologin.html?x=1',
      '$_origin/users-verify.html',
      '$_origin/index.php?ctl=slider&act=get',
      '$_origin/?ctl=slider&act=get',
    ]) {
      expect(
        scope(raw),
        OfficialCommentNavigationScope.loginFlow,
        reason: raw,
      );
    }

    for (final raw in <String>[
      'https://evil.example/comment-index-aid-1001.html',
      'http://mirror-a.example/comment-index-aid-1001.html',
      'https://mirror-a.example:8443/comment-index-aid-1001.html',
      'https://user@mirror-a.example/comment-index-aid-1001.html',
      'https://mirror-a.example/ads/track',
    ]) {
      expect(
        scope(raw),
        OfficialCommentNavigationScope.blockedBySecurityPolicy,
        reason: raw,
      );
    }
    expect(scope(null), OfficialCommentNavigationScope.blockedBySecurityPolicy);
    expect(
      OfficialCommentPolicy.evaluateTopLevelNavigation(
        origin: Uri.parse('http://mirror-a.example'),
        target: Uri.parse('http://mirror-a.example/comment-index-aid-1001.html'),
        comicId: 1001,
      ),
      OfficialCommentNavigationScope.blockedBySecurityPolicy,
    );

    expect(
      OfficialCommentPolicy.allowsTopLevel(
        OfficialCommentNavigationScope.commentIndex,
      ),
      isTrue,
    );
    expect(
      OfficialCommentPolicy.allowsTopLevel(
        OfficialCommentNavigationScope.commentPagination,
      ),
      isTrue,
    );
    expect(
      OfficialCommentPolicy.allowsTopLevel(
        OfficialCommentNavigationScope.loginFlow,
      ),
      isTrue,
    );
    expect(
      OfficialCommentPolicy.allowsTopLevel(
        OfficialCommentNavigationScope.disallowedBrowsing,
      ),
      isFalse,
    );
    expect(
      OfficialCommentPolicy.allowsTopLevel(
        OfficialCommentNavigationScope.blockedBySecurityPolicy,
      ),
      isFalse,
    );
  });

  testWidgets('WebView 仅放行当前评论页与登录流程，并拦截其他页面、弹窗和跨站子框架', (
    tester,
  ) async {
    var reloads = 0;
    final bridge = await _pumpCommentScreen(
      tester,
      onBridge: (b) => b.registerReloadHandler(() => reloads++),
    );

    expect(
      bridge.initialUri.toString(),
      '$_origin/comment-index-aid-1001.html',
    );
    expect(find.byKey(const ValueKey('mock_official_webview')), findsOneWidget);
    expect(find.textContaining('结果以官网为准'), findsOneWidget);
    bridge.setProgress(0.5);
    await tester.pump();
    expect(find.byKey(officialCommentProgressBarKey), findsOneWidget);

    final indexUri = Uri.parse('$_origin/comment-index-aid-1001.html');
    // 弹窗被拦截并消费 fallback：同一目标首次导航取消，随后正常导航放行。
    expect(bridge.handleCreateWindow(indexUri), isFalse);
    await tester.pump();
    expect(find.textContaining('已拦截跨站、弹窗或非 HTTPS 请求'), findsOneWidget);
    expect(
      await bridge.handleNavigationAction(indexUri),
      NavigationActionPolicy.CANCEL,
    );
    expect(
      await bridge.handleNavigationAction(indexUri),
      NavigationActionPolicy.ALLOW,
    );
    await tester.pump();
    expect(find.textContaining('结果以官网为准'), findsOneWidget);

    expect(
      await bridge.handleNavigationAction(
        Uri.parse('$_origin/?ctl=comment&act=frag&aid=1001&sort=hot&page=2'),
      ),
      NavigationActionPolicy.ALLOW,
    );
    expect(
      await bridge.handleNavigationAction(
        Uri.parse('$_origin/comment-index-aid-1002.html'),
      ),
      NavigationActionPolicy.CANCEL,
    );
    await tester.pump();
    expect(find.textContaining('已拦截评论区以外的页面'), findsOneWidget);
    expect(find.byKey(officialCommentReturnButtonKey), findsOneWidget);

    expect(
      await bridge.handleNavigationAction(
        Uri.parse('$_origin/users-login.html'),
      ),
      NavigationActionPolicy.ALLOW,
    );
    await tester.pump();
    expect(find.textContaining('官网要求登录或验证'), findsOneWidget);
    expect(find.byKey(officialCommentReturnButtonKey), findsOneWidget);

    expect(
      await bridge.handleNavigationAction(
        Uri.parse('https://evil.example/comment-index-aid-1001.html'),
      ),
      NavigationActionPolicy.CANCEL,
    );
    expect(
      await bridge.handleNavigationAction(
        Uri.parse('http://mirror-a.example/comment-index-aid-1001.html'),
      ),
      NavigationActionPolicy.CANCEL,
    );
    expect(
      await bridge.handleNavigationAction(
        Uri.parse('https://challenges.cloudflare.com/cdn-cgi/challenge'),
        isForMainFrame: false,
      ),
      NavigationActionPolicy.ALLOW,
    );
    expect(
      await bridge.handleNavigationAction(
        Uri.parse('https://evil.example/frame'),
        isForMainFrame: false,
      ),
      NavigationActionPolicy.CANCEL,
    );
    await tester.pump();
    expect(find.textContaining('已拦截跨站、弹窗或非 HTTPS 请求'), findsOneWidget);

    await tester.tap(find.byKey(officialCommentReturnButtonKey));
    await tester.pumpAndSettle();
    expect(reloads, 1);
    expect(find.textContaining('结果以官网为准'), findsOneWidget);
  });

  testWidgets('加载失败可重试，离开评论区跳转时手动返回', (tester) async {
    var reloads = 0;
    final bridge = await _pumpCommentScreen(
      tester,
      onBridge: (b) => b.registerReloadHandler(() => reloads++),
    );

    bridge.reportLoadError();
    await tester.pump();
    expect(find.textContaining('页面加载失败'), findsOneWidget);
    expect(find.byKey(officialCommentRetryButtonKey), findsOneWidget);
    expect(find.byKey(officialCommentReturnButtonKey), findsNothing);
    await tester.tap(find.byKey(officialCommentRetryButtonKey));
    await tester.pumpAndSettle();
    expect(reloads, 1);
    expect(find.textContaining('结果以官网为准'), findsOneWidget);

    await bridge.handleLoadStart(Uri.parse('$_origin/users.html'));
    await tester.pump();
    expect(find.textContaining('已拦截评论区以外的页面'), findsOneWidget);
    expect(find.byKey(officialCommentReturnButtonKey), findsOneWidget);
    await tester.tap(find.byKey(officialCommentReturnButtonKey));
    await tester.pumpAndSettle();
    expect(reloads, 2);

    await bridge.handleLoadStart(
      Uri.parse('https://evil.example/comment-index-aid-1001.html'),
    );
    await tester.pump();
    expect(find.textContaining('已拦截跨站、弹窗或非 HTTPS 请求'), findsOneWidget);

    await bridge.handleLoadStop(
      Uri.parse('$_origin/comment-index-aid-1001.html'),
    );
    await tester.pump();
    expect(find.textContaining('结果以官网为准'), findsOneWidget);
  });

  testWidgets('无效作品编号、无效来源和不支持的平台不创建 WebView', (tester) async {
    var built = 0;
    Widget buildScreen({
      required Key key,
      required int comicId,
      required String host,
      required String os,
    }) {
      return MaterialApp(
        home: OfficialCommentScreen(
          key: key,
          comicId: comicId,
          hostOverride: host,
          operatingSystemOverride: os,
          webViewBuilderForTest: (_, _) {
            built++;
            return const SizedBox();
          },
        ),
      );
    }

    await tester.pumpWidget(
      buildScreen(
        key: const ValueKey('invalid_comic'),
        comicId: 0,
        host: _origin,
        os: 'android',
      ),
    );
    await tester.pump();
    expect(find.textContaining('作品编号无效'), findsOneWidget);
    expect(built, 0);

    await tester.pumpWidget(
      buildScreen(
        key: const ValueKey('invalid_host'),
        comicId: 1001,
        host: 'http://mirror-a.example',
        os: 'android',
      ),
    );
    await tester.pump();
    expect(find.textContaining('不是有效的 HTTPS 站点来源'), findsOneWidget);
    expect(built, 0);

    await tester.pumpWidget(
      buildScreen(
        key: const ValueKey('unsupported_os'),
        comicId: 1001,
        host: _origin,
        os: 'linux',
      ),
    );
    await tester.pump();
    expect(find.textContaining('当前系统未启用内置评论区页面'), findsOneWidget);
    expect(built, 0);
  });

  testWidgets('减少动态效果时使用静态进度条', (tester) async {
    final bridge = await _pumpCommentScreen(tester, disableAnimations: true);
    bridge.setProgress(0.4);
    await tester.pump();
    expect(find.byKey(officialCommentProgressBarKey), findsNothing);
    expect(find.byKey(officialCommentStaticProgressKey), findsOneWidget);
  });

  testWidgets('openOfficialComments 仅在用户点击后打开并遵循减少动态效果', (tester) async {
    Future<void> runCase({
      required Key buttonKey,
      required bool reduceMotion,
    }) async {
      final observer = _RecordingNavigatorObserver();
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          navigatorObservers: <NavigatorObserver>[observer],
          builder: (context, child) {
            final data = MediaQuery.of(context);
            return MediaQuery(
              data: reduceMotion
                  ? data.copyWith(disableAnimations: true)
                  : data,
              child: child!,
            );
          },
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: buttonKey,
                  onPressed: () {
                    openOfficialComments(context, 0);
                  },
                  child: const Text('打开评论'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(officialCommentScreenKey), findsNothing);
      final beforeCount = observer.pushedRoutes.length;
      await tester.tap(find.byKey(buttonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(officialCommentScreenKey), findsOneWidget);
      expect(find.textContaining('作品编号无效'), findsOneWidget);
      expect(observer.pushedRoutes.length, beforeCount + 1);
      final route = observer.pushedRoutes.last;
      expect(route, isA<TransitionRoute<dynamic>>());
      final transitionRoute = route as TransitionRoute<dynamic>;
      if (reduceMotion) {
        expect(transitionRoute.transitionDuration, Duration.zero);
        expect(transitionRoute.reverseTransitionDuration, Duration.zero);
      } else {
        expect(transitionRoute.transitionDuration, isNot(Duration.zero));
      }
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byKey(officialCommentScreenKey), findsNothing);
    }

    await runCase(
      buttonKey: const ValueKey('open_comments_normal'),
      reduceMotion: false,
    );
    await runCase(
      buttonKey: const ValueKey('open_comments_reduced'),
      reduceMotion: true,
    );
  });
}
