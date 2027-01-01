import 'dart:async';

import 'package:flutter/material.dart';
import 'package:wnacg/backend/cloud_sync/cloud_sync_client.dart';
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
  final FocusNode _recoveryInputFocus = FocusNode();
  final TextEditingController _mismatchRecoveryInput = TextEditingController();
  final TextEditingController _customPassphrase = TextEditingController();
  final TextEditingController _customPassphraseConfirm =
      TextEditingController();
  final TextEditingController _pairInput = TextEditingController();
  final ExpansibleController _pairingController = ExpansibleController();
  bool _urlTouched = false;
  String? _urlValidationError;
  String? _customPassphraseError;
  String? _mismatchRecoveryError;
  bool _obscureCustomPassphrase = true;
  bool _pairingExpanded = false;
  bool _setupHelpExpanded = false;
  String? _copiedRecoveryCode;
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
    _recoveryInputFocus.dispose();
    _mismatchRecoveryInput.dispose();
    _customPassphrase.dispose();
    _customPassphraseConfirm.dispose();
    _pairInput.dispose();
    _pairingController.dispose();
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
      _urlValidationError = null;
    }
    if (_model.recoveryCode == null ||
        _model.recoveryCode != _copiedRecoveryCode) {
      _copiedRecoveryCode = null;
    }
    if (!_model.hasDecryptError && _mismatchRecoveryError != null) {
      _mismatchRecoveryError = null;
    }
    if (_model.pairCode != null && !_pairingExpanded) {
      _expandPairingSection();
    }
    if (_model.error != _lastError || _model.message != _lastMessage) {
      _lastError = _model.error;
      _lastMessage = _model.message;
      _bannerDismissed = false;
    }
    setState(() {});
  }

  bool get _isRecoveryConfirmPhase =>
      _model.recoveryCode != null || _model.needsRecoveryConfirm;

  bool get _isActiveManagementPhase =>
      !_isRecoveryConfirmPhase && (_model.enabled || _model.hasLocalKey);

  bool get _isFirstRunSetupPhase =>
      !_isRecoveryConfirmPhase &&
      !_model.enabled &&
      !_model.hasLocalKey &&
      !_model.hasDecryptError;

  void _expandPairingSection() {
    _pairingExpanded = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _model.loggedIn &&
          _isActiveManagementPhase &&
          !_pairingController.isExpanded) {
        _pairingController.expand();
      }
    });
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

  String? _validateServerUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    try {
      validateCloudSyncBaseUrl(trimmed);
      return null;
    } on CloudSyncUrlException catch (error) {
      return error.message;
    }
  }

  Future<void> _copyRecoveryCode(String code) async {
    await _run(() => _model.copyText(code));
    if (!mounted || _model.error != null) {
      return;
    }
    setState(() {
      _copiedRecoveryCode = code;
    });
  }

  Future<void> _confirmRecoverySaved() async {
    final code = _model.recoveryCode;
    if (_model.busy || code == null) {
      return;
    }
    final hasCopied = _copiedRecoveryCode == code;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        final theme = Theme.of(dialogContext);
        final colorScheme = theme.colorScheme;
        return AlertDialog(
          title: const Text('确认已保存恢复码？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              const Text('确认后一次性恢复码将立即关闭且无法再次查看。如果没有妥善保存，之后将无法在新设备上恢复云端数据。'),
              if (!hasCopied) ...<Widget>[
                const SizedBox(height: 12),
                Text(
                  '你还没有点击“复制恢复码”，建议先复制并妥善保存后再确认。',
                  key: const Key(
                    'cloud_sync_confirm_recovery_uncopied_warning',
                  ),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colorScheme.error,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
          actions: <Widget>[
            TextButton(
              key: const Key('cloud_sync_confirm_recovery_cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('返回保存'),
            ),
            TextButton(
              key: const Key('cloud_sync_confirm_recovery_confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('确认已保存'),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) {
      return;
    }
    await _run(_model.confirmRecoverySaved);
  }

  Future<void> _confirmRestoreFromCloud() async {
    if (_model.busy || !_model.enabled || _model.needsRecoveryConfirm) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('确认从云端恢复？'),
          content: const Text(
            '从云端恢复会下载云端各分类数据，与本机记录合并后再上传合并结果，不会删除本机已有记录。相比之下，“立即同步”主要用于将本机改动推送到云端。',
          ),
          actions: <Widget>[
            TextButton(
              key: const Key('cloud_sync_restore_cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const Key('cloud_sync_restore_confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('开始恢复'),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) {
      return;
    }
    await _run(_model.restoreFromCloud, commitUrl: true);
  }

  Future<void> _enableWithCustomPassphrase() async {
    final first = _customPassphrase.text.trim();
    final second = _customPassphraseConfirm.text.trim();
    if (first.isEmpty) {
      setState(() {
        _customPassphraseError = '请输入自定义口令或恢复码';
      });
      return;
    }
    if (first.runes.length < 8) {
      setState(() {
        _customPassphraseError = '口令至少需要 8 位字符';
      });
      return;
    }
    if (first != second) {
      setState(() {
        _customPassphraseError = '两次输入的口令不一致';
      });
      return;
    }
    setState(() {
      _customPassphraseError = null;
    });
    await _run(() => _model.enableWithRecoveryCode(first), commitUrl: true);
    if (!mounted || _model.error != null) {
      return;
    }
    _customPassphrase.clear();
    _customPassphraseConfirm.clear();
  }

  Future<void> _submitMismatchRecovery() async {
    final trimmed = _mismatchRecoveryInput.text.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _mismatchRecoveryError = '请输入旧口令或恢复码';
      });
      return;
    }
    setState(() {
      _mismatchRecoveryError = null;
    });
    await _run(() => _model.restoreWithRecoveryCode(trimmed), commitUrl: true);
    if (!mounted || _model.error != null) {
      return;
    }
    _mismatchRecoveryInput.clear();
  }

  Future<void> _confirmOverwriteCloud() async {
    if (_model.busy || !_model.canOverwriteCloud) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        final colorScheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: const Text('确认用当前口令覆盖云端数据？'),
          content: const Text(
            '这将使用本机当前的口令/密钥和本地数据，直接覆盖云端全部旧数据。云端此前用旧口令加密且本机没有的数据将无法再通过旧口令恢复。请确认你要继续。',
          ),
          actions: <Widget>[
            TextButton(
              key: const Key('cloud_sync_overwrite_cancel'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const Key('cloud_sync_overwrite_confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: colorScheme.error,
                foregroundColor: colorScheme.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('确认覆盖云端'),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) {
      return;
    }
    await _run(_model.overwriteCloudWithCurrentKey, commitUrl: true);
  }

  Widget _buildCustomPassphraseCard(
    BuildContext context, {
    required bool busy,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Container(
        key: const Key('cloud_sync_custom_passphrase_card'),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colorScheme.outlineVariant),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text('设置同步口令（推荐）', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              '输入一个便于记忆的自定义口令（建议至少 8 位），在新设备上输入同一口令即可解密同步。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            _MaskedPassphraseField(
              fieldKey: const Key('cloud_sync_custom_passphrase_input'),
              toggleKey: const Key(
                'cloud_sync_custom_passphrase_toggle_visibility',
              ),
              controller: _customPassphrase,
              enabled: !busy,
              obscureText: _obscureCustomPassphrase,
              onToggleObscure: () {
                setState(() {
                  _obscureCustomPassphrase = !_obscureCustomPassphrase;
                });
              },
              labelText: '自定义口令 / 恢复码',
              hintText: '至少 8 位字符',
              errorText: _customPassphraseError,
              onChanged: (_) {
                if (_customPassphraseError != null) {
                  setState(() {
                    _customPassphraseError = null;
                  });
                }
              },
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('cloud_sync_custom_passphrase_confirm'),
              controller: _customPassphraseConfirm,
              enabled: !busy,
              obscureText: _obscureCustomPassphrase,
              decoration: const InputDecoration(labelText: '再次输入口令确认'),
              onChanged: (_) {
                if (_customPassphraseError != null) {
                  setState(() {
                    _customPassphraseError = null;
                  });
                }
              },
            ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: FilledButton(
                    key: const Key('cloud_sync_enable_with_passphrase'),
                    onPressed: busy
                        ? null
                        : () => unawaited(_enableWithCustomPassphrase()),
                    child: const Text('使用此口令开启'),
                  ),
                ),
                const SizedBox(width: 12),
                OutlinedButton(
                  key: const Key('cloud_sync_random_recovery_shortcut'),
                  onPressed: busy ? null : () => unawaited(_toggle(true)),
                  child: const Text('随机生成'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDecryptErrorRecoveryCard(
    BuildContext context, {
    required bool busy,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Container(
        key: const Key('cloud_sync_decrypt_error_card'),
        decoration: BoxDecoration(
          color: colorScheme.errorContainer.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colorScheme.error.withValues(alpha: 0.35)),
        ),
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              '云端数据与本机口令不匹配',
              style: theme.textTheme.titleSmall?.copyWith(
                color: colorScheme.error,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '输入旧口令或恢复码即可解密并合并云端数据，或用当前本机口令和数据覆盖云端全部旧数据。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 8),
            _MaskedPassphraseField(
              fieldKey: const Key('cloud_sync_mismatch_recovery_input'),
              toggleKey: const Key('cloud_sync_mismatch_toggle_visibility'),
              controller: _mismatchRecoveryInput,
              enabled: !busy,
              onSubmitted: busy
                  ? null
                  : (_) => unawaited(_submitMismatchRecovery()),
              labelText: '旧口令或恢复码',
              hintText: '输入原口令或 WNCG-... 恢复码',
              errorText: _mismatchRecoveryError,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              filled: true,
              fillColor: colorScheme.surfaceContainerLowest,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
              onChanged: (_) {
                if (_mismatchRecoveryError != null) {
                  setState(() {
                    _mismatchRecoveryError = null;
                  });
                }
              },
            ),
            const SizedBox(height: 8),
            FilledButton(
              key: const Key('cloud_sync_retry_recovery_action'),
              onPressed: busy
                  ? null
                  : () => unawaited(_submitMismatchRecovery()),
              child: const Text('解密并合并云端数据'),
            ),
            Divider(
              height: 12,
              color: colorScheme.error.withValues(alpha: 0.20),
            ),
            OutlinedButton(
              key: const Key('cloud_sync_overwrite_cloud_action'),
              style: OutlinedButton.styleFrom(
                foregroundColor: colorScheme.error,
                side: BorderSide(
                  color: colorScheme.error.withValues(alpha: 0.50),
                ),
              ),
              onPressed: busy || !_model.canOverwriteCloud
                  ? null
                  : () => unawaited(_confirmOverwriteCloud()),
              child: const Text('用当前口令覆盖云端'),
            ),
          ],
        ),
      ),
    );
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
                      leading: CircleAvatar(
                        backgroundColor: Theme.of(
                          context,
                        ).colorScheme.surfaceContainerLow,
                        foregroundColor: Theme.of(context).colorScheme.primary,
                        child: const Icon(Icons.account_circle_outlined),
                      ),
                      title: const Text('已登录官网'),
                      subtitle: Text(
                        _model.nicename == null || _model.nicename!.isEmpty
                            ? '可以开启同步'
                            : _model.nicename!,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          TextField(
                            key: const Key('cloud_sync_server_url'),
                            controller: _url,
                            focusNode: _urlFocusNode,
                            enabled: !busy,
                            keyboardType: TextInputType.url,
                            decoration: InputDecoration(
                              labelText: '同步服务地址',
                              hintText: 'https://sync.example.com',
                              helperText: '需使用自建 HTTPS 同步服务，执行操作时自动保存地址',
                              errorText: _urlTouched
                                  ? _urlValidationError
                                  : null,
                            ),
                            onChanged: (String value) {
                              setState(() {
                                _urlTouched = true;
                                _urlValidationError = _validateServerUrl(value);
                              });
                            },
                            onSubmitted: (_) {
                              unawaited(_commitServerUrl());
                            },
                          ),
                          const SizedBox(height: 4),
                          InkWell(
                            key: const Key('cloud_sync_setup_help_toggle'),
                            borderRadius: BorderRadius.circular(6),
                            onTap: () {
                              setState(() {
                                _setupHelpExpanded = !_setupHelpExpanded;
                              });
                            },
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Text(
                                    '如何获取同步服务地址？',
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelMedium
                                        ?.copyWith(
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.primary,
                                        ),
                                  ),
                                  const SizedBox(width: 4),
                                  Icon(
                                    _setupHelpExpanded
                                        ? Icons.expand_less
                                        : Icons.expand_more,
                                    size: 18,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (_setupHelpExpanded)
                            Padding(
                              key: const Key('cloud_sync_setup_help_content'),
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(
                                '云同步需要连接到你自建的 HTTPS 同步服务。在自己的服务器上部署同步服务并配置有效 HTTPS 证书后，将完整服务地址填入上方输入框，例如 https://sync.example.com（不支持 http://、查询参数或账号信息）。',
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                      height: 1.45,
                                    ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (_isRecoveryConfirmPhase) ...<Widget>[
                      if (hasRecoveryCode)
                        _recoveryPanel(busy: busy)
                      else ...<Widget>[
                        const Padding(
                          padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
                          child: Text('恢复码只展示一次。如果刚才没有保存，请退出并清除本地同步凭证，然后重新开启。'),
                        ),
                        ..._buildSignOutSection(context, busy: busy),
                      ],
                    ] else if (_isFirstRunSetupPhase) ...<Widget>[
                      const SizedBox(height: 8),
                      _buildCustomPassphraseCard(context, busy: busy),
                      const Divider(),
                      _buildFirstRunJoinCard(context, busy: busy),
                    ] else if (!_isActiveManagementPhase) ...<Widget>[
                      const SizedBox(height: 8),
                      if (_model.hasDecryptError)
                        _buildDecryptErrorRecoveryCard(context, busy: busy),
                    ] else ...<Widget>[
                      SwitchListTile(
                        key: const Key('cloud_sync_enabled'),
                        title: const Text('开启云同步'),
                        subtitle: const Text('关闭后保留本机数据密钥，下次开启不会重新生成恢复码'),
                        value: _model.enabled,
                        onChanged: busy
                            ? null
                            : (bool value) => unawaited(_toggle(value)),
                      ),
                      if (_model.hasDecryptError)
                        _buildDecryptErrorRecoveryCard(context, busy: busy),
                      if (_model.viewLogCleanNotice != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          child: Text(_model.viewLogCleanNotice!),
                        ),
                      const Divider(),
                      ExpansionTile(
                        key: const Key('cloud_sync_pairing_section'),
                        controller: _pairingController,
                        initiallyExpanded:
                            _pairingExpanded || _model.pairCode != null,
                        onExpansionChanged: (bool expanded) {
                          _pairingExpanded = expanded;
                        },
                        title: const Text('其他设备配对与恢复'),
                        subtitle: const Text('生成 6 位配对码，或使用配对码/口令/恢复码接入云端数据'),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          16,
                          4,
                          16,
                          16,
                        ),
                        expandedCrossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          _buildPairingExistingDeviceSection(
                            context,
                            busy: busy,
                          ),
                          const Divider(height: 24),
                          _buildPairingNewDeviceSection(context, busy: busy),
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
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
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
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: FilledButton(
                                    key: const Key('cloud_sync_now'),
                                    onPressed: canSync
                                        ? () => unawaited(
                                            _run(
                                              _model.syncNow,
                                              commitUrl: true,
                                            ),
                                          )
                                        : null,
                                    child: const Text('立即同步'),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: OutlinedButton(
                                    key: const Key('cloud_sync_restore'),
                                    onPressed: canSync
                                        ? () => unawaited(
                                            _confirmRestoreFromCloud(),
                                          )
                                        : null,
                                    child: const Text('从云端恢复'),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '从云端恢复会将云端数据合并至本地记录',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                      ..._buildSignOutSection(context, busy: busy),
                    ],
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

  Widget _buildPairingExistingDeviceSection(
    BuildContext context, {
    required bool busy,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final pairCode = _model.pairCode;
    return Column(
      key: const Key('cloud_sync_pairing_existing_section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text('在当前设备生成配对码', style: theme.textTheme.titleSmall),
        const SizedBox(height: 6),
        if (pairCode != null) ...<Widget>[
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              SelectableText(
                pairCode,
                key: const Key('cloud_sync_pair_code'),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontFamily: 'monospace',
                  letterSpacing: 2,
                  fontWeight: FontWeight.w600,
                ),
              ),
              OutlinedButton.icon(
                key: const Key('cloud_sync_copy_pair_code'),
                onPressed: busy
                    ? null
                    : () => unawaited(_run(() => _model.copyText(pairCode))),
                icon: const Icon(Icons.copy_outlined, size: 16),
                label: const Text('复制配对码'),
              ),
              TextButton(
                key: const Key('cloud_sync_generate_pair_code'),
                onPressed: busy
                    ? null
                    : () => unawaited(
                        _run(() => _model.showPairCode(), commitUrl: true),
                      ),
                child: const Text('重新生成'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '5 分钟内有效',
            key: const Key('cloud_sync_pair_code_expiry'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ] else ...<Widget>[
          Text(
            '在已开启同步的设备上生成 6 位配对码（5 分钟内有效），供新设备快速接入。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            key: const Key('cloud_sync_generate_pair_code'),
            onPressed: busy
                ? null
                : () => unawaited(
                    _run(() => _model.showPairCode(), commitUrl: true),
                  ),
            child: const Text('生成配对码'),
          ),
        ],
      ],
    );
  }

  List<Widget> _buildSignOutSection(
    BuildContext context, {
    required bool busy,
  }) {
    return <Widget>[
      const Divider(key: Key('cloud_sync_sign_out_divider')),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Center(
          child: TextButton(
            key: const Key('cloud_sync_sign_out'),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: busy ? null : () => unawaited(_confirmSignOut()),
            child: const Text('退出并清除本地同步凭证'),
          ),
        ),
      ),
    ];
  }

  Widget _buildFirstRunJoinCard(BuildContext context, {required bool busy}) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Container(
        key: const Key('cloud_sync_first_run_join_card'),
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colorScheme.outlineVariant),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text('已有同步设备？', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Text(
              '使用 6 位配对码或已有口令接入云端数据',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            _buildPairingNewDeviceSection(
              context,
              busy: busy,
              showHeader: false,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPairingNewDeviceSection(
    BuildContext context, {
    required bool busy,
    bool showHeader = true,
  }) {
    final theme = Theme.of(context);
    return Column(
      key: const Key('cloud_sync_pairing_new_section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (showHeader) ...<Widget>[
          Text('在新设备上加入或恢复', style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
        ],
        TextField(
          key: const Key('cloud_sync_pair_input'),
          controller: _pairInput,
          enabled: !busy,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: '6 位设备配对短码'),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            onPressed: busy
                ? null
                : () => unawaited(
                    _run(
                      () => _model.joinWithPairCode(_pairInput.text),
                      commitUrl: true,
                    ),
                  ),
            child: const Text('用配对码加入'),
          ),
        ),
        const SizedBox(height: 12),
        _MaskedPassphraseField(
          fieldKey: const Key('cloud_sync_recovery_input'),
          toggleKey: const Key('cloud_sync_recovery_toggle_visibility'),
          controller: _recoveryInput,
          focusNode: _recoveryInputFocus,
          enabled: !busy,
          labelText: '恢复码或自定义口令',
          hintText: '输入自定义口令或 WNCG-... 恢复码',
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            onPressed: busy
                ? null
                : () => unawaited(
                    _run(
                      () => _model.restoreWithRecoveryCode(_recoveryInput.text),
                      commitUrl: true,
                    ),
                  ),
            child: const Text('用口令/恢复码恢复'),
          ),
        ),
      ],
    );
  }

  Widget _recoveryPanel({required bool busy}) {
    final code = _model.recoveryCode!;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Container(
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colorScheme.outlineVariant),
        ),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.warning_amber_outlined,
                  size: 20,
                  color: colorScheme.onSurface,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '这是一次性恢复码，请先复制保存，关闭后无法再次查看。',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerLowest,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: colorScheme.outlineVariant),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: SelectableText(
                code,
                key: const Key('cloud_sync_recovery_code'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontFamily: 'monospace',
                  letterSpacing: 0.6,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: FilledButton(
                    key: const Key('cloud_sync_copy_recovery'),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    onPressed: busy
                        ? null
                        : () => unawaited(_copyRecoveryCode(code)),
                    child: const Text('复制恢复码', textAlign: TextAlign.center),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton(
                    key: const Key('cloud_sync_confirm_recovery'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    onPressed: busy
                        ? null
                        : () => unawaited(_confirmRecoverySaved()),
                    child: const Text('我已保存恢复码', textAlign: TextAlign.center),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _MaskedPassphraseField extends StatefulWidget {
  const _MaskedPassphraseField({
    required this.fieldKey,
    required this.controller,
    required this.enabled,
    required this.labelText,
    this.toggleKey,
    this.focusNode,
    this.hintText,
    this.errorText,
    this.obscureText,
    this.onToggleObscure,
    this.onChanged,
    this.onSubmitted,
    this.isDense = false,
    this.contentPadding,
    this.filled = false,
    this.fillColor,
    this.border,
  });

  final Key fieldKey;
  final Key? toggleKey;
  final TextEditingController controller;
  final FocusNode? focusNode;
  final bool enabled;
  final String labelText;
  final String? hintText;
  final String? errorText;
  final bool? obscureText;
  final VoidCallback? onToggleObscure;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool isDense;
  final EdgeInsetsGeometry? contentPadding;
  final bool filled;
  final Color? fillColor;
  final InputBorder? border;

  @override
  State<_MaskedPassphraseField> createState() => _MaskedPassphraseFieldState();
}

class _MaskedPassphraseFieldState extends State<_MaskedPassphraseField> {
  bool _internalObscure = true;

  bool get _obscured => widget.obscureText ?? _internalObscure;

  void _toggleObscure() {
    if (widget.onToggleObscure != null) {
      widget.onToggleObscure!();
      return;
    }
    setState(() {
      _internalObscure = !_internalObscure;
    });
  }

  @override
  Widget build(BuildContext context) {
    final obscured = _obscured;
    return TextField(
      key: widget.fieldKey,
      controller: widget.controller,
      focusNode: widget.focusNode,
      enabled: widget.enabled,
      obscureText: obscured,
      autocorrect: false,
      enableSuggestions: false,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
      decoration: InputDecoration(
        isDense: widget.isDense,
        contentPadding: widget.contentPadding,
        labelText: widget.labelText,
        hintText: widget.hintText,
        errorText: widget.errorText,
        filled: widget.filled,
        fillColor: widget.fillColor,
        border: widget.border,
        suffixIcon: IconButton(
          key: widget.toggleKey,
          tooltip: obscured ? '显示口令' : '隐藏口令',
          onPressed: _toggleObscure,
          icon: Icon(
            obscured
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
          ),
        ),
      ),
    );
  }
}

String _formatSyncTime(int ms) {
  final time = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${time.year}-${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}';
}
