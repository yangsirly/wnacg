import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'app_update.dart';
import 'app_update_state.dart';

final _PendingApkInstallCoordinator _pendingApkInstallCoordinator =
    _PendingApkInstallCoordinator();

@visibleForTesting
bool get hasPendingApkInstallForTest =>
    _pendingApkInstallCoordinator.hasPending;

@visibleForTesting
bool get isPendingApkInstallObservingForTest =>
    _pendingApkInstallCoordinator.isObserving;

@visibleForTesting
void resetPendingApkInstallForTest() => _pendingApkInstallCoordinator.clear();

class _PendingApkInstallCoordinator with WidgetsBindingObserver {
  String? _pendingPath;
  bool _isAndroid = false;
  AppUpdateService Function()? _serviceFactory;
  void Function(String message)? _onMessage;
  bool _observing = false;
  bool _resuming = false;

  bool get hasPending => _pendingPath != null;
  bool get isObserving => _observing;

  void schedule({
    required String path,
    required bool isAndroid,
    AppUpdateService Function()? serviceFactory,
    void Function(String message)? onMessage,
  }) {
    if (!isAndroid || path.isEmpty) {
      clear();
      return;
    }
    _pendingPath = path;
    _isAndroid = isAndroid;
    _serviceFactory = serviceFactory;
    _onMessage = onMessage;
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
  }

  void clear() {
    _pendingPath = null;
    _isAndroid = false;
    _serviceFactory = null;
    _onMessage = null;
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _resumePendingInstall();
    }
  }

  Future<void> _resumePendingInstall() async {
    if (_resuming) return;
    final path = _pendingPath;
    final isAndroid = _isAndroid;
    final serviceFactory = _serviceFactory;
    final onMessage = _onMessage;
    clear();
    if (path == null || !isAndroid) return;
    _resuming = true;
    final ownsService = serviceFactory == null;
    AppUpdateService? service;
    try {
      if (!await File(path).exists()) {
        onMessage?.call('本地安装包已不存在，请重新检查更新');
        return;
      }
      service = serviceFactory?.call() ?? AppUpdateService();
      final canInstall = await service.canInstallPackages();
      if (!canInstall) {
        onMessage?.call('尚未允许安装未知应用，请在系统设置中开启后重试');
        return;
      }
      final result = await service.installApk(path);
      if (result == AppInstallResult.started) {
        onMessage?.call('已复用本地安装包，已交给系统安装，请按提示确认');
      } else {
        onMessage?.call('尚未允许安装未知应用，请在系统设置中开启后重试');
      }
    } on AppUpdateException catch (error) {
      onMessage?.call(error.message);
    } catch (_) {
      onMessage?.call('拉起安装失败，请稍后重试');
    } finally {
      _resuming = false;
      if (ownsService) {
        service?.close();
      }
    }
  }
}

const Key appUpdateChangelogScrollKey = Key('APP_UPDATE_CHANGELOG_SCROLL');
const Key appUpdateIgnoreButtonKey = Key('APP_UPDATE_IGNORE_BUTTON');

enum AppUpdateDialogAction { download, later, ignore }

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

Future<AppUpdateDialogAction?> showAppUpdateConfirmDialog(
  BuildContext context, {
  required AppUpdateRelease release,
  required AppChannel channel,
}) {
  if (release.isCritical) return showStartupUpdateDialog(context, release);
  final isBeta = channel == AppChannel.beta;
  return showDialog<AppUpdateDialogAction>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(
        isBeta
            ? '发现 Beta ${release.version.displayName}'
            : '发现 ${release.version.displayName}',
      ),
      content: _buildConfirmDialogBody(dialogContext, release),
      actions: <Widget>[
        TextButton(
          key: appUpdateIgnoreButtonKey,
          onPressed: () =>
              Navigator.of(dialogContext).pop(AppUpdateDialogAction.ignore),
          child: const Text('忽略此版本'),
        ),
        TextButton(
          onPressed: () =>
              Navigator.of(dialogContext).pop(AppUpdateDialogAction.later),
          child: const Text('稍后'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(dialogContext).pop(AppUpdateDialogAction.download),
          child: const Text('下载更新'),
        ),
      ],
    ),
  );
}

Widget _buildConfirmDialogBody(BuildContext context, AppUpdateRelease release) {
  final theme = Theme.of(context);
  final summary = _confirmDialogSummary(release);
  final notes = release.releaseNotes.trim();
  if (notes.isEmpty) {
    return Text(summary);
  }
  return SizedBox(
    width: double.maxFinite,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(summary),
        const SizedBox(height: 12),
        Text(
          '更新日志',
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 220),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: theme.dividerColor),
            ),
            child: SingleChildScrollView(
              key: appUpdateChangelogScrollKey,
              child: notes.contains('**')
                  ? Text.rich(
                      updateNotesSpan(notes),
                      style: theme.textTheme.bodySmall,
                    )
                  : Text(notes, style: theme.textTheme.bodySmall),
            ),
          ),
        ),
      ],
    ),
  );
}

String _confirmDialogSummary(AppUpdateRelease release) {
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

TextSpan updateNotesSpan(String notes) {
  final spans = <TextSpan>[];
  notes.splitMapJoin(
    RegExp(r'\*\*(.+?)\*\*'),
    onMatch: (match) {
      spans.add(
        TextSpan(
          text: match[1],
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      );
      return '';
    },
    onNonMatch: (text) {
      if (text.isNotEmpty) spans.add(TextSpan(text: text.replaceAll('**', '')));
      return '';
    },
  );
  return TextSpan(children: spans);
}

Future<void> checkAndPromptStartupUpdate(BuildContext context) async {
  if (!Platform.isAndroid) return;
  try {
    await runStartupUpdateCheckIfDue();
    final release = await appUpdateState.startupPrompt();
    if (release == null ||
        !context.mounted ||
        !appUpdateState.value.autoCheckEnabled ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    await openDiscoveredAppUpdate(
      context,
      release: release,
      channel: appUpdateState.value.channel,
      startup: true,
    );
  } catch (_) {
    // Automatic checks must never interrupt startup.
  }
}

Future<AppUpdateDialogAction?> showStartupUpdateDialog(
  BuildContext context,
  AppUpdateRelease release,
) {
  final critical = release.isCritical;
  final version = release.version.displayName;
  return showDialog<AppUpdateDialogAction>(
    context: context,
    builder: (context) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      return AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        scrollable: true,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (critical) ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: colors.errorContainer,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Icon(
                      Icons.priority_high_rounded,
                      color: colors.onErrorContainer,
                      size: 18,
                    ),
                    Text(
                      '重要修复',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: colors.onErrorContainer,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
            Text(
              critical ? '重要修复更新 v$version' : '发现新版本 v$version',
              style: critical
                  ? const TextStyle(fontWeight: FontWeight.bold)
                  : null,
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (critical) ...[
              Container(
                decoration: BoxDecoration(
                  color: colors.errorContainer,
                  border: Border.all(
                    color: colors.error.withValues(alpha: 0.4),
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                padding: const EdgeInsets.all(12),
                child: Text(
                  '本次更新修复了严重影响正常使用的故障，强烈建议立即更新',
                  style: TextStyle(
                    color: colors.onErrorContainer,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
            Text.rich(
              updateNotesSpan(
                release.releaseNotes.isEmpty
                    ? release.releaseName
                    : release.releaseNotes,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.pop(context, AppUpdateDialogAction.later),
            child: Text(critical ? '本次暂不更新' : '稍后再说（不再提醒此版本）'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, AppUpdateDialogAction.download),
            child: const Text('立即更新'),
          ),
        ],
      );
    },
  );
}

/// Opens the changelog confirmation dialog for an already-discovered [release]
/// and runs the verified APK download + Android install flow if accepted.
Future<void> openDiscoveredAppUpdate(
  BuildContext context, {
  required AppUpdateRelease release,
  required AppChannel channel,
  AppUpdateService Function()? updateServiceFactory,
  bool? isAndroidOverride,
  bool startup = false,
}) async {
  final isAndroid = isAndroidOverride ?? Platform.isAndroid;
  final dialog = startup
      ? showStartupUpdateDialog(context, release)
      : showAppUpdateConfirmDialog(context, release: release, channel: channel);
  if (startup) {
    try {
      await appUpdateState.recordPromptShown(release);
    } catch (_) {
      // Keep the download action usable if local persistence fails.
    }
  }
  final action = await dialog;
  if (!context.mounted) return;
  if (action == AppUpdateDialogAction.ignore) {
    await appUpdateState.ignoreRelease(release);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text('已忽略 ${release.version.displayName}，有更高版本时再提醒')),
      );
    return;
  }
  if (action != AppUpdateDialogAction.download) return;
  if (!isAndroid) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('应用内更新目前仅支持 Android')));
    return;
  }
  final ownsService = updateServiceFactory == null;
  final service = updateServiceFactory?.call() ?? AppUpdateService();
  final messenger = ScaffoldMessenger.maybeOf(context);
  void showMessage(String message) {
    final activeMessenger = context.mounted
        ? ScaffoldMessenger.maybeOf(context)
        : messenger;
    if (activeMessenger == null || !activeMessenger.mounted) return;
    activeMessenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  try {
    final pendingPath = await _runDownloadAndInstallWithDialog(
      context,
      service: service,
      release: release,
      channel: channel,
      onMessage: showMessage,
    );
    if (pendingPath != null) {
      _pendingApkInstallCoordinator.schedule(
        path: pendingPath,
        isAndroid: isAndroid,
        serviceFactory: updateServiceFactory,
        onMessage: showMessage,
      );
    } else {
      _pendingApkInstallCoordinator.clear();
    }
  } on AppUpdateCancelledException catch (error) {
    showMessage(error.message);
  } on AppUpdateException catch (error) {
    showMessage(error.message);
  } catch (_) {
    showMessage('下载或安装更新失败，请稍后重试');
  } finally {
    if (ownsService) {
      service.close();
    }
  }
}

Future<String?> _runDownloadAndInstallWithDialog(
  BuildContext context, {
  required AppUpdateService service,
  required AppUpdateRelease release,
  required AppChannel channel,
  required void Function(String message) onMessage,
  void Function(AppUpdateCancelToken? token)? onCancelTokenChanged,
}) async {
  final cancelToken = AppUpdateCancelToken();
  onCancelTokenChanged?.call(cancelToken);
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
                    progressState.phase == AppUpdateDownloadPhase.downloading &&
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
                      child: Text(progressState.cancelling ? '正在取消...' : '取消'),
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
    final downloadResult = await service.downloadOrReuseVerifiedApk(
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
    if (!context.mounted) return null;
    final installResult = await service.installApk(downloadResult.path);
    if (!context.mounted) return null;
    if (installResult == AppInstallResult.needsUnknownSourcesPermission) {
      onMessage(
        downloadResult.reused
            ? '已复用本地安装包，请在系统设置中允许安装未知应用，返回后将自动继续安装'
            : '请在系统设置中允许安装未知应用，返回后将自动继续安装',
      );
      return downloadResult.path;
    } else {
      onMessage(
        downloadResult.reused ? '已复用本地安装包，已交给系统安装，请按提示确认' : '已交给系统安装，请按提示确认',
      );
      return null;
    }
  } finally {
    onCancelTokenChanged?.call(null);
    closeDialogIfOpen();
    await dialog;
    stateNotifier.dispose();
  }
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

class _VersionInfoState extends State<VersionInfo> {
  AppUpdateService? _updateService;
  AppUpdateCancelToken? _activeCancelToken;
  bool _checking = false;
  AppChannel _channel = resolveAppChannel();

  bool get _isAndroid => widget.isAndroidOverride ?? Platform.isAndroid;

  AppUpdateService _service() => _updateService ??=
      widget.updateServiceFactory?.call() ?? AppUpdateService();

  @override
  void initState() {
    super.initState();
    if (_isAndroid) {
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
    _activeCancelToken?.cancel();
    _activeCancelToken = null;
    _updateService?.close();
    super.dispose();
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
      await appUpdateState.recordCheckResult(checkResult);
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
      final action = await showAppUpdateConfirmDialog(
        context,
        release: release,
        channel: activeChannel,
      );
      if (!mounted) return;
      if (action == AppUpdateDialogAction.ignore) {
        await appUpdateState.ignoreRelease(release);
        if (mounted) {
          _showMessage('已忽略 ${release.version.displayName}，有更高版本时再提醒');
        }
        return;
      }
      if (action != AppUpdateDialogAction.download) return;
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
    final messenger = ScaffoldMessenger.maybeOf(context);
    void showMessageSafe(String message) {
      if (mounted) {
        _showMessage(message);
      } else if (messenger != null && messenger.mounted) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
      }
    }

    final pendingPath = await _runDownloadAndInstallWithDialog(
      context,
      service: _service(),
      release: release,
      channel: channel,
      onMessage: _showMessage,
      onCancelTokenChanged: (token) {
        _activeCancelToken = token;
      },
    );
    if (pendingPath != null) {
      _pendingApkInstallCoordinator.schedule(
        path: pendingPath,
        isAndroid: _isAndroid,
        serviceFactory: widget.updateServiceFactory,
        onMessage: showMessageSafe,
      );
    } else {
      _pendingApkInstallCoordinator.clear();
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null || !messenger.mounted) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final isBeta = _channel == AppChannel.beta;
    return ValueListenableBuilder<AppUpdateState>(
      valueListenable: appUpdateState,
      builder: (BuildContext context, AppUpdateState updateState, _) {
        final versionText = currentVersionLabel(channel: _channel);
        final lastCheckedText = formatLastCheckedTime(
          updateState.lastCheckedAt,
        );
        final available = updateState.availableRelease;
        final statusText = updateState.hasUnignoredUpdate && available != null
            ? '发现新版本 ${available.version.displayName} · 点击查看并更新'
            : '点击检查更新';
        final subtitle = '$statusText\n上次检查：$lastCheckedText';
        return ListTile(
          title: Text(isBeta ? '软件版本（Beta 渠道）' : '软件版本'),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [Text(versionText), Text(subtitle)],
          ),
          isThreeLine: true,
          trailing: _checking
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.system_update_outlined),
          onTap: _checkForUpdate,
        );
      },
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
