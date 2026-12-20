import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'app_update.dart';

const _versionAssets = 'lib/assets/version.txt';
const _fallbackVersion = 'v1.0.2';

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

class VersionInfo extends StatefulWidget {
  const VersionInfo({super.key});

  @override
  State<VersionInfo> createState() => _VersionInfoState();
}

class _VersionInfoState extends State<VersionInfo> {
  AppUpdateService? _updateService;
  bool _checking = false;

  AppUpdateService _service() => _updateService ??= AppUpdateService();

  @override
  void dispose() {
    _updateService?.close();
    super.dispose();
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
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('发现 ${release.version.displayName}'),
          content: Text(
            release.releaseName.isEmpty
                ? '可以下载并安装最新版本。'
                : '${release.releaseName}\n\n下载后会由 Android 系统确认安装。',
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
    var dialogVisible = true;
    final dialog = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => ValueListenableBuilder<double?>(
        valueListenable: progress,
        builder: (context, value, child) => AlertDialog(
          title: const Text('正在下载更新'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              LinearProgressIndicator(value: value),
              const SizedBox(height: 12),
              Text(value == null ? '正在连接 GitHub' : '${(value * 100).round()}%'),
            ],
          ),
        ),
      ),
    );
    try {
      final path = await _service().downloadAndVerify(
        release,
        onProgress: (received, total) {
          if (total != null && total > 0) {
            progress.value = received / total;
          }
        },
      );
      if (mounted && dialogVisible) {
        Navigator.of(context, rootNavigator: true).pop();
        dialogVisible = false;
      }
      if (!mounted) return;
      final result = await _service().installApk(path);
      if (!mounted) return;
      _showMessage(
        result == AppInstallResult.needsUnknownSourcesPermission
            ? '请在系统设置中允许安装未知应用，然后回到这里再次检查更新'
            : '已交给系统安装，请按提示确认',
      );
    } finally {
      progress.dispose();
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
    return ListTile(
      title: const Text('软件版本'),
      subtitle: Text(_version),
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
