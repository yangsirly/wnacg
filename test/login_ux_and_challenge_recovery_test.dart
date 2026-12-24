import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show NavigationActionPolicy, WebResourceErrorType;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/cache.dart' as cache;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/backend/storage.dart';
import 'package:wnacg/basic/entities.dart';
import 'package:wnacg/configs/content_convert.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/configs/themes.dart';
import 'package:wnacg/screens/components/content_error.dart';
import 'package:wnacg/screens/components/error_types.dart';
import 'package:wnacg/screens/components/official_webview_scaffold.dart';
import 'package:wnacg/screens/home_screen.dart';
import 'package:wnacg/screens/official_account_screen.dart';
import 'package:wnacg/screens/site_challenge_screen.dart';
import 'package:wnacg/screens/site_login_screen.dart';

const String _originA = 'https://mirror-a.example';
const String _originB = 'https://mirror-b.example';

const List<String> _forbiddenJargonTokens = <String>[
  'shouldInterceptRequest',
  'WKWebView',
  'WKContentRuleList',
  'contentBlockers',
  'WebResourceRequested',
  '403',
  'Service Worker',
  'WebSocket',
  'about:blank',
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    site.clearSiteClearanceCookies();
    site.setSiteHttpClient(null);
    login_state.resetLoginStateForTest();
    account.resetAccountServiceForTest();
  });

  group('Solution 1: Plain login/account copy, inline recovery, safe logout', () {
    testWidgets(
      'SiteLoginScreen security dialog uses plain Chinese with zero raw WebView API terms',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: SiteLoginScreen(
              operatingSystemOverride: 'android',
              hostOverride: _originA,
              clearOriginCookiesForTest: (_) async {},
              readOriginCookiesForTest: (_) async => 'sid=ok',
              saveCookiesForTest: (_) async {},
              webViewBuilderForTest: (_, _) =>
                  const ColoredBox(color: Colors.white),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('site_login_security_button')),
        );
        await tester.pumpAndSettle();

        final dialog = find.byKey(const ValueKey('site_login_security_dialog'));
        expect(dialog, findsOneWidget);

        final allText = tester
            .widgetList<Text>(
              find.descendant(of: dialog, matching: find.byType(Text)),
            )
            .map((t) => t.data ?? '')
            .join('\n');
        for (final token in _forbiddenJargonTokens) {
          expect(
            allText,
            isNot(contains(token)),
            reason: 'Security dialog must not expose raw API token "$token"',
          );
        }
        expect(allText, contains('当前分流隔离'));
        expect(allText, contains('广告与弹窗拦截'));
        expect(allText, contains('登录信息隔离'));
      },
    );

    testWidgets(
      'SiteLoginScreen shows unclipped error text and inline 切换分流 reload on mirror-recoverable errors',
      (WidgetTester tester) async {
        host_config.host = _originA;
        addTearDown(() => host_config.host = host_config.defaultSiteHost);

        SiteLoginWebViewTestBridge? bridge;
        final clearedOrigins = <String>[];
        var mirrorPickerCalls = 0;
        var reloadCalls = 0;
        account.AccountFailureStage stageToThrow =
            account.AccountFailureStage.challengeOrBlocked;

        await tester.pumpWidget(
          MaterialApp(
            home: SiteLoginScreen(
              operatingSystemOverride: 'android',
              clearOriginCookiesForTest: (origin) async {
                clearedOrigins.add(origin.toString());
              },
              readOriginCookiesForTest: (_) async => 'sid=test_token',
              saveCookiesForTest: (_) async {
                throw account.AccountException.network(
                  'challenge',
                  stage: stageToThrow,
                );
              },
              chooseMirrorForTest: (_) async {
                mirrorPickerCalls++;
                host_config.host = _originB;
                return true;
              },
              webViewBuilderForTest: (_, b) {
                bridge = b;
                b.registerReloadHandler(() => reloadCalls++);
                return const ColoredBox(color: Colors.white);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        bridge!.markWebViewReady();
        await tester.pump();

        expect(clearedOrigins, equals(<String>[_originA]));

        // Trigger challengeOrBlocked -> unclipped text, no stage tag, inline 切换分流.
        await tester.tap(
          find.byKey(const ValueKey('site_login_complete_button')),
        );
        await tester.pumpAndSettle();

        final statusBar = find.byKey(const ValueKey('site_login_status_bar'));
        expect(statusBar, findsOneWidget);
        expect(find.textContaining('阶段：'), findsNothing);
        expect(
          find.byKey(const ValueKey('site_login_switch_mirror_button')),
          findsOneWidget,
        );
        final errorText = tester.widget<Text>(
          find.descendant(
            of: statusBar,
            matching: find.textContaining('站点返回风控或人机校验拦截'),
          ),
        );
        expect(errorText.maxLines, isNull);
        expect(errorText.overflow, isNull);

        // Tap inline 切换分流 -> switches host to Origin B, clears only Origin B, reloads.
        await tester.tap(
          find.byKey(const ValueKey('site_login_switch_mirror_button')),
        );
        await tester.pumpAndSettle();

        expect(mirrorPickerCalls, 1);
        expect(clearedOrigins, equals(<String>[_originA, _originB]));
        expect(reloadCalls, 1);
        expect(
          find.byKey(const ValueKey('site_login_switch_mirror_button')),
          findsNothing,
        );

        // Non-mirror-recoverable error (siteRejectedUnauthenticated) hides 切换分流.
        bridge!.markWebViewReady();
        await tester.pump();
        stageToThrow = account.AccountFailureStage.siteRejectedUnauthenticated;
        await tester.tap(
          find.byKey(const ValueKey('site_login_complete_button')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('还没有登录成功'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('site_login_switch_mirror_button')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'OfficialAccountScreen renders unclipped sessionLost banner with inline 重新登录 that refreshes page',
      (WidgetTester tester) async {
        var reloginCalls = 0;
        var reloadCalls = 0;
        OfficialAccountWebViewTestBridge? bridge;

        await tester.pumpWidget(
          MaterialApp(
            home: OfficialAccountScreen(
              hostOverride: _originA,
              operatingSystemOverride: 'android',
              reloginOpenerForTest: (_) async {
                reloginCalls++;
                return true;
              },
              webViewBuilderForTest: (_, b) {
                bridge = b;
                b.registerReloadHandler(() => reloadCalls++);
                return const ColoredBox(color: Colors.white);
              },
            ),
          ),
        );
        await tester.pump();

        expect(
          await bridge!.handleNavigationAction(
            Uri.parse('$_originA/users-login.html'),
          ),
          NavigationActionPolicy.CANCEL,
        );
        await tester.pump();

        final statusBar = find.byKey(officialAccountStatusBarKey);
        final statusText = tester.widget<Text>(
          find.descendant(
            of: statusBar,
            matching: find.textContaining('登录状态可能已失效'),
          ),
        );
        expect(statusText.maxLines, isNull);
        expect(statusText.overflow, isNull);
        expect(find.byKey(officialAccountReloginButtonKey), findsOneWidget);
        expect(find.byKey(officialAccountReturnButtonKey), findsOneWidget);

        await tester.tap(find.byKey(officialAccountReloginButtonKey));
        await tester.pumpAndSettle();

        expect(reloginCalls, 1);
        expect(reloadCalls, 1);
      },
    );

    testWidgets(
      'OfficialWebViewStatusBanner wraps text without maxLines clipping',
      (WidgetTester tester) async {
        const longMessage =
            '这是一段很长的状态提示文案，用来验证在小屏设备上完整展示而不会被两行省略号截断，确保用户能完整阅读恢复说明。';
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: OfficialWebViewStatusBanner(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white,
                icon: Icons.error_outline,
                text: longMessage,
              ),
            ),
          ),
        );
        final textWidget = tester.widget<Text>(find.text(longMessage));
        expect(textWidget.maxLines, isNull);
        expect(textWidget.overflow, isNull);
      },
    );

    testWidgets(
      'LoginStateSetting shows tips when 我的主页 is blocked and confirms logout with error styling in success and fail states',
      (WidgetTester tester) async {
        host_config.host = _originA;
        addTearDown(() => host_config.host = host_config.defaultSiteHost);

        var clearCalls = 0;
        final props = <String, String>{
          'blocked_account_page_${Uri.encodeComponent(_originA)}': '1',
        };
        login_state.resetLoginStateForTest(
          loginUserLoader: () async => const LoginUser(nicename: 'ReaderA'),
          sessionClearer: () async => clearCalls++,
          webViewCookieCleaner: (_) async {},
          propertyReader: (key) async => props[key] ?? '',
          propertyWriter: (key, value) async => props[key] = value,
        );
        account.configureAccountServiceForTest(
          account.AccountService(store: _MemorySessionStore()),
        );
        await login_state.initLogin();
        expect(login_state.loginState, login_state.LoginState.success);

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: login_state.LoginStateSetting()),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Blocked 我的主页 shows explanatory tips in chooseListDialog.
        await tester.tap(find.byType(login_state.LoginStateSetting));
        await tester.pumpAndSettle();
        expect(find.text('我的主页'), findsNothing);
        expect(find.textContaining('暂不可打开「我的主页」'), findsOneWidget);

        // 2. Selecting 退出登录 in LoginState.success opens AlertDialog with error styling.
        await tester.tap(find.text('退出登录'));
        await tester.pumpAndSettle();
        expect(find.byKey(login_state.logoutConfirmDialogKey), findsOneWidget);
        expect(find.textContaining('阅读记录、下载内容和书单不会被删除'), findsOneWidget);

        final confirmBtn = tester.widget<TextButton>(
          find.byKey(login_state.logoutConfirmSubmitKey),
        );
        final expectedErrorColor = Theme.of(
          tester.element(find.byKey(login_state.logoutConfirmDialogKey)),
        ).colorScheme.error;
        expect(
          confirmBtn.style?.foregroundColor?.resolve(<WidgetState>{}),
          expectedErrorColor,
        );

        // Cancel does not log out.
        await tester.tap(find.byKey(login_state.logoutConfirmCancelKey));
        await tester.pumpAndSettle();
        expect(clearCalls, 0);
        expect(login_state.loginState, login_state.LoginState.success);

        // Stale-session guard: host changes while confirmation dialog is open -> no logout.
        await tester.tap(find.byType(login_state.LoginStateSetting));
        await tester.pumpAndSettle();
        await tester.tap(find.text('退出登录'));
        await tester.pumpAndSettle();
        host_config.host = _originB;
        await tester.tap(find.byKey(login_state.logoutConfirmSubmitKey));
        await tester.pumpAndSettle();
        expect(clearCalls, 0);
        expect(login_state.loginState, login_state.LoginState.success);

        // 3. LoginState.fail also requires confirmation dialog before logout().
        host_config.host = _originA;
        login_state.resetLoginStateForTest(
          loginUserLoader: () async =>
              throw account.AccountException.network('timeout'),
          sessionClearer: () async => clearCalls++,
          webViewCookieCleaner: (_) async {},
          propertyReader: (key) async => props[key] ?? '',
          propertyWriter: (key, value) async => props[key] = value,
        );
        await login_state.initLogin();
        await tester.pumpAndSettle();
        expect(login_state.loginState, login_state.LoginState.fail);

        await tester.tap(find.byType(login_state.LoginStateSetting));
        await tester.pumpAndSettle();
        await tester.tap(find.text('退出登录'));
        await tester.pumpAndSettle();
        expect(find.byKey(login_state.logoutConfirmDialogKey), findsOneWidget);

        await tester.tap(find.byKey(login_state.logoutConfirmCancelKey));
        await tester.pumpAndSettle();
        expect(clearCalls, 0);
        expect(login_state.loginState, login_state.LoginState.fail);

        await tester.tap(find.byType(login_state.LoginStateSetting));
        await tester.pumpAndSettle();
        await tester.tap(find.text('退出登录'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(login_state.logoutConfirmSubmitKey));
        await tester.pumpAndSettle();
        expect(clearCalls, 1);
        expect(login_state.loginState, login_state.LoginState.noLogin);
      },
    );
  });

  group('Solution 2: Typed challenge classification & inline recovery', () {
    test(
      'errorType, firstLoadFailureCopy, and isMirrorSwitchableError classify challenges and HTTP 403/503 safely',
      () {
        const challenge = site.SiteChallengeException(
          'Cloudflare challenge <!doctype html> secret_cookie=xyz',
        );
        const http403 = site.SiteHttpException('Forbidden', statusCode: 403);
        const http503 = site.SiteHttpException(
          'Service Unavailable',
          statusCode: 503,
        );
        const http404 = site.SiteHttpException('Not Found', statusCode: 404);
        const accountChallenge = account.AccountException(
          account.AccountErrorKind.network,
          'WAF',
          stage: account.AccountFailureStage.challengeOrBlocked,
        );
        const noLogin = account.AccountException(
          account.AccountErrorKind.noLogin,
          'NO_LOGIN',
        );
        const sessionChanged = account.AccountSessionChangedException();

        expect(errorType('$challenge'), ERROR_TYPE_CHALLENGE);
        expect(errorType('$http403'), ERROR_TYPE_CHALLENGE);
        expect(errorType('$http503'), ERROR_TYPE_CHALLENGE);
        expect(errorType('$http404'), isEmpty);

        for (final err in <Object>[
          challenge,
          http403,
          http503,
          accountChallenge,
        ]) {
          final copy = firstLoadFailureCopy(err);
          expect(copy, isNotNull, reason: 'Expected copy for $err');
          expect(copy!.message, isNot(contains('secret_cookie')));
          expect(copy.message, isNot(contains('<!doctype')));
          expect(isChallengeOrBlockError(err), isTrue);
          expect(isMirrorSwitchableError(err), isTrue);
        }

        expect(isChallengeOrBlockError(http404), isFalse);
        expect(isMirrorSwitchableError(http404), isFalse);

        expect(isReloginRecoverableError(noLogin), isTrue);
        expect(isReloginRecoverableError(sessionChanged), isTrue);
        expect(isReloginRecoverableError(challenge), isFalse);
      },
    );

    test(
      'siteGet attaches per-origin clearance cookies and aligned User-Agent only to matching origin',
      () async {
        final captured = <String, Map<String, String>>{};
        final client = MockClient((request) async {
          captured[request.url.origin] = Map<String, String>.from(
            request.headers,
          );
          return http.Response.bytes(
            utf8.encode('<html><body>ok</body></html>'),
            200,
          );
        });

        site.setSiteClearanceCookies(
          origin: _originA,
          cookie: 'cf_clearance=token_a_123; __cf_bm=bm_a',
          userAgent: account.accountDefaultUserAgent,
        );

        await site.siteGet(host: _originA, path: '/', client: client);
        await site.siteGet(host: _originB, path: '/', client: client);

        expect(
          captured[_originA]?['Cookie'],
          'cf_clearance=token_a_123; __cf_bm=bm_a',
        );
        expect(
          captured[_originA]?['User-Agent'],
          account.accountDefaultUserAgent,
        );

        expect(captured[_originB]?['Cookie'], isNull);
        expect(captured[_originB]?['User-Agent'], site.defaultSiteUserAgent);
      },
    );

    testWidgets(
      'SiteChallengeScreen allowlists challenges.cloudflare.com, blocks popups, and reads cookies only on explicit tap',
      (WidgetTester tester) async {
        SiteChallengeWebViewTestBridge? bridge;
        var readCount = 0;
        bool? routeResult;

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  routeResult = await Navigator.of(context).push<bool>(
                    MaterialPageRoute<bool>(
                      builder: (_) => SiteChallengeScreen(
                        operatingSystemOverride: 'android',
                        hostOverride: _originA,
                        readOriginCookiesForTest: (origin) async {
                          readCount++;
                          expect(origin.toString(), _originA);
                          return 'cf_clearance=verified_42';
                        },
                        webViewBuilderForTest: (_, b) {
                          bridge = b;
                          return const ColoredBox(color: Colors.white);
                        },
                      ),
                    ),
                  );
                },
                child: const Text('打开验证'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开验证'));
        await tester.pumpAndSettle();

        bridge!.markWebViewReady();
        await tester.pump();

        // Allowlists Cloudflare challenge subframe/subresource.
        expect(
          await bridge!.handleNavigationAction(
            Uri.parse('https://challenges.cloudflare.com/cdn-cgi/challenge'),
            isForMainFrame: false,
          ),
          NavigationActionPolicy.ALLOW,
        );
        expect(
          await bridge!.handleInterceptRequest(
            Uri.parse('https://challenges.cloudflare.com/turnstile/v0/api.js'),
            isForMainFrame: false,
          ),
          isNull,
        );

        // Blocks cross-origin top-level navigation and popups.
        expect(
          await bridge!.handleNavigationAction(
            Uri.parse('https://evil.example/phish'),
            isForMainFrame: true,
          ),
          NavigationActionPolicy.CANCEL,
        );
        expect(
          bridge!.handleCreateWindow(Uri.parse('https://ads.example/pop')),
          isFalse,
        );

        // Load start/stop must NEVER auto-read or auto-save cookies.
        await bridge!.handleLoadStart(Uri.parse('$_originA/'));
        await bridge!.handleLoadStop(Uri.parse('$_originA/'));
        await tester.pump();
        expect(readCount, 0);
        expect(site.getSiteClearanceCookies(_originA), isNull);

        // Explicit tap reads and saves clearance cookies for Origin A only.
        await tester.tap(find.byKey(siteChallengeCompleteButtonKey));
        await tester.pumpAndSettle();

        expect(readCount, 1);
        expect(routeResult, isTrue);
        expect(
          site.getSiteClearanceCookies(_originA),
          'cf_clearance=verified_42',
        );
        expect(
          site.getSiteClearanceUserAgent(_originA),
          account.accountDefaultUserAgent,
        );
        expect(site.getSiteClearanceCookies(_originB), isNull);
      },
    );

    testWidgets(
      'SiteChallengeScreen handles main-frame load errors with in-place recovery panel, keeps interactive HTTP 503 challenge visible, and supports toolbar reload',
      (WidgetTester tester) async {
        SiteChallengeWebViewTestBridge? bridge;
        var reloadCount = 0;
        var mirrorSwitchCount = 0;
        bool? routeResult;

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  routeResult = await Navigator.of(context).push<bool>(
                    MaterialPageRoute<bool>(
                      builder: (_) => SiteChallengeScreen(
                        operatingSystemOverride: 'android',
                        hostOverride: _originA,
                        readOriginCookiesForTest: (_) async =>
                            'cf_clearance=ok',
                        chooseMirrorForTest: (_) async {
                          mirrorSwitchCount++;
                          return true;
                        },
                        webViewBuilderForTest: (_, b) {
                          bridge = b;
                          b.registerReloadHandler(() => reloadCount++);
                          return const ColoredBox(
                            key: ValueKey('site_challenge_fake_webview'),
                            color: Colors.white,
                          );
                        },
                      ),
                    ),
                  );
                },
                child: const Text('打开安全验证'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开安全验证'));
        await tester.pumpAndSettle();

        expect(find.byKey(siteChallengeReloadButtonKey), findsOneWidget);

        // Subframe and cancelled errors are ignored.
        expect(
          bridge!.handleReceivedError(
            isForMainFrame: false,
            errorType: WebResourceErrorType.TIMEOUT,
            description: 'net::ERR_TIMED_OUT',
          ),
          isFalse,
        );
        expect(
          bridge!.handleReceivedError(
            isForMainFrame: true,
            errorType: WebResourceErrorType.CANCELLED,
            description: 'net::ERR_ABORTED',
          ),
          isFalse,
        );
        await tester.pump();
        expect(find.byKey(siteChallengeErrorPanelKey), findsNothing);

        // HTTP 503 shows dismissible inline banner while keeping WebView visible.
        expect(
          bridge!.handleReceivedHttpError(
            isForMainFrame: true,
            statusCode: 503,
            reasonPhrase: 'Service Unavailable',
          ),
          isTrue,
        );
        await tester.pump();
        expect(find.byKey(siteChallengeHttpErrorBannerKey), findsOneWidget);
        expect(find.byKey(siteChallengeErrorPanelKey), findsNothing);
        expect(
          find.byKey(const ValueKey('site_challenge_fake_webview')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(siteChallengeHttpErrorDismissButtonKey));
        await tester.pump();
        expect(find.byKey(siteChallengeHttpErrorBannerKey), findsNothing);

        // Main-frame SSL error shows centered recovery panel.
        expect(
          bridge!.handleReceivedError(
            isForMainFrame: true,
            errorType: WebResourceErrorType.FAILED_SSL_HANDSHAKE,
            description: 'SSL handshake failed',
          ),
          isTrue,
        );
        await tester.pump();
        expect(find.byKey(siteChallengeErrorPanelKey), findsOneWidget);
        expect(find.text('页面加载失败'), findsOneWidget);
        expect(find.text('安全连接或证书校验失败'), findsOneWidget);

        // Toolbar reload clears recovery panel and invokes reload.
        await tester.tap(find.byKey(siteChallengeReloadButtonKey));
        await tester.pump();
        expect(reloadCount, 1);
        expect(find.byKey(siteChallengeErrorPanelKey), findsNothing);

        // Load error -> 切换分流 invokes mirror chooser and pops true.
        bridge!.handleReceivedError(
          isForMainFrame: true,
          errorType: WebResourceErrorType.HOST_LOOKUP,
          description: 'net::ERR_NAME_NOT_RESOLVED',
        );
        await tester.pump();
        await tester.tap(find.byKey(siteChallengeErrorSwitchMirrorButtonKey));
        await tester.pumpAndSettle();
        expect(mirrorSwitchCount, 1);
        expect(routeResult, isTrue);
      },
    );

    testWidgets(
      'ContentError shows inline verify/relogin buttons per error kind & OS and refreshes after recovery',
      (WidgetTester tester) async {
        var refreshes = 0;
        var verifyCalls = 0;
        var reloginCalls = 0;

        Future<void> pumpError(Object error, {String os = 'android'}) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ContentError(
                  error: error,
                  stackTrace: null,
                  operatingSystemOverride: os,
                  onRefresh: () async => refreshes++,
                  onVerifyChallenge: (_) async {
                    verifyCalls++;
                    return true;
                  },
                  onRelogin: (_) async {
                    reloginCalls++;
                    return true;
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        // 1. SiteChallengeException on Android -> shows verify + switch mirror, never generic copy.
        await pumpError(const site.SiteChallengeException('Just a moment'));
        expect(find.text('啊哦, 被玩坏了'), findsNothing);
        expect(find.byKey(contentErrorVerifyWebViewButtonKey), findsOneWidget);
        expect(find.byKey(contentErrorSwitchMirrorButtonKey), findsOneWidget);
        expect(find.byKey(contentErrorReloginButtonKey), findsNothing);

        await tester.tap(find.byKey(contentErrorVerifyWebViewButtonKey));
        await tester.pumpAndSettle();
        expect(verifyCalls, 1);
        expect(refreshes, 1);

        // 2. HTTP 403 on Linux -> hides WebView verify button, keeps switch mirror.
        await pumpError(
          const site.SiteHttpException('Forbidden', statusCode: 403),
          os: 'linux',
        );
        expect(find.text('啊哦, 被玩坏了'), findsNothing);
        expect(find.byKey(contentErrorVerifyWebViewButtonKey), findsNothing);
        expect(find.byKey(contentErrorSwitchMirrorButtonKey), findsOneWidget);

        // 3. AccountErrorKind.noLogin -> shows inline relogin button and refreshes on confirm.
        await pumpError(
          const account.AccountException(
            account.AccountErrorKind.noLogin,
            'NO_LOGIN',
          ),
        );
        expect(find.byKey(contentErrorReloginButtonKey), findsOneWidget);
        expect(find.byKey(contentErrorVerifyWebViewButtonKey), findsNothing);
        await tester.tap(find.byKey(contentErrorReloginButtonKey));
        await tester.pumpAndSettle();
        expect(reloginCalls, 1);
        expect(refreshes, 2);
      },
    );

    testWidgets(
      'HomeScreen classifies SiteChallengeException, hides WebView CTA on Linux, and reloads after verification',
      (WidgetTester tester) async {
        final dir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('wnacg_home_challenge_test_'),
        );
        addTearDown(() async {
          await closeStorage();
          if (dir != null && await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });
        await tester.runAsync(() async {
          await initStorage(root: dir!.path);
          await host_config.initHost();
          await initTheme();
          await initContentConvert();
        });
        cache.resetImageCacheForTest();

        var requestCount = 0;
        var verified = false;
        site.setSiteHttpClient(
          MockClient((request) async {
            requestCount++;
            if (!verified) {
              return http.Response.bytes(
                utf8.encode(
                  '<html><head><title>Just a moment...</title></head>'
                  '<body>cf-browser-verification</body></html>',
                ),
                403,
              );
            }
            return http.Response.bytes(
              utf8.encode('''
                <html><body>
                  <div class="title_sort">
                    <div class="title_h2">最新更新</div>
                    <div class="r"><a href="/albums.html">更多&gt;&gt;</a></div>
                  </div>
                  <div class="bodywrap"><div class="grid"><div class="gallary_wrap"><ul class="cc">
                    <li class="li gallary_item">
                      <div class="pic_box"><a href="/photos-index-aid-1.html" title="漫画A">
                        <img alt="漫画A" src="//t4.wnimg2.cfd/data/t/1.webp" />
                      </a></div>
                      <div class="info">
                        <div class="title"><a href="/photos-index-aid-1.html">漫画A</a></div>
                        <div class="info_col">2026-12-23, 10張圖片</div>
                      </div>
                    </li>
                  </ul></div></div></div>
                </body></html>
              '''),
              200,
              headers: const <String, String>{
                'content-type': 'text/html; charset=utf-8',
              },
            );
          }),
        );

        // 1. Linux hides WebView verify CTA while keeping 切换分流 and challenge copy.
        await tester.pumpWidget(
          const MaterialApp(home: HomeScreen(operatingSystemOverride: 'linux')),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();

        expect(find.text('首页加载失败'), findsNothing);
        expect(find.byKey(homeVerifyWebViewButtonKey), findsNothing);
        expect(find.byKey(homeSwitchMirrorButtonKey), findsOneWidget);

        // 2. Android shows WebView verify CTA and reloads home automatically on confirm.
        await tester.pumpWidget(
          MaterialApp(
            home: HomeScreen(
              key: const ValueKey('home_android_challenge'),
              operatingSystemOverride: 'android',
              onVerifyChallengeForTest: (_) async {
                verified = true;
                return true;
              },
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();

        expect(find.text('首页加载失败'), findsNothing);
        expect(find.byKey(homeVerifyWebViewButtonKey), findsOneWidget);
        expect(find.byKey(homeSwitchMirrorButtonKey), findsOneWidget);

        final countBefore = requestCount;
        await tester.tap(find.byKey(homeVerifyWebViewButtonKey));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pumpAndSettle();

        expect(requestCount, greaterThan(countBefore));
        expect(find.byKey(homeRetryAreaKey), findsNothing);
        expect(find.text('漫画A'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
      },
    );
  });
}

class _MemorySessionStore implements account.AccountScopeSessionStore {
  final Map<String, String> _cookies = <String, String>{};
  String? _scope;

  @override
  Future<void> deleteAccountScope() async {
    _scope = null;
  }

  @override
  Future<void> deleteCookie(String origin) async {
    _cookies.remove(origin);
  }

  @override
  Future<String?> readAccountScope() async => _scope;

  @override
  Future<String?> readCookie(String origin) async => _cookies[origin];

  @override
  Future<void> writeAccountScope(String scopeHash) async {
    _scope = scopeHash;
  }

  @override
  Future<void> writeCookie(String origin, String cookieHeader) async {
    _cookies[origin] = cookieHeader;
  }
}
