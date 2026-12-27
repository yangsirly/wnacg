import 'dart:async' show unawaited;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:wnacg/backend/account.dart';
import 'package:wnacg/backend/favorite_import/credential_store.dart';
import 'package:wnacg/backend/favorite_import/eh_favorites.dart';
import 'package:wnacg/screens/components/official_webview_scaffold.dart';
import 'package:wnacg/screens/site_login_screen.dart' show LoginWebViewPolicy;

const Key ehCookieLoginDoneKey = Key('EH_COOKIE_LOGIN_DONE');
const Key ehCookieLoginReloadButtonKey = Key('EH_COOKIE_LOGIN_RELOAD');
const Key ehCookieLoginProgressBarKey = Key('EH_COOKIE_LOGIN_PROGRESS_BAR');
const Key ehCookieLoginStaticProgressKey = Key(
  'EH_COOKIE_LOGIN_STATIC_PROGRESS',
);
const Key ehCookieLoginBlockedBannerKey = Key('EH_COOKIE_LOGIN_BLOCKED_BANNER');
const Key ehCookieLoginBlockedDismissKey = Key(
  'EH_COOKIE_LOGIN_BLOCKED_DISMISS',
);
const Key ehCookieLoginErrorPanelKey = Key('EH_COOKIE_LOGIN_ERROR_PANEL');
const Key ehCookieLoginErrorReloadButtonKey = Key(
  'EH_COOKIE_LOGIN_ERROR_RELOAD',
);
const Key ehCookieLoginErrorManualButtonKey = Key(
  'EH_COOKIE_LOGIN_ERROR_MANUAL',
);
const Key ehCookieLoginHttpErrorBannerKey = Key(
  'EH_COOKIE_LOGIN_HTTP_ERROR_BANNER',
);
const Key ehCookieLoginHttpErrorReloadButtonKey = Key(
  'EH_COOKIE_LOGIN_HTTP_ERROR_RELOAD',
);
const Key ehCookieLoginHttpErrorManualButtonKey = Key(
  'EH_COOKIE_LOGIN_HTTP_ERROR_MANUAL',
);
const Key ehCookieLoginHttpErrorDismissButtonKey = Key(
  'EH_COOKIE_LOGIN_HTTP_ERROR_DISMISS',
);
const Key ehCookieLoginSwitchManualKey = Key('EH_COOKIE_LOGIN_SWITCH_MANUAL');
const Key ehManualCookiePasteKey = Key('EH_MANUAL_COOKIE_PASTE');
const Key ehManualCookieParseTextKey = Key('EH_MANUAL_COOKIE_PARSE_TEXT');
const Key ehManualCookieParseClipboardKey = Key(
  'EH_MANUAL_COOKIE_PARSE_CLIPBOARD',
);
const Key ehManualMemberIdKey = Key('EH_MANUAL_MEMBER_ID');
const Key ehManualPassHashKey = Key('EH_MANUAL_PASS_HASH');
const Key ehManualIgneousKey = Key('EH_MANUAL_IGNEOUS');
const Key ehManualCookieSaveKey = Key('EH_MANUAL_COOKIE_SAVE');

/// Modern mobile Chrome UA without the Android WebView `; wv)` token that
/// frequently triggers Cloudflare challenges.
const String ehAndroidWebViewUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) '
    'AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Mobile Safari/537.36';

const String ehIosWebViewUserAgent =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) '
    'Version/18.1 Mobile/15E148 Safari/604.1';

const Map<String, String> ehWebViewRequestHeaders = <String, String>{
  'Accept-Language': 'zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7',
};

String buildEhWebViewUserAgent({TargetPlatform? platform}) {
  final target = platform ?? defaultTargetPlatform;
  if (target == TargetPlatform.iOS) {
    return ehIosWebViewUserAgent;
  }
  return ehAndroidWebViewUserAgent;
}

bool _hasValidHttpsAuthority(Uri url) {
  if (url.scheme.toLowerCase() != 'https') {
    return false;
  }
  if (url.host.isEmpty) {
    return false;
  }
  if (url.userInfo.isNotEmpty || url.authority.contains('@')) {
    return false;
  }
  if (url.hasPort && url.port != 443) {
    return false;
  }
  return true;
}

/// Checks whether a main-frame or subframe navigation URL is allowed inside
/// the E-Hentai login WebView (E-Hentai domains plus Cloudflare challenge
/// endpoint).
bool isAllowedEhLoginUrl(Uri? url) {
  if (url == null || !_hasValidHttpsAuthority(url)) {
    return false;
  }
  final host = url.host.toLowerCase();
  return host == 'e-hentai.org' ||
      host == 'forums.e-hentai.org' ||
      host == 'forums.e-hentai.org.' ||
      host == 'challenges.cloudflare.com';
}

/// Checks whether a subresource URL is allowed inside the E-Hentai login
/// WebView (allowlisted login/challenge hosts, exact E-Hentai static asset
/// hosts `ehgt.org` / `s.exhentai.org`, `about:blank`, and `data:image/`).
bool isAllowedEhSubresourceUrl(Uri? url) {
  if (url == null) {
    return false;
  }
  final raw = url.toString().toLowerCase();
  if (raw == 'about:blank') {
    return true;
  }
  if (url.scheme.toLowerCase() == 'data') {
    return raw.startsWith('data:image/');
  }
  if (isAllowedEhLoginUrl(url)) {
    return true;
  }
  if (!_hasValidHttpsAuthority(url)) {
    return false;
  }
  final host = url.host.toLowerCase();
  return host == 'ehgt.org' || host == 's.exhentai.org';
}

/// Opens the phone-friendly manual E-Hentai Cookie import dialog.
/// Returns validated [EhCredentials] when saved, or `null` when cancelled.
Future<EhCredentials?> showEhManualCookieDialog(
  BuildContext context, {
  EhCredentials? initial,
}) {
  return showDialog<EhCredentials>(
    context: context,
    builder: (_) => EhManualCookieDialog(initial: initial),
  );
}

const String _ehLoginEntryUrl =
    'https://forums.e-hentai.org/index.php?act=Login&CODE=00';

@visibleForTesting
class EhCookieLoginWebViewTestBridge {
  final Uri initialUri;
  final void Function(double progress) setProgress;
  final Future<NavigationActionPolicy> Function(
    Uri? target, {
    bool isForMainFrame,
  })
  handleNavigationAction;
  final void Function(Uri? url) handleLoadStart;
  final void Function(Uri? url) handleLoadStop;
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

  const EhCookieLoginWebViewTestBridge({
    required this.initialUri,
    required this.setProgress,
    required this.handleNavigationAction,
    required this.handleLoadStart,
    required this.handleLoadStop,
    required this.handleReceivedError,
    required this.handleReceivedHttpError,
    required this.registerReloadHandler,
  });
}

/// Phone login for E-Hentai. Only `e-hentai.org`, the forum host, and
/// Cloudflare challenge endpoints are allowed. The returned header contains
/// `ipb_member_id`, `ipb_pass_hash`, and optional `igneous`.
class EhCookieLoginScreen extends StatefulWidget {
  @visibleForTesting
  final Widget Function(
    BuildContext context,
    EhCookieLoginWebViewTestBridge bridge,
  )?
  webViewBuilderForTest;
  @visibleForTesting
  final Future<EhCredentials?> Function(BuildContext context)?
  openManualCookieDialogForTest;
  @visibleForTesting
  final String? operatingSystemOverride;

  const EhCookieLoginScreen({
    super.key,
    this.webViewBuilderForTest,
    this.openManualCookieDialogForTest,
    this.operatingSystemOverride,
  });

  @override
  State<EhCookieLoginScreen> createState() => _EhCookieLoginScreenState();
}

class _EhCookieLoginScreenState extends State<EhCookieLoginScreen> {
  final ValueNotifier<double> _progress = ValueNotifier<double>(0);
  final OfficialWebViewRecoveryController _recovery =
      OfficialWebViewRecoveryController();
  InAppWebViewController? _controller;
  VoidCallback? _testReloadHandler;
  var _saving = false;
  var _blockedNavigation = false;
  String? _error;

  @override
  void dispose() {
    _progress.dispose();
    _recovery.dispose();
    super.dispose();
  }

  Future<void> _switchToManualImport() async {
    if (_saving) {
      return;
    }
    final openDialog =
        widget.openManualCookieDialogForTest ?? showEhManualCookieDialog;
    final credentials = await openDialog(context);
    if (!mounted || credentials == null) {
      return;
    }
    final header = credentials.toCookieHeader();
    final sanitized = header.isEmpty ? '' : sanitizeCookieHeader(header);
    final ready = selectEhSessionCookie(sanitized);
    if (ready.isEmpty) {
      setState(() => _error = '手动填写的 Cookie 不完整，请确认必填项');
      return;
    }
    Navigator.of(context).pop(ready);
  }

  String get _operatingSystem =>
      widget.operatingSystemOverride ?? Platform.operatingSystem;

  Future<NavigationActionPolicy> _handleNavigationAction({
    required Uri? target,
    required bool isForMainFrame,
  }) async {
    try {
      if (!isForMainFrame) {
        if (target != null &&
            target.toString().toLowerCase() == 'about:blank') {
          return NavigationActionPolicy.ALLOW;
        }
        return isAllowedEhLoginUrl(target)
            ? NavigationActionPolicy.ALLOW
            : NavigationActionPolicy.CANCEL;
      }
      if (isAllowedEhLoginUrl(target)) {
        if (_blockedNavigation && mounted) {
          setState(() => _blockedNavigation = false);
        }
        return NavigationActionPolicy.ALLOW;
      }
      if (mounted) {
        setState(() => _blockedNavigation = true);
      }
      return NavigationActionPolicy.CANCEL;
    } catch (_) {
      if (isForMainFrame && mounted) {
        setState(() => _blockedNavigation = true);
      }
      return NavigationActionPolicy.CANCEL;
    }
  }

  Future<bool> _handleCreateWindow(
    InAppWebViewController controller,
    CreateWindowAction createWindowAction,
  ) async {
    try {
      if (mounted && !_blockedNavigation) {
        setState(() => _blockedNavigation = true);
      }
    } catch (_) {
      // Fail closed even if state notification throws.
    }
    return false;
  }

  Future<WebResourceResponse?> Function(
    InAppWebViewController controller,
    WebResourceRequest request,
  )?
  _buildShouldInterceptRequest(String operatingSystem) {
    if (!LoginWebViewPolicy.usesDartRequestInterception(operatingSystem)) {
      return null;
    }
    final isAndroid = OfficialWebViewConfig.isAndroidOperatingSystem(
      operatingSystem,
    );
    return (_, request) async {
      try {
        final target = request.url;
        if (isAndroid && request.isForMainFrame == true) {
          if (target.toString().toLowerCase() == 'about:blank' ||
              isAllowedEhLoginUrl(target)) {
            return null;
          }
          return LoginWebViewPolicy.buildBlockedSubresourceResponse();
        }
        return isAllowedEhSubresourceUrl(target)
            ? null
            : LoginWebViewPolicy.buildBlockedSubresourceResponse();
      } catch (_) {
        return LoginWebViewPolicy.buildBlockedSubresourceResponse();
      }
    };
  }

  void _handleLoadStart(Uri? url) {
    if (_progress.value <= 0 || _progress.value >= 1) {
      _progress.value = 0.1;
    }
    if (_blockedNavigation && isAllowedEhLoginUrl(url) && mounted) {
      setState(() => _blockedNavigation = false);
    }
  }

  void _handleLoadStop(Uri? url) {
    _progress.value = 1.0;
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
    if (_blockedNavigation || _error != null) {
      setState(() {
        _blockedNavigation = false;
        _error = null;
      });
    }
    await _recovery.reload(
      controller: _controller,
      entryUri: Uri.parse(_ehLoginEntryUrl),
      headers: ehWebViewRequestHeaders,
      onTestReload: _testReloadHandler,
    );
  }

  Future<void> _finish() async {
    if (_saving) {
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final manager = CookieManager.instance();
      final batches = <Cookie>[];
      for (final raw in const <String>[
        'https://e-hentai.org/',
        'https://forums.e-hentai.org/',
      ]) {
        batches.addAll(
          await manager.getCookies(
            url: WebUri(raw),
            webViewController: _controller,
          ),
        );
      }
      final header = batches
          .map((cookie) => '${cookie.name}=${cookie.value}')
          .join('; ');
      final selected = selectEhSessionCookie(header);
      final sanitized = selected.isEmpty ? '' : sanitizeCookieHeader(selected);
      final ready = selectEhSessionCookie(sanitized);
      if (!mounted) {
        return;
      }
      if (ready.isEmpty) {
        setState(() => _error = '还没有登录成功，请完成论坛登录后再点完成');
        return;
      }
      Navigator.of(context).pop(ready);
    } catch (_) {
      if (mounted) {
        setState(() => _error = '读取登录状态失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Widget _buildWebView(BuildContext context) {
    final entryUri = Uri.parse(_ehLoginEntryUrl);
    final testBuilder = widget.webViewBuilderForTest;
    if (testBuilder != null) {
      return testBuilder(
        context,
        EhCookieLoginWebViewTestBridge(
          initialUri: entryUri,
          setProgress: (value) => _progress.value = value,
          handleNavigationAction: (target, {bool isForMainFrame = true}) =>
              _handleNavigationAction(
                target: target,
                isForMainFrame: isForMainFrame,
              ),
          handleLoadStart: _handleLoadStart,
          handleLoadStop: _handleLoadStop,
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

    final operatingSystem = _operatingSystem;
    final settings =
        OfficialWebViewConfig.buildHardenedSettings(
            operatingSystem: operatingSystem,
          )
          ..userAgent = buildEhWebViewUserAgent()
          ..preferredContentMode = UserPreferredContentMode.MOBILE;
    return InAppWebView(
      initialUrlRequest: URLRequest(
        url: WebUri(_ehLoginEntryUrl),
        headers: ehWebViewRequestHeaders,
      ),
      initialSettings: settings,
      onWebViewCreated: (controller) => _controller = controller,
      onProgressChanged: (_, progress) => _progress.value = progress / 100.0,
      onLoadStart: (_, url) => _handleLoadStart(url),
      onLoadStop: (_, url) => _handleLoadStop(url),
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
      shouldOverrideUrlLoading: (_, action) => _handleNavigationAction(
        target: action.request.url,
        isForMainFrame: action.isForMainFrame,
      ),
      shouldInterceptRequest: _buildShouldInterceptRequest(operatingSystem),
      onCreateWindow: _handleCreateWindow,
    );
  }

  Widget? _buildInlineBanner(BuildContext context) {
    if (_recovery.hasLoadError) {
      return null;
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (_blockedNavigation) {
      final bg = isDark
          ? Colors.amber.shade900.withAlpha(110)
          : Colors.amber.shade50;
      final fg = isDark ? Colors.amber.shade200 : Colors.orange.shade900;
      return OfficialWebViewStatusBanner(
        key: ehCookieLoginBlockedBannerKey,
        backgroundColor: bg,
        foregroundColor: fg,
        icon: Icons.block_outlined,
        text: '已拦截非 E-Hentai 登录域名的跳转，请留在当前页面完成登录。',
        trailing: IconButton(
          key: ehCookieLoginBlockedDismissKey,
          tooltip: '关闭提示',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          onPressed: () => setState(() => _blockedNavigation = false),
          icon: Icon(Icons.close, size: 16, color: fg),
        ),
      );
    }
    final httpError = _recovery.httpError;
    if (httpError != null) {
      return OfficialWebViewHttpErrorBanner(
        key: ehCookieLoginHttpErrorBannerKey,
        error: httpError,
        isMirrorScoped: false,
        onReload: _saving ? null : () => unawaited(_reloadPage()),
        secondaryLabel: '改用手动导入 Cookie',
        secondaryIcon: Icons.paste,
        onSecondaryAction: _saving
            ? null
            : () => unawaited(_switchToManualImport()),
        onDismiss: _recovery.dismissHttpError,
        reloadButtonKey: ehCookieLoginHttpErrorReloadButtonKey,
        secondaryButtonKey: ehCookieLoginHttpErrorManualButtonKey,
        dismissButtonKey: ehCookieLoginHttpErrorDismissButtonKey,
      );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final actionFg = OfficialWebViewConfig.appBarActionForeground(theme);
    return Scaffold(
      appBar: AppBar(
        title: const Text('登录 E-Hentai'),
        actions: [
          OfficialWebViewReloadButton(
            key: ehCookieLoginReloadButtonKey,
            onPressed: _saving ? null : () => unawaited(_reloadPage()),
          ),
          TextButton(
            key: ehCookieLoginDoneKey,
            onPressed: _saving ? null : _finish,
            child: Text(_saving ? '读取中' : '完成'),
          ),
        ],
        bottom: OfficialWebViewProgressBar(
          progress: _progress,
          color: actionFg,
          progressBarKey: ehCookieLoginProgressBarKey,
          staticProgressKey: ehCookieLoginStaticProgressKey,
        ),
      ),
      body: ListenableBuilder(
        listenable: _recovery,
        builder: (context, _) {
          final inlineBanner = _buildInlineBanner(context);
          return Column(
            children: [
              if (_error != null)
                MaterialBanner(
                  content: Text(_error!),
                  actions: [
                    TextButton(
                      onPressed: () => setState(() => _error = null),
                      child: const Text('知道了'),
                    ),
                  ],
                ),
              ?inlineBanner,
              if (!_recovery.hasLoadError)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        '在页面里登录论坛账号，完成后点右上角『完成』。若卡在 Cloudflare 验证，可一键改用手动导入 Cookie。',
                      ),
                      if (_recovery.httpError == null) ...[
                        const SizedBox(height: 6),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            key: ehCookieLoginSwitchManualKey,
                            onPressed: _saving ? null : _switchToManualImport,
                            icon: const Icon(Icons.paste, size: 18),
                            label: const Text('改用手动导入 Cookie'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              Expanded(
                child: OfficialWebViewRecoveryBody(
                  controller: _recovery,
                  isMirrorScoped: false,
                  onReload: _saving ? null : () => unawaited(_reloadPage()),
                  secondaryLabel: '改用手动导入 Cookie',
                  secondaryIcon: Icons.paste,
                  onSecondaryAction: _saving
                      ? null
                      : () => unawaited(_switchToManualImport()),
                  errorPanelKey: ehCookieLoginErrorPanelKey,
                  reloadButtonKey: ehCookieLoginErrorReloadButtonKey,
                  secondaryButtonKey: ehCookieLoginErrorManualButtonKey,
                  child: _buildWebView(context),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Dialog allowing users to paste a full Cookie snippet or fill the three
/// E-Hentai fields (`ipb_member_id`, `ipb_pass_hash`, optional `igneous`).
class EhManualCookieDialog extends StatefulWidget {
  const EhManualCookieDialog({super.key, this.initial});

  final EhCredentials? initial;

  @override
  State<EhManualCookieDialog> createState() => _EhManualCookieDialogState();
}

class _EhManualCookieDialogState extends State<EhManualCookieDialog> {
  final TextEditingController _paste = TextEditingController();
  late final TextEditingController _memberId = TextEditingController(
    text: widget.initial?.ipbMemberId ?? '',
  );
  late final TextEditingController _passHash = TextEditingController(
    text: widget.initial?.ipbPassHash ?? '',
  );
  late final TextEditingController _igneous = TextEditingController(
    text: widget.initial?.igneous ?? '',
  );
  String? _error;

  @override
  void dispose() {
    _paste.dispose();
    _memberId.dispose();
    _passHash.dispose();
    _igneous.dispose();
    super.dispose();
  }

  void _applyParsedText(String raw) {
    final parsed = parseEhCookieMap(raw);
    if (parsed.isEmpty) {
      setState(() => _error = '未能识别有效字段，请检查是否包含 ipb_member_id 和 ipb_pass_hash');
      return;
    }
    setState(() {
      if (parsed.containsKey('ipb_member_id')) {
        _memberId.text = parsed['ipb_member_id']!;
      }
      if (parsed.containsKey('ipb_pass_hash')) {
        _passHash.text = parsed['ipb_pass_hash']!;
      }
      if (parsed.containsKey('igneous')) {
        _igneous.text = parsed['igneous']!;
      }
      final missingId = _memberId.text.trim().isEmpty;
      final missingHash = _passHash.text.trim().isEmpty;
      if (missingId || missingHash) {
        _error =
            '已填入识别到的字段，仍缺少必填项：'
            '${[if (missingId) 'ipb_member_id', if (missingHash) 'ipb_pass_hash'].join('、')}';
      } else {
        _error = null;
      }
    });
  }

  Future<void> _pasteFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text ?? '';
      if (!mounted) {
        return;
      }
      if (text.trim().isEmpty) {
        setState(() => _error = '剪贴板为空，请先复制 Cookie 内容');
        return;
      }
      _paste.text = text;
      _applyParsedText(text);
    } catch (_) {
      if (mounted) {
        setState(() => _error = '读取剪贴板失败，请直接粘贴到文本框');
      }
    }
  }

  void _submit() {
    final creds = EhCredentials.tryFromFields(
      ipbMemberId: _memberId.text,
      ipbPassHash: _passHash.text,
      igneous: _igneous.text,
    );
    if (creds == null) {
      setState(() => _error = '请填写必填项：ipb_member_id 和 ipb_pass_hash');
      return;
    }
    Navigator.of(context).pop(creds);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('手动导入 E-Hentai Cookie'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '可一键粘贴整段文本自动识别（支持换行 key: value 或分号 key=value;），也可直接填写下方字段。凭据仅保存在本机安全存储中。',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 8),
            TextField(
              key: ehManualCookiePasteKey,
              controller: _paste,
              maxLines: 3,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: '粘贴整段 Cookie（可选）',
                hintText:
                    'ipb_member_id: xxx\nipb_pass_hash: yyy\nigneous: zzz',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                OutlinedButton.icon(
                  key: ehManualCookieParseClipboardKey,
                  onPressed: _pasteFromClipboard,
                  icon: const Icon(Icons.content_paste, size: 16),
                  label: const Text('从剪贴板粘贴解析'),
                ),
                TextButton(
                  key: ehManualCookieParseTextKey,
                  onPressed: () => _applyParsedText(_paste.text),
                  child: const Text('解析填入'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: ehManualMemberIdKey,
              controller: _memberId,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'ipb_member_id（必填）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              key: ehManualPassHashKey,
              controller: _passHash,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'ipb_pass_hash（必填）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              key: ehManualIgneousKey,
              controller: _igneous,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'igneous（选填）',
                border: OutlineInputBorder(),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                  fontSize: 12,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: ehManualCookieSaveKey,
          onPressed: _submit,
          child: const Text('保存 Cookie'),
        ),
      ],
    );
  }
}
