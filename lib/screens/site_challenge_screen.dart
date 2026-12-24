import 'dart:async' show unawaited;
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/configs/host.dart' show chooseHost;
import 'package:wnacg/configs/themes.dart' show appShouldReduceMotion;
import 'package:wnacg/screens/components/official_webview_scaffold.dart';
import 'package:wnacg/screens/site_login_screen.dart';

const Key siteChallengeScreenKey = ValueKey('site_challenge_screen');
const Key siteChallengeCompleteButtonKey = ValueKey(
  'site_challenge_complete_button',
);
const Key siteChallengeStatusBarKey = ValueKey('site_challenge_status_bar');
const Key siteChallengeProgressBarKey = ValueKey('site_challenge_progress_bar');
const Key siteChallengeStaticProgressKey = ValueKey(
  'site_challenge_static_progress',
);
const Key siteChallengeSwitchMirrorButtonKey = ValueKey(
  'site_challenge_switch_mirror_button',
);
const Key siteChallengeReloadButtonKey = ValueKey(
  'site_challenge_reload_button',
);
const Key siteChallengeErrorPanelKey = ValueKey('site_challenge_error_panel');
const Key siteChallengeErrorReloadButtonKey = ValueKey(
  'site_challenge_error_reload_button',
);
const Key siteChallengeErrorSwitchMirrorButtonKey = ValueKey(
  'site_challenge_error_switch_mirror_button',
);
const Key siteChallengeHttpErrorBannerKey = ValueKey(
  'site_challenge_http_error_banner',
);
const Key siteChallengeHttpErrorReloadButtonKey = ValueKey(
  'site_challenge_http_error_reload_button',
);
const Key siteChallengeHttpErrorSwitchMirrorButtonKey = ValueKey(
  'site_challenge_http_error_switch_mirror_button',
);
const Key siteChallengeHttpErrorDismissButtonKey = ValueKey(
  'site_challenge_http_error_dismiss_button',
);

@visibleForTesting
class SiteChallengeWebViewTestBridge {
  final Uri initialUri;
  final void Function(double progress) setProgress;
  final void Function() markWebViewReady;
  final Future<NavigationActionPolicy> Function(
    Uri target, {
    bool isForMainFrame,
  })
  handleNavigationAction;
  final Future<void> Function(Uri? url) handleLoadStart;
  final Future<void> Function(Uri? url) handleLoadStop;
  final bool Function(Uri? target) handleCreateWindow;
  final Future<WebResourceResponse?> Function(Uri target, {bool isForMainFrame})
  handleInterceptRequest;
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
  final void Function(VoidCallback onReload) registerReloadHandler;

  const SiteChallengeWebViewTestBridge({
    required this.initialUri,
    required this.setProgress,
    required this.markWebViewReady,
    required this.handleNavigationAction,
    required this.handleLoadStart,
    required this.handleLoadStop,
    required this.handleCreateWindow,
    required this.handleInterceptRequest,
    required this.handleReceivedError,
    required this.handleReceivedHttpError,
    required this.registerReloadHandler,
  });
}

enum _ChallengeNotice { hint, blocked, error }

/// Hardened same-origin HTTPS WebView screen for resolving interactive
/// Cloudflare / anti-bot challenges inline.
///
/// Enforces the no auto-read and no auto-save cookies invariant: cookies are
/// NEVER read or persisted during `onLoadStart`, `onLoadStop`, or redirects.
/// Clearance cookies are read and stored for the active HTTPS origin only
/// after the user explicitly taps the completion button.
class SiteChallengeScreen extends StatefulWidget {
  final String path;
  @visibleForTesting
  final String? operatingSystemOverride;
  @visibleForTesting
  final String? hostOverride;
  @visibleForTesting
  final Future<String> Function(Uri origin)? readOriginCookiesForTest;
  @visibleForTesting
  final Future<void> Function(Uri origin, String cookieHeader)?
  saveCookiesForTest;
  @visibleForTesting
  final Widget Function(
    BuildContext context,
    SiteChallengeWebViewTestBridge bridge,
  )?
  webViewBuilderForTest;
  @visibleForTesting
  final Future<bool> Function(BuildContext context)? chooseMirrorForTest;

  const SiteChallengeScreen({
    super.key,
    this.path = '/',
    this.operatingSystemOverride,
    this.hostOverride,
    this.readOriginCookiesForTest,
    this.saveCookiesForTest,
    this.webViewBuilderForTest,
    this.chooseMirrorForTest,
  });

  @override
  State<SiteChallengeScreen> createState() => _SiteChallengeScreenState();
}

class _SiteChallengeScreenState extends State<SiteChallengeScreen> {
  final ValueNotifier<double> _progress = ValueNotifier<double>(0);
  final OfficialWebViewRecoveryController _recovery =
      OfficialWebViewRecoveryController();
  InAppWebViewController? _controller;
  VoidCallback? _testReloadHandler;
  LoginWebViewPopupGuard? _popupGuard;
  Uri? _originUri;
  bool _webViewReady = false;
  bool _saving = false;
  _ChallengeNotice _notice = _ChallengeNotice.hint;
  String? _errorMessage;

  String get _os => widget.operatingSystemOverride ?? Platform.operatingSystem;
  bool get _webViewSupported =>
      LoginWebViewPolicy.isSupportedOperatingSystem(_os);
  bool get _hasActiveWebView =>
      _controller != null ||
      (_webViewReady && widget.readOriginCookiesForTest != null);

  Uri? get _entryUri {
    final origin = _originUri;
    if (origin == null) return null;
    final p = widget.path.startsWith('/') ? widget.path : '/${widget.path}';
    return Uri(
      scheme: 'https',
      host: origin.host,
      port: origin.hasPort ? origin.port : null,
      path: p,
    );
  }

  @override
  void initState() {
    super.initState();
    _originUri = OfficialWebViewConfig.resolveOrigin(
      hostOverride: widget.hostOverride,
    );
    if (_originUri != null) {
      _popupGuard = LoginWebViewPopupGuard(origin: _originUri!);
    }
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
    if (_notice != _ChallengeNotice.hint || _errorMessage != null) {
      setState(() {
        _notice = _ChallengeNotice.hint;
        _errorMessage = null;
      });
    }
    await _recovery.reload(
      controller: _controller,
      entryUri: _entryUri,
      onTestReload: _testReloadHandler,
    );
  }

  void _setBlockedNotice() {
    if (!mounted) return;
    setState(() {
      _notice = _ChallengeNotice.blocked;
      _errorMessage = null;
    });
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
        if (isForMainFrame) {
          _setBlockedNotice();
        }
        return NavigationActionPolicy.CANCEL;
      }
      return NavigationActionPolicy.ALLOW;
    } catch (_) {
      if (isForMainFrame) {
        _setBlockedNotice();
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
    // Strictly never read or save cookies here (no auto-read / no auto-save).
    if (url == null || url.toString().toLowerCase() == 'about:blank') return;
    if (isStart && (_popupGuard?.isBlockedFallback(url) ?? false)) {
      await controller?.stopLoading();
      _setBlockedNotice();
      return;
    }
    final decision = LoginWebViewPolicy.evaluateTopLevelNavigation(
      origin: origin,
      target: url,
    );
    if (decision != WebViewRequestDecision.allow) {
      if (isStart) await controller?.stopLoading();
      _setBlockedNotice();
    }
  }

  Future<WebResourceResponse?> _handleInterceptRequest({
    required Uri origin,
    required Uri? target,
    required bool isForMainFrame,
  }) async {
    if (!isForMainFrame) {
      return LoginWebViewPolicy.interceptSubresourceRequest(
        origin: origin,
        target: target,
      );
    }
    if (target != null && target.toString().toLowerCase() == 'about:blank') {
      return null;
    }
    final decision = LoginWebViewPolicy.evaluateTopLevelNavigation(
      origin: origin,
      target: target,
    );
    if (decision != WebViewRequestDecision.allow) {
      _setBlockedNotice();
      return LoginWebViewPolicy.buildBlockedSubresourceResponse();
    }
    return null;
  }

  Future<void> _confirmAndSaveClearance() async {
    if (_saving) return;
    final origin = _originUri;
    if (origin == null) {
      setState(() {
        _notice = _ChallengeNotice.error;
        _errorMessage = '当前分流不是有效的 HTTPS 地址';
      });
      return;
    }
    final controller = _controller;
    final readForTest = widget.readOriginCookiesForTest;
    if (controller == null && readForTest == null) {
      setState(() {
        _notice = _ChallengeNotice.error;
        _errorMessage = '验证页面尚未就绪，请稍候重试';
      });
      return;
    }
    setState(() {
      _saving = true;
      _errorMessage = null;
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
        if (mounted) {
          setState(() {
            _notice = _ChallengeNotice.error;
            _errorMessage = '当前页面不在已选分流来源内，已拒绝读取验证凭据';
          });
        }
        return;
      }
      final cookieString = readResult.cookieHeader;

      if (cookieString.isEmpty) {
        if (mounted) {
          setState(() {
            _notice = _ChallengeNotice.error;
            _errorMessage = '未检测到当前分流的验证凭据，请先完成页面验证后再点「完成验证」。';
          });
        }
        return;
      }

      final saveForTest = widget.saveCookiesForTest;
      if (saveForTest != null) {
        await saveForTest(origin, cookieString);
      } else {
        site.setSiteClearanceCookies(
          origin: origin.toString(),
          cookie: cookieString,
          userAgent: account.accountDefaultUserAgent,
        );
      }
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _notice = _ChallengeNotice.error;
          _errorMessage = '保存验证状态失败，请重试或切换其他分流。';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _switchMirror() async {
    final chooser = widget.chooseMirrorForTest ?? chooseHost;
    final changed = await chooser(context);
    if (!mounted || !changed) return;
    Navigator.of(context).pop(true);
  }

  Widget? _buildStatusBar(BuildContext context) {
    if (_recovery.hasLoadError) {
      return null;
    }
    final httpError = _recovery.httpError;
    if (_notice != _ChallengeNotice.error && httpError != null) {
      return OfficialWebViewHttpErrorBanner(
        key: siteChallengeHttpErrorBannerKey,
        error: httpError,
        isMirrorScoped: true,
        onReload: _saving ? null : () => unawaited(_reloadPage()),
        secondaryLabel: '切换分流',
        secondaryIcon: Icons.swap_horiz,
        onSecondaryAction: _saving ? null : () => unawaited(_switchMirror()),
        onDismiss: _recovery.dismissHttpError,
        reloadButtonKey: siteChallengeHttpErrorReloadButtonKey,
        secondaryButtonKey: siteChallengeHttpErrorSwitchMirrorButtonKey,
        dismissButtonKey: siteChallengeHttpErrorDismissButtonKey,
      );
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final String text;
    final Color bg;
    final Color fg;
    final IconData icon;
    var actions = const <Widget>[];

    switch (_notice) {
      case _ChallengeNotice.hint:
        text = '请在下方页面完成人机验证，页面恢复正常后再点击右上角「完成验证」';
        bg = Colors.blueGrey.withAlpha(22);
        fg = theme.textTheme.bodySmall?.color ?? Colors.blueGrey;
        icon = Icons.verified_user_outlined;
        break;
      case _ChallengeNotice.blocked:
        text = '已拦截非当前分流的跳转或弹窗，请留在当前站点完成验证';
        bg = isDark
            ? Colors.amber.shade900.withAlpha(110)
            : Colors.amber.shade50;
        fg = isDark ? Colors.amber.shade200 : Colors.orange.shade900;
        icon = Icons.shield_outlined;
        break;
      case _ChallengeNotice.error:
        text = _errorMessage ?? '验证未能完成，请重试或切换其他分流。';
        bg = isDark ? Colors.red.shade900.withAlpha(140) : Colors.red.shade50;
        fg = isDark ? Colors.red.shade200 : Colors.red.shade800;
        icon = Icons.error_outline;
        actions = <Widget>[
          OutlinedButton.icon(
            key: siteChallengeSwitchMirrorButtonKey,
            onPressed: _saving ? null : () => unawaited(_switchMirror()),
            style: OutlinedButton.styleFrom(
              foregroundColor: fg,
              side: BorderSide(color: fg.withValues(alpha: 0.45)),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              minimumSize: const Size(0, 34),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            icon: const Icon(Icons.swap_horiz, size: 16),
            label: const Text('切换分流', style: TextStyle(fontSize: 12.5)),
          ),
          OfficialWebViewBannerButton(
            label: '关闭',
            onPressed: () => setState(() {
              _notice = _ChallengeNotice.hint;
              _errorMessage = null;
            }),
          ),
        ];
        break;
    }

    return OfficialWebViewStatusBanner(
      key: siteChallengeStatusBarKey,
      backgroundColor: bg,
      foregroundColor: fg,
      icon: icon,
      text: text,
      actions: actions,
    );
  }

  Widget _buildWebView(Uri origin) {
    final entryUri = _entryUri;
    if (entryUri == null) {
      return const OfficialWebViewConfigMessage(
        message: '当前分流不是有效的 HTTPS 地址，已拒绝打开验证页',
      );
    }
    final testBuilder = widget.webViewBuilderForTest;
    if (testBuilder != null) {
      return testBuilder(
        context,
        SiteChallengeWebViewTestBridge(
          initialUri: entryUri,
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
          handleCreateWindow: (target) =>
              OfficialWebViewConfig.handleCreateWindowFailClosed(
                popupGuard: _popupGuard,
                target: target,
                onBlocked: _setBlockedNotice,
              ),
          handleInterceptRequest: (target, {bool isForMainFrame = false}) =>
              _handleInterceptRequest(
                origin: origin,
                target: target,
                isForMainFrame: isForMainFrame,
              ),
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
          registerReloadHandler: (handler) => _testReloadHandler = handler,
        ),
      );
    }

    return InAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(entryUri.toString())),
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
            onBlocked: _setBlockedNotice,
          ),
      shouldOverrideUrlLoading: (_, action) => _handleNavigationAction(
        origin: origin,
        target: action.request.url,
        isForMainFrame: action.isForMainFrame != false,
      ),
      shouldInterceptRequest: OfficialWebViewConfig.buildShouldInterceptRequest(
        origin: origin,
        operatingSystem: _os,
        onAndroidMainFrameRequest: (request) => _handleInterceptRequest(
          origin: origin,
          target: request.url,
          isForMainFrame: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final origin = _originUri;
    final canOpenWebView = _webViewSupported && origin != null;
    final canFinish = !_saving && canOpenWebView && _hasActiveWebView;
    final theme = Theme.of(context);
    final actionFg = OfficialWebViewConfig.appBarActionForeground(theme);
    final reduceMotion = appShouldReduceMotion(context);

    return Scaffold(
      key: siteChallengeScreenKey,
      appBar: AppBar(
        title: const Text('安全验证', maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (canOpenWebView)
            OfficialWebViewReloadButton(
              key: siteChallengeReloadButtonKey,
              onPressed: _saving ? null : () => unawaited(_reloadPage()),
            ),
          TextButton(
            key: siteChallengeCompleteButtonKey,
            onPressed: canFinish ? _confirmAndSaveClearance : null,
            style: TextButton.styleFrom(
              foregroundColor: actionFg,
              disabledForegroundColor: actionFg.withAlpha(130),
            ),
            child: _saving
                ? const Text('保存中…', maxLines: 1, softWrap: false)
                : const Text('完成验证', maxLines: 1, softWrap: false),
          ),
        ],
        bottom: OfficialWebViewProgressBar(
          progress: _progress,
          color: actionFg,
          progressBarKey: siteChallengeProgressBarKey,
          staticProgressKey: siteChallengeStaticProgressKey,
          reduceMotion: reduceMotion,
        ),
      ),
      body: ListenableBuilder(
        listenable: _recovery,
        builder: (context, _) {
          final statusBar = canOpenWebView ? _buildStatusBar(context) : null;
          return Column(
            children: [
              ?statusBar,
              Expanded(
                child: !_webViewSupported
                    ? const OfficialWebViewConfigMessage(
                        message: '当前系统未启用内置安全验证页，请返回后切换其他分流重试',
                      )
                    : origin == null
                    ? const OfficialWebViewConfigMessage(
                        message: '当前分流不是有效的 HTTPS 地址，已拒绝打开验证页',
                      )
                    : OfficialWebViewRecoveryBody(
                        controller: _recovery,
                        isMirrorScoped: true,
                        onReload: _saving
                            ? null
                            : () => unawaited(_reloadPage()),
                        secondaryLabel: '切换分流',
                        secondaryIcon: Icons.swap_horiz,
                        onSecondaryAction: _saving
                            ? null
                            : () => unawaited(_switchMirror()),
                        errorPanelKey: siteChallengeErrorPanelKey,
                        reloadButtonKey: siteChallengeErrorReloadButtonKey,
                        secondaryButtonKey:
                            siteChallengeErrorSwitchMirrorButtonKey,
                        child: _buildWebView(origin),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}
