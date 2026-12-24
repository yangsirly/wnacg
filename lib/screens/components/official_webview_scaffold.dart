import 'dart:collection' show UnmodifiableListView;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/themes.dart' show appShouldReduceMotion;
import 'package:wnacg/screens/site_login_screen.dart';

/// Result of verifying the active WebView origin and reading origin cookies.
class OfficialWebViewCookieReadResult {
  final String cookieHeader;
  final bool crossOriginBlocked;

  const OfficialWebViewCookieReadResult._({
    required this.cookieHeader,
    required this.crossOriginBlocked,
  });

  const OfficialWebViewCookieReadResult.cookies(String cookieHeader)
    : this._(cookieHeader: cookieHeader, crossOriginBlocked: false);

  const OfficialWebViewCookieReadResult.crossOriginBlocked()
    : this._(cookieHeader: '', crossOriginBlocked: true);
}

/// Shared WebView security settings, origin resolution, and request-guard
/// helpers for official-site screens (login, comments, and account portal).
class OfficialWebViewConfig {
  OfficialWebViewConfig._();

  static bool isAndroidOperatingSystem(String operatingSystem) =>
      operatingSystem.trim().toLowerCase() == 'android';

  /// Reads cookies scoped to [origin] from [controller].
  ///
  /// On Windows, tries CDP `Network.getCookies` first and filters via
  /// [LoginWebViewPolicy.filterOriginCookies], falling back to
  /// [CookieManager.instance().getCookies] merged via
  /// [LoginWebViewPolicy.mergeOriginCookieBatches]. Failures are swallowed
  /// silently so no sensitive cookie data is logged.
  static Future<String> readOriginCookies({
    required Uri origin,
    required InAppWebViewController controller,
    required String operatingSystem,
    required String entryPath,
    Uri? currentUrl,
  }) async {
    final queryUrls = LoginWebViewPolicy.buildOriginCookieQueryUrls(
      origin: origin,
      currentUrl: currentUrl,
      entryPath: entryPath,
    );
    final isWindows = operatingSystem.trim().toLowerCase() == 'windows';

    if (isWindows) {
      try {
        final cdpResult = await controller.callDevToolsProtocolMethod(
          methodName: 'Network.getCookies',
          parameters: <String, dynamic>{'urls': queryUrls},
        );
        final cdpCookies = LoginWebViewPolicy.parseDevToolsCookies(cdpResult);
        if (cdpCookies.isNotEmpty) {
          return LoginWebViewPolicy.filterOriginCookies(
            cdpCookies,
            origin: origin,
          );
        }
      } catch (_) {
        // Fall back to CookieManager without logging sensitive state.
      }
    }

    final cookieManager = CookieManager.instance();
    final batches = <List<Cookie>>[];
    for (final rawUrl in queryUrls) {
      try {
        batches.add(
          await cookieManager.getCookies(
            url: WebUri(rawUrl),
            webViewController: controller,
          ),
        );
      } catch (_) {
        // Continue remaining same-origin paths without sensitive logs.
      }
    }
    return LoginWebViewPolicy.mergeOriginCookieBatches(batches, origin: origin);
  }

  /// Verifies the active page origin before reading cookies for [origin].
  ///
  /// When [readOriginCookiesForTest] is provided, delegates to it and sanitizes
  /// the result with [account.sanitizeCookieHeader]. Otherwise checks
  /// `controller.getUrl()` via [LoginWebViewPolicy.isSameHttpsOrigin] before
  /// any CDP or [CookieManager] call.
  static Future<OfficialWebViewCookieReadResult> readVerifiedOriginCookies({
    required Uri origin,
    required InAppWebViewController? controller,
    required String operatingSystem,
    required String entryPath,
    Future<String> Function(Uri origin)? readOriginCookiesForTest,
  }) async {
    if (readOriginCookiesForTest != null) {
      final sanitized = account.sanitizeCookieHeader(
        await readOriginCookiesForTest(origin),
      );
      return OfficialWebViewCookieReadResult.cookies(sanitized);
    }
    final active = controller!;
    final currentUrl = await active.getUrl();
    if (currentUrl != null &&
        !LoginWebViewPolicy.isSameHttpsOrigin(origin, currentUrl)) {
      return const OfficialWebViewCookieReadResult.crossOriginBlocked();
    }
    final cookieHeader = await readOriginCookies(
      origin: origin,
      controller: active,
      operatingSystem: operatingSystem,
      entryPath: entryPath,
      currentUrl: currentUrl,
    );
    return OfficialWebViewCookieReadResult.cookies(cookieHeader);
  }

  /// Resolves and normalizes an HTTPS origin via
  /// [LoginWebViewPolicy.tryNormalizeOrigin].
  ///
  /// When [requireValidPublicHttpsHost] is true, also enforces standard port
  /// 443 and public-hostname validation via
  /// [host_config.normalizeValidHttpsHost].
  static Uri? resolveOrigin({
    String? hostOverride,
    bool requireValidPublicHttpsHost = false,
  }) {
    String raw;
    if (hostOverride != null) {
      raw = hostOverride;
    } else {
      try {
        raw = host_config.host;
      } catch (_) {
        raw = host_config.defaultSiteHost;
      }
    }
    final normalized = LoginWebViewPolicy.tryNormalizeOrigin(raw);
    if (normalized == null) return null;
    if (requireValidPublicHttpsHost) {
      if ((normalized.hasPort && normalized.port != 443) ||
          host_config.normalizeValidHttpsHost(normalized.toString()) == null) {
        return null;
      }
    }
    return normalized;
  }

  /// Builds initial popup-blocking user scripts for [origin] on
  /// [operatingSystem].
  static UnmodifiableListView<UserScript> buildInitialUserScripts({
    required Uri origin,
    required String operatingSystem,
  }) {
    return LoginWebViewPopupGuard.buildInitialUserScripts(
      origin: origin,
      operatingSystem: operatingSystem,
    );
  }

  /// Builds the hardened [InAppWebViewSettings] shared across all official-site
  /// WebView screens.
  static InAppWebViewSettings buildHardenedSettings({
    required String operatingSystem,
  }) {
    final isAndroid = isAndroidOperatingSystem(operatingSystem);
    final usesDartIntercept = LoginWebViewPolicy.usesDartRequestInterception(
      operatingSystem,
    );
    final usesContentBlockers = LoginWebViewPolicy.usesContentBlockers(
      operatingSystem,
    );
    return InAppWebViewSettings(
      javaScriptEnabled: true,
      userAgent: account.accountDefaultUserAgent,
      domStorageEnabled: true,
      thirdPartyCookiesEnabled: false,
      allowsInlineMediaPlayback: true,
      mediaPlaybackRequiresUserGesture: true,
      javaScriptCanOpenWindowsAutomatically: false,
      // Android WebView only invokes WebChromeClient.onCreateWindow when
      // supportMultipleWindows is true; returning false from onCreateWindow
      // then drops the popup instead of loading it in the main WebView.
      supportMultipleWindows: isAndroid,
      regexToCancelSubFramesLoading: isAndroid
          ? LoginWebViewPolicy.androidSubframeCancelUrlRegex
          : null,
      mixedContentMode: isAndroid
          ? MixedContentMode.MIXED_CONTENT_NEVER_ALLOW
          : null,
      useShouldOverrideUrlLoading: true,
      useShouldInterceptRequest: usesDartIntercept,
      allowFileAccess: false,
      allowContentAccess: false,
      allowFileAccessFromFileURLs: false,
      allowUniversalAccessFromFileURLs: false,
      geolocationEnabled: false,
      contentBlockers: usesContentBlockers
          ? LoginWebViewPolicy.buildIosMacOsContentBlockers()
          : const <ContentBlocker>[],
    );
  }

  /// Fail-closed popup handler for `onCreateWindow` and test bridges.
  static bool handleCreateWindowFailClosed({
    required LoginWebViewPopupGuard? popupGuard,
    required Uri? target,
    required VoidCallback onBlocked,
  }) {
    try {
      final allowed = popupGuard?.handleCreateWindow(target) ?? false;
      if (!allowed) {
        onBlocked();
      }
      return allowed;
    } catch (_) {
      onBlocked();
      return false;
    }
  }

  /// Builds the `shouldInterceptRequest` callback for platforms that support
  /// Dart request interception (Android and Windows).
  ///
  /// Non-Android platforms (e.g., Windows WebView2, which marks all requests as
  /// main-frame) and Android non-main-frame requests are filtered via
  /// [LoginWebViewPolicy.interceptSubresourceRequest]. Android main-frame
  /// requests are delegated to [onAndroidMainFrameRequest]. Any thrown error
  /// fails closed with [LoginWebViewPolicy.buildBlockedSubresourceResponse].
  static Future<WebResourceResponse?> Function(
    InAppWebViewController controller,
    WebResourceRequest request,
  )?
  buildShouldInterceptRequest({
    required Uri origin,
    required String operatingSystem,
    required Future<WebResourceResponse?> Function(WebResourceRequest request)
    onAndroidMainFrameRequest,
  }) {
    if (!LoginWebViewPolicy.usesDartRequestInterception(operatingSystem)) {
      return null;
    }
    final isAndroid = isAndroidOperatingSystem(operatingSystem);
    return (_, request) async {
      try {
        if (!isAndroid || request.isForMainFrame != true) {
          return LoginWebViewPolicy.interceptSubresourceRequest(
            origin: origin,
            target: request.url,
          );
        }
        return await onAndroidMainFrameRequest(request);
      } catch (_) {
        return LoginWebViewPolicy.buildBlockedSubresourceResponse();
      }
    };
  }

  static Color appBarActionForeground(ThemeData theme) {
    return theme.appBarTheme.foregroundColor ??
        (theme.useMaterial3
            ? theme.colorScheme.onSurface
            : theme.colorScheme.onPrimary);
  }
}

/// 2px AppBar bottom progress bar with optional reduced-motion static fallback.
class OfficialWebViewProgressBar extends StatelessWidget
    implements PreferredSizeWidget {
  final ValueListenable<double> progress;
  final Color color;
  final Key? progressBarKey;
  final Key? staticProgressKey;
  final bool? reduceMotion;

  const OfficialWebViewProgressBar({
    super.key,
    required this.progress,
    required this.color,
    this.progressBarKey,
    this.staticProgressKey,
    this.reduceMotion,
  });

  @override
  Size get preferredSize => const Size.fromHeight(2);

  @override
  Widget build(BuildContext context) {
    final shouldReduceMotion = reduceMotion ?? appShouldReduceMotion(context);
    return ValueListenableBuilder<double>(
      valueListenable: progress,
      builder: (_, value, _) {
        if (value <= 0 || value >= 1) {
          return const SizedBox(height: 2);
        }
        if (shouldReduceMotion) {
          return SizedBox(
            key: staticProgressKey,
            height: 2,
            child: ColoredBox(color: color),
          );
        }
        return LinearProgressIndicator(
          key: progressBarKey,
          value: value,
          minHeight: 2,
          backgroundColor: Colors.transparent,
          valueColor: AlwaysStoppedAnimation<Color>(color),
        );
      },
    );
  }
}

/// Compact full-width status banner for official-site WebView screens.
class OfficialWebViewStatusBanner extends StatelessWidget {
  final Color backgroundColor;
  final Color foregroundColor;
  final IconData icon;
  final String text;
  final Widget? trailing;
  final List<Widget> actions;

  const OfficialWebViewStatusBanner({
    super.key,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.icon,
    required this.text,
    this.trailing,
    this.actions = const <Widget>[],
  });

  @override
  Widget build(BuildContext context) {
    final hasActions = actions.isNotEmpty;
    return Container(
      width: double.infinity,
      color: backgroundColor,
      padding: EdgeInsets.symmetric(
        horizontal: 12,
        vertical: hasActions ? 10 : 8,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 16, color: foregroundColor),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  text,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: foregroundColor,
                    height: 1.4,
                  ),
                ),
                if (hasActions) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: actions,
                  ),
                ],
              ],
            ),
          ),
          if (!hasActions) ?trailing,
        ],
      ),
    );
  }
}

/// Compact action button styled for [OfficialWebViewStatusBanner].
class OfficialWebViewBannerButton extends StatelessWidget {
  final String label;
  final VoidCallback onPressed;

  const OfficialWebViewBannerButton({
    super.key,
    required this.label,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        minimumSize: const Size(0, 28),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(label, style: const TextStyle(fontSize: 12)),
    );
  }
}

/// Centered configuration/platform-error message with a close button.
class OfficialWebViewConfigMessage extends StatelessWidget {
  final String message;

  const OfficialWebViewConfigMessage({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lock_outline,
              size: 36,
              color: theme.colorScheme.onSurface.withValues(alpha: 0.65),
            ),
            const SizedBox(height: 10),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 14),
            OutlinedButton(
              onPressed: () => Navigator.of(context).maybePop(),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Main-frame WebView load failure captured by [OfficialWebViewRecoveryController].
class OfficialWebViewLoadError {
  final WebResourceErrorType? type;
  final String description;
  final Uri? failingUrl;

  const OfficialWebViewLoadError({
    this.type,
    this.description = '',
    this.failingUrl,
  });

  String detailLabel({required bool isMirrorScoped}) {
    final t = type;
    if (t == WebResourceErrorType.TIMEOUT) {
      return '连接超时';
    }
    if (t == WebResourceErrorType.HOST_LOOKUP) {
      return '无法解析站点域名';
    }
    if (t == WebResourceErrorType.FAILED_SSL_HANDSHAKE ||
        t == WebResourceErrorType.SECURE_CONNECTION_FAILED ||
        t == WebResourceErrorType.SERVER_CERTIFICATE_HAS_BAD_DATE ||
        t == WebResourceErrorType.SERVER_CERTIFICATE_UNTRUSTED ||
        t == WebResourceErrorType.SERVER_CERTIFICATE_HAS_UNKNOWN_ROOT ||
        t == WebResourceErrorType.SERVER_CERTIFICATE_NOT_YET_VALID ||
        t == WebResourceErrorType.CLIENT_CERTIFICATE_REJECTED ||
        t == WebResourceErrorType.CLIENT_CERTIFICATE_REQUIRED ||
        t ==
            WebResourceErrorType
                .APP_TRANSPORT_SECURITY_REQUIRES_SECURE_CONNECTION) {
      return '安全连接或证书校验失败';
    }
    if (t == WebResourceErrorType.NOT_CONNECTED_TO_INTERNET) {
      return '当前未连接到网络';
    }
    if (t == WebResourceErrorType.TOO_MANY_REDIRECTS ||
        t == WebResourceErrorType.REDIRECT_FAILED ||
        t == WebResourceErrorType.REDIRECT_TO_NON_EXISTENT_LOCATION) {
      return '页面重定向异常';
    }
    return isMirrorScoped ? '当前分流连接异常' : '网络连接异常';
  }

  String summaryMessage({required bool isMirrorScoped}) {
    if (isMirrorScoped) {
      return '当前分流响应超时或无法连接，可重新加载或切换其他分流。';
    }
    return '页面响应超时或无法连接，可重新加载或改用手动导入 Cookie。';
  }
}

/// Main-frame HTTP 400+ response captured by [OfficialWebViewRecoveryController].
class OfficialWebViewHttpError {
  final int statusCode;
  final String? reasonPhrase;
  final Uri? failingUrl;

  const OfficialWebViewHttpError({
    required this.statusCode,
    this.reasonPhrase,
    this.failingUrl,
  });

  String bannerMessage({required bool isMirrorScoped}) {
    final secondaryHint = isMirrorScoped ? '切换分流' : '改用手动导入 Cookie';
    if (statusCode == 403 || statusCode == 503) {
      return '页面返回状态码 $statusCode，可能触发了站点验证或访问限制；如下方可正常交互请继续完成，卡住时可重新加载或$secondaryHint。';
    }
    return '页面响应异常（HTTP $statusCode），可重新加载或$secondaryHint。';
  }
}

/// Shared recovery state controller for auth and challenge WebView screens.
///
/// Tracks main-frame load errors (which replace raw browser error pages with an
/// in-place recovery panel) and main-frame HTTP 400+ responses (which display a
/// dismissible status banner without hiding interactive challenge content).
class OfficialWebViewRecoveryController extends ChangeNotifier {
  OfficialWebViewLoadError? _loadError;
  OfficialWebViewHttpError? _httpError;

  OfficialWebViewLoadError? get loadError => _loadError;
  OfficialWebViewHttpError? get httpError => _httpError;
  bool get hasLoadError => _loadError != null;
  bool get hasHttpError => _httpError != null;

  /// Returns true when an error represents an aborted or user-cancelled load
  /// (for example during normal redirects or navigation interception).
  static bool isCancelledLoadError({
    WebResourceErrorType? type,
    String? description,
  }) {
    if (type == WebResourceErrorType.CANCELLED ||
        type == WebResourceErrorType.USER_CANCELLED_AUTHENTICATION) {
      return true;
    }
    final text = (description ?? '').trim().toLowerCase();
    if (text.isEmpty) return false;
    return text.contains('err_aborted') ||
        text.contains('nsurlerrorcancelled') ||
        text.contains('cancelled') ||
        text.contains('canceled') ||
        text.contains('-999');
  }

  /// Handles `onReceivedError`. Ignores subframe and cancelled requests.
  bool handleReceivedError({
    required bool isForMainFrame,
    WebResourceErrorType? errorType,
    String? description,
    Uri? url,
  }) {
    if (!isForMainFrame) return false;
    if (isCancelledLoadError(type: errorType, description: description)) {
      return false;
    }
    _loadError = OfficialWebViewLoadError(
      type: errorType,
      description: description ?? '',
      failingUrl: url,
    );
    _httpError = null;
    notifyListeners();
    return true;
  }

  /// Handles `onReceivedHttpError`. Ignores subframe and non-4xx/5xx responses.
  ///
  /// Keeps the WebView visible so interactive Cloudflare 403/503 challenges
  /// remain usable.
  bool handleReceivedHttpError({
    required bool isForMainFrame,
    required int? statusCode,
    String? reasonPhrase,
    Uri? url,
  }) {
    if (!isForMainFrame) return false;
    if (statusCode == null || statusCode < 400) return false;
    _httpError = OfficialWebViewHttpError(
      statusCode: statusCode,
      reasonPhrase: reasonPhrase,
      failingUrl: url,
    );
    notifyListeners();
    return true;
  }

  void dismissHttpError() {
    if (_httpError == null) return;
    _httpError = null;
    notifyListeners();
  }

  void clearErrors() {
    if (_loadError == null && _httpError == null) return;
    _loadError = null;
    _httpError = null;
    notifyListeners();
  }

  /// Clears transient load/HTTP errors and reloads the current valid HTTP(S)
  /// URL or falls back to [entryUri].
  Future<void> reload({
    required InAppWebViewController? controller,
    required Uri? entryUri,
    Map<String, String>? headers,
    VoidCallback? onTestReload,
  }) async {
    clearErrors();
    if (controller == null) {
      onTestReload?.call();
      return;
    }
    try {
      final currentUrl = await controller.getUrl();
      final raw = currentUrl?.toString().trim() ?? '';
      final isReloadableHttp =
          currentUrl != null &&
          raw.isNotEmpty &&
          raw.toLowerCase() != 'about:blank' &&
          (currentUrl.scheme == 'https' || currentUrl.scheme == 'http');
      if (isReloadableHttp) {
        await controller.reload();
        return;
      }
      if (entryUri != null) {
        await controller.loadUrl(
          urlRequest: URLRequest(
            url: WebUri(entryUri.toString()),
            headers: headers,
          ),
        );
      }
    } catch (_) {
      if (entryUri != null) {
        try {
          await controller.loadUrl(
            urlRequest: URLRequest(
              url: WebUri(entryUri.toString()),
              headers: headers,
            ),
          );
        } catch (_) {
          // Ignore follow-up WebView disposal errors.
        }
      }
    }
  }
}

/// Shared AppBar reload button for auth and challenge WebView screens.
class OfficialWebViewReloadButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final String tooltip;

  const OfficialWebViewReloadButton({
    super.key,
    required this.onPressed,
    this.tooltip = '重新加载',
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: const Icon(Icons.refresh, size: 20),
    );
  }
}

/// Centered in-place recovery panel replacing raw browser error pages on
/// main-frame network, DNS, SSL, or timeout failures.
class OfficialWebViewErrorPanel extends StatelessWidget {
  final OfficialWebViewLoadError error;
  final bool isMirrorScoped;
  final VoidCallback? onReload;
  final String? secondaryLabel;
  final IconData? secondaryIcon;
  final VoidCallback? onSecondaryAction;
  final Key? reloadButtonKey;
  final Key? secondaryButtonKey;

  const OfficialWebViewErrorPanel({
    super.key,
    required this.error,
    required this.isMirrorScoped,
    required this.onReload,
    this.secondaryLabel,
    this.secondaryIcon,
    this.onSecondaryAction,
    this.reloadButtonKey,
    this.secondaryButtonKey,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final detail = error.detailLabel(isMirrorScoped: isMirrorScoped);
    final hasSecondary = secondaryLabel != null && onSecondaryAction != null;

    return ColoredBox(
      color: theme.scaffoldBackgroundColor,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.72,
                    ),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.cloud_off_outlined,
                    size: 28,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  '页面加载失败',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  error.summaryMessage(isMirrorScoped: isMirrorScoped),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  detail,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant.withValues(alpha: 0.72),
                  ),
                ),
                const SizedBox(height: 28),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: reloadButtonKey,
                    onPressed: onReload,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('重新加载'),
                  ),
                ),
                if (hasSecondary) ...[
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      key: secondaryButtonKey,
                      onPressed: onSecondaryAction,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: Icon(secondaryIcon ?? Icons.swap_horiz, size: 18),
                      label: Text(secondaryLabel!),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Dismissible inline status banner for main-frame HTTP 400+ responses.
class OfficialWebViewHttpErrorBanner extends StatelessWidget {
  final OfficialWebViewHttpError error;
  final bool isMirrorScoped;
  final VoidCallback? onReload;
  final String? secondaryLabel;
  final IconData? secondaryIcon;
  final VoidCallback? onSecondaryAction;
  final VoidCallback onDismiss;
  final Key? reloadButtonKey;
  final Key? secondaryButtonKey;
  final Key? dismissButtonKey;

  const OfficialWebViewHttpErrorBanner({
    super.key,
    required this.error,
    required this.isMirrorScoped,
    required this.onReload,
    required this.onDismiss,
    this.secondaryLabel,
    this.secondaryIcon,
    this.onSecondaryAction,
    this.reloadButtonKey,
    this.secondaryButtonKey,
    this.dismissButtonKey,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark
        ? Colors.amber.shade900.withAlpha(110)
        : Colors.amber.shade50;
    final fg = isDark ? Colors.amber.shade200 : Colors.orange.shade900;

    final actions = <Widget>[
      OutlinedButton.icon(
        key: reloadButtonKey,
        onPressed: onReload,
        style: OutlinedButton.styleFrom(
          foregroundColor: fg,
          side: BorderSide(color: fg.withValues(alpha: 0.45)),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          minimumSize: const Size(0, 32),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        icon: const Icon(Icons.refresh, size: 15),
        label: const Text('重新加载', style: TextStyle(fontSize: 12.5)),
      ),
      if (secondaryLabel != null && onSecondaryAction != null)
        OutlinedButton.icon(
          key: secondaryButtonKey,
          onPressed: onSecondaryAction,
          style: OutlinedButton.styleFrom(
            foregroundColor: fg,
            side: BorderSide(color: fg.withValues(alpha: 0.45)),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            minimumSize: const Size(0, 32),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          icon: Icon(secondaryIcon ?? Icons.swap_horiz, size: 15),
          label: Text(secondaryLabel!, style: const TextStyle(fontSize: 12.5)),
        ),
      OfficialWebViewBannerButton(
        key: dismissButtonKey,
        label: '关闭',
        onPressed: onDismiss,
      ),
    ];

    return OfficialWebViewStatusBanner(
      backgroundColor: bg,
      foregroundColor: fg,
      icon: Icons.warning_amber_rounded,
      text: error.bannerMessage(isMirrorScoped: isMirrorScoped),
      actions: actions,
    );
  }
}

/// Keeps [child] (the WebView) mounted while overlaying [OfficialWebViewErrorPanel]
/// whenever [controller] reports a main-frame load error.
class OfficialWebViewRecoveryBody extends StatelessWidget {
  final OfficialWebViewRecoveryController controller;
  final bool isMirrorScoped;
  final VoidCallback? onReload;
  final String? secondaryLabel;
  final IconData? secondaryIcon;
  final VoidCallback? onSecondaryAction;
  final Key? errorPanelKey;
  final Key? reloadButtonKey;
  final Key? secondaryButtonKey;
  final Widget child;

  const OfficialWebViewRecoveryBody({
    super.key,
    required this.controller,
    required this.isMirrorScoped,
    required this.onReload,
    required this.child,
    this.secondaryLabel,
    this.secondaryIcon,
    this.onSecondaryAction,
    this.errorPanelKey,
    this.reloadButtonKey,
    this.secondaryButtonKey,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, webViewChild) {
        final loadError = controller.loadError;
        return Stack(
          fit: StackFit.expand,
          children: [
            webViewChild!,
            if (loadError != null)
              Positioned.fill(
                child: OfficialWebViewErrorPanel(
                  key: errorPanelKey,
                  error: loadError,
                  isMirrorScoped: isMirrorScoped,
                  onReload: onReload,
                  secondaryLabel: secondaryLabel,
                  secondaryIcon: secondaryIcon,
                  onSecondaryAction: onSecondaryAction,
                  reloadButtonKey: reloadButtonKey,
                  secondaryButtonKey: secondaryButtonKey,
                ),
              ),
          ],
        );
      },
      child: child,
    );
  }
}
