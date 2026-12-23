import 'dart:collection' show UnmodifiableListView;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/site_login_screen.dart';

/// Shared WebView security settings, origin resolution, and request-guard
/// helpers for official-site screens (login, comments, and account portal).
class OfficialWebViewConfig {
  OfficialWebViewConfig._();

  static bool isAndroidOperatingSystem(String operatingSystem) =>
      operatingSystem.trim().toLowerCase() == 'android';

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
  final bool reduceMotion;

  const OfficialWebViewProgressBar({
    super.key,
    required this.progress,
    required this.color,
    this.progressBarKey,
    this.staticProgressKey,
    this.reduceMotion = false,
  });

  @override
  Size get preferredSize => const Size.fromHeight(2);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: progress,
      builder: (_, value, _) {
        if (value <= 0 || value >= 1) {
          return const SizedBox(height: 2);
        }
        if (reduceMotion) {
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
