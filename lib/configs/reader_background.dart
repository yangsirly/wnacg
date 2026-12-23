import 'package:flutter/material.dart';

import '../basic/commons.dart';
import '../basic/methods.dart';

const readerBackgroundProperty = 'readerBackgroundColor';

enum ReaderBackgroundColor { black, gray, white, automatic }

const Color readerBackgroundGrayColor = Color(0xFF202125);

/// Persistent reader canvas background preference. Defaults to black to
/// preserve pre-existing behavior.
final ValueNotifier<ReaderBackgroundColor> readerBackgroundNotifier =
    ValueNotifier<ReaderBackgroundColor>(ReaderBackgroundColor.black);

ReaderBackgroundColor get currentReaderBackground =>
    readerBackgroundNotifier.value;

String readerBackgroundName(ReaderBackgroundColor mode) {
  switch (mode) {
    case ReaderBackgroundColor.black:
      return '纯黑';
    case ReaderBackgroundColor.gray:
      return '灰色';
    case ReaderBackgroundColor.white:
      return '纯白';
    case ReaderBackgroundColor.automatic:
      return '跟随主题';
  }
}

Color resolveReaderBackgroundColor(
  BuildContext context, [
  ReaderBackgroundColor? mode,
]) {
  switch (mode ?? readerBackgroundNotifier.value) {
    case ReaderBackgroundColor.black:
      return Colors.black;
    case ReaderBackgroundColor.gray:
      return readerBackgroundGrayColor;
    case ReaderBackgroundColor.white:
      return Colors.white;
    case ReaderBackgroundColor.automatic:
      return Theme.of(context).scaffoldBackgroundColor;
  }
}

ReaderBackgroundColor _readerBackgroundFromString(String raw) {
  for (final value in ReaderBackgroundColor.values) {
    if (value.name == raw || value.toString() == raw) {
      return value;
    }
  }
  return ReaderBackgroundColor.black;
}

Future<void> initReaderBackground() async {
  final raw = await methods.loadProperty(k: readerBackgroundProperty);
  if (raw.isEmpty) {
    readerBackgroundNotifier.value = ReaderBackgroundColor.black;
  } else {
    readerBackgroundNotifier.value = _readerBackgroundFromString(raw);
  }
}

Future<void> setReaderBackground(ReaderBackgroundColor value) async {
  readerBackgroundNotifier.value = value;
  await methods.saveProperty(k: readerBackgroundProperty, v: value.name);
}

Future<void> chooseReaderBackground(BuildContext context) async {
  final Map<String, ReaderBackgroundColor> map = {};
  for (final element in ReaderBackgroundColor.values) {
    map[readerBackgroundName(element)] = element;
  }
  final selected = await chooseMapDialog<ReaderBackgroundColor>(
    context,
    values: map,
    title: '请选择阅读背景颜色',
  );
  if (selected != null) {
    await setReaderBackground(selected);
  }
}

Widget readerBackgroundSetting() {
  return ValueListenableBuilder<ReaderBackgroundColor>(
    valueListenable: readerBackgroundNotifier,
    builder:
        (BuildContext context, ReaderBackgroundColor value, Widget? child) {
          return ListTile(
            key: const ValueKey<String>('settings_reader_background'),
            title: const Text('阅读背景颜色'),
            subtitle: Text(readerBackgroundName(value)),
            onTap: () async {
              await chooseReaderBackground(context);
            },
          );
        },
  );
}
