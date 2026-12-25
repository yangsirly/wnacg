import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wnacg/basic/methods.dart';

import '../basic/commons.dart';
import 'enum_config_helper.dart';

const readerOrientationProperty = 'readerOrientation';

enum ReaderOrientation {
  free,
  portrait,
  landscape,
  lockedPortrait,
  lockedLandscape,
  reversePortrait,
}

final ValueNotifier<ReaderOrientation> readerOrientationNotifier =
    ValueNotifier<ReaderOrientation>(ReaderOrientation.free);

ReaderOrientation get currentReaderOrientation =>
    readerOrientationNotifier.value;

String readerOrientationName(ReaderOrientation mode) {
  switch (mode) {
    case ReaderOrientation.free:
      return '自由旋转';
    case ReaderOrientation.portrait:
      return '竖屏';
    case ReaderOrientation.landscape:
      return '横屏';
    case ReaderOrientation.lockedPortrait:
      return '锁定竖屏';
    case ReaderOrientation.lockedLandscape:
      return '锁定横屏';
    case ReaderOrientation.reversePortrait:
      return '反向竖屏';
  }
}

List<DeviceOrientation> preferredOrientationsForReaderOrientation(
  ReaderOrientation mode,
) {
  switch (mode) {
    case ReaderOrientation.free:
      return const <DeviceOrientation>[];
    case ReaderOrientation.portrait:
      return const <DeviceOrientation>[
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ];
    case ReaderOrientation.landscape:
      return const <DeviceOrientation>[
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ];
    case ReaderOrientation.lockedPortrait:
      return const <DeviceOrientation>[DeviceOrientation.portraitUp];
    case ReaderOrientation.lockedLandscape:
      return const <DeviceOrientation>[DeviceOrientation.landscapeLeft];
    case ReaderOrientation.reversePortrait:
      return const <DeviceOrientation>[DeviceOrientation.portraitDown];
  }
}

void applyReaderOrientation([ReaderOrientation? mode]) {
  if (defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return;
  }
  SystemChrome.setPreferredOrientations(
    preferredOrientationsForReaderOrientation(
      mode ?? readerOrientationNotifier.value,
    ),
  );
}

Future<void> initReaderOrientation() async {
  final raw = await methods.loadProperty(k: readerOrientationProperty);
  readerOrientationNotifier.value = parseEnumValue(
    raw,
    ReaderOrientation.values,
    ReaderOrientation.free,
  );
}

Future<void> setReaderOrientation(ReaderOrientation value) async {
  readerOrientationNotifier.value = value;
  await methods.saveProperty(k: readerOrientationProperty, v: value.name);
}

Future<void> chooseReaderOrientation(BuildContext context) async {
  final Map<String, ReaderOrientation> map = <String, ReaderOrientation>{};
  for (final element in ReaderOrientation.values) {
    map[readerOrientationName(element)] = element;
  }
  final selected = await chooseMapDialog<ReaderOrientation>(
    context,
    values: map,
    title: '请选择阅读器方向',
    tips: '仅在阅读器内生效，退出后恢复APP方向',
    currentValue: readerOrientationNotifier.value,
  );
  if (selected != null) {
    await setReaderOrientation(selected);
  }
}

Widget readerOrientationSetting() {
  if (defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS) {
    return const SizedBox.shrink();
  }
  return ValueListenableBuilder<ReaderOrientation>(
    valueListenable: readerOrientationNotifier,
    builder: (BuildContext context, ReaderOrientation orientation, Widget? _) {
      return ListTile(
        key: const ValueKey<String>('settings_reader_orientation'),
        title: const Text('阅读器方向'),
        subtitle: Text(readerOrientationName(orientation)),
        onTap: () async {
          await chooseReaderOrientation(context);
        },
      );
    },
  );
}
