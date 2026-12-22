import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_model.dart';

const Key cloudSyncEntryKey = Key('SETTINGS_CLOUD_SYNC_ENTRY');

/// Mobile cloud sync controls. The model is injected so widget tests do not
/// open secure storage or the wnacg account stack. The settings tile builds
/// the production model only when the user taps the entry.
class CloudSyncScreen extends StatefulWidget {
  CloudSyncScreen({super.key, this.model}) {
    if (model == null) {
      throw StateError('云同步页面需要注入模型');
    }
  }

  final CloudSyncScreenModel? model;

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

  @override
  Widget build(BuildContext context) {
    final loggedIn = _model.loggedIn;
    final busy = _model.busy;
    return Scaffold(
      appBar: AppBar(title: const Text('云同步')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: <Widget>[
          ListTile(
            title: Text(loggedIn ? '已登录官网' : '请先登录'),
            subtitle: Text(
              loggedIn
                  ? (_model.nicename == null || _model.nicename!.isEmpty
                        ? '可以开启同步'
                        : _model.nicename!)
                  : '请先登录 wnacg 官网，再开启云同步。',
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
            onChanged: !loggedIn || busy ? null : (bool value) => unawaited(_toggle(value)),
          ),
          if (_model.recoveryCode != null) _recoveryPanel(),
          if (_model.needsRecoveryConfirm && _model.recoveryCode == null)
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
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (_model.message != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(_model.message!),
            ),
          if (loggedIn) ...<Widget>[
            if (_model.pairCode != null)
              ListTile(
                title: const Text('6 位配对码'),
                subtitle: Text(_model.pairCode!),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                key: const Key('cloud_sync_recovery_input'),
                controller: _recoveryInput,
                decoration: const InputDecoration(labelText: '恢复码'),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                key: const Key('cloud_sync_pair_input'),
                controller: _pairInput,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '6 位设备配对短码'),
              ),
            ),
            Wrap(
              spacing: 8,
              children: <Widget>[
                TextButton(
                  onPressed: busy
                      ? null
                      : () => unawaited(_run(() => _model.showPairCode())),
                  child: const Text('生成配对码'),
                ),
                TextButton(
                  onPressed: busy
                      ? null
                      : () => unawaited(
                          _run(() => _model.joinWithPairCode(_pairInput.text)),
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
          OverflowBar(
            spacing: 8,
            children: <Widget>[
              FilledButton(
                key: const Key('cloud_sync_now'),
                onPressed: !loggedIn || busy
                    ? null
                    : () => unawaited(_run(_model.syncNow)),
                child: const Text('立即同步'),
              ),
              FilledButton(
                key: const Key('cloud_sync_restore'),
                onPressed: !loggedIn || busy
                    ? null
                    : () => unawaited(_run(_model.restoreFromCloud)),
                child: const Text('从云端恢复'),
              ),
              TextButton(
                key: const Key('cloud_sync_sign_out'),
                onPressed: busy ? null : () => unawaited(_run(_model.signOut)),
                child: const Text('退出并清除本地同步凭证'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _recoveryPanel() {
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
                onPressed: () => unawaited(_run(() => _model.copyText(code))),
                child: const Text('复制恢复码'),
              ),
              FilledButton(
                key: const Key('cloud_sync_confirm_recovery'),
                onPressed: () => unawaited(_run(_model.confirmRecoverySaved)),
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
