import 'dart:async' show unawaited;
import 'dart:collection' show UnmodifiableListView;
import 'dart:convert' show jsonDecode, jsonEncode, utf8;
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/configs/host.dart';
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/screens/components/official_webview_scaffold.dart';

/// Pure-Dart navigation, popup, external-scheme, and subresource policy for
/// [SiteLoginScreen]. Kept free of platform channels for direct unit testing.
enum WebViewRequestDecision {
  allow,
  blockNonHttpsOrExternalScheme,
  blockCrossOriginTopLevel,
  blockAdOrTracker,
  blockUnapprovedThirdParty,
  blockPopup,
}

enum LoginWebViewSubresourceProtection {
  dartRequestInterception,
  contentBlockers,
  navigationAndPopupOnly,
  unsupported,
}

/// Top-level navigation classification for [SiteLoginScreen].
///
/// Login/challenge pages and same-origin post-login landing pages are allowed
/// so the site's login redirect closed-loop finishes setting cookies, while
/// general browsing pages remain blocked.
enum LoginPageNavigationScope {
  loginFlow,
  postLoginLanding,
  disallowedBrowsing,
  blockedBySecurityPolicy,
}

class _FallbackContentBlockerActionType implements ContentBlockerActionType {
  final String _value;

  const _FallbackContentBlockerActionType(this._value);

  @override
  String toValue() => _value;

  @override
  String toNativeValue() => _value;

  @override
  int get hashCode => _value.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other == _value ||
      (other is ContentBlockerActionType && other.toValue() == _value);

  @override
  String toString() => _value;
}

class LoginWebViewPolicy {
  LoginWebViewPolicy._();

  static const String platformRestrictionNotice =
      '安全保护说明：\n'
      '• 当前分流隔离：登录页面仅限于当前所选分流的加密站点内完成，不跳转到其他网站，也不允许打开普通网页或新窗口。\n'
      '• 广告与弹窗拦截：自动拦截常见广告、统计脚本、第三方跳转和弹窗，仅放行必要的人机验证，但无法拦截页面本身内嵌的推广内容。\n'
      '• 登录信息隔离：仅在您主动点击完成后读取并保存当前分流的登录状态，不同分流之间互不共享，也不会清空其他分流的缓存；Linux 暂不支持内置登录页。';

  static const String blockedSubresourceReasonPhrase = 'Forbidden';
  static const String blockedSubresourceBodyText = 'Blocked';
  static const Map<String, String> blockedSubresourceHeaders = <String, String>{
    'Content-Type': 'text/plain; charset=utf-8',
    'Cache-Control': 'no-store',
  };

  static String? interceptionScopeNoticeFor(String operatingSystem) {
    switch (subresourceProtectionFor(operatingSystem)) {
      case LoginWebViewSubresourceProtection.dartRequestInterception:
        return '当前设备已开启同源限制、弹窗与广告拦截，仅放行必要验证，并仅保存当前分流的登录状态。';
      case LoginWebViewSubresourceProtection.contentBlockers:
        return '当前设备已开启同源限制、弹窗与内容过滤，仅放行必要验证，并仅保存当前分流的登录状态。';
      case LoginWebViewSubresourceProtection.navigationAndPopupOnly:
      case LoginWebViewSubresourceProtection.unsupported:
        return null;
    }
  }

  static bool isSupportedOperatingSystem(String operatingSystem) =>
      subresourceProtectionFor(operatingSystem) !=
      LoginWebViewSubresourceProtection.unsupported;

  static LoginWebViewSubresourceProtection subresourceProtectionFor(
    String operatingSystem,
  ) {
    switch (operatingSystem.trim().toLowerCase()) {
      case 'android':
      case 'windows':
        return LoginWebViewSubresourceProtection.dartRequestInterception;
      case 'ios':
      case 'macos':
        return LoginWebViewSubresourceProtection.contentBlockers;
      default:
        return LoginWebViewSubresourceProtection.unsupported;
    }
  }

  static bool usesDartRequestInterception(String operatingSystem) =>
      subresourceProtectionFor(operatingSystem) ==
      LoginWebViewSubresourceProtection.dartRequestInterception;

  static bool usesContentBlockers(String operatingSystem) =>
      subresourceProtectionFor(operatingSystem) ==
      LoginWebViewSubresourceProtection.contentBlockers;

  static bool supportsSubresourceInterception(String operatingSystem) =>
      usesDartRequestInterception(operatingSystem) ||
      usesContentBlockers(operatingSystem);

  static WebResourceResponse buildBlockedSubresourceResponse() {
    return WebResourceResponse(
      contentType: 'text/plain',
      contentEncoding: 'utf-8',
      statusCode: 403,
      reasonPhrase: blockedSubresourceReasonPhrase,
      headers: Map<String, String>.from(blockedSubresourceHeaders),
      data: Uint8List.fromList(utf8.encode(blockedSubresourceBodyText)),
    );
  }

  /// Android `InAppWebViewSettings.regexToCancelSubFramesLoading` pattern
  /// compiled via Java `Pattern.compile` and matched with `Matcher.matches()`.
  /// Synchronously cancels non-HTTPS and non-`about:blank` subframe navigations
  /// (e.g. `intent:`, `tel:`, `mailto:`, `http:`, `data:`, `file:`) while
  /// allowing `https://` subframes to proceed to `shouldInterceptRequest`.
  static const String androidSubframeCancelUrlRegex =
      r'^(?!(?:[hH][tT][tT][pP][sS]://|[aA][bB][oO][uU][tT]:[bB][lL][aA][nN][kK](?![\s\S])))[\s\S]*$';

  static WebResourceResponse? interceptSubresourceRequest({
    required Uri origin,
    required Uri? target,
  }) {
    final decision = evaluateSubresource(origin: origin, target: target);
    return decision == WebViewRequestDecision.allow
        ? null
        : buildBlockedSubresourceResponse();
  }

  /// Request-level interception for platforms where `WebResourceRequest`
  /// provides an accurate `isForMainFrame` flag (Android API 21+; Windows
  /// WebView2 in `flutter_inappwebview_windows` hardcodes `isForMainFrame=true`
  /// for all requests and therefore keeps using [interceptSubresourceRequest]).
  static WebResourceResponse? interceptRequest({
    required Uri origin,
    required Uri? target,
    required bool isForMainFrame,
    String entryPath = account.verifiedLoginPath,
  }) {
    if (!isForMainFrame) {
      return interceptSubresourceRequest(origin: origin, target: target);
    }
    if (target != null && target.toString().toLowerCase() == 'about:blank') {
      return null;
    }
    final scope = evaluateLoginPageScope(
      origin: origin,
      target: target,
      entryPath: entryPath,
    );
    return (scope == LoginPageNavigationScope.loginFlow ||
            scope == LoginPageNavigationScope.postLoginLanding)
        ? null
        : buildBlockedSubresourceResponse();
  }

  static const List<String> _verificationHostSuffixes = <String>[
    'challenges.cloudflare.com',
    'geetest.com',
    'geetest.cn',
    'hcaptcha.com',
    'recaptcha.net',
    'ssl.captcha.qq.com',
    't.captcha.qq.com',
    'captcha.gtimg.com',
    'turing.captcha.gtimg.com',
    'turing.captcha.qcloud.com',
    'cf.aliyun.com',
    'ynuf.aliapp.org',
  ];

  static const Map<String, List<String>> _pathScopedVerificationHosts =
      <String, List<String>>{
        'www.google.com': <String>['/recaptcha/'],
        'www.gstatic.com': <String>['/recaptcha/'],
        'g.alicdn.com': <String>['/awsc/', '/sd/', '/security/'],
        'o.alicdn.com': <String>['/awsc/', '/sd/', '/security/'],
      };

  static const List<String> _blockedAdAndTrackerDomains = <String>[
    'adxadserv.com',
    'mc.yandex.ru',
    'yeyuai.me',
    'erodatalabs.com',
    'tp-lp5.org',
    'google-analytics.com',
    'googletagmanager.com',
    'googlesyndication.com',
    'doubleclick.net',
    'googleadservices.com',
    'adservice.google.com',
    'analytics.google.com',
    'hm.baidu.com',
    'pos.baidu.com',
    'cpro.baidu.com',
    'eclick.baidu.com',
    'cnzz.com',
    'umeng.com',
    '51.la',
    'clarity.ms',
    'hotjar.com',
    'mixpanel.com',
    'segment.io',
    'amplitude.com',
    'sentry.io',
    'connect.facebook.net',
    'pixel.facebook.com',
    'ads-twitter.com',
    'analytics.tiktok.com',
    'exoclick.com',
    'exosrv.com',
    'juicyads.com',
    'trafficjunky.com',
    'trafficjunky.net',
    'trafficfactory.biz',
    'popads.net',
    'popcash.net',
    'propellerads.com',
    'adsterra.com',
    'a-ads.com',
    'hilltopads.net',
    'clickadu.com',
    'ero-advertising.com',
    'tsyndicate.com',
    'realsrv.com',
    'magsrv.com',
    'adskeeper.co.uk',
    'mgid.com',
  ];

  static final RegExp _blockedAdPathRegExp = RegExp(
    r'(^|/)(?:pagead|gtag/js|gtm\.js|analytics\.js|ga\.js|ads/track|adserver)(?:/|$|\?)',
    caseSensitive: false,
  );

  static final RegExp _loginFlowPathRegExp = RegExp(
    r'^/(?:'
    r'users-(?:login|dologin|reg|register|forget|reset|find|pwd|pass|getpass|auth|verify|check|captcha|seccode|vcode|activate|confirm|2fa|mfa|otp|oauth|sso)[a-z0-9_.-]*$'
    r'|(?:login|signin|sign-in|register|signup|sign-up|captcha|seccode|vcode|verify|challenge|turnstile)(?:[._-][a-z0-9_.-]*)?/?$'
    r'|(?:auth|oauth|sso|cdn-cgi)(?:/|$)'
    r')',
    caseSensitive: false,
  );

  static final RegExp _postLoginLandingPathRegExp = RegExp(
    r'^/(?:$|index(?:\.(?:html?|php))?$|home(?:\.html?)?$|users?(?:\.html?)?/?$|users-(?:index|center|profile)(?:\.html?)?$|users-users_fav(?:[._-][a-z0-9_.-]*)?$)',
    caseSensitive: false,
  );

  static final RegExp _encodedPathControlRegExp = RegExp(
    r'\\|%2f|%5c|%00',
    caseSensitive: false,
  );

  static final RegExp _encodedDotSegmentRegExp = RegExp(
    r'(?:^|/)(?:%2e|\.%2e|%2e\.|%2e%2e|(?:\.|%2e){1,2};[^/]*)(?:/|$)',
    caseSensitive: false,
  );

  static final RegExp _cfChallengeParamKeyRegExp = RegExp(
    r'^__cf_chl(?:_[a-z0-9_]+)?$',
    caseSensitive: false,
  );

  static const Set<String> _frontControllerQueryKeys = <String>{
    'ctl',
    'm',
    'c',
    'module',
    'controller',
  };

  static const Set<String> _landingControllerQueryKeys = <String>{
    'ctl',
    'm',
    'module',
    'controller',
  };

  static const Set<String> _actionQueryKeys = <String>{
    'a',
    'act',
    'action',
    'do',
    'op',
  };

  static const Set<String> _allowedLoginControllers = <String>{
    'users',
    'user',
    'login',
    'auth',
    'oauth',
    'sso',
    'captcha',
    'seccode',
    'verify',
    'challenge',
  };

  static const Set<String> _allowedLoginActions = <String>{
    'login',
    'dologin',
    'check_login',
    'reg',
    'register',
    'forget',
    'reset',
    'captcha',
    'verify',
    'seccode',
    'slider',
    'auth',
    'challenge',
    '2fa',
    'mfa',
    'otp',
  };

  static const Set<String> _allowedSliderActions = <String>{
    'get',
    'check',
    'verify',
    'init',
    'bg',
    'captcha',
    'slider',
    'show',
    'reload',
  };

  static const List<String> _iosMacOsBlockedAdPathPatterns = <String>[
    r'^https?://.*/pagead/',
    r'^https?://.*/gtag/js',
    r'^https?://.*/gtm\.js',
    r'^https?://.*/analytics\.js',
    r'^https?://.*/ga\.js',
    r'^https?://.*/ads/track',
    r'^https?://.*/adserver',
  ];

  static Uri? tryNormalizeOrigin(String rawHost) {
    try {
      return Uri.parse(account.normalizeHttpsOrigin(rawHost));
    } catch (_) {
      return null;
    }
  }

  static bool _hasUserInfo(Uri uri) =>
      uri.userInfo.isNotEmpty || uri.authority.contains('@');

  static bool isSameHttpsOrigin(Uri origin, Uri target) {
    if (origin.scheme.toLowerCase() != 'https' ||
        target.scheme.toLowerCase() != 'https') {
      return false;
    }
    if (origin.host.isEmpty || target.host.isEmpty) {
      return false;
    }
    if (_hasUserInfo(origin) || _hasUserInfo(target)) {
      return false;
    }
    if (origin.host.toLowerCase() != target.host.toLowerCase()) {
      return false;
    }
    return (origin.hasPort ? origin.port : 443) ==
        (target.hasPort ? target.port : 443);
  }

  static WebViewRequestDecision evaluateTopLevelNavigation({
    required Uri origin,
    required Uri? target,
  }) {
    if (target == null || target.scheme.toLowerCase() != 'https') {
      return WebViewRequestDecision.blockNonHttpsOrExternalScheme;
    }
    if (!isSameHttpsOrigin(origin, target)) {
      return WebViewRequestDecision.blockCrossOriginTopLevel;
    }
    if (_isBlockedAdOrTrackerUrl(target)) {
      return WebViewRequestDecision.blockAdOrTracker;
    }
    return WebViewRequestDecision.allow;
  }

  static LoginPageNavigationScope evaluateLoginPageScope({
    required Uri origin,
    required Uri? target,
    String entryPath = account.verifiedLoginPath,
  }) {
    final decision = evaluateTopLevelNavigation(origin: origin, target: target);
    if (decision != WebViewRequestDecision.allow || target == null) {
      return LoginPageNavigationScope.blockedBySecurityPolicy;
    }

    final normalizedPath = _canonicalizeUriPath(target);
    if (normalizedPath == null) {
      return LoginPageNavigationScope.disallowedBrowsing;
    }
    final normalizedEntryPath = _normalizeScopePath(entryPath);

    if ((normalizedEntryPath != null &&
            normalizedEntryPath != '/' &&
            normalizedPath == normalizedEntryPath) ||
        _loginFlowPathRegExp.hasMatch(normalizedPath)) {
      return LoginPageNavigationScope.loginFlow;
    }

    final queryEntries = _parseQueryParams(target.query);
    final hasCfChallengeParam = queryEntries.any(
      (entry) => _cfChallengeParamKeyRegExp.hasMatch(entry.key),
    );

    if (normalizedPath == '/' || normalizedPath == '/index.php') {
      return _classifyFrontControllerQuery(
        queryEntries: queryEntries,
        hasCfChallengeParam: hasCfChallengeParam,
      );
    }

    if (_postLoginLandingPathRegExp.hasMatch(normalizedPath)) {
      if (_hasDisallowedLandingRoutingQuery(queryEntries)) {
        return LoginPageNavigationScope.disallowedBrowsing;
      }
      return hasCfChallengeParam
          ? LoginPageNavigationScope.loginFlow
          : LoginPageNavigationScope.postLoginLanding;
    }

    return LoginPageNavigationScope.disallowedBrowsing;
  }

  static LoginPageNavigationScope _classifyFrontControllerQuery({
    required List<MapEntry<String, String>> queryEntries,
    required bool hasCfChallengeParam,
  }) {
    final controllerValues = <String>[];
    final actionValues = <String>[];
    for (final entry in queryEntries) {
      if (_frontControllerQueryKeys.contains(entry.key)) {
        controllerValues.add(entry.value);
      } else if (_actionQueryKeys.contains(entry.key)) {
        actionValues.add(entry.value);
      }
    }

    if (controllerValues.isEmpty && actionValues.isEmpty) {
      return hasCfChallengeParam
          ? LoginPageNavigationScope.loginFlow
          : LoginPageNavigationScope.postLoginLanding;
    }

    if (controllerValues.contains('slider')) {
      final allSliderControllers = controllerValues.every(
        (value) => value == 'slider',
      );
      final allSliderActions = actionValues.every(
        _allowedSliderActions.contains,
      );
      return (allSliderControllers && allSliderActions)
          ? LoginPageNavigationScope.loginFlow
          : LoginPageNavigationScope.disallowedBrowsing;
    }

    final allLoginControllers = controllerValues.every(
      _allowedLoginControllers.contains,
    );
    final allLoginActions =
        actionValues.isNotEmpty &&
        actionValues.every(_allowedLoginActions.contains);
    return (allLoginControllers && allLoginActions)
        ? LoginPageNavigationScope.loginFlow
        : LoginPageNavigationScope.disallowedBrowsing;
  }

  static bool _hasDisallowedLandingRoutingQuery(
    List<MapEntry<String, String>> queryEntries,
  ) {
    final controllerValues = <String>[];
    final actionValues = <String>[];
    for (final entry in queryEntries) {
      if (_landingControllerQueryKeys.contains(entry.key)) {
        controllerValues.add(entry.value);
      } else if (_actionQueryKeys.contains(entry.key)) {
        actionValues.add(entry.value);
      }
    }
    if (controllerValues.isEmpty && actionValues.isEmpty) {
      return false;
    }
    if (controllerValues.contains('slider')) {
      return !(controllerValues.every((value) => value == 'slider') &&
          actionValues.every(_allowedSliderActions.contains));
    }
    return !(controllerValues.every(_allowedLoginControllers.contains) &&
        actionValues.isNotEmpty &&
        actionValues.every(_allowedLoginActions.contains));
  }

  static List<MapEntry<String, String>> _parseQueryParams(String rawQuery) {
    if (rawQuery.isEmpty) return const <MapEntry<String, String>>[];
    final entries = <MapEntry<String, String>>[];
    for (final part in rawQuery.split('&')) {
      if (part.isEmpty) continue;
      final eq = part.indexOf('=');
      final rawKey = eq >= 0 ? part.substring(0, eq) : part;
      final rawValue = eq >= 0 ? part.substring(eq + 1) : '';
      entries.add(
        MapEntry<String, String>(
          _decodeQueryToken(rawKey),
          _decodeQueryToken(rawValue),
        ),
      );
    }
    return entries;
  }

  static String _decodeQueryToken(String raw) {
    try {
      return Uri.decodeQueryComponent(raw).trim().toLowerCase();
    } catch (_) {
      return raw.trim().toLowerCase();
    }
  }

  static String? _canonicalizeUriPath(Uri uri) {
    final rawPath = uri.path.trim();
    if (rawPath.isEmpty) return '/';
    if (_encodedPathControlRegExp.hasMatch(rawPath) ||
        _encodedDotSegmentRegExp.hasMatch(rawPath)) {
      return null;
    }
    final normalized = uri.normalizePath().path.trim().toLowerCase();
    if (normalized.isEmpty) return '/';
    if (_encodedPathControlRegExp.hasMatch(normalized) ||
        _encodedDotSegmentRegExp.hasMatch(normalized)) {
      return null;
    }
    return normalized.startsWith('/') ? normalized : '/$normalized';
  }

  static String? _normalizeScopePath(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return '/';
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null) return null;
    return _canonicalizeUriPath(parsed);
  }

  static WebViewRequestDecision evaluateSubframeNavigation({
    required Uri origin,
    required Uri? target,
  }) {
    if (target == null) {
      return WebViewRequestDecision.blockNonHttpsOrExternalScheme;
    }
    if (target.toString().toLowerCase() == 'about:blank') {
      return WebViewRequestDecision.allow;
    }
    return _evaluateHttpsSubtarget(origin: origin, target: target);
  }

  static WebViewRequestDecision evaluateSubresource({
    required Uri origin,
    required Uri? target,
  }) {
    if (target == null) {
      return WebViewRequestDecision.blockNonHttpsOrExternalScheme;
    }
    if (target.scheme.toLowerCase() == 'data') {
      return target.toString().toLowerCase().startsWith('data:image/')
          ? WebViewRequestDecision.allow
          : WebViewRequestDecision.blockNonHttpsOrExternalScheme;
    }
    return _evaluateHttpsSubtarget(origin: origin, target: target);
  }

  static WebViewRequestDecision _evaluateHttpsSubtarget({
    required Uri origin,
    required Uri target,
  }) {
    if (target.scheme.toLowerCase() != 'https') {
      return WebViewRequestDecision.blockNonHttpsOrExternalScheme;
    }
    if (_isBlockedAdOrTrackerUrl(target)) {
      return WebViewRequestDecision.blockAdOrTracker;
    }
    if (isSameHttpsOrigin(origin, target) ||
        _isAllowedVerificationUrl(target)) {
      return WebViewRequestDecision.allow;
    }
    return WebViewRequestDecision.blockUnapprovedThirdParty;
  }

  static WebViewRequestDecision evaluatePopupWindow({
    required Uri origin,
    required Uri? target,
  }) => WebViewRequestDecision.blockPopup;

  static String _escapeContentBlockerLiteral(String value) {
    final buffer = StringBuffer();
    for (var i = 0; i < value.length; i++) {
      final ch = value[i];
      if (ch == r'\' ||
          ch == '.' ||
          ch == '+' ||
          ch == '*' ||
          ch == '?' ||
          ch == '^' ||
          ch == r'$' ||
          ch == '(' ||
          ch == ')' ||
          ch == '[' ||
          ch == ']' ||
          ch == '{' ||
          ch == '}' ||
          ch == '|') {
        buffer.write(r'\');
      }
      buffer.write(ch);
    }
    return buffer.toString();
  }

  static ContentBlockerActionType _iosMacOsIgnorePreviousRulesActionType() {
    if (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS) {
      return ContentBlockerActionType.IGNORE_PREVIOUS_RULES;
    }
    return const _FallbackContentBlockerActionType('ignore-previous-rules');
  }

  /// Conservative WebKit `WKContentRuleList` ruleset for iOS / macOS:
  /// 1. Default-deny third-party subresources.
  /// 2. Allowlist verified HTTPS-443 login verification hosts/paths via
  ///    `ignore-previous-rules` (matching the resource URL via `url-filter`,
  ///    never `unless-domain` which matches the top-level document domain).
  /// 3. Block `http://`, ad/tracker subresource URLs (plus document-level
  ///    `if-domain` defense-in-depth), and split ad path rules without
  ///    WebKit-unsupported `|` alternation.
  static List<ContentBlocker> buildIosMacOsContentBlockers() {
    final ignorePreviousRules = _iosMacOsIgnorePreviousRulesActionType();
    final blockers = <ContentBlocker>[
      ContentBlocker(
        trigger: ContentBlockerTrigger(
          urlFilter: '.*',
          loadType: [ContentBlockerTriggerLoadType.THIRD_PARTY],
        ),
        action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
      ),
    ];

    for (final domain in _verificationHostSuffixes) {
      final escaped = _escapeContentBlockerLiteral(domain);
      blockers.add(
        ContentBlocker(
          trigger: ContentBlockerTrigger(
            urlFilter: '^https://$escaped/',
            loadType: [ContentBlockerTriggerLoadType.THIRD_PARTY],
          ),
          action: ContentBlockerAction(type: ignorePreviousRules),
        ),
      );
      blockers.add(
        ContentBlocker(
          trigger: ContentBlockerTrigger(
            urlFilter: '^https://[a-z0-9.-]+\\.$escaped/',
            loadType: [ContentBlockerTriggerLoadType.THIRD_PARTY],
          ),
          action: ContentBlockerAction(type: ignorePreviousRules),
        ),
      );
    }
    for (final entry in _pathScopedVerificationHosts.entries) {
      final escapedHost = _escapeContentBlockerLiteral(entry.key);
      for (final prefix in entry.value) {
        final escapedPrefix = _escapeContentBlockerLiteral(prefix);
        blockers.add(
          ContentBlocker(
            trigger: ContentBlockerTrigger(
              urlFilter: '^https://$escapedHost$escapedPrefix',
              loadType: [ContentBlockerTriggerLoadType.THIRD_PARTY],
            ),
            action: ContentBlockerAction(type: ignorePreviousRules),
          ),
        );
      }
    }

    blockers.add(
      ContentBlocker(
        trigger: ContentBlockerTrigger(urlFilter: '^http://'),
        action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
      ),
    );
    for (final domain in _blockedAdAndTrackerDomains) {
      final escaped = _escapeContentBlockerLiteral(domain);
      blockers.add(
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '^https?://$escaped/'),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
      );
      blockers.add(
        ContentBlocker(
          trigger: ContentBlockerTrigger(
            urlFilter: '^https?://[a-z0-9.-]+\\.$escaped/',
          ),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
      );
    }
    blockers.add(
      ContentBlocker(
        trigger: ContentBlockerTrigger(
          urlFilter: '.*',
          ifDomain: _blockedAdAndTrackerDomains.map((d) => '*$d').toList(),
        ),
        action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
      ),
    );
    for (final pattern in _iosMacOsBlockedAdPathPatterns) {
      blockers.add(
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: pattern),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
      );
    }

    return blockers;
  }

  /// Deduplicated same-origin HTTPS URLs queried when collecting session
  /// cookies across root, `/users*` routes, `/users/` subpath (RFC 6265 path
  /// boundary for Android `CookieManager` & Windows CDP), and `currentUrl`.
  static List<String> buildOriginCookieQueryUrls({
    required Uri origin,
    Uri? currentUrl,
    String entryPath = account.verifiedLoginPath,
  }) {
    final normalizedOrigin = origin.replace(
      path: '',
      query: null,
      fragment: null,
    );
    final urls = <String>[];
    final seen = <String>{};

    void addCandidate(Uri? candidate) {
      if (candidate == null ||
          !isSameHttpsOrigin(normalizedOrigin, candidate)) {
        return;
      }
      final text = candidate.removeFragment().toString();
      if (seen.add(text)) urls.add(text);
    }

    addCandidate(normalizedOrigin.replace(path: '/'));
    final trimmedEntry = entryPath.trim();
    if (trimmedEntry.isNotEmpty) {
      final path = trimmedEntry.startsWith('/')
          ? trimmedEntry
          : '/$trimmedEntry';
      addCandidate(normalizedOrigin.resolve(path));
    }
    addCandidate(normalizedOrigin.resolve(account.verifiedLoginPath));
    addCandidate(normalizedOrigin.resolve(account.verifiedUserCenterPath));
    addCandidate(normalizedOrigin.resolve(account.verifiedFavoritesPath));
    addCandidate(normalizedOrigin.resolve('/users/'));
    addCandidate(currentUrl);
    return urls;
  }

  static List<Cookie> parseDevToolsCookies(Object? rawResult) {
    Object? decoded = rawResult;
    if (decoded is String) {
      final trimmed = decoded.trim();
      if (trimmed.isEmpty) return const <Cookie>[];
      try {
        decoded = jsonDecode(trimmed);
      } catch (_) {
        return const <Cookie>[];
      }
    }
    if (decoded is! Map || decoded['cookies'] is! List) {
      return const <Cookie>[];
    }

    final cookies = <Cookie>[];
    for (final item in decoded['cookies'] as List) {
      if (item is! Map) continue;
      final name = item['name']?.toString().trim() ?? '';
      final value = item['value']?.toString() ?? '';
      if (name.isEmpty || value.trim().isEmpty) continue;
      final rawExpires = item['expires'];
      cookies.add(
        Cookie(
          name: name,
          value: value,
          domain: item['domain']?.toString(),
          path: item['path']?.toString(),
          expiresDate: rawExpires is num ? rawExpires.toInt() : null,
          isHttpOnly: item['httpOnly'] is bool
              ? item['httpOnly'] as bool
              : null,
          isSecure: item['secure'] is bool ? item['secure'] as bool : null,
          isSessionOnly: item['session'] is bool
              ? item['session'] as bool
              : null,
        ),
      );
    }
    return cookies;
  }

  /// Merges per-URL cookie batches (ordered from root `/` to more specific
  /// same-origin paths) into a single sanitized `Cookie` header.
  ///
  /// On Android WebView without `GET_COOKIE_INFO`, `CookieManager.getCookies`
  /// returns `domain == null && path == null` in RFC 6265 most-specific-first
  /// order per URL; reversing each metadata-less batch and skipping already-seen
  /// `(name, value)` pairs preserves subpath/host-only precedence cleanly.
  static String mergeOriginCookieBatches(
    List<List<Cookie>> batches, {
    required Uri origin,
  }) {
    final merged = <Cookie>[];
    final seenUnscopedPairs = <String>{};
    for (final batch in batches) {
      final unscoped = <Cookie>[];
      for (final cookie in batch) {
        final hasScope =
            (cookie.domain?.trim().isNotEmpty ?? false) ||
            (cookie.path?.trim().isNotEmpty ?? false);
        if (hasScope) {
          merged.add(cookie);
        } else {
          unscoped.add(cookie);
        }
      }
      for (final cookie in unscoped.reversed) {
        final name = cookie.name.trim();
        final value = cookie.value?.toString().trim() ?? '';
        if (name.isEmpty || value.isEmpty) continue;
        if (seenUnscopedPairs.add('$name\u0000$value')) {
          merged.add(cookie);
        }
      }
    }
    return filterOriginCookies(merged, origin: origin);
  }

  static String filterOriginCookies(
    List<Cookie> cookies, {
    required Uri origin,
  }) {
    final targetHost = origin.host.toLowerCase();
    final matched = <({Cookie cookie, int specificity, int index})>[];
    for (var i = 0; i < cookies.length; i++) {
      final cookie = cookies[i];
      final name = cookie.name.trim();
      final value = cookie.value?.toString().trim() ?? '';
      if (name.isEmpty || value.isEmpty) continue;
      final domain = cookie.domain?.trim().toLowerCase();
      if (domain != null &&
          domain.isNotEmpty &&
          !_cookieDomainMatchesHost(domain, targetHost)) {
        continue;
      }
      final normalizedDomain = (domain != null && domain.startsWith('.'))
          ? domain.substring(1)
          : (domain ?? '');
      final hostRank =
          (normalizedDomain.isEmpty || normalizedDomain == targetHost)
          ? 10000
          : normalizedDomain.length * 10;
      matched.add((
        cookie: cookie,
        specificity: hostRank + (cookie.path?.trim().length ?? 0),
        index: i,
      ));
    }
    if (matched.isEmpty) return '';
    matched.sort((a, b) {
      final cmp = a.specificity.compareTo(b.specificity);
      return cmp != 0 ? cmp : a.index.compareTo(b.index);
    });
    final rawPairs = matched
        .map(
          (e) => '${e.cookie.name.trim()}=${e.cookie.value.toString().trim()}',
        )
        .join('; ');
    return account.sanitizeCookieHeader(rawPairs);
  }

  static bool _cookieDomainMatchesHost(String cookieDomain, String targetHost) {
    final normalized = cookieDomain.startsWith('.')
        ? cookieDomain.substring(1)
        : cookieDomain;
    return normalized.isNotEmpty &&
        (targetHost == normalized || targetHost.endsWith('.$normalized'));
  }

  static bool _hostMatchesSuffix(String host, String suffix) =>
      host == suffix || host.endsWith('.$suffix');

  static bool _isBlockedAdOrTrackerUrl(Uri uri) {
    final host = uri.host.toLowerCase();
    for (final blocked in _blockedAdAndTrackerDomains) {
      if (_hostMatchesSuffix(host, blocked)) return true;
    }
    if (_blockedAdPathRegExp.hasMatch(uri.path)) return true;
    final normalizedPath = _canonicalizeUriPath(uri);
    return normalizedPath != null &&
        _blockedAdPathRegExp.hasMatch(normalizedPath);
  }

  static bool _isAllowedVerificationUrl(Uri uri) {
    if (uri.scheme.toLowerCase() != 'https') return false;
    final host = uri.host.toLowerCase();
    if (host.isEmpty ||
        host.startsWith('.') ||
        host.endsWith('.') ||
        host.contains('..')) {
      return false;
    }
    if (_hasUserInfo(uri)) return false;
    final port = uri.hasPort ? uri.port : 443;
    if (port != 443) return false;

    for (final suffix in _verificationHostSuffixes) {
      if (_hostMatchesSuffix(host, suffix)) return true;
    }
    final allowedPrefixes = _pathScopedVerificationHosts[host];
    if (allowedPrefixes != null) {
      final normalizedPath = _canonicalizeUriPath(uri);
      if (normalizedPath == null) return false;
      for (final prefix in allowedPrefixes) {
        if (normalizedPath.startsWith(prefix)) return true;
      }
    }
    return false;
  }
}

/// Shared popup-blocking and native-fallback guard for [SiteLoginScreen] and
/// Windows WebView2 integration tests.
class LoginWebViewPopupGuard {
  static const String userScriptGroupName = 'wnacg_popup_guard';
  static const String windowsNavigationGuardGroupName =
      'wnacg_windows_nav_guard';

  static const String popupBlockerScript = r'''
(function () {
  'use strict';
  if (window.__wnacgPopupGuardInstalled) return;
  window.__wnacgPopupGuardInstalled = true;
  var blockedOpen = function () { return null; };
  try {
    Object.defineProperty(window, 'open', {
      value: blockedOpen,
      writable: false,
      configurable: false,
    });
  } catch (_) {
    try { window.open = blockedOpen; } catch (_) {}
  }
  function isNewWindowTarget(t) {
    if (!t) return false;
    var v = String(t).trim().toLowerCase();
    return v !== '' && v !== '_self' && v !== '_parent' && v !== '_top';
  }
  function effectiveTarget(el, submitter) {
    if (submitter && submitter.getAttribute) {
      var ft = submitter.getAttribute('formtarget');
      if (ft && ft.trim()) return ft;
    }
    if (el && el.getAttribute) {
      var t = el.getAttribute('target');
      if (t && t.trim()) return t;
    }
    var base = document.querySelector && document.querySelector('base[target]');
    return base ? (base.getAttribute('target') || '') : '';
  }
  function blockLinkEvent(e) {
    var path = e.composedPath ? e.composedPath() : null;
    var node = (path && path.length > 0) ? path[0] : e.target;
    if (node && node.nodeType !== 1) node = node.parentElement;
    var link = node && node.closest ? node.closest('a[href], area[href]') : null;
    if (!link) return;
    if (isNewWindowTarget(effectiveTarget(link)) ||
        (e.type === 'auxclick' && e.button === 1)) {
      e.preventDefault();
      e.stopImmediatePropagation();
    }
  }
  window.addEventListener('click', blockLinkEvent, true);
  window.addEventListener('auxclick', blockLinkEvent, true);
  window.addEventListener('submit', function (e) {
    var form = e.target;
    if (form && form.tagName === 'FORM' &&
        isNewWindowTarget(effectiveTarget(form, e.submitter))) {
      e.preventDefault();
      e.stopImmediatePropagation();
    }
  }, true);
  if (typeof HTMLElement !== 'undefined' && HTMLElement.prototype) {
    var origClick = HTMLElement.prototype.click;
    if (typeof origClick === 'function') {
      HTMLElement.prototype.click = function () {
        if (this && (this.tagName === 'A' || this.tagName === 'AREA') &&
            isNewWindowTarget(effectiveTarget(this))) return;
        return origClick.apply(this, arguments);
      };
    }
  }
  if (typeof HTMLFormElement !== 'undefined' && HTMLFormElement.prototype) {
    var origSubmit = HTMLFormElement.prototype.submit;
    if (typeof origSubmit === 'function') {
      HTMLFormElement.prototype.submit = function () {
        if (this && isNewWindowTarget(effectiveTarget(this))) return;
        return origSubmit.apply(this, arguments);
      };
    }
  }
})();
''';

  static String _canonicalHttpsOrigin(Uri origin) {
    if (origin.scheme.toLowerCase() != 'https' || origin.host.isEmpty) {
      return '';
    }
    final host = origin.host.toLowerCase();
    final formattedHost = host.contains(':') && !host.startsWith('[')
        ? '[$host]'
        : host;
    final port = origin.hasPort ? origin.port : 443;
    return port == 443
        ? 'https://$formattedHost'
        : 'https://$formattedHost:$port';
  }

  static String buildWindowsTopLevelNavigationGuardScript(Uri origin) {
    final encodedOrigin = jsonEncode(_canonicalHttpsOrigin(origin));
    return '''
(function () {
  'use strict';
  if (window.top !== window.self) return;
  if (window.__wnacgWindowsNavGuardInstalled) return;
  window.__wnacgWindowsNavGuardInstalled = true;
  var allowedOrigin = $encodedOrigin;
  function isAllowedTopLevelUrl(rawUrl) {
    if (!allowedOrigin || rawUrl === null || rawUrl === undefined) return false;
    try {
      var resolved = new URL(String(rawUrl), document.baseURI || window.location.href);
      return resolved.protocol === 'https:' &&
          resolved.origin === allowedOrigin &&
          resolved.username === '' &&
          resolved.password === '';
    } catch (_) {
      return false;
    }
  }
  function resolveFormAction(form, submitter) {
    if (submitter && submitter.getAttribute) {
      var fa = submitter.getAttribute('formaction');
      if (fa !== null && fa.trim() !== '') return fa;
    }
    if (form && form.getAttribute) {
      var a = form.getAttribute('action');
      if (a !== null && a.trim() !== '') return a;
    }
    return document.baseURI || window.location.href || '';
  }
  function guardLinkEvent(e) {
    var path = e.composedPath ? e.composedPath() : null;
    var node = (path && path.length > 0) ? path[0] : e.target;
    if (node && node.nodeType !== 1) node = node.parentElement;
    var link = node && node.closest ? node.closest('a[href], area[href]') : null;
    if (link && !isAllowedTopLevelUrl(link.getAttribute('href'))) {
      e.preventDefault();
      e.stopImmediatePropagation();
    }
  }
  window.addEventListener('click', guardLinkEvent, true);
  window.addEventListener('auxclick', guardLinkEvent, true);
  window.addEventListener('submit', function (e) {
    var path = e.composedPath ? e.composedPath() : null;
    var form = (path && path.length > 0) ? path[0] : e.target;
    if (form && form.tagName && String(form.tagName).toUpperCase() === 'FORM' &&
        !isAllowedTopLevelUrl(resolveFormAction(form, e.submitter))) {
      e.preventDefault();
      e.stopImmediatePropagation();
    }
  }, true);
  if (typeof HTMLElement !== 'undefined' && HTMLElement.prototype) {
    var origClick = HTMLElement.prototype.click;
    if (typeof origClick === 'function') {
      HTMLElement.prototype.click = function () {
        var tag = this && this.tagName ? String(this.tagName).toUpperCase() : '';
        if ((tag === 'A' || tag === 'AREA') && this.hasAttribute &&
            this.hasAttribute('href') && !isAllowedTopLevelUrl(this.getAttribute('href'))) {
          return;
        }
        return origClick.apply(this, arguments);
      };
    }
  }
  if (typeof HTMLFormElement !== 'undefined' && HTMLFormElement.prototype) {
    var origSubmit = HTMLFormElement.prototype.submit;
    if (typeof origSubmit === 'function') {
      HTMLFormElement.prototype.submit = function () {
        if (this && !isAllowedTopLevelUrl(resolveFormAction(this, null))) return;
        return origSubmit.apply(this, arguments);
      };
    }
  }
})();
''';
  }

  static UnmodifiableListView<UserScript> buildInitialUserScripts({
    Uri? origin,
    String? operatingSystem,
  }) {
    final scripts = <UserScript>[
      UserScript(
        groupName: userScriptGroupName,
        source: popupBlockerScript,
        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        forMainFrameOnly: false,
      ),
    ];
    if (origin != null &&
        operatingSystem != null &&
        operatingSystem.trim().toLowerCase() == 'windows') {
      scripts.add(
        UserScript(
          groupName: windowsNavigationGuardGroupName,
          source: buildWindowsTopLevelNavigationGuardScript(origin),
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          forMainFrameOnly: true,
        ),
      );
    }
    return UnmodifiableListView<UserScript>(scripts);
  }

  final Uri origin;
  final Duration fallbackBlockWindow;
  final DateTime Function() _now;
  final Map<String, DateTime> _pendingFallbackBlocks = <String, DateTime>{};

  LoginWebViewPopupGuard({
    required this.origin,
    this.fallbackBlockWindow = const Duration(seconds: 2),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  bool handleCreateWindow(Uri? target) {
    if (LoginWebViewPolicy.evaluatePopupWindow(
          origin: origin,
          target: target,
        ) ==
        WebViewRequestDecision.allow) {
      return true;
    }
    _pruneExpired();
    final key = _normalizeFallbackKey(target);
    if (key != null) {
      _pendingFallbackBlocks[key] = _now().add(fallbackBlockWindow);
    }
    return false;
  }

  bool isBlockedFallback(Uri? target) {
    _pruneExpired();
    final key = _normalizeFallbackKey(target);
    return key != null && _pendingFallbackBlocks.containsKey(key);
  }

  bool _consumeBlockedFallback(Uri? target) {
    _pruneExpired();
    final key = _normalizeFallbackKey(target);
    return key != null && _pendingFallbackBlocks.remove(key) != null;
  }

  NavigationActionPolicy evaluateNavigationAction({
    required Uri? target,
    required bool isForMainFrame,
  }) {
    if (isForMainFrame) {
      if (_consumeBlockedFallback(target)) return NavigationActionPolicy.CANCEL;
      final decision = LoginWebViewPolicy.evaluateTopLevelNavigation(
        origin: origin,
        target: target,
      );
      return decision == WebViewRequestDecision.allow
          ? NavigationActionPolicy.ALLOW
          : NavigationActionPolicy.CANCEL;
    }
    final decision = LoginWebViewPolicy.evaluateSubframeNavigation(
      origin: origin,
      target: target,
    );
    return decision == WebViewRequestDecision.allow
        ? NavigationActionPolicy.ALLOW
        : NavigationActionPolicy.CANCEL;
  }

  void _pruneExpired() {
    final now = _now();
    _pendingFallbackBlocks.removeWhere((_, expiry) => !expiry.isAfter(now));
  }

  static String? _normalizeFallbackKey(Uri? uri) {
    if (uri == null) return null;
    final normalized = uri.removeFragment();
    final scheme = normalized.scheme.toLowerCase();
    if (scheme == 'https' || scheme == 'http') {
      final defaultPort = scheme == 'https' ? 443 : 80;
      final portPart = (normalized.hasPort && normalized.port != defaultPort)
          ? ':${normalized.port}'
          : '';
      final pathPart = normalized.path.isEmpty ? '/' : normalized.path;
      final queryPart = normalized.hasQuery ? '?${normalized.query}' : '';
      return '$scheme://${normalized.host.toLowerCase()}$portPart$pathPart$queryPart';
    }
    final text = normalized.toString().trim();
    return text.isEmpty ? null : text;
  }
}

const Key siteLoginReloadButtonKey = ValueKey('site_login_reload_button');
const Key siteLoginStaticProgressKey = ValueKey('site_login_static_progress');
const Key siteLoginErrorPanelKey = ValueKey('site_login_error_panel');
const Key siteLoginErrorReloadButtonKey = ValueKey(
  'site_login_error_reload_button',
);
const Key siteLoginErrorSwitchMirrorButtonKey = ValueKey(
  'site_login_error_switch_mirror_button',
);
const Key siteLoginHttpErrorBannerKey = ValueKey(
  'site_login_http_error_banner',
);
const Key siteLoginHttpErrorReloadButtonKey = ValueKey(
  'site_login_http_error_reload_button',
);
const Key siteLoginHttpErrorSwitchMirrorButtonKey = ValueKey(
  'site_login_http_error_switch_mirror_button',
);
const Key siteLoginHttpErrorDismissButtonKey = ValueKey(
  'site_login_http_error_dismiss_button',
);

@visibleForTesting
class SiteLoginWebViewTestBridge {
  final void Function(double progress) setProgress;
  final void Function() markWebViewReady;
  final Future<NavigationActionPolicy> Function(
    Uri target, {
    bool isForMainFrame,
  })
  handleNavigationAction;
  final Future<void> Function(Uri url) handleLoadStart;
  final Future<void> Function(Uri url) handleLoadStop;
  final void Function(VoidCallback onReloadLoginPage) registerReloadHandler;
  final bool Function({
    bool isForMainFrame,
    WebResourceErrorType? errorType,
    String? description,
    Uri? url,
  })
  handleReceivedError;
  final bool Function({
    bool isForMainFrame,
    required int? statusCode,
    String? reasonPhrase,
    Uri? url,
  })
  handleReceivedHttpError;

  const SiteLoginWebViewTestBridge({
    required this.setProgress,
    required this.markWebViewReady,
    required this.handleNavigationAction,
    required this.handleLoadStart,
    required this.handleLoadStop,
    required this.registerReloadHandler,
    required this.handleReceivedError,
    required this.handleReceivedHttpError,
  });
}

class SiteLoginScreen extends StatefulWidget {
  final String path;
  @visibleForTesting
  final String? operatingSystemOverride;
  @visibleForTesting
  final String? hostOverride;
  @visibleForTesting
  final Future<void> Function(Uri origin)? clearOriginCookiesForTest;
  @visibleForTesting
  final Future<String> Function(Uri origin)? readOriginCookiesForTest;
  @visibleForTesting
  final Future<void> Function(String cookieHeader)? saveCookiesForTest;
  final Future<void> Function()? onCoveredSave;
  @visibleForTesting
  final Widget Function(
    BuildContext context,
    SiteLoginWebViewTestBridge bridge,
  )?
  webViewBuilderForTest;
  @visibleForTesting
  final Future<bool> Function(BuildContext context)? chooseMirrorForTest;

  const SiteLoginScreen({
    super.key,
    this.path = account.verifiedLoginPath,
    this.operatingSystemOverride,
    this.hostOverride,
    this.clearOriginCookiesForTest,
    this.readOriginCookiesForTest,
    this.saveCookiesForTest,
    this.onCoveredSave,
    this.webViewBuilderForTest,
    this.chooseMirrorForTest,
  });

  @override
  State<SiteLoginScreen> createState() => _SiteLoginScreenState();
}

class _SiteLoginScreenState extends State<SiteLoginScreen> {
  final _progress = ValueNotifier<double>(0);
  final OfficialWebViewRecoveryController _recovery =
      OfficialWebViewRecoveryController();
  bool _ready = false;
  bool _saving = false;
  bool _saved = false;
  bool _webViewReady = false;
  LoginPageNavigationScope? _navScope;
  String? _errorMessage;
  account.AccountFailureStage? _errorStage;
  bool _switchingMirror = false;
  int _webViewGeneration = 0;
  InAppWebViewController? _controller;
  VoidCallback? _testReloadHandler;
  Uri? _originUri;
  LoginWebViewPopupGuard? _popupGuard;
  ModalRoute<dynamic>? _route;

  String get _os => widget.operatingSystemOverride ?? Platform.operatingSystem;
  bool get _isRegister => widget.path.toLowerCase().contains('reg');
  String get _completeLabel => _isRegister ? '完成注册' : '完成登录';
  bool get _webViewSupported =>
      LoginWebViewPolicy.isSupportedOperatingSystem(_os);
  bool get _hasActiveWebView =>
      _controller != null ||
      (_webViewReady && widget.readOriginCookiesForTest != null);

  String get _pageUrl {
    final origin = _originUri;
    if (origin == null) return '';
    final p = widget.path.startsWith('/') ? widget.path : '/${widget.path}';
    return '$origin$p';
  }

  @override
  void initState() {
    super.initState();
    _originUri = LoginWebViewPolicy.tryNormalizeOrigin(
      widget.hostOverride ?? host,
    );
    if (_originUri != null) {
      _popupGuard = LoginWebViewPopupGuard(origin: _originUri!);
    }
    if (_webViewSupported && _originUri != null) {
      _prepare();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    _progress.dispose();
    _recovery.dispose();
    super.dispose();
  }

  bool _handleReceivedError({
    required bool isForMainFrame,
    WebResourceErrorType? errorType,
    String? description,
    Uri? url,
  }) {
    final recorded = _recovery.handleReceivedError(
      isForMainFrame: isForMainFrame,
      errorType: errorType,
      description: description,
      url: url,
    );
    if (recorded) {
      _progress.value = 0;
    }
    return recorded;
  }

  bool _handleReceivedHttpError({
    required bool isForMainFrame,
    required int? statusCode,
    String? reasonPhrase,
    Uri? url,
  }) {
    return _recovery.handleReceivedHttpError(
      isForMainFrame: isForMainFrame,
      statusCode: statusCode,
      reasonPhrase: reasonPhrase,
      url: url,
    );
  }

  Future<void> _reloadPage() async {
    if (_saving || !mounted) return;
    if (_errorMessage != null || _errorStage != null) {
      setState(() {
        _errorMessage = null;
        _errorStage = null;
      });
    }
    await _recovery.reload(
      controller: _controller,
      entryUri: Uri.tryParse(_pageUrl),
      onTestReload: _testReloadHandler,
    );
  }

  Future<void> _prepare() async {
    final origin = _originUri;
    if (origin == null) return;
    try {
      final clearForTest = widget.clearOriginCookiesForTest;
      if (clearForTest != null) {
        await clearForTest(origin);
      } else {
        await CookieManager.instance().deleteCookies(url: WebUri('$origin/'));
      }
    } catch (_) {
      // Best-effort root-host origin cleanup (Android MyCookieManager only
      // expires cookies matching '$origin/' path); never clear all cookies or log values.
    }
    if (mounted) setState(() => _ready = true);
  }

  void _setNavScope(
    LoginPageNavigationScope? scope, {
    bool clearError = false,
  }) {
    if (!mounted) return;
    if (_navScope == scope &&
        (!clearError || (_errorMessage == null && _errorStage == null))) {
      return;
    }
    setState(() {
      _navScope = scope;
      if (clearError) {
        _errorMessage = null;
        _errorStage = null;
      }
    });
  }

  bool get _isErrorMirrorRecoverable {
    return switch (_errorStage) {
      account.AccountFailureStage.siteSessionUnconfirmed ||
      account.AccountFailureStage.challengeOrBlocked ||
      account.AccountFailureStage.networkError ||
      account.AccountFailureStage.crossOriginBlocked => true,
      _ => false,
    };
  }

  Future<void> _switchMirrorAndReload() async {
    if (_saving || _switchingMirror || !mounted) return;
    _switchingMirror = true;
    try {
      final chooser = widget.chooseMirrorForTest ?? chooseHost;
      final changed = await chooser(context);
      if (!mounted || !changed) return;
      String rawHost;
      try {
        rawHost = host;
      } catch (_) {
        rawHost = _originUri?.toString() ?? '';
      }
      final nextOrigin =
          LoginWebViewPolicy.tryNormalizeOrigin(rawHost) ?? _originUri;
      if (nextOrigin == null) return;
      setState(() {
        _originUri = nextOrigin;
        _popupGuard = LoginWebViewPopupGuard(origin: nextOrigin);
        _errorMessage = null;
        _errorStage = null;
        _navScope = null;
        _saved = false;
        _ready = false;
        _webViewReady = false;
        _controller = null;
        _webViewGeneration++;
      });
      _recovery.clearErrors();
      _progress.value = 0;
      await _prepare();
      _testReloadHandler?.call();
    } finally {
      _switchingMirror = false;
    }
  }

  Future<void> _loadLoginEntryPage(
    InAppWebViewController? controller,
    Uri origin,
  ) async {
    final target = Uri.tryParse(_pageUrl);
    if (!mounted ||
        LoginWebViewPolicy.evaluateTopLevelNavigation(
              origin: origin,
              target: target,
            ) !=
            WebViewRequestDecision.allow) {
      return;
    }
    if (controller != null) {
      await controller.loadUrl(urlRequest: URLRequest(url: WebUri(_pageUrl)));
    } else {
      _testReloadHandler?.call();
    }
  }

  Future<void> _returnToLoginPage() async {
    final origin = _originUri;
    if (origin == null) return;
    _setNavScope(null, clearError: true);
    await _loadLoginEntryPage(_controller, origin);
  }

  Future<NavigationActionPolicy> _handleNavigationAction({
    required Uri origin,
    required Uri? target,
    required bool isForMainFrame,
  }) async {
    try {
      final guard = _popupGuard;
      if (guard == null) return NavigationActionPolicy.CANCEL;
      final policy = guard.evaluateNavigationAction(
        target: target,
        isForMainFrame: isForMainFrame,
      );
      if (policy != NavigationActionPolicy.ALLOW) {
        if (isForMainFrame && target != null) {
          _setNavScope(LoginPageNavigationScope.blockedBySecurityPolicy);
        }
        return NavigationActionPolicy.CANCEL;
      }
      if (!isForMainFrame) return NavigationActionPolicy.ALLOW;

      final scope = LoginWebViewPolicy.evaluateLoginPageScope(
        origin: origin,
        target: target,
        entryPath: widget.path,
      );
      switch (scope) {
        case LoginPageNavigationScope.loginFlow:
          if (_navScope != null) _setNavScope(null);
          return NavigationActionPolicy.ALLOW;
        case LoginPageNavigationScope.postLoginLanding:
          // Allow same-origin landing redirect so the site completes its login
          // cookie commit; never auto-read or auto-save cookies.
          _setNavScope(scope, clearError: true);
          return NavigationActionPolicy.ALLOW;
        case LoginPageNavigationScope.disallowedBrowsing:
        case LoginPageNavigationScope.blockedBySecurityPolicy:
          _setNavScope(scope);
          return NavigationActionPolicy.CANCEL;
      }
    } catch (_) {
      // Fail closed: Android InAppWebViewClientCompat defaults to ALLOW on error.
      if (isForMainFrame) {
        _setNavScope(LoginPageNavigationScope.blockedBySecurityPolicy);
      }
      return NavigationActionPolicy.CANCEL;
    }
  }

  Future<void> _handlePageLoad({
    required Uri origin,
    required Uri? url,
    required InAppWebViewController? controller,
    required bool isStart,
  }) async {
    if (url == null || url.toString().toLowerCase() == 'about:blank') return;
    if (isStart && (_popupGuard?.isBlockedFallback(url) ?? false)) {
      await controller?.stopLoading();
      _setNavScope(LoginPageNavigationScope.blockedBySecurityPolicy);
      return;
    }
    final scope = LoginWebViewPolicy.evaluateLoginPageScope(
      origin: origin,
      target: url,
      entryPath: widget.path,
    );
    if (scope == LoginPageNavigationScope.loginFlow) return;
    if (scope == LoginPageNavigationScope.postLoginLanding) {
      _setNavScope(scope);
      return;
    }
    if (isStart) await controller?.stopLoading();
    _setNavScope(scope);
    await _loadLoginEntryPage(controller, origin);
  }

  bool _matchesCurrentHost(Uri origin) {
    if (widget.hostOverride != null) return true;
    try {
      final currentOrigin = LoginWebViewPolicy.tryNormalizeOrigin(host);
      return currentOrigin != null &&
          LoginWebViewPolicy.isSameHttpsOrigin(origin, currentOrigin);
    } catch (_) {
      return true;
    }
  }

  Future<void> _finish() async {
    if (_saving || _saved) return;
    final origin = _originUri;
    if (origin == null) {
      setState(() => _errorMessage = '当前分流不是有效的 HTTPS 地址');
      return;
    }
    final pinnedOriginHost = origin.toString();
    final controller = _controller;
    final readForTest = widget.readOriginCookiesForTest;
    if (controller == null && readForTest == null) {
      setState(() => _errorMessage = '登录页面尚未就绪，请稍候重试');
      return;
    }
    setState(() {
      _saving = true;
      _errorMessage = null;
      _errorStage = null;
    });
    try {
      final readResult = await OfficialWebViewConfig.readVerifiedOriginCookies(
        origin: origin,
        controller: controller,
        operatingSystem: _os,
        entryPath: widget.path,
        readOriginCookiesForTest: readForTest,
      );
      if (readResult.crossOriginBlocked) {
        throw account.AccountException.crossOriginBlocked(
          '当前页面不在已选分流来源内，已拒绝读取 Cookie',
        );
      }
      final cookieString = readResult.cookieHeader;
      if (cookieString.isEmpty) {
        throw account.AccountException.noLogin(
          'NO_LOGIN: NO_COOKIE',
          stage: account.AccountFailureStage.cookieReadEmpty,
        );
      }
      final saveForTest = widget.saveCookiesForTest;
      if (saveForTest != null) {
        await saveForTest(cookieString);
      } else {
        await account.setCookies(host: pinnedOriginHost, cookie: cookieString);
      }
      final matchesHost = _matchesCurrentHost(origin);
      final route = mounted ? (_route ?? ModalRoute.of(context)) : null;
      if (mounted && route != null && route.isCurrent) {
        Navigator.of(context).pop(matchesHost);
        return;
      }
      if (mounted) {
        setState(() {
          _saved = true;
          _errorMessage = null;
          _errorStage = null;
        });
      }
      if (matchesHost) {
        final onCoveredSave = widget.onCoveredSave;
        if (onCoveredSave != null) {
          if (mounted) await onCoveredSave();
        } else {
          unawaited(login_state.reloadLogin());
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorStage = _loginErrorStage(e);
          _errorMessage = _loginError(e);
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  account.AccountFailureStage? _loginErrorStage(Object error) {
    if (error is account.AccountException) {
      if (error.stage != null) return error.stage;
      return switch (error.kind) {
        account.AccountErrorKind.noLogin =>
          error.message.contains('NO_COOKIE')
              ? account.AccountFailureStage.cookieReadEmpty
              : account.AccountFailureStage.siteRejectedUnauthenticated,
        account.AccountErrorKind.network =>
          account.AccountFailureStage.networkError,
        account.AccountErrorKind.crossOriginBlocked =>
          account.AccountFailureStage.crossOriginBlocked,
        account.AccountErrorKind.invalidHost ||
        account.AccountErrorKind.unsupportedRoute ||
        account.AccountErrorKind.invalidResponse => null,
      };
    }
    final text = '$error';
    if (text.contains('NO_COOKIE')) {
      return account.AccountFailureStage.cookieReadEmpty;
    }
    if (text.contains('NO_LOGIN')) {
      return account.AccountFailureStage.siteRejectedUnauthenticated;
    }
    return null;
  }

  String _stageHint(account.AccountFailureStage stage) {
    return switch (stage) {
      account.AccountFailureStage.cookieReadEmpty =>
        '未检测到当前分流的登录状态，请先完成登录和验证后再点「$_completeLabel」。',
      account.AccountFailureStage.siteRejectedUnauthenticated =>
        '还没有登录成功，请先完成登录和滑块验证后再点「$_completeLabel」。',
      account.AccountFailureStage.siteSessionUnconfirmed =>
        '站点已响应但未能确认登录状态，未保存登录信息，请重试或切换其他分流。',
      account.AccountFailureStage.challengeOrBlocked =>
        '站点返回风控或人机校验拦截，未保存登录信息。请稍后重试或切换其他分流后继续登录。',
      account.AccountFailureStage.networkError =>
        '网络或站点校验失败，未保存登录信息，请稍后重试或切换其他分流。',
      account.AccountFailureStage.crossOriginBlocked =>
        '检测到非当前分流的安全跳转，已拦截且未保存登录信息，请重试或切换其他分流。',
    };
  }

  String _loginError(Object error) {
    if (error is account.AccountException) {
      if (error.stage != null) return _stageHint(error.stage!);
      return switch (error.kind) {
        account.AccountErrorKind.noLogin => _stageHint(
          error.message.contains('NO_COOKIE')
              ? account.AccountFailureStage.cookieReadEmpty
              : account.AccountFailureStage.siteRejectedUnauthenticated,
        ),
        account.AccountErrorKind.network => _stageHint(
          account.AccountFailureStage.networkError,
        ),
        account.AccountErrorKind.crossOriginBlocked => _stageHint(
          account.AccountFailureStage.crossOriginBlocked,
        ),
        account.AccountErrorKind.invalidHost => '当前分流地址无效，仅支持 HTTPS 来源',
        account.AccountErrorKind.unsupportedRoute ||
        account.AccountErrorKind.invalidResponse => error.message,
      };
    }
    final text = '$error';
    if (text.contains('NO_COOKIE')) {
      return _stageHint(account.AccountFailureStage.cookieReadEmpty);
    }
    if (text.contains('NO_LOGIN')) {
      return _stageHint(
        account.AccountFailureStage.siteRejectedUnauthenticated,
      );
    }
    return '登录验证失败，请确认已完成站点登录后重试';
  }

  void _showSecurityDialog() {
    if (_saving) return;
    final scopeNotice = LoginWebViewPolicy.interceptionScopeNoticeFor(_os);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('site_login_security_dialog'),
        title: const Text('安全与平台限制说明', style: TextStyle(fontSize: 16)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (scopeNotice != null) ...[
                Text(
                  scopeNotice,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              const Text(
                LoginWebViewPolicy.platformRestrictionNotice,
                style: TextStyle(fontSize: 12.5, height: 1.4),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('site_login_security_dialog_close'),
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Widget? _buildStatusBar(
    BuildContext context, {
    required bool canOpenWebView,
  }) {
    if (_recovery.hasLoadError) {
      return null;
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final String text;
    final Color bg;
    final Color fg;
    final IconData icon;
    Widget? trailing;
    var actions = const <Widget>[];

    if (_errorMessage != null) {
      text = _errorMessage!;
      bg = isDark ? Colors.red.shade900.withAlpha(140) : Colors.red.shade50;
      fg = isDark ? Colors.red.shade200 : Colors.red.shade800;
      icon = Icons.error_outline;
      if (_isErrorMirrorRecoverable) {
        actions = <Widget>[
          OutlinedButton.icon(
            key: const ValueKey('site_login_switch_mirror_button'),
            onPressed: _saving
                ? null
                : () => unawaited(_switchMirrorAndReload()),
            style: OutlinedButton.styleFrom(
              foregroundColor: fg,
              backgroundColor: isDark
                  ? theme.colorScheme.surface
                  : Colors.white,
              side: BorderSide(color: fg.withValues(alpha: 0.45)),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              minimumSize: const Size(0, 36),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: const Icon(Icons.swap_horiz, size: 16),
            label: const Text('切换分流', style: TextStyle(fontSize: 12.5)),
          ),
          TextButton(
            key: const ValueKey('site_login_status_close'),
            onPressed: () => setState(() {
              _errorMessage = null;
              _errorStage = null;
            }),
            style: TextButton.styleFrom(
              foregroundColor: fg,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              minimumSize: const Size(0, 36),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('关闭', style: TextStyle(fontSize: 12.5)),
          ),
        ];
      } else {
        trailing = IconButton(
          key: const ValueKey('site_login_status_close'),
          tooltip: '关闭提示',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          onPressed: () => setState(() {
            _errorMessage = null;
            _errorStage = null;
          }),
          icon: Icon(Icons.close, size: 16, color: fg),
        );
      }
    } else if (_recovery.httpError != null) {
      return OfficialWebViewHttpErrorBanner(
        key: siteLoginHttpErrorBannerKey,
        error: _recovery.httpError!,
        isMirrorScoped: true,
        onReload: _saving ? null : () => unawaited(_reloadPage()),
        secondaryLabel: '切换分流',
        secondaryIcon: Icons.swap_horiz,
        onSecondaryAction: _saving
            ? null
            : () => unawaited(_switchMirrorAndReload()),
        onDismiss: _recovery.dismissHttpError,
        reloadButtonKey: siteLoginHttpErrorReloadButtonKey,
        secondaryButtonKey: siteLoginHttpErrorSwitchMirrorButtonKey,
        dismissButtonKey: siteLoginHttpErrorDismissButtonKey,
      );
    } else if (_saved) {
      text = '当前分流登录态已保存，可直接返回';
      bg = isDark ? Colors.teal.shade900.withAlpha(140) : Colors.teal.shade50;
      fg = isDark ? Colors.teal.shade200 : Colors.teal.shade800;
      icon = Icons.check_circle_outline;
    } else if (_navScope == LoginPageNavigationScope.postLoginLanding) {
      text = '已跳转到站点页面，如已完成请点「$_completeLabel」';
      bg = isDark ? Colors.teal.shade900.withAlpha(140) : Colors.teal.shade50;
      fg = isDark ? Colors.teal.shade200 : Colors.teal.shade800;
      icon = Icons.check_circle_outline;
      trailing = TextButton(
        key: const ValueKey('site_login_return_button'),
        onPressed: _saving ? null : _returnToLoginPage,
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          minimumSize: const Size(0, 28),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: const Text('回登录页', style: TextStyle(fontSize: 12)),
      );
    } else if (_navScope == LoginPageNavigationScope.disallowedBrowsing ||
        _navScope == LoginPageNavigationScope.blockedBySecurityPolicy) {
      text = _navScope == LoginPageNavigationScope.disallowedBrowsing
          ? '登录页仅限登录流程，已拦截网页浏览，完成后请点「$_completeLabel」'
          : '已拦截跨站、弹窗或非 HTTPS 跳转，请留在当前分流登录';
      bg = isDark ? Colors.amber.shade900.withAlpha(110) : Colors.amber.shade50;
      fg = isDark ? Colors.amber.shade200 : Colors.orange.shade900;
      icon = Icons.block_outlined;
      trailing = IconButton(
        key: const ValueKey('site_login_status_close'),
        tooltip: '关闭提示',
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
        onPressed: () => _setNavScope(null),
        icon: Icon(Icons.close, size: 16, color: fg),
      );
    } else if (canOpenWebView && _ready) {
      text = '仅限当前分流加密登录，完成后点「$_completeLabel」';
      bg = Colors.blueGrey.withAlpha(22);
      fg = theme.textTheme.bodySmall?.color ?? Colors.blueGrey;
      icon = Icons.lock_outline;
    } else {
      return null;
    }

    return OfficialWebViewStatusBanner(
      key: const ValueKey('site_login_status_bar'),
      backgroundColor: bg,
      foregroundColor: fg,
      icon: icon,
      text: text,
      trailing: trailing,
      actions: actions,
    );
  }

  Widget _buildWebView(Uri origin) {
    final testBuilder = widget.webViewBuilderForTest;
    if (testBuilder != null) {
      return testBuilder(
        context,
        SiteLoginWebViewTestBridge(
          setProgress: (value) => _progress.value = value,
          markWebViewReady: () {
            if (!mounted || _webViewReady) return;
            setState(() => _webViewReady = true);
          },
          handleNavigationAction: (target, {bool isForMainFrame = true}) =>
              _handleNavigationAction(
                origin: origin,
                target: target,
                isForMainFrame: isForMainFrame,
              ),
          handleLoadStart: (url) => _handlePageLoad(
            origin: origin,
            url: url,
            controller: _controller,
            isStart: true,
          ),
          handleLoadStop: (url) => _handlePageLoad(
            origin: origin,
            url: url,
            controller: _controller,
            isStart: false,
          ),
          registerReloadHandler: (handler) => _testReloadHandler = handler,
          handleReceivedError:
              ({
                bool isForMainFrame = true,
                WebResourceErrorType? errorType,
                String? description,
                Uri? url,
              }) => _handleReceivedError(
                isForMainFrame: isForMainFrame,
                errorType: errorType,
                description: description,
                url: url,
              ),
          handleReceivedHttpError:
              ({
                bool isForMainFrame = true,
                required int? statusCode,
                String? reasonPhrase,
                Uri? url,
              }) => _handleReceivedHttpError(
                isForMainFrame: isForMainFrame,
                statusCode: statusCode,
                reasonPhrase: reasonPhrase,
                url: url,
              ),
        ),
      );
    }

    return InAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(_pageUrl)),
      initialUserScripts: OfficialWebViewConfig.buildInitialUserScripts(
        origin: origin,
        operatingSystem: _os,
      ),
      initialSettings: OfficialWebViewConfig.buildHardenedSettings(
        operatingSystem: _os,
      ),
      onWebViewCreated: (controller) {
        _controller = controller;
        _webViewReady = true;
        if (mounted) setState(() {});
      },
      onProgressChanged: (_, progress) => _progress.value = progress / 100.0,
      onLoadStart: (controller, url) => _handlePageLoad(
        origin: origin,
        url: url,
        controller: controller,
        isStart: true,
      ),
      onLoadStop: (controller, url) => _handlePageLoad(
        origin: origin,
        url: url,
        controller: controller,
        isStart: false,
      ),
      onReceivedError: (_, request, error) => _handleReceivedError(
        isForMainFrame: request.isForMainFrame == true,
        errorType: error.type,
        description: error.description,
        url: request.url,
      ),
      onReceivedHttpError: (_, request, response) => _handleReceivedHttpError(
        isForMainFrame: request.isForMainFrame == true,
        statusCode: response.statusCode,
        reasonPhrase: response.reasonPhrase,
        url: request.url,
      ),
      onCreateWindow: (_, action) async =>
          OfficialWebViewConfig.handleCreateWindowFailClosed(
            popupGuard: _popupGuard,
            target: action.request.url,
            onBlocked: () =>
                _setNavScope(LoginPageNavigationScope.blockedBySecurityPolicy),
          ),
      shouldOverrideUrlLoading: (_, action) => _handleNavigationAction(
        origin: origin,
        target: action.request.url,
        isForMainFrame: action.isForMainFrame != false,
      ),
      shouldInterceptRequest: OfficialWebViewConfig.buildShouldInterceptRequest(
        origin: origin,
        operatingSystem: _os,
        onAndroidMainFrameRequest: (request) async {
          final response = LoginWebViewPolicy.interceptRequest(
            origin: origin,
            target: request.url,
            isForMainFrame: true,
            entryPath: widget.path,
          );
          if (response != null) {
            _setNavScope(
              LoginWebViewPolicy.evaluateLoginPageScope(
                origin: origin,
                target: request.url,
                entryPath: widget.path,
              ),
            );
          }
          return response;
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final origin = _originUri;
    final canOpenWebView = _webViewSupported && origin != null;
    final canFinish =
        _ready && !_saving && !_saved && canOpenWebView && _hasActiveWebView;
    final theme = Theme.of(context);
    final actionFg = OfficialWebViewConfig.appBarActionForeground(theme);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _isRegister ? '站点注册' : '站点登录',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (canOpenWebView)
            OfficialWebViewReloadButton(
              key: siteLoginReloadButtonKey,
              onPressed: !_ready || _saving
                  ? null
                  : () => unawaited(_reloadPage()),
            ),
          IconButton(
            key: const ValueKey('site_login_security_button'),
            tooltip: '安全与平台限制说明',
            onPressed: _saving ? null : _showSecurityDialog,
            icon: const Icon(Icons.shield_outlined, size: 20),
          ),
          TextButton(
            key: const ValueKey('site_login_complete_button'),
            onPressed: canFinish ? _finish : null,
            style: TextButton.styleFrom(
              foregroundColor: actionFg,
              disabledForegroundColor: actionFg.withAlpha(130),
            ),
            child: _saving
                ? const Text('验证中…', maxLines: 1, softWrap: false)
                : Text(_completeLabel, maxLines: 1, softWrap: false),
          ),
        ],
        bottom: OfficialWebViewProgressBar(
          progress: _progress,
          color: actionFg,
          progressBarKey: const ValueKey('site_login_progress_bar'),
          staticProgressKey: siteLoginStaticProgressKey,
        ),
      ),
      body: ListenableBuilder(
        listenable: _recovery,
        builder: (context, _) {
          final statusBar = _buildStatusBar(
            context,
            canOpenWebView: canOpenWebView,
          );
          return Column(
            children: [
              ?statusBar,
              Expanded(
                child: !_webViewSupported
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            '当前系统未启用内置登录验证页，请在 Android、iOS、macOS 或 Windows 上登录',
                          ),
                        ),
                      )
                    : origin == null
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text('当前分流不是有效的 HTTPS 来源，已拒绝打开登录验证页'),
                        ),
                      )
                    : _ready
                    ? OfficialWebViewRecoveryBody(
                        controller: _recovery,
                        isMirrorScoped: true,
                        onReload: _saving
                            ? null
                            : () => unawaited(_reloadPage()),
                        secondaryLabel: '切换分流',
                        secondaryIcon: Icons.swap_horiz,
                        onSecondaryAction: _saving
                            ? null
                            : () => unawaited(_switchMirrorAndReload()),
                        errorPanelKey: siteLoginErrorPanelKey,
                        reloadButtonKey: siteLoginErrorReloadButtonKey,
                        secondaryButtonKey: siteLoginErrorSwitchMirrorButtonKey,
                        child: KeyedSubtree(
                          key: ValueKey(
                            'site_login_webview_$_webViewGeneration',
                          ),
                          child: _buildWebView(origin),
                        ),
                      )
                    : const Center(child: CircularProgressIndicator()),
              ),
            ],
          );
        },
      ),
    );
  }
}
