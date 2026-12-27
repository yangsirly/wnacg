import 'dart:async';

import 'package:flutter/material.dart';

import '../backend/cache.dart' as cache;
import '../basic/commons.dart';
import '../basic/methods.dart';
import 'image_cache_clean.dart';
import 'storage_size_controller.dart';

const String _propertyName = 'imageCacheMaxMb';

/// Default temporary image cache disk limit in MiB (256 MB).
const int defaultImageCacheLimitMb = 256;

/// Supported preset disk limits (in MiB) for temporary image cache.
const List<int> imageCacheLimitPresetsMb = <int>[128, 256, 512, 1024, 2048];

const int _bytesPerMb = 1024 * 1024;

/// Reactive notifier holding the currently active image cache cap in MiB.
final ValueNotifier<int> imageCacheLimitMbNotifier = ValueNotifier<int>(
  defaultImageCacheLimitMb,
);

int _imageCacheLimitGeneration = 0;

/// Returns the currently active image cache cap in MiB.
int get currentImageCacheLimitMb => imageCacheLimitMbNotifier.value;

/// Formats a cache limit in MiB into a concise label (`128 MB`, `1 GB`, etc.).
String formatImageCacheLimitMb(int mb) {
  if (mb >= 1024 && mb % 1024 == 0) {
    return '${mb ~/ 1024} GB';
  }
  return '$mb MB';
}

Map<String, int> _presetOptionLabels() => <String, int>{
  for (final mb in imageCacheLimitPresetsMb)
    mb == defaultImageCacheLimitMb
            ? '${formatImageCacheLimitMb(mb)}（默认）'
            : formatImageCacheLimitMb(mb):
        mb,
};

int _parseImageCacheLimitMb(String raw) {
  final parsed = int.tryParse(raw.trim());
  if (parsed == null || parsed <= 0) {
    return defaultImageCacheLimitMb;
  }
  return parsed;
}

/// Loads the persisted image cache cap from SQLite `properties` and applies it
/// to the cache backend without scanning `image_cache` on startup.
Future<void> initImageCacheLimitConfig() async {
  final generation = ++_imageCacheLimitGeneration;
  imageCacheLimitMbNotifier.value = defaultImageCacheLimitMb;
  cache.setImageCacheMaxBytes(
    defaultImageCacheLimitMb * _bytesPerMb,
    triggerTrim: false,
  );
  final saved = await methods.loadProperty(k: _propertyName);
  if (generation != _imageCacheLimitGeneration) {
    return;
  }
  final limitMb = _parseImageCacheLimitMb(saved);
  imageCacheLimitMbNotifier.value = limitMb;
  cache.setImageCacheMaxBytes(limitMb * _bytesPerMb, triggerTrim: false);
}

/// Reloads the persisted image cache cap from storage (e.g. after a local
/// backup restore) without running destructive disk scans on the restore path.
Future<void> reloadImageCacheLimitConfig() => initImageCacheLimitConfig();

/// Persists [mb] as the active temporary image cache limit, applies it to the
/// cache backend, and refreshes [controller] asynchronously once any lower-cap
/// LRU trim finishes.
Future<void> applyImageCacheLimitMb(
  int mb, {
  ImageCacheCleanController? controller,
  bool triggerTrim = true,
}) async {
  if (mb <= 0) {
    throw ArgumentError.value(mb, 'mb', 'must be > 0');
  }
  final generation = ++_imageCacheLimitGeneration;
  await methods.saveProperty(k: _propertyName, v: '$mb');
  if (generation != _imageCacheLimitGeneration) {
    return;
  }
  imageCacheLimitMbNotifier.value = mb;
  final trimFuture = cache.setImageCacheMaxBytes(
    mb * _bytesPerMb,
    triggerTrim: triggerTrim,
  );
  if (trimFuture != null && controller != null) {
    unawaited(
      trimFuture.whenComplete(() {
        if (generation == _imageCacheLimitGeneration) {
          unawaited(controller.refreshSize());
        }
      }),
    );
  }
}

/// Shows the image cache limit selector dialog and applies the chosen preset.
Future<void> chooseImageCacheLimit(
  BuildContext context, {
  ImageCacheCleanController? controller,
}) async {
  final chosen = await chooseMapDialog<int>(
    context,
    title: '图片缓存上限',
    tips: '仅限制临时图片缓存，不影响已下载漫画与阅读历史。',
    values: _presetOptionLabels(),
    currentValue: currentImageCacheLimitMb,
  );
  if (chosen != null && chosen != currentImageCacheLimitMb) {
    await applyImageCacheLimitMb(chosen, controller: controller);
  }
}

/// Builds the Storage settings tile for configuring the temporary image cache
/// disk limit.
Widget imageCacheLimitSetting({ImageCacheCleanController? controller}) {
  return ImageCacheLimitSetting(controller: controller);
}

class ImageCacheLimitSetting extends StatelessWidget {
  final ImageCacheCleanController? controller;

  const ImageCacheLimitSetting({super.key, this.controller});

  String _subtitleText(ImageCacheCleanController ctrl, int limitMb) {
    final limitLabel = formatImageCacheLimitMb(limitMb);
    if (ctrl.cleaning) {
      return '正在清理... / 上限 $limitLabel';
    }
    final bytes = ctrl.sizeBytes;
    if (bytes != null) {
      return '当前已用 ${formatImageCacheSize(bytes)} / 上限 $limitLabel';
    }
    return '上限 $limitLabel';
  }

  @override
  Widget build(BuildContext context) {
    return StorageSizeSettingTile<ImageCacheCleanController>(
      controller: controller,
      createController: ImageCacheCleanController.new,
      builder: (BuildContext context, ImageCacheCleanController ctrl) {
        return ValueListenableBuilder<int>(
          valueListenable: imageCacheLimitMbNotifier,
          builder: (BuildContext context, int limitMb, Widget? _) {
            return ListTile(
              title: const Text('图片缓存上限'),
              subtitle: Text(_subtitleText(ctrl, limitMb)),
              enabled: !ctrl.cleaning,
              onTap: ctrl.cleaning
                  ? null
                  : () => chooseImageCacheLimit(context, controller: ctrl),
            );
          },
        );
      },
    );
  }
}

/// Resets in-memory image cache limit state to the default 256 MB for tests.
@visibleForTesting
void resetImageCacheLimitForTest() {
  _imageCacheLimitGeneration++;
  imageCacheLimitMbNotifier.value = defaultImageCacheLimitMb;
  cache.setImageCacheMaxBytes(
    defaultImageCacheLimitMb * _bytesPerMb,
    triggerTrim: false,
  );
}
