import 'package:flutter/material.dart';

import '../basic/methods.dart';
import '../screens/components/reader_tap_zone_engine.dart';
import 'enum_config_helper.dart';

export '../screens/components/reader_tap_zone_engine.dart';

const String readerTapZonePresetProperty = 'readerTapZonePreset';
const String readerTapZoneInvertProperty = 'readerTapZoneInvert';
const String readerTapZoneShowOverlayProperty =
    'readerTapZoneShowOverlayOnStart';

final ValueNotifier<ReaderTapZonePreset> readerTapZonePresetNotifier =
    ValueNotifier<ReaderTapZonePreset>(ReaderTapZonePreset.defaultPreset);
final ValueNotifier<ReaderTapZoneInvert> readerTapZoneInvertNotifier =
    ValueNotifier<ReaderTapZoneInvert>(ReaderTapZoneInvert.none);
final ValueNotifier<bool> readerTapZoneShowOverlayNotifier =
    ValueNotifier<bool>(false);

ReaderTapZonePreset get currentReaderTapZonePreset =>
    readerTapZonePresetNotifier.value;

ReaderTapZoneInvert get currentReaderTapZoneInvert =>
    readerTapZoneInvertNotifier.value;

bool get readerTapZoneShowOverlayOnStart =>
    readerTapZoneShowOverlayNotifier.value;

Future<void> initReaderTapZoneConfig() async {
  try {
    final rawPreset = await methods.loadProperty(
      k: readerTapZonePresetProperty,
    );
    readerTapZonePresetNotifier.value = parseEnumValue(
      rawPreset,
      ReaderTapZonePreset.values,
      ReaderTapZonePreset.defaultPreset,
    );
  } catch (_) {
    readerTapZonePresetNotifier.value = ReaderTapZonePreset.defaultPreset;
  }

  try {
    final rawInvert = await methods.loadProperty(
      k: readerTapZoneInvertProperty,
    );
    readerTapZoneInvertNotifier.value = parseEnumValue(
      rawInvert,
      ReaderTapZoneInvert.values,
      ReaderTapZoneInvert.none,
    );
  } catch (_) {
    readerTapZoneInvertNotifier.value = ReaderTapZoneInvert.none;
  }

  try {
    final rawOverlay = await methods.loadProperty(
      k: readerTapZoneShowOverlayProperty,
    );
    readerTapZoneShowOverlayNotifier.value = rawOverlay == 'true';
  } catch (_) {
    readerTapZoneShowOverlayNotifier.value = false;
  }
}

Future<void> reloadReaderTapZoneConfig() => initReaderTapZoneConfig();

Future<void> setReaderTapZonePreset(ReaderTapZonePreset preset) async {
  readerTapZonePresetNotifier.value = preset;
  await methods.saveProperty(k: readerTapZonePresetProperty, v: '$preset');
}

Future<void> setReaderTapZoneInvert(ReaderTapZoneInvert invert) async {
  readerTapZoneInvertNotifier.value = invert;
  await methods.saveProperty(k: readerTapZoneInvertProperty, v: '$invert');
}

Future<void> setReaderTapZoneShowOverlayOnStart(bool show) async {
  readerTapZoneShowOverlayNotifier.value = show;
  await methods.saveProperty(
    k: readerTapZoneShowOverlayProperty,
    v: show ? 'true' : 'false',
  );
}

Future<void> chooseReaderTapZonePreset(BuildContext context) async {
  await chooseAndSaveEnumConfig<ReaderTapZonePreset>(
    context,
    title: '选择触控分区方案',
    propertyKey: readerTapZonePresetProperty,
    values: ReaderTapZonePreset.values,
    labelBuilder: readerTapZonePresetName,
    currentValue: currentReaderTapZonePreset,
    onSelected: (target) => readerTapZonePresetNotifier.value = target,
  );
}

Future<void> chooseReaderTapZoneInvert(BuildContext context) async {
  await chooseAndSaveEnumConfig<ReaderTapZoneInvert>(
    context,
    title: '选择触控反转方向',
    propertyKey: readerTapZoneInvertProperty,
    values: ReaderTapZoneInvert.values,
    labelBuilder: readerTapZoneInvertName,
    currentValue: currentReaderTapZoneInvert,
    onSelected: (target) => readerTapZoneInvertNotifier.value = target,
  );
}

Widget readerTapZonePresetSetting() {
  return ValueListenableBuilder<ReaderTapZonePreset>(
    valueListenable: readerTapZonePresetNotifier,
    builder: (BuildContext context, ReaderTapZonePreset preset, Widget? _) {
      return ListTile(
        title: const Text('触控分区方案'),
        subtitle: Text(readerTapZonePresetName(preset)),
        onTap: () => chooseReaderTapZonePreset(context),
      );
    },
  );
}

Widget readerTapZoneInvertSetting() {
  return ValueListenableBuilder<ReaderTapZoneInvert>(
    valueListenable: readerTapZoneInvertNotifier,
    builder: (BuildContext context, ReaderTapZoneInvert invert, Widget? _) {
      return ListTile(
        title: const Text('反转触控分区'),
        subtitle: Text(readerTapZoneInvertName(invert)),
        onTap: () => chooseReaderTapZoneInvert(context),
      );
    },
  );
}

Widget readerTapZoneOverlaySetting() {
  return ValueListenableBuilder<bool>(
    valueListenable: readerTapZoneShowOverlayNotifier,
    builder: (BuildContext context, bool show, Widget? _) {
      return SwitchListTile(
        title: const Text('打开章节时显示触控分区提示'),
        subtitle: const Text('在三区域触控模式下短暂显示上一页、菜单、下一页分区'),
        value: show,
        onChanged: (value) {
          setReaderTapZoneShowOverlayOnStart(value);
        },
      );
    },
  );
}

void resetReaderTapZoneConfigForTest() {
  readerTapZonePresetNotifier.value = ReaderTapZonePreset.defaultPreset;
  readerTapZoneInvertNotifier.value = ReaderTapZoneInvert.none;
  readerTapZoneShowOverlayNotifier.value = false;
}
