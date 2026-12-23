import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/screens/components/official_webview_scaffold.dart';
import 'package:wnacg/screens/site_login_screen.dart';

const String _originStr = 'https://www.wnacg.buzz';
final Uri _origin = Uri.parse(_originStr);

class _DummyPlatformWebViewController extends PlatformInAppWebViewController {
  _DummyPlatformWebViewController()
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 1),
      );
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
  });
}
