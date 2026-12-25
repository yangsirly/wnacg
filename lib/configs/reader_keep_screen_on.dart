import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';

import '../basic/methods.dart';

const readerKeepScreenOnProperty = 'readerKeepScreenOn';

/// Persistent reader preference controlling whether the screen stays awake
/// while reading. Defaults to `true` (matching Mihon).
final ValueNotifier<bool> readerKeepScreenOnNotifier = ValueNotifier<bool>(
  true,
);

bool get readerKeepScreenOn => readerKeepScreenOnNotifier.value;

Future<void> initReaderKeepScreenOn() async {
  final raw = await methods.loadProperty(k: readerKeepScreenOnProperty);
  readerKeepScreenOnNotifier.value = raw != 'false';
}

Future<void> setReaderKeepScreenOn(bool value) async {
  readerKeepScreenOnNotifier.value = value;
  await methods.saveProperty(
    k: readerKeepScreenOnProperty,
    v: value ? 'true' : 'false',
  );
}

Widget readerKeepScreenOnSetting() {
  if (defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return const SizedBox.shrink();
  }
  return ValueListenableBuilder<bool>(
    valueListenable: readerKeepScreenOnNotifier,
    builder: (BuildContext context, bool enabled, Widget? child) {
      return SwitchListTile.adaptive(
        key: const ValueKey<String>('settings_reader_keep_screen_on'),
        dense: true,
        title: const Text('阅读时保持屏幕常亮'),
        value: enabled,
        onChanged: (target) async {
          await setReaderKeepScreenOn(target);
        },
      );
    },
  );
}
