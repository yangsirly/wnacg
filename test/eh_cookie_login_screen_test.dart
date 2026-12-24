import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show NavigationActionPolicy, WebResourceErrorType;
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/favorite_import/credential_store.dart';
import 'package:wnacg/screens/eh_cookie_login_screen.dart';

void main() {
  group('EhCookieLoginScreen recovery, progress, and blocked-navigation UX', () {
    testWidgets(
      'renders AppBar progress bar (honoring reduced motion), reload button, and blocked-navigation banner on non-allowlisted URLs',
      (WidgetTester tester) async {
        EhCookieLoginWebViewTestBridge? bridge;
        var reloadCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: EhCookieLoginScreen(
              webViewBuilderForTest: (_, b) {
                bridge = b;
                b.registerReloadHandler(() => reloadCount++);
                return const ColoredBox(
                  key: ValueKey('eh_fake_webview'),
                  color: Colors.white,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(ehCookieLoginReloadButtonKey), findsOneWidget);

        // Progress bar updates via bridge and onLoadStart/onLoadStop.
        bridge!.handleLoadStart(
          Uri.parse('https://forums.e-hentai.org/index.php?act=Login&CODE=00'),
        );
        await tester.pump();
        expect(find.byKey(ehCookieLoginProgressBarKey), findsOneWidget);

        bridge!.handleLoadStop(
          Uri.parse('https://forums.e-hentai.org/index.php?act=Login&CODE=00'),
        );
        await tester.pump();
        expect(find.byKey(ehCookieLoginProgressBarKey), findsNothing);

        // Non-allowlisted main-frame navigation is cancelled with inline banner.
        expect(
          await bridge!.handleNavigationAction(
            Uri.parse('https://evil.example/phish'),
            isForMainFrame: true,
          ),
          NavigationActionPolicy.CANCEL,
        );
        await tester.pump();
        expect(find.byKey(ehCookieLoginBlockedBannerKey), findsOneWidget);
        expect(find.textContaining('已拦截非 E-Hentai 登录域名的跳转'), findsOneWidget);

        // Dismiss button clears blocked-navigation banner.
        await tester.tap(find.byKey(ehCookieLoginBlockedDismissKey));
        await tester.pump();
        expect(find.byKey(ehCookieLoginBlockedBannerKey), findsNothing);

        // Subframe and allowlisted URLs remain allowed.
        expect(
          await bridge!.handleNavigationAction(
            Uri.parse('https://third-party.example/widget'),
            isForMainFrame: false,
          ),
          NavigationActionPolicy.ALLOW,
        );
        expect(
          await bridge!.handleNavigationAction(
            Uri.parse('https://challenges.cloudflare.com/cdn-cgi/challenge'),
            isForMainFrame: true,
          ),
          NavigationActionPolicy.ALLOW,
        );

        // AppBar reload button triggers reload.
        await tester.tap(find.byKey(ehCookieLoginReloadButtonKey));
        await tester.pump();
        expect(reloadCount, 1);
      },
    );

    testWidgets(
      'honors reduced-motion preference on OfficialWebViewProgressBar',
      (WidgetTester tester) async {
        EhCookieLoginWebViewTestBridge? bridge;

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: MaterialApp(
              home: EhCookieLoginScreen(
                webViewBuilderForTest: (_, b) {
                  bridge = b;
                  return const ColoredBox(color: Colors.white);
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        bridge!.setProgress(0.5);
        await tester.pump();
        expect(find.byKey(ehCookieLoginProgressBarKey), findsNothing);
        expect(find.byKey(ehCookieLoginStaticProgressKey), findsOneWidget);
      },
    );

    testWidgets(
      'shows in-place recovery panel on main-frame load error with manual cookie import fallback, ignores subframe/cancelled errors, and keeps WebView visible on HTTP 403',
      (WidgetTester tester) async {
        EhCookieLoginWebViewTestBridge? bridge;
        var reloadCount = 0;
        var manualDialogCalls = 0;
        String? routeResult;

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  routeResult = await Navigator.of(context).push<String>(
                    MaterialPageRoute<String>(
                      builder: (_) => EhCookieLoginScreen(
                        openManualCookieDialogForTest: (_) async {
                          manualDialogCalls++;
                          return const EhCredentials(
                            ipbMemberId: '12345',
                            ipbPassHash: 'abcdef0123456789',
                          );
                        },
                        webViewBuilderForTest: (_, b) {
                          bridge = b;
                          b.registerReloadHandler(() => reloadCount++);
                          return const ColoredBox(
                            key: ValueKey('eh_fake_webview'),
                            color: Colors.white,
                          );
                        },
                      ),
                    ),
                  );
                },
                child: const Text('打开 EH 登录'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开 EH 登录'));
        await tester.pumpAndSettle();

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
        expect(find.byKey(ehCookieLoginErrorPanelKey), findsNothing);

        // Main-frame HTTP 403 shows dismissible inline banner while keeping WebView visible.
        expect(
          bridge!.handleReceivedHttpError(
            isForMainFrame: true,
            statusCode: 403,
            reasonPhrase: 'Forbidden',
          ),
          isTrue,
        );
        await tester.pump();
        expect(find.byKey(ehCookieLoginHttpErrorBannerKey), findsOneWidget);
        expect(find.byKey(ehCookieLoginErrorPanelKey), findsNothing);
        expect(find.byKey(const ValueKey('eh_fake_webview')), findsOneWidget);

        await tester.tap(find.byKey(ehCookieLoginHttpErrorDismissButtonKey));
        await tester.pump();
        expect(find.byKey(ehCookieLoginHttpErrorBannerKey), findsNothing);

        // Main-frame timeout shows centered recovery panel.
        expect(
          bridge!.handleReceivedError(
            isForMainFrame: true,
            errorType: WebResourceErrorType.TIMEOUT,
            description: 'net::ERR_TIMED_OUT',
          ),
          isTrue,
        );
        await tester.pump();
        expect(find.byKey(ehCookieLoginErrorPanelKey), findsOneWidget);
        expect(find.text('页面加载失败'), findsOneWidget);
        expect(find.text('连接超时'), findsOneWidget);

        // Primary 重新加载 clears recovery panel and reloads.
        await tester.tap(find.byKey(ehCookieLoginErrorReloadButtonKey));
        await tester.pump();
        expect(reloadCount, 1);
        expect(find.byKey(ehCookieLoginErrorPanelKey), findsNothing);

        // Trigger load error again and recover via 改用手动导入 Cookie.
        bridge!.handleReceivedError(
          isForMainFrame: true,
          errorType: WebResourceErrorType.NOT_CONNECTED_TO_INTERNET,
          description: 'net::ERR_INTERNET_DISCONNECTED',
        );
        await tester.pump();
        expect(find.byKey(ehCookieLoginErrorManualButtonKey), findsOneWidget);

        await tester.tap(find.byKey(ehCookieLoginErrorManualButtonKey));
        await tester.pumpAndSettle();
        expect(manualDialogCalls, 1);
        expect(
          routeResult,
          'ipb_member_id=12345; ipb_pass_hash=abcdef0123456789',
        );
      },
    );
  });
}
