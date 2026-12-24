import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_model.dart';

const Key cloudSyncEntryKey = Key('SETTINGS_CLOUD_SYNC_ENTRY');

/// Mobile cloud sync controls. The model is injected so widget tests do not
/// open secure storage or the wnacg account stack. The settings tile builds
/// the production model only when the user taps the entry.
class CloudSyncScreen extends StatefulWidget {
  CloudSyncScreen({super.key, this.model, this.onLogin}) {
    if (model == null) {
      throw StateError('云同步页面需要注入模型');
    }
  }

  final CloudSyncScreenModel? model;
  final Future<bool> Function(BuildContext context)? onLogin;

  @override
  State<CloudSyncScreen> createState() => _CloudSyncScreenState();
}

class _CloudSyncScreenState extends State<CloudSyncScreen> {
  late final CloudSyncScreenModel _model = widget.model!;
  late final TextEditingController _url = TextEditingController(
    text: _model.serverUrl,
  );
  final FocusNode _urlFocusNode = FocusNode();
  final TextEditingController _recoveryInput = TextEditingController();
  final TextEditingController _pairInput = TextEditingController();
  bool _urlTouched = false;
  bool _loggingIn = false;
  bool _bannerDismissed = false;
  bool _confirmingLeave = false;
  bool _allowPopOnce = false;
  String? _lastError;
  String? _lastMessage;

  @override
  void initState() {
    super.initState();
    _lastError = _model.error;
    _lastMessage = _model.message;
    _urlFocusNode.addListener(_onUrlFocusChange);
    _model.addListener(_onModel);
    unawaited(_model.load());
  }

  @override
  void dispose() {
    _urlFocusNode.removeListener(_onUrlFocusChange);
    _urlFocusNode.dispose();
    _model.removeListener(_onModel);
    _url.dispose();
    _recoveryInput.dispose();
    _pairInput.dispose();
    super.dispose();
  }

  void _onUrlFocusChange() {
    if (!_urlFocusNode.hasFocus && !_model.busy && _urlTouched) {
      unawaited(_commitServerUrl());
    }
  }

  void _onModel() {
    if (!mounted) {
      return;
    }
    if (!_urlTouched && _url.text != _model.serverUrl) {
      _url.text = _model.serverUrl;
    }
    if (_model.error != _lastError || _model.message != _lastMessage) {
      _lastError = _model.error;
      _lastMessage = _model.message;
      _bannerDismissed = false;
    }
    setState(() {});
  }

  Future<bool> _commitServerUrl() async {
    if (mounted && _bannerDismissed) {
      setState(() {
        _bannerDismissed = false;
      });
    }
    final typed = _url.text.trim();
    await _model.setServerUrl(_url.text);
    if (!mounted) {
      return false;
    }
    if (_model.error != null) {
      return false;
    }
    if (typed.isNotEmpty && _model.serverUrl != typed) {
      return false;
    }
    return true;
  }

  Future<void> _toggle(bool value) async {
    if (!await _commitServerUrl()) {
      return;
    }
    await _model.setEnabled(value);
  }

  Future<void> _run(
    Future<void> Function() action, {
    bool commitUrl = false,
  }) async {
    if (mounted && _bannerDismissed) {
      setState(() {
        _bannerDismissed = false;
      });
    }
    if (commitUrl && !await _commitServerUrl()) {
      return;
    }
    await action();
    if (!mounted) {
      return;
    }
  }

  Future<void> _handleLogin() async {
    final onLogin = widget.onLogin;
    if (onLogin == null || _loggingIn || _model.busy) {
      return;
    }
    setState(() {
      _loggingIn = true;
      _bannerDismissed = false;
    });
    try {
      final loggedIn = await onLogin(context);
      if (!mounted) {
        return;
      }
      if (loggedIn) {
        await _model.load();
      }
    } finally {
      if (mounted) {
        setState(() {
          _loggingIn = false;
        });
      }
    }
  }

  Future<void> _confirmSignOut() async {
    if (_model.busy) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        final colorScheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: const Text('确认退出云同步？'),
          content: const Text(
            '退出后将删除本机保存的数据密钥和同步凭证。如果没有保存一次性恢复码，之后将无法解密云端数据。本机已有的阅读记录、偏好和清单不会被删除。',
          ),
          actions: <Widget>[
            TextButton(
              key: const Key('cloud_sync_sign_out_cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              key: const Key('cloud_sync_sign_out_confirm'),
              style: TextButton.styleFrom(foregroundColor: colorScheme.error),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('退出并清除'),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) {
      return;
    }
    await _run(_model.signOut);
  }

  Future<void> _confirmLeaveWithRecoveryCode() async {
    if (_confirmingLeave || _model.recoveryCode == null) {
      return;
    }
    _confirmingLeave = true;
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (BuildContext dialogContext) {
          final colorScheme = Theme.of(dialogContext).colorScheme;
          return AlertDialog(
            title: const Text('尚未确认保存恢复码'),
            content: const Text(
              '离开此页面后，一次性恢复码将不会再显示。如果尚未保存，之后将无法在新设备上恢复云端数据。确定要离开吗？',
            ),
            actions: <Widget>[
              TextButton(
                key: const Key('cloud_sync_leave_cancel'),
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('留下保存'),
              ),
              TextButton(
                key: const Key('cloud_sync_leave_confirm'),
                style: TextButton.styleFrom(foregroundColor: colorScheme.error),
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const Text('仍要离开'),
              ),
            ],
          );
        },
      );
      if (!mounted || confirmed != true) {
        return;
      }
      setState(() {
        _allowPopOnce = true;
      });
      Navigator.of(context).pop();
    } finally {
      _confirmingLeave = false;
    }
  }

  Widget? _buildStatusBanner(BuildContext context) {
    if (_bannerDismissed) {
      return null;
    }
    final isError = _model.error != null;
    final text = isError ? _model.error : _model.message;
    if (text == null || text.isEmpty) {
      return null;
    }
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final backgroundColor = isError
        ? colorScheme.error.withValues(alpha: isDark ? 0.22 : 0.10)
        : colorScheme.primary.withValues(alpha: isDark ? 0.18 : 0.08);
    final borderColor = isError
        ? colorScheme.error.withValues(alpha: 0.28)
        : theme.dividerColor;
    final foregroundColor = isError ? colorScheme.error : colorScheme.onSurface;
    return Material(
      key: const Key('cloud_sync_status_banner'),
      color: backgroundColor,
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: borderColor)),
        ),
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Row(
          children: <Widget>[
            Icon(
              isError ? Icons.error_outline : Icons.info_outline,
              size: 18,
              color: foregroundColor,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: foregroundColor,
                ),
              ),
            ),
            IconButton(
              key: const Key('cloud_sync_banner_dismiss'),
              tooltip: '关闭提示',
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              color: foregroundColor,
              onPressed: () {
                setState(() {
                  _bannerDismissed = true;
                });
              },
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loggedIn = _model.loggedIn;
    final busy = _model.busy;
    final hasRecoveryCode = _model.recoveryCode != null;
    final canSync = !busy && _model.enabled && !_model.needsRecoveryConfirm;
    final readinessHint = !busy && !canSync
        ? (!_model.enabled ? '请先开启云同步后再执行手动同步或恢复' : '请先确认已保存恢复码后再执行手动同步或恢复')
        : null;
    final statusBanner = _buildStatusBanner(context);

    return PopScope(
      canPop: _allowPopOnce || !hasRecoveryCode,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop || !hasRecoveryCode) {
          return;
        }
        unawaited(_confirmLeaveWithRecoveryCode());
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('云同步')),
        body: Column(
          children: <Widget>[
            if (busy || _loggingIn)
              const LinearProgressIndicator(
                key: Key('cloud_sync_busy_indicator'),
              ),
            ?statusBanner,
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 24),
                children: <Widget>[
                  if (!loggedIn) ...<Widget>[
                    _signedOutCard(context, busy: busy),
                  ] else ...<Widget>[
                    ListTile(
                      title: const Text('已登录官网'),
                      subtitle: Text(
                        _model.nicename == null || _model.nicename!.isEmpty
                            ? '可以开启同步'
                            : _model.nicename!,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: TextField(
                        key: const Key('cloud_sync_server_url'),
                        controller: _url,
                        focusNode: _urlFocusNode,
                        enabled: !busy,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          labelText: '同步服务地址',
                          hintText: 'https://',
                          helperText: '执行操作时自动保存地址',
                        ),
                        onChanged: (_) => _urlTouched = true,
                        onSubmitted: (_) {
                          unawaited(_commitServerUrl());
                        },
                      ),
                    ),
                    SwitchListTile(
                      key: const Key('cloud_sync_enabled'),
                      title: const Text('开启云同步'),
                      subtitle: const Text('关闭后保留本机数据密钥，下次开启不会重新生成恢复码'),
                      value: _model.enabled,
                      onChanged: busy
                          ? null
                          : (bool value) => unawaited(_toggle(value)),
                    ),
                    if (_model.recoveryCode != null) _recoveryPanel(busy: busy),
                    if (_model.needsRecoveryConfirm &&
                        _model.recoveryCode == null)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: Text('恢复码只展示一次。如果刚才没有保存，请退出并清除本地同步凭证，然后重新开启。'),
                      ),
                    if (_model.viewLogCleanNotice != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: Text(_model.viewLogCleanNotice!),
                      ),
                    const Divider(),
                    ExpansionTile(
                      key: const Key('cloud_sync_pairing_section'),
                      initiallyExpanded: _model.pairCode != null,
                      title: const Text('其他设备配对与恢复'),
                      subtitle: const Text('生成 6 位配对码，或使用配对码/恢复码接入云端数据'),
                      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      children: <Widget>[
                        if (_model.pairCode != null)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('6 位配对码'),
                            subtitle: Text(_model.pairCode!),
                          ),
                        TextField(
                          key: const Key('cloud_sync_recovery_input'),
                          controller: _recoveryInput,
                          enabled: !busy,
                          decoration: const InputDecoration(labelText: '恢复码'),
                        ),
                        TextField(
                          key: const Key('cloud_sync_pair_input'),
                          controller: _pairInput,
                          enabled: !busy,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '6 位设备配对短码',
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          children: <Widget>[
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => unawaited(
                                      _run(
                                        () => _model.showPairCode(),
                                        commitUrl: true,
                                      ),
                                    ),
                              child: const Text('生成配对码'),
                            ),
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => unawaited(
                                      _run(
                                        () => _model.joinWithPairCode(
                                          _pairInput.text,
                                        ),
                                        commitUrl: true,
                                      ),
                                    ),
                              child: const Text('用配对码加入'),
                            ),
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => unawaited(
                                      _run(
                                        () => _model.restoreWithRecoveryCode(
                                          _recoveryInput.text,
                                        ),
                                        commitUrl: true,
                                      ),
                                    ),
                              child: const Text('用恢复码恢复'),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const Divider(),
                    for (final bucket in _model.buckets)
                      ListTile(
                        key: Key('cloud_sync_bucket_${bucket.name}'),
                        title: Text(bucket.label),
                        subtitle: Text(
                          bucket.syncedAtMs == null
                              ? bucket.detail
                              : '${bucket.detail} ${_formatSyncTime(bucket.syncedAtMs!)}',
                        ),
                      ),
                    const Divider(),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          if (readinessHint != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(
                                readinessHint,
                                key: const Key('cloud_sync_readiness_hint'),
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                              ),
                            ),
                          OverflowBar(
                            spacing: 8,
                            children: <Widget>[
                              FilledButton(
                                key: const Key('cloud_sync_now'),
                                onPressed: canSync
                                    ? () => unawaited(
                                        _run(_model.syncNow, commitUrl: true),
                                      )
                                    : null,
                                child: const Text('立即同步'),
                              ),
                              OutlinedButton(
                                key: const Key('cloud_sync_restore'),
                                onPressed: canSync
                                    ? () => unawaited(
                                        _run(
                                          _model.restoreFromCloud,
                                          commitUrl: true,
                                        ),
                                      )
                                    : null,
                                child: const Text('从云端恢复'),
                              ),
                              TextButton(
                                key: const Key('cloud_sync_sign_out'),
                                onPressed: busy
                                    ? null
                                    : () => unawaited(_confirmSignOut()),
                                child: const Text('退出并清除本地同步凭证'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _signedOutCard(BuildContext context, {required bool busy}) {
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Card(
        key: const Key('cloud_sync_signed_out_card'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('请先登录', style: textTheme.titleMedium),
              const SizedBox(height: 8),
              const Text('请先登录 wnacg 官网，再开启云同步。'),
              const SizedBox(height: 16),
              FilledButton(
                key: const Key('cloud_sync_login'),
                onPressed: busy || _loggingIn || widget.onLogin == null
                    ? null
                    : () => unawaited(_handleLogin()),
                child: const Text('登录官网'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _recoveryPanel({required bool busy}) {
    final code = _model.recoveryCode!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text('这是一次性恢复码。请现在保存，关闭后不会再显示。'),
          const SizedBox(height: 8),
          SelectableText(code, key: const Key('cloud_sync_recovery_code')),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: <Widget>[
              FilledButton(
                key: const Key('cloud_sync_copy_recovery'),
                onPressed: busy
                    ? null
                    : () => unawaited(_run(() => _model.copyText(code))),
                child: const Text('复制恢复码'),
              ),
              FilledButton(
                key: const Key('cloud_sync_confirm_recovery'),
                onPressed: busy
                    ? null
                    : () => unawaited(_run(_model.confirmRecoverySaved)),
                child: const Text('我已保存恢复码'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _formatSyncTime(int ms) {
  final time = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}';
}
