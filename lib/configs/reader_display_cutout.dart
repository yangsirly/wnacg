import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'android_version.dart';

const readerFullscreenProperty = 'readerFullscreen';
const readerShowInCutoutProperty = 'readerShowInCutout';

/// Persistent reader preference controlling whether system bars hide when the
/// reader toolbar is dismissed. Defaults to `true` to preserve existing behavior.
final ValueNotifier<bool> readerFullscreenNotifier = ValueNotifier<bool>(true);

/// Persistent Android API 28+ preference controlling whether reader pages draw
/// behind display cutouts (`shortEdges` vs `never`). Defaults to `true`.
final ValueNotifier<bool> readerShowInCutoutNotifier = ValueNotifier<bool>(
  true,
);

bool get readerFullscreen => readerFullscreenNotifier.value;
bool get readerShowInCutout => readerShowInCutoutNotifier.value;

bool get supportsReaderDisplayCutoutSetting =>
    defaultTargetPlatform == TargetPlatform.android && androidVersion >= 28;

Future<void> initReaderFullscreen() async {
  final raw = await methods.loadProperty(k: readerFullscreenProperty);
  readerFullscreenNotifier.value = raw != 'false';
}

Future<void> setReaderFullscreen(bool value) async {
  readerFullscreenNotifier.value = value;
  await methods.saveProperty(
    k: readerFullscreenProperty,
    v: value ? 'true' : 'false',
  );
}

Future<void> initReaderShowInCutout() async {
  final raw = await methods.loadProperty(k: readerShowInCutoutProperty);
  readerShowInCutoutNotifier.value = raw != 'false';
}

Future<void> setReaderShowInCutout(bool value) async {
  readerShowInCutoutNotifier.value = value;
  await methods.saveProperty(
    k: readerShowInCutoutProperty,
    v: value ? 'true' : 'false',
  );
}

Widget readerFullscreenSetting() {
  if (defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return const SizedBox.shrink();
  }
  return ValueListenableBuilder<bool>(
    valueListenable: readerFullscreenNotifier,
    builder: (BuildContext context, bool enabled, Widget? _) {
      return SwitchListTile.adaptive(
        key: const ValueKey<String>('settings_reader_fullscreen'),
        dense: true,
        title: const Text('全屏阅读'),
        subtitle: const Text('隐藏阅读工具栏时同步隐藏状态栏与导航栏'),
        value: enabled,
        onChanged: (target) async {
          await setReaderFullscreen(target);
        },
      );
    },
  );
}

Widget readerShowInCutoutSetting() {
  if (!supportsReaderDisplayCutoutSetting) {
    return const SizedBox.shrink();
  }
  return ValueListenableBuilder<bool>(
    valueListenable: readerShowInCutoutNotifier,
    builder: (BuildContext context, bool enabled, Widget? _) {
      return SwitchListTile.adaptive(
        key: const ValueKey<String>('settings_reader_display_cutout'),
        dense: true,
        title: const Text('在挖孔区域显示内容'),
        subtitle: const Text('关闭后系统将在刘海或挖孔区域显示黑色遮罩'),
        value: enabled,
        onChanged: (target) async {
          await setReaderShowInCutout(target);
        },
      );
    },
  );
}
