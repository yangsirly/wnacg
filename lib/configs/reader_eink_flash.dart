import 'package:flutter/material.dart';

import '../basic/methods.dart';
import 'enum_config_helper.dart';

const readerEinkFlashEnabledProperty = 'readerEinkFlashEnabled';
const readerEinkFlashColorProperty = 'readerEinkFlashColor';
const readerEinkFlashDurationMsProperty = 'readerEinkFlashDurationMs';
const readerEinkFlashIntervalProperty = 'readerEinkFlashInterval';

const int readerEinkFlashDurationMinMs = 50;
const int readerEinkFlashDurationMaxMs = 500;
const int readerEinkFlashDurationStepMs = 50;
const int readerEinkFlashDurationDefaultMs = 100;

const int readerEinkFlashIntervalMin = 1;
const int readerEinkFlashIntervalMax = 10;
const int readerEinkFlashIntervalDefault = 1;

enum ReaderEinkFlashColor { black, white, whiteAndBlack }

String readerEinkFlashColorName(ReaderEinkFlashColor color) {
  switch (color) {
    case ReaderEinkFlashColor.black:
      return '纯黑';
    case ReaderEinkFlashColor.white:
      return '纯白';
    case ReaderEinkFlashColor.whiteAndBlack:
      return '白黑交替';
  }
}

final ValueNotifier<bool> readerEinkFlashEnabledNotifier = ValueNotifier<bool>(
  false,
);
final ValueNotifier<ReaderEinkFlashColor> readerEinkFlashColorNotifier =
    ValueNotifier<ReaderEinkFlashColor>(ReaderEinkFlashColor.black);
final ValueNotifier<int> readerEinkFlashDurationMsNotifier = ValueNotifier<int>(
  readerEinkFlashDurationDefaultMs,
);
final ValueNotifier<int> readerEinkFlashIntervalNotifier = ValueNotifier<int>(
  readerEinkFlashIntervalDefault,
);

final Listenable readerEinkFlashListenable = Listenable.merge(<Listenable>[
  readerEinkFlashEnabledNotifier,
  readerEinkFlashColorNotifier,
  readerEinkFlashDurationMsNotifier,
  readerEinkFlashIntervalNotifier,
]);

bool get readerEinkFlashEnabled => readerEinkFlashEnabledNotifier.value;
ReaderEinkFlashColor get readerEinkFlashColor =>
    readerEinkFlashColorNotifier.value;
int get readerEinkFlashDurationMs => readerEinkFlashDurationMsNotifier.value;
int get readerEinkFlashInterval => readerEinkFlashIntervalNotifier.value;

int clampReaderEinkFlashDurationMs(num value) {
  if (value.isNaN || value.isInfinite) {
    return readerEinkFlashDurationDefaultMs;
  }
  final snapped =
      (value / readerEinkFlashDurationStepMs).round() *
      readerEinkFlashDurationStepMs;
  return snapped
      .clamp(readerEinkFlashDurationMinMs, readerEinkFlashDurationMaxMs)
      .toInt();
}

int clampReaderEinkFlashInterval(num value) {
  if (value.isNaN || value.isInfinite) {
    return readerEinkFlashIntervalDefault;
  }
  return value
      .round()
      .clamp(readerEinkFlashIntervalMin, readerEinkFlashIntervalMax)
      .toInt();
}

Future<void> initReaderEinkFlash() async {
  final enabledRaw = await methods.loadProperty(
    k: readerEinkFlashEnabledProperty,
  );
  final colorRaw = await methods.loadProperty(k: readerEinkFlashColorProperty);
  final durationRaw = await methods.loadProperty(
    k: readerEinkFlashDurationMsProperty,
  );
  final intervalRaw = await methods.loadProperty(
    k: readerEinkFlashIntervalProperty,
  );

  readerEinkFlashEnabledNotifier.value = enabledRaw == 'true';
  readerEinkFlashColorNotifier.value = parseEnumValue(
    colorRaw,
    ReaderEinkFlashColor.values,
    ReaderEinkFlashColor.black,
  );
  final parsedDuration = int.tryParse(durationRaw.trim());
  readerEinkFlashDurationMsNotifier.value = parsedDuration == null
      ? readerEinkFlashDurationDefaultMs
      : clampReaderEinkFlashDurationMs(parsedDuration);
  final parsedInterval = int.tryParse(intervalRaw.trim());
  readerEinkFlashIntervalNotifier.value = parsedInterval == null
      ? readerEinkFlashIntervalDefault
      : clampReaderEinkFlashInterval(parsedInterval);
}

Future<void> setReaderEinkFlashEnabled(bool value) async {
  readerEinkFlashEnabledNotifier.value = value;
  await methods.saveProperty(
    k: readerEinkFlashEnabledProperty,
    v: value ? 'true' : 'false',
  );
}

Future<void> setReaderEinkFlashColor(ReaderEinkFlashColor color) async {
  readerEinkFlashColorNotifier.value = color;
  await methods.saveProperty(k: readerEinkFlashColorProperty, v: color.name);
}

void previewReaderEinkFlashDurationMs(int value) {
  final clamped = clampReaderEinkFlashDurationMs(value);
  if (readerEinkFlashDurationMsNotifier.value != clamped) {
    readerEinkFlashDurationMsNotifier.value = clamped;
  }
}

Future<void> commitReaderEinkFlashDurationMs([int? value]) async {
  if (value != null) {
    previewReaderEinkFlashDurationMs(value);
  }
  final clamped = clampReaderEinkFlashDurationMs(
    readerEinkFlashDurationMsNotifier.value,
  );
  readerEinkFlashDurationMsNotifier.value = clamped;
  await methods.saveProperty(
    k: readerEinkFlashDurationMsProperty,
    v: '$clamped',
  );
}

void previewReaderEinkFlashInterval(int value) {
  final clamped = clampReaderEinkFlashInterval(value);
  if (readerEinkFlashIntervalNotifier.value != clamped) {
    readerEinkFlashIntervalNotifier.value = clamped;
  }
}

Future<void> commitReaderEinkFlashInterval([int? value]) async {
  if (value != null) {
    previewReaderEinkFlashInterval(value);
  }
  final clamped = clampReaderEinkFlashInterval(
    readerEinkFlashIntervalNotifier.value,
  );
  readerEinkFlashIntervalNotifier.value = clamped;
  await methods.saveProperty(k: readerEinkFlashIntervalProperty, v: '$clamped');
}

Future<void> chooseReaderEinkFlashColor(BuildContext context) async {
  await chooseAndSaveEnumConfig<ReaderEinkFlashColor>(
    context,
    title: '选择闪烁颜色',
    propertyKey: readerEinkFlashColorProperty,
    values: ReaderEinkFlashColor.values,
    labelBuilder: readerEinkFlashColorName,
    currentValue: readerEinkFlashColor,
    onSelected: (target) => readerEinkFlashColorNotifier.value = target,
  );
}

Widget readerEinkFlashSetting() {
  return AnimatedBuilder(
    animation: readerEinkFlashListenable,
    builder: (BuildContext context, Widget? _) {
      final enabled = readerEinkFlashEnabled;
      final color = readerEinkFlashColor;
      final durationMs = readerEinkFlashDurationMs;
      final interval = readerEinkFlashInterval;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SwitchListTile.adaptive(
            key: const ValueKey<String>('settings_reader_eink_flash_enabled'),
            title: const Text('墨水屏翻页闪烁刷新'),
            subtitle: const Text('翻页时短暂闪烁全屏，减少墨水屏残影'),
            value: enabled,
            onChanged: (value) async {
              await setReaderEinkFlashEnabled(value);
            },
          ),
          if (enabled) ...[
            ListTile(
              key: const ValueKey<String>('settings_reader_eink_flash_color'),
              title: const Text('闪烁颜色'),
              subtitle: Text(readerEinkFlashColorName(color)),
              onTap: () => chooseReaderEinkFlashColor(context),
            ),
            ListTile(
              key: const ValueKey<String>(
                'settings_reader_eink_flash_duration',
              ),
              title: const Text('闪烁时长'),
              trailing: Text('${durationMs}ms'),
              subtitle: Slider(
                min: readerEinkFlashDurationMinMs.toDouble(),
                max: readerEinkFlashDurationMaxMs.toDouble(),
                divisions:
                    (readerEinkFlashDurationMaxMs -
                        readerEinkFlashDurationMinMs) ~/
                    readerEinkFlashDurationStepMs,
                value: clampReaderEinkFlashDurationMs(durationMs).toDouble(),
                onChanged: (v) => previewReaderEinkFlashDurationMs(v.round()),
                onChangeEnd: (v) async {
                  await commitReaderEinkFlashDurationMs(v.round());
                },
              ),
            ),
            ListTile(
              key: const ValueKey<String>(
                'settings_reader_eink_flash_interval',
              ),
              title: const Text('闪烁间隔'),
              trailing: Text('每 $interval 页'),
              subtitle: Slider(
                min: readerEinkFlashIntervalMin.toDouble(),
                max: readerEinkFlashIntervalMax.toDouble(),
                divisions:
                    readerEinkFlashIntervalMax - readerEinkFlashIntervalMin,
                value: clampReaderEinkFlashInterval(interval).toDouble(),
                onChanged: (v) => previewReaderEinkFlashInterval(v.round()),
                onChangeEnd: (v) async {
                  await commitReaderEinkFlashInterval(v.round());
                },
              ),
            ),
          ],
        ],
      );
    },
  );
}

void resetReaderEinkFlashConfigForTest() {
  readerEinkFlashEnabledNotifier.value = false;
  readerEinkFlashColorNotifier.value = ReaderEinkFlashColor.black;
  readerEinkFlashDurationMsNotifier.value = readerEinkFlashDurationDefaultMs;
  readerEinkFlashIntervalNotifier.value = readerEinkFlashIntervalDefault;
}
