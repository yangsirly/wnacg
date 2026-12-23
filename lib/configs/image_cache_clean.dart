import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';
import '../screens/components/images.dart';

/// Formats a byte count into a concise human-readable cache size string.
String formatImageCacheSize(int bytes) {
  if (bytes <= 0) {
    return '0 B';
  }
  const int kb = 1024;
  const int mb = 1024 * 1024;
  const int gb = 1024 * 1024 * 1024;
  if (bytes < kb) {
    return '$bytes B';
  }
  if (bytes < mb) {
    return '${(bytes / kb).toStringAsFixed(1)} KB';
  }
  if (bytes < gb) {
    return '${(bytes / mb).toStringAsFixed(2)} MB';
  }
  return '${(bytes / gb).toStringAsFixed(2)} GB';
}

Future<void> _defaultClearImageCache() async {
  clearResolvedImageMemoryCache();
  try {
    PaintingBinding.instance.imageCache.clear();
  } catch (_) {
    // Ignore when called outside an initialized Flutter binding.
  }
  await methods.cleanAllCache();
}

/// Manages on-demand asynchronous calculation and cleanup of the application's
/// temporary image cache without blocking route transitions or rescanning on
/// widget rebuilds.
class ImageCacheCleanController extends ChangeNotifier {
  final Future<int> Function() _loadSizeBytes;
  final Future<void> Function() _clearCache;

  int? _sizeBytes;
  bool _loading = false;
  bool _cleaning = false;
  bool _loadFailed = false;
  bool _hasRequestedLoad = false;
  bool _loadScheduled = false;
  bool _disposed = false;
  int _generation = 0;

  ImageCacheCleanController({
    Future<int> Function()? loadSizeBytes,
    Future<void> Function()? clearCache,
  })  : _loadSizeBytes = loadSizeBytes ?? methods.imageCacheSizeBytes,
        _clearCache = clearCache ?? _defaultClearImageCache;

  int? get sizeBytes => _sizeBytes;
  bool get loading => _loading;
  bool get cleaning => _cleaning;
  bool get loadFailed => _loadFailed;
  bool get hasRequestedLoad => _hasRequestedLoad;

  /// Schedules a single post-frame asynchronous cache size calculation if one
  /// has not already been requested for this controller lifecycle.
  void ensureLoaded() {
    if (_disposed || _hasRequestedLoad || _loadScheduled || _cleaning) {
      return;
    }
    _loadScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _loadScheduled = false;
      if (_disposed || _hasRequestedLoad || _cleaning) {
        return;
      }
      _hasRequestedLoad = true;
      unawaited(refreshSize());
    });
  }

  /// Asynchronously calculates the current on-disk image cache size.
  Future<void> refreshSize() async {
    if (_disposed || _cleaning) {
      return;
    }
    final generation = ++_generation;
    _hasRequestedLoad = true;
    _loading = true;
    _loadFailed = false;
    _notifySafely();

    try {
      final bytes = await _loadSizeBytes();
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

  /// Clears only the application image cache (memory + disk) and refreshes the
  /// reported cache size from disk.
  Future<bool> cleanCache() async {
    if (_disposed || _cleaning) {
      return false;
    }
    final generation = ++_generation;
    _hasRequestedLoad = true;
    _cleaning = true;
    _loading = false;
    _loadFailed = false;
    _notifySafely();

    var cleaned = false;
    try {
      await _clearCache();
      cleaned = true;
    } catch (_) {
      cleaned = false;
    }

    try {
      final bytes = await _loadSizeBytes();
      if (!_disposed && generation == _generation) {
        _sizeBytes = bytes < 0 ? 0 : bytes;
        _loadFailed = false;
      }
    } catch (_) {
      if (!_disposed && generation == _generation) {
        _loadFailed = true;
      }
    } finally {
      if (!_disposed && generation == _generation) {
        _cleaning = false;
        _notifySafely();
      }
    }

    return cleaned;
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

Widget imageCacheCleanSetting({ImageCacheCleanController? controller}) {
  return ImageCacheCleanSetting(controller: controller);
}

class ImageCacheCleanSetting extends StatefulWidget {
  final ImageCacheCleanController? controller;

  const ImageCacheCleanSetting({super.key, this.controller});

  @override
  State<ImageCacheCleanSetting> createState() => _ImageCacheCleanSettingState();
}

class _ImageCacheCleanSettingState extends State<ImageCacheCleanSetting> {
  ImageCacheCleanController? _ownedController;

  ImageCacheCleanController get _controller {
    final external = widget.controller;
    if (external != null) {
      return external;
    }
    return _ownedController ??= ImageCacheCleanController();
  }

  @override
  void initState() {
    super.initState();
    _controller.ensureLoaded();
  }

  @override
  void didUpdateWidget(covariant ImageCacheCleanSetting oldWidget) {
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

  String _subtitleText(ImageCacheCleanController controller) {
    if (controller.cleaning) {
      return '正在清理...';
    }
    final bytes = controller.sizeBytes;
    if (bytes != null) {
      return '当前缓存：${formatImageCacheSize(bytes)}';
    }
    if (controller.loadFailed) {
      return '缓存大小获取失败，点击清理';
    }
    return '正在计算...';
  }

  Future<void> _handleTap() async {
    final controller = _controller;
    if (controller.cleaning) {
      return;
    }
    final currentBytes = controller.sizeBytes;
    final sizeHint = currentBytes != null
        ? '（${formatImageCacheSize(currentBytes)}）'
        : '';
    final confirmed = await confirmDialog(
      context,
      '清理图片缓存',
      '确定要清理应用图片缓存$sizeHint吗？\n\n仅清理临时图片缓存，不会删除已下载的漫画和阅读历史记录。',
      isDestructive: true,
    );
    if (!confirmed || !mounted) {
      return;
    }
    final cleaned = await controller.cleanCache();
    if (!mounted) {
      return;
    }
    defaultToast(context, cleaned ? '清理成功' : '清理失败');
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (BuildContext context, Widget? _) {
        return ListTile(
          title: const Text('清理图片缓存'),
          subtitle: Text(_subtitleText(controller)),
          enabled: !controller.cleaning,
          onTap: controller.cleaning ? null : _handleTap,
        );
      },
    );
  }
}
