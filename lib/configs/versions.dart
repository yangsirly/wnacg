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
  const VersionInfo({super.key});

  @override
  State<VersionInfo> createState() => _VersionInfoState();
}

class _VersionInfoState extends State<VersionInfo> with WidgetsBindingObserver {
  AppUpdateService? _updateService;
  bool _checking = false;
  String? _pendingInstallPath;
  AppChannel _channel = resolveAppChannel();

  AppUpdateService _service() => _updateService ??= AppUpdateService();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isAndroid && appChannelDefine.trim().isEmpty) {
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
    if (path == null || _checking || !Platform.isAndroid) return;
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

  Future<void> _checkForUpdate() async {
    if (_checking) return;
    if (!Platform.isAndroid) {
      _showMessage('应用内更新目前仅支持 Android');
      return;
    }
    setState(() => _checking = true);
    try {
      final release = await _service().checkForUpdate();
      if (!mounted) return;
      if (release == null) {
        _showMessage('当前已经是最新版本');
        return;
      }
      final isBeta = _channel == AppChannel.beta;
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(
            isBeta
                ? '发现 Beta ${release.version.displayName}'
                : '发现 ${release.version.displayName}',
          ),
          content: Text(
            release.releaseName.isEmpty
                ? '可以下载并安装最新版本。'
                : '${release.releaseName}\n\n若本地已有有效安装包会直接复用，并由 Android 系统确认安装。',
          ),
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
      await _downloadAndInstall(release);
    } on AppUpdateException catch (error) {
      if (mounted) _showMessage(error.message);
    } catch (_) {
      if (mounted) _showMessage('检查更新失败，请稍后重试');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _downloadAndInstall(AppUpdateRelease release) async {
    final progress = ValueNotifier<double?>(null);
    final status = ValueNotifier<String>('正在校验本地更新包');
    var dialogVisible = true;
    final dialog = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => ValueListenableBuilder<double?>(
        valueListenable: progress,
        builder: (context, value, child) => ValueListenableBuilder<String>(
          valueListenable: status,
          builder: (context, statusText, child) => AlertDialog(
            title: const Text('正在准备更新'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                LinearProgressIndicator(value: value),
                const SizedBox(height: 12),
                Text(value == null ? statusText : '${(value * 100).round()}%'),
              ],
            ),
          ),
        ),
      ),
    );
    try {
      final downloadResult = await _service().downloadOrReuseVerifiedApk(
        release,
        onProgress: (received, total) {
          if (total != null && total > 0) {
            progress.value = received / total;
          } else {
            status.value = '正在下载更新';
          }
        },
        onReused: () {
          status.value = '已找到有效安装包，正在打开安装器';
        },
      );
      if (mounted && dialogVisible) {
        Navigator.of(context, rootNavigator: true).pop();
        dialogVisible = false;
      }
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
      progress.dispose();
      status.dispose();
      if (dialogVisible && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      await dialog;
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
