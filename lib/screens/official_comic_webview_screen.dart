import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/comic_info_screen.dart'
    show buildCanonicalWnacgComicUrl;
import 'package:wnacg/screens/components/official_webview_scaffold.dart';
import 'package:wnacg/screens/site_login_screen.dart';

const Key officialComicWebViewScreenKey = ValueKey('official_comic_webview');
const Key officialComicWebViewProgressBarKey = ValueKey(
  'official_comic_webview_progress_bar',
);
const Key officialComicWebViewStaticProgressKey = ValueKey(
  'official_comic_webview_progress_static',
);
const Key officialComicWebViewReloadButtonKey = ValueKey(
  'official_comic_webview_reload_button',
);
const Key officialComicWebViewMenuButtonKey = ValueKey(
  'official_comic_webview_menu_button',
);
const Key officialComicWebViewCopyLinkItemKey = ValueKey(
  'official_comic_webview_copy_link_item',
);
const Key officialComicWebViewClearSiteDataItemKey = ValueKey(
  'official_comic_webview_clear_site_data_item',
);
const Key officialComicWebViewStatusBannerKey = ValueKey(
  'official_comic_webview_status_banner',
);
const Key officialComicWebViewHttpErrorBannerKey = ValueKey(
  'official_comic_webview_http_error_banner',
);
const Key officialComicWebViewErrorPanelKey = ValueKey(
  'official_comic_webview_error_panel',
);
const Key officialComicWebViewErrorReloadButtonKey = ValueKey(
  'official_comic_webview_error_reload_button',
);

/// Pure-Dart URL and navigation policy for [OfficialComicWebViewScreen].
///
/// Enforces same-origin HTTPS browsing on the active public mirror and
/// delegates security checks (cross-origin, non-HTTPS, external schemes,
/// credentials-in-URL, and ad/tracker domains) to [LoginWebViewPolicy].
class OfficialComicWebViewPolicy {
  OfficialComicWebViewPolicy._();

  static bool _isTrustedPublicHttpsOrigin(Uri origin) {
    if (origin.scheme.toLowerCase() != 'https') return false;
    if (origin.host.isEmpty || origin.userInfo.isNotEmpty) return false;
    if (origin.hasPort && origin.port != 443) return false;
    if (origin.hasQuery || origin.hasFragment) return false;
    if (origin.path.isNotEmpty && origin.path != '/') return false;
    return host_config.normalizeValidHttpsHost(origin.toString()) != null;
  }

  /// Builds the canonical comic detail URI for [comicId] on [origin].
  static Uri? buildComicUri({required Uri origin, required int comicId}) {
    if (comicId <= 0 || !_isTrustedPublicHttpsOrigin(origin)) return null;
    final raw = buildCanonicalWnacgComicUrl(
      comicId,
      preferredHost: origin.toString(),
    );
    if (raw == null) return null;
    final parsed = Uri.tryParse(raw);
    if (parsed == null) return null;
    if (evaluateTopLevelNavigation(origin: origin, target: parsed) !=
        WebViewRequestDecision.allow) {
      return null;
    }
    return parsed;
  }

  /// Evaluates whether [target] is permitted as a top-level navigation within
  /// [origin].
  static WebViewRequestDecision evaluateTopLevelNavigation({
    required Uri origin,
    required Uri? target,
  }) {
    if (!_isTrustedPublicHttpsOrigin(origin)) {
      return WebViewRequestDecision.blockNonHttpsOrExternalScheme;
    }
    if (target == null || target.userInfo.isNotEmpty) {
      return WebViewRequestDecision.blockNonHttpsOrExternalScheme;
    }
    return LoginWebViewPolicy.evaluateTopLevelNavigation(
      origin: origin,
      target: target,
    );
  }

  static bool allowsTopLevel({required Uri origin, required Uri? target}) =>
      evaluateTopLevelNavigation(origin: origin, target: target) ==
      WebViewRequestDecision.allow;
}

/// Opens [OfficialComicWebViewScreen] on explicit user action, honoring
/// `disableAnimations` accessibility settings.
Future<void> openOfficialComicWebView(
  BuildContext context, {
  required int comicId,
  String? title,
  String? preferredHost,
  @visibleForTesting String? hostOverride,
  @visibleForTesting String? operatingSystemOverride,
  @visibleForTesting
  Widget Function(BuildContext context, OfficialComicWebViewTestBridge bridge)?
  webViewBuilderForTest,
  @visibleForTesting
  Future<void> Function(Uri origin)? clearOriginCookiesForTest,
  @visibleForTesting Future<void> Function(String text)? copyTextForTest,
}) async {
  final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
  Widget buildScreen(BuildContext _) => OfficialComicWebViewScreen(
    comicId: comicId,
    title: title,
    preferredHost: preferredHost,
    hostOverride: hostOverride,
    operatingSystemOverride: operatingSystemOverride,
    webViewBuilderForTest: webViewBuilderForTest,
    clearOriginCookiesForTest: clearOriginCookiesForTest,
    copyTextForTest: copyTextForTest,
  );
  final Route<void> route = reduceMotion
      ? PageRouteBuilder<void>(
          pageBuilder: (context, animation, secondaryAnimation) =>
              buildScreen(context),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          transitionsBuilder: (context, animation, secondaryAnimation, child) =>
              child,
        )
      : MaterialPageRoute<void>(builder: buildScreen);
  await Navigator.of(context).push<void>(route);
}

/// Test bridge exposing hardened WebView callbacks without touching platform
/// channels or network.
@visibleForTesting
class OfficialComicWebViewTestBridge {
  final Uri initialUri;
  final Uri origin;
  final void Function(double progress) setProgress;
  final Future<NavigationActionPolicy> Function(
    Uri target, {
    bool isForMainFrame,
  })
  handleNavigationAction;
  final Future<void> Function(Uri? url) handleLoadStart;
  final Future<void> Function(Uri? url) handleLoadStop;
  final bool Function(Uri? target) handleCreateWindow;
  final WebResourceResponse? Function(Uri? target, {bool isForMainFrame})
  handleInterceptRequest;
  final void Function({
    bool isForMainFrame,
    WebResourceErrorType? errorType,
    String? description,
    Uri? url,
  })
  reportLoadError;
  final void Function({
    bool isForMainFrame,
    required int statusCode,
    String? reasonPhrase,
    Uri? url,
  })
  reportHttpError;
  final void Function(void Function(Uri? targetUri) onReload)
  registerReloadHandler;

  const OfficialComicWebViewTestBridge({
    required this.initialUri,
    required this.origin,
    required this.setProgress,
    required this.handleNavigationAction,
    required this.handleLoadStart,
    required this.handleLoadStop,
    required this.handleCreateWindow,
    required this.handleInterceptRequest,
    required this.reportLoadError,
    required this.reportHttpError,
    required this.registerReloadHandler,
  });
}

enum _ComicWebViewMenuAction { copyLink, clearSiteData }

enum _ComicWebViewNotice { protected, blockedSecurity }

/// Hardened in-app WebView for inspecting the canonical official comic page on
/// the active mirror with per-origin cookie isolation, popup/ad blocking, and
/// load/HTTP error recovery.
class OfficialComicWebViewScreen extends StatefulWidget {
  final int comicId;
  final String? title;
  final String? preferredHost;
  @visibleForTesting
  final String? hostOverride;
  @visibleForTesting
  final String? operatingSystemOverride;
  @visibleForTesting
  final Widget Function(
    BuildContext context,
    OfficialComicWebViewTestBridge bridge,
  )?
  webViewBuilderForTest;
  @visibleForTesting
  final Future<void> Function(Uri origin)? clearOriginCookiesForTest;
  @visibleForTesting
  final Future<void> Function(String text)? copyTextForTest;

  const OfficialComicWebViewScreen({
    super.key,
    required this.comicId,
    this.title,
    this.preferredHost,
    this.hostOverride,
    this.operatingSystemOverride,
    this.webViewBuilderForTest,
    this.clearOriginCookiesForTest,
    this.copyTextForTest,
  });

  @override
  State<OfficialComicWebViewScreen> createState() =>
      _OfficialComicWebViewScreenState();
}

class _OfficialComicWebViewScreenState
    extends State<OfficialComicWebViewScreen> {
  final ValueNotifier<double> _progress = ValueNotifier<double>(0);
  final OfficialWebViewRecoveryController _recovery =
      OfficialWebViewRecoveryController();
  InAppWebViewController? _controller;
  void Function(Uri? targetUri)? _testReloadHandler;
  LoginWebViewPopupGuard? _popupGuard;
  Uri? _originUri;
  Uri? _targetUri;
  String? _configError;
  late final String _os;
  _ComicWebViewNotice _notice = _ComicWebViewNotice.protected;
  bool _clearingSiteData = false;

  bool get _webViewSupported =>
      LoginWebViewPolicy.isSupportedOperatingSystem(_os);

  @override
  void initState() {
    super.initState();
    _os = widget.operatingSystemOverride ?? Platform.operatingSystem;
    if (widget.comicId <= 0) {
      _configError = '作品编号无效，无法在网页中查看';
      return;
    }
    final origin = OfficialWebViewConfig.resolveOrigin(
      hostOverride: widget.hostOverride ?? widget.preferredHost,
      requireValidPublicHttpsHost: true,
    );
    if (origin == null) {
      _configError = '当前分流不是有效的公共 HTTPS 站点来源，已拒绝打开网页';
      return;
    }
    final target = OfficialComicWebViewPolicy.buildComicUri(
      origin: origin,
      comicId: widget.comicId,
    );
    if (target == null) {
      _configError = '作品网页地址无效，已拒绝打开';
      return;
    }
    _originUri = origin;
    _targetUri = target;
    _popupGuard = LoginWebViewPopupGuard(origin: origin);
  }

  @override
  void dispose() {
    _progress.dispose();
    _recovery.dispose();
    super.dispose();
  }

  void _setNotice(_ComicWebViewNotice notice) {
    if (!mounted || _notice == notice) return;
    setState(() => _notice = notice);
  }

  void _showFeedback(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<NavigationActionPolicy> _handleNavigationAction({
    required Uri origin,
    required Uri? target,
    required bool isForMainFrame,
  }) async {
    try {
      final guard = _popupGuard;
      if (guard == null) return NavigationActionPolicy.CANCEL;
      final guardPolicy = guard.evaluateNavigationAction(
        target: target,
        isForMainFrame: isForMainFrame,
      );
      if (guardPolicy != NavigationActionPolicy.ALLOW) {
        if (isForMainFrame) _setNotice(_ComicWebViewNotice.blockedSecurity);
        return NavigationActionPolicy.CANCEL;
      }
      if (!isForMainFrame) {
        final allowed = OfficialComicWebViewPolicy.allowsTopLevel(
          origin: origin,
          target: target,
        );
        return allowed
            ? NavigationActionPolicy.ALLOW
            : NavigationActionPolicy.CANCEL;
      }

      final decision = OfficialComicWebViewPolicy.evaluateTopLevelNavigation(
        origin: origin,
        target: target,
      );
      if (decision == WebViewRequestDecision.allow) {
        _setNotice(_ComicWebViewNotice.protected);
        return NavigationActionPolicy.ALLOW;
      }
      _setNotice(_ComicWebViewNotice.blockedSecurity);
      return NavigationActionPolicy.CANCEL;
    } catch (_) {
      if (isForMainFrame) _setNotice(_ComicWebViewNotice.blockedSecurity);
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
      _setNotice(_ComicWebViewNotice.blockedSecurity);
      return;
    }
    if (!OfficialComicWebViewPolicy.allowsTopLevel(
      origin: origin,
      target: url,
    )) {
      if (isStart) await controller?.stopLoading();
      _setNotice(_ComicWebViewNotice.blockedSecurity);
      return;
    }
    _setNotice(_ComicWebViewNotice.protected);
    if (isStart && _recovery.hasLoadError) {
      _recovery.clearErrors();
    }
  }

  bool _handleCreateWindow(Uri? target) {
    return OfficialWebViewConfig.handleCreateWindowFailClosed(
      popupGuard: _popupGuard,
      target: target,
      onBlocked: () => _setNotice(_ComicWebViewNotice.blockedSecurity),
    );
  }

  WebResourceResponse? _evaluateInterceptedRequest({
    required Uri origin,
    required Uri? target,
    required bool isForMainFrame,
  }) {
    if (isForMainFrame && target.toString().toLowerCase() == 'about:blank') {
      return null;
    }
    if (OfficialComicWebViewPolicy.allowsTopLevel(
      origin: origin,
      target: target,
    )) {
      return null;
    }
    return LoginWebViewPolicy.buildBlockedSubresourceResponse();
  }

  Future<void> _reload() async {
    _setNotice(_ComicWebViewNotice.protected);
    await _recovery.reload(
      controller: _controller,
      entryUri: _targetUri,
      onTestReload: () => _testReloadHandler?.call(null),
    );
  }

  Future<void> _loadCanonicalPage() async {
    final target = _targetUri;
    final origin = _originUri;
    if (target == null || origin == null) return;
    _recovery.clearErrors();
    _setNotice(_ComicWebViewNotice.protected);
    final controller = _controller;
    if (controller != null) {
      await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(target.toString())),
      );
    } else {
      _testReloadHandler?.call(target);
    }
  }

  Future<void> _copyLink() async {
    final target = _targetUri;
    if (target == null) return;
    final text = target.toString();
    var copied = false;
    try {
      final copyOverride = widget.copyTextForTest;
      if (copyOverride != null) {
        await copyOverride(text);
      } else {
        await Clipboard.setData(ClipboardData(text: text));
      }
      copied = true;
    } on PlatformException {
      // Clipboard unavailable.
    } on MissingPluginException {
      // Platform does not support clipboard.
    }
    if (!mounted) return;
    _showFeedback(copied ? '已复制链接' : '无法复制链接');
  }

  Future<void> _clearCurrentOriginSiteData() async {
    final origin = _originUri;
    if (origin == null || _clearingSiteData) return;
    setState(() => _clearingSiteData = true);
    try {
      final clearForTest = widget.clearOriginCookiesForTest;
      if (clearForTest != null) {
        await clearForTest(origin);
      } else {
        await CookieManager.instance().deleteCookies(url: WebUri('$origin/'));
      }
    } catch (_) {
      // Best-effort origin-scoped cleanup; never clear all cookies or log values.
    } finally {
      if (mounted) {
        setState(() => _clearingSiteData = false);
      }
    }
    if (!mounted) return;
    _showFeedback('已清除当前站点数据，正在重新加载');
    await _loadCanonicalPage();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final actionFg = OfficialWebViewConfig.appBarActionForeground(theme);
    final reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final origin = _originUri;
    final canMountWebView =
        _configError == null &&
        origin != null &&
        _targetUri != null &&
        _webViewSupported;
    final displayTitle = (widget.title ?? '').trim().isNotEmpty
        ? widget.title!.trim()
        : '在网页中查看';

    return Scaffold(
      key: officialComicWebViewScreenKey,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (origin != null)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.lock_outline,
                    size: 12,
                    color: actionFg.withValues(alpha: 0.78),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      origin.host,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: actionFg.withValues(alpha: 0.78),
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
        actions: [
          if (canMountWebView)
            OfficialWebViewReloadButton(
              key: officialComicWebViewReloadButtonKey,
              onPressed: _clearingSiteData ? null : () => unawaited(_reload()),
            ),
          if (_targetUri != null)
            PopupMenuButton<_ComicWebViewMenuAction>(
              key: officialComicWebViewMenuButtonKey,
              tooltip: '更多操作',
              onSelected: (action) {
                switch (action) {
                  case _ComicWebViewMenuAction.copyLink:
                    unawaited(_copyLink());
                  case _ComicWebViewMenuAction.clearSiteData:
                    unawaited(_clearCurrentOriginSiteData());
                }
              },
              itemBuilder: (menuContext) =>
                  <PopupMenuEntry<_ComicWebViewMenuAction>>[
                    const PopupMenuItem<_ComicWebViewMenuAction>(
                      key: officialComicWebViewCopyLinkItemKey,
                      value: _ComicWebViewMenuAction.copyLink,
                      child: Text('复制链接'),
                    ),
                    PopupMenuItem<_ComicWebViewMenuAction>(
                      key: officialComicWebViewClearSiteDataItemKey,
                      value: _ComicWebViewMenuAction.clearSiteData,
                      enabled: canMountWebView && !_clearingSiteData,
                      child: const Text('清除当前站点数据'),
                    ),
                  ],
            ),
        ],
        bottom: canMountWebView
            ? OfficialWebViewProgressBar(
                progress: _progress,
                color: actionFg,
                progressBarKey: officialComicWebViewProgressBarKey,
                staticProgressKey: officialComicWebViewStaticProgressKey,
                reduceMotion: reduceMotion,
              )
            : null,
      ),
      body: Column(
        children: [
          if (canMountWebView) _buildStatusBanner(context, origin),
          if (canMountWebView)
            ListenableBuilder(
              listenable: _recovery,
              builder: (context, _) {
                final httpError = _recovery.httpError;
                if (httpError == null) return const SizedBox.shrink();
                return OfficialWebViewHttpErrorBanner(
                  key: officialComicWebViewHttpErrorBannerKey,
                  error: httpError,
                  isMirrorScoped: true,
                  onReload: () => unawaited(_reload()),
                  onDismiss: _recovery.dismissHttpError,
                );
              },
            ),
          Expanded(child: _buildBody(context)),
        ],
      ),
    );
  }

  Widget _buildStatusBanner(BuildContext context, Uri origin) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    if (_notice == _ComicWebViewNotice.blockedSecurity) {
      return OfficialWebViewStatusBanner(
        key: officialComicWebViewStatusBannerKey,
        backgroundColor: isDark
            ? Colors.red.shade900.withAlpha(140)
            : Colors.red.shade50,
        foregroundColor: isDark ? Colors.red.shade200 : Colors.red.shade800,
        icon: Icons.shield_outlined,
        text: '已拦截跨站、弹窗、外部协议或非 HTTPS 请求',
        trailing: OfficialWebViewBannerButton(
          label: '返回作品页',
          onPressed: () => unawaited(_loadCanonicalPage()),
        ),
      );
    }
    return OfficialWebViewStatusBanner(
      key: officialComicWebViewStatusBannerKey,
      backgroundColor: Colors.blueGrey.withAlpha(22),
      foregroundColor: theme.textTheme.bodySmall?.color ?? Colors.blueGrey,
      icon: Icons.verified_user_outlined,
      text: '同源保护已启用：仅加载 ${origin.host} 的 HTTPS 页面，Cookie 按站点隔离',
    );
  }

  Widget _buildBody(BuildContext context) {
    final configError = _configError;
    if (configError != null) {
      return OfficialWebViewConfigMessage(message: configError);
    }
    final origin = _originUri;
    final target = _targetUri;
    if (origin == null || target == null) {
      return const OfficialWebViewConfigMessage(
        message: '当前分流不是有效的公共 HTTPS 站点来源，已拒绝打开网页',
      );
    }
    if (!_webViewSupported) {
      return const OfficialWebViewConfigMessage(
        message: '当前系统未启用内置网页视图，请在 Android、iOS、macOS 或 Windows 上使用「在网页中查看」',
      );
    }
    return OfficialWebViewRecoveryBody(
      controller: _recovery,
      isMirrorScoped: true,
      onReload: () => unawaited(_reload()),
      errorPanelKey: officialComicWebViewErrorPanelKey,
      reloadButtonKey: officialComicWebViewErrorReloadButtonKey,
      child: _buildWebView(origin, target),
    );
  }

  Widget _buildWebView(Uri origin, Uri target) {
    final testBuilder = widget.webViewBuilderForTest;
    if (testBuilder != null) {
      return testBuilder(
        context,
        OfficialComicWebViewTestBridge(
          initialUri: target,
          origin: origin,
          setProgress: (value) => _progress.value = value,
          handleNavigationAction: (uri, {bool isForMainFrame = true}) =>
              _handleNavigationAction(
                origin: origin,
                target: uri,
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
          handleCreateWindow: _handleCreateWindow,
          handleInterceptRequest: (uri, {bool isForMainFrame = false}) =>
              _evaluateInterceptedRequest(
                origin: origin,
                target: uri,
                isForMainFrame: isForMainFrame,
              ),
          reportLoadError:
              ({
                bool isForMainFrame = true,
                WebResourceErrorType? errorType,
                String? description,
                Uri? url,
              }) {
                _recovery.handleReceivedError(
                  isForMainFrame: isForMainFrame,
                  errorType: errorType,
                  description: description,
                  url: url ?? target,
                );
              },
          reportHttpError:
              ({
                bool isForMainFrame = true,
                required int statusCode,
                String? reasonPhrase,
                Uri? url,
              }) {
                _recovery.handleReceivedHttpError(
                  isForMainFrame: isForMainFrame,
                  statusCode: statusCode,
                  reasonPhrase: reasonPhrase,
                  url: url ?? target,
                );
              },
          registerReloadHandler: (handler) => _testReloadHandler = handler,
        ),
      );
    }

    final settings = OfficialWebViewConfig.buildHardenedSettings(
      operatingSystem: _os,
    );
    // Comic pages must not inherit login-only verification exceptions.
    if (LoginWebViewPolicy.usesContentBlockers(_os)) {
      settings.contentBlockers = settings.contentBlockers
          ?.where((rule) => rule.action.type == ContentBlockerActionType.BLOCK)
          .toList();
    }
    return InAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(target.toString())),
      initialUserScripts: OfficialWebViewConfig.buildInitialUserScripts(
        origin: origin,
        operatingSystem: _os,
      ),
      initialSettings: settings,
      onWebViewCreated: (controller) {
        _controller = controller;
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
      onReceivedError: (_, request, error) {
        _recovery.handleReceivedError(
          isForMainFrame: request.isForMainFrame == true,
          errorType: error.type,
          description: error.description,
          url: request.url,
        );
      },
      onReceivedHttpError: (_, request, response) {
        _recovery.handleReceivedHttpError(
          isForMainFrame: request.isForMainFrame == true,
          statusCode: response.statusCode,
          reasonPhrase: response.reasonPhrase,
          url: request.url,
        );
      },
      onCreateWindow: (_, action) async =>
          _handleCreateWindow(action.request.url),
      shouldOverrideUrlLoading: (_, action) => _handleNavigationAction(
        origin: origin,
        target: action.request.url,
        isForMainFrame: action.isForMainFrame != false,
      ),
      shouldInterceptRequest:
          LoginWebViewPolicy.usesDartRequestInterception(_os)
          ? (_, request) async {
              try {
                return _evaluateInterceptedRequest(
                  origin: origin,
                  target: request.url,
                  isForMainFrame: request.isForMainFrame == true,
                );
              } catch (_) {
                return LoginWebViewPolicy.buildBlockedSubresourceResponse();
              }
            }
          : null,
    );
  }
}
