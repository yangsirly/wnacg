import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show NavigationActionPolicy;
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/official_account_screen.dart';

const String _origin = 'https://mirror-a.example';

Future<OfficialAccountWebViewTestBridge> _pumpAccountScreen(
  WidgetTester tester, {
  String host = _origin,
  String os = 'android',
  void Function(OfficialAccountWebViewTestBridge bridge)? onBridge,
}) async {
  OfficialAccountWebViewTestBridge? captured;
  await tester.pumpWidget(
    MaterialApp(
      home: OfficialAccountScreen(
        hostOverride: host,
        operatingSystemOverride: os,
        webViewBuilderForTest: (_, bridge) {
          captured = bridge;
          onBridge?.call(bridge);
          return const ColoredBox(
            key: ValueKey('mock_official_account_webview'),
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
  test('账户中心地址与已验证官网路由严格校验', () {
    final origin = Uri.parse(_origin);
    expect(
      OfficialAccountPolicy.buildAccountUri(origin: origin)?.toString(),
      '$_origin/users.html',
    );
    expect(
      OfficialAccountPolicy.buildProfileEditUri(origin: origin)?.toString(),
      '$_origin/users-users_edit.html',
    );

    const verifiedPaths = <String>[
      '/users.html',
      '/users-users_edit.html',
      '/users-userpic.html',
      '/users-block.html',
      '/users-users_fav.html',
      '/users-users_sixin.html',
      '/users-users_notify.html',
      '/users-favclass.html',
      '/users-albums.html',
      '/users-users_guanz.html',
      '/users-users_fensi.html',
      '/ticket.html',
      '/mtr-pay.html',
      '/mtr-pay-mod-mcolor.html',
      '/mtr-my.html',
      '/mtr-hall.html',
      '/mtr-crowd.html',
    ];
    for (final path in verifiedPaths) {
      expect(OfficialAccountPolicy.isOfficialUserAreaPath(path), isTrue);
      expect(
        OfficialAccountPolicy.evaluateTopLevelNavigation(
          origin: origin,
          target: Uri.parse('$_origin$path'),
        ),
        path == '/users.html'
            ? OfficialAccountNavigationScope.accountHome
            : OfficialAccountNavigationScope.accountMenu,
        reason: path,
      );
    }
    expect(
      OfficialAccountPolicy.isProfileSavePostPath(
        '/users-save_useredit-id-123.html',
      ),
      isTrue,
    );

    for (final raw in <String>[
      'http://mirror-a.example',
      'https://mirror-a.example:8443',
      'https://user@mirror-a.example',
      'https://mirror-a.example/users.html?x=1',
      'https://mirror-a.example/users.html#profile',
      'https://mirror-a.example/index.html',
    ]) {
      expect(
        OfficialAccountPolicy.buildAccountUri(origin: Uri.parse(raw)),
        isNull,
        reason: raw,
      );
    }
  });

  test('资料保存只接受用户触发的同源 POST，拒绝 GET、重定向和猜测路径', () {
    final origin = Uri.parse(_origin);
    final saveUri = Uri.parse('$_origin/users-save_useredit-id-123.html');
    OfficialAccountNavigationScope scope(
      Uri target, {
      String? method,
      bool isRedirect = false,
      bool userInitiated = false,
    }) => OfficialAccountPolicy.evaluateTopLevelNavigation(
      origin: origin,
      target: target,
      method: method,
      isRedirect: isRedirect,
      userInitiated: userInitiated,
    );

    expect(
      scope(saveUri, method: 'POST', userInitiated: true),
      OfficialAccountNavigationScope.profileSavePost,
    );
    expect(scope(saveUri), OfficialAccountNavigationScope.sessionLost);
    expect(
      scope(saveUri, method: 'GET', userInitiated: true),
      OfficialAccountNavigationScope.sessionLost,
    );
    expect(
      scope(saveUri, method: 'POST'),
      OfficialAccountNavigationScope.sessionLost,
    );
    expect(
      scope(saveUri, method: 'POST', isRedirect: true, userInitiated: true),
      OfficialAccountNavigationScope.sessionLost,
    );
    expect(
      scope(
        Uri.parse('$_origin/users.html'),
        method: 'POST',
        userInitiated: true,
      ),
      OfficialAccountNavigationScope.disallowedBrowsing,
    );
    expect(
      scope(Uri.parse('$_origin/users-users_edit-id-123.html')),
      OfficialAccountNavigationScope.disallowedBrowsing,
    );
    expect(
      OfficialAccountPolicy.allowsTopLevel(
        OfficialAccountNavigationScope.profileSavePost,
      ),
      isTrue,
    );
  });

  test('仅允许同源官网用户区菜单路由，不猜测编辑表单或执行退出', () {
    final origin = Uri.parse(_origin);
    OfficialAccountNavigationScope scope(String? raw) =>
        OfficialAccountPolicy.evaluateTopLevelNavigation(
          origin: origin,
          target: raw == null ? null : Uri.parse(raw),
        );

    expect(
      scope('$_origin/users.html'),
      OfficialAccountNavigationScope.accountHome,
    );
    expect(
      scope('$_origin/users-users_fav.html'),
      OfficialAccountNavigationScope.accountMenu,
    );
    expect(
      scope('$_origin/users-favclass.html'),
      OfficialAccountNavigationScope.accountMenu,
    );
    expect(
      scope('$_origin/users-login.html'),
      OfficialAccountNavigationScope.sessionLost,
    );
    expect(
      scope('$_origin/users-logout.html'),
      OfficialAccountNavigationScope.sessionLost,
    );

    for (final raw in <String>[
      '$_origin/users-save_fav-id-7.html',
      '$_origin/users-fav_del-id-7.html',
      '$_origin/users.html?edit=1',
      '$_origin/favorites.html',
      'https://evil.example/users.html',
      'http://mirror-a.example/users.html',
    ]) {
      final expected = raw.contains('evil.example') || raw.startsWith('http://')
          ? OfficialAccountNavigationScope.blockedBySecurityPolicy
          : (raw.contains('save_fav') || raw.contains('fav_del')
                ? OfficialAccountNavigationScope.sessionLost
                : OfficialAccountNavigationScope.disallowedBrowsing);
      expect(scope(raw), expected, reason: raw);
    }

    expect(
      OfficialAccountPolicy.allowsTopLevel(
        OfficialAccountNavigationScope.accountHome,
      ),
      isTrue,
    );
    expect(
      OfficialAccountPolicy.allowsTopLevel(
        OfficialAccountNavigationScope.accountMenu,
      ),
      isTrue,
    );
    expect(
      OfficialAccountPolicy.allowsTopLevel(
        OfficialAccountNavigationScope.sessionLost,
      ),
      isFalse,
    );
  });

  testWidgets('复用官网会话、拦截越界导航并给出会话恢复提示', (tester) async {
    var reloads = 0;
    final bridge = await _pumpAccountScreen(
      tester,
      onBridge: (b) => b.registerReloadHandler(() => reloads++),
    );

    expect(bridge.initialUri.toString(), '$_origin/users.html');
    expect(
      find.byKey(const ValueKey('mock_official_account_webview')),
      findsOneWidget,
    );
    expect(find.textContaining('资料与表单由官网处理'), findsOneWidget);

    expect(
      await bridge.handleNavigationAction(
        Uri.parse('$_origin/users-users_fav.html'),
      ),
      NavigationActionPolicy.ALLOW,
    );
    final profileSaveUri = Uri.parse(
      '$_origin/users-save_useredit-id-123.html',
    );
    expect(
      await bridge.handleAndroidMainFrameRequest(
        profileSaveUri,
        method: 'POST',
        hasGesture: true,
      ),
      isNull,
      reason: 'Android POST is allowed without shouldOverrideUrlLoading',
    );
    await bridge.handleLoadStart(profileSaveUri);
    await bridge.handleLoadStop(profileSaveUri);
    expect(
      await bridge.handleAndroidMainFrameRequest(
        profileSaveUri,
        method: 'POST',
        hasGesture: true,
        isRedirect: true,
      ),
      isNotNull,
      reason: 'redirected profile POST is blocked',
    );
    expect(
      await bridge.handleAndroidMainFrameRequest(
        Uri.parse('$_origin/users-users_fav.html'),
        method: 'GET',
      ),
      isNull,
      reason: 'normal same-origin navigation is allowed',
    );
    await bridge.handleLoadStart(profileSaveUri);
    expect(
      await bridge.handleAndroidMainFrameRequest(
        profileSaveUri,
        method: 'POST',
        hasGesture: true,
      ),
      isNull,
      reason:
          'load start may precede the request guard for a valid profile POST',
    );
    await bridge.handleLoadStop(profileSaveUri);
    expect(
      await bridge.handleAndroidMainFrameRequest(
        profileSaveUri,
        method: 'POST',
      ),
      isNotNull,
      reason: 'profile POST without a user gesture is blocked',
    );
    expect(
      await bridge.handleNavigationAction(
        profileSaveUri,
        method: 'POST',
        hasGesture: true,
      ),
      NavigationActionPolicy.ALLOW,
    );
    await bridge.handleLoadStart(profileSaveUri);
    await bridge.handleLoadStop(profileSaveUri);
    expect(
      await bridge.handleNavigationAction(
        profileSaveUri,
        method: 'GET',
        hasGesture: true,
      ),
      NavigationActionPolicy.CANCEL,
    );

    expect(
      await bridge.handleNavigationAction(
        Uri.parse('$_origin/users-users_fav.html'),
      ),
      NavigationActionPolicy.ALLOW,
    );
    expect(
      await bridge.handleNavigationAction(
        Uri.parse('$_origin/users-login.html'),
      ),
      NavigationActionPolicy.CANCEL,
    );
    await tester.pump();
    expect(find.textContaining('登录状态可能已失效'), findsOneWidget);
    expect(find.textContaining('未执行退出登录'), findsOneWidget);
    expect(find.byKey(officialAccountReloginButtonKey), findsOneWidget);

    expect(
      await bridge.handleNavigationAction(
        Uri.parse('https://evil.example/users.html'),
      ),
      NavigationActionPolicy.CANCEL,
    );
    await tester.pump();
    expect(find.textContaining('已拦截非当前站点的不安全跳转或弹窗'), findsOneWidget);
    await tester.tap(find.byKey(officialAccountReturnButtonKey));
    await tester.pumpAndSettle();
    expect(reloads, 1);

    await bridge.handleLoadStart(Uri.parse('$_origin/users.html'));
    await tester.pump();
    expect(find.textContaining('资料与表单由官网处理'), findsOneWidget);
  });

  testWidgets('我的主页提供安全的修改资料直达操作', (tester) async {
    Uri? requested;
    await _pumpAccountScreen(
      tester,
      onBridge: (bridge) => bridge.registerLoadUrlHandler((target) {
        requested = target;
      }),
    );

    expect(find.byTooltip('修改资料（昵称、密码）'), findsOneWidget);
    await tester.tap(find.byKey(officialAccountEditProfileButtonKey));
    await tester.pump();

    expect(requested?.toString(), '$_origin/users-users_edit.html');
  });

  testWidgets('无效来源或不支持平台不创建 WebView', (tester) async {
    var built = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: OfficialAccountScreen(
          key: const ValueKey('invalid_http_account_screen'),
          hostOverride: 'http://mirror-a.example',
          operatingSystemOverride: 'android',
          webViewBuilderForTest: (_, _) {
            built++;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('不是有效的 HTTPS 站点来源'), findsOneWidget);
    expect(built, 0);

    await tester.pumpWidget(
      MaterialApp(
        home: OfficialAccountScreen(
          key: const ValueKey('unsupported_platform_account_screen'),
          hostOverride: _origin,
          operatingSystemOverride: 'linux',
          webViewBuilderForTest: (_, _) {
            built++;
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('当前系统未启用内置官网页面'), findsOneWidget);
    expect(built, 0);
  });
}
