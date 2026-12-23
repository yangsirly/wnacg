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
  final TextEditingController _recoveryInput = TextEditingController();
  final TextEditingController _pairInput = TextEditingController();
  bool _urlTouched = false;
  bool _loggingIn = false;

  @override
  void initState() {
    super.initState();
    _model.addListener(_onModel);
    unawaited(_model.load());
  }

  @override
  void dispose() {
    _model.removeListener(_onModel);
    _url.dispose();
    _recoveryInput.dispose();
    _pairInput.dispose();
    super.dispose();
  }

  void _onModel() {
    if (!mounted) {
      return;
    }
    if (!_urlTouched && _url.text != _model.serverUrl) {
      _url.text = _model.serverUrl;
    }
    setState(() {});
  }

  Future<void> _toggle(bool value) async {
    await _model.setServerUrl(_url.text);
    if (!mounted) {
      return;
    }
    final typed = _url.text.trim();
    if (typed.isNotEmpty && _model.serverUrl != typed) {
      return;
    }
    await _model.setEnabled(value);
  }

  Future<void> _run(Future<void> Function() action) async {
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

  @override
  Widget build(BuildContext context) {
    final loggedIn = _model.loggedIn;
    final busy = _model.busy;
    return Scaffold(
      appBar: AppBar(title: const Text('云同步')),
      body: Column(
        children: <Widget>[
          if (busy || _loggingIn)
            const LinearProgressIndicator(
              key: Key('cloud_sync_busy_indicator'),
            ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 24),
              children: <Widget>[
                if (!loggedIn) ...<Widget>[
                  _signedOutCard(context, busy: busy),
                  if (_model.error != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(
                        _model.error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  if (_model.message != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(_model.message!),
                    ),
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
                      enabled: !busy,
                      keyboardType: TextInputType.url,
                      decoration: const InputDecoration(
                        labelText: '同步服务地址',
                        hintText: 'https://',
                      ),
                      onChanged: (_) => _urlTouched = true,
                      onSubmitted: (String value) {
                        unawaited(_model.setServerUrl(value));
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
                      child: Text(
                        '恢复码只展示一次。如果刚才没有保存，请退出并清除本地同步凭证，然后重新开启。',
                      ),
                    ),
                  if (_model.viewLogCleanNotice != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(_model.viewLogCleanNotice!),
                    ),
                  if (_model.error != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(
                        _model.error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  if (_model.message != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(_model.message!),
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
                                : () =>
                                      unawaited(_run(() => _model.showPairCode())),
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
                    child: OverflowBar(
                      spacing: 8,
                      children: <Widget>[
                        FilledButton(
                          key: const Key('cloud_sync_now'),
                          onPressed: busy
                              ? null
                              : () => unawaited(_run(_model.syncNow)),
                          child: const Text('立即同步'),
                        ),
                        FilledButton(
                          key: const Key('cloud_sync_restore'),
                          onPressed: busy
                              ? null
                              : () => unawaited(_run(_model.restoreFromCloud)),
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
                  ),
                ],
              ],
            ),
          ),
        ],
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
