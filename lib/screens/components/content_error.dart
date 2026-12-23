import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/account.dart' as account;
import 'package:wnacg/configs/host.dart' show chooseHost;
import 'error_types.dart';

const Key contentErrorSwitchMirrorButtonKey = Key(
  'CONTENT_ERROR_SWITCH_MIRROR_BUTTON',
);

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

/// Fixed, data-safe first-load failure copy. Never derives text from the raw
/// error, stack trace, page content, host, id or credentials.
({bool isNetwork, String message})? firstLoadFailureCopy(Object? error) {
  if (error is account.AccountSessionChangedException) {
    return (isNetwork: false, message: '登录状态已变化，请重新加载');
  }
  if (error is account.AccountStorageException) {
    return (isNetwork: false, message: '本机会话存储读写失败，请重试');
  }
  if (error is account.AccountException) {
    if (error.stage == account.AccountFailureStage.challengeOrBlocked) {
      return (isNetwork: false, message: '站点返回验证拦截，请稍后重试');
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
        message:
            _favoriteListFailureMessage(error) ?? '页面结构无法确认，请稍后重试',
      ),
      account.AccountErrorKind.invalidHost => (
        isNetwork: false,
        message: '当前分流地址无效，请检查设置',
      ),
    };
  }
  if (errorType('${error ?? ''}') == ERROR_TYPE_NETWORK) {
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
  r'^(?:(?:Bad state|StateError|FormatException|RangeError|ArgumentError|UnsupportedError|TypeError|Exception|Error)\s*(?::\s*|$))+',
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

/// Returns true when [error] indicates a network failure, cross-origin
/// redirect block, or invalid mirror host where switching mirrors can help.
/// Returns false for local-only errors (permissions, storage, parsing, etc.).
bool isMirrorSwitchableError(Object? error) {
  if (error == null ||
      error is account.AccountStorageException ||
      error is account.AccountSessionChangedException) {
    return false;
  }
  if (error is account.AccountException) {
    if (error.stage == account.AccountFailureStage.challengeOrBlocked) {
      return false;
    }
    return error.kind == account.AccountErrorKind.network ||
        error.kind == account.AccountErrorKind.crossOriginBlocked ||
        error.kind == account.AccountErrorKind.invalidHost;
  }
  return errorType('$error') == ERROR_TYPE_NETWORK;
}

class ContentError extends StatelessWidget {
  final Object? error;
  final StackTrace? stackTrace;
  final Future<void> Function() onRefresh;
  final bool showDetail;
  final bool allowSwitchMirror;
  final bool refreshOnHostChange;
  final Future<void> Function(BuildContext context)? onSwitchMirror;

  const ContentError({
    super.key,
    required this.error,
    required this.stackTrace,
    required this.onRefresh,
    this.showDetail = true,
    this.allowSwitchMirror = true,
    this.refreshOnHostChange = true,
    this.onSwitchMirror,
  });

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

  @override
  Widget build(BuildContext context) {
    final mapped = firstLoadFailureCopy(error);
    final type = errorType('$error');
    final (IconData iconData, String message) = mapped != null
        ? (
            mapped.isNetwork ? Icons.wifi_off_rounded : Icons.highlight_off,
            mapped.message,
          )
        : switch (type) {
            ERROR_TYPE_NETWORK => (Icons.wifi_off_rounded, '连接不上啦, 请检查网络'),
            ERROR_TYPE_PERMISSION => (Icons.highlight_off, '没有权限或路径不可用'),
            ERROR_TYPE_TIME => (Icons.timer_off, '请检查设备时间'),
            ERROR_TYPE_UNDER_REVIEW => (Icons.highlight_off, '资源未审核或不可用'),
            _ => (Icons.highlight_off, '啊哦, 被玩坏了'),
          };
    final detail = showDetail && type.isEmpty && mapped == null
        ? _formatErrorDetail(error)
        : '';
    final showSwitchMirror =
        allowSwitchMirror && isMirrorSwitchableError(error);
    final theme = Theme.of(context);
    final iconColor = Colors.grey.shade600;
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
                        Icon(iconData, size: iconSize, color: iconColor),
                        const SizedBox(height: 16),
                        Text(
                          message,
                          style: theme.textTheme.titleMedium,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '(点击刷新)',
                          style: theme.textTheme.bodyMedium,
                          textAlign: TextAlign.center,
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
                        if (showSwitchMirror) ...[
                          const SizedBox(height: 16),
                          OutlinedButton.icon(
                            key: contentErrorSwitchMirrorButtonKey,
                            onPressed: () =>
                                unawaited(_handleSwitchMirror(context)),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(48, 44),
                            ),
                            icon: const Icon(
                              Icons.swap_horiz_rounded,
                              size: 18,
                            ),
                            label: const Text('切换分流'),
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
