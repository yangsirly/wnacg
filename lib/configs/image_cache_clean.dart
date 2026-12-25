import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';
import '../screens/components/images.dart';
import 'storage_size_controller.dart';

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
class ImageCacheCleanController extends StorageSizeController {
  final Future<int> Function() _loadSizeBytes;
  final Future<void> Function() _clearCache;

  bool _cleaning = false;

  ImageCacheCleanController({
    Future<int> Function()? loadSizeBytes,
    Future<void> Function()? clearCache,
  }) : _loadSizeBytes = loadSizeBytes ?? methods.imageCacheSizeBytes,
       _clearCache = clearCache ?? _defaultClearImageCache;

  bool get cleaning => _cleaning;

  @override
  bool get canStartLoad => !_cleaning;

  @override
  Future<void> triggerInitialLoad() => refreshSize();

  /// Asynchronously calculates the current on-disk image cache size.
  Future<void> refreshSize() => runSizeLoad(_loadSizeBytes);

  /// Clears only the application image cache (memory + disk) and refreshes the
  /// reported cache size from disk.
  Future<bool> cleanCache() async {
    if (isDisposed || _cleaning) {
      return false;
    }
    final generation = nextGeneration();
    markLoadRequested();
    _cleaning = true;
    setLoadingState(false);
    setLoadFailedState(false);
    notifySafely();

    var cleaned = false;
    try {
      await _clearCache();
      cleaned = true;
    } catch (_) {
      cleaned = false;
    }

    try {
      final bytes = await _loadSizeBytes();
      if (isCurrentGeneration(generation)) {
        applyMeasuredSize(bytes);
      }
    } catch (_) {
      if (isCurrentGeneration(generation)) {
        setLoadFailedState(true);
      }
    } finally {
      if (isCurrentGeneration(generation)) {
        _cleaning = false;
        notifySafely();
      }
    }

    return cleaned;
  }
}

Widget imageCacheCleanSetting({ImageCacheCleanController? controller}) {
  return ImageCacheCleanSetting(controller: controller);
}

class ImageCacheCleanSetting extends StatelessWidget {
  final ImageCacheCleanController? controller;

  const ImageCacheCleanSetting({super.key, this.controller});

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

  Future<void> _handleTap(
    BuildContext context,
    ImageCacheCleanController controller,
  ) async {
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
    if (!confirmed || !context.mounted) {
      return;
    }
    final cleaned = await controller.cleanCache();
    if (!context.mounted) {
      return;
    }
    defaultToast(context, cleaned ? '清理成功' : '清理失败');
  }

  @override
  Widget build(BuildContext context) {
    return StorageSizeSettingTile<ImageCacheCleanController>(
      controller: controller,
      createController: ImageCacheCleanController.new,
      builder: (BuildContext context, ImageCacheCleanController ctrl) {
        return ListTile(
          title: const Text('清理图片缓存'),
          subtitle: Text(_subtitleText(ctrl)),
          enabled: !ctrl.cleaning,
          onTap: ctrl.cleaning ? null : () => _handleTap(context, ctrl),
        );
      },
    );
  }
}
