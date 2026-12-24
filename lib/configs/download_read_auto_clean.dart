import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../backend/downloads.dart' show autoDeleteReadDownloadsPropertyKey;
import '../basic/commons.dart';
import '../basic/methods.dart';
import 'image_cache_clean.dart' show formatImageCacheSize;

const Key offlineDownloadStorageTileKey = Key('offline_download_storage_tile');
const Key autoDeleteReadDownloadsSettingKey = Key(
  'auto_delete_read_downloads_setting',
);

/// Opt-in preference for automatically deleting a completed offline download
/// after the user finishes reading its final page. Defaults strictly to off.
final ValueNotifier<bool> autoDeleteReadDownloadsNotifier = ValueNotifier<bool>(
  false,
);

bool get autoDeleteReadDownloads => autoDeleteReadDownloadsNotifier.value;

/// Loads the persisted opt-in auto-delete preference from SQLite `properties`.
/// Only an explicit `'true'` enables it; unset or unrecognized values remain
/// disabled (`false`).
Future<void> initAutoDeleteReadDownloads() async {
  try {
    final raw = await methods.loadProperty(
      k: autoDeleteReadDownloadsPropertyKey,
    );
    autoDeleteReadDownloadsNotifier.value = raw == 'true';
  } catch (_) {
    autoDeleteReadDownloadsNotifier.value = false;
  }
}

/// Reloads the opt-in auto-delete preference after backup restore.
Future<void> reloadAutoDeleteReadDownloads() => initAutoDeleteReadDownloads();

/// Persists and updates the opt-in auto-delete preference.
Future<void> setAutoDeleteReadDownloads(bool enabled) async {
  await methods.saveProperty(
    k: autoDeleteReadDownloadsPropertyKey,
    v: enabled ? 'true' : 'false',
  );
  autoDeleteReadDownloadsNotifier.value = enabled;
}

@visibleForTesting
void resetAutoDeleteReadDownloadsForTest() {
  autoDeleteReadDownloadsNotifier.value = false;
}

/// Manages on-demand asynchronous calculation of the total offline comic
/// downloads directory size without blocking route transitions or touching
/// temporary `image_cache`.
class DownloadStorageSizeController extends ChangeNotifier {
  final Future<int> Function({bool forceRefresh}) _loadSizeBytes;

  int? _sizeBytes;
  bool _loading = false;
  bool _loadFailed = false;
  bool _hasRequestedLoad = false;
  bool _loadScheduled = false;
  bool _disposed = false;
  int _generation = 0;

  DownloadStorageSizeController({
    Future<int> Function({bool forceRefresh})? loadSizeBytes,
  }) : _loadSizeBytes = loadSizeBytes ?? methods.totalDownloadsSizeBytes;

  int? get sizeBytes => _sizeBytes;
  bool get loading => _loading;
  bool get loadFailed => _loadFailed;
  bool get hasRequestedLoad => _hasRequestedLoad;

  /// Schedules a single post-frame asynchronous scan if one has not already
  /// been requested for this controller lifecycle.
  void ensureLoaded() {
    if (_disposed || _hasRequestedLoad || _loadScheduled) {
      return;
    }
    _loadScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _loadScheduled = false;
      if (_disposed || _hasRequestedLoad) {
        return;
      }
      _hasRequestedLoad = true;
      unawaited(refreshSize());
    });
  }

  /// Asynchronously calculates the current offline downloads size on disk.
  Future<void> refreshSize({bool forceRefresh = false}) async {
    if (_disposed) {
      return;
    }
    final generation = ++_generation;
    _hasRequestedLoad = true;
    _loading = true;
    _loadFailed = false;
    _notifySafely();

    try {
      final bytes = await _loadSizeBytes(forceRefresh: forceRefresh);
      if (_disposed || generation != _generation) {
        return;
      }
      _sizeBytes = bytes < 0 ? 0 : bytes;
      _loadFailed = false;
    } catch (_) {
      if (_disposed || generation != _generation) {
        return;
      }
      _loadFailed = true;
    } finally {
      if (!_disposed && generation == _generation) {
        _loading = false;
        _notifySafely();
      }
    }
  }

  void _notifySafely() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

Widget offlineDownloadStorageTile({
  DownloadStorageSizeController? controller,
  Future<void> Function(BuildContext context)? onOpenDownloads,
}) {
  return OfflineDownloadStorageTile(
    controller: controller,
    onOpenDownloads: onOpenDownloads,
  );
}

class OfflineDownloadStorageTile extends StatefulWidget {
  final DownloadStorageSizeController? controller;
  final Future<void> Function(BuildContext context)? onOpenDownloads;

  const OfflineDownloadStorageTile({
    super.key,
    this.controller,
    this.onOpenDownloads,
  });

  @override
  State<OfflineDownloadStorageTile> createState() =>
      _OfflineDownloadStorageTileState();
}

class _OfflineDownloadStorageTileState
    extends State<OfflineDownloadStorageTile> {
  DownloadStorageSizeController? _ownedController;

  DownloadStorageSizeController get _controller {
    final external = widget.controller;
    if (external != null) {
      return external;
    }
    return _ownedController ??= DownloadStorageSizeController();
  }

  @override
  void initState() {
    super.initState();
    _controller.ensureLoaded();
  }

  @override
  void didUpdateWidget(covariant OfflineDownloadStorageTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (widget.controller != null && _ownedController != null) {
        _ownedController!.dispose();
        _ownedController = null;
      }
      _controller.ensureLoaded();
    }
  }

  @override
  void dispose() {
    _ownedController?.dispose();
    _ownedController = null;
    super.dispose();
  }

  String _subtitleText(DownloadStorageSizeController controller) {
    final bytes = controller.sizeBytes;
    if (bytes != null) {
      return '当前占用：${formatImageCacheSize(bytes)}（独立于图片缓存，点击管理）';
    }
    if (controller.loadFailed) {
      return '离线下载大小获取失败，点击重试';
    }
    return '正在计算...';
  }

  Future<void> _handleTap() async {
    final controller = _controller;
    if (controller.loadFailed && widget.onOpenDownloads == null) {
      await controller.refreshSize(forceRefresh: true);
      return;
    }
    if (widget.onOpenDownloads != null) {
      await widget.onOpenDownloads!(context);
      if (mounted) {
        await controller.refreshSize(forceRefresh: true);
      }
      return;
    }
    await controller.refreshSize(forceRefresh: true);
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? _) {
        return ListTile(
          key: offlineDownloadStorageTileKey,
          title: const Text('离线下载占用'),
          subtitle: Text(_subtitleText(controller)),
          trailing: const Icon(Icons.chevron_right),
          onTap: _handleTap,
        );
      },
    );
  }
}

Widget autoDeleteReadDownloadsSetting({
  Future<void> Function(bool enabled)? onSetEnabled,
}) {
  return AutoDeleteReadDownloadsSetting(onSetEnabled: onSetEnabled);
}

class AutoDeleteReadDownloadsSetting extends StatelessWidget {
  final Future<void> Function(bool enabled)? onSetEnabled;

  const AutoDeleteReadDownloadsSetting({super.key, this.onSetEnabled});

  Future<void> _handleChanged(BuildContext context, bool target) async {
    if (target) {
      final confirmed = await confirmDialog(
        context,
        '开启已读下载自动清理',
        '开启后，当已完成下载的漫画阅读至最后一页并退出阅读器时，将自动删除该漫画的本地离线文件。\n\n不会删除未读、下载中、已暂停或失败的下载，也不会删除阅读历史。确定开启吗？',
        isDestructive: true,
      );
      if (!confirmed || !context.mounted) {
        return;
      }
    }
    try {
      final setter = onSetEnabled ?? setAutoDeleteReadDownloads;
      await setter(target);
      if (!context.mounted) {
        return;
      }
      defaultToast(context, target ? '已开启已读下载自动清理' : '已关闭已读下载自动清理');
    } catch (_) {
      if (!context.mounted) {
        return;
      }
      defaultToast(context, '保存设置失败，请稍后再试');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: autoDeleteReadDownloadsNotifier,
      builder: (BuildContext context, bool enabled, _) {
        return SwitchListTile.adaptive(
          key: autoDeleteReadDownloadsSettingKey,
          dense: true,
          title: const Text('已读下载自动清理'),
          subtitle: Text(
            enabled
                ? '已开启：已完成下载阅读至末页并退出后将自动删除本地文件'
                : '默认关闭：仅在手动开启后自动清理已读完的已完成下载',
          ),
          value: enabled,
          onChanged: (bool target) => _handleChanged(context, target),
        );
      },
    );
  }
}
