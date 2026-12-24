import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'app_update.dart';

const _versionAssets = 'lib/assets/version.txt';
const _fallbackVersion = 'v1.2.0';

String _version = _fallbackVersion;

Future<void> initVersion() async {
  try {
    final loaded = (await rootBundle.loadString(_versionAssets)).trim();
    _version = loaded.isNotEmpty ? loaded : _fallbackVersion;
  } catch (_) {
    _version = _fallbackVersion;
  }
}

String currentVersion() {
  return _version;
}

String currentVersionLabel({AppChannel? channel}) {
  final effectiveChannel = channel ?? resolveAppChannel();
  return effectiveChannel == AppChannel.beta ? '$_version (Beta)' : _version;
}

class VersionInfo extends StatefulWidget {
  const VersionInfo({
    super.key,
    this.updateServiceFactory,
    this.isAndroidOverride,
  });

  final AppUpdateService Function()? updateServiceFactory;
  final bool? isAndroidOverride;

  @override
  State<VersionInfo> createState() => _VersionInfoState();
}

class _VersionInfoState extends State<VersionInfo> with WidgetsBindingObserver {
  AppUpdateService? _updateService;
  AppUpdateCancelToken? _activeCancelToken;
  bool _checking = false;
  String? _pendingInstallPath;
  AppChannel _channel = resolveAppChannel();

  bool get _isAndroid => widget.isAndroidOverride ?? Platform.isAndroid;

  AppUpdateService _service() => _updateService ??=
      widget.updateServiceFactory?.call() ?? AppUpdateService();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_isAndroid && appChannelDefine.trim().isEmpty) {
      _resolveChannel();
    }
  }

  Future<void> _resolveChannel() async {
    final resolved = await _service().currentChannel();
    if (!mounted || resolved == _channel) return;
    setState(() => _channel = resolved);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _activeCancelToken?.cancel();
    _activeCancelToken = null;
    _updateService?.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resumePendingInstall();
    }
  }

  Future<void> _resumePendingInstall() async {
    final path = _pendingInstallPath;
    if (path == null || _checking || !_isAndroid) return;
    _pendingInstallPath = null;
    try {
      if (!await File(path).exists()) return;
      final canInstall = await _service().canInstallPackages();
      if (!canInstall || !mounted) return;
      final result = await _service().installApk(path);
      if (!mounted) return;
      if (result == AppInstallResult.started) {
        _showMessage('已复用本地安装包，已交给系统安装，请按提示确认');
      } else {
        _pendingInstallPath = path;
      }
    } on AppUpdateException catch (error) {
      if (mounted) _showMessage(error.message);
    } catch (_) {
      if (mounted) _showMessage('拉起安装失败，请稍后重试');
    }
  }

  String _confirmDialogContent(AppUpdateRelease release) {
    final lines = <String>[];
    if (release.releaseName.isNotEmpty) {
      lines.add(release.releaseName);
    } else {
      lines.add('可以下载并安装最新版本。');
    }
    final size = release.apkSize;
    if (size != null && size > 0) {
      lines.add('安装包大小：${formatUpdateBytes(size)}');
    }
    if (release.releaseName.isNotEmpty) {
      lines.add('若本地已有有效安装包会直接复用，并由 Android 系统确认安装。');
    }
    return lines.join('\n\n');
  }

  Future<void> _checkForUpdate() async {
    if (_checking) return;
    if (!_isAndroid) {
      _showMessage('应用内更新目前仅支持 Android');
      return;
    }
    setState(() => _checking = true);
    try {
      final checkResult = await _service().checkForUpdate();
      if (!mounted) return;
      final activeChannel = checkResult.channel;
      if (activeChannel != _channel) {
        setState(() => _channel = activeChannel);
      }
      final release = checkResult.release;
      final isBeta = activeChannel == AppChannel.beta;
      if (release == null) {
        _showMessage(isBeta ? '当前已经是 Beta 渠道最新版本' : '当前已经是最新版本');
        return;
      }
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(
            isBeta
                ? '发现 Beta ${release.version.displayName}'
                : '发现 ${release.version.displayName}',
          ),
          content: Text(_confirmDialogContent(release)),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('稍后'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('下载更新'),
            ),
          ],
        ),
      );
      if (accepted != true || !mounted) return;
      await _downloadAndInstall(release, channel: activeChannel);
    } on AppUpdateCancelledException catch (error) {
      if (mounted) _showMessage(error.message);
    } on AppUpdateException catch (error) {
      if (mounted) _showMessage(error.message);
    } catch (_) {
      if (mounted) _showMessage('检查更新失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _downloadAndInstall(
    AppUpdateRelease release, {
    required AppChannel channel,
  }) async {
    final cancelToken = AppUpdateCancelToken();
    _activeCancelToken = cancelToken;
    final stateNotifier = ValueNotifier<_UpdateProgressState>(
      _UpdateProgressState(
        phase: AppUpdateDownloadPhase.checkingCache,
        totalBytes: release.apkSize,
      ),
    );
    var dialogOpen = true;
    NavigatorState? dialogNavigator;

    void requestCancel() {
      if (stateNotifier.value.cancelling) return;
      stateNotifier.value = stateNotifier.value.copyWith(cancelling: true);
      cancelToken.cancel();
    }

    void closeDialogIfOpen() {
      if (!dialogOpen) return;
      dialogOpen = false;
      final navigator = dialogNavigator;
      if (navigator != null && navigator.mounted && navigator.canPop()) {
        navigator.pop();
      }
    }

    final isBeta = channel == AppChannel.beta;
    final dialogTitle = isBeta
        ? '正在更新 Beta ${release.version.displayName}'
        : '正在更新 ${release.version.displayName}';

    final dialog =
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) {
            dialogNavigator = Navigator.of(dialogContext);
            return PopScope(
              canPop: false,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop) {
                  requestCancel();
                }
              },
              child: ValueListenableBuilder<_UpdateProgressState>(
                valueListenable: stateNotifier,
                builder: (context, progressState, child) {
                  final theme = Theme.of(context);
                  final isDownloading =
                      progressState.phase ==
                          AppUpdateDownloadPhase.downloading &&
                      !progressState.cancelling;
                  final progressValue = isDownloading
                      ? progressState.fraction
                      : null;
                  return AlertDialog(
                    title: Text(dialogTitle),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        LinearProgressIndicator(value: progressValue),
                        const SizedBox(height: 12),
                        Text(
                          progressState.primaryLabel,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontFeatures: const <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                        if (progressState.secondaryLabel != null) ...<Widget>[
                          const SizedBox(height: 6),
                          Text(
                            progressState.secondaryLabel!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                    actions: <Widget>[
                      TextButton(
                        key: const Key('app_update_cancel_button'),
                        onPressed: progressState.cancelling
                            ? null
                            : requestCancel,
                        child: Text(
                          progressState.cancelling ? '正在取消...' : '取消',
                        ),
                      ),
                    ],
                  );
                },
              ),
            );
          },
        ).whenComplete(() {
          dialogOpen = false;
        });

    try {
      final downloadResult = await _service().downloadOrReuseVerifiedApk(
        release,
        cancelToken: cancelToken,
        onPhaseChanged: (phase) {
          if (stateNotifier.value.cancelling) return;
          stateNotifier.value = stateNotifier.value.copyWith(phase: phase);
        },
        onProgress: (received, total) {
          if (stateNotifier.value.cancelling) return;
          stateNotifier.value = stateNotifier.value.copyWith(
            phase: AppUpdateDownloadPhase.downloading,
            receivedBytes: received,
            totalBytes: total ?? release.apkSize,
          );
        },
        onReused: () {
          if (stateNotifier.value.cancelling) return;
          stateNotifier.value = stateNotifier.value.copyWith(
            phase: AppUpdateDownloadPhase.reusingCachedApk,
          );
        },
      );
      closeDialogIfOpen();
      await dialog;
      if (!mounted) return;
      final installResult = await _service().installApk(downloadResult.path);
      if (!mounted) return;
      if (installResult == AppInstallResult.needsUnknownSourcesPermission) {
        _pendingInstallPath = downloadResult.path;
        _showMessage(
          downloadResult.reused
              ? '已复用本地安装包，请在系统设置中允许安装未知应用，返回后将自动继续安装'
              : '请在系统设置中允许安装未知应用，返回后将自动继续安装',
        );
      } else {
        _pendingInstallPath = null;
        _showMessage(
          downloadResult.reused ? '已复用本地安装包，已交给系统安装，请按提示确认' : '已交给系统安装，请按提示确认',
        );
      }
    } finally {
      if (identical(_activeCancelToken, cancelToken)) {
        _activeCancelToken = null;
      }
      closeDialogIfOpen();
      await dialog;
      stateNotifier.dispose();
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final isBeta = _channel == AppChannel.beta;
    return ListTile(
      title: Text(isBeta ? '软件版本（Beta 渠道）' : '软件版本'),
      subtitle: Text(currentVersionLabel(channel: _channel)),
      trailing: _checking
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.system_update_outlined),
      onTap: _checkForUpdate,
    );
  }
}

class _UpdateProgressState {
  const _UpdateProgressState({
    required this.phase,
    this.receivedBytes = 0,
    this.totalBytes,
    this.cancelling = false,
  });

  final AppUpdateDownloadPhase phase;
  final int receivedBytes;
  final int? totalBytes;
  final bool cancelling;

  double? get fraction {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    final raw = receivedBytes / total;
    if (raw < 0) return 0;
    if (raw > 1) return 1;
    return raw;
  }

  String get primaryLabel {
    if (cancelling) {
      return '正在取消下载...';
    }
    switch (phase) {
      case AppUpdateDownloadPhase.checkingCache:
        return '正在检查本地安装包...';
      case AppUpdateDownloadPhase.downloading:
        final total = totalBytes;
        if (total != null && total > 0) {
          final percent = ((receivedBytes / total).clamp(0.0, 1.0) * 100)
              .round();
          return '${formatUpdateBytes(receivedBytes)} / ${formatUpdateBytes(total)}  $percent%';
        }
        if (receivedBytes > 0) {
          return '已下载 ${formatUpdateBytes(receivedBytes)}';
        }
        return '正在下载更新...';
      case AppUpdateDownloadPhase.verifyingChecksum:
        return '正在校验 SHA-256 完整性...';
      case AppUpdateDownloadPhase.reusingCachedApk:
        return '已找到有效安装包，正在打开安装器';
    }
  }

  String? get secondaryLabel {
    if (cancelling) {
      return null;
    }
    switch (phase) {
      case AppUpdateDownloadPhase.downloading:
        return '下载完成后将自动校验 SHA-256 完整性';
      case AppUpdateDownloadPhase.verifyingChecksum:
        return '请稍候，校验通过后将由系统安装';
      case AppUpdateDownloadPhase.checkingCache:
      case AppUpdateDownloadPhase.reusingCachedApk:
        return null;
    }
  }

  _UpdateProgressState copyWith({
    AppUpdateDownloadPhase? phase,
    int? receivedBytes,
    int? totalBytes,
    bool? cancelling,
  }) {
    return _UpdateProgressState(
      phase: phase ?? this.phase,
      receivedBytes: receivedBytes ?? this.receivedBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      cancelling: cancelling ?? this.cancelling,
    );
  }
}
