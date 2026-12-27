import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/favorite_import/credential_store.dart';
import 'package:wnacg/screens/eh_cookie_login_screen.dart';
import 'package:wnacg/screens/site_login_screen.dart' show LoginWebViewPolicy;

class _FakeWebViewWidget extends PlatformInAppWebViewWidget {
  _FakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) {
    return const SizedBox.expand(key: ValueKey('fake_eh_inapp_webview'));
  }

  @override
  void dispose() {}

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) {
    throw UnimplementedError();
  }
}

class _FakeWebViewController extends PlatformInAppWebViewController {
  _FakeWebViewController(super.params) : super.implementation();
}

class _FakeInAppWebViewPlatform extends InAppWebViewPlatform {
  final List<PlatformInAppWebViewWidgetCreationParams> createdWidgets =
      <PlatformInAppWebViewWidgetCreationParams>[];

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) {
    createdWidgets.add(params);
    return _FakeWebViewWidget(params);
  }
}

class _ThrowingWebUri extends WebUri {
  _ThrowingWebUri() : super('https://forums.e-hentai.org/index.php');

  @override
  String get scheme => throw StateError('simulated malformed URI error');

  @override
  String toString() => throw StateError('simulated malformed URI error');
}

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

        // Unapproved external, cleartext, and local-scheme subframes are cancelled
        // without triggering the main-frame blocked-navigation banner.
        for (final blockedSubframe in const <String>[
          'https://third-party.example/widget',
          'https://example.invalid/inert',
          'file:///inert-probe.txt',
          'content://com.android.contacts/data/1',
          'http://forums.e-hentai.org/index.php',
          'intent://scan/#Intent;scheme=zxing;package=com.example;end',
        ]) {
          expect(
            await bridge!.handleNavigationAction(
              Uri.parse(blockedSubframe),
              isForMainFrame: false,
            ),
            NavigationActionPolicy.CANCEL,
            reason: 'Expected CANCEL for subframe $blockedSubframe',
          );
        }
        await tester.pump();
        expect(find.byKey(ehCookieLoginBlockedBannerKey), findsNothing);

        // about:blank and allowlisted E-Hentai / Cloudflare subframes remain allowed.
        for (final allowedSubframe in const <String>[
          'about:blank',
          'ABOUT:BLANK',
          'https://challenges.cloudflare.com/cdn-cgi/challenge',
          'https://forums.e-hentai.org/index.php?act=Login&CODE=00',
        ]) {
          expect(
            await bridge!.handleNavigationAction(
              Uri.parse(allowedSubframe),
              isForMainFrame: false,
            ),
            NavigationActionPolicy.ALLOW,
            reason: 'Expected ALLOW for subframe $allowedSubframe',
          );
        }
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

        // Header card manual cookie button is visible before HTTP error.
        expect(find.byKey(ehCookieLoginSwitchManualKey), findsOneWidget);
        expect(find.text('改用手动导入 Cookie'), findsOneWidget);

        // Main-frame HTTP 403 shows dismissible inline banner while keeping WebView visible
        // and hiding the duplicate header card manual cookie button.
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
        expect(
          find.byKey(ehCookieLoginHttpErrorManualButtonKey),
          findsOneWidget,
        );
        expect(find.byKey(ehCookieLoginSwitchManualKey), findsNothing);
        expect(find.text('改用手动导入 Cookie'), findsOneWidget);
        expect(find.byKey(ehCookieLoginErrorPanelKey), findsNothing);
        expect(find.byKey(const ValueKey('eh_fake_webview')), findsOneWidget);

        await tester.tap(find.byKey(ehCookieLoginHttpErrorDismissButtonKey));
        await tester.pump();
        expect(find.byKey(ehCookieLoginHttpErrorBannerKey), findsNothing);
        expect(find.byKey(ehCookieLoginSwitchManualKey), findsOneWidget);
        expect(find.text('改用手动导入 Cookie'), findsOneWidget);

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

  group('isAllowedEhLoginUrl and isAllowedEhSubresourceUrl', () {
    test(
      'rejects userInfo, non-443 ports, and non-challenge cloudflare subdomains',
      () {
        for (final allowed in const <String>[
          'https://e-hentai.org/',
          'https://e-hentai.org:443/favorites.php',
          'https://e-hentai.org?ref=a@b.com',
          'https://forums.e-hentai.org/index.php?act=Login&CODE=00',
          'https://forums.e-hentai.org./index.php',
          'https://challenges.cloudflare.com/cdn-cgi/challenge',
          'https://challenges.cloudflare.com/turnstile/v0/api.js',
        ]) {
          expect(
            isAllowedEhLoginUrl(Uri.parse(allowed)),
            isTrue,
            reason: 'Expected allow for $allowed',
          );
        }

        for (final rejected in const <String>[
          'https://user:pass@e-hentai.org:8443/',
          'https://user:pass@e-hentai.org/',
          'https://user@e-hentai.org/',
          'https://e-hentai.org:8443/',
          'https://forums.e-hentai.org:8080/index.php',
          'https://challenges.cloudflare.com:8443/turnstile',
          'https://dash.cloudflare.com/',
          'https://evil.cloudflare.com/',
          'https://sub.challenges.cloudflare.com/',
          'http://e-hentai.org/',
          'file:///etc/hosts',
          'content://com.android.contacts/data/1',
          'about:blank',
        ]) {
          expect(
            isAllowedEhLoginUrl(Uri.parse(rejected)),
            isFalse,
            reason: 'Expected reject for $rejected',
          );
        }
        expect(isAllowedEhLoginUrl(null), isFalse);
      },
    );

    test(
      'scopes subresource allowlist to login hosts, exact static asset hosts, about:blank, and data:image',
      () {
        for (final allowed in const <String>[
          'about:blank',
          'data:image/png;base64,iVBORw0KGgo=',
          'https://forums.e-hentai.org/style_images/1/logo.png',
          'https://e-hentai.org/favicon.ico',
          'https://challenges.cloudflare.com/turnstile/v0/api.js',
          'https://ehgt.org/g/mr.gif',
          'https://ehgt.org:443/c/favicon.ico',
          'https://s.exhentai.org/t/1234.jpg',
        ]) {
          expect(
            isAllowedEhSubresourceUrl(Uri.parse(allowed)),
            isTrue,
            reason: 'Expected subresource allow for $allowed',
          );
        }

        for (final rejected in const <String>[
          'http://ehgt.org/g/mr.gif',
          'https://ehgt.org:8443/g/mr.gif',
          'https://user:pass@ehgt.org/g/mr.gif',
          'https://evil.ehgt.org/tracker.js',
          'https://evil.s.exhentai.org/tracker.js',
          'https://dash.cloudflare.com/script.js',
          'https://example.invalid/inert.js',
          'file:///inert-probe.txt',
          'content://com.android.contacts/data/1',
          'data:text/html,<script>alert(1)</script>',
          'javascript:alert(1)',
        ]) {
          expect(
            isAllowedEhSubresourceUrl(Uri.parse(rejected)),
            isFalse,
            reason: 'Expected subresource reject for $rejected',
          );
        }
        expect(isAllowedEhSubresourceUrl(null), isFalse);
      },
    );
  });

  group('EhCookieLoginScreen hardened WebView wiring', () {
    late _FakeInAppWebViewPlatform fakePlatform;
    late InAppWebViewController fakeController;
    InAppWebViewPlatform? previousPlatform;

    setUp(() {
      previousPlatform = InAppWebViewPlatform.instance;
      fakePlatform = _FakeInAppWebViewPlatform();
      InAppWebViewPlatform.instance = fakePlatform;
      fakeController = InAppWebViewController.fromPlatform(
        platform: _FakeWebViewController(
          const PlatformInAppWebViewControllerCreationParams(id: 1),
        ),
      );
    });

    tearDown(() {
      if (previousPlatform != null) {
        InAppWebViewPlatform.instance = previousPlatform;
      }
    });

    testWidgets(
      'configures hardened InAppWebViewSettings, fail-closed onCreateWindow, and shouldInterceptRequest on Android',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: EhCookieLoginScreen(operatingSystemOverride: 'android'),
          ),
        );
        await tester.pumpAndSettle();

        expect(fakePlatform.createdWidgets, hasLength(1));
        final params = fakePlatform.createdWidgets.single;
        final settings = params.initialSettings!;

        expect(settings.userAgent, buildEhWebViewUserAgent());
        expect(settings.preferredContentMode, UserPreferredContentMode.MOBILE);
        expect(settings.javaScriptEnabled, isTrue);
        expect(settings.domStorageEnabled, isTrue);
        expect(settings.allowFileAccess, isFalse);
        expect(settings.allowContentAccess, isFalse);
        expect(settings.allowFileAccessFromFileURLs, isFalse);
        expect(settings.allowUniversalAccessFromFileURLs, isFalse);
        expect(settings.geolocationEnabled, isFalse);
        expect(settings.thirdPartyCookiesEnabled, isFalse);
        expect(settings.javaScriptCanOpenWindowsAutomatically, isFalse);
        expect(settings.supportMultipleWindows, isTrue);
        expect(
          settings.mixedContentMode,
          MixedContentMode.MIXED_CONTENT_NEVER_ALLOW,
        );
        expect(
          settings.regexToCancelSubFramesLoading,
          LoginWebViewPolicy.androidSubframeCancelUrlRegex,
        );
        expect(settings.useShouldOverrideUrlLoading, isTrue);
        expect(settings.useShouldInterceptRequest, isTrue);

        // Fail-closed onCreateWindow handler.
        expect(params.onCreateWindow, isNotNull);
        expect(
          await params.onCreateWindow!(
            fakeController,
            CreateWindowAction(
              request: URLRequest(url: WebUri('https://example.invalid/popup')),
              windowId: 1,
              isForMainFrame: true,
            ),
          ),
          isFalse,
        );
        await tester.pump();
        expect(find.byKey(ehCookieLoginBlockedBannerKey), findsOneWidget);

        // shouldOverrideUrlLoading blocks local/cleartext/external subframes
        // and fails closed on throwing URIs.
        final override = params.shouldOverrideUrlLoading!;
        expect(
          await override(
            fakeController,
            NavigationAction(
              request: URLRequest(url: WebUri('file:///inert-probe.txt')),
              isForMainFrame: false,
            ),
          ),
          NavigationActionPolicy.CANCEL,
        );
        expect(
          await override(
            fakeController,
            NavigationAction(
              request: URLRequest(url: WebUri('https://example.invalid/inert')),
              isForMainFrame: false,
            ),
          ),
          NavigationActionPolicy.CANCEL,
        );
        expect(
          await override(
            fakeController,
            NavigationAction(
              request: URLRequest(url: _ThrowingWebUri()),
              isForMainFrame: false,
            ),
          ),
          NavigationActionPolicy.CANCEL,
        );

        // shouldInterceptRequest allows E-Hentai login/static asset/Turnstile hosts
        // and blocks non-HTTPS and unapproved third-party subresources with 403.
        final intercept = params.shouldInterceptRequest;
        expect(intercept, isNotNull);

        for (final allowedSub in const <String>[
          'https://forums.e-hentai.org/style_images/1/logo.png',
          'https://ehgt.org/g/mr.gif',
          'https://s.exhentai.org/t/1234.jpg',
          'https://challenges.cloudflare.com/turnstile/v0/api.js',
          'data:image/png;base64,iVBORw0KGgo=',
          'about:blank',
        ]) {
          expect(
            await intercept!(
              fakeController,
              WebResourceRequest(
                url: WebUri(allowedSub),
                method: 'GET',
                isForMainFrame: false,
              ),
            ),
            isNull,
            reason: 'Expected subresource $allowedSub to be allowed',
          );
        }

        for (final blockedSub in const <String>[
          'http://forums.e-hentai.org/style.css',
          'http://ehgt.org/g/mr.gif',
          'file:///inert-probe.txt',
          'content://com.android.contacts/data/1',
          'https://example.invalid/tracker.js',
          'https://dash.cloudflare.com/script.js',
          'data:text/html,<script>alert(1)</script>',
        ]) {
          final response = await intercept!(
            fakeController,
            WebResourceRequest(
              url: WebUri(blockedSub),
              method: 'GET',
              isForMainFrame: false,
            ),
          );
          expect(
            response?.statusCode,
            403,
            reason: 'Expected 403 for subresource $blockedSub',
          );
        }

        // Main-frame interception blocks unapproved external hosts and throwing URIs.
        expect(
          (await intercept!(
            fakeController,
            WebResourceRequest(
              url: WebUri('https://example.invalid/phish'),
              method: 'GET',
              isForMainFrame: true,
            ),
          ))?.statusCode,
          403,
        );
        expect(
          (await intercept(
            fakeController,
            WebResourceRequest(
              url: _ThrowingWebUri(),
              method: 'GET',
              isForMainFrame: false,
            ),
          ))?.statusCode,
          403,
        );
      },
    );

    testWidgets(
      'configures iOS content blockers and omits Dart shouldInterceptRequest',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: EhCookieLoginScreen(operatingSystemOverride: 'ios'),
          ),
        );
        await tester.pumpAndSettle();

        final params = fakePlatform.createdWidgets.single;
        final settings = params.initialSettings!;
        expect(settings.supportMultipleWindows, isFalse);
        expect(settings.regexToCancelSubFramesLoading, isNull);
        expect(settings.mixedContentMode, isNull);
        expect(settings.useShouldInterceptRequest, isFalse);
        expect(settings.contentBlockers, isNotEmpty);
        expect(params.shouldInterceptRequest, isNull);
        expect(params.onCreateWindow, isNotNull);
      },
    );
  });
}
