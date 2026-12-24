import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/screens/components/official_webview_scaffold.dart';
import 'package:wnacg/screens/site_login_screen.dart';

const String _originStr = 'https://www.wnacg.buzz';
final Uri _origin = Uri.parse(_originStr);

class _DummyPlatformWebViewController extends PlatformInAppWebViewController {
  _DummyPlatformWebViewController({this.currentUrl})
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 1),
      );

  WebUri? currentUrl;
  int getUrlCalls = 0;
  final List<String> cdpMethods = <String>[];
  final List<Map<String, dynamic>?> cdpParameters = <Map<String, dynamic>?>[];
  Object? cdpResponse;
  Object? cdpError;

  @override
  Future<WebUri?> getUrl() async {
    getUrlCalls++;
    return currentUrl;
  }

  @override
  Future<dynamic> callDevToolsProtocolMethod({
    required String methodName,
    Map<String, dynamic>? parameters,
  }) async {
    cdpMethods.add(methodName);
    cdpParameters.add(parameters);
    if (cdpError != null) {
      throw cdpError!;
    }
    return cdpResponse;
  }
}

class _FakeCookieManager extends PlatformCookieManager {
  _FakeCookieManager()
    : super.implementation(const PlatformCookieManagerCreationParams());

  final List<String> queriedUrls = <String>[];
  final Map<String, List<Cookie>> cookiesByUrl = <String, List<Cookie>>{};
  final Set<String> throwingUrls = <String>{};

  void reset() {
    queriedUrls.clear();
    cookiesByUrl.clear();
    throwingUrls.clear();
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
    if (throwingUrls.contains(key)) {
      throw StateError('simulated cookie read error');
    }
    return cookiesByUrl[key] ?? const <Cookie>[];
  }
}

class _FakeCookiePlatform extends InAppWebViewPlatform {
  final _FakeCookieManager cookieManager;

  _FakeCookiePlatform(this.cookieManager);

  @override
  PlatformCookieManager createPlatformCookieManager(
    PlatformCookieManagerCreationParams params,
  ) {
    return cookieManager;
  }
}

class _ThrowingWebUri extends WebUri {
  _ThrowingWebUri() : super('$_originStr/users.html');

  @override
  String get scheme => throw StateError('simulated uri error');

  @override
  String toString() => throw StateError('simulated uri error');
}

void _expectCommonHardenedFlags(InAppWebViewSettings settings) {
  expect(settings.javaScriptEnabled, isTrue);
  expect(settings.userAgent, account.accountDefaultUserAgent);
  expect(settings.domStorageEnabled, isTrue);
  expect(settings.thirdPartyCookiesEnabled, isFalse);
  expect(settings.allowsInlineMediaPlayback, isTrue);
  expect(settings.mediaPlaybackRequiresUserGesture, isTrue);
  expect(settings.javaScriptCanOpenWindowsAutomatically, isFalse);
  expect(settings.useShouldOverrideUrlLoading, isTrue);
  expect(settings.allowFileAccess, isFalse);
  expect(settings.allowContentAccess, isFalse);
  expect(settings.allowFileAccessFromFileURLs, isFalse);
  expect(settings.allowUniversalAccessFromFileURLs, isFalse);
  expect(settings.geolocationEnabled, isFalse);
}

void main() {
  final fakeController = InAppWebViewController.fromPlatform(
    platform: _DummyPlatformWebViewController(),
  );

  group('OfficialWebViewConfig.buildHardenedSettings', () {
    test('builds exact Android hardened settings', () {
      final settings = OfficialWebViewConfig.buildHardenedSettings(
        operatingSystem: 'android',
      );
      _expectCommonHardenedFlags(settings);
      expect(settings.supportMultipleWindows, isTrue);
      expect(
        settings.regexToCancelSubFramesLoading,
        LoginWebViewPolicy.androidSubframeCancelUrlRegex,
      );
      expect(
        settings.mixedContentMode,
        MixedContentMode.MIXED_CONTENT_NEVER_ALLOW,
      );
      expect(settings.useShouldInterceptRequest, isTrue);
      expect(settings.contentBlockers, isEmpty);
    });

    test('builds exact Windows hardened settings', () {
      final settings = OfficialWebViewConfig.buildHardenedSettings(
        operatingSystem: 'windows',
      );
      _expectCommonHardenedFlags(settings);
      expect(settings.supportMultipleWindows, isFalse);
      expect(settings.regexToCancelSubFramesLoading, isNull);
      expect(settings.mixedContentMode, isNull);
      expect(settings.useShouldInterceptRequest, isTrue);
      expect(settings.contentBlockers, isEmpty);
    });

    test('builds exact iOS hardened settings', () {
      final settings = OfficialWebViewConfig.buildHardenedSettings(
        operatingSystem: 'ios',
      );
      _expectCommonHardenedFlags(settings);
      expect(settings.supportMultipleWindows, isFalse);
      expect(settings.regexToCancelSubFramesLoading, isNull);
      expect(settings.mixedContentMode, isNull);
      expect(settings.useShouldInterceptRequest, isFalse);
      expect(
        settings.contentBlockers?.length,
        LoginWebViewPolicy.buildIosMacOsContentBlockers().length,
      );
      expect(settings.contentBlockers, isNotEmpty);
    });

    test('builds exact macOS hardened settings', () {
      final settings = OfficialWebViewConfig.buildHardenedSettings(
        operatingSystem: 'macos',
      );
      _expectCommonHardenedFlags(settings);
      expect(settings.supportMultipleWindows, isFalse);
      expect(settings.regexToCancelSubFramesLoading, isNull);
      expect(settings.mixedContentMode, isNull);
      expect(settings.useShouldInterceptRequest, isFalse);
      expect(
        settings.contentBlockers?.length,
        LoginWebViewPolicy.buildIosMacOsContentBlockers().length,
      );
      expect(settings.contentBlockers, isNotEmpty);
    });

    test('builds fail-safe settings for unsupported platforms', () {
      for (final os in const <String>['linux', 'fuchsia', '']) {
        final settings = OfficialWebViewConfig.buildHardenedSettings(
          operatingSystem: os,
        );
        _expectCommonHardenedFlags(settings);
        expect(settings.supportMultipleWindows, isFalse);
        expect(settings.regexToCancelSubFramesLoading, isNull);
        expect(settings.mixedContentMode, isNull);
        expect(settings.useShouldInterceptRequest, isFalse);
        expect(settings.contentBlockers, isEmpty);
      }
    });
  });

  group('OfficialWebViewConfig.buildInitialUserScripts', () {
    test('delegates to LoginWebViewPopupGuard per platform', () {
      expect(
        OfficialWebViewConfig.buildInitialUserScripts(
          origin: _origin,
          operatingSystem: 'android',
        ).length,
        LoginWebViewPopupGuard.buildInitialUserScripts(
          origin: _origin,
          operatingSystem: 'android',
        ).length,
      );
      expect(
        OfficialWebViewConfig.buildInitialUserScripts(
          origin: _origin,
          operatingSystem: 'windows',
        ).length,
        LoginWebViewPopupGuard.buildInitialUserScripts(
          origin: _origin,
          operatingSystem: 'windows',
        ).length,
      );
      expect(
        OfficialWebViewConfig.buildInitialUserScripts(
          origin: _origin,
          operatingSystem: 'ios',
        ).length,
        LoginWebViewPopupGuard.buildInitialUserScripts(
          origin: _origin,
          operatingSystem: 'ios',
        ).length,
      );
    });
  });

  group('OfficialWebViewConfig.handleCreateWindowFailClosed', () {
    test(
      'blocks popups, invokes onBlocked, and handles null/throwing inputs',
      () {
        final guard = LoginWebViewPopupGuard(origin: _origin);
        var blockedCount = 0;

        expect(
          OfficialWebViewConfig.handleCreateWindowFailClosed(
            popupGuard: guard,
            target: Uri.parse('https://evil.example/popup'),
            onBlocked: () => blockedCount++,
          ),
          isFalse,
        );
        expect(blockedCount, 1);

        expect(
          OfficialWebViewConfig.handleCreateWindowFailClosed(
            popupGuard: null,
            target: _origin,
            onBlocked: () => blockedCount++,
          ),
          isFalse,
        );
        expect(blockedCount, 2);

        expect(
          OfficialWebViewConfig.handleCreateWindowFailClosed(
            popupGuard: guard,
            target: _ThrowingWebUri(),
            onBlocked: () => blockedCount++,
          ),
          isFalse,
        );
        expect(blockedCount, 3);
      },
    );
  });

  group('OfficialWebViewConfig.buildShouldInterceptRequest', () {
    test('returns null on iOS, macOS, and unsupported platforms', () {
      for (final os in const <String>['ios', 'macos', 'linux', '']) {
        final handler = OfficialWebViewConfig.buildShouldInterceptRequest(
          origin: _origin,
          operatingSystem: os,
          onAndroidMainFrameRequest: (_) async => null,
        );
        expect(handler, isNull, reason: 'Expected null interceptor on $os');
      }
    });

    test(
      'Windows routes all requests through subresource policy without calling Android callback',
      () async {
        var androidCallbackCalls = 0;
        final handler = OfficialWebViewConfig.buildShouldInterceptRequest(
          origin: _origin,
          operatingSystem: 'windows',
          onAndroidMainFrameRequest: (_) async {
            androidCallbackCalls++;
            return null;
          },
        );
        expect(handler, isNotNull);

        // Windows WebView2 reports isForMainFrame == true even for subresources.
        final allowedAsset = await handler!(
          fakeController,
          WebResourceRequest(
            url: WebUri('$_originStr/statics/js/app.js'),
            method: 'GET',
            isForMainFrame: true,
          ),
        );
        expect(allowedAsset, isNull);
        expect(androidCallbackCalls, 0);

        final blockedThirdParty = await handler(
          fakeController,
          WebResourceRequest(
            url: WebUri('https://evil.example/tracker.js'),
            method: 'GET',
            isForMainFrame: true,
          ),
        );
        expect(blockedThirdParty, isNotNull);
        expect(blockedThirdParty!.statusCode, 403);
        expect(androidCallbackCalls, 0);
      },
    );

    test(
      'Android filters subresources and delegates main-frame requests fail-closed',
      () async {
        final delegatedUrls = <String>[];
        final handler = OfficialWebViewConfig.buildShouldInterceptRequest(
          origin: _origin,
          operatingSystem: 'android',
          onAndroidMainFrameRequest: (request) async {
            delegatedUrls.add(request.url.toString());
            if (request.url.path == '/throw') {
              throw StateError('callback failure');
            }
            if (request.url.path == '/allowed') {
              return null;
            }
            return LoginWebViewPolicy.buildBlockedSubresourceResponse();
          },
        );
        expect(handler, isNotNull);

        // Non-main-frame subresource does not invoke Android main-frame callback.
        final subresourceAllowed = await handler!(
          fakeController,
          WebResourceRequest(
            url: WebUri('$_originStr/statics/css/site.css'),
            method: 'GET',
            isForMainFrame: false,
          ),
        );
        expect(subresourceAllowed, isNull);
        expect(delegatedUrls, isEmpty);

        final subresourceBlocked = await handler(
          fakeController,
          WebResourceRequest(
            url: WebUri('https://evil.example/ad.js'),
            method: 'GET',
            isForMainFrame: false,
          ),
        );
        expect(subresourceBlocked, isNotNull);
        expect(subresourceBlocked!.statusCode, 403);
        expect(delegatedUrls, isEmpty);

        // Main-frame request delegates to caller callback.
        final mainAllowed = await handler(
          fakeController,
          WebResourceRequest(
            url: WebUri('$_originStr/allowed'),
            method: 'GET',
            isForMainFrame: true,
          ),
        );
        expect(mainAllowed, isNull);
        expect(delegatedUrls, <String>['$_originStr/allowed']);

        // Throwing callback fails closed with 403 response.
        final callbackError = await handler(
          fakeController,
          WebResourceRequest(
            url: WebUri('$_originStr/throw'),
            method: 'GET',
            isForMainFrame: true,
          ),
        );
        expect(callbackError, isNotNull);
        expect(callbackError!.statusCode, 403);

        // Throwing request URI fails closed with 403 response.
        final uriError = await handler(
          fakeController,
          WebResourceRequest(
            url: _ThrowingWebUri(),
            method: 'GET',
            isForMainFrame: true,
          ),
        );
        expect(uriError, isNotNull);
        expect(uriError!.statusCode, 403);
      },
    );
  });

  group('OfficialWebViewConfig.resolveOrigin', () {
    test('normalizes valid HTTPS origin and rejects invalid schemes', () {
      expect(
        OfficialWebViewConfig.resolveOrigin(
          hostOverride: 'HTTPS://WWW.WNACG.BUZZ/',
        )?.toString(),
        'https://www.wnacg.buzz',
      );
      expect(
        OfficialWebViewConfig.resolveOrigin(
          hostOverride: 'http://www.wnacg.buzz',
        ),
        isNull,
      );
      expect(
        OfficialWebViewConfig.resolveOrigin(
          hostOverride: 'https://127.0.0.1',
          requireValidPublicHttpsHost: true,
        ),
        isNull,
      );
      expect(
        OfficialWebViewConfig.resolveOrigin(
          hostOverride: 'https://www.wnacg.buzz:8443',
          requireValidPublicHttpsHost: true,
        ),
        isNull,
      );
    });
  });

  group('OfficialWebViewConfig.readOriginCookies & readVerifiedOriginCookies', () {
    // CookieManager.instance() caches its PlatformCookieManager singleton
    // across tests in the same isolate, so reuse and reset one fake instance.
    final fakeCookieManager = _FakeCookieManager();
    InAppWebViewPlatform? previousPlatform;

    setUp(() {
      previousPlatform = InAppWebViewPlatform.instance;
      fakeCookieManager.reset();
      InAppWebViewPlatform.instance = _FakeCookiePlatform(fakeCookieManager);
    });

    tearDown(() {
      if (previousPlatform != null) {
        InAppWebViewPlatform.instance = previousPlatform;
      }
    });

    test(
      'Windows uses CDP Network.getCookies, filters third-party cookies, and skips CookieManager',
      () async {
        final platformController =
            _DummyPlatformWebViewController(
                currentUrl: WebUri('$_originStr/users.html'),
              )
              ..cdpResponse = <String, dynamic>{
                'cookies': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'name': 'MPIC_AUTH',
                    'value': 'cdp_secret',
                    'domain': '.wnacg.buzz',
                    'path': '/',
                  },
                  <String, dynamic>{
                    'name': 'cf_clearance',
                    'value': 'clear_123',
                    'domain': 'www.wnacg.buzz',
                    'path': '/',
                  },
                  <String, dynamic>{
                    'name': 'evil',
                    'value': 'leak',
                    'domain': 'evil.example',
                    'path': '/',
                  },
                ],
              };
        final controller = InAppWebViewController.fromPlatform(
          platform: platformController,
        );

        final cookieHeader = await OfficialWebViewConfig.readOriginCookies(
          origin: _origin,
          controller: controller,
          operatingSystem: 'windows',
          entryPath: '/users-login.html',
          currentUrl: Uri.parse('$_originStr/users.html'),
        );

        expect(platformController.cdpMethods, <String>['Network.getCookies']);
        expect(cookieHeader, 'MPIC_AUTH=cdp_secret; cf_clearance=clear_123');
        expect(fakeCookieManager.queriedUrls, isEmpty);
      },
    );

    test(
      'Windows falls back silently to CookieManager when CDP throws or returns empty',
      () async {
        final throwingPlatformController = _DummyPlatformWebViewController()
          ..cdpError = StateError('cdp unavailable');
        final throwingController = InAppWebViewController.fromPlatform(
          platform: throwingPlatformController,
        );
        fakeCookieManager.cookiesByUrl['$_originStr/'] = <Cookie>[
          Cookie(
            name: 'cf_clearance',
            value: 'fallback_val',
            domain: 'www.wnacg.buzz',
            path: '/',
          ),
        ];

        final fromThrow = await OfficialWebViewConfig.readOriginCookies(
          origin: _origin,
          controller: throwingController,
          operatingSystem: 'windows',
          entryPath: '/',
        );
        expect(throwingPlatformController.cdpMethods, <String>[
          'Network.getCookies',
        ]);
        expect(fromThrow, 'cf_clearance=fallback_val');
        expect(fakeCookieManager.queriedUrls, isNotEmpty);

        fakeCookieManager.reset();
        fakeCookieManager.cookiesByUrl['$_originStr/'] = <Cookie>[
          Cookie(
            name: 'MPIC_AUTH',
            value: 'empty_cdp_fallback',
            domain: '.wnacg.buzz',
            path: '/',
          ),
        ];
        final emptyPlatformController = _DummyPlatformWebViewController()
          ..cdpResponse = <String, dynamic>{
            'cookies': <Map<String, dynamic>>[],
          };
        final emptyController = InAppWebViewController.fromPlatform(
          platform: emptyPlatformController,
        );

        final fromEmpty = await OfficialWebViewConfig.readOriginCookies(
          origin: _origin,
          controller: emptyController,
          operatingSystem: 'windows',
          entryPath: '/users-login.html',
        );
        expect(emptyPlatformController.cdpMethods, <String>[
          'Network.getCookies',
        ]);
        expect(fromEmpty, 'MPIC_AUTH=empty_cdp_fallback');
        expect(fakeCookieManager.queriedUrls, isNotEmpty);
      },
    );

    test(
      'CookieManager merges multi-path batches and continues silently on per-URL failure',
      () async {
        final platformController = _DummyPlatformWebViewController();
        final controller = InAppWebViewController.fromPlatform(
          platform: platformController,
        );
        fakeCookieManager.throwingUrls.add('$_originStr/users-login.html');
        fakeCookieManager.cookiesByUrl['$_originStr/'] = <Cookie>[
          Cookie(
            name: 'MPIC_AUTH',
            value: 'root_val',
            domain: '.wnacg.buzz',
            path: '/',
          ),
          Cookie(
            name: 'third_party',
            value: 'blocked',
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
          Cookie(
            name: 'PHPSESSID',
            value: 'sess_42',
            domain: 'www.wnacg.buzz',
            path: '/users',
          ),
        ];

        final merged = await OfficialWebViewConfig.readOriginCookies(
          origin: _origin,
          controller: controller,
          operatingSystem: 'android',
          entryPath: '/users-login.html',
          currentUrl: Uri.parse('$_originStr/users.html'),
        );

        expect(platformController.cdpMethods, isEmpty);
        expect(fakeCookieManager.queriedUrls, contains('$_originStr/users/'));
        expect(merged, 'MPIC_AUTH=subpath_val; PHPSESSID=sess_42');
      },
    );

    test(
      'readVerifiedOriginCookies blocks cross-origin pages before any CDP or CookieManager call',
      () async {
        final platformController = _DummyPlatformWebViewController(
          currentUrl: WebUri('https://evil.example/phish'),
        );
        final controller = InAppWebViewController.fromPlatform(
          platform: platformController,
        );

        final result = await OfficialWebViewConfig.readVerifiedOriginCookies(
          origin: _origin,
          controller: controller,
          operatingSystem: 'windows',
          entryPath: '/users-login.html',
        );

        expect(result.crossOriginBlocked, isTrue);
        expect(result.cookieHeader, isEmpty);
        expect(platformController.getUrlCalls, 1);
        expect(platformController.cdpMethods, isEmpty);
        expect(fakeCookieManager.queriedUrls, isEmpty);
      },
    );

    test(
      'readVerifiedOriginCookies sanitizes readOriginCookiesForTest without touching controller or CookieManager',
      () async {
        final platformController = _DummyPlatformWebViewController(
          currentUrl: WebUri('https://evil.example/ignored'),
        );
        final controller = InAppWebViewController.fromPlatform(
          platform: platformController,
        );
        Uri? receivedOrigin;

        final result = await OfficialWebViewConfig.readVerifiedOriginCookies(
          origin: _origin,
          controller: controller,
          operatingSystem: 'windows',
          entryPath: '/users-login.html',
          readOriginCookiesForTest: (origin) async {
            receivedOrigin = origin;
            return '  MPIC_AUTH=tok123;  cf_clearance=ok ; ';
          },
        );

        expect(receivedOrigin, _origin);
        expect(result.crossOriginBlocked, isFalse);
        expect(result.cookieHeader, 'MPIC_AUTH=tok123; cf_clearance=ok');
        expect(platformController.getUrlCalls, 0);
        expect(platformController.cdpMethods, isEmpty);
        expect(fakeCookieManager.queriedUrls, isEmpty);

        await expectLater(
          OfficialWebViewConfig.readVerifiedOriginCookies(
            origin: _origin,
            controller: controller,
            operatingSystem: 'windows',
            entryPath: '/users-login.html',
            readOriginCookiesForTest: (_) async =>
                'MPIC_AUTH=tok123\r\nEvil-Header: injected',
          ),
          throwsA(isA<account.AccountException>()),
        );
      },
    );
  });

  group('Shared official WebView UI widgets', () {
    testWidgets(
      'OfficialWebViewProgressBar renders animated or static indicator according to reduceMotion',
      (tester) async {
        final progress = ValueNotifier<double>(0.5);
        addTearDown(progress.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              appBar: AppBar(
                bottom: OfficialWebViewProgressBar(
                  progress: progress,
                  color: Colors.blue,
                  progressBarKey: const ValueKey('animated_bar'),
                  staticProgressKey: const ValueKey('static_bar'),
                  reduceMotion: false,
                ),
              ),
            ),
          ),
        );
        expect(find.byKey(const ValueKey('animated_bar')), findsOneWidget);
        expect(find.byKey(const ValueKey('static_bar')), findsNothing);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              appBar: AppBar(
                bottom: OfficialWebViewProgressBar(
                  progress: progress,
                  color: Colors.blue,
                  progressBarKey: const ValueKey('animated_bar'),
                  staticProgressKey: const ValueKey('static_bar'),
                  reduceMotion: true,
                ),
              ),
            ),
          ),
        );
        expect(find.byKey(const ValueKey('animated_bar')), findsNothing);
        expect(find.byKey(const ValueKey('static_bar')), findsOneWidget);
      },
    );

    testWidgets(
      'OfficialWebViewStatusBanner, BannerButton, and ConfigMessage render and respond to taps',
      (tester) async {
        var actionTapped = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  OfficialWebViewStatusBanner(
                    key: const ValueKey('banner'),
                    backgroundColor: Colors.amber.shade50,
                    foregroundColor: Colors.orange.shade900,
                    icon: Icons.block_outlined,
                    text: '测试提示',
                    trailing: OfficialWebViewBannerButton(
                      key: const ValueKey('banner_btn'),
                      label: '重试',
                      onPressed: () => actionTapped = true,
                    ),
                  ),
                  const Expanded(
                    child: OfficialWebViewConfigMessage(message: '配置错误'),
                  ),
                ],
              ),
            ),
          ),
        );

        expect(find.byKey(const ValueKey('banner')), findsOneWidget);
        expect(find.text('测试提示'), findsOneWidget);
        expect(find.text('配置错误'), findsOneWidget);
        expect(find.text('关闭'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('banner_btn')));
        expect(actionTapped, isTrue);
      },
    );

    testWidgets(
      'OfficialWebViewProgressBar honors MediaQuery disableAnimations when reduceMotion is omitted',
      (tester) async {
        final progress = ValueNotifier<double>(0.4);
        addTearDown(progress.dispose);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: MaterialApp(
              home: Scaffold(
                appBar: AppBar(
                  bottom: OfficialWebViewProgressBar(
                    progress: progress,
                    color: Colors.blue,
                    progressBarKey: const ValueKey('animated_auto'),
                    staticProgressKey: const ValueKey('static_auto'),
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.byKey(const ValueKey('animated_auto')), findsNothing);
        expect(find.byKey(const ValueKey('static_auto')), findsOneWidget);
      },
    );
  });

  group('OfficialWebViewRecoveryController and recovery widgets', () {
    test(
      'ignores subframe and cancelled errors, records main-frame load and HTTP 400+ errors, and clears on reload',
      () async {
        final controller = OfficialWebViewRecoveryController();
        addTearDown(controller.dispose);

        // Subframe errors are ignored.
        expect(
          controller.handleReceivedError(
            isForMainFrame: false,
            errorType: WebResourceErrorType.TIMEOUT,
            description: 'net::ERR_TIMED_OUT',
          ),
          isFalse,
        );
        expect(controller.hasLoadError, isFalse);

        // Cancelled requests are ignored.
        expect(
          controller.handleReceivedError(
            isForMainFrame: true,
            errorType: WebResourceErrorType.CANCELLED,
            description: 'net::ERR_ABORTED',
          ),
          isFalse,
        );
        expect(
          controller.handleReceivedError(
            isForMainFrame: true,
            errorType: WebResourceErrorType.UNKNOWN,
            description: 'NSURLErrorCancelled (-999)',
          ),
          isFalse,
        );
        expect(controller.hasLoadError, isFalse);

        // HTTP < 400 and subframe HTTP errors are ignored.
        expect(
          controller.handleReceivedHttpError(
            isForMainFrame: false,
            statusCode: 503,
          ),
          isFalse,
        );
        expect(
          controller.handleReceivedHttpError(
            isForMainFrame: true,
            statusCode: 302,
          ),
          isFalse,
        );
        expect(controller.hasHttpError, isFalse);

        // Main-frame HTTP 403/503 sets httpError without setting loadError.
        expect(
          controller.handleReceivedHttpError(
            isForMainFrame: true,
            statusCode: 403,
            reasonPhrase: 'Forbidden',
          ),
          isTrue,
        );
        expect(controller.hasHttpError, isTrue);
        expect(controller.hasLoadError, isFalse);
        expect(
          controller.httpError!.bannerMessage(isMirrorScoped: true),
          contains('403'),
        );

        controller.dismissHttpError();
        expect(controller.hasHttpError, isFalse);

        // Main-frame timeout sets loadError with plain Chinese detail.
        expect(
          controller.handleReceivedError(
            isForMainFrame: true,
            errorType: WebResourceErrorType.TIMEOUT,
            description: 'net::ERR_TIMED_OUT',
          ),
          isTrue,
        );
        expect(controller.hasLoadError, isTrue);
        expect(controller.loadError!.detailLabel(isMirrorScoped: true), '连接超时');

        var reloaded = false;
        await controller.reload(
          controller: null,
          entryUri: _origin,
          onTestReload: () => reloaded = true,
        );
        expect(reloaded, isTrue);
        expect(controller.hasLoadError, isFalse);
        expect(controller.hasHttpError, isFalse);
      },
    );

    testWidgets(
      'OfficialWebViewRecoveryBody overlays error panel over WebView and invokes recovery actions without overflow on narrow screen',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final recovery = OfficialWebViewRecoveryController();
        addTearDown(recovery.dispose);
        var reloadCount = 0;
        var secondaryCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: OfficialWebViewRecoveryBody(
                controller: recovery,
                isMirrorScoped: true,
                onReload: () {
                  reloadCount++;
                  recovery.clearErrors();
                },
                secondaryLabel: '切换分流',
                secondaryIcon: Icons.swap_horiz,
                onSecondaryAction: () => secondaryCount++,
                errorPanelKey: const ValueKey('panel'),
                reloadButtonKey: const ValueKey('panel_reload'),
                secondaryButtonKey: const ValueKey('panel_secondary'),
                child: const SizedBox(
                  key: ValueKey('webview_child'),
                  child: ColoredBox(color: Colors.white),
                ),
              ),
            ),
          ),
        );

        expect(find.byKey(const ValueKey('webview_child')), findsOneWidget);
        expect(find.byKey(const ValueKey('panel')), findsNothing);

        recovery.handleReceivedError(
          isForMainFrame: true,
          errorType: WebResourceErrorType.HOST_LOOKUP,
          description: 'net::ERR_NAME_NOT_RESOLVED',
        );
        await tester.pump();

        expect(find.byKey(const ValueKey('panel')), findsOneWidget);
        expect(find.text('页面加载失败'), findsOneWidget);
        expect(find.text('无法解析站点域名'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('panel_secondary')));
        expect(secondaryCount, 1);

        await tester.tap(find.byKey(const ValueKey('panel_reload')));
        await tester.pump();
        expect(reloadCount, 1);
        expect(find.byKey(const ValueKey('panel')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
