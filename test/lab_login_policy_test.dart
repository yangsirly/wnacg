import 'dart:convert' show jsonDecode, jsonEncode;

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wnacg/screens/site_login_screen.dart';

const String _originStr = 'https://www.wnacg.buzz';
final Uri _origin = Uri.parse(_originStr);

/// Offline simulator for WebKit `WKContentRuleList` evaluation order:
/// - `if-domain` / `unless-domain` match the top-level document host (NOT the
///   subresource host).
/// - `load-type: ['third-party']` matches when the subresource host differs
///   from the top-level document host's registrable site (`wnacg.buzz`).
/// - `ignore-previous-rules` clears prior queued `block` actions, while later
///   `block` rules still apply.
bool _simulateWebKitContentBlockerBlocks({
  required List<ContentBlocker> blockers,
  required String documentHost,
  required String resourceUrl,
}) {
  final parsed = Uri.parse(resourceUrl);
  final docLower = documentHost.toLowerCase();
  final resHostLower = parsed.host.toLowerCase();
  final isThirdParty = resHostLower != docLower &&
      !resHostLower.endsWith('.wnacg.buzz') &&
      resHostLower != 'wnacg.buzz';

  bool domainListMatches(List<String> patterns, String host) {
    for (final raw in patterns) {
      final p = raw.toLowerCase();
      if (p.startsWith('*')) {
        final suffix = p.substring(1);
        if (host == suffix || host.endsWith('.$suffix')) return true;
      } else if (host == p) {
        return true;
      }
    }
    return false;
  }

  var blocked = false;
  for (final blocker in blockers) {
    final trigger = blocker.trigger;
    if (trigger.loadType.contains(ContentBlockerTriggerLoadType.THIRD_PARTY) &&
        !isThirdParty) {
      continue;
    }
    if (trigger.loadType.contains(ContentBlockerTriggerLoadType.FIRST_PARTY) &&
        isThirdParty) {
      continue;
    }
    if (trigger.ifDomain.isNotEmpty &&
        !domainListMatches(trigger.ifDomain, docLower)) {
      continue;
    }
    if (trigger.unlessDomain.isNotEmpty &&
        domainListMatches(trigger.unlessDomain, docLower)) {
      continue;
    }
    final pattern = RegExp(
      trigger.urlFilter,
      caseSensitive: trigger.urlFilterIsCaseSensitive,
    );
    if (!pattern.hasMatch(resourceUrl)) continue;

    final actionType = blocker.action.toMap()['type'];
    if (actionType == 'block') {
      blocked = true;
    } else if (actionType == 'ignore-previous-rules') {
      blocked = false;
    }
  }
  return blocked;
}

class _LabFakeCookieManager extends PlatformCookieManager {
  _LabFakeCookieManager(super.params) : super.implementation();

  @override
  Future<bool> deleteCookies({
    required WebUri url,
    String path = '/',
    String? domain,
    @Deprecated('Use webViewController instead')
    PlatformInAppWebViewController? iosBelow11WebViewController,
    PlatformInAppWebViewController? webViewController,
  }) async =>
      true;

  @override
  Future<List<Cookie>> getCookies({
    required WebUri url,
    @Deprecated('Use webViewController instead')
    PlatformInAppWebViewController? iosBelow11WebViewController,
    PlatformInAppWebViewController? webViewController,
  }) async =>
      const <Cookie>[];
}

class _LabFakeWebViewWidget extends PlatformInAppWebViewWidget {
  _LabFakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) =>
      const SizedBox.expand(key: ValueKey('lab_fake_webview'));

  @override
  void dispose() {}

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      throw UnimplementedError();
}

class _LabFakeWebViewController extends PlatformInAppWebViewController {
  _LabFakeWebViewController(super.params) : super.implementation();

  @override
  Future<WebUri?> getUrl() async => WebUri('$_originStr/users.html');
}

class _LabFakeInAppWebViewPlatform extends InAppWebViewPlatform {
  final List<PlatformInAppWebViewWidgetCreationParams> created =
      <PlatformInAppWebViewWidgetCreationParams>[];
  final _LabFakeCookieManager cookieManager;

  _LabFakeInAppWebViewPlatform(this.cookieManager);

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) {
    created.add(params);
    return _LabFakeWebViewWidget(params);
  }

  @override
  PlatformCookieManager createPlatformCookieManager(
    PlatformCookieManagerCreationParams params,
  ) =>
      cookieManager;
}

void main() {
  group('W2: Login scope query & path boundary hardening', () {
    test('rejects __cf_chl query bypass on non-login browsing and write routes',
        () {
      const blockedUrls = <String>[
        '$_originStr/photos-index-aid-123.html?__cf_chl=1',
        '$_originStr/photos-index-aid-123.html?__cf_chl_tk=abc123',
        '$_originStr/albums.html?__cf_chl_rt_tk=xyz',
        '$_originStr/users-fav_del-aid-99.html?__cf_chl=1',
        '$_originStr/users-save_fav-id-1001.html?__cf_chl_tk=1',
        '$_originStr/users-favclass.html?__cf_chl_tk=1',
        '$_originStr/search/?q=__cf_chl',
        '$_originStr/download-index-aid-1001.html?__cf_chl_jschl_tk__=1',
      ];

      for (final raw in blockedUrls) {
        final uri = Uri.parse(raw);
        expect(
          LoginWebViewPolicy.evaluateLoginPageScope(
            origin: _origin,
            target: uri,
          ),
          LoginPageNavigationScope.disallowedBrowsing,
          reason: 'Expected disallowedBrowsing for $raw',
        );
        expect(
          LoginWebViewPolicy.interceptRequest(
            origin: _origin,
            target: uri,
            isForMainFrame: true,
          )?.statusCode,
          403,
          reason: 'Expected Android main-frame 403 for $raw',
        );
      }
    });

    test('rejects front-controller and landing-route query parameter abuse',
        () {
      const blockedUrls = <String>[
        '$_originStr/?ctl=photos&aid=123',
        '$_originStr/index.php?ctl=albums&act=index',
        '$_originStr/index.php?ctl=users&act=fav_del&aid=99',
        '$_originStr/index.php?ctl=users&act=fav_del&aid=99&__cf_chl_tk=1',
        '$_originStr/index.php?ctl=users&act=save_fav&id=1001',
        '$_originStr/?ctl=users&act=logout',
        '$_originStr/index.php?ctl=photos&a=login',
        '$_originStr/index.php?m=albums&a=login',
        '$_originStr/index.php?m=users&a=login&act=fav_del',
        '$_originStr/index.php?ctl=slider&act=fav_del',
        '$_originStr/index.php?ctl=slider&ctl=photos&act=get',
        '$_originStr/?%63tl=albums&__cf_chl_tk=1',
        '$_originStr/index.php?act=%66av_del',
        '$_originStr/users.html?act=fav_del',
        '$_originStr/users-users_fav.html?ctl=photos',
      ];

      for (final raw in blockedUrls) {
        final uri = Uri.parse(raw);
        expect(
          LoginWebViewPolicy.evaluateLoginPageScope(
            origin: _origin,
            target: uri,
          ),
          LoginPageNavigationScope.disallowedBrowsing,
          reason: 'Expected disallowedBrowsing for query abuse $raw',
        );
        expect(
          LoginWebViewPolicy.interceptRequest(
            origin: _origin,
            target: uri,
            isForMainFrame: true,
          )?.statusCode,
          403,
          reason: 'Expected Android main-frame 403 for query abuse $raw',
        );
      }
    });

    test('rejects dot-segment and encoded traversal out of prefix login routes',
        () {
      const traversalUrls = <String>[
        '$_originStr/cdn-cgi/../albums.html',
        '$_originStr/auth/../users-fav_del-aid-99.html',
        '$_originStr/oauth/a/../../photos-index-aid-123.html',
        '$_originStr/cdn-cgi/%2e%2e/albums.html',
        '$_originStr/auth/..%2fphotos-index-aid-123.html',
        '$_originStr/cdn-cgi/..;/albums.html',
        '$_originStr/auth/%5c../albums.html',
      ];

      for (final raw in traversalUrls) {
        final uri = Uri.parse(raw);
        expect(
          LoginWebViewPolicy.evaluateLoginPageScope(
            origin: _origin,
            target: uri,
          ),
          LoginPageNavigationScope.disallowedBrowsing,
          reason: 'Expected disallowedBrowsing for traversal $raw',
        );
      }
    });

    test('preserves normal same-origin login, slider, CF challenge, and landing',
        () {
      const loginFlowUrls = <String>[
        '$_originStr/users-login.html',
        '$_originStr/users-login.html?referer=%2F',
        '$_originStr/users-login.html?__cf_chl_tk=tok123',
        '$_originStr/users-check_login.html',
        '$_originStr/users-reg.html',
        '$_originStr/index.php?ctl=slider&act=get',
        '$_originStr/index.php?ctl=slider&act=check',
        '$_originStr/index.php?m=users&a=login',
        '$_originStr/index.php?ctl=users&act=check_login',
        '$_originStr/?__cf_chl_tk=token123',
        '$_originStr/index.php?__cf_chl_rt_tk=token456',
        '$_originStr/users.html?__cf_chl_tk=token789',
        '$_originStr/cdn-cgi/challenge-platform/h/b/orchestrate/chl_page/v1',
        '$_originStr/./users-login.html',
      ];
      for (final raw in loginFlowUrls) {
        final uri = Uri.parse(raw);
        expect(
          LoginWebViewPolicy.evaluateLoginPageScope(
            origin: _origin,
            target: uri,
          ),
          LoginPageNavigationScope.loginFlow,
          reason: 'Expected loginFlow for $raw',
        );
        expect(
          LoginWebViewPolicy.interceptRequest(
            origin: _origin,
            target: uri,
            isForMainFrame: true,
          ),
          isNull,
          reason: 'Expected main-frame pass-through for $raw',
        );
      }

      const landingUrls = <String>[
        '$_originStr/',
        '$_originStr/index.php',
        '$_originStr/?from=login',
        '$_originStr/users.html',
        '$_originStr/users-users_fav.html',
      ];
      for (final raw in landingUrls) {
        final uri = Uri.parse(raw);
        expect(
          LoginWebViewPolicy.evaluateLoginPageScope(
            origin: _origin,
            target: uri,
          ),
          LoginPageNavigationScope.postLoginLanding,
          reason: 'Expected postLoginLanding for $raw',
        );
        expect(
          LoginWebViewPolicy.interceptRequest(
            origin: _origin,
            target: uri,
            isForMainFrame: true,
          ),
          isNull,
          reason: 'Expected landing pass-through for $raw',
        );
      }
    });
  });

  group('W3: Origin & verification port, credential, and path boundaries', () {
    test('rejects credentials (userInfo) and non-matching ports on same-origin',
        () {
      const blockedTopLevel = <String>[
        'https://u:p@www.wnacg.buzz/users-login.html',
        'https://user@www.wnacg.buzz/users-login.html',
        'https://:pass@www.wnacg.buzz/users-login.html',
        'https://www.wnacg.buzz:8443/users-login.html',
      ];

      for (final raw in blockedTopLevel) {
        final uri = Uri.parse(raw);
        expect(
          LoginWebViewPolicy.isSameHttpsOrigin(_origin, uri),
          isFalse,
          reason: 'Expected isSameHttpsOrigin=false for $raw',
        );
        expect(
          LoginWebViewPolicy.evaluateTopLevelNavigation(
            origin: _origin,
            target: uri,
          ),
          WebViewRequestDecision.blockCrossOriginTopLevel,
          reason: 'Expected blockCrossOriginTopLevel for $raw',
        );
        expect(
          LoginWebViewPolicy.evaluateLoginPageScope(
            origin: _origin,
            target: uri,
          ),
          LoginPageNavigationScope.blockedBySecurityPolicy,
        );
        expect(
          LoginWebViewPolicy.evaluateSubresource(origin: _origin, target: uri),
          WebViewRequestDecision.blockUnapprovedThirdParty,
        );
        expect(
          LoginWebViewPolicy.interceptRequest(
            origin: _origin,
            target: uri,
            isForMainFrame: true,
          )?.statusCode,
          403,
        );
      }

      // Cookie query builder must exclude credentialed or wrong-port currentUrl.
      final queryUrls = LoginWebViewPolicy.buildOriginCookieQueryUrls(
        origin: _origin,
        currentUrl: Uri.parse('https://u:p@www.wnacg.buzz/users.html'),
      );
      expect(queryUrls.any((u) => u.contains('@')), isFalse);
    });

    test(
        'rejects non-443 ports, credentials, and path traversal on verification hosts',
        () {
      const blockedVerificationUrls = <String>[
        'https://geetest.com:8443/x.js',
        'https://static.geetest.com:444/v4/gt4.js',
        'https://challenges.cloudflare.com:8443/turnstile/v0/api.js',
        'https://www.google.com:8443/recaptcha/api.js',
        'https://g.alicdn.com:8443/awsc/awsc.js',
        'https://user:pass@geetest.com/x.js',
        'https://user@challenges.cloudflare.com/turnstile/v0/api.js',
        'https://:pass@geetest.com/x.js',
        'https://u:p@www.google.com/recaptcha/api.js',
        'https://www.google.com/recaptcha/../search?q=1',
        'https://www.google.com/recaptcha/a/../../search',
        'https://www.google.com/recaptcha/%2e%2e/search',
        'https://www.google.com/recaptcha/..%2fsearch',
        'https://www.google.com/recaptcha/..;/search',
        'https://www.gstatic.com/recaptcha/../other.js',
        'https://g.alicdn.com/awsc/../evil.js',
        'https://o.alicdn.com/security/%2e%2e/evil.js',
      ];

      for (final raw in blockedVerificationUrls) {
        final uri = Uri.parse(raw);
        expect(
          LoginWebViewPolicy.evaluateSubresource(origin: _origin, target: uri),
          WebViewRequestDecision.blockUnapprovedThirdParty,
          reason: 'Expected blockUnapprovedThirdParty for subresource $raw',
        );
        expect(
          LoginWebViewPolicy.evaluateSubframeNavigation(
            origin: _origin,
            target: uri,
          ),
          WebViewRequestDecision.blockUnapprovedThirdParty,
          reason: 'Expected blockUnapprovedThirdParty for subframe $raw',
        );
        expect(
          LoginWebViewPolicy.interceptSubresourceRequest(
            origin: _origin,
            target: uri,
          )?.statusCode,
          403,
          reason: 'Expected 403 for $raw',
        );
      }

      // Ad-path traversal on same-origin is still detected as ad/tracker.
      for (final raw in const <String>[
        '$_originStr/a/../analytics.js',
        '$_originStr/foo/../pagead/ad.js',
      ]) {
        expect(
          LoginWebViewPolicy.evaluateSubresource(
            origin: _origin,
            target: Uri.parse(raw),
          ),
          WebViewRequestDecision.blockAdOrTracker,
          reason: 'Expected blockAdOrTracker for $raw',
        );
      }

      // Valid standard-443 verification and same-origin URLs continue passing.
      for (final raw in const <String>[
        'https://www.wnacg.buzz:443/users-login.html',
        'https://geetest.com:443/x.js',
        'https://static.geetest.com/v4/gt4.js',
        'https://challenges.cloudflare.com/turnstile/v0/api.js',
        'https://www.google.com/recaptcha/api.js',
        'https://www.google.com/recaptcha/./api.js',
        'https://www.gstatic.com/recaptcha/releases/v1/recaptcha.js',
        'https://g.alicdn.com/AWSC/AWSC/awsc.js',
      ]) {
        expect(
          LoginWebViewPolicy.evaluateSubresource(
            origin: _origin,
            target: Uri.parse(raw),
          ),
          WebViewRequestDecision.allow,
          reason: 'Expected allow for legitimate verification/same-origin $raw',
        );
      }
    });
  });

  group('W1: Conservative Apple WKContentRuleList static & rule-order checks',
      () {
    test('avoids WebKit-unsupported regex syntax and unless-domain misuse', () {
      final blockers = LoginWebViewPolicy.buildIosMacOsContentBlockers();
      expect(blockers, isNotEmpty);

      for (final blocker in blockers) {
        final triggerMap = blocker.trigger.toMap();
        final urlFilter = triggerMap['url-filter'] as String;
        expect(
          urlFilter.codeUnits.every((c) => c >= 0x20 && c <= 0x7E),
          isTrue,
          reason: 'url-filter must be ASCII: $urlFilter',
        );
        expect(
          urlFilter.contains('|'),
          isFalse,
          reason: 'WKContentRuleList forbids "|" alternation: $urlFilter',
        );
        expect(
          urlFilter.contains('(?:') ||
              urlFilter.contains('(?=') ||
              urlFilter.contains('(?!'),
          isFalse,
          reason: 'WKContentRuleList forbids non-capturing/lookaround: $urlFilter',
        );
        expect(
          RegExp(r'\\[dwsbDWSB]').hasMatch(urlFilter),
          isFalse,
          reason: 'WKContentRuleList forbids shorthand escapes: $urlFilter',
        );
        expect(
          blocker.trigger.unlessDomain,
          isEmpty,
          reason:
              'unless-domain matches top-level document host and must not be used for third-party allowlisting',
        );
        expect(
          blocker.trigger.ifDomain.isNotEmpty &&
              blocker.trigger.unlessDomain.isNotEmpty,
          isFalse,
        );
      }

      // Under iOS/macOS target platform, verify real enum serialization to JSON.
      for (final platform in const <TargetPlatform>[
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final nativeBlockers = LoginWebViewPolicy.buildIosMacOsContentBlockers();
        final encoded = jsonEncode(
          nativeBlockers.map((b) => b.toMap()).toList(),
        );
        final decoded = jsonDecode(encoded) as List<dynamic>;
        expect(decoded.length, nativeBlockers.length);
        expect(
          decoded.any(
            (r) =>
                (r as Map<String, dynamic>)['action']['type'] ==
                'ignore-previous-rules',
          ),
          isTrue,
        );
        debugDefaultTargetPlatformOverride = null;
      }
    });

    test(
        'simulated WKContentRuleList order allows verification hosts and blocks ads, ports, and credentials',
        () {
      final blockers = LoginWebViewPolicy.buildIosMacOsContentBlockers();

      for (final allowedUrl in const <String>[
        'https://www.wnacg.buzz/statics/js/slider-captcha.js',
        'https://challenges.cloudflare.com/turnstile/v0/api.js',
        'https://static.geetest.com/v4/gt4.js',
        'https://geetest.com/get.php',
        'https://www.google.com/recaptcha/api.js',
        'https://www.gstatic.com/recaptcha/releases/v1/recaptcha.js',
        'https://g.alicdn.com/AWSC/AWSC/awsc.js',
      ]) {
        expect(
          _simulateWebKitContentBlockerBlocks(
            blockers: blockers,
            documentHost: 'www.wnacg.buzz',
            resourceUrl: allowedUrl,
          ),
          isFalse,
          reason: 'Expected WKContentRuleList to allow $allowedUrl',
        );
      }

      for (final blockedUrl in const <String>[
        'https://static.adxadserv.com/js/adbld.js',
        'https://mc.yandex.ru/watch/123456',
        'https://www.yeyuai.me/promo.js',
        'https://l.erodatalabs.com/click',
        'https://a.tp-lp5.org/banner.js',
        'https://unknown-thirdparty.example/widget.js',
        'https://www.google.com/search?q=test',
        'https://www.google.com/pagead/conversion.js',
        'https://www.google.com/recaptcha/pagead/evil.js',
        'https://www.wnacg.buzz/analytics.js',
        'https://www.wnacg.buzz/gtag/js?id=G-123',
        'http://www.wnacg.buzz/statics/js/slider-captcha.js',
        'http://geetest.com/x.js',
        'https://geetest.com:8443/x.js',
        'https://user:pass@geetest.com/x.js',
        'https://geetest.com.evil.example/x.js',
      ]) {
        expect(
          _simulateWebKitContentBlockerBlocks(
            blockers: blockers,
            documentHost: 'www.wnacg.buzz',
            resourceUrl: blockedUrl,
          ),
          isTrue,
          reason: 'Expected WKContentRuleList to block $blockedUrl',
        );
      }
    });
  });

  group('Android wiring & dark/narrow UI verification', () {
    final fakeCookieManager = _LabFakeCookieManager(
      const PlatformCookieManagerCreationParams(),
    );
    late _LabFakeInAppWebViewPlatform fakePlatform;
    late InAppWebViewController fakeController;
    InAppWebViewPlatform? previousPlatform;

    setUp(() {
      previousPlatform = InAppWebViewPlatform.instance;
      fakePlatform = _LabFakeInAppWebViewPlatform(fakeCookieManager);
      InAppWebViewPlatform.instance = fakePlatform;
      fakeController = InAppWebViewController.fromPlatform(
        platform: _LabFakeWebViewController(
          const PlatformInAppWebViewControllerCreationParams(id: 99),
        ),
      );
    });

    tearDown(() {
      if (previousPlatform != null) {
        InAppWebViewPlatform.instance = previousPlatform;
      }
    });

    testWidgets(
        'Android wiring blocks W2/W3 bypasses in dark narrow viewport without layout overflow',
        (WidgetTester tester) async {
      final errors = <FlutterErrorDetails>[];
      final oldOnError = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = oldOnError);

      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: const SiteLoginScreen(
            operatingSystemOverride: 'android',
            hostOverride: _originStr,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final params = fakePlatform.created.single;
      final override = params.shouldOverrideUrlLoading!;
      final intercept = params.shouldInterceptRequest!;

      // W2 blocked on Android navigation & main-frame interception.
      expect(
        await override(
          fakeController,
          NavigationAction(
            request: URLRequest(
              url: WebUri('$_originStr/users-fav_del-aid-99.html?__cf_chl=1'),
            ),
            isForMainFrame: true,
          ),
        ),
        NavigationActionPolicy.CANCEL,
      );
      expect(
        (await intercept(
          fakeController,
          WebResourceRequest(
            url: WebUri('$_originStr/photos-index-aid-123.html?__cf_chl=1'),
            method: 'GET',
            isForMainFrame: true,
          ),
        ))
            ?.statusCode,
        403,
      );
      await tester.pump();
      expect(find.textContaining('已拦截网页浏览'), findsOneWidget);

      // W3 blocked on Android top-level credentials & verification port/traversal.
      expect(
        await override(
          fakeController,
          NavigationAction(
            request: URLRequest(
              url: WebUri('https://u:p@www.wnacg.buzz/users-login.html'),
            ),
            isForMainFrame: true,
          ),
        ),
        NavigationActionPolicy.CANCEL,
      );
      expect(
        (await intercept(
          fakeController,
          WebResourceRequest(
            url: WebUri('https://geetest.com:8443/x.js'),
            method: 'GET',
            isForMainFrame: false,
          ),
        ))
            ?.statusCode,
        403,
      );
      expect(
        (await intercept(
          fakeController,
          WebResourceRequest(
            url: WebUri('https://www.google.com/recaptcha/../search'),
            method: 'GET',
            isForMainFrame: false,
          ),
        ))
            ?.statusCode,
        403,
      );
      await tester.pump();
      expect(find.textContaining('已拦截跨站、弹窗或非 HTTPS 跳转'), findsOneWidget);

      // Normal Android login & verification requests remain unaffected.
      expect(
        await override(
          fakeController,
          NavigationAction(
            request: URLRequest(
              url: WebUri('$_originStr/index.php?ctl=slider&act=get'),
            ),
            isForMainFrame: true,
          ),
        ),
        NavigationActionPolicy.ALLOW,
      );
      expect(
        await intercept(
          fakeController,
          WebResourceRequest(
            url: WebUri('https://static.geetest.com/v4/gt4.js'),
            method: 'GET',
            isForMainFrame: false,
          ),
        ),
        isNull,
      );

      expect(
        errors,
        isEmpty,
        reason: 'Unexpected dark/narrow layout errors: $errors',
      );
    });
  });
}
