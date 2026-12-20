import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/site_login_screen.dart';

const String _originStr = 'https://www.wnacg.buzz';
final Uri _origin = Uri.parse(_originStr);

class _FakeCookieManager extends PlatformCookieManager {
  _FakeCookieManager(super.params) : super.implementation();

  final List<String> deletedUrls = <String>[];
  final List<String> queriedUrls = <String>[];
  final Map<String, List<Cookie>> cookiesByUrl = <String, List<Cookie>>{};
  int deleteAllCount = 0;

  void reset() {
    deletedUrls.clear();
    queriedUrls.clear();
    cookiesByUrl.clear();
    deleteAllCount = 0;
  }

  @override
  Future<bool> deleteCookies({
    required WebUri url,
    String path = '/',
    String? domain,
    @Deprecated('Use webViewController instead')
    PlatformInAppWebViewController? iosBelow11WebViewController,
    PlatformInAppWebViewController? webViewController,
  }) async {
    deletedUrls.add(url.toString());
    return true;
  }

  @override
  Future<bool> deleteAllCookies() async {
    deleteAllCount++;
    return true;
  }

  @override
  Future<List<Cookie>> getCookies({
    required WebUri url,
    @Deprecated('Use webViewController instead')
    PlatformInAppWebViewController? iosBelow11WebViewController,
    PlatformInAppWebViewController? webViewController,
  }) async {
    final key = url.toString();
    queriedUrls.add(key);
    return cookiesByUrl[key] ?? const <Cookie>[];
  }
}

class _FakeWebViewWidget extends PlatformInAppWebViewWidget {
  _FakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) {
    return const SizedBox.expand(key: ValueKey('fake_inapp_webview'));
  }

  @override
  void dispose() {}

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) {
    throw UnimplementedError();
  }
}

class _FakeWebViewController extends PlatformInAppWebViewController {
  _FakeWebViewController(super.params, {this.currentUrl})
      : super.implementation();

  WebUri? currentUrl;

  @override
  Future<WebUri?> getUrl() async => currentUrl;
}

class _FakeInAppWebViewPlatform extends InAppWebViewPlatform {
  final List<PlatformInAppWebViewWidgetCreationParams> createdWidgets =
      <PlatformInAppWebViewWidgetCreationParams>[];
  final _FakeCookieManager sharedCookieManager;
  int serviceWorkerControllerCreations = 0;

  _FakeInAppWebViewPlatform(this.sharedCookieManager);

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) {
    createdWidgets.add(params);
    return _FakeWebViewWidget(params);
  }

  @override
  PlatformCookieManager createPlatformCookieManager(
    PlatformCookieManagerCreationParams params,
  ) {
    return sharedCookieManager;
  }

  @override
  PlatformServiceWorkerController createPlatformServiceWorkerController(
    PlatformServiceWorkerControllerCreationParams params,
  ) {
    serviceWorkerControllerCreations++;
    return super.createPlatformServiceWorkerController(params);
  }
}

/// Throwing [WebUri] used to verify fail-closed error handling in WebView callbacks.
class _ThrowingWebUri extends WebUri {
  _ThrowingWebUri() : super('https://www.wnacg.buzz/users-login.html');

  @override
  String get scheme => throw StateError('simulated malformed URI error');

  @override
  String toString() => throw StateError('simulated malformed URI error');
}

/// Models `InAppWebViewClientCompat.shouldOverrideUrlLoading(WebView, WebResourceRequest)`
/// in `flutter_inappwebview_android-1.1.3` lines 74-105 (using full-string matching
/// equivalent to Java `Pattern.compile(regex).matcher(url).matches()`).
bool _simulateAndroidNativeShouldOverrideReturn({
  required InAppWebViewSettings settings,
  required String url,
  required bool isForMainFrame,
}) {
  if (settings.useShouldOverrideUrlLoading != true) {
    return false;
  }
  final regex = settings.regexToCancelSubFramesLoading;
  if (regex != null) {
    if (isForMainFrame) return true;
    final match = RegExp(regex).matchAsPrefix(url);
    return match != null && match.end == url.length;
  }
  return isForMainFrame;
}

void main() {
  // CookieManager.instance() caches its PlatformCookieManager singleton across
  // tests in the same isolate, so reuse and reset one fake instance per test.
  final fakeCookieManager = _FakeCookieManager(
    const PlatformCookieManagerCreationParams(),
  );
  late _FakeInAppWebViewPlatform fakePlatform;
  late _FakeWebViewController fakePlatformController;
  late InAppWebViewController fakeController;
  InAppWebViewPlatform? previousPlatform;

  setUp(() {
    previousPlatform = InAppWebViewPlatform.instance;
    fakeCookieManager.reset();
    fakePlatform = _FakeInAppWebViewPlatform(fakeCookieManager);
    InAppWebViewPlatform.instance = fakePlatform;
    fakePlatformController = _FakeWebViewController(
      const PlatformInAppWebViewControllerCreationParams(id: 1),
      currentUrl: WebUri('$_originStr/users.html'),
    );
    fakeController = InAppWebViewController.fromPlatform(
      platform: fakePlatformController,
    );
  });

  tearDown(() {
    if (previousPlatform != null) {
      InAppWebViewPlatform.instance = previousPlatform;
    }
  });

  group('Android WebView Dart-to-native wiring', () {
    testWidgets(
      'configures Android-only multiple-window, subframe external-scheme regex, mixed-content, and TLS fail-closed defaults without affecting Windows/iOS',
      (WidgetTester tester) async {
        // 1. Android wiring
        await tester.pumpWidget(
          const MaterialApp(
            home: SiteLoginScreen(
              operatingSystemOverride: 'android',
              hostOverride: _originStr,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          fakeCookieManager.deletedUrls,
          equals(<String>['$_originStr/']),
        );
        expect(fakeCookieManager.deleteAllCount, 0);
        expect(fakePlatform.serviceWorkerControllerCreations, 0);
        expect(fakePlatform.createdWidgets.length, 1);

        final androidParams = fakePlatform.createdWidgets.last;
        final androidSettings = androidParams.initialSettings!;
        expect(androidSettings.useShouldOverrideUrlLoading, isTrue);
        expect(androidSettings.useShouldInterceptRequest, isTrue);
        expect(androidSettings.thirdPartyCookiesEnabled, isFalse);
        expect(androidSettings.javaScriptCanOpenWindowsAutomatically, isFalse);
        expect(androidSettings.supportMultipleWindows, isTrue);
        expect(
          androidSettings.regexToCancelSubFramesLoading,
          LoginWebViewPolicy.androidSubframeCancelUrlRegex,
        );
        expect(
          androidSettings.mixedContentMode,
          MixedContentMode.MIXED_CONTENT_NEVER_ALLOW,
        );
        expect(androidSettings.allowFileAccess, isFalse);
        expect(androidSettings.allowContentAccess, isFalse);
        expect(androidSettings.allowFileAccessFromFileURLs, isFalse);
        expect(androidSettings.allowUniversalAccessFromFileURLs, isFalse);
        expect(androidSettings.geolocationEnabled, isFalse);
        expect(androidParams.onReceivedServerTrustAuthRequest, isNull);
        expect(androidParams.onCreateWindow, isNotNull);
        expect(androidParams.initialUserScripts?.length, 1);

        // 2. Windows wiring remains unchanged (including subresource handling
        // when flutter_inappwebview_windows hardcodes isForMainFrame = true).
        await tester.pumpWidget(
          const MaterialApp(
            home: SiteLoginScreen(
              key: ValueKey('win'),
              operatingSystemOverride: 'windows',
              hostOverride: _originStr,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final winParams = fakePlatform.createdWidgets.last;
        final winSettings = winParams.initialSettings!;
        expect(winSettings.supportMultipleWindows, isFalse);
        expect(winSettings.regexToCancelSubFramesLoading, isNull);
        expect(winSettings.mixedContentMode, isNull);
        expect(winSettings.useShouldInterceptRequest, isTrue);
        expect(winParams.initialUserScripts?.length, 2);

        final winIntercept = winParams.shouldInterceptRequest!;
        expect(
          await winIntercept(
            fakeController,
            WebResourceRequest(
              url: WebUri('$_originStr/statics/js/slider-captcha.js'),
              method: 'GET',
              isForMainFrame: true,
            ),
          ),
          isNull,
          reason:
              'Windows plugin hardcodes isForMainFrame=true; subresources must not be over-blocked.',
        );
        expect(
          await winIntercept(
            fakeController,
            WebResourceRequest(
              url: WebUri('https://challenges.cloudflare.com/turnstile/v0/api.js'),
              method: 'GET',
              isForMainFrame: true,
            ),
          ),
          isNull,
        );
        expect(
          (await winIntercept(
            fakeController,
            WebResourceRequest(
              url: WebUri('https://static.adxadserv.com/js/adbld.js'),
              method: 'GET',
              isForMainFrame: true,
            ),
          ))
              ?.statusCode,
          403,
        );

        // 3. iOS wiring remains unchanged (uses contentBlockers, no Dart shouldInterceptRequest).
        await tester.pumpWidget(
          const MaterialApp(
            home: SiteLoginScreen(
              key: ValueKey('ios'),
              operatingSystemOverride: 'ios',
              hostOverride: _originStr,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final iosParams = fakePlatform.createdWidgets.last;
        final iosSettings = iosParams.initialSettings!;
        expect(iosSettings.supportMultipleWindows, isFalse);
        expect(iosSettings.regexToCancelSubFramesLoading, isNull);
        expect(iosSettings.mixedContentMode, isNull);
        expect(iosSettings.useShouldInterceptRequest, isFalse);
        expect(iosParams.shouldInterceptRequest, isNull);
        expect(iosSettings.contentBlockers, isNotEmpty);
      },
    );

    testWidgets(
      'enforces main-frame navigation policy in Android shouldInterceptRequest while allowing login/landing and verification subresources',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: SiteLoginScreen(
              path: '/users-login.html',
              operatingSystemOverride: 'android',
              hostOverride: _originStr,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final params = fakePlatform.createdWidgets.single;
        final intercept = params.shouldInterceptRequest!;

        // Main-frame ALLOWED: login, slider, register, post-login landing, about:blank.
        for (final allowedMain in const <({String url, String method})>[
          (url: '$_originStr/users-login.html', method: 'GET'),
          (url: '$_originStr/users-check_login.html', method: 'POST'),
          (url: '$_originStr/users-reg.html', method: 'POST'),
          (url: '$_originStr/index.php?ctl=slider&act=get', method: 'GET'),
          (url: '$_originStr/', method: 'GET'),
          (url: '$_originStr/users.html', method: 'GET'),
          (url: '$_originStr/users-users_fav.html', method: 'GET'),
          (url: 'about:blank', method: 'GET'),
        ]) {
          expect(
            await intercept(
              fakeController,
              WebResourceRequest(
                url: WebUri(allowedMain.url),
                method: allowedMain.method,
                isForMainFrame: true,
              ),
            ),
            isNull,
            reason:
                'Allowed main-frame ${allowedMain.method} ${allowedMain.url} must pass through',
          );
        }

        // Main-frame BLOCKED (403): cross-origin verification host, disallowed browsing POST,
        // data:image, non-HTTPS, external promo, and trailing-path bypass attempts.
        final blockedMainPostToVerification = await intercept(
          fakeController,
          WebResourceRequest(
            url: WebUri('https://challenges.cloudflare.com/cdn-cgi/challenge'),
            method: 'POST',
            isForMainFrame: true,
          ),
        );
        expect(blockedMainPostToVerification?.statusCode, 403);
        await tester.pump();
        expect(find.textContaining('已拦截跨站、弹窗或非 HTTPS 跳转'), findsOneWidget);

        final blockedMainBrowsingPost = await intercept(
          fakeController,
          WebResourceRequest(
            url: WebUri('$_originStr/photos-index-aid-1001.html'),
            method: 'POST',
            isForMainFrame: true,
          ),
        );
        expect(blockedMainBrowsingPost?.statusCode, 403);
        await tester.pump();
        expect(find.textContaining('已拦截网页浏览'), findsOneWidget);

        for (final blockedMainUrl in const <String>[
          '$_originStr/albums.html',
          'data:image/gif;base64,R0lGODlhAQABAAAAACw=',
          'http://www.wnacg.buzz/users-login.html',
          'https://www.yeyuai.me/',
          '$_originStr/users-login.html/photos-index-aid-1001.html',
          '$_originStr/users-users_fav.html/photos-index-aid-1001.html',
        ]) {
          final resp = await intercept(
            fakeController,
            WebResourceRequest(
              url: WebUri(blockedMainUrl),
              method: 'GET',
              isForMainFrame: true,
            ),
          );
          expect(
            resp?.statusCode,
            403,
            reason: 'Expected 403 for main-frame $blockedMainUrl',
          );
        }

        // Subresources & verification subframes (isForMainFrame: false) ALLOWED.
        for (final allowedSub in const <String>[
          '$_originStr/statics/js/slider-captcha.js',
          '$_originStr/index.php?ctl=slider&act=check',
          '$_originStr/users-check_login.html',
          'https://challenges.cloudflare.com/turnstile/v0/api.js',
          'https://challenges.cloudflare.com/cdn-cgi/challenge',
          'https://static.geetest.com/v4/gt4.js',
          'https://www.google.com/recaptcha/api.js',
          'data:image/png;base64,iVBORw0KGgo=',
        ]) {
          expect(
            await intercept(
              fakeController,
              WebResourceRequest(
                url: WebUri(allowedSub),
                method: 'GET',
                isForMainFrame: false,
              ),
            ),
            isNull,
            reason: 'Expected subresource $allowedSub to pass through',
          );
        }

        // Ad/tracker/unapproved third-party/non-HTTPS subresources BLOCKED (403).
        for (final blockedSub in const <String>[
          'https://static.adxadserv.com/js/adbld.js',
          'https://mc.yandex.ru/watch/123456',
          'https://www.yeyuai.me/promo.html',
          'https://l.erodatalabs.com/click',
          'https://a.tp-lp5.org/banner.js',
          'https://www.google.com/search?q=test',
          'https://unknown-thirdparty.example/widget.js',
          'http://www.wnacg.buzz/statics/js/slider-captcha.js',
        ]) {
          final resp = await intercept(
            fakeController,
            WebResourceRequest(
              url: WebUri(blockedSub),
              method: 'GET',
              isForMainFrame: false,
            ),
          );
          expect(
            resp?.statusCode,
            403,
            reason: 'Expected 403 for subresource $blockedSub',
          );
        }
      },
    );

    testWidgets(
      'synchronously cancels subframe external protocols via regexToCancelSubFramesLoading while preserving HTTPS verification subframes',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: SiteLoginScreen(
              operatingSystemOverride: 'android',
              hostOverride: _originStr,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final params = fakePlatform.createdWidgets.single;
        final settings = params.initialSettings!;
        final override = params.shouldOverrideUrlLoading!;
        final intercept = params.shouldInterceptRequest!;

        // Non-HTTPS / external protocols in subframes are synchronously cancelled
        // by Android native shouldOverrideUrlLoading.
        for (final rawUrl in const <String>[
          'intent://scan/#Intent;scheme=zxing;package=com.example;end',
          'tel:10086',
          'mailto:test@example.com',
          'weixin://dl/business/?t=abc',
          'market://details?id=com.example',
          'http://www.wnacg.buzz/ad.html',
          'file:///etc/hosts',
          'content://com.android.contacts/data/1',
          'data:text/html,<script>\nalert(1)</script>',
          'javascript:alert(1)',
          'about:blank\n',
          'about:blank?x=1',
          'about:blankfoo',
        ]) {
          expect(
            _simulateAndroidNativeShouldOverrideReturn(
              settings: settings,
              url: rawUrl,
              isForMainFrame: false,
            ),
            isTrue,
            reason:
                'Android native shouldOverrideUrlLoading must synchronously cancel subframe $rawUrl',
          );
        }

        // Top-level external protocols remain cancelled by both native and Dart.
        expect(
          _simulateAndroidNativeShouldOverrideReturn(
            settings: settings,
            url: 'intent://scan/#Intent;end',
            isForMainFrame: true,
          ),
          isTrue,
        );
        expect(
          await override(
            fakeController,
            NavigationAction(
              request: URLRequest(url: WebUri('intent://scan/#Intent;end')),
              isForMainFrame: true,
            ),
          ),
          NavigationActionPolicy.CANCEL,
        );

        // HTTPS subframes and exact about:blank are NOT cancelled by the scheme regex;
        // HTTPS subframes are then enforced by shouldInterceptRequest.
        for (final allowedSchemeSubframe in const <String>[
          '$_originStr/users-login.html',
          'HTTPS://challenges.cloudflare.com/cdn-cgi/challenge',
          'about:blank',
          'ABOUT:BLANK',
        ]) {
          expect(
            _simulateAndroidNativeShouldOverrideReturn(
              settings: settings,
              url: allowedSchemeSubframe,
              isForMainFrame: false,
            ),
            isFalse,
            reason:
                'Subframe $allowedSchemeSubframe should pass scheme regex without over-blocking',
          );
        }

        // Untrusted HTTPS iframe passes scheme regex (false) and is immediately
        // blocked with 403 by shouldInterceptRequest(isForMainFrame: false).
        const adIframe = 'https://www.yeyuai.me/promo.html';
        expect(
          _simulateAndroidNativeShouldOverrideReturn(
            settings: settings,
            url: adIframe,
            isForMainFrame: false,
          ),
          isFalse,
        );
        expect(
          (await intercept(
            fakeController,
            WebResourceRequest(
              url: WebUri(adIframe),
              method: 'GET',
              isForMainFrame: false,
            ),
          ))
              ?.statusCode,
          403,
        );
      },
    );

    testWidgets(
      'drops popups cleanly via onCreateWindow=false and fails closed on unexpected callback errors',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: SiteLoginScreen(
              operatingSystemOverride: 'android',
              hostOverride: _originStr,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final params = fakePlatform.createdWidgets.single;

        // Popups (cross-origin, same-origin, or null URL) always return false.
        for (final popupUrl in <WebUri?>[
          WebUri('https://www.yeyuai.me/'),
          WebUri('$_originStr/users-login.html'),
          null,
        ]) {
          final allowed = await params.onCreateWindow!(
            fakeController,
            CreateWindowAction(
              request: URLRequest(url: popupUrl),
              windowId: 1,
              isForMainFrame: true,
            ),
          );
          expect(allowed, isFalse);
        }
        await tester.pump();
        expect(find.textContaining('已拦截跨站、弹窗或非 HTTPS 跳转'), findsOneWidget);

        // Fail-closed error handling: throwing URI must never propagate to
        // Android's fail-open defaultBehaviour.
        final throwingUri = _ThrowingWebUri();
        expect(
          await params.shouldOverrideUrlLoading!(
            fakeController,
            NavigationAction(
              request: URLRequest(url: throwingUri),
              isForMainFrame: true,
            ),
          ),
          NavigationActionPolicy.CANCEL,
        );
        expect(
          (await params.shouldInterceptRequest!(
            fakeController,
            WebResourceRequest(
              url: throwingUri,
              method: 'GET',
              isForMainFrame: true,
            ),
          ))
              ?.statusCode,
          403,
        );
        expect(
          await params.onCreateWindow!(
            fakeController,
            CreateWindowAction(
              request: URLRequest(url: throwingUri),
              windowId: 2,
              isForMainFrame: true,
            ),
          ),
          isFalse,
        );
      },
    );

    testWidgets(
      'enforces tightened route boundaries and preserves Android same-origin cookie collection',
      (WidgetTester tester) async {
        final savedCookies = <String>[];

        await tester.pumpWidget(
          MaterialApp(
            home: SiteLoginScreen(
              operatingSystemOverride: 'android',
              hostOverride: _originStr,
              saveCookiesForTest: (cookie) async => savedCookies.add(cookie),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final params = fakePlatform.createdWidgets.single;
        final override = params.shouldOverrideUrlLoading!;

        // Trailing-subpath bypasses on file-style login & landing routes are blocked.
        for (final bypassUrl in const <String>[
          '$_originStr/users-login.html/photos-index-aid-1001.html',
          '$_originStr/users-login/photos-index-aid-1001.html',
          '$_originStr/login.html/photos-index-aid-1001.html',
          '$_originStr/users-users_fav.html/photos-index-aid-1001.html',
          '$_originStr/users-login.html%2fphotos-index-aid-1001.html',
        ]) {
          expect(
            LoginWebViewPolicy.evaluateLoginPageScope(
              origin: _origin,
              target: Uri.parse(bypassUrl),
            ),
            LoginPageNavigationScope.disallowedBrowsing,
            reason: 'Expected disallowedBrowsing for $bypassUrl',
          );
          expect(
            await override(
              fakeController,
              NavigationAction(
                request: URLRequest(url: WebUri(bypassUrl)),
                isForMainFrame: true,
              ),
            ),
            NavigationActionPolicy.CANCEL,
          );
        }

        // Legitimate login, challenge subpath, and landing routes remain allowed.
        for (final validUrl in const <String>[
          '$_originStr/users-login.html',
          '$_originStr/users-check_login.html',
          '$_originStr/users-reg.html',
          '$_originStr/cdn-cgi/challenge-platform/h/b/orchestrate/chl_page/v1',
          '$_originStr/auth/callback',
          '$_originStr/users.html',
          '$_originStr/users-users_fav.html',
          '$_originStr/users-users_fav-page-2.html',
        ]) {
          expect(
            await override(
              fakeController,
              NavigationAction(
                request: URLRequest(url: WebUri(validUrl)),
                isForMainFrame: true,
              ),
            ),
            NavigationActionPolicy.ALLOW,
            reason: 'Expected ALLOW for legitimate route $validUrl',
          );
        }

        // Platform disclosure accurately separates unattached ServiceWorker from WebView limits.
        expect(
          LoginWebViewPolicy.platformRestrictionNotice,
          allOf([
            contains('当前未接入进程级 Service Worker 拦截'),
            contains('无法拦截内联脚本'),
            isNot(contains('无法拦截已注册的 Service Worker')),
          ]),
        );

        // Preserve Android same-origin cookie collection across /users/ subpath.
        params.onWebViewCreated!(fakeController);
        await tester.pump();
        fakeCookieManager.cookiesByUrl['$_originStr/'] = <Cookie>[
          Cookie(
            name: 'MPIC_AUTH',
            value: 'root_val',
            domain: '.wnacg.buzz',
            path: '/',
          ),
          Cookie(
            name: 'evil',
            value: 'third_party',
            domain: 'other.example',
            path: '/',
          ),
        ];
        fakeCookieManager.cookiesByUrl['$_originStr/users/'] = <Cookie>[
          Cookie(
            name: 'MPIC_AUTH',
            value: 'subpath_val',
            domain: 'www.wnacg.buzz',
            path: '/users',
          ),
        ];

        await tester.tap(find.byKey(const ValueKey('site_login_complete_button')));
        await tester.pumpAndSettle();

        expect(savedCookies, equals(<String>['MPIC_AUTH=subpath_val']));
        expect(
          fakeCookieManager.queriedUrls,
          contains('$_originStr/users/'),
        );
      },
    );
  });
}
