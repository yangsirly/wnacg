import 'dart:async' show unawaited;
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/configs/host.dart' as host_config;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/screens/components/official_webview_scaffold.dart';
import 'package:wnacg/screens/site_login_screen.dart';
import 'package:wnacg/lab/comments/official_comment_screen.dart';

const Key officialAccountScreenKey = ValueKey('official_account_screen');
const Key officialAccountEditProfileButtonKey = ValueKey(
  'official_account_edit_profile_button',
);
const Key officialAccountStatusBarKey = ValueKey('official_account_status_bar');
const Key officialAccountReturnButtonKey = ValueKey(
  'official_account_return_button',
);
const Key officialAccountReloginButtonKey = ValueKey(
  'official_account_relogin_button',
);
const Key officialAccountRetryButtonKey = ValueKey(
  'official_account_retry_button',
);
const Key officialAccountProgressBarKey = ValueKey(
  'official_account_progress_bar',
);
const Key officialAccountStaticProgressKey = ValueKey(
  'official_account_static_progress',
);

/// Allowed top-level navigation for the official account portal.
///
/// Only routes observed on the official site are allowlisted. The profile save
/// route is the sole write exception and is allowed only for a user-triggered
/// same-origin POST; this screen never constructs or submits that form.
enum OfficialAccountNavigationScope {
  accountHome,
  accountMenu,
  profileSavePost,
  sessionLost,
  disallowedBrowsing,
  blockedBySecurityPolicy,
}

class OfficialAccountPolicy {
  OfficialAccountPolicy._();

  static const Set<String> _verifiedReadOnlyPaths = <String>{
    '/users.html',
    '/users-users_edit.html',
    '/users-userpic.html',
    '/users-block.html',
    '/users-users_fav.html',
    '/users-users_sixin.html',
    '/users-users_notify.html',
    '/users-favclass.html',
    '/users-albums.html',
    '/users-users_guanz.html',
    '/users-users_fensi.html',
    '/ticket.html',
    '/mtr-pay.html',
    '/mtr-pay-mod-mcolor.html',
    '/mtr-my.html',
    '/mtr-hall.html',
    '/mtr-crowd.html',
  };
  static final RegExp _profileSavePostPath = RegExp(
    r'^/users-save_useredit-id-\d+\.html$',
  );
  static final RegExp _blockedActionPath = RegExp(
    r'^/users-(?:logout|check_login|save_fav|fav_del)(?:[-.]|$)',
  );

  static bool _isTrustedOrigin(Uri origin) {
    if (origin.scheme.toLowerCase() != 'https' ||
        origin.host.isEmpty ||
        origin.userInfo.isNotEmpty ||
        (origin.hasPort && origin.port != 443) ||
        origin.hasQuery ||
        origin.hasFragment ||
        (origin.path.isNotEmpty && origin.path != '/')) {
      return false;
    }
    return host_config.normalizeValidHttpsHost(origin.toString()) != null;
  }

  static Uri? buildAccountUri({required Uri origin}) {
    if (!_isTrustedOrigin(origin)) return null;
    return Uri(
      scheme: 'https',
      host: origin.host.toLowerCase(),
      path: account.verifiedUserCenterPath,
    );
  }

  static Uri? buildProfileEditUri({required Uri origin}) {
    if (!_isTrustedOrigin(origin)) return null;
    return Uri(
      scheme: 'https',
      host: origin.host.toLowerCase(),
      path: '/users-users_edit.html',
    );
  }

  static bool isOfficialUserAreaPath(String path) =>
      _verifiedReadOnlyPaths.contains(path.trim().toLowerCase());

  static bool isProfileSavePostPath(String path) =>
      _profileSavePostPath.hasMatch(path.trim().toLowerCase());

  /// A comment link is bridged only after an explicit same-origin tap.
  static int? explicitCommentId({required Uri origin, required Uri? target}) {
    if (!_isTrustedOrigin(origin) || target == null) return null;
    if (LoginWebViewPolicy.evaluateTopLevelNavigation(
              origin: origin,
              target: target,
            ) !=
            WebViewRequestDecision.allow ||
        target.hasQuery ||
        target.hasFragment) {
      return null;
    }
    final match = RegExp(
      r'^/comment-index-aid-([0-9]+)[.]html$',
    ).firstMatch(target.path);
    final id = int.tryParse(match?.group(1) ?? '');
    return id != null && id > 0 ? id : null;
  }

  static OfficialAccountNavigationScope evaluateTopLevelNavigation({
    required Uri origin,
    required Uri? target,
    String? method,
    bool isRedirect = false,
    bool userInitiated = false,
  }) {
    if (!_isTrustedOrigin(origin) || target == null) {
      return OfficialAccountNavigationScope.blockedBySecurityPolicy;
    }
    final securityDecision = LoginWebViewPolicy.evaluateTopLevelNavigation(
      origin: origin,
      target: target,
    );
    if (securityDecision != WebViewRequestDecision.allow) {
      return OfficialAccountNavigationScope.blockedBySecurityPolicy;
    }
    if (target.hasFragment || target.hasQuery) {
      return OfficialAccountNavigationScope.disallowedBrowsing;
    }

    final path = target.path.trim().toLowerCase();
    final requestMethod = (method ?? 'GET').trim().toUpperCase();
    if (requestMethod.isEmpty) {
      return OfficialAccountNavigationScope.disallowedBrowsing;
    }
    if (isProfileSavePostPath(path)) {
      return requestMethod == 'POST' && !isRedirect && userInitiated
          ? OfficialAccountNavigationScope.profileSavePost
          : OfficialAccountNavigationScope.sessionLost;
    }
    if (path == account.verifiedLoginPath ||
        path == '/users-getpass.html' ||
        _blockedActionPath.hasMatch(path)) {
      return OfficialAccountNavigationScope.sessionLost;
    }
    if (requestMethod != 'GET') {
      return OfficialAccountNavigationScope.disallowedBrowsing;
    }
    if (!_verifiedReadOnlyPaths.contains(path)) {
      return OfficialAccountNavigationScope.disallowedBrowsing;
    }
    return path == account.verifiedUserCenterPath
        ? OfficialAccountNavigationScope.accountHome
        : OfficialAccountNavigationScope.accountMenu;
  }

  static bool allowsTopLevel(OfficialAccountNavigationScope scope) =>
      scope == OfficialAccountNavigationScope.accountHome ||
      scope == OfficialAccountNavigationScope.accountMenu ||
      scope == OfficialAccountNavigationScope.profileSavePost;
}

@visibleForTesting
class OfficialAccountWebViewTestBridge {
  final Uri initialUri;
  final void Function(double progress) setProgress;
  final Future<NavigationActionPolicy> Function(
    Uri target, {
    String? method,
    bool? hasGesture,
    bool isRedirect,
    bool isForMainFrame,
  })
  handleNavigationAction;
  final Future<WebResourceResponse?> Function(
    Uri target, {
    String? method,
    bool? hasGesture,
    bool isRedirect,
    bool isForMainFrame,
  })
  handleAndroidMainFrameRequest;
  final Future<void> Function(Uri? url) handleLoadStart;
  final Future<void> Function(Uri? url) handleLoadStop;
  final bool Function(Uri? target) handleCreateWindow;
  final void Function() reportLoadError;
  final void Function(VoidCallback onReloadAccountPage) registerReloadHandler;
  final void Function(void Function(Uri target) onLoadUrl)
  registerLoadUrlHandler;

  const OfficialAccountWebViewTestBridge({
    required this.initialUri,
    required this.setProgress,
    required this.handleNavigationAction,
    required this.handleAndroidMainFrameRequest,
    required this.handleLoadStart,
    required this.handleLoadStop,
    required this.handleCreateWindow,
    required this.reportLoadError,
    required this.registerReloadHandler,
    required this.registerLoadUrlHandler,
  });
}

enum _AccountNotice { hint, blocked, security, sessionLost, loadError }

/// Compact official account portal. It reuses the platform WebView session and
/// never reads, copies, injects, clears, or stores cookies or credentials.
class OfficialAccountScreen extends StatefulWidget {
  @visibleForTesting
  final String? hostOverride;
  @visibleForTesting
  final String? operatingSystemOverride;
  @visibleForTesting
  final Widget Function(
    BuildContext context,
    OfficialAccountWebViewTestBridge bridge,
  )?
  webViewBuilderForTest;
  @visibleForTesting
  final Future<bool?> Function(BuildContext context)? reloginOpenerForTest;

  const OfficialAccountScreen({
    super.key,
    this.hostOverride,
    this.operatingSystemOverride,
    this.webViewBuilderForTest,
    this.reloginOpenerForTest,
  });

  @override
  State<OfficialAccountScreen> createState() => _OfficialAccountScreenState();
}

class _OfficialAccountScreenState extends State<OfficialAccountScreen> {
  final ValueNotifier<double> _progress = ValueNotifier<double>(0);
  InAppWebViewController? _controller;
  VoidCallback? _testReloadHandler;
  void Function(Uri target)? _testLoadUrlHandler;
  LoginWebViewPopupGuard? _popupGuard;
  Uri? _originUri;
  String? _configError;
  late final String _os;
  Uri? _allowedProfileSaveLoad;
  bool _isOpeningOfficialComments = false;
  bool _reloggingIn = false;
  _AccountNotice _notice = _AccountNotice.hint;

  bool get _webViewSupported =>
      LoginWebViewPolicy.isSupportedOperatingSystem(_os);

  @override
  void initState() {
    super.initState();
    _os = widget.operatingSystemOverride ?? Platform.operatingSystem;
    final origin = OfficialWebViewConfig.resolveOrigin(
      hostOverride: widget.hostOverride,
      requireValidPublicHttpsHost: true,
    );
    if (origin == null) {
      _configError = '当前分流不是有效的 HTTPS 站点来源，已拒绝打开我的主页';
      return;
    }
    _originUri = origin;
    _popupGuard = LoginWebViewPopupGuard(origin: origin);
  }

  @override
  void dispose() {
    _isOpeningOfficialComments = false;
    _progress.dispose();
    super.dispose();
  }

  void _setNotice(_AccountNotice notice) {
    if (!mounted || _notice == notice) return;
    setState(() => _notice = notice);
  }

  void _clearProfileSaveLoad() {
    _allowedProfileSaveLoad = null;
  }

  void _armProfileSaveLoad(Uri target) {
    _allowedProfileSaveLoad = target;
  }

  void _handleLoadFailure(Object? errorDescription) {
    _clearProfileSaveLoad();
    final text = '${errorDescription ?? ''}'.toLowerCase();
    if (text.contains('err_aborted') ||
        text.contains('cancelled') ||
        text.contains('canceled')) {
      return;
    }
    if (_notice == _AccountNotice.blocked ||
        _notice == _AccountNotice.security ||
        _notice == _AccountNotice.sessionLost) {
      return;
    }
    _setNotice(_AccountNotice.loadError);
  }

  Future<void> _openOfficialComments(int commentId) async {
    try {
      if (!mounted) return;
      await openOfficialComments(context, commentId);
    } catch (error) {
      _handleLoadFailure(error);
    } finally {
      _isOpeningOfficialComments = false;
    }
  }

  Future<NavigationActionPolicy> _handleNavigationAction({
    required Uri origin,
    required Uri? target,
    String? method,
    bool? hasGesture,
    bool isRedirect = false,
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
        if (isForMainFrame) {
          _clearProfileSaveLoad();
          _setNotice(_AccountNotice.security);
        }
        return NavigationActionPolicy.CANCEL;
      }
      if (!isForMainFrame) return NavigationActionPolicy.ALLOW;
      final commentId = hasGesture == true
          ? OfficialAccountPolicy.explicitCommentId(
              origin: origin,
              target: target,
            )
          : null;
      if (commentId != null) {
        _clearProfileSaveLoad();
        if (!mounted || _isOpeningOfficialComments) {
          return NavigationActionPolicy.CANCEL;
        }
        _isOpeningOfficialComments = true;
        unawaited(_openOfficialComments(commentId));
        return NavigationActionPolicy.CANCEL;
      }

      final scope = OfficialAccountPolicy.evaluateTopLevelNavigation(
        origin: origin,
        target: target,
        method: method,
        isRedirect: isRedirect,
        userInitiated: hasGesture == true,
      );
      switch (scope) {
        case OfficialAccountNavigationScope.accountHome:
        case OfficialAccountNavigationScope.accountMenu:
          _clearProfileSaveLoad();
          _setNotice(_AccountNotice.hint);
          return NavigationActionPolicy.ALLOW;
        case OfficialAccountNavigationScope.profileSavePost:
          _armProfileSaveLoad(target!);
          _setNotice(_AccountNotice.hint);
          return NavigationActionPolicy.ALLOW;
        case OfficialAccountNavigationScope.sessionLost:
          _clearProfileSaveLoad();
          _setNotice(_AccountNotice.sessionLost);
          return NavigationActionPolicy.CANCEL;
        case OfficialAccountNavigationScope.disallowedBrowsing:
          _clearProfileSaveLoad();
          _setNotice(_AccountNotice.blocked);
          return NavigationActionPolicy.CANCEL;
        case OfficialAccountNavigationScope.blockedBySecurityPolicy:
          _clearProfileSaveLoad();
          _setNotice(_AccountNotice.security);
          return NavigationActionPolicy.CANCEL;
      }
    } catch (_) {
      if (isForMainFrame) {
        _clearProfileSaveLoad();
        _setNotice(_AccountNotice.security);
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
      _clearProfileSaveLoad();
      await controller?.stopLoading();
      _setNotice(_AccountNotice.security);
      return;
    }
    if (OfficialAccountPolicy.isProfileSavePostPath(url.path)) {
      final allowedUserPost = _allowedProfileSaveLoad == url;
      final trustedProfilePath =
          LoginWebViewPolicy.evaluateTopLevelNavigation(
            origin: origin,
            target: url,
          ) ==
          WebViewRequestDecision.allow;
      if (isStart && !allowedUserPost && trustedProfilePath) {
        // onLoadStart has no request method. Defer this exact trusted-origin
        // path to the request guard, which must still prove user POST intent.
        _setNotice(_AccountNotice.hint);
        return;
      }
      if (!allowedUserPost) {
        _clearProfileSaveLoad();
        if (isStart) await controller?.stopLoading();
        _setNotice(_AccountNotice.sessionLost);
        return;
      }
      if (!isStart) _clearProfileSaveLoad();
      _setNotice(_AccountNotice.hint);
      return;
    }
    _clearProfileSaveLoad();
    final scope = OfficialAccountPolicy.evaluateTopLevelNavigation(
      origin: origin,
      target: url,
    );
    switch (scope) {
      case OfficialAccountNavigationScope.accountHome:
      case OfficialAccountNavigationScope.accountMenu:
      case OfficialAccountNavigationScope.profileSavePost:
        _setNotice(_AccountNotice.hint);
        return;
      case OfficialAccountNavigationScope.sessionLost:
        if (isStart) await controller?.stopLoading();
        _setNotice(_AccountNotice.sessionLost);
        return;
      case OfficialAccountNavigationScope.disallowedBrowsing:
        if (isStart) await controller?.stopLoading();
        _setNotice(_AccountNotice.blocked);
        return;
      case OfficialAccountNavigationScope.blockedBySecurityPolicy:
        if (isStart) await controller?.stopLoading();
        _setNotice(_AccountNotice.security);
        return;
    }
  }

  Future<WebResourceResponse?> _handleAndroidMainFrameRequest({
    required Uri origin,
    required Uri target,
    String? method,
    bool? hasGesture,
    bool isRedirect = false,
    required bool isForMainFrame,
  }) async {
    try {
      if (!isForMainFrame) {
        return LoginWebViewPolicy.interceptSubresourceRequest(
          origin: origin,
          target: target,
        );
      }
      if (target.toString().toLowerCase() == 'about:blank') {
        _clearProfileSaveLoad();
        return null;
      }
      final scope = OfficialAccountPolicy.evaluateTopLevelNavigation(
        origin: origin,
        target: target,
        method: method,
        isRedirect: isRedirect,
        userInitiated: hasGesture == true,
      );
      if (OfficialAccountPolicy.allowsTopLevel(scope)) {
        if (scope == OfficialAccountNavigationScope.profileSavePost) {
          _armProfileSaveLoad(target);
        }
        return null;
      }
      _clearProfileSaveLoad();
      return LoginWebViewPolicy.buildBlockedSubresourceResponse();
    } catch (_) {
      _clearProfileSaveLoad();
      return LoginWebViewPolicy.buildBlockedSubresourceResponse();
    }
  }

  bool _handleCreateWindow(Uri? target) {
    return OfficialWebViewConfig.handleCreateWindowFailClosed(
      popupGuard: _popupGuard,
      target: target,
      onBlocked: () => _setNotice(_AccountNotice.security),
    );
  }

  Future<void> _loadVerifiedAccountPath(String path) async {
    final origin = _originUri;
    if (!mounted ||
        origin == null ||
        !OfficialAccountPolicy.isOfficialUserAreaPath(path)) {
      return;
    }
    final target = Uri(scheme: 'https', host: origin.host, path: path);
    if (LoginWebViewPolicy.evaluateTopLevelNavigation(
          origin: origin,
          target: target,
        ) !=
        WebViewRequestDecision.allow) {
      return;
    }
    try {
      _setNotice(_AccountNotice.hint);
      if (_controller != null) {
        await _controller!.loadUrl(
          urlRequest: URLRequest(url: WebUri(target.toString()), method: 'GET'),
        );
      } else {
        _testLoadUrlHandler?.call(target);
      }
    } catch (error) {
      _handleLoadFailure(error);
    }
  }

  Future<void> _loadAccountPage({bool openProfileEditor = false}) async {
    final origin = _originUri;
    final target = origin == null
        ? null
        : (openProfileEditor
              ? OfficialAccountPolicy.buildProfileEditUri(origin: origin)
              : OfficialAccountPolicy.buildAccountUri(origin: origin));
    if (!mounted ||
        origin == null ||
        target == null ||
        LoginWebViewPolicy.evaluateTopLevelNavigation(
              origin: origin,
              target: target,
            ) !=
            WebViewRequestDecision.allow) {
      return;
    }
    _setNotice(_AccountNotice.hint);
    if (_controller != null) {
      await _controller!.loadUrl(
        urlRequest: URLRequest(url: WebUri(target.toString()), method: 'GET'),
      );
    } else {
      _testLoadUrlHandler?.call(target);
      _testReloadHandler?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final actionFg = OfficialWebViewConfig.appBarActionForeground(theme);
    final reduceMotion =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    final showStatus =
        _configError == null && _originUri != null && _webViewSupported;

    return Scaffold(
      key: officialAccountScreenKey,
      appBar: AppBar(
        title: const Text('我的主页', maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          PopupMenuButton<String>(
            tooltip: '账户快捷入口',
            icon: const Icon(Icons.more_vert),
            onSelected: _loadVerifiedAccountPath,
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: '/users-users_notify.html',
                child: Text('评论通知'),
              ),
              PopupMenuItem(value: '/users.html', child: Text('关注动态')),
              PopupMenuItem(
                value: '/users-users_guanz.html',
                child: Text('我的关注'),
              ),
            ],
          ),
          IconButton(
            key: officialAccountEditProfileButtonKey,
            tooltip: '修改资料（昵称、密码）',
            onPressed: () => _loadAccountPage(openProfileEditor: true),
            icon: const Icon(Icons.edit_outlined),
          ),
        ],
        bottom: OfficialWebViewProgressBar(
          progress: _progress,
          color: actionFg,
          progressBarKey: officialAccountProgressBarKey,
          staticProgressKey: officialAccountStaticProgressKey,
          reduceMotion: reduceMotion,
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
      return OfficialWebViewConfigMessage(message: configError);
    }
    final origin = _originUri;
    if (origin == null) {
      return const OfficialWebViewConfigMessage(
        message: '当前分流不是有效的 HTTPS 站点来源，已拒绝打开我的主页',
      );
    }
    if (!_webViewSupported) {
      return const OfficialWebViewConfigMessage(
        message: '当前系统未启用内置官网页面，请在 Android、iOS、macOS 或 Windows 上打开我的主页',
      );
    }
    return _buildWebView(origin);
  }

  Future<void> _reloginAndReload() async {
    if (_reloggingIn || !mounted) return;
    _reloggingIn = true;
    try {
      final opener = widget.reloginOpenerForTest;
      final bool? reloggedIn;
      if (opener != null) {
        reloggedIn = await opener(context);
      } else {
        reloggedIn = await Navigator.of(context).push<bool>(
          MaterialPageRoute<bool>(
            builder: (_) =>
                const SiteLoginScreen(path: account.verifiedLoginPath),
          ),
        );
      }
      if (!mounted || reloggedIn != true) return;
      if (opener == null) {
        unawaited(login_state.reloadLogin());
      }
      await _loadAccountPage();
    } finally {
      _reloggingIn = false;
    }
  }

  Widget _buildStatusBar(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final String text;
    final Color bg;
    final Color fg;
    final IconData icon;
    Widget? trailing;
    var actions = const <Widget>[];

    switch (_notice) {
      case _AccountNotice.hint:
        text = '官网账户中心：资料与表单由官网处理；如提示未登录，请重新登录验证';
        bg = Colors.blueGrey.withAlpha(22);
        fg = theme.textTheme.bodySmall?.color ?? Colors.blueGrey;
        icon = Icons.lock_outline;
        break;
      case _AccountNotice.blocked:
        text = '已拦截账户中心以外的页面，请点「返回主页」继续';
        bg = isDark
            ? Colors.amber.shade900.withAlpha(110)
            : Colors.amber.shade50;
        fg = isDark ? Colors.amber.shade200 : Colors.orange.shade900;
        icon = Icons.block_outlined;
        trailing = OfficialWebViewBannerButton(
          key: officialAccountReturnButtonKey,
          label: '返回主页',
          onPressed: _loadAccountPage,
        );
        break;
      case _AccountNotice.security:
        text = '已拦截非当前站点的不安全跳转或弹窗';
        bg = isDark ? Colors.red.shade900.withAlpha(140) : Colors.red.shade50;
        fg = isDark ? Colors.red.shade200 : Colors.red.shade800;
        icon = Icons.shield_outlined;
        trailing = OfficialWebViewBannerButton(
          key: officialAccountReturnButtonKey,
          label: '返回主页',
          onPressed: _loadAccountPage,
        );
        break;
      case _AccountNotice.sessionLost:
        text = '当前登录状态可能已失效，可直接重新登录以恢复页面；未执行退出登录';
        bg = isDark
            ? Colors.amber.shade900.withAlpha(110)
            : Colors.amber.shade50;
        fg = isDark ? Colors.amber.shade200 : Colors.orange.shade900;
        icon = Icons.person_off_outlined;
        actions = <Widget>[
          OutlinedButton(
            key: officialAccountReloginButtonKey,
            onPressed: () => unawaited(_reloginAndReload()),
            style: OutlinedButton.styleFrom(
              foregroundColor: fg,
              side: BorderSide(color: fg.withValues(alpha: 0.45)),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              minimumSize: const Size(0, 34),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('重新登录', style: TextStyle(fontSize: 12.5)),
          ),
          OfficialWebViewBannerButton(
            key: officialAccountReturnButtonKey,
            label: '关闭',
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ];
        break;
      case _AccountNotice.loadError:
        text = '页面加载失败，请检查网络后重试';
        bg = isDark ? Colors.red.shade900.withAlpha(140) : Colors.red.shade50;
        fg = isDark ? Colors.red.shade200 : Colors.red.shade800;
        icon = Icons.error_outline;
        trailing = OfficialWebViewBannerButton(
          key: officialAccountRetryButtonKey,
          label: '重试',
          onPressed: _loadAccountPage,
        );
        break;
    }

    return OfficialWebViewStatusBanner(
      key: officialAccountStatusBarKey,
      backgroundColor: bg,
      foregroundColor: fg,
      icon: icon,
      text: text,
      trailing: trailing,
      actions: actions,
    );
  }

  Widget _buildWebView(Uri origin) {
    final accountUri = OfficialAccountPolicy.buildAccountUri(origin: origin);
    if (accountUri == null) {
      return const OfficialWebViewConfigMessage(message: '我的主页地址无效，已拒绝打开');
    }
    final testBuilder = widget.webViewBuilderForTest;
    if (testBuilder != null) {
      return testBuilder(
        context,
        OfficialAccountWebViewTestBridge(
          initialUri: accountUri,
          setProgress: (value) => _progress.value = value,
          handleNavigationAction:
              (
                target, {
                String? method,
                bool? hasGesture,
                bool isRedirect = false,
                bool isForMainFrame = true,
              }) => _handleNavigationAction(
                origin: origin,
                target: target,
                method: method,
                hasGesture: hasGesture,
                isRedirect: isRedirect,
                isForMainFrame: isForMainFrame,
              ),
          handleAndroidMainFrameRequest:
              (
                target, {
                String? method,
                bool? hasGesture,
                bool isRedirect = false,
                bool isForMainFrame = true,
              }) => _handleAndroidMainFrameRequest(
                origin: origin,
                target: target,
                method: method,
                hasGesture: hasGesture,
                isRedirect: isRedirect,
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
          registerLoadUrlHandler: (handler) => _testLoadUrlHandler = handler,
        ),
      );
    }

    return InAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(accountUri.toString())),
      initialUserScripts: OfficialWebViewConfig.buildInitialUserScripts(
        origin: origin,
        operatingSystem: _os,
      ),
      initialSettings: OfficialWebViewConfig.buildHardenedSettings(
        operatingSystem: _os,
      ),
      onWebViewCreated: (controller) => _controller = controller,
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
        if (request.isForMainFrame == true)
          _handleLoadFailure(error.description);
      },
      onCreateWindow: (_, action) async =>
          _handleCreateWindow(action.request.url),
      shouldOverrideUrlLoading: (_, action) => _handleNavigationAction(
        origin: origin,
        target: action.request.url,
        method: action.request.method,
        hasGesture: action.hasGesture,
        isRedirect: action.isRedirect == true,
        isForMainFrame: action.isForMainFrame != false,
      ),
      shouldInterceptRequest: OfficialWebViewConfig.buildShouldInterceptRequest(
        origin: origin,
        operatingSystem: _os,
        onAndroidMainFrameRequest: (request) => _handleAndroidMainFrameRequest(
          origin: origin,
          target: request.url,
          method: request.method,
          hasGesture: request.hasGesture,
          isRedirect: request.isRedirect == true,
          isForMainFrame: true,
        ),
      ),
    );
  }
}
