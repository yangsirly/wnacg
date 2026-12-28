import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/backend/doh.dart' show DohException;
import 'package:wnacg/backend/site.dart' as site;
import 'package:wnacg/configs/doh.dart' show chooseDohProvider;
import 'package:wnacg/configs/host.dart' show chooseHost;
import 'package:wnacg/configs/login_state.dart' as login_state;
import 'package:wnacg/screens/site_challenge_screen.dart';
import 'package:wnacg/screens/site_login_screen.dart';

import 'error_types.dart';

const Key contentErrorSwitchMirrorButtonKey = Key(
  'CONTENT_ERROR_SWITCH_MIRROR_BUTTON',
);
const Key contentErrorDohButtonKey = Key('CONTENT_ERROR_DOH_BUTTON');
const Key contentErrorVerifyWebViewButtonKey = Key(
  'CONTENT_ERROR_VERIFY_WEBVIEW_BUTTON',
);
const Key contentErrorReloginButtonKey = Key('CONTENT_ERROR_RELOGIN_BUTTON');

const int _maxErrorDetailLength = 160;

final RegExp _favoriteListIssueCodePattern = RegExp(
  r'^(?:F(?:0[1-5]|1[0-7])(?:/D(?:0[1-5]|1[0-7]))?|D(?:0[1-5]|1[0-7]))$',
);

String _favoriteListIssueReason(String code) {
  return switch (code.substring(1, 3)) {
    '01' => '暂时无法核实登录状态',
    '02' || '03' => '书架请求未完成',
    '04' || '05' => '收藏夹或页码未确认',
    _ => '书架内容未能识别',
  };
}

/// Fixed copy for classified favorites-list failures. Only accepts an
/// allowlisted code from the account helper; anything else keeps the generic
/// copy and never surfaces raw error text.
String? _favoriteListFailureMessage(account.AccountException error) {
  final code = account.favoriteListIssueCode(error);
  if (code == null || !_favoriteListIssueCodePattern.hasMatch(code)) {
    return null;
  }
  return '${_favoriteListIssueReason(code)}（$code）';
}

bool _isRateLimitError(Object? error) {
  if (error == null) return false;
  if (error is site.SiteHttpException) {
    return error.statusCode == 429;
  }
  return errorType('$error') == errorTypeRateLimit;
}

bool _isServerError(Object? error) {
  if (error == null) return false;
  if (error is site.SiteHttpException) {
    return error.statusCode == 500 ||
        error.statusCode == 502 ||
        error.statusCode == 504;
  }
  return errorType('$error') == errorTypeServer;
}

/// Returns true when [error] represents a Cloudflare/WAF challenge, HTTP
/// 403/503 block, or HTTP 429 rate limit that can be resolved in an inline
/// same-origin WebView.
bool isChallengeOrBlockError(Object? error) {
  if (error == null) return false;
  if (error is site.SiteChallengeException) return true;
  if (error is site.SiteHttpException) {
    return error.statusCode == 403 ||
        error.statusCode == 503 ||
        error.statusCode == 429;
  }
  if (error is account.AccountException &&
      error.stage == account.AccountFailureStage.challengeOrBlocked) {
    return true;
  }
  final classified = errorType('$error');
  return classified == errorTypeChallenge || classified == errorTypeRateLimit;
}

/// Returns true when [error] indicates an expired or changed login session
/// that can be recovered by re-authenticating in [SiteLoginScreen].
bool isReloginRecoverableError(Object? error) {
  if (error == null) return false;
  if (error is account.AccountSessionChangedException) return true;
  if (error is account.AccountException &&
      error.kind == account.AccountErrorKind.noLogin) {
    return true;
  }
  return false;
}

/// Returns true when [error] represents an encrypted DNS (DoH) resolution or
/// transport failure, including typed [DohException], wrapped
/// [account.AccountException] network errors carrying a DoH marker, and
/// stringified DoH error messages.
bool isDohError(Object? error) {
  if (error == null ||
      error is account.AccountStorageException ||
      error is account.AccountSessionChangedException ||
      isChallengeOrBlockError(error)) {
    return false;
  }
  if (error is DohException) {
    return true;
  }
  if (error is account.AccountException) {
    return error.kind == account.AccountErrorKind.network &&
        errorType('$error') == errorTypeDoh;
  }
  return errorType('$error') == errorTypeDoh;
}

/// Fixed, data-safe first-load failure copy. Never derives text from the raw
/// error, stack trace, page content, host, id or credentials.
({bool isNetwork, String message})? firstLoadFailureCopy(Object? error) {
  if (error is site.SiteChallengeException) {
    return (isNetwork: false, message: '站点触发安全验证，请先完成验证或切换分流后重试');
  }
  if (error is site.SiteHttpException &&
      (error.statusCode == 403 || error.statusCode == 503)) {
    return (isNetwork: false, message: '站点拒绝访问或触发安全验证，请先完成验证或切换分流后重试');
  }
  if (error is site.SiteHttpException && error.statusCode == 429) {
    return (isNetwork: false, message: '请求过于频繁，请稍后重试、完成验证或切换分流');
  }
  if (error is site.SiteHttpException &&
      (error.statusCode == 500 ||
          error.statusCode == 502 ||
          error.statusCode == 504)) {
    return (isNetwork: false, message: '当前分流服务器异常，请稍后重试或切换分流');
  }
  if (error is account.AccountSessionChangedException) {
    return (isNetwork: false, message: '登录状态已变化，请重新登录或重新加载');
  }
  if (error is account.AccountStorageException) {
    return (isNetwork: false, message: '本机会话存储读写失败，请重试');
  }
  if (isDohError(error)) {
    return (isNetwork: true, message: '加密 DNS 解析失败，请切换或关闭加密 DNS 后重试');
  }
  if (error is account.AccountException) {
    if (error.stage == account.AccountFailureStage.challengeOrBlocked) {
      return (isNetwork: false, message: '站点返回验证拦截，请先完成验证或切换分流后重试');
    }
    return switch (error.kind) {
      account.AccountErrorKind.network => (
        isNetwork: true,
        message: '连接不上啦, 请检查网络',
      ),
      account.AccountErrorKind.noLogin => (
        isNetwork: false,
        message: '登录态已失效，请重新登录',
      ),
      account.AccountErrorKind.crossOriginBlocked => (
        isNetwork: false,
        message: '检测到跨站跳转并已拦截，请检查分流后重试',
      ),
      account.AccountErrorKind.unsupportedRoute => (
        isNetwork: false,
        message: '不支持当前页面路由，请稍后重试',
      ),
      account.AccountErrorKind.invalidResponse => (
        isNetwork: false,
        message: _favoriteListFailureMessage(error) ?? '页面结构无法确认，请稍后重试',
      ),
      account.AccountErrorKind.invalidHost => (
        isNetwork: false,
        message: '当前分流地址无效，请检查设置',
      ),
    };
  }
  final classified = errorType('${error ?? ''}');
  if (classified == errorTypeChallenge) {
    return (isNetwork: false, message: '站点触发安全验证，请先完成验证或切换分流后重试');
  }
  if (classified == errorTypeRateLimit) {
    return (isNetwork: false, message: '请求过于频繁，请稍后重试、完成验证或切换分流');
  }
  if (classified == errorTypeServer) {
    return (isNetwork: false, message: '当前分流服务器异常，请稍后重试或切换分流');
  }
  if (classified == errorTypeNetwork) {
    return (isNetwork: true, message: '连接不上啦, 请检查网络');
  }
  return null;
}

final RegExp _sensitiveDetailPattern = RegExp(
  r'(?:^|[\s;?,&])(?:set-cookie|cookie|authorization|phpsessid|wnacg_auth|password|passwd|secret|token)\s*[:=]|\bbearer\s+\S+|<!doctype|<html\b',
  caseSensitive: false,
);
final RegExp _urlPattern = RegExp(
  r'https?://[^\s)\]>"]+',
  caseSensitive: false,
);
final RegExp _windowsPathPattern = RegExp(r'''[a-zA-Z]:\\[^\s"'()]+''');
final RegExp _unixPathPattern = RegExp(
  r'''(^|[\s"'=(])(/(?:data|storage|sdcard|Users|home|var|tmp|private|opt|etc)/[^\s"'()]+)''',
);
final RegExp _rawExceptionPrefixPattern = RegExp(
  r'^(?:(?:Bad state|StateError|FormatException|RangeError|ArgumentError|UnsupportedError|TypeError|DohException|Exception|Error)\s*(?::\s*|$))+',
);
final RegExp _whitespacePattern = RegExp(r'\s+');

String _formatErrorDetail(Object? error) {
  if (error == null) return '';
  final firstLine = '$error'
      .split(RegExp(r'\r?\n'))
      .map((line) => line.trim())
      .firstWhere((line) => line.isNotEmpty, orElse: () => '');
  if (firstLine.isEmpty || _sensitiveDetailPattern.hasMatch(firstLine)) {
    return '';
  }
  var sanitized = firstLine.replaceFirst(_rawExceptionPrefixPattern, '').trim();
  if (sanitized.isEmpty) return '';
  sanitized = sanitized.replaceAllMapped(_urlPattern, (match) {
    final uri = Uri.tryParse(match.group(0)!);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return '<url>';
    }
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
    ).toString();
  });
  sanitized = sanitized.replaceAll(_windowsPathPattern, '<path>');
  sanitized = sanitized.replaceAllMapped(
    _unixPathPattern,
    (match) => '${match.group(1)}<path>',
  );
  sanitized = sanitized.replaceAll(_whitespacePattern, ' ').trim();
  if (sanitized.length > _maxErrorDetailLength) {
    return '${sanitized.substring(0, _maxErrorDetailLength)}…';
  }
  return sanitized;
}

/// Returns true when [error] indicates a network failure, anti-bot challenge /
/// HTTP 403, 429, or 503 block, HTTP 500/502/504 server error, cross-origin
/// redirect block, or invalid mirror host where switching mirrors can help.
/// Returns false for local-only errors (permissions, storage, parsing, etc.).
bool isMirrorSwitchableError(Object? error) {
  if (error == null ||
      error is account.AccountStorageException ||
      error is account.AccountSessionChangedException) {
    return false;
  }
  if (isChallengeOrBlockError(error) ||
      _isServerError(error) ||
      isDohError(error)) {
    return true;
  }
  if (error is account.AccountException) {
    return error.kind == account.AccountErrorKind.network ||
        error.kind == account.AccountErrorKind.crossOriginBlocked ||
        error.kind == account.AccountErrorKind.invalidHost;
  }
  return errorType('$error') == errorTypeNetwork;
}

/// Returns true when [error] represents a network connectivity or DNS failure
/// where enabling or switching encrypted DNS (DoH) can help recover.
bool isDohRecoverableError(Object? error) {
  if (error == null ||
      error is account.AccountStorageException ||
      error is account.AccountSessionChangedException ||
      isChallengeOrBlockError(error) ||
      _isServerError(error)) {
    return false;
  }
  if (isDohError(error)) {
    return true;
  }
  if (error is account.AccountException) {
    return error.kind == account.AccountErrorKind.network;
  }
  return errorType('$error') == errorTypeNetwork;
}

class ContentError extends StatelessWidget {
  final Object? error;
  final StackTrace? stackTrace;
  final Future<void> Function() onRefresh;
  final bool showDetail;
  final bool allowSwitchMirror;
  final bool allowDohRecovery;
  final bool allowChallengeRecovery;
  final bool allowReloginRecovery;
  final bool refreshOnHostChange;
  final Future<void> Function(BuildContext context)? onSwitchMirror;
  final Future<void> Function(BuildContext context)? onConfigureDoh;
  final Future<bool?> Function(BuildContext context)? onVerifyChallenge;
  final Future<bool?> Function(BuildContext context)? onRelogin;
  final String fallbackMessage;
  final String retryHint;
  final IconData fallbackIcon;
  final Key? retryAreaKey;
  final Key verifyWebViewButtonKey;
  final Key reloginButtonKey;
  final Key switchMirrorButtonKey;
  final Key dohButtonKey;
  @visibleForTesting
  static String? debugOperatingSystemOverride;

  @visibleForTesting
  final String? operatingSystemOverride;

  const ContentError({
    super.key,
    required this.error,
    required this.stackTrace,
    required this.onRefresh,
    this.showDetail = true,
    this.allowSwitchMirror = true,
    this.allowDohRecovery = true,
    this.allowChallengeRecovery = true,
    this.allowReloginRecovery = true,
    this.refreshOnHostChange = true,
    this.onSwitchMirror,
    this.onConfigureDoh,
    this.onVerifyChallenge,
    this.onRelogin,
    this.fallbackMessage = '内容加载失败，请稍后重试',
    this.retryHint = '(点击刷新)',
    this.fallbackIcon = Icons.highlight_off,
    this.retryAreaKey,
    this.verifyWebViewButtonKey = contentErrorVerifyWebViewButtonKey,
    this.reloginButtonKey = contentErrorReloginButtonKey,
    this.switchMirrorButtonKey = contentErrorSwitchMirrorButtonKey,
    this.dohButtonKey = contentErrorDohButtonKey,
    this.operatingSystemOverride,
  });

  Future<void> _handleConfigureDoh(BuildContext context) async {
    final handler = onConfigureDoh;
    if (handler != null) {
      await handler(context);
      return;
    }
    final changed = await chooseDohProvider(context);
    if (!changed || !context.mounted) {
      return;
    }
    await onRefresh();
  }

  Future<void> _handleSwitchMirror(BuildContext context) async {
    final handler = onSwitchMirror;
    if (handler != null) {
      await handler(context);
      return;
    }
    final changed = await chooseHost(context);
    if (!changed || !refreshOnHostChange || !context.mounted) {
      return;
    }
    await onRefresh();
  }

  Future<void> _handleVerifyChallenge(BuildContext context) async {
    final handler = onVerifyChallenge;
    final bool? verified;
    if (handler != null) {
      verified = await handler(context);
    } else {
      verified = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(builder: (_) => const SiteChallengeScreen()),
      );
    }
    if (verified != true || !context.mounted) {
      return;
    }
    await onRefresh();
  }

  Future<void> _handleRelogin(BuildContext context) async {
    final handler = onRelogin;
    final bool? loggedIn;
    if (handler != null) {
      loggedIn = await handler(context);
    } else {
      loggedIn = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          builder: (_) =>
              const SiteLoginScreen(path: account.verifiedLoginPath),
        ),
      );
      if (loggedIn == true) {
        unawaited(login_state.reloadLogin());
      }
    }
    if (loggedIn != true || !context.mounted) {
      return;
    }
    await onRefresh();
  }

  @override
  Widget build(BuildContext context) {
    final isDoh = isDohError(error);
    final mapped = firstLoadFailureCopy(error);
    final type = errorType('$error');
    final (IconData iconData, String message) = mapped != null
        ? (
            isDoh
                ? Icons.dns_outlined
                : mapped.isNetwork
                ? Icons.wifi_off_rounded
                : _isRateLimitError(error)
                ? Icons.gpp_maybe_outlined
                : _isServerError(error)
                ? Icons.cloud_off_rounded
                : (isChallengeOrBlockError(error)
                      ? Icons.verified_user_outlined
                      : fallbackIcon),
            mapped.message,
          )
        : switch (type) {
            errorTypeDoh => (
              Icons.dns_outlined,
              '加密 DNS 解析失败，请切换或关闭加密 DNS 后重试',
            ),
            errorTypeNetwork => (Icons.wifi_off_rounded, '连接不上啦, 请检查网络'),
            errorTypePermission => (Icons.highlight_off, '没有权限或路径不可用'),
            errorTypeTime => (Icons.timer_off, '请检查设备时间'),
            errorTypeUnderReview => (Icons.highlight_off, '资源未审核或不可用'),
            errorTypeChallenge => (
              Icons.verified_user_outlined,
              '站点触发安全验证，请先完成验证或切换分流后重试',
            ),
            errorTypeRateLimit => (
              Icons.gpp_maybe_outlined,
              '请求过于频繁，请稍后重试、完成验证或切换分流',
            ),
            errorTypeServer => (
              Icons.cloud_off_rounded,
              '当前分流服务器异常，请稍后重试或切换分流',
            ),
            _ => (fallbackIcon, fallbackMessage),
          };
    final detail = showDetail && type.isEmpty && mapped == null
        ? _formatErrorDetail(error)
        : '';
    final os =
        operatingSystemOverride ??
        ContentError.debugOperatingSystemOverride ??
        Platform.operatingSystem;
    final showVerifyWebView =
        allowChallengeRecovery &&
        isChallengeOrBlockError(error) &&
        LoginWebViewPolicy.isSupportedOperatingSystem(os);
    final showRelogin =
        allowReloginRecovery && isReloginRecoverableError(error);
    final showSwitchMirror =
        allowSwitchMirror && isMirrorSwitchableError(error);
    final showDohRecovery = allowDohRecovery && isDohRecoverableError(error);
    final actionButtons = <Widget>[
      if (showVerifyWebView)
        FilledButton.icon(
          key: verifyWebViewButtonKey,
          onPressed: () => unawaited(_handleVerifyChallenge(context)),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 44)),
          icon: const Icon(Icons.verified_user_outlined, size: 18),
          label: const Text('前往验证'),
        ),
      if (showRelogin)
        FilledButton.icon(
          key: reloginButtonKey,
          onPressed: () => unawaited(_handleRelogin(context)),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 44)),
          icon: const Icon(Icons.login_rounded, size: 18),
          label: const Text('重新登录'),
        ),
      if (showDohRecovery && isDoh)
        FilledButton.icon(
          key: dohButtonKey,
          onPressed: () => unawaited(_handleConfigureDoh(context)),
          style: FilledButton.styleFrom(minimumSize: const Size(48, 44)),
          icon: const Icon(Icons.dns_outlined, size: 18),
          label: const Text('加密 DNS'),
        ),
      if (showSwitchMirror)
        OutlinedButton.icon(
          key: switchMirrorButtonKey,
          onPressed: () => unawaited(_handleSwitchMirror(context)),
          style: OutlinedButton.styleFrom(minimumSize: const Size(48, 44)),
          icon: const Icon(Icons.swap_horiz_rounded, size: 18),
          label: const Text('切换分流'),
        ),
      if (showDohRecovery && !isDoh)
        OutlinedButton.icon(
          key: dohButtonKey,
          onPressed: () => unawaited(_handleConfigureDoh(context)),
          style: OutlinedButton.styleFrom(minimumSize: const Size(48, 44)),
          icon: const Icon(Icons.dns_outlined, size: 18),
          label: const Text('加密 DNS'),
        ),
    ];
    final theme = Theme.of(context);
    final iconColor = theme.colorScheme.onSurfaceVariant;
    return Semantics(
      container: true,
      button: true,
      onTapHint: '刷新',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onRefresh,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final iconSize =
                constraints.hasBoundedHeight && constraints.maxHeight < 360
                ? 48.0
                : 64.0;
            return SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: constraints.hasBoundedWidth
                      ? constraints.maxWidth
                      : 0,
                  minHeight: constraints.hasBoundedHeight
                      ? constraints.maxHeight
                      : 0,
                ),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 16,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        MetaData(
                          key: retryAreaKey,
                          behavior: HitTestBehavior.opaque,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(iconData, size: iconSize, color: iconColor),
                              const SizedBox(height: 16),
                              Text(
                                message,
                                style: theme.textTheme.titleMedium,
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                retryHint,
                                style: theme.textTheme.bodyMedium,
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                        if (detail.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Text(
                            detail,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: iconColor,
                            ),
                            textAlign: TextAlign.center,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                        if (actionButtons.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            alignment: WrapAlignment.center,
                            children: actionButtons,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
