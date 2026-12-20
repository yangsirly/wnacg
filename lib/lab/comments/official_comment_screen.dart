import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/screens/site_login_screen.dart';

const Key officialCommentScreenKey = ValueKey('official_comment_screen');
const Key officialCommentStatusBarKey = ValueKey(
  'official_comment_status_bar',
);
const Key officialCommentReturnButtonKey = ValueKey(
  'official_comment_return_button',
);
const Key officialCommentRetryButtonKey = ValueKey(
  'official_comment_retry_button',
);
const Key officialCommentProgressBarKey = ValueKey(
  'official_comment_progress_bar',
);
const Key officialCommentStaticProgressKey = ValueKey(
  'official_comment_progress_static',
);

/// 官网移动评论区页面范围。
enum OfficialCommentNavigationScope {
  commentIndex,
  commentPagination,
  loginFlow,
  disallowedBrowsing,
  blockedBySecurityPolicy,
}

/// 纯 Dart 顶层导航策略：严格限定当前分流来源的评论区页面、已核实的分页
/// 片段与必要登录/验证流程，复用登录 WebView 的跨站/广告/非 HTTPS 拦截。
class OfficialCommentPolicy {
  OfficialCommentPolicy._();

  static const Set<String> _paginationParamKeys = <String>{
    'ctl',
    'act',
    'aid',
    'sort',
    'page',
  };

  static String? commentIndexPath(int comicId) {
    if (comicId <= 0) return null;
    return '/comment-index-aid-$comicId.html';
  }

  static bool _isTrustedOrigin(Uri origin) {
    if (origin.scheme.toLowerCase() != 'https') return false;
    if (origin.host.isEmpty || origin.userInfo.isNotEmpty) return false;
    if (origin.hasPort && origin.port != 443) return false;
    if (origin.hasQuery || origin.hasFragment) return false;
    if (origin.path.isNotEmpty && origin.path != '/') return false;
    return host_config.normalizeValidHttpsHost(origin.toString()) != null;
  }

  static Uri? buildCommentUri({required Uri origin, required int comicId}) {
    if (!_isTrustedOrigin(origin)) return null;
    final path = commentIndexPath(comicId);
    if (path == null) return null;
    return Uri(
      scheme: 'https',
      host: origin.host.toLowerCase(),
      path: path,
    );
  }

  static OfficialCommentNavigationScope evaluateTopLevelNavigation({
    required Uri origin,
    required Uri? target,
    required int comicId,
  }) {
    if (!_isTrustedOrigin(origin)) {
      return OfficialCommentNavigationScope.blockedBySecurityPolicy;
    }
    if (target == null || target.userInfo.isNotEmpty) {
      return OfficialCommentNavigationScope.blockedBySecurityPolicy;
    }
    final securityDecision = LoginWebViewPolicy.evaluateTopLevelNavigation(
      origin: origin,
      target: target,
    );
    if (securityDecision != WebViewRequestDecision.allow) {
      return OfficialCommentNavigationScope.blockedBySecurityPolicy;
    }
    final indexPath = commentIndexPath(comicId);
    if (indexPath != null &&
        target.path == indexPath &&
        target.query.isEmpty) {
      return OfficialCommentNavigationScope.commentIndex;
    }
    if (indexPath != null && _isCommentPagination(target, comicId)) {
      return OfficialCommentNavigationScope.commentPagination;
    }
    final loginScope = LoginWebViewPolicy.evaluateLoginPageScope(
      origin: origin,
      target: target,
      entryPath: account.verifiedLoginPath,
    );
    if (loginScope == LoginPageNavigationScope.loginFlow) {
      return OfficialCommentNavigationScope.loginFlow;
    }
    return OfficialCommentNavigationScope.disallowedBrowsing;
  }

  static bool _isCommentPagination(Uri target, int comicId) {
    if (target.path != '/') return false;
    if (!target.hasQuery || target.query.isEmpty) return false;
    final Map<String, List<String>> params;
    try {
      params = target.queryParametersAll;
    } catch (_) {
      return false;
    }
    for (final entry in params.entries) {
      if (!_paginationParamKeys.contains(entry.key)) return false;
      if (entry.value.length != 1) return false;
    }
    if (params['ctl']?.single != 'comment') return false;
    if (params['act']?.single != 'frag') return false;
    if (params['aid']?.single != '$comicId') return false;
    final sort = params['sort']?.single;
    if (sort != null && sort != 'hot' && sort != 'new') return false;
    final page = params['page']?.single;
    if (page != null) {
      final parsed = int.tryParse(page);
      if (parsed == null || parsed < 1) return false;
    }
    return true;
  }

  static bool isCommentPageScope(OfficialCommentNavigationScope scope) =>
      scope == OfficialCommentNavigationScope.commentIndex ||
      scope == OfficialCommentNavigationScope.commentPagination;

  static bool allowsTopLevel(OfficialCommentNavigationScope scope) =>
      isCommentPageScope(scope) ||
      scope == OfficialCommentNavigationScope.loginFlow;
}

/// 仅在用户主动触发时打开内置官网移动评论区页面。
Future<void> openOfficialComments(BuildContext context, int comicId) async {
  final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
  final Route<void> route = reduceMotion
      ? PageRouteBuilder<void>(
          pageBuilder: (context, animation, secondaryAnimation) =>
              OfficialCommentScreen(comicId: comicId),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          transitionsBuilder: (context, animation, secondaryAnimation, child) =>
              child,
        )
      : MaterialPageRoute<void>(
          builder: (context) => OfficialCommentScreen(comicId: comicId),
        );
  await Navigator.of(context).push<void>(route);
}

/// 面向测试的 WebView 桥接，不触发平台通道或网络。
@visibleForTesting
class OfficialCommentWebViewTestBridge {
  final Uri initialUri;
  final void Function(double progress) setProgress;
  final Future<NavigationActionPolicy> Function(
    Uri target, {
    bool isForMainFrame,
  })
  handleNavigationAction;
  final Future<void> Function(Uri? url) handleLoadStart;
  final Future<void> Function(Uri? url) handleLoadStop;
  final bool Function(Uri? target) handleCreateWindow;
  final void Function() reportLoadError;
  final void Function(VoidCallback onReloadCommentPage) registerReloadHandler;

  const OfficialCommentWebViewTestBridge({
    required this.initialUri,
    required this.setProgress,
    required this.handleNavigationAction,
    required this.handleLoadStart,
    required this.handleLoadStop,
    required this.handleCreateWindow,
    required this.reportLoadError,
    required this.registerReloadHandler,
  });
}

enum _CommentNotice { hint, login, blocked, security, loadError }

/// 内置官网移动评论区：复用已安装 WebView 的会话与 Cookie 容器，不读取、
/// 不清空、不传输任何凭据，也不自动点击或假设发布成功。
class OfficialCommentScreen extends StatefulWidget {
  final int comicId;
  @visibleForTesting
  final String? hostOverride;
  @visibleForTesting
  final String? operatingSystemOverride;
  @visibleForTesting
  final Widget Function(
    BuildContext context,
    OfficialCommentWebViewTestBridge bridge,
  )?
  webViewBuilderForTest;

  const OfficialCommentScreen({
    super.key,
    required this.comicId,
    this.hostOverride,
    this.operatingSystemOverride,
    this.webViewBuilderForTest,
  });

  @override
  State<OfficialCommentScreen> createState() => _OfficialCommentScreenState();
}

class _OfficialCommentScreenState extends State<OfficialCommentScreen> {
  final ValueNotifier<double> _progress = ValueNotifier<double>(0);
  InAppWebViewController? _controller;
  VoidCallback? _testReloadHandler;
  LoginWebViewPopupGuard? _popupGuard;
  Uri? _originUri;
  String? _configError;
  late final String _os;
  _CommentNotice _notice = _CommentNotice.hint;

  bool get _isAndroid => _os.trim().toLowerCase() == 'android';
  bool get _webViewSupported =>
      LoginWebViewPolicy.isSupportedOperatingSystem(_os);
  bool get _usesDartIntercept =>
      LoginWebViewPolicy.usesDartRequestInterception(_os);
  bool get _usesContentBlockers => LoginWebViewPolicy.usesContentBlockers(_os);

  @override
  void initState() {
    super.initState();
    _os = widget.operatingSystemOverride ?? Platform.operatingSystem;
    if (widget.comicId <= 0) {
      _configError = '作品编号无效，无法打开评论区';
      return;
    }
    final origin = _resolveOrigin();
    if (origin == null) {
      _configError = '当前分流不是有效的 HTTPS 站点来源，已拒绝打开评论区';
      return;
    }
    _originUri = origin;
    _popupGuard = LoginWebViewPopupGuard(origin: origin);
  }

  Uri? _resolveOrigin() {
    String? raw;
    if (widget.hostOverride != null) {
      raw = widget.hostOverride;
    } else {
      try {
        raw = host_config.host;
      } catch (_) {
        raw = host_config.defaultSiteHost;
      }
    }
    if (raw == null || raw.trim().isEmpty) return null;
    final normalized = host_config.normalizeValidHttpsHost(raw);
    if (normalized == null) return null;
    final parsed = Uri.tryParse(normalized);
    if (parsed == null ||
        parsed.scheme.toLowerCase() != 'https' ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty ||
        parsed.hasQuery ||
        parsed.hasFragment ||
        (parsed.hasPort && parsed.port != 443) ||
        (parsed.path.isNotEmpty && parsed.path != '/')) {
      return null;
    }
    return Uri(scheme: 'https', host: parsed.host.toLowerCase());
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  void _setNotice(_CommentNotice notice) {
    if (!mounted || _notice == notice) return;
    setState(() => _notice = notice);
  }

  void _handleLoadFailure(Object? errorDescription) {
    final text = '${errorDescription ?? ''}'.toLowerCase();
    if (text.contains('err_aborted') ||
        text.contains('cancelled') ||
        text.contains('canceled')) {
      return;
    }
    if (_notice == _CommentNotice.blocked ||
        _notice == _CommentNotice.security) {
      return;
    }
    _setNotice(_CommentNotice.loadError);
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
        if (isForMainFrame) _setNotice(_CommentNotice.security);
        return NavigationActionPolicy.CANCEL;
      }
      if (!isForMainFrame) return NavigationActionPolicy.ALLOW;

      final scope = OfficialCommentPolicy.evaluateTopLevelNavigation(
        origin: origin,
        target: target,
        comicId: widget.comicId,
      );
      switch (scope) {
        case OfficialCommentNavigationScope.commentIndex:
        case OfficialCommentNavigationScope.commentPagination:
          _setNotice(_CommentNotice.hint);
          return NavigationActionPolicy.ALLOW;
        case OfficialCommentNavigationScope.loginFlow:
          _setNotice(_CommentNotice.login);
          return NavigationActionPolicy.ALLOW;
        case OfficialCommentNavigationScope.disallowedBrowsing:
          _setNotice(_CommentNotice.blocked);
          return NavigationActionPolicy.CANCEL;
        case OfficialCommentNavigationScope.blockedBySecurityPolicy:
          _setNotice(_CommentNotice.security);
          return NavigationActionPolicy.CANCEL;
      }
    } catch (_) {
      if (isForMainFrame) _setNotice(_CommentNotice.security);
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
      _setNotice(_CommentNotice.security);
      return;
    }
    final scope = OfficialCommentPolicy.evaluateTopLevelNavigation(
      origin: origin,
      target: url,
      comicId: widget.comicId,
    );
    switch (scope) {
      case OfficialCommentNavigationScope.commentIndex:
      case OfficialCommentNavigationScope.commentPagination:
        _setNotice(_CommentNotice.hint);
        return;
      case OfficialCommentNavigationScope.loginFlow:
        _setNotice(_CommentNotice.login);
        return;
      case OfficialCommentNavigationScope.disallowedBrowsing:
        if (isStart) await controller?.stopLoading();
        _setNotice(_CommentNotice.blocked);
        return;
      case OfficialCommentNavigationScope.blockedBySecurityPolicy:
        if (isStart) await controller?.stopLoading();
        _setNotice(_CommentNotice.security);
        return;
    }
  }

  bool _handleCreateWindow(Uri? target) {
    try {
      final allowed = _popupGuard?.handleCreateWindow(target) ?? false;
      if (!allowed) _setNotice(_CommentNotice.security);
      return allowed;
    } catch (_) {
      _setNotice(_CommentNotice.security);
      return false;
    }
  }

  Future<void> _loadCommentPage(
    InAppWebViewController? controller,
    Uri origin,
  ) async {
    final target = OfficialCommentPolicy.buildCommentUri(
      origin: origin,
      comicId: widget.comicId,
    );
    if (!mounted ||
        target == null ||
        LoginWebViewPolicy.evaluateTopLevelNavigation(
              origin: origin,
              target: target,
            ) !=
            WebViewRequestDecision.allow) {
      return;
    }
    if (controller != null) {
      await controller.loadUrl(
        urlRequest: URLRequest(url: WebUri(target.toString())),
      );
    } else {
      _testReloadHandler?.call();
    }
  }

  Future<void> _reloadCommentPage() async {
    final origin = _originUri;
    if (origin == null || widget.comicId <= 0) return;
    _setNotice(_CommentNotice.hint);
    await _loadCommentPage(_controller, origin);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final actionFg =
        theme.appBarTheme.foregroundColor ??
        (theme.useMaterial3
            ? theme.colorScheme.onSurface
            : theme.colorScheme.onPrimary);
    final reduceMotion = MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final showStatus =
        _configError == null && _originUri != null && _webViewSupported;

    return Scaffold(
      key: officialCommentScreenKey,
      appBar: AppBar(
        title: const Text(
          '官网评论区',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(2),
          child: ValueListenableBuilder<double>(
            valueListenable: _progress,
            builder: (_, value, _) {
              if (value <= 0 || value >= 1) {
                return const SizedBox(height: 2);
              }
              if (reduceMotion) {
                return SizedBox(
                  key: officialCommentStaticProgressKey,
                  height: 2,
                  child: ColoredBox(color: actionFg),
                );
              }
              return LinearProgressIndicator(
                key: officialCommentProgressBarKey,
                value: value,
                minHeight: 2,
                backgroundColor: Colors.transparent,
                valueColor: AlwaysStoppedAnimation<Color>(actionFg),
              );
            },
          ),
        ),
      ),
      body: Column(
        children: [
          if (showStatus) _buildStatusBar(context),
          Expanded(child: _buildBody(context)),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final configError = _configError;
    if (configError != null) {
      return _buildConfigMessage(context, configError);
    }
    final origin = _originUri;
    if (origin == null) {
      return _buildConfigMessage(
        context,
        '当前分流不是有效的 HTTPS 站点来源，已拒绝打开评论区',
      );
    }
    if (!_webViewSupported) {
      return _buildConfigMessage(
        context,
        '当前系统未启用内置评论区页面，请在 Android、iOS、macOS 或 Windows 上打开官网评论区',
      );
    }
    return _buildWebView(origin);
  }

  Widget _buildConfigMessage(BuildContext context, String message) {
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

  Widget _buildStatusBar(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final String text;
    final Color bg;
    final Color fg;
    final IconData icon;
    Widget? trailing;

    switch (_notice) {
      case _CommentNotice.hint:
        text = '官网移动页面：发布、回复与点赞请自行操作，结果以官网为准';
        bg = Colors.blueGrey.withAlpha(22);
        fg = theme.textTheme.bodySmall?.color ?? Colors.blueGrey;
        icon = Icons.lock_outline;
        break;
      case _CommentNotice.login:
        text = '官网要求登录或验证，请在页面内完成；完成后点「返回评论区」';
        bg = isDark ? Colors.teal.shade900.withAlpha(140) : Colors.teal.shade50;
        fg = isDark ? Colors.teal.shade200 : Colors.teal.shade800;
        icon = Icons.verified_user_outlined;
        trailing = _buildBannerButton(
          key: officialCommentReturnButtonKey,
          label: '返回评论区',
          onPressed: _reloadCommentPage,
        );
        break;
      case _CommentNotice.blocked:
        text = '已拦截评论区以外的页面，请点「返回评论区」继续';
        bg = isDark ? Colors.amber.shade900.withAlpha(110) : Colors.amber.shade50;
        fg = isDark ? Colors.amber.shade200 : Colors.orange.shade900;
        icon = Icons.block_outlined;
        trailing = _buildBannerButton(
          key: officialCommentReturnButtonKey,
          label: '返回评论区',
          onPressed: _reloadCommentPage,
        );
        break;
      case _CommentNotice.security:
        text = '已拦截跨站、弹窗或非 HTTPS 请求';
        bg = isDark ? Colors.red.shade900.withAlpha(140) : Colors.red.shade50;
        fg = isDark ? Colors.red.shade200 : Colors.red.shade800;
        icon = Icons.shield_outlined;
        trailing = _buildBannerButton(
          key: officialCommentReturnButtonKey,
          label: '返回评论区',
          onPressed: _reloadCommentPage,
        );
        break;
      case _CommentNotice.loadError:
        text = '页面加载失败，请检查网络后重试';
        bg = isDark ? Colors.red.shade900.withAlpha(140) : Colors.red.shade50;
        fg = isDark ? Colors.red.shade200 : Colors.red.shade800;
        icon = Icons.error_outline;
        trailing = _buildBannerButton(
          key: officialCommentRetryButtonKey,
          label: '重试',
          onPressed: _reloadCommentPage,
        );
        break;
    }

    return Container(
      key: officialCommentStatusBarKey,
      width: double.infinity,
      color: bg,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(
        children: [
          Icon(icon, size: 15, color: fg),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: fg, height: 1.3),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }

  Widget _buildBannerButton({
    required Key key,
    required String label,
    required VoidCallback onPressed,
  }) {
    return TextButton(
      key: key,
      onPressed: onPressed,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        minimumSize: const Size(0, 28),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(label, style: const TextStyle(fontSize: 12)),
    );
  }

  Widget _buildWebView(Uri origin) {
    final commentUri = OfficialCommentPolicy.buildCommentUri(
      origin: origin,
      comicId: widget.comicId,
    );
    if (commentUri == null) {
      return _buildConfigMessage(context, '评论页地址无效，已拒绝打开');
    }
    final testBuilder = widget.webViewBuilderForTest;
    if (testBuilder != null) {
      return testBuilder(
        context,
        OfficialCommentWebViewTestBridge(
          initialUri: commentUri,
          setProgress: (value) => _progress.value = value,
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
          handleCreateWindow: _handleCreateWindow,
          reportLoadError: () => _handleLoadFailure(null),
          registerReloadHandler: (handler) => _testReloadHandler = handler,
        ),
      );
    }

    return InAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(commentUri.toString())),
      initialUserScripts: LoginWebViewPopupGuard.buildInitialUserScripts(
        origin: origin,
        operatingSystem: _os,
      ),
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        userAgent: account.accountDefaultUserAgent,
        domStorageEnabled: true,
        thirdPartyCookiesEnabled: false,
        allowsInlineMediaPlayback: true,
        mediaPlaybackRequiresUserGesture: true,
        javaScriptCanOpenWindowsAutomatically: false,
        // Android 仅在 supportMultipleWindows 为 true 时回调 onCreateWindow。
        supportMultipleWindows: _isAndroid,
        regexToCancelSubFramesLoading: _isAndroid
            ? LoginWebViewPolicy.androidSubframeCancelUrlRegex
            : null,
        mixedContentMode: _isAndroid
            ? MixedContentMode.MIXED_CONTENT_NEVER_ALLOW
            : null,
        useShouldOverrideUrlLoading: true,
        useShouldInterceptRequest: _usesDartIntercept,
        allowFileAccess: false,
        allowContentAccess: false,
        allowFileAccessFromFileURLs: false,
        allowUniversalAccessFromFileURLs: false,
        geolocationEnabled: false,
        contentBlockers: _usesContentBlockers
            ? LoginWebViewPolicy.buildIosMacOsContentBlockers()
            : const <ContentBlocker>[],
      ),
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
        if (request.isForMainFrame == true) {
          _handleLoadFailure(error.description);
        }
      },
      onCreateWindow: (_, action) async =>
          _handleCreateWindow(action.request.url),
      shouldOverrideUrlLoading: (_, action) => _handleNavigationAction(
        origin: origin,
        target: action.request.url,
        isForMainFrame: action.isForMainFrame != false,
      ),
      shouldInterceptRequest: _usesDartIntercept
          ? (_, request) async {
              try {
                if (!_isAndroid) {
                  // Windows WebView2 将全部请求标记为主框架，按子资源白名单过滤；
                  // 顶层路径限制由 shouldOverrideUrlLoading/onLoadStart 兜底。
                  return LoginWebViewPolicy.interceptSubresourceRequest(
                    origin: origin,
                    target: request.url,
                  );
                }
                final isMainFrame = request.isForMainFrame == true;
                if (!isMainFrame) {
                  return LoginWebViewPolicy.interceptSubresourceRequest(
                    origin: origin,
                    target: request.url,
                  );
                }
                final target = request.url;
                if (target.toString().toLowerCase() == 'about:blank') {
                  return null;
                }
                final scope = OfficialCommentPolicy.evaluateTopLevelNavigation(
                  origin: origin,
                  target: target,
                  comicId: widget.comicId,
                );
                if (OfficialCommentPolicy.allowsTopLevel(scope)) return null;
                return LoginWebViewPolicy.buildBlockedSubresourceResponse();
              } catch (_) {
                return LoginWebViewPolicy.buildBlockedSubresourceResponse();
              }
            }
          : null,
    );
  }
}
